import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/editor_view.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/model/library_item.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/ui/file_page.dart';
import 'package:recording/ui/library_browser.dart';
import 'package:recording/ui/note_editor_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/reading_position_store.dart';
import 'package:recording/vault/vault_repository.dart';

class _TestSettings extends AppSettings {
  _TestSettings(String path) : super(vaultPath: path);
  @override
  Future<void> save() async {}
}

class _NullSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

Widget _wrapZh(Widget child) => MaterialApp(
  locale: const Locale('zh'),
  supportedLocales: const [Locale('zh'), Locale('en')],
  localizationsDelegates: const [
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  theme: ThemeData.light(useMaterial3: true),
  home: child,
);

Future<
  ({
    Directory root,
    VaultRepository repo,
    AppHost host,
    LibraryController library,
    String path,
    String noteId,
  })
>
_createNoteFixture(
  WidgetTester tester, {
  String title = 'PN-BUG-006 长记录退出位置记忆',
  String body = '',
}) async {
  final root = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('pn-bug-006-'),
  ))!;
  addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));

  final repo = VaultRepository(DirectoryVaultFs(root));
  final library = LibraryController(repo);
  final host = AppHost(
    library: library,
    settings: _TestSettings(root.path),
    server: VaultServer(repo.fs),
    secrets: _NullSecrets(),
    openAi: () {},
    themeMode: ThemeMode.light,
    setThemeMode: (_) {},
    onSettingsChanged: () async {},
  );
  addTearDown(host.dispose);

  final info = (await tester.runAsync(() async {
    await repo.init();
    final created = await repo.createNote('', title: title);
    if (body.isNotEmpty) {
      final snap = await repo.readNote(created.relativePath);
      await repo.saveNote(
        relativePath: created.relativePath,
        expectedHash: snap.hash,
        title: title,
        html: body,
        starred: false,
      );
    }
    await library.refresh();
    final after = await repo.readNote(created.relativePath);
    return (path: after.relativePath, id: after.id);
  }))!;

  return (
    root: root,
    repo: repo,
    host: host,
    library: library,
    path: info.path,
    noteId: info.id,
  );
}

Future<void> _pumpReady(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

Future<void> _drainIo(WidgetTester tester, {int rounds = 15}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

void main() {
  group('PN-BUG-006: Remember and restore last-exit reading position', () {
    test(
      '1) ReadingPositionStore persists atomically across restart, survives rename/move by entryId, guards unknown schema, and lives in .recording/cache',
      () async {
        final root = await Directory.systemTemp.createTemp('pn-bug-006-store-');
        addTearDown(() => root.delete(recursive: true));

        final fs1 = DirectoryVaultFs(root);
        final store1 = ReadingPositionStore(fs1);
        await store1.saveNote(
          entryId: 'note-stable-42',
          relativePath: 'Diary/old-name.md',
          position: const NoteReadingPosition(
            scrollY: 1840,
            maxScrollY: 3200,
            ratio: 0.575,
            atBottom: false,
            anchorIndex: 18,
            anchorOffsetRatio: 0.25,
            anchorText: '第十九段关键笔记内容',
            viewportWidth: 900,
            viewportHeight: 760,
          ),
        );
        await store1.saveListOffset('journal:Diary', 640);
        await store1.flush();

        // Storage path stays strictly inside .recording/cache (excluded from cloud sync)
        expect(
          await fs1.exists(ReadingPositionStore.storagePath),
          isTrue,
        );
        expect(
          ReadingPositionStore.storagePath.startsWith('.recording/cache/'),
          isTrue,
        );

        // Cold restart simulation: fresh DirectoryVaultFs instance reads from disk
        final fs2 = DirectoryVaultFs(root);
        final store2 = ReadingPositionStore(fs2);
        final restoredAfterMove = await store2.readNote(
          entryId: 'note-stable-42',
          relativePath: 'Archive/renamed-note.md',
        );
        expect(restoredAfterMove, isNotNull);
        expect(restoredAfterMove!.scrollY, closeTo(1840, 0.1));
        expect(restoredAfterMove.anchorIndex, 18);
        expect(restoredAfterMove.anchorText, '第十九段关键笔记内容');
        expect(await store2.readListOffset('journal:Diary'), closeTo(640, 0.1));

        // Unknown future schema must be preserved untouched and never overwritten
        final futureJson = jsonEncode({
          'schema': 99,
          'futurePayload': {'keep': true},
        });
        await fs2.writeStringAtomic(
          ReadingPositionStore.storagePath,
          futureJson,
        );
        final fs3 = DirectoryVaultFs(root);
        final store3 = ReadingPositionStore(fs3);
        expect(
          await store3.readNote(
            entryId: 'note-stable-42',
            relativePath: 'Archive/renamed-note.md',
          ),
          isNull,
        );
        await store3.saveNote(
          entryId: 'note-new',
          relativePath: 'new.md',
          position: const NoteReadingPosition(scrollY: 300),
        );
        await store3.flush();
        expect(
          await fs3.readString(ReadingPositionStore.storagePath),
          futureJson,
          reason: 'Unknown future schema file must never be overwritten',
        );
      },
    );

    testWidgets(
      '2) NoteEditorPage saves exit scroll position on unmount and passes restore payload + pre-folds title on reopen',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fixture = await _createNoteFixture(
          tester,
          body: List.generate(40, (i) => '<p>第 ${i + 1} 段很长的笔记内容。</p>').join(),
        );

        await tester.pumpWidget(
          _wrapZh(
            NoteEditorPage(
              library: fixture.library,
              host: fixture.host,
              relativePath: fixture.path,
            ),
          ),
        );
        await _pumpReady(tester);

        final firstView = tester.widget<EditorView>(find.byType(EditorView));
        firstView.handle.run = (_) async {};
        firstView.handle.eval = (_) async {};
        firstView.onMessage(const EditorMessage('ready', {}));
        await tester.pump();

        // User scrolls deep into the note and settles on block 22
        firstView.onMessage(
          const EditorMessage('scroll', {
            'y': 2280,
            'delta': 180,
            'max': 3400,
            'ratio': 0.6706,
            'atBottom': false,
            'vw': 412,
            'vh': 760,
            'userDriven': true,
          }),
        );
        firstView.onMessage(
          const EditorMessage('reading-position', {
            'position': {
              'scrollY': 2280,
              'maxScrollY': 3400,
              'ratio': 0.6706,
              'atBottom': false,
              'anchorIndex': 22,
              'anchorOffsetRatio': 0.3,
              'anchorText': '第 23 段很长的笔记内容。',
              'viewportWidth': 412,
              'viewportHeight': 760,
            },
          }),
        );

        // Immediately exit page BEFORE 450ms debounce fires — dispose must persist synchronously known position
        await tester.pumpWidget(const SizedBox.shrink());
        await _drainIo(tester);

        // Verify persisted on disk using a brand-new ReadingPositionStore on a fresh VaultFs (simulating restart)
        final persisted = await tester.runAsync(() async {
          final freshStore = ReadingPositionStore(
            DirectoryVaultFs(fixture.root),
          );
          return freshStore.readNote(
            entryId: fixture.noteId,
            relativePath: fixture.path,
          );
        });
        expect(persisted, isNotNull);
        expect(persisted!.scrollY, closeTo(2280, 0.5));
        expect(persisted.anchorIndex, 22);

        // Reopen the same note in a new NoteEditorPage
        await tester.pumpWidget(
          _wrapZh(
            NoteEditorPage(
              library: fixture.library,
              host: fixture.host,
              relativePath: fixture.path,
            ),
          ),
        );
        await _pumpReady(tester);

        // Title header is pre-folded on reopen to avoid top-bounce flash
        final headerFinder = find.byKey(const ValueKey('note-title-header'));
        expect(tester.getSize(headerFinder).height, lessThan(1.0));

        final secondView = tester.widget<EditorView>(find.byType(EditorView));
        final jsCalls = <String>[];
        secondView.handle.run = (script) async => jsCalls.add(script);
        secondView.handle.eval = (script) async => jsCalls.add(script);
        secondView.onMessage(const EditorMessage('ready', {}));
        await tester.pump();

        final setHtmlCall = jsCalls.firstWhere(
          (c) => c.contains('window.recordingEditor.setHtml('),
          orElse: () => '',
        );
        expect(
          setHtmlCall,
          contains('"scrollY":2280'),
          reason: 'Reopened editor must receive persisted exit position in setHtml()',
        );
        expect(setHtmlCall, contains('"anchorIndex":22'));

        // Exit immediately without scrolling while initial restore is still in flight:
        // must NOT overwrite saved 2280 with 0
        await tester.pumpWidget(const SizedBox.shrink());
        await _drainIo(tester);
        final afterQuickExit = await tester.runAsync(() async {
          final freshStore = ReadingPositionStore(
            DirectoryVaultFs(fixture.root),
          );
          return freshStore.readNote(
            entryId: fixture.noteId,
            relativePath: fixture.path,
          );
        });
        expect(afterQuickExit!.scrollY, closeTo(2280, 0.5));
      },
    );

    testWidgets(
      '3) Clicking Jump-to-Top resets saved exit position to 0 so next open starts at top',
      (tester) async {
        final fixture = await _createNoteFixture(
          tester,
          body: '<p>内容</p>',
        );
        await tester.runAsync(
          () => ReadingPositionStore.of(fixture.repo).saveNote(
            entryId: fixture.noteId,
            relativePath: fixture.path,
            position: const NoteReadingPosition(
              scrollY: 1600,
              maxScrollY: 2000,
              ratio: 0.8,
              atBottom: false,
            ),
          ),
        );

        await tester.pumpWidget(
          _wrapZh(
            NoteEditorPage(
              library: fixture.library,
              host: fixture.host,
              relativePath: fixture.path,
            ),
          ),
        );
        await _pumpReady(tester);
        final view = tester.widget<EditorView>(find.byType(EditorView));
        view.handle.run = (_) async {};
        view.handle.eval = (_) async {};
        view.onMessage(const EditorMessage('ready', {}));
        await tester.pump();

        await tester.tap(find.byKey(const ValueKey('editor-jump-top')));
        await tester.pump();
        await _drainIo(tester);

        final saved = await tester.runAsync(
          () => ReadingPositionStore.of(fixture.repo).readNote(
            entryId: fixture.noteId,
            relativePath: fixture.path,
          ),
        );
        expect(saved, isNotNull);
        expect(saved!.scrollY, 0);
        expect(saved.atBottom, isFalse);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '4) TextFilePage persists exit scroll offset and restores it on reopen',
      (tester) async {
        tester.view.physicalSize = const Size(480, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('pn-bug-006-txt-'),
        ))!;
        addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));

        final repo = VaultRepository(DirectoryVaultFs(root));
        final library = LibraryController(repo);
        const rel = 'long-log.txt';
        await tester.runAsync(() async {
          await repo.init();
          final lines = List.generate(
            180,
            (i) => 'Line ${i + 1}: Long plain text journal record content.',
          ).join('\n');
          await repo.fs.writeStringAtomic(rel, lines);
          await library.refresh();
        });

        await tester.pumpWidget(
          _wrapZh(TextFilePage(library: library, relativePath: rel)),
        );
        await _pumpReady(tester);

        final tf1 = tester.widget<TextField>(find.byType(TextField));
        final ctrl1 = tf1.scrollController!;
        expect(ctrl1.position.maxScrollExtent, greaterThan(400));
        ctrl1.jumpTo(360);
        await tester.pump();

        // Exit immediately -> dispose persists 360
        await tester.pumpWidget(const SizedBox.shrink());
        await _drainIo(tester);

        // Reopen TextFilePage -> restores 360
        await tester.pumpWidget(
          _wrapZh(TextFilePage(library: library, relativePath: rel)),
        );
        await _pumpReady(tester);

        final tf2 = tester.widget<TextField>(find.byType(TextField));
        final ctrl2 = tf2.scrollController!;
        expect(ctrl2.offset, closeTo(360, 2.0));

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '5) LibraryBrowser restores persisted book list scroll position on rebuild',
      (tester) async {
        tester.view.physicalSize = const Size(420, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final items = List.generate(
          60,
          (i) => LibraryItem.note(
            EntryInfo(
              notebook: 'Diary',
              relativePath: 'Diary/note-$i.md',
              fileName: 'note-$i.md',
              kind: EntryKind.markdown,
              title: '日记条目 $i',
              modified: DateTime(2026, 12, 1),
              created: DateTime(2026, 12, 1),
              starred: false,
            ),
          ),
        );
        final savedOffsets = <String, double>{};

        Widget buildBrowser() => _wrapZh(
          Scaffold(
            body: LibraryBrowser(
              items: items,
              parent: 'Diary',
              viewKey: 'journal:Diary:manual',
              heading: 'Diary',
              manual: false,
              empty: const SizedBox.shrink(),
              cardBuilder: (item) => SizedBox(
                height: 72,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(item.title),
                ),
              ),
              onInsert: (_, _, _) async {},
              onMove: (_, _) async {},
              onNavigate: (_) {},
              initialScrollOffsetForView: (key) => savedOffsets[key],
              onScrollOffsetChanged: (key, offset) =>
                  savedOffsets[key] = offset,
            ),
          ),
        );

        await tester.pumpWidget(buildBrowser());
        await tester.pumpAndSettle();

        final list1 = tester.widget<ListView>(find.byType(ListView));
        list1.controller!.jumpTo(520);
        await tester.pump();

        // Unmount flushes saved offset
        await tester.pumpWidget(const SizedBox.shrink());
        expect(savedOffsets['journal:Diary:manual'], closeTo(520, 1.0));

        // Rebuild cleanly: starts at 520
        await tester.pumpWidget(buildBrowser());
        await tester.pumpAndSettle();
        final list2 = tester.widget<ListView>(find.byType(ListView));
        expect(list2.controller!.offset, closeTo(520, 1.0));

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
