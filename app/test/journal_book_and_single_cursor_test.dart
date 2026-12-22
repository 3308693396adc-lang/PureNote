import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/editor_view.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/ui/journal_book_view.dart';
import 'package:recording/ui/note_editor_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _MemSettings extends AppSettings {
  _MemSettings(String path) : super(vaultPath: path, language: 'zh');

  @override
  Future<void> save() async {}
}

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

Widget _wrapZh(Widget home) => MaterialApp(
  locale: const Locale('zh', 'CN'),
  supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
  localizationsDelegates: const [
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  theme: recordingTheme(Brightness.light),
  home: home,
);

// Valid 1x1 PNG pixel for cover photo test.
final _samplePng = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0xF0,
  0x1F, 0x00, 0x05, 0x00, 0x01, 0xFF, 0x89, 0x99, 0x3D, 0x1D, 0x00, 0x00,
  0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

void main() {
  group('iOS Journal book view & single-cursor title/body focus isolation', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('purenote-journal-cursor-');
      repo = VaultRepository(DirectoryVaultFs(root));
      await repo.init();
      library = LibraryController(repo);
      server = VaultServer(repo.fs);
      host = AppHost(
        library: library,
        settings: _MemSettings(root.path),
        server: server,
        secrets: _NoSecrets(),
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        onSettingsChanged: () async {},
      );
    });

    tearDown(() async {
      host.dispose();
      await server.stop();
      library.dispose();
      for (var i = 0; i < 5; i++) {
        if (!root.existsSync()) return;
        try {
          await root.delete(recursive: true);
          return;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    });

    testWidgets(
      '1) Opening a Book switches to Apple Journal standalone cards with large title, month heading, rich excerpt, cover image, weekday footer, bookmark toggle, sub-book & mind map cards',
      (tester) async {
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.binding.setSurfaceSize(const Size(412, 890));

        await tester.runAsync(() async {
          await repo.createNotebook('旅途手记');
          await repo.createNotebook('京都篇', parent: '旅途手记');
          await repo.fs.ensureDir('旅途手记/assets');
          await repo.fs.writeBytesAtomic('旅途手记/assets/sunset.png', _samplePng);
          final note = await repo.createNote('旅途手记', title: '鸭川傍晚散步');
          final snap = await repo.readNote(note.relativePath);
          await repo.saveNote(
            relativePath: note.relativePath,
            expectedHash: snap.hash,
            title: '鸭川傍晚散步',
            html:
                '<img src="assets/sunset.png" alt="夕阳" data-vault-src="assets/sunset.png">'
                '<p>沿着鸭川河岸走过四条大桥，晚风轻轻吹散白日的燥热，岸边坐着弹吉他的年轻人与三两聊天的好友，水面映出温暖的灯光。</p>',
            starred: false,
          );
          await library.createMindMap(title: '行程路线导图', bookPath: '旅途手记');
          await library.refresh();
        });

        await tester.pumpWidget(_wrapZh(AppShell(library: library, host: host)));
        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
          if (find.text('旅途手记').evaluate().isNotEmpty) break;
        }
        await tester.pumpAndSettle();

        // Root Books on mobile 412x890 uses single-column compact liquid-glass list panel.
        expect(find.byType(CloudGlassPanel), findsOneWidget);
        expect(find.byType(CloudGlassRowTile), findsOneWidget);
        expect(find.byType(PaperHardcoverBookCard), findsNothing);
        expect(find.byType(JournalEntryCard), findsNothing);

        // Tap into the Book -> switches to iOS Journal card feed format.
        await tester.tap(find.text('旅途手记'));
        for (var i = 0; i < 60; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
          if (find.byType(JournalBookHeader).evaluate().isNotEmpty &&
              find
                  .descendant(
                    of: find.byType(JournalEntryCard),
                    matching: find.byType(Image),
                  )
                  .evaluate()
                  .isNotEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('records-main-panel')), findsOneWidget);
        expect(find.byType(CloudGlassPanel), findsNothing);
        expect(find.byType(CloudGlassRowTile), findsNothing);
        expect(find.byType(JournalBookHeader), findsOneWidget);
        expect(find.byType(JournalSubBookCard), findsOneWidget);
        expect(find.byType(JournalMonthHeader), findsWidgets);
        expect(find.byType(JournalEntryCard), findsOneWidget);
        expect(find.byType(JournalMindMapCard), findsOneWidget);

        // Rich multi-line excerpt, cover image, weekday footer & quick bookmark toggle.
        expect(find.text('鸭川傍晚散步'), findsOneWidget);
        expect(find.textContaining('沿着鸭川河岸走过四条大桥'), findsOneWidget);
        expect(find.textContaining('星期'), findsWidgets);
        expect(find.text('京都篇'), findsOneWidget);
        expect(find.text('行程路线导图'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(JournalEntryCard),
            matching: find.byType(Image),
          ),
          findsOneWidget,
        );

        // Quick bookmark button toggles favorite right from the Journal card footer.
        final starBtn = find.byKey(
          const ValueKey('journal-star-旅途手记/鸭川傍晚散步.md'),
        );
        expect(starBtn, findsOneWidget);
        await tester.ensureVisible(starBtn);
        await tester.pumpAndSettle();
        await tester.tap(starBtn);
        await tester.pump();
        for (var i = 0; i < 60; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
          if (library.entries.isNotEmpty && library.entries.single.starred) {
            break;
          }
        }
        expect(find.byType(NoteEditorPage), findsNothing);
        final updatedEntries = await tester.runAsync(
          () => repo.entriesIn('旅途手记'),
        );
        expect(updatedEntries!.single.starred, isTrue);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '2) Writing title never shows dual blinking cursors: title focus blurs WebView, autoFocus yields to title, body focus unfocuses title, and Enter hands focus cleanly to body',
      (tester) async {
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.binding.setSurfaceSize(const Size(412, 890));

        final note = await tester.runAsync(() async {
          final created = await repo.createNote('', title: '');
          await library.refresh();
          return created;
        });

        await tester.pumpWidget(
          _wrapZh(
            NoteEditorPage(
              library: library,
              host: host,
              relativePath: note!.relativePath,
              autoFocus: true,
            ),
          ),
        );
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        final editorView = tester.widget<EditorView>(find.byType(EditorView));
        final jsCalls = <String>[];
        var nativeFocusReleased = 0;
        editorView.handle.ready = true;
        editorView.handle.run = (script) async => jsCalls.add('run:$script');
        editorView.handle.eval = (script) async => jsCalls.add('eval:$script');
        editorView.handle.releaseNativeFocus = () async {
          nativeFocusReleased++;
        };

        // Focus title TextField and type a title BEFORE WebView finishes initial ready push.
        final titleFieldFinder = find.byType(TextField).first;
        final titleWidget = tester.widget<TextField>(titleFieldFinder);
        final titleFocus = titleWidget.focusNode!;
        await tester.tap(titleFieldFinder);
        await tester.pump();
        await tester.enterText(titleFieldFinder, '今天的手记标题');
        await tester.pump();

        expect(titleFocus.hasFocus, isTrue);
        expect(
          jsCalls.any((c) => c.contains('window.recordingEditor.blur()')),
          isTrue,
          reason: 'Focusing title must blur body editor to prevent dual cursor',
        );
        expect(nativeFocusReleased, greaterThan(0));

        // Simulate WebView firing ready while user is still typing the title:
        // autoFocus MUST NOT steal focus back to body!
        jsCalls.clear();
        editorView.onMessage(const EditorMessage('ready', {}));
        await tester.pumpAndSettle();

        expect(titleFocus.hasFocus, isTrue);
        expect(
          jsCalls.any((c) => c.contains('window.recordingEditor.focus(')),
          isFalse,
          reason: 'autoFocus must not steal focus while user is editing title',
        );
        expect(
          jsCalls.any((c) => c.contains('window.recordingEditor.blur()')),
          isTrue,
          reason: 'ready push while title focused must ensure body stays blurred',
        );

        // User taps the body WebView -> WebView sends focus-change(true) -> title MUST unfocus immediately!
        editorView.onMessage(
          const EditorMessage('focus-change', {'focused': true}),
        );
        await tester.pump();
        expect(
          titleFocus.hasFocus,
          isFalse,
          reason: 'Tapping/focusing body editor must immediately unfocus title TextField',
        );

        // User taps back into title -> body gets blurred again; pressing Next/Enter moves cleanly to body start.
        jsCalls.clear();
        await tester.tap(titleFieldFinder);
        await tester.pump();
        expect(titleFocus.hasFocus, isTrue);
        expect(
          jsCalls.any((c) => c.contains('window.recordingEditor.blur()')),
          isTrue,
        );

        jsCalls.clear();
        await tester.testTextInput.receiveAction(TextInputAction.next);
        await tester.pump();
        expect(titleFocus.hasFocus, isFalse);
        expect(
          jsCalls.any((c) => c.contains('window.recordingEditor.focus("start")')),
          isTrue,
          reason: 'Submitting title should hand focus cleanly to body start',
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '3) Desktop opening a Book hides the top Books/Recent/Quick/Favorites segmented bar and restores it upon returning to root Books',
      (tester) async {
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.binding.setSurfaceSize(const Size(1280, 820));

        await tester.runAsync(() async {
          await repo.createNotebook('选题');
          await library.createMindMap(title: '合作一', bookPath: '选题');
          await library.refresh();
        });

        await tester.pumpWidget(_wrapZh(AppShell(library: library, host: host)));
        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
          if (find.text('选题').evaluate().isNotEmpty) break;
        }
        await tester.pumpAndSettle();

        // Root Books view displays the top segmented bar.
        expect(find.byKey(const ValueKey('home-section-pill')), findsOneWidget);
        expect(find.byKey(const ValueKey('home-tab-books')), findsOneWidget);
        expect(find.byKey(const ValueKey('home-tab-recent')), findsOneWidget);

        // Open the Book -> segmented bar must disappear on desktop too.
        await tester.tap(find.text('选题'));
        for (var i = 0; i < 60; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
          if (find.byType(JournalBookHeader).evaluate().isNotEmpty) break;
        }
        await tester.pumpAndSettle();

        expect(find.byType(JournalBookHeader), findsOneWidget);
        expect(find.byKey(const ValueKey('home-section-pill')), findsNothing);
        expect(find.byKey(const ValueKey('home-tab-books')), findsNothing);
        expect(find.byKey(const ValueKey('home-tab-recent')), findsNothing);
        expect(find.byKey(const ValueKey('home-tab-quick')), findsNothing);
        expect(find.byKey(const ValueKey('home-tab-starred')), findsNothing);
        expect(find.text('合作一'), findsOneWidget);

        // Clicking the breadcrumb '书本' returns to root Books and restores the segmented bar.
        await tester.tap(find.byKey(const ValueKey('crumb-root-books-drop')));
        for (var i = 0; i < 60; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
          if (find
              .byKey(const ValueKey('home-section-pill'))
              .evaluate()
              .isNotEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('home-section-pill')), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
