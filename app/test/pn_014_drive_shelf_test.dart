import 'dart:io';

import 'package:recording/cloud/purecloud_realtime_sync.dart';
import 'package:recording/cloud/purenote_cloud_backend.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  test(
    'Legacy hub config stays dormant until an explicit drive selection',
    () async {
      final dir = await Directory.systemTemp.createTemp('pn14-drive-');
      addTearDown(() => dir.delete(recursive: true));
      final repo = VaultRepository(DirectoryVaultFs(dir));
      await repo.init();
      final library = LibraryController(repo);
      addTearDown(library.dispose);
      var discoveries = 0;
      final settings = AppSettings(
        vaultPath: dir.path,
        pureNoteSyncMode: 'purecloud',
        pureCloudRealtimeSync: true,
      );
      final sync = PureCloudRealtimeSyncService(
        libraryProvider: () => library,
        settings: settings,
        directOnly: true,
        configLoader: () async {
          discoveries++;
          return null;
        },
      );
      addTearDown(sync.dispose);
      await sync.start(allowInTest: true);
      await sync.probeConnection();
      sync.onAppResumed();
      expect(await sync.syncNow(silent: true), isNull);
      expect(sync.isRealtimeEnabled, isFalse);
      expect(discoveries, 0);
      await sync.selectSyncMode(PureNoteSyncMode.webdav);
      expect(sync.syncMode, PureNoteSyncMode.webdav);
      expect(sync.isConfigured, isFalse);
      expect(sync.lastSyncedAt, isNull);
      expect(sync.isSyncing, isFalse);
      expect(discoveries, 0);
    },
  );

  test('Root stays fixed, opening a child promotes only that child, dragging survives reload', () async {
    final dir = await Directory.systemTemp.createTemp('pn14-shelf-');
    addTearDown(() => dir.delete(recursive: true));
    final repo = VaultRepository(DirectoryVaultFs(dir));
    await repo.init();
    final library = LibraryController(repo);
    addTearDown(library.dispose);
    await repo.createNotebook('A');
    await repo.createNotebook('B');
    await library.showAll();
    await library.reorder(['B', 'A']);
    expect(await library.preserveNamedShelf(), isTrue);
    expect(library.items.map((e) => e.path), ['A', 'B']);
    await library.insertItem(library.items.last, '', 0);
    expect(library.items.map((e) => e.path), ['B', 'A']);
    await library.openBook('A');
    await repo.createNotebook('One', parent: 'A');
    await repo.createNotebook('Two', parent: 'A');
    final note = await repo.createNote('A', title: 'Example');
    final initial = ['A/One', note.relativePath, 'A/Two'];
    await library.reorder(initial);
    await library.openBook('A/Two');
    await library.up();
    expect(library.items.map((e) => e.path), [
      'A/Two',
      'A/One',
      note.relativePath,
    ]);
    await library.reorder(initial);
    await library.refresh();
    expect(library.items.map((e) => e.path), initial);
    final modified = (await repo.entriesIn('A')).single.modified;
    await library.recordOpened(note.relativePath);
    await library.refresh();
    expect(library.items.map((e) => e.path), [
      note.relativePath,
      'A/One',
      'A/Two',
    ]);
    expect((await repo.entriesIn('A')).single.modified, modified);
    await library.insertItem(library.items.last, 'A', 0);
    expect(library.items.map((e) => e.path), [
      'A/Two',
      note.relativePath,
      'A/One',
    ]);
    await library.up();
    expect(library.items.map((e) => e.path), ['B', 'A']);
    await library.openBook('A');
    expect(library.items.map((e) => e.path), [
      'A/Two',
      note.relativePath,
      'A/One',
    ]);
    await library.showAll();
    expect(library.items.map((e) => e.path), ['B', 'A']);
  });
}
