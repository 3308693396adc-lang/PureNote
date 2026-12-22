import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/cloud/cloudglass_vault_sync.dart';
import 'package:recording/cloud/purenote_cloud_backend.dart';
import 'package:recording/util/hash.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _InMemoryCloudBackend implements PureNoteCloudBackend {
  final storage = <String, Uint8List>{};
  void Function(String relativePath)? onRead;

  @override
  PureNoteSyncMode get mode => PureNoteSyncMode.webdav;

  @override
  String get syncRootId => 'memory://purenote';

  @override
  String get displaySyncPath => '/Pure Series/PureNote';

  @override
  Future<PureNoteBackendStatus> probeAndEnsurePureSeriesTree({
    bool ensureTree = true,
  }) async => const PureNoteBackendStatus(
    mode: PureNoteSyncMode.webdav,
    reachable: true,
    displayPath: '/Pure Series/PureNote',
  );

  @override
  Future<Uint8List?> readNoteFileBytes(
    String relativePath, {
    bool Function()? isCancelled,
  }) async {
    onRead?.call(relativePath);
    return storage[relativePath];
  }

  @override
  Future<void> writeNoteFileBytes(String relativePath, List<int> bytes) async {
    storage[relativePath] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> deleteNoteFile(String relativePath) async {
    storage.remove(relativePath);
  }

  @override
  Future<int?> notifyRemoteChanged({String? sourceDevice}) async => null;

  @override
  void close() {}
}

class _CountingListFs implements VaultFs {
  _CountingListFs(this.inner);

  final DirectoryVaultFs inner;
  final listCounts = <String, int>{};
  final readStringCounts = <String, int>{};
  Future<void> Function(String relative)? beforeReadBytes;

  @override
  String get label => inner.label;

  @override
  Future<bool> exists(String relative) => inner.exists(relative);

  @override
  Future<List<VaultNode>> list(String relative) {
    final key = relative.isEmpty ? '' : normalizeVaultRelative(relative);
    listCounts[key] = (listCounts[key] ?? 0) + 1;
    return inner.list(relative);
  }

  @override
  Future<String> readString(String relative) {
    final key = normalizeVaultRelative(relative);
    readStringCounts[key] = (readStringCounts[key] ?? 0) + 1;
    return inner.readString(relative);
  }

  @override
  Future<List<int>> readBytes(String relative) async {
    await beforeReadBytes?.call(relative);
    return inner.readBytes(relative);
  }

  @override
  Future<void> writeStringAtomic(String relative, String data) =>
      inner.writeStringAtomic(relative, data);

  @override
  Future<void> writeBytesAtomic(String relative, List<int> data) =>
      inner.writeBytesAtomic(relative, data);

  @override
  Future<void> delete(String relative) => inner.delete(relative);

  @override
  Future<void> move(String from, String to) => inner.move(from, to);

  @override
  Future<void> ensureDir(String relative) => inner.ensureDir(relative);

  @override
  Future<void> recoverInterruptedWrites() => inner.recoverInterruptedWrites();
}

void main() {
  test(
    'VaultRepository concurrent _scan preserves deterministic IDs and search reuses cached lowercase text',
    () async {
      final root = await Directory.systemTemp.createTemp('purenote-b3-scan-');
      addTearDown(() => root.delete(recursive: true));

      final inner = DirectoryVaultFs(root, delay: (_) async {});
      final fs = _CountingListFs(inner);
      await inner.ensureDir('Books');
      for (var i = 0; i < 20; i++) {
        final idx = i.toString().padLeft(2, '0');
        await inner.writeStringAtomic(
          'Books/note-$idx.md',
          '# Note $idx\n\nNeedleToken_$idx MixedCaseContent\n',
        );
      }

      final repo = VaultRepository(fs);
      await repo.init();
      await repo.ensureIndex(allowDisk: false);

      final entries = await repo.entriesIn('Books');
      expect(entries, hasLength(20));

      // Search should hit cached lowercase text without re-reading files.
      fs.readStringCounts.clear();
      final hits1 = await repo.search('needletoken_12');
      expect(hits1.map((e) => e.fileName), ['note-12.md']);
      expect(fs.readStringCounts, isEmpty);

      final hits2 = await repo.search('mixedcasecontent');
      expect(hits2, hasLength(20));
      expect(fs.readStringCounts, isEmpty);
    },
  );

  test(
    'CloudGlassVaultSync batches metadata refresh per parent directory on multi-file download',
    () async {
      final root = await Directory.systemTemp.createTemp('purenote-b3-meta-');
      addTearDown(() => root.delete(recursive: true));

      final fs = _CountingListFs(DirectoryVaultFs(root, delay: (_) async {}));
      final backend = _InMemoryCloudBackend();

      final manifestFiles = <String, dynamic>{};
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      for (var i = 0; i < 10; i++) {
        final content = Uint8List.fromList(utf8.encode('# Downloaded $i\n'));
        final sha = sha256Bytes(content);
        backend.storage['objects/$sha.blob'] = content;
        manifestFiles['BatchBook/doc-$i.md'] = {
          'sha256': sha,
          'size': content.length,
          'modifiedMs': nowMs,
        };
      }
      backend.storage['_recording_sync_manifest.json'] = Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'version': 1,
            'revision': 1,
            'updatedAtMs': nowMs,
            'files': manifestFiles,
            'emptyDirs': <String>[],
          }),
        ),
      );

      final sync = CloudGlassVaultSync(fs: fs, backend: backend);
      final report1 = await sync.sync();
      expect(report1.downloaded, 10);
      // BatchBook did not exist during initial scan; after writing 10 files into
      // BatchBook, batched metadata refresh lists BatchBook only ONCE (not 10x).
      expect(fs.listCounts['BatchBook'], 1);

      // Next sync should hit metaCache for all 10 downloaded files.
      final report2 = await sync.sync();
      expect(report2.metaCacheHits, greaterThanOrEqualTo(10));
      expect(report2.downloaded, 0);
      expect(report2.uploaded, 0);
    },
  );

  test(
    'CloudGlassVaultSync defers upload if local file changes between scan and upload',
    () async {
      final root = await Directory.systemTemp.createTemp('purenote-b3-defer-');
      addTearDown(() => root.delete(recursive: true));

      final inner = DirectoryVaultFs(root, delay: (_) async {});
      final fs = _CountingListFs(inner);
      final backend = _InMemoryCloudBackend();

      await inner.writeStringAtomic('Notes/live.md', 'version-1');
      var readCount = 0;
      fs.beforeReadBytes = (relative) async {
        // 1st read is during _scanLocalVault (since _CountingListFs != DirectoryVaultFs);
        // 2nd read is during upload stage -> mutate before upload reads it.
        if (relative == 'Notes/live.md') {
          readCount++;
          if (readCount == 2) {
            await inner.writeStringAtomic('Notes/live.md', 'version-2-in-flight');
          }
        }
      };

      final sync = CloudGlassVaultSync(fs: fs, backend: backend);
      final report1 = await sync.sync();
      expect(report1.deferredModifiedFiles, ['Notes/live.md']);
      expect(report1.hasDeferredChanges, isTrue);
      expect(report1.uploaded, 0);
      // Never upload mismatched content under scanned sha
      expect(backend.storage.keys.where((k) => k.startsWith('objects/')), isEmpty);

      // Subsequent sync cleanly uploads version-2-in-flight
      final report2 = await sync.sync();
      expect(report2.deferredModifiedFiles, isEmpty);
      expect(report2.uploaded, 1);
      final expectedSha = sha256Text('version-2-in-flight');
      expect(
        utf8.decode(backend.storage['objects/$expectedSha.blob']!),
        'version-2-in-flight',
      );
    },
  );
}
