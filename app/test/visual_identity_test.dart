import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/backup/backup_service.dart';
import 'package:recording/model/visual_identity.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/ui/cover_crop.dart';
import 'package:recording/ui/storage_status.dart';
import 'package:recording/ui/visual_identity_picker.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/vault/appearance_store.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=',
);

void main() {
  late Directory root;
  late VaultRepository repo;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('recording-visual-test-');
    repo = VaultRepository(DirectoryVaultFs(root));
    await repo.init();
    await repo.createNotebook('旧册子');
  });
  tearDown(() async {
    if (!root.absolute.path.startsWith(Directory.systemTemp.absolute.path) ||
        !root.path.contains('recording-visual-test-')) {
      throw StateError('Unsafe test cleanup');
    }
    await root.delete(recursive: true);
  });

  test('healthy storage is silent; warnings and selection feedback are event based', () {
    final settings = AppSettings(
      vaultUri: 'content://recording',
      vaultLabel: 'Documents/Recording',
    );
    expect(storageWarning(settings, null), isNull);
    settings.vaultUri = '';
    expect(storageWarning(settings, null), isNull);
    settings.vaultAccessError = '权限失效';
    expect(storageWarning(settings, null), '权限失效');
    settings.vaultAccessError = null;
    expect(storageWarning(settings, '目录异常'), '目录异常');
    expect(storageSelectionChanged('', 'new'), isTrue);
    expect(storageSelectionChanged('same', 'same'), isFalse);
    expect(
      storageSelectionChanged('same', 'same', hadAccessError: true),
      isTrue,
    );
    expect(storageSelectionChanged('old', ''), isFalse);
  });

  test(
    'old records stay byte-identical when icons are added, reset and reopened',
    () async {
      final note = await repo.createNote('旧册子', title: '历史');
      final before = await repo.fs.readBytes(note.relativePath);
      expect((await repo.entriesIn('旧册子')).single.appearance.isDefault, isTrue);
      await repo.appearances.saveEntry(
        note.relativePath,
        VisualChoice(
          const VisualIdentity(icon: 'health', color: 0xff298568),
          pngBytes: png,
        ),
      );
      final reopened = VaultRepository(repo.fs);
      final entry = (await reopened.entriesIn('旧册子')).single;
      expect(entry.appearance.icon, 'health');
      expect(entry.appearance.color, 0xff298568);
      expect(
        await reopened.appearances.coverBytes('旧册子', entry.appearance.cover!),
        png,
      );
      expect(await repo.fs.readBytes(note.relativePath), before);
      await repo.appearances.saveEntry(
        note.relativePath,
        const VisualChoice(VisualIdentity()),
      );
      expect((await repo.entriesIn('旧册子')).single.appearance.isDefault, isTrue);
      expect(await repo.fs.readBytes(note.relativePath), before);
    },
  );

  test(
    'notebook rename, record title rename and move preserve cover references',
    () async {
      final note = await repo.createNote('旧册子', title: '历史');
      final choice = VisualChoice(
        const VisualIdentity(icon: 'travel', color: 0xffb66d22),
        pngBytes: png,
      );
      await repo.appearances.saveBook('旧册子', choice);
      await repo.appearances.saveEntry(note.relativePath, choice);
      await repo.renameNotebook('旧册子', '改名册子');
      expect((await repo.appearances.book('改名册子')).icon, 'travel');
      final old = await repo.readNote('改名册子/历史.md');
      final renamed = await repo.saveNote(
        relativePath: old.relativePath,
        expectedHash: old.hash,
        title: '改名记录',
        html: '<p>保留内容</p>',
        starred: false,
      );
      expect(
        (await repo.appearances.entry(renamed.relativePath)).cover,
        isNotNull,
      );
      await repo.createNotebook('目标');
      final moved = await repo.moveEntry(renamed.relativePath, '目标');
      final identity = await repo.appearances.entry(moved);
      expect(identity.icon, 'travel');
      expect(await repo.appearances.coverBytes('目标', identity.cover!), png);
      expect(
        (await repo.appearances.entry(renamed.relativePath)).isDefault,
        isTrue,
      );
    },
  );

  test(
    'trash conflict restore keeps its cover without replacing a new record',
    () async {
      final note = await repo.createNote('旧册子', title: '历史');
      await repo.appearances.saveEntry(
        note.relativePath,
        VisualChoice(const VisualIdentity(icon: 'life'), pngBytes: png),
      );
      await repo.trashEntry(note.relativePath);
      final replacement = await repo.createNote('旧册子', title: '历史');
      expect(
        (await repo.appearances.entry(replacement.relativePath)).isDefault,
        isTrue,
      );
      await repo.restoreTrash((await repo.trash()).single.id);
      final restored = (await repo.entriesIn('旧册子'))
          .singleWhere((entry) => entry.fileName != replacement.fileName);
      expect(restored.appearance.icon, 'life');
      expect(
        await repo.appearances.coverBytes(
          restored.notebook,
          restored.appearance.cover!,
        ),
        png,
      );
    },
  );

  test(
    'book ZIP roundtrip includes covers and remaps a restored conflict icon',
    () async {
      final note = await repo.createNote('旧册子', title: '历史');
      await repo.appearances.saveBook(
        '旧册子',
        const VisualChoice(VisualIdentity(icon: 'study', color: 0xff4263d7)),
      );
      await repo.appearances.saveEntry(
        note.relativePath,
        VisualChoice(const VisualIdentity(icon: 'photo'), pngBytes: png),
      );
      final backup = await const BackupService().exportVault(
        repo.fs,
        prefix: '旧册子',
      );
      final old = await repo.readNote(note.relativePath);
      await repo.saveNote(
        relativePath: old.relativePath,
        expectedHash: old.hash,
        title: '历史',
        html: '<p>修改后的当前版本</p>',
        starred: false,
      );
      await repo.appearances.saveEntry(
        note.relativePath,
        const VisualChoice(VisualIdentity(icon: 'work')),
      );
      await const BackupService().restore(repo.fs, backup, RestoreMode.merge);
      final entries = await repo.entriesIn('旧册子');
      expect(
        entries.singleWhere((e) => e.fileName == '历史.md').appearance.icon,
        'work',
      );
      final recovered = entries.singleWhere((e) => e.fileName != '历史.md');
      expect(recovered.appearance.icon, 'photo');
      expect(
        await repo.appearances.coverBytes('旧册子', recovered.appearance.cover!),
        png,
      );
      final other = await Directory.systemTemp.createTemp(
        'recording-visual-test-restored-',
      );
      try {
        final fs = DirectoryVaultFs(other);
        await const BackupService().restore(fs, backup, RestoreMode.skip);
        final fresh = VaultRepository(fs);
        expect((await fresh.appearances.book('旧册子')).icon, 'study');
        expect((await fresh.entriesIn('旧册子')).single.appearance.icon, 'photo');
      } finally {
        if (!other.path.contains('recording-visual-test-')) {
          throw StateError('Unsafe cleanup');
        }
        await other.delete(recursive: true);
      }
    },
  );

  test('invalid and future metadata are never silently overwritten', () async {
    final note = await repo.createNote('旧册子', title: '历史');
    const future = '{"version":99,"entries":{}}';
    await repo.fs.writeStringAtomic(AppearanceStore.indexPath('旧册子'), future);
    expect((await repo.entriesIn('旧册子')).single.appearance.unavailable, isTrue);
    await expectLater(
      repo.appearances.saveEntry(
        note.relativePath,
        const VisualChoice(VisualIdentity(icon: 'book')),
      ),
      throwsFormatException,
    );
    expect(await repo.fs.readString(AppearanceStore.indexPath('旧册子')), future);
    expect(
      () => VisualIdentity.fromJson({'cover': '../../outside.png'}),
      throwsFormatException,
    );
  });

  test('parallel writes keep both notebook and record icons', () async {
    final note = await repo.createNote('旧册子');
    await Future.wait([
      repo.appearances.saveBook(
        '旧册子',
        const VisualChoice(VisualIdentity(icon: 'health')),
      ),
      repo.appearances.saveEntry(
        note.relativePath,
        const VisualChoice(VisualIdentity(icon: 'tasks')),
      ),
    ]);
    expect((await repo.appearances.book('旧册子')).icon, 'health');
    expect((await repo.appearances.entry(note.relativePath)).icon, 'tasks');
  });

  test(
    'backup visual metadata is validated before any record writes',
    () async {
      final archive = Archive();
      for (final file in {
        '旧册子/new.md': 'must not be written',
        '旧册子/.recording/appearance.json':
            '{"version":1,"entries":{"x.md":{"cover":"/outside.png"}}}',
      }.entries) {
        final data = utf8.encode(file.value);
        archive.addFile(ArchiveFile(file.key, data.length, data));
      }
      await expectLater(
        const BackupService().restore(
          repo.fs,
          Uint8List.fromList(ZipEncoder().encode(archive)),
          RestoreMode.replace,
        ),
        throwsFormatException,
      );
      expect(await repo.fs.exists('旧册子/new.md'), isFalse);
    },
  );

  test('centre crop creates square PNG using actual middle pixels', () async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, 2, 2),
      ui.Paint()..color = const ui.Color(0xffff0000),
    );
    canvas.drawRect(
      const ui.Rect.fromLTWH(2, 0, 2, 2),
      ui.Paint()..color = const ui.Color(0xff00ff00),
    );
    canvas.drawRect(
      const ui.Rect.fromLTWH(4, 0, 2, 2),
      ui.Paint()..color = const ui.Color(0xff0000ff),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(6, 2);
    final source = (await image.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    final cropped = await cropCover(source);
    AppearanceStore.validateCover(cropped);
    final codec = await ui.instantiateImageCodec(cropped);
    final result = (await codec.getNextFrame()).image;
    expect(result.width, 512);
    expect(result.height, 512);
    final data = await result.toByteData();
    final middle = 4 * (256 * 512 + 256);
    expect(data!.getUint8(middle), lessThan(10));
    expect(data.getUint8(middle + 1), greaterThan(240));
    result.dispose();
    codec.dispose();
    image.dispose();
    picture.dispose();
    await expectLater(
      cropCover(Uint8List.fromList([1, 2, 3])),
      throwsA(anything),
    );
  });

  testWidgets('picker choices work at 320dp with large Chinese text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    VisualChoice? selected;
    await tester.pumpWidget(
      MaterialApp(
        theme: recordingTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(1.8)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                selected = await chooseVisualIdentity(
                  context,
                  repo: repo,
                  notebook: '旧册子',
                  initial: const VisualChoice(VisualIdentity()),
                  isNotebook: true,
                );
              },
              child: const Text('选择'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('选择'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Healthcare'),
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Healthcare'));
    await tester.pump();
    await tester.tap(find.text('Use This Icon'));
    await tester.pumpAndSettle();
    expect(selected?.identity.icon, 'health');
    expect(tester.takeException(), isNull);
  });
}
