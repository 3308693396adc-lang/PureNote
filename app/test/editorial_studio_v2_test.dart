import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/calendar/calendar_event.dart';
import 'package:recording/editor/editor_view.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/l10n/app_text.dart';
import 'package:recording/l10n/ui_text.dart';
import 'package:recording/model/library_item.dart';
import 'package:recording/model/visual_identity.dart';
import 'package:recording/projects/chat_store.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/theme/glass_surface.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/ui/ai_writing_settings_page.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/book_navigation.dart';
import 'package:recording/ui/calendar_event_page.dart';
import 'package:recording/ui/calendar_page.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/ui/developer_settings_page.dart';
import 'package:recording/ui/file_page.dart';
import 'package:recording/ui/focus_page.dart';
import 'package:recording/ui/home_page.dart';
import 'package:recording/ui/note_editor_page.dart';
import 'package:recording/ui/note_image_viewer.dart';
import 'package:recording/ui/scan_page.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/ui/trash_page.dart';
import 'package:recording/ui/visual_identity_picker.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

void main() {
  group('Warm Paper & Amber Ink Editorial Studio v2 Architecture', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late AppSettings settings;
    late VaultServer server;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('editorial-v2-test-');
      repo = VaultRepository(DirectoryVaultFs(root));
      library = LibraryController(repo);
      settings = AppSettings(vaultPath: root.path, language: 'zh');
      server = VaultServer(repo.fs);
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
      for (var i = 0; i < 5; i++) {
        if (!root.existsSync()) return;
        try {
          await root.delete(recursive: true);
          return;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 60));
        }
      }
    });

    Widget buildApp(
      Widget home, {
      Brightness brightness = Brightness.light,
      double textScale = 1.0,
      Locale locale = const Locale('zh'),
    }) {
      return MaterialApp(
        locale: locale,
        supportedLocales: const [Locale('zh'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: recordingTheme(brightness, accent: settings.accent),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        ),
        home: home,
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

    Future<void> pumpShell(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 550));
    }

    testWidgets(
      'Unified desktop capsule header, CloudGlassPanel records list and row tiles render cleanly without duplicate navigation',
      (tester) async {
        await setViewport(tester, const Size(1366, 860));
        await tester.runAsync(() async {
          await repo.createNotebook('编辑室诗集');
          final note = await repo.createNote('', title: '琥珀纸墨随笔');
          final opened = await repo.readNote(note.relativePath);
          await repo.saveNote(
            relativePath: note.relativePath,
            title: '琥珀纸墨随笔',
            html: '<p>温润宣纸画布上的第一段正文摘要，用于检验信笺卡片多行排版。</p>',
            starred: false,
            expectedHash: opened.hash,
          );
          await library.refresh();
        });

        await tester.pumpWidget(
          buildApp(AppShell(library: library, host: host)),
        );
        await pumpShell(tester);

        // Pure top-right controls + Books-first default + strict Books/Quick isolation without drawer or mobile LiquidDock
        expect(find.byType(RecordingBrandMark), findsNothing);
        expect(find.byKey(const ValueKey('shell-menu-btn')), findsNothing);
        expect(find.byKey(const ValueKey('top-search-btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('nav-assistant')), findsOneWidget);
        expect(find.byKey(const ValueKey('top-settings-btn')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('desktop-workspace-pill')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('studio-desktop-sidebar')),
          findsNothing,
        );
        expect(find.byType(LiquidDock), findsNothing);
        expect(
          find.byKey(const ValueKey('home-section-pill')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('records-main-panel')),
          findsOneWidget,
        );
        expect(find.byType(PaperHardcoverBookCard), findsOneWidget);
        expect(find.byType(CloudGlassPanel), findsNothing);
        expect(library.section, 'all');
        expect(find.text('编辑室诗集'), findsOneWidget);
        expect(find.text('琥珀纸墨随笔'), findsNothing);

        await tester.tap(find.byKey(const ValueKey('home-tab-recent')));
        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
          if (library.section == 'recent' &&
              library.items.any((i) => i.title == '琥珀纸墨随笔')) {
            break;
          }
        }
        await pumpShell(tester);
        expect(find.byType(CloudGlassPanel), findsWidgets);
        expect(find.byType(CloudGlassRowTile), findsWidgets);
        expect(find.text('琥珀纸墨随笔'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('home-tab-quick')));
        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
          if (library.items.any((i) => i.title == '琥珀纸墨随笔')) break;
        }
        await pumpShell(tester);
        expect(find.text('编辑室诗集'), findsNothing);
        expect(find.text('琥珀纸墨随笔'), findsOneWidget);
        expect(find.textContaining('温润宣纸画布上的第一段正文摘要'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'NoteEditorPage renders centered Xuan-paper sheet, save capsule and floating formatting island',
      (tester) async {
        await setViewport(tester, const Size(1280, 820));
        final entry = await tester.runAsync(() async {
          await repo.createNotebook('手稿集');
          final created = await repo.createNote('手稿集', title: '第一章草稿');
          await library.refresh();
          return created;
        });

        await tester.pumpWidget(
          buildApp(
            NoteEditorPage(
              library: library,
              host: host,
              relativePath: entry!.relativePath,
            ),
          ),
        );
        for (var i = 0; i < 25; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('xuan-paper-sheet')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('editor-save-capsule')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('floating-format-toolbar')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'AiPanel collapsible history drawer, welcome view and floating input pod',
      (tester) async {
        await setViewport(tester, const Size(1280, 820));

        await tester.pumpWidget(
          buildApp(Scaffold(body: AiPanel(host: host, onClose: () {}))),
        );
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('ai-history-drawer')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('ai-welcome-view')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('ai-floating-input-pod')),
          findsOneWidget,
        );

        // Collapse and re-open the desktop history drawer
        await tester.tap(
          find.byKey(const ValueKey('ai-history-drawer-toggle')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('ai-history-drawer')), findsNothing);

        await tester.tap(
          find.byKey(const ValueKey('ai-history-drawer-toggle')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('ai-history-drawer')), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Edge case: empty vault at 320dp narrow screen with 1.45x text scale renders shell, focus dial, calendar and trash cleanly',
      (tester) async {
        await setViewport(tester, const Size(320, 680));
        await tester.runAsync(() => library.refresh());

        await tester.pumpWidget(
          buildApp(
            AppShell(library: library, host: host),
            brightness: Brightness.dark,
            textScale: 1.45,
          ),
        );
        await pumpShell(tester);
        expect(tester.takeException(), isNull);

        // Focus chronometer dial at narrow screen + large text
        await tester.runAsync(() async {
          await tester.pumpWidget(
            buildApp(
              FocusPage(host: host),
              brightness: Brightness.dark,
              textScale: 1.45,
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 120));
        });
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('focus-chronometer-dial')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // Calendar & Trash pages at narrow screen + large text
        await tester.pumpWidget(
          buildApp(
            CalendarPage(
              controller: library.calendar,
              settings: settings,
            ),
            textScale: 1.45,
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await pumpShell(tester);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(
          buildApp(TrashPage(library: library), textScale: 1.45),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await pumpShell(tester);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Gallery split-shelf supports trailing Book reorder when Notes exist, and Compact List preserves V1 mixed Book/Note ordering',
      (tester) async {
        await setViewport(tester, const Size(1280, 860));
        late EntryInfo note;
        await tester.runAsync(() async {
          await repo.init();
          await repo.createNotebook('甲卷');
          await repo.createNotebook('乙卷');
          note = await repo.createNote('', title: '序章手札');
          await repo.reorder('', [note.relativePath, '甲卷', '乙卷']);
          await library.setSection('all');
        });

        await tester.pumpWidget(
          buildApp(AppShell(library: library, host: host)),
        );
        await pumpShell(tester);

        // Root Books tab isolates Books while supporting trailing Book reorder;
        // inside a Book, mixed sub-Book/Note V1 ordering is preserved.
        final tailSlotFinder = find.ancestor(
          of: find.byKey(ValueKey('insert-${library.items.length}')),
          matching: find.byType(DragTarget<LibraryItem>),
        );
        expect(tailSlotFinder, findsOneWidget);

        final bookA = library.items
            .firstWhere((item) => item.isBook && item.path == '甲卷');
        final tailTarget = tester.widget<DragTarget<LibraryItem>>(
          tailSlotFinder,
        );
        await tester.runAsync(() async {
          tailTarget.onAcceptWithDetails?.call(
            DragTargetDetails<LibraryItem>(data: bookA, offset: Offset.zero),
          );
          for (var i = 0; i < 40; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
            if (library.items.isNotEmpty && library.items.first.path == '乙卷') {
              break;
            }
          }
        });
        await pumpShell(tester);

        expect(
          library.items.map((item) => item.path).toList(),
          ['乙卷', '甲卷'],
        );

        await tester.runAsync(() async {
          await repo.createNotebook('子卷', parent: '乙卷');
          final innerNote = await repo.createNote('乙卷', title: '内篇手札');
          await repo.reorder('乙卷', [innerNote.relativePath, '乙卷/子卷']);
          await library.openBook('乙卷');
        });
        await pumpShell(tester);

        expect(tester.takeException(), isNull);
        final noteY = tester.getTopLeft(find.text('内篇手札')).dy;
        final subBookY = tester.getTopLeft(
          find.descendant(
            of: find.byKey(const ValueKey('乙卷/子卷')),
            matching: find.text('子卷'),
          ),
        ).dy;
        expect(noteY, lessThan(subBookY));

        await tester.runAsync(() => library.setSection('quick'));
        await pumpShell(tester);
        expect(
          library.items.map((item) => item.path).toList(),
          [note.relativePath],
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Quick Scan Insert Image creates a Note with persisted vault image at root and inside a Book',
      (tester) async {
        await setViewport(tester, const Size(1280, 820));
        await tester.runAsync(() async {
          await repo.init();
          await library.refresh();
        });

        final homeKey = GlobalKey<HomePageState>();
        await tester.pumpWidget(
          buildApp(HomePage(key: homeKey, library: library, host: host)),
        );
        await pumpShell(tester);

        final png = Uint8List.fromList(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=',
          ),
        );

        await tester.runAsync(() async {
          unawaited(
            homeKey.currentState!.handleQuickScanResult(
              ScanResult.image(png, png),
            ),
          );
          for (var i = 0; i < 30; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            if ((await repo.entriesIn('')).isNotEmpty) break;
          }
        });
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }

        final createdEntries = await tester.runAsync(() => repo.entriesIn(''));
        expect(createdEntries, hasLength(1));
        final savedNote = await tester.runAsync(
          () => repo.readNote(createdEntries!.single.relativePath),
        );
        expect(savedNote!.markdown, contains('assets/'));
        final assetFiles = await tester.runAsync(
          () => repo.fs.list('assets'),
        );
        expect(assetFiles!.length, greaterThanOrEqualTo(2));
        expect(find.byType(NoteEditorPage), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Standard 1024px desktop keeps AI history drawer, sidebar root Books accepts drops, sub-book shows actions and short collapsed sidebar never overflows',
      (tester) async {
        await setViewport(tester, const Size(1024, 768));
        late EntryInfo subNote;
        await tester.runAsync(() async {
          await repo.init();
          await repo.createNotebook('学术卷');
          subNote = await repo.createNote('学术卷', title: '可拖回根目录笔记');
          await library.openBook('学术卷');
          await library.refresh();
        });

        await tester.pumpWidget(
          buildApp(AppShell(library: library, host: host)),
        );
        await pumpShell(tester);

        // Opened sub-book hides the root top segmented bar and exposes Book Actions button
        expect(
          find.byKey(const ValueKey('home-section-pill')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('current-book-actions')),
          findsOneWidget,
        );

        // Dragging sub-book note onto breadcrumb 'Books' moves it back to vault root ''
        final rootDrop = tester.widget<DragTarget<LibraryItem>>(
          find.byKey(const ValueKey('crumb-root-books-drop')),
        );
        final item = LibraryItem.note(subNote);
        expect(
          rootDrop.onWillAcceptWithDetails?.call(
            DragTargetDetails<LibraryItem>(data: item, offset: Offset.zero),
          ),
          isTrue,
        );
        await tester.runAsync(() async {
          rootDrop.onAcceptWithDetails?.call(
            DragTargetDetails<LibraryItem>(data: item, offset: Offset.zero),
          );
          for (var i = 0; i < 40; i++) {
            final entries = await repo.entriesIn('');
            if (entries.any((entry) => entry.title == '可拖回根目录笔记')) break;
            await Future<void>.delayed(const Duration(milliseconds: 30));
          }
        });
        await pumpShell(tester);
        final rootNotes = await tester.runAsync(() => repo.entriesIn(''));
        expect(
          rootNotes!.any((entry) => entry.title == '可拖回根目录笔记'),
          isTrue,
        );

        // Switch to AI Assistant via top-right icon at 1024x768: full-width AI opens history drawer cleanly and toggles smoothly
        await tester.tap(find.byKey(const ValueKey('nav-assistant')));
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
        }
        await pumpShell(tester);
        final toggleFinder = find.byKey(
          const ValueKey('ai-history-drawer-toggle'),
        );
        expect(toggleFinder, findsOneWidget);
        expect(find.byKey(const ValueKey('ai-history-drawer')), findsOneWidget);
        await tester.tap(toggleFinder);
        await pumpShell(tester);
        expect(find.byKey(const ValueKey('ai-history-drawer')), findsNothing);
        await tester.tap(toggleFinder);
        await pumpShell(tester);
        expect(find.byKey(const ValueKey('ai-history-drawer')), findsOneWidget);

        // Short desktop window (1024x300) renders capsule shell cleanly with zero overflow
        await setViewport(tester, const Size(1024, 300));
        await tester.pump();
        await pumpShell(tester);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'NoteEditorPage floating toolbar prevents focus theft and syncs Markdown source mode round-trip',
      (tester) async {
        await setViewport(tester, const Size(1200, 800));
        final entry = await tester.runAsync(() async {
          await repo.init();
          final created = await repo.createNote('', title: '源码双向切换');
          final snap = await repo.readNote(created.relativePath);
          await repo.saveNote(
            relativePath: created.relativePath,
            expectedHash: snap.hash,
            title: '源码双向切换',
            html: '<p>初始可视化段落</p>',
            starred: false,
          );
          await library.refresh();
          return created;
        });

        await tester.pumpWidget(
          buildApp(
            NoteEditorPage(
              library: library,
              host: host,
              relativePath: entry!.relativePath,
            ),
          ),
        );
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        // Floating toolbar must wrap buttons in non-focusable Focus scope so WebView selection survives
        final focusGuards = tester
            .widgetList<Focus>(
              find.ancestor(
                of: find.byKey(const ValueKey('floating-format-toolbar')),
                matching: find.byType(Focus),
              ),
            )
            .where(
              (f) =>
                  f.canRequestFocus == false &&
                  f.descendantsAreFocusable == false,
            );
        expect(focusGuards, isNotEmpty);

        // Switch to Markdown source mode and back
        await tester.tap(find.byTooltip('更多操作'));
        await tester.pumpAndSettle();
        final sourceItem = find.byKey(const ValueKey('menu-toggle-source'));
        await tester.ensureVisible(sourceItem);
        await tester.tap(sourceItem);
        await tester.pumpAndSettle();
        expect(find.textContaining('初始可视化段落'), findsOneWidget);

        await tester.tap(find.byTooltip('更多操作'));
        await tester.pumpAndSettle();
        final visualItem = find.byKey(const ValueKey('menu-toggle-source'));
        await tester.ensureVisible(visualItem);
        await tester.tap(visualItem);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('xuan-paper-sheet')), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Non-empty TrashPage, CalendarEventPage, SpeechModelPage and AiWritingSettingsPage localize eyebrows and avoid 320dp 1.45x overflow',
      (tester) async {
        await setViewport(tester, const Size(320, 680));
        await tester.runAsync(() async {
          await repo.init();
          final doomed = await repo.createNote('', title: '待恢复长标题测试手稿记录');
          await repo.trashEntry(doomed.relativePath);
          await library.refresh();
        });

        // 1. Non-empty TrashPage at 320dp + 1.45x text scale
        await tester.pumpWidget(
          buildApp(TrashPage(library: library), textScale: 1.45),
        );
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await pumpShell(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('归档与恢复'), findsOneWidget);
        expect(find.text('ARCHIVE & RECOVERY'), findsNothing);

        // 2. CalendarEventPage in zh locale at 320dp + 1.45x
        await tester.pumpWidget(
          buildApp(
            CalendarEventPage(
              controller: library.calendar,
              day: CalendarDay(2026, 11, 13),
            ),
            textScale: 1.45,
          ),
        );
        await pumpShell(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('岁时日程'), findsOneWidget);
        expect(find.text('ALMANAC SCHEDULE'), findsNothing);
        expect(find.textContaining('日期：2026-11-13'), findsOneWidget);

        // 3. DeveloperSettingsPage at 320dp + 1.45x (SpeechModelPage removed)
        await tester.pumpWidget(
          buildApp(DeveloperSettingsPage(host: host), textScale: 1.45),
        );
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await pumpShell(tester);
        expect(tester.takeException(), isNull);
        expect(find.text('开发者选项与说明'), findsOneWidget);
        expect(find.text('本地声学引擎'), findsNothing);
        expect(find.textContaining('录音'), findsNothing);

        // 4. AiWritingSettingsPage at 320dp + 1.45x
        await tester.pumpWidget(
          buildApp(AiWritingSettingsPage(host: host), textScale: 1.45),
        );
        await pumpShell(tester);
        expect(tester.takeException(), isNull);
        final settingsScroll = find.descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        ).first;
        await tester.scrollUntilVisible(find.text('笔调与行文偏好'), 180,
          scrollable: settingsScroll);
        await tester.pumpAndSettle();
        expect(find.text('笔调与行文偏好'), findsOneWidget);
        expect(find.text('录音提炼提示词'), findsNothing);
        expect(find.text('EDITORIAL VOICE & TONE'), findsNothing);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Round 2: Calendar Almanac masthead, high-craft display dialog, and CalendarEventPage stationery validation & delete flow',
      (tester) async {
        await setViewport(tester, const Size(960, 780));
        await tester.runAsync(() async {
          await repo.init();
          await library.refresh();
        });

        await tester.pumpWidget(
          buildApp(
            CalendarPage(controller: library.calendar, settings: settings),
          ),
        );
        for (var i = 0; i < 30 && library.calendar.loading; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await pumpShell(tester);
        expect(tester.takeException(), isNull);

        // Editorial Almanac masthead & quick-add entry
        expect(
          find.byKey(const ValueKey('calendar-almanac-masthead')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('almanac-quick-add')), findsOneWidget);
        expect(find.text('今日岁时历'), findsOneWidget);

        // High-craft typography & layout dialog
        await tester.tap(find.byTooltip('日历显示设置'));
        await pumpShell(tester);
        expect(
          find.byKey(const ValueKey('calendar-display-dialog')),
          findsOneWidget,
        );
        expect(find.text('版式与字号设置'), findsOneWidget);
        expect(find.byType(Slider), findsNWidgets(2));
        await tester.tap(find.text('完成'));
        await pumpShell(tester);

        // Open CalendarEventPage via quick-add button in masthead
        await tester.tap(find.byKey(const ValueKey('almanac-quick-add')));
        await pumpShell(tester);
        expect(
          find.byKey(const ValueKey('calendar-event-stationery')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('event-date-plaque')), findsOneWidget);

        // Empty title validation prevents saving
        await tester.tap(find.byKey(const ValueKey('event-save-capsule')));
        await pumpShell(tester);
        expect(find.text('请输入日程标题'), findsOneWidget);

        // Fill title, switch to Weekly repeat, and save
        await tester.enterText(
          find.byKey(const ValueKey('event-title')),
          '编辑室晨会复盘',
        );
        await tester.enterText(
          find.byKey(const ValueKey('event-note')),
          '核对稿件排期与版式',
        );
        final weeklyBtn = find.byKey(const ValueKey('event-repeat-weekly'));
        await tester.ensureVisible(weeklyBtn);
        await tester.tap(weeklyBtn);
        await pumpShell(tester);

        final saveBtn = find.byKey(const ValueKey('event-save-capsule'));
        await tester.ensureVisible(saveBtn);
        await tester.runAsync(() => tester.tap(saveBtn));
        for (
          var i = 0;
          i < 40 && library.calendar.snapshot.events.isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await pumpShell(tester);

        // Masthead updates with pending event; tap event to edit & delete via top capsule
        expect(find.text('编辑室晨会复盘'), findsOneWidget);
        await tester.tap(find.text('编辑室晨会复盘'));
        await pumpShell(tester);
        final deleteBtn = find.byKey(const ValueKey('event-delete-button'));
        expect(deleteBtn, findsOneWidget);
        await tester.tap(deleteBtn);
        await pumpShell(tester);
        await tester.runAsync(() => tester.tap(find.text('整个系列')));
        for (
          var i = 0;
          i < 40 && library.calendar.snapshot.events.isNotEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await pumpShell(tester);
        expect(find.text('编辑室晨会复盘'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Round 2: BookPickerPage renders 3D spine cards, breadcrumb hierarchy, inline New Book creation and preserves return contract',
      (tester) async {
        await setViewport(tester, const Size(820, 720));
        await tester.runAsync(() async {
          await repo.init();
          await repo.createNotebook('医案集');
          await repo.createNotebook('心内科', parent: '医案集');
          await library.refresh();
        });

        String? pickedResult;
        await tester.pumpWidget(
          buildApp(
            Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () async {
                      pickedResult = await pickBook(context, repo: repo);
                    },
                    child: const Text('打开目录选择'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.runAsync(() => tester.tap(find.text('打开目录选择')));
        for (
          var i = 0;
          i < 40 && find.text('书斋归档目录').evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        expect(find.text('书斋归档目录'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('book-picker-breadcrumbs')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('book-picker-confirm-dock')),
          findsOneWidget,
        );

        // Drill into 医案集 -> 心内科
        final topBook = find.byKey(const ValueKey('book-picker-item-医案集'));
        expect(topBook, findsOneWidget);
        await tester.tap(topBook);
        await tester.pumpAndSettle();

        final subBook = find.byKey(const ValueKey('book-picker-item-医案集/心内科'));
        expect(subBook, findsOneWidget);
        await tester.tap(subBook);
        await tester.pumpAndSettle();

        // Create inline sub-book inside 医案集/心内科
        await tester.runAsync(
          () => tester.tap(find.byKey(const ValueKey('book-picker-new-book'))),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('book-picker-new-book-input')),
          '导管室笔记',
        );
        await tester.runAsync(() => tester.tap(find.text('创建')));
        for (
          var i = 0;
          i < 60 &&
              find.text('医案集 › 心内科 › 导管室笔记').evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(find.text('医案集 › 心内科 › 导管室笔记'), findsOneWidget);

        // Confirm current destination ('选择此 Book' in zh)
        await tester.tap(find.text('选择此 Book'));
        await tester.pumpAndSettle();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        expect(pickedResult, '医案集/心内科/导管室笔记');

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Round 2: RestrictedDocxPage, BinaryFilePage and NoteImageViewer darkroom lightbox render localized stationery & zoom controls',
      (tester) async {
        await setViewport(tester, const Size(960, 1080));
        // Valid 1x1 transparent PNG
        final png1x1 = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
        );
        await tester.runAsync(() async {
          await repo.init();
          final imgFile = File('${root.path}/attachments/diagram.png');
          await imgFile.parent.create(recursive: true);
          await imgFile.writeAsBytes(png1x1);
        });

        final now = DateTime(2026, 11, 13, 9, 30);
        final docxEntry = EntryInfo(
          notebook: '',
          relativePath: '受保护文稿.docx',
          fileName: '受保护文稿.docx',
          kind: EntryKind.docx,
          title: '受保护文稿',
          modified: now,
          created: now,
          starred: false,
        );
        const emptyRestrictedDoc = OpenDocument(
          restricted: true,
          reasons: ['Contains equations. Opened read-only to preserve content.'],
          preview: '',
        );

        // 1. RestrictedDocxPage in Chinese locale: localized empty preview & reasons
        await tester.pumpWidget(
          buildApp(
            RestrictedDocxPage(
              library: library,
              entry: docxEntry,
              document: emptyRestrictedDoc,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('restricted-docx-stationery')),
          findsOneWidget,
        );
        expect(find.text('只读馆藏保护'), findsOneWidget);
        expect(find.text('馆藏结构保护'), findsOneWidget);
        expect(find.text('没有可预览的正文。'), findsOneWidget);
        expect(find.text('No content available to preview.'), findsNothing);
        expect(find.text('包含公式，为避免丢失内容，只读打开'), findsOneWidget);

        // 2. BinaryFilePage -> tap image -> NoteImageViewer darkroom lightbox
        await tester.pumpWidget(
          buildApp(
            BinaryFilePage(
              fs: repo.fs,
              relativePath: 'attachments/diagram.png',
              kind: EntryKind.image,
              title: '心电图原件.png',
            ),
          ),
        );
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('binary-file-stationery')),
          findsOneWidget,
        );
        expect(find.text('暗房看图灯箱'), findsOneWidget);

        // Open lightbox via fullscreen button
        await tester.tap(find.byIcon(Icons.fullscreen_rounded));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('lightbox-meta-capsule')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('lightbox-zoom-island')),
          findsOneWidget,
        );
        expect(find.textContaining('1 × 1'), findsOneWidget);
        expect(find.text('100%'), findsOneWidget);

        // Zoom in -> 150%, Fit to screen -> 100%, Escape -> pop back to BinaryFilePage
        await tester.tap(find.byIcon(Icons.add_rounded));
        await tester.pumpAndSettle();
        expect(find.text('150%'), findsOneWidget);

        await tester.tap(find.byIcon(Icons.fit_screen));
        await tester.pumpAndSettle();
        expect(find.text('100%'), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('lightbox-zoom-island')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('binary-file-stationery')),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Round 2: full-site zh/en labels, VisualIdentityPicker and SettingsPage render naturally',
      (tester) async {
        await setViewport(tester, const Size(1100, 760));
        await tester.runAsync(() async {
          await repo.init();
          await library.refresh();
        });

        // Verify English sweep labels
        await tester.pumpWidget(
          buildApp(
            const Scaffold(
              body: Column(
                children: [
                  UiText('HARDCOVER EDITION PREVIEW'),
                  UiText('LOCAL-FIRST STUDIO'),
                  UiText('荧光定位'),
                  UiText('导出 Word'),
                  UiText('已提炼'),
                  UiText('Drag to reorder or move into a Book'),
                ],
              ),
            ),
            locale: const Locale('en'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('HARDCOVER EDITION PREVIEW'), findsOneWidget);
        expect(find.text('LOCAL-FIRST STUDIO'), findsOneWidget);
        expect(find.text('Highlight Match'), findsOneWidget);
        expect(find.text('Export Word'), findsOneWidget);
        expect(find.text('Summarized'), findsOneWidget);
        expect(
          find.text('Drag to reorder or move into a Book'),
          findsOneWidget,
        );

        // Verify Chinese sweep labels + VisualIdentityPicker & SettingsPage
        await tester.pumpWidget(
          buildApp(
            VisualIdentityPicker(
              repo: repo,
              notebook: '',
              initial: const VisualChoice(VisualIdentity()),
              isNotebook: true,
            ),
            locale: const Locale('zh'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('精装书封预览'), findsOneWidget);
        expect(find.text('HARDCOVER EDITION PREVIEW'), findsNothing);

        await tester.pumpWidget(
          buildApp(SettingsPage(host: host), locale: const Locale('zh')),
        );
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await pumpShell(tester);
        expect(find.text('外观'), findsOneWidget);
        expect(find.text('自定义网盘同步'), findsOneWidget);
        final settingsScroll = find
            .descendant(
              of: find.byType(SettingsPage),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          find.text('AI'),
          200,
          scrollable: settingsScroll,
        );
        expect(find.text('AI'), findsOneWidget);
        expect(find.text('主页寄语'), findsNothing);
        expect(find.text('LOCAL-FIRST STUDIO'), findsNothing);
        expect(find.text('Recording'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Review Regression: RestrictedDocxPage copy refreshes library and TextFilePage disk conflict clears dirty state',
      (tester) async {
        await setViewport(tester, const Size(960, 900));
        await tester.runAsync(() async {
          await repo.init();
          await repo.fs.writeBytesAtomic(
            '原始公文.docx',
            Uint8List.fromList([0x50, 0x4B, 0x03, 0x04]),
          );
          await repo.fs.writeStringAtomic('notes/plain.txt', '初版磁盘内容');
          await library.setSection('quick');
        });

        final now = DateTime(2026, 11, 13, 10, 0);
        final docxEntry = EntryInfo(
          notebook: '',
          relativePath: '原始公文.docx',
          fileName: '原始公文.docx',
          kind: EntryKind.docx,
          title: '原始公文',
          modified: now,
          created: now,
          starred: false,
        );
        final restrictedDoc = OpenDocument(
          restricted: true,
          reasons: const ['Contains equations. Opened read-only to preserve content.'],
          preview: '只读预览段落',
          bytes: Uint8List.fromList([0x50, 0x4B, 0x03, 0x04]),
        );

        await tester.pumpWidget(
          buildApp(
            RestrictedDocxPage(
              library: library,
              entry: docxEntry,
              document: restrictedDoc,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.runAsync(() => tester.tap(find.text('复制一份')));
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
          if (library.entries.any((e) => e.relativePath == '原始公文-Copy.docx')) {
            break;
          }
        }
        await tester.pumpAndSettle();
        expect(
          library.entries.any((e) => e.relativePath == '原始公文-Copy.docx'),
          isTrue,
        );

        // TextFilePage: SaveConflict -> choose Use Disk Version ('保留磁盘') -> clears dirty state
        await tester.runAsync(() async {
          await tester.pumpWidget(
            buildApp(
              TextFilePage(library: library, relativePath: 'notes/plain.txt'),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 80));
        });
        await tester.pumpAndSettle();
        expect(find.text('初版磁盘内容'), findsOneWidget);

        await tester.enterText(find.byType(TextField), '本地未保存草稿');
        await tester.pump();
        expect(find.text('未保存'), findsOneWidget);

        // Simulate external modification on disk
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await repo.fs.writeStringAtomic('notes/plain.txt', '外部更新后的磁盘文本');
        });

        await tester.pump(const Duration(milliseconds: 750));
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(find.text('文件已被其他程序修改'), findsOneWidget);

        await tester.runAsync(() => tester.tap(find.text('保留磁盘')));
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(find.text('外部更新后的磁盘文本'), findsOneWidget);
        expect(find.text('已保存'), findsOneWidget);
        expect(find.text('未保存'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Review Regression: 320dp 1.45x narrow accessibility layout on BookPickerPage (deep excluded fallback) & NoteImageViewer (WebP/JPEG dimensions)',
      (tester) async {
        await setViewport(tester, const Size(320, 680));
        await tester.runAsync(() async {
          await repo.init();
          await repo.createNotebook('医学');
          await repo.createNotebook('内科学', parent: '医学');
          await repo.createNotebook('心内科', parent: '医学/内科学');
          await repo.createNotebook('人文集');
          await library.refresh();
        });
        final allBooks = await tester.runAsync(() => repo.allNotebooks());

        String? picked;
        await tester.pumpWidget(
          buildApp(
            Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () async {
                    picked = await Navigator.push<String>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => BookPickerPage(
                          repo: repo,
                          books: allBooks!,
                          initial: '医学/内科学/心内科',
                          excluded: '医学',
                        ),
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
            textScale: 1.45,
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        // Deeply nested excluded initial path falls back all the way to root ''
        expect(find.text('选择根目录'), findsOneWidget);
        await tester.tap(find.text('选择根目录'));
        await tester.pumpAndSettle();
        expect(picked, '');

        // Construct VP8X WebP header with 1920x1080 dimensions (width-1 = 1919 = 0x00077F, height-1 = 1079 = 0x000437)
        final webpBytes = Uint8List.fromList([
          0x52, 0x49, 0x46, 0x46, 0x24, 0x00, 0x00, 0x00, // RIFF
          0x57, 0x45, 0x42, 0x50, // WEBP
          0x56, 0x50, 0x38, 0x58, 0x0A, 0x00, 0x00, 0x00, // VP8X
          0x00, 0x00, 0x00, 0x00, // flags
          0x7F, 0x07, 0x00, // width - 1 = 1919 -> 1920
          0x37, 0x04, 0x00, // height - 1 = 1079 -> 1080
        ]);
        await tester.pumpWidget(
          buildApp(
            NoteImageViewer(
              bytes: webpBytes,
              title: '超长医学高清彩色解剖图谱扫描原件_2026.webp',
            ),
            textScale: 1.45,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('1920 × 1080'), findsOneWidget);

        // Construct JPEG stream with standalone 2-byte RST0 (0xFF 0xD0) before SOF0 (3840x2160)
        final jpegBytes = Uint8List.fromList([
          0xFF, 0xD8, // SOI
          0xFF, 0xD0, // Standalone 2-byte marker (previously broke dimension probing!)
          0xFF, 0xC0, 0x00, 0x11, 0x08, // SOF0 length=17, precision=8
          0x08, 0x70, // height = 2160
          0x0F, 0x00, // width = 3840
          0x03, 0x01, 0x11, 0x00, 0x02, 0x11, 0x00, 0x03, 0x11, 0x00,
          0xFF, 0xD9,
        ]);
        await tester.pumpWidget(
          buildApp(
            NoteImageViewer(
              bytes: jpegBytes,
              title: '4K_RST_Marker_Scan.jpg',
            ),
            textScale: 1.45,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('3840 × 2160'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Review Regression: FocusPage preset minutes and multiline KB/Analytics/Transfer strings localize cleanly in zh and en',
      (tester) async {
        await setViewport(tester, const Size(1024, 800));
        await tester.runAsync(() async {
          await repo.init();
          await library.refresh();
        });

        await tester.pumpWidget(
          buildApp(FocusPage(host: host), locale: const Locale('zh')),
        );
        for (var i = 0; i < 8; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }
        await pumpShell(tester);
        expect(find.text('25 分钟'), findsWidgets);
        expect(find.text('45 分钟'), findsOneWidget);
        expect(find.text('60 分钟'), findsOneWidget);
        expect(find.text('25 min'), findsNothing);

        const samplePrompts = [
          AppText.chat,
          AppText.exportWord,
          'No materials',
          'Searchable passages: 18 · Chapters: 4 · Knowledge points: 12 · Version 2',
          'Tables: 3 · Figures / formulas: 5 · All linked to source pages',
          'Only the derived knowledge base, knowledge points and search index are removed. Original PDFs and reading notes are unaffected. The removed index is archived in Trash and can be rebuilt later.',
          'Existing conflicting content will be moved to Trash before the ZIP version is restored. Export the current vault first for a backup.',
          'These textbooks have no knowledge bases. Learning analysis uses knowledge points and actual learning evidence; mastery is never invented.',
        ];

        await tester.pumpWidget(
          buildApp(
            Scaffold(
              body: ListView(
                children: [for (final s in samplePrompts) UiText(s)],
              ),
            ),
            locale: const Locale('zh'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('对话'), findsOneWidget);
        expect(find.text('导出 Word'), findsOneWidget);
        expect(find.text('暂无资料'), findsOneWidget);
        expect(
          find.text('可检索片段：18 · 章节：4 · 知识点：12 · 版本 2'),
          findsOneWidget,
        );
        expect(
          find.text('表格：3 · 图表 / 公式：5 · 均已关联原文页码'),
          findsOneWidget,
        );
        expect(find.textContaining('仅移除派生的知识库'), findsOneWidget);
        expect(find.textContaining('现有重名内容会先移入回收站'), findsOneWidget);
        expect(find.textContaining('这些教材尚未构建知识库'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        host.dispose();
      },
    );

    testWidgets(
      'Desktop NoteEditorPage & FilePage: zero overlap between EditorView and bottom toolbar, full-width Xuan-paper canvas, and jump-to-top/bottom across visual, source & protected modes',
      (tester) async {
        await setViewport(tester, const Size(1440, 900));
        final created = await tester.runAsync(() async {
          await repo.init();
          await repo.createNotebook('桌面宽屏手稿');
          final longBody = List.generate(
            70,
            (i) => '<p>第 ${i + 1} 段宽屏测试正文：电脑端宣纸画布应当自然横向铺开并零重叠响应底部排版坞。</p>',
          ).join('\n');
          final note = await repo.createNote('桌面宽屏手稿', title: '桌面全宽防遮挡测试');
          final opened = await repo.readNote(note.relativePath);
          await repo.saveNote(
            relativePath: note.relativePath,
            title: '桌面全宽防遮挡测试',
            html: longBody,
            starred: false,
            expectedHash: opened.hash,
          );
          final protectedLines = List.generate(
            70,
            (i) => '受保护只读段落 ${i + 1}：用于验证只读模式下顶栏一键到底与一键到顶。',
          ).join('\n\n');
          await repo.fs.writeStringAtomic(
            '桌面宽屏手稿/受保护长文.md',
            '# 受保护长文\n\n<div>custom-protected-block</div>\n\n$protectedLines\n',
          );
          await repo.fs.writeStringAtomic(
            '桌面宽屏手稿/宽屏纯文本.txt',
            '纯文本文件在桌面宽屏下同样横向舒展铺开。',
          );
          await library.refresh();
          return note;
        });

        await tester.pumpWidget(
          buildApp(
            NoteEditorPage(
              library: library,
              host: host,
              relativePath: created!.relativePath,
            ),
          ),
        );
        for (var i = 0; i < 25; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 1. Desktop widescreen canvas & toolbar expand across the workspace (>= 1360px)
        final sheetRect = tester.getRect(
          find.byKey(const ValueKey('xuan-paper-sheet')),
        );
        expect(sheetRect.width, greaterThanOrEqualTo(1360.0));

        // 2. Strict non-overlap geometry guard: bottom toolbar lives strictly below EditorView HWND bounds
        final bodyRect = tester.getRect(
          find.byKey(const ValueKey('note-editor-body')),
        );
        final editorRect = tester.getRect(find.byType(EditorView));
        final toolbarRect = tester.getRect(
          find.byKey(const ValueKey('floating-format-toolbar')),
        );
        expect(editorRect.overlaps(toolbarRect), isFalse);
        expect(bodyRect.overlaps(toolbarRect), isFalse);
        expect(toolbarRect.top, greaterThanOrEqualTo(editorRect.bottom));
        expect(toolbarRect.width, greaterThanOrEqualTo(1360.0));

        // 3. Persistent Top/Bottom buttons ONLY in AppBar (duplicate bottom-right toolbar buttons removed)
        expect(find.byKey(const ValueKey('editor-jump-top')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('editor-jump-bottom')),
          findsOneWidget,
        );
        expect(find.text('到顶'), findsOneWidget);
        expect(find.text('到底'), findsOneWidget);
        expect(find.byKey(const ValueKey('toolbar-jump-top')), findsNothing);
        expect(
          find.byKey(const ValueKey('toolbar-jump-bottom')),
          findsNothing,
        );

        final editorWidget = tester.widget<EditorView>(find.byType(EditorView));
        final evalCalls = <String>[];
        final runCalls = <String>[];
        editorWidget.handle.eval = (script) async => evalCalls.add(script);
        editorWidget.handle.run = (script) async => runCalls.add(script);
        expect(editorWidget.handle.nativeBoundsParked, isFalse);

        // Jump-to-bottom & jump-to-top MUST use non-focusing eval (never run!)
        // so Windows MoveFocus(PROGRAMMATIC) does not yank viewport back to caret.
        await tester.tap(find.byKey(const ValueKey('editor-jump-bottom')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('editor-jump-top')));
        await tester.pump();
        expect(
          evalCalls,
          containsAll(<String>[
            'window.recordingEditor.scrollToEdge("bottom")',
            'window.recordingEditor.scrollToEdge("top")',
          ]),
        );
        expect(runCalls, isEmpty);

        // Formatting buttons MUST still use focusing run so keyboard returns to WebView2
        await tester.tap(find.byIcon(Icons.format_bold_rounded));
        await tester.pump();
        expect(runCalls, contains('window.recordingEditor.bold()'));

        // Opening any popup/dialog route over NoteEditorPage parks native WebView2 HWND bounds offscreen
        await tester.tap(find.byTooltip('更多操作'));
        await tester.pumpAndSettle();
        expect(editorWidget.handle.nativeBoundsParked, isTrue);
        await tester.tapAt(const Offset(24, 24));
        await tester.pumpAndSettle();
        expect(editorWidget.handle.nativeBoundsParked, isFalse);
        expect(tester.takeException(), isNull);

        // Collapse formatting toolbar: duplicate bottom-right Top/Bottom buttons stay removed; expand pill works
        await tester.tap(find.byTooltip('收起'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('toolbar-collapsed-jump-top')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('toolbar-collapsed-jump-bottom')),
          findsNothing,
        );
        await tester.tap(find.text('格式'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('floating-format-toolbar')),
          findsOneWidget,
        );

        // 4. Markdown source mode: AppBar jump-bottom & jump-top drive the source ScrollController
        await tester.tap(find.byTooltip('更多操作'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(const ValueKey('menu-toggle-source')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('menu-toggle-source')).hitTestable(), findsOneWidget);
        await tester.tap(find.text('Markdown 源文'));
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        final sourceScrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey('note-editor-body')),
            matching: find.byType(Scrollable),
          ),
        );
        expect(sourceScrollable.position.maxScrollExtent, greaterThan(100.0));
        await tester.tap(find.byKey(const ValueKey('editor-jump-bottom')));
        await tester.pumpAndSettle();
        expect(
          sourceScrollable.position.pixels,
          closeTo(sourceScrollable.position.maxScrollExtent, 1.0),
        );
        await tester.tap(find.byKey(const ValueKey('editor-jump-top')));
        await tester.pumpAndSettle();
        expect(sourceScrollable.position.pixels, closeTo(0.0, 0.5));

        // 5. Protected read-only mode: AppBar jump-bottom & jump-top drive _protectedScroll
        await tester.pumpWidget(
          buildApp(
            NoteEditorPage(
              library: library,
              host: host,
              relativePath: '桌面宽屏手稿/受保护长文.md',
            ),
          ),
        );
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        final protectedScrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey('note-editor-body')),
            matching: find.byType(Scrollable),
          ),
        );
        expect(
          protectedScrollable.position.maxScrollExtent,
          greaterThan(100.0),
        );
        await tester.tap(find.byKey(const ValueKey('editor-jump-bottom')));
        await tester.pumpAndSettle();
        expect(
          protectedScrollable.position.pixels,
          closeTo(protectedScrollable.position.maxScrollExtent, 1.0),
        );
        await tester.tap(find.byKey(const ValueKey('editor-jump-top')));
        await tester.pumpAndSettle();
        expect(protectedScrollable.position.pixels, closeTo(0.0, 0.5));

        // 6. TextFilePage also expands full-width on desktop widescreen
        await tester.pumpWidget(
          buildApp(
            TextFilePage(
              library: library,
              relativePath: '桌面宽屏手稿/宽屏纯文本.txt',
            ),
          ),
        );
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        final textFieldRect = tester.getRect(find.byType(TextField).last);
        expect(textFieldRect.width, greaterThanOrEqualTo(1320.0));
        expect(tester.takeException(), isNull);

        // 7. Narrow 320dp @ 1.45x accessibility check on NoteEditorPage
        await setViewport(tester, const Size(320, 680));
        await tester.pumpWidget(
          buildApp(
            NoteEditorPage(
              library: library,
              host: host,
              relativePath: created.relativePath,
            ),
            textScale: 1.45,
          ),
        );
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Desktop mouse-wheel vertical scroll translates into horizontal toolbar scrolling
        final toolbarScrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey('toolbar-format-scroll')),
            matching: find.byType(Scrollable),
          ),
        );
        expect(toolbarScrollable.position.maxScrollExtent, greaterThan(100.0));
        expect(toolbarScrollable.position.pixels, closeTo(0.0, 0.5));
        final wheelPointer = TestPointer(7, PointerDeviceKind.mouse);
        final toolbarCenter = tester.getCenter(
          find.byKey(const ValueKey('toolbar-format-scroll')),
        );
        await tester.sendEventToBinding(wheelPointer.hover(toolbarCenter));
        await tester.sendEventToBinding(
          wheelPointer.scroll(const Offset(0, 120)),
        );
        await tester.pump();
        expect(toolbarScrollable.position.pixels, closeTo(120.0, 1.0));

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Desktop AiPanel: short AI response stretches full-width left-aligned with prompt & input pod, 2-column table & code card expand cleanly, linen prompt card has high contrast, and header localizes cleanly',
      (tester) async {
        // Mock Clipboard so tapping the code copy button succeeds deterministically in test
        String? copiedClipboard;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<dynamic, dynamic>?;
                copiedClipboard = args?['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        await setViewport(tester, const Size(1440, 900));
        const shortMarkdownAnswer = '''# 心率速查

- 静息：60–100 bpm
- 靶心率：按年龄估算

| 指标 | 公式 |
| --- | --- |
| 最大心率 | 220 - 年龄 |

```python
max_hr = 220 - age
print(max_hr)
```''';

        await tester.runAsync(() async {
          await repo.init();
          const scope = LegacyChatScope();
          const chatId = 'desktop_short_answer_check';
          await saveScopedChat(repo, scope, {
            'id': 'untitled_default_chat',
            'schema': 1,
            'title': 'Chat',
            'updated': DateTime.now()
                .subtract(const Duration(minutes: 5))
                .toIso8601String(),
            'messages': const [
              {'id': 'turn_ready', 'role': 'assistant', 'content': '已就绪'},
            ],
          });
          await saveScopedChat(repo, scope, {
            'id': chatId,
            'schema': 1,
            'title': '心率速查测试',
            'updated': DateTime.now().toIso8601String(),
            'messages': [
              {
                'id': 'turn_user_1',
                'role': 'user',
                'content': '请用简短表格与两行代码总结心率计算',
              },
              {
                'id': 'turn_ai_1',
                'role': 'assistant',
                'content': shortMarkdownAnswer,
              },
            ],
          });
          await writeChatPointer(repo, scope, chatId, {});
          await library.refresh();
        });

        await tester.runAsync(() async {
          await tester.pumpWidget(
            buildApp(
              Scaffold(body: AiPanel(host: host, onClose: () {})),
              locale: const Locale('zh'),
              brightness: Brightness.light,
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Defect D: Header & project bar localize cleanly in Chinese with zero 'General Chat' leak or disabled icon clutter
        expect(find.text('普通对话'), findsWidgets);
        expect(find.text('对话'), findsOneWidget);
        expect(find.text('Chat'), findsNothing);
        expect(find.text('General Chat'), findsNothing);
        expect(find.text('All Textbooks'), findsNothing);
        expect(
          find.byKey(const ValueKey('ai-project-switcher')),
          findsOneWidget,
        );
        expect(find.text('管理项目'), findsOneWidget);
        expect(find.text('不属于任何项目'), findsOneWidget);
        expect(find.byIcon(Icons.import_export_rounded), findsNothing);
        expect(find.byIcon(Icons.query_stats_rounded), findsNothing);

        // Defect A: Short AI response stretches full-width left-aligned with user prompt & floating input pod
        final promptRect = tester.getRect(
          find.byKey(const ValueKey('ai-editorial-prompt')),
        );
        final responseRect = tester.getRect(
          find.byKey(const ValueKey('ai-magazine-response')),
        );
        final inputRect = tester.getRect(
          find.byKey(const ValueKey('ai-floating-input-pod')),
        );
        // Widescreen adaptive stream (> 1000px on 1440px desktop with 252px sidebar open)
        expect(promptRect.width, greaterThanOrEqualTo(1000.0));
        expect(responseRect.left, closeTo(promptRect.left, 0.5));
        expect(responseRect.right, closeTo(promptRect.right, 0.5));
        expect(responseRect.width, closeTo(promptRect.width, 0.5));
        expect(promptRect.left, closeTo(inputRect.left, 0.5));
        expect(promptRect.right, closeTo(inputRect.right, 0.5));

        // Defect C: 2-column Markdown table and 2-line code card expand to full response width with language & copy header
        final tableRect = tester.getRect(
          find.byKey(const ValueKey('ai-markdown-table')),
        );
        final codeRect = tester.getRect(
          find.byKey(const ValueKey('ai-code-card')),
        );
        expect(tableRect.width, closeTo(responseRect.width, 1.0));
        expect(codeRect.width, closeTo(responseRect.width, 1.0));
        final codeDecoratedBox = tester.widget<DecoratedBox>(
          find.byKey(const ValueKey('ai-code-card')),
        );
        final codeDecoration = codeDecoratedBox.decoration as BoxDecoration;
        expect(codeDecoration.color, equals(PaperPalette.light.sheet));
        expect(codeDecoration.border, isNotNull);
        expect(codeDecoration.borderRadius, equals(BorderRadius.circular(12)));
        expect(find.text('python'), findsOneWidget);
        expect(find.byKey(const ValueKey('ai-code-copy')), findsOneWidget);
        expect(find.text('复制'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('ai-code-copy')));
        await tester.pump();
        expect(copiedClipboard, contains('max_hr = 220 - age'));
        expect(find.text('已复制'), findsOneWidget);

        // Defect B: ChatGPT-style right-aligned soft user bubble keeps high luminance & crisp ink contrast without cluttered 'You' header
        final userBubbleFinder = find.byKey(
          const ValueKey('ai-user-bubble-turn_user_1'),
        );
        expect(userBubbleFinder, findsOneWidget);
        final promptContainer = tester.widget<Container>(userBubbleFinder);
        final promptDeco = promptContainer.decoration! as BoxDecoration;
        final bgColor = promptDeco.color!;
        final bgLum = bgColor.computeLuminance();
        expect(bgLum, greaterThan(0.70));

        final userBubbleRect = tester.getRect(userBubbleFinder);
        expect(userBubbleRect.right, closeTo(inputRect.right, 1.0));
        expect(userBubbleRect.left, greaterThan(responseRect.left));
        expect(find.text('你'), findsNothing);

        final inkLum = PaperPalette.light.ink.computeLuminance();
        final inkContrast = (bgLum + 0.05) / (inkLum + 0.05);
        expect(inkContrast, greaterThanOrEqualTo(4.5));

        // Compact-height window (height < 520) keeps prompt, response & input pod left/right edges aligned
        await setViewport(tester, const Size(1024, 460));
        await tester.pumpAndSettle();
        final compactPromptRect = tester.getRect(
          find.byKey(const ValueKey('ai-editorial-prompt')),
        );
        final compactResponseRect = tester.getRect(
          find.byKey(const ValueKey('ai-magazine-response')),
        );
        final compactInputRect = tester.getRect(
          find.byKey(const ValueKey('ai-floating-input-pod')),
        );
        expect(compactPromptRect.left, closeTo(compactInputRect.left, 0.5));
        expect(compactPromptRect.right, closeTo(compactInputRect.right, 0.5));
        expect(compactResponseRect.left, closeTo(compactInputRect.left, 0.5));
        expect(compactResponseRect.right, closeTo(compactInputRect.right, 0.5));

        await tester.pump(const Duration(seconds: 2));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
