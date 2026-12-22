import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/annotations/annotation_store.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Text Annotations, Menu Cleanup, Compact Undo/Redo & Deeper Borders', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late _MemSettings settings;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('purenote-polish-');
      final fs = DirectoryVaultFs(root);
      repo = VaultRepository(fs);
      await repo.init();
      library = LibraryController(repo);
      server = VaultServer(fs);
      settings = _MemSettings(root.path);
      host = AppHost(
        library: library,
        settings: settings,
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
      server.stop();
      library.dispose();
      for (var i = 0; i < 6; i++) {
        if (!root.existsSync()) break;
        try {
          await root.delete(recursive: true);
          break;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    });

    Widget wrap(
      Widget child, {
      Brightness brightness = Brightness.light,
    }) {
      return MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: recordingTheme(brightness, accent: settings.accent),
        home: child,
      );
    }

    Future<void> setViewport(WidgetTester tester, Size size) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = size;
      await tester.binding.setSurfaceSize(size);
      addTearDown(() async {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        await tester.binding.setSurfaceSize(null);
      });
    }

    Future<void> pumpUntil(
      WidgetTester tester,
      bool Function() predicate, {
      int maxTicks = 60,
    }) async {
      for (var i = 0; i < maxTicks; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (predicate()) break;
      }
      await tester.pumpAndSettle();
    }

    testWidgets(
      '1) NoteEditorPage removes Jump Top/Bottom and Undo/Redo from 3-dot menu while keeping outer Top/Bottom buttons & compact rounded bottom Undo/Redo',
      (tester) async {
        await setViewport(tester, const Size(1100, 820));
        late String notePath;
        await tester.runAsync(() async {
          await repo.createNotebook('作文练习');
          final note = await repo.createNote('作文练习', title: '11.30练习');
          notePath = note.relativePath;
          final opened = await repo.readNote(notePath);
          await AnnotationStore(repo.fs).create(
            opened.id,
            'Students make better use of feedback',
            '这里可以替换为更地道的高级表达',
          );
          await library.refresh();
        });

        await tester.pumpWidget(
          wrap(
            NoteEditorPage(
              library: library,
              host: host,
              relativePath: notePath,
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find
              .byKey(const ValueKey('floating-format-toolbar'))
              .evaluate()
              .isNotEmpty,
        );

        // Outer top-bar Top/Bottom jump buttons MUST stay intact.
        expect(find.byKey(const ValueKey('editor-jump-top')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('editor-jump-bottom')),
          findsOneWidget,
        );

        // Compact rounded bottom-left Undo / Redo buttons exist with 28x28 circular footprint.
        final undoFinder = find.byKey(const ValueKey('toolbar-undo-btn'));
        final redoFinder = find.byKey(const ValueKey('toolbar-redo-btn'));
        expect(undoFinder, findsOneWidget);
        expect(redoFinder, findsOneWidget);
        expect(tester.getSize(undoFinder), const Size(28, 28));
        expect(tester.getSize(redoFinder), const Size(28, 28));
        final undoInk = tester.widget<InkWell>(undoFinder);
        final redoInk = tester.widget<InkWell>(redoFinder);
        expect(undoInk.customBorder, isA<CircleBorder>());
        expect(redoInk.customBorder, isA<CircleBorder>());

        // Toolbar annotations button displays live count badge ("1").
        final annBtn = find.byKey(const ValueKey('toolbar-annotations-btn'));
        expect(annBtn, findsOneWidget);
        expect(
          find.descendant(of: annBtn, matching: find.text('1')),
          findsOneWidget,
        );

        // Open top-right 3-dot overflow menu: Jump to Top/Bottom and Undo/Redo are removed.
        await tester.tap(find.byKey(const ValueKey('note-more-menu')));
        await tester.pumpAndSettle();
        expect(find.text('跳转到顶部'), findsNothing);
        expect(find.text('跳转到底部'), findsNothing);
        expect(find.text('撤销'), findsNothing);
        expect(find.text('重做'), findsNothing);
        // Remaining menu items stay accessible immediately without scrolling past removed clutter.
        expect(find.text('移动到……'), findsOneWidget);

        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '2) Deeper border tokens apply consistently across PaperPalette, CloudGlassPanel, Book cards and Journal Entry cards',
      (tester) async {
        final light = recordingTheme(Brightness.light).extension<PaperPalette>()!;
        final dark = recordingTheme(Brightness.dark).extension<PaperPalette>()!;

        // Pure Series Spec v1.0 §4.4 default Obsidian neutral hairline & divider tokens
        expect(light.hairline.toARGB32(), 0x2E767E8C);
        expect(light.hairlineStrong.toARGB32(), 0x4D767E8C);
        expect(light.menuBorder.toARGB32(), 0x94C1C5CD);
        expect(light.rowDivider.toARGB32(), 0x2E767E8C);
        expect(
          light.hairline.a,
          lessThan(0.65),
        );
        expect(
          light.menuBorder.a,
          lessThan(0.65),
        );
        expect(
          light.rowDivider.a,
          lessThan(0.25),
        );

        // Dark mode default Obsidian neutral rim tokens keep crisp low-alpha borders.
        expect(dark.hairline.toARGB32(), 0x24D8DEE8);
        expect(dark.hairlineStrong.toARGB32(), 0x3DD8DEE8);
        expect(dark.menuBorder.toARGB32(), 0x38B8C0CE);
        expect(dark.rowDivider.toARGB32(), 0x24D8DEE8);
        expect(dark.hairline.a, lessThan(0.25));

        // Verify CloudGlassPanel, PaperHardcoverBookCard, JournalSubBookCard and JournalEntryCard render cleanly with deeper borders.
        final now = DateTime(2026, 11, 30, 21, 0);
        final book = NotebookInfo(
          name: '作文练习',
          count: 2,
          modified: now,
        );
        final entry = EntryInfo(
          relativePath: '作文练习/11.30练习.md',
          fileName: '11.30练习.md',
          notebook: '作文练习',
          title: '11.30练习',
          preview: 'Students make better use of feedback.',
          modified: now,
          created: now,
          starred: false,
          kind: EntryKind.markdown,
        );

        await setViewport(tester, const Size(780, 900));
        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    const CloudGlassPanel(
                      child: Padding(
                        padding: EdgeInsets.all(12),
                        child: Text('书本与记录面板'),
                      ),
                    ),
                    const SizedBox(height: 12),
                    PaperHardcoverBookCard(
                      title: '精装书本',
                      countLabel: '2 篇笔记',
                      modifiedLabel: '11-30',
                      spineColor: const Color(0xFF111827),
                      onTap: () {},
                      onLongPress: () {},
                      onSecondaryTapDown: (_) {},
                    ),
                    const SizedBox(height: 12),
                    JournalSubBookCard(
                      book: book,
                      subtitle: '2 篇笔记',
                      chinese: true,
                      onTap: () {},
                      onMenu: () {},
                    ),
                    JournalEntryCard(
                      entry: entry,
                      fs: repo.fs,
                      chinese: true,
                      onTap: () {},
                      onToggleStar: () {},
                      onMenu: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('书本与记录面板'), findsOneWidget);
        expect(find.text('精装书本'), findsOneWidget);
        expect(find.text('作文练习'), findsOneWidget);
        expect(find.text('11.30练习'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
