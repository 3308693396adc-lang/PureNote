import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:recording/cloud/direct/direct_credentials_store.dart';
import 'package:recording/mindmap/mindmap_store.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _CountingVaultFs implements VaultFs {
  _CountingVaultFs(this.inner);

  final DirectoryVaultFs inner;
  final readCounts = <String, int>{};
  final writeCounts = <String, int>{};

  @override
  String get label => inner.label;

  @override
  Future<bool> exists(String relative) => inner.exists(relative);

  @override
  Future<List<VaultNode>> list(String relative) => inner.list(relative);

  @override
  Future<String> readString(String relative) {
    final key = normalizeVaultRelative(relative);
    readCounts[key] = (readCounts[key] ?? 0) + 1;
    return inner.readString(relative);
  }

  @override
  Future<List<int>> readBytes(String relative) => inner.readBytes(relative);

  @override
  Future<void> writeStringAtomic(String relative, String data) {
    final key = normalizeVaultRelative(relative);
    writeCounts[key] = (writeCounts[key] ?? 0) + 1;
    return inner.writeStringAtomic(relative, data);
  }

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
    'DirectCredentialsStore atomically replaces existing file without leaving .tmp',
    () async {
      final dir = await Directory.systemTemp.createTemp('purenote-p1-cred-');
      addTearDown(() => dir.delete(recursive: true));

      final store = DirectCredentialsStore(
        supportDirProvider: () async => dir,
        useDpapiOverride: false,
      );

      await store.updateWebDav(
        const WebDavDirectCredentials(
          baseUrl: 'https://dav.example.com/first',
          username: 'alice',
          password: 'secret-1',
        ),
      );
      await store.updateWebDav(
        const WebDavDirectCredentials(
          baseUrl: 'https://dav.example.com/second',
          username: 'bob',
          password: 'secret-2',
        ),
      );

      final reloaded = await DirectCredentialsStore(
        supportDirProvider: () async => dir,
        useDpapiOverride: false,
      ).load(forceReload: true);

      expect(reloaded.webdav.baseUrl, 'https://dav.example.com/second');
      expect(reloaded.webdav.username, 'bob');
      expect(reloaded.webdav.password, 'secret-2');

      final credDir = Directory(p.join(dir.path, 'purenote_direct_cloud'));
      final names = credDir
          .listSync()
          .map((e) => p.basename(e.path))
          .toList();
      expect(names, ['credentials.dat']);
      expect(names.any((n) => n.endsWith('.tmp')), isFalse);
    },
  );

  test(
    'MindMapStore caches unchanged files per VaultFs, invalidates on mutations, and keeps corrupt issues',
    () async {
      final rootA = await Directory.systemTemp.createTemp('purenote-p1-mm-a-');
      final rootB = await Directory.systemTemp.createTemp('purenote-p1-mm-b-');
      addTearDown(() => rootA.delete(recursive: true));
      addTearDown(() => rootB.delete(recursive: true));

      final fsA = _CountingVaultFs(
        DirectoryVaultFs(rootA, delay: (_) async {}),
      );
      final storeA = MindMapStore(fsA);

      final created = await storeA.create(bookPath: 'BookA', title: 'Map One');
      final mapRel = MindMapStore.path(created.id);
      await fsA.inner.writeStringAtomic(
        '${MindMapStore.directory}/future.json',
        '{"version": 999, "id": "future"}',
      );

      fsA.readCounts.clear();
      final snap1 = await storeA.load();
      expect(snap1.maps.map((m) => m.title), ['Map One']);
      expect(snap1.issues, hasLength(1));
      expect(fsA.readCounts[mapRel], 1);

      // Second load hits cache for unchanged mind map, still reports corrupt issue
      final snap2 = await storeA.load();
      expect(snap2.maps.map((m) => m.title), ['Map One']);
      expect(snap2.issues, hasLength(1));
      expect(fsA.readCounts[mapRel], 1);

      // Save invalidates cache and reloads updated title
      final updated = await storeA.save(created.copyWith(title: 'Map Updated'));
      final snap3 = await storeA.load();
      expect(snap3.maps.map((m) => m.title), ['Map Updated']);
      expect(fsA.readCounts[mapRel], greaterThan(1));

      // Delete removes from cache
      await storeA.delete(updated);
      final snap4 = await storeA.load();
      expect(snap4.maps, isEmpty);

      // Switching vault via LibraryController.useTree isolates caches
      final fsB = DirectoryVaultFs(rootB, delay: (_) async {});
      final storeB = MindMapStore(fsB);
      await storeB.create(bookPath: 'BookB', title: 'Map In Vault B');

      final controller = LibraryController(VaultRepository(fsA));
      addTearDown(controller.dispose);
      await controller.refresh();
      await controller.useTree(fsB);
      expect(controller.allMindMaps.map((m) => m.title), ['Map In Vault B']);
    },
  );

  test('VaultRepository skips rewriting unchanged library index', () async {
    final root = await Directory.systemTemp.createTemp('purenote-p1-idx-');
    addTearDown(() => root.delete(recursive: true));

    final fs = _CountingVaultFs(DirectoryVaultFs(root, delay: (_) async {}));
    final repo = VaultRepository(fs);
    await repo.init();
    await repo.createNotebook('Book');
    await repo.createNote('Book', title: 'First');
    await repo.ensureIndex(allowDisk: false);

    const indexPath = '.recording/cache/library-v1.json';
    final writesAfterInitial = fs.writeCounts[indexPath] ?? 0;
    expect(writesAfterInitial, greaterThanOrEqualTo(1));

    // Re-verifying with no file changes should not write the identical index again
    await repo.ensureIndex(verify: true);
    expect(fs.writeCounts[indexPath], writesAfterInitial);

    // Loading index from disk on a fresh repository also primes _lastIndexText
    final repo2 = VaultRepository(fs);
    await repo2.init();
    await repo2.ensureIndex(allowDisk: true);
    await repo2.ensureIndex(verify: true);
    expect(fs.writeCounts[indexPath], writesAfterInitial);
  });
}
