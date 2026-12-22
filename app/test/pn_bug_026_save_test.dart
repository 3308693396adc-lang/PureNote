import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/cloud/cloudglass_vault_sync.dart';
import 'package:recording/cloud/purenote_cloud_backend.dart';
import 'package:recording/vault/directory_vault_fs.dart';

import 'package:recording/vault/vault_repository.dart';
import 'package:recording/util/hash.dart';

class _Drive extends Fake implements DirectNoteBackend {
  final objects = <String, Uint8List>{};
  void Function()? afterCommit;
  void Function()? onBlob;
  Future<void> Function(String)? beforeRead;

  @override
  PureNoteSyncMode get mode => PureNoteSyncMode.aliyun;
  @override
  String get displaySyncPath => '/Pure Note';
  @override
  String get syncRootId => 'aliyun:/Pure Note';
  @override
  Future<PureNoteBackendStatus> probeAndEnsurePureSeriesTree({
    bool ensureTree = true,
  }) async => PureNoteBackendStatus(
    mode: mode,
    reachable: true,
    displayPath: displaySyncPath,
  );
  @override
  Future<Uint8List?> readNoteFileBytes(
    String path, {
    bool Function()? isCancelled,
    bool legacy = false,
  }) async {
    await beforeRead?.call(path);
    return legacy ? null : objects[path];
  }

  @override
  Future<void> writeNoteFileBytes(String path, List<int> bytes) async {
    objects[path] = Uint8List.fromList(bytes);
    if (path == CloudGlassVaultSync.manifestFileName) {
      afterCommit?.call();
    } else {
      onBlob?.call();
    }
  }

  @override
  Future<int?> notifyRemoteChanged({String? sourceDevice}) async => null;
}

void main() {
  const key = CloudGlassVaultSync.manifestFileName;
  late _Drive drive;
  late DirectoryVaultFs fs;
  late VaultRepository repo;
  late String path;
  late CloudGlassVaultSync sync;
  Future<void> save(String body) async {
    final note = await repo.readNote(path);
    await repo.saveNote(
      relativePath: path,
      expectedHash: note.hash,
      title: 'Lesson',
      html: '<p>$body</p>',
      starred: false,
    );
  }

  Map files() => jsonDecode(utf8.decode(drive.objects[key]!))['files'] as Map;

  Future<void> checkSingle() async {
    final raw = await fs.readString(path);
    expect(raw, contains('latest'));
    expect(
      (await fs.list('Book')).where((n) => n.name.endsWith('.md')),
      hasLength(1),
    );
    expect(files().keys.where((p) => p.endsWith('.md') as bool), [path]);
    final hash = files()[path]['sha256'];
    expect(hash, sha256Text(raw));
    expect(utf8.decode(drive.objects['objects/$hash.blob']!), raw);
  }

  setUp(() async {
    drive = _Drive();
    final root = await Directory.systemTemp.createTemp('pn026-');
    addTearDown(() => root.delete(recursive: true));
    fs = DirectoryVaultFs(root);
    repo = VaultRepository(fs);
    await repo.init();
    await repo.createNotebook('Book');
    path = (await repo.createNote('Book', title: 'Lesson')).relativePath;
    sync = CloudGlassVaultSync(fs: fs, backend: drive);
    await sync.sync();
  });

  for (final dirty in [false, true]) {
    test(
      'PN026 interrupted commit then more autosaves, dirty=$dirty',
      () async {
        await save('previous');
        var cancelled = false;
        drive.afterCommit = () => cancelled = true;
        await expectLater(
          sync.sync(isCancelled: () => cancelled),
          throwsStateError,
        );
        expect(files()[path]['sha256'], sha256Text(await fs.readString(path)));
        drive.afterCommit = null;
        await save('intermediate');
        await save('latest');
        final report = await sync.sync(
          activeEditingPath: path,
          hasUnsavedDraft: dirty,
        );
        expect(report.conflictsSaved, 0);
        await checkSingle();
      },
    );
  }

  test('PN026 intermediate version becomes visible during upload', () async {
    final before = drive.objects[key]!;
    final base = await fs.readString(CloudGlassVaultSync.localBaseStatePath);
    await save('previous');
    await sync.sync();
    final previous = drive.objects[key]!;
    drive.objects[key] = before;
    await fs.writeStringAtomic(CloudGlassVaultSync.localBaseStatePath, base);
    await save('latest');
    drive.onBlob = () => drive.objects[key] = previous;
    expect((await sync.sync()).conflictsSaved, 0);
    await checkSingle();
  });

  for (final concurrent in [false, true]) {
    test(
      'PN026 peer already holds a later save, concurrent=$concurrent',
      () async {
        final original = drive.objects[key]!;
        final base = await fs.readString(
          CloudGlassVaultSync.localBaseStatePath,
        );
        await save('previous');
        final previous = await fs.readString(path);
        await save('latest');
        await sync.sync();
        final latest = drive.objects[key]!;
        await fs.writeStringAtomic(path, previous);
        await fs.writeStringAtomic(
          CloudGlassVaultSync.localBaseStatePath,
          base,
        );
        if (concurrent) {
          drive.objects[key] = original;
          drive.onBlob = () => drive.objects[key] = latest;
        }
        expect((await sync.sync()).conflictsSaved, 0);
        await checkSingle();
      },
    );
  }

  test('PN026 autosave during download survives a stale scan', () async {
    final common = await fs.readString(path);
    final base = await fs.readString(CloudGlassVaultSync.localBaseStatePath);
    await save('peer');
    await sync.sync();
    final hash = files()[path]['sha256'];
    await fs.writeStringAtomic(path, common);
    await fs.writeStringAtomic(CloudGlassVaultSync.localBaseStatePath, base);
    drive.beforeRead = (name) async {
      if (name == 'objects/$hash.blob') await save('latest');
    };
    await expectLater(sync.sync(), throwsStateError);
    expect(await fs.readString(path), contains('latest'));
    expect(files()[path]['sha256'], hash);
    expect(utf8.decode(drive.objects['objects/$hash.blob']!), contains('peer'));
  });

  test(
    'PN026 independent edits with same note id keep both versions',
    () async {
      final common = await fs.readString(path);
      final base = await fs.readString(CloudGlassVaultSync.localBaseStatePath);
      await save('peer');
      await sync.sync();
      await fs.writeStringAtomic(path, common);
      await fs.writeStringAtomic(CloudGlassVaultSync.localBaseStatePath, base);
      await save('local');
      expect((await sync.sync()).conflictsSaved, 1);
      expect(await fs.readString(path), contains('peer'));
      final sibling = files().keys.singleWhere(
        (p) => p.toString().contains('冲突副本'),
      );
      expect(await fs.readString(sibling as String), contains('local'));
      expect(
        files()[sibling]['sha256'],
        sha256Text(await fs.readString(sibling)),
      );
    },
  );
}
