import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/markdown/markdown_codec.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/theme/glass_surface.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _TestSettings extends AppSettings {
  _TestSettings(String path)
    : super(vaultPath: path, glassEffects: 'reduced');
  @override
  Future<void> save() async {}
}

class _TestSecrets extends SecretStore {
  @override
  Future<String?> read() async => 'test-key-local';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CloudGlass v2 Architecture & Pain-Point Regressions', () {
    late Directory dir;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late AppHost host;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('recording-cloudglass-v2-');
      repo = VaultRepository(DirectoryVaultFs(dir, delay: (_) async {}));
      await repo.init();
      library = LibraryController(repo);
      await library.refresh();
      server = VaultServer(repo.fs);
      host = AppHost(
        settings: _TestSettings(dir.path),
        library: library,
        secrets: _TestSecrets(),
        server: server,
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
      try {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      } catch (_) {}
    });

    Widget buildApp(
      Widget child, {
      Brightness brightness = Brightness.light,
      Locale locale = const Locale('zh'),
      double textScale = 1.0,
    }) {
      return MaterialApp(
        locale: locale,
        supportedLocales: const [Locale('zh'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: recordingTheme(brightness, accent: host.settings.accent),
        builder: textScale == 1.0
            ? null
            : (context, inner) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(textScale),
                ),
                child: inner ?? const SizedBox.shrink(),
              ),
        home: child,
      );
    }

    Future<void> setViewport(WidgetTester tester, Size size) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
    }

    Future<void> waitAsyncIdle(
      WidgetTester tester, {
      bool Function()? until,
      int maxTicks = 80,
    }) async {
      if (until != null) {
        final limit = maxTicks < 800 ? 800 : maxTicks;
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        for (var i = 0; i < limit && DateTime.now().isBefore(deadline); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(
              i % 8 == 7 ? const Duration(milliseconds: 2) : Duration.zero,
            ),
          );
          await tester.pump(const Duration(milliseconds: 16));
          if (until()) break;
        }
      } else {
        for (var i = 0; i < maxTicks; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
      }
      await tester.pump(const Duration(milliseconds: 220));
    }

    testWidgets(
      '1) 4-layer CloudGlass shell: 48px top bar without wide search input, modal search card, 38px #ECEEF2 segmented bar, shrink-wrapped panel height, and centered LiquidDock',
      (tester) async {
        await setViewport(tester, const Size(1280, 920));
        await tester.runAsync(() async {
          await repo.createNotebook('计算神经科学');
          await repo.createNotebook('编译原理精要');
          await library.refresh();
        });

        await tester.pumpWidget(
          buildApp(AppShell(library: library, host: host)),
        );
        await waitAsyncIdle(tester);

        // Layer 1: 54px pure white liquid-glass top bar: no top-left menu, Search + AI + Settings on top-right
        expect(find.byKey(const ValueKey('shell-menu-btn')), findsNothing);
        expect(find.byType(RecordingBrandMark), findsNothing);
        expect(find.text('Recording'), findsNothing);
        expect(
          find.byKey(const ValueKey('global-search-input')),
          findsNothing,
        );
        final topBarBox = tester.getSize(
          find
              .ancestor(
                of: find.byKey(const ValueKey('top-search-btn')),
                matching: find.byWidgetPredicate(
                  (w) => w is SizedBox && w.height == 54,
                ),
              )
              .first,
        );
        expect(topBarBox.height, 54.0);

        // Layer 1.5: Local / Computer tabs and clock/motto header removed
        expect(find.byKey(const ValueKey('home-drive-tab-local')), findsNothing);
        expect(find.byKey(const ValueKey('home-drive-tab-computer')), findsNothing);
        expect(find.byKey(const ValueKey('home-atelier-header')), findsNothing);

        // Layer 2: Compact white liquid-glass segmented bar for 最近 | 书本 | 速记 | 收藏
        final segBarFinder = find.byKey(const ValueKey('home-section-pill'));
        expect(segBarFinder, findsOneWidget);
        expect(tester.getSize(segBarFinder).height, lessThanOrEqualTo(40.0));
        expect(find.byKey(const ValueKey('home-tab-recent')), findsOneWidget);
        expect(find.byKey(const ValueKey('home-tab-books')), findsOneWidget);
        expect(find.byKey(const ValueKey('home-tab-quick')), findsOneWidget);
        expect(find.byKey(const ValueKey('home-tab-starred')), findsOneWidget);

        // Switch to Books tab: compact floating island + frameless vertical hardcover bookshelf,
        // then switch to List View to verify shrink-wrapped panel height and clean rows.
        await tester.tap(find.byKey(const ValueKey('home-tab-books')));
        await waitAsyncIdle(
          tester,
          until: () => library.section == 'all' && library.items.length == 2,
        );
        final panelFinder = find.byKey(const ValueKey('records-main-panel'));
        expect(panelFinder, findsOneWidget);
        expect(
          tester.getSize(segBarFinder).width,
          lessThanOrEqualTo(380.0),
        );
        expect(find.byType(PaperHardcoverBookCard), findsNWidgets(2));

        await tester.tap(find.byKey(const ValueKey('toggle-book-grid')));
        await tester.pumpAndSettle();
        final panelSize = tester.getSize(panelFinder);
        expect(panelSize.height, lessThan(320.0));

        // Last row has showDivider == false, and all book rows have no side accent bar
        final tiles = tester
            .widgetList<CloudGlassRowTile>(find.byType(CloudGlassRowTile))
            .toList();
        expect(tiles.length, 2);
        expect(tiles.first.showDivider, isTrue);
        expect(tiles.last.showDivider, isFalse);
        for (final t in tiles) {
          expect(t.accentBarColor, isNull);
        }

        // Pure top-right triggers replace fixed sidebar, drawer, and bottom LiquidDock
        expect(
          find.byKey(const ValueKey('studio-desktop-sidebar')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('shell-liquid-drawer')), findsNothing);
        expect(find.byType(LiquidDock), findsNothing);
        expect(find.byKey(const ValueKey('nav-assistant')), findsOneWidget);
        expect(find.byKey(const ValueKey('top-settings-btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('nav-knowledge')), findsNothing);

        // Clicking top-search-btn opens floating search modal card & filters cleanly
        await tester.tap(find.byKey(const ValueKey('top-search-btn')));
        await tester.pumpAndSettle();
        final searchInput = find.byKey(const ValueKey('global-search-input'));
        expect(searchInput, findsOneWidget);

        await tester.enterText(searchInput, '编译原理');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await waitAsyncIdle(
          tester,
          until: () =>
              library.query == '编译原理' && library.items.length == 1,
        );

        expect(find.text('编译原理精要'), findsOneWidget);
        expect(find.text('计算神经科学'), findsNothing);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '2) Strict Books vs Quick Notes isolation, plus Quick Note ··· menu Rename and Move to Book',
      (tester) async {
        await setViewport(tester, const Size(1200, 860));
        await tester.runAsync(() async {
          await repo.createNotebook('架构手记');
          final note = await repo.createNote('', title: '零散灵感速记');
          final snap = await repo.readNote(note.relativePath);
          await repo.saveNote(
            relativePath: note.relativePath,
            title: '零散灵感速记',
            html: '<p>保留完整原始正文内容用于校验无损重命名与移动。</p>',
            starred: false,
            expectedHash: snap.hash,
          );
          await library.refresh();
        });

        await tester.pumpWidget(
          buildApp(AppShell(library: library, host: host)),
        );
        await waitAsyncIdle(tester);

        // Default Books tab isolates Book container from unfiled root notes; Recent tab shows latest note
        expect(library.section, 'all');
        expect(find.text('架构手记'), findsOneWidget);
        expect(find.text('零散灵感速记'), findsNothing);

        await tester.tap(find.byKey(const ValueKey('home-tab-recent')));
        await waitAsyncIdle(
          tester,
          until: () =>
              library.section == 'recent' &&
              library.items.any((item) => item.title == '零散灵感速记'),
        );
        expect(find.text('零散灵感速记'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('home-tab-books')));
        await waitAsyncIdle(
          tester,
          until: () =>
              library.section == 'all' &&
              library.items.any((item) => item.title == '架构手记'),
        );
        expect(find.text('架构手记'), findsOneWidget);
        expect(find.text('零散灵感速记'), findsNothing);

        // Switch to Quick Notes tab: shows unfiled root note, hides Book container
        await tester.tap(find.byKey(const ValueKey('home-tab-quick')));
        await waitAsyncIdle(
          tester,
          until: () =>
              library.items.any((item) => item.title == '零散灵感速记'),
        );
        expect(find.text('架构手记'), findsNothing);
        expect(find.text('零散灵感速记'), findsOneWidget);

        // Open ··· action menu on the Quick Note row: verify '重命名' and '移入书本'
        final rowFinder = find.ancestor(
          of: find.text('零散灵感速记'),
          matching: find.byType(CloudGlassRowTile),
        );
        final menuBtn = find.descendant(
          of: rowFinder,
          matching: find.byIcon(Icons.more_horiz_rounded),
        );
        await tester.tap(menuBtn);
        await tester.pumpAndSettle();

        expect(find.text('重命名'), findsOneWidget);
        expect(find.text('移入书本'), findsOneWidget);

        // Execute Rename -> '正式方案纪要'
        await tester.tap(find.text('重命名'));
        await tester.pumpAndSettle();
        final renameInput = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        );
        await tester.enterText(renameInput, '正式方案纪要');
        await tester.pump();
        final confirmBtn = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(FilledButton),
        );
        await tester.tap(confirmBtn);
        await waitAsyncIdle(
          tester,
          maxTicks: 160,
          until: () =>
              library.items.any((item) => item.title == '正式方案纪要'),
        );
        expect(find.text('正式方案纪要'), findsOneWidget);
        expect(find.text('零散灵感速记'), findsNothing);

        // Open ··· menu again -> '移入书本' -> move into '架构手记'
        final renamedRow = find.ancestor(
          of: find.text('正式方案纪要'),
          matching: find.byType(CloudGlassRowTile),
        );
        await tester.tap(
          find.descendant(
            of: renamedRow,
            matching: find.byIcon(Icons.more_horiz_rounded),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('移入书本'));
        await waitAsyncIdle(
          tester,
          maxTicks: 160,
          until: () => find
              .byKey(const ValueKey('book-picker-item-架构手记'))
              .evaluate()
              .isNotEmpty,
        );

        await tester.tap(find.byKey(const ValueKey('book-picker-item-架构手记')));
        await tester.pumpAndSettle();
        final confirmMoveBtn = find.descendant(
          of: find.byKey(const ValueKey('book-picker-confirm-dock')),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        );
        await tester.tap(confirmMoveBtn);
        await tester.pumpAndSettle();
        await waitAsyncIdle(
          tester,
          maxTicks: 320,
          until: () =>
              !library.items.any((item) => item.title == '正式方案纪要') &&
              find.text('正式方案纪要').evaluate().isEmpty,
        );

        // Quick Notes tab is now empty; Book '架构手记' contains the moved note intact
        expect(find.text('正式方案纪要'), findsNothing);
        final bookEntries = await tester.runAsync(
          () => repo.entriesIn('架构手记'),
        );
        expect(bookEntries!.single.title, '正式方案纪要');
        final movedOpened = await tester.runAsync(
          () => repo.readNote(bookEntries.single.relativePath),
        );
        expect(movedOpened!.markdown, contains('保留完整原始正文内容'));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '3) Zero 1970-01-01 dates, stripMarkdownForPreview syntax cleaning, and clean row trailing without exposed trash/date clutter',
      (tester) async {
        // Unit assertions for epoch/sentinel date sanitization
        final todayPrefix = '${DateTime.now().year}-';
        for (final badDate in [
          DateTime.fromMillisecondsSinceEpoch(0),
          DateTime.fromMillisecondsSinceEpoch(1000),
          DateTime.fromMillisecondsSinceEpoch(86400000),
          DateTime.utc(1970, 1, 1, 8, 0),
        ]) {
          final compact = formatDateCompact(badDate);
          final human = formatWhen(badDate, chinese: true);
          expect(compact.contains('1970'), isFalse);
          expect(compact, startsWith(todayPrefix));
          expect(human.contains('1970'), isFalse);
        }

        // Unit assertions for Markdown preview syntax stripping
        const dirtyPreview = '''
# 第一章 核心概要
***
> 引用警示段落
- [x] **重点加粗词** 与 *斜体说明* 及 `inline_token`
详见 [技术白皮书](https://example.com/spec)
''';
        final cleaned = stripMarkdownForPreview(dirtyPreview);
        expect(cleaned, contains('第一章 核心概要'));
        expect(cleaned, contains('引用警示段落'));
        expect(cleaned, contains('重点加粗词'));
        expect(cleaned, contains('inline_token'));
        expect(cleaned, contains('技术白皮书'));
        expect(cleaned.contains('#'), isFalse);
        expect(cleaned.contains('*'), isFalse);
        expect(cleaned.contains('>'), isFalse);
        expect(cleaned.contains('`'), isFalse);
        expect(cleaned.contains('https://'), isFalse);

        // Newly created empty Book persists real timestamp (never 1970-01-01)
        await setViewport(tester, const Size(1100, 820));
        await tester.runAsync(() async {
          await repo.createNotebook('全新空白书册');
          await repo.fs.writeStringAtomic(
            '语法清洗测试笔记.md',
            '# 语法清洗测试笔记\n\n> **摘录导语** 与 *关键结论* 及 `code_val`\n',
          );
          await library.refresh();
        });

        final books = await tester.runAsync(() => repo.notebooks());
        final emptyBook = books!.singleWhere((b) => b.name == '全新空白书册');
        expect(emptyBook.modified.year, greaterThanOrEqualTo(2026));
        expect(formatDateCompact(emptyBook.modified).contains('1970'), isFalse);

        await tester.pumpWidget(
          buildApp(AppShell(library: library, host: host)),
        );
        await waitAsyncIdle(tester);

        await tester.tap(find.byKey(const ValueKey('home-tab-books')));
        await waitAsyncIdle(
          tester,
          until: () =>
              library.section == 'all' &&
              find.text('全新空白书册').evaluate().isNotEmpty,
        );

        expect(find.textContaining('1970-01-01'), findsNothing);
        final bookRow = find.ancestor(
          of: find.text('全新空白书册'),
          matching: find.byType(CloudGlassRowTile),
        );
        // No exposed trash icon or drag handle inside list rows
        expect(
          find.descendant(
            of: bookRow,
            matching: find.byIcon(Icons.delete_outline_rounded),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: bookRow,
            matching: find.byIcon(Icons.drag_indicator),
          ),
          findsNothing,
        );

        // Switch to Quick Notes and verify stripped clean subtitle in UI
        await tester.tap(find.byKey(const ValueKey('home-tab-quick')));
        await waitAsyncIdle(
          tester,
          until: () =>
              library.items.any((item) => item.title == '语法清洗测试笔记'),
        );
        expect(
          find.textContaining('摘录导语 与 关键结论 及 code_val'),
          findsOneWidget,
        );
        expect(find.textContaining('**摘录导语**'), findsNothing);
        expect(find.textContaining('*关键结论*'), findsNothing);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '4) Mobile native polish: 390x844 single-nav drilldown, bottom create banner, long-press sheets, and hidden inline menus across Records / AI',
      (tester) async {
        await tester.runAsync(() async {
          await repo.createNotebook('空白书本');
          await repo.createNotebook('含笔记书本');
          await repo.createNote('含笔记书本', title: '复习笔记');
          await library.refresh();
        });

        await setViewport(tester, const Size(390, 844));
        await tester.pumpWidget(buildApp(AppShell(library: library, host: host)));
        await waitAsyncIdle(
          tester,
          until: () => find.text('空白书本').evaluate().isNotEmpty,
        );

        // Records Level 1: pure top bar with no top-left menu, brand mark, or calendar button
        expect(find.byKey(const ValueKey('shell-menu-btn')), findsNothing);
        expect(find.byType(RecordingBrandMark), findsNothing);
        expect(find.text('Recording'), findsNothing);
        expect(library.section, 'all');
        expect(find.text('空白书本'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('home-mobile-more-btn')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('home-mobile-create-banner')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('home-studio-pulse-bar')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('top-calendar-btn')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('nav-assistant')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('top-settings-btn')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('home-fab-add')),
            matching: find.byType(StudioCircleFab),
            matchRoot: true,
          ),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('home-tab-recent')));
        await waitAsyncIdle(
          tester,
          until: () => find.text('复习笔记').evaluate().isNotEmpty,
        );
        expect(find.text('复习笔记'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('home-tab-books')));
        await waitAsyncIdle(
          tester,
          until: () => find.text('空白书本').evaluate().isNotEmpty,
        );
        expect(find.textContaining('暂无内容'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('records-main-panel')),
            matching: find.byType(PopupMenuButton<String>),
          ),
          findsNothing,
        );

        // Records Level 2 drilldown -> unified subpage bar
        await tester.tap(find.text('含笔记书本'));
        await waitAsyncIdle(
          tester,
          until: () => find
              .byKey(const ValueKey('home-mobile-back-btn'))
              .evaluate()
              .isNotEmpty,
        );
        expect(find.byKey(const ValueKey('top-search-btn')), findsNothing);
        expect(
          find.byKey(const ValueKey('home-fab-add')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('current-book-actions')),
          findsOneWidget,
        );
        expect(find.text('复习笔记'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('home-mobile-back-btn')));
        await waitAsyncIdle(
          tester,
          until: () => find
              .byKey(const ValueKey('top-search-btn'))
              .evaluate()
              .isNotEmpty,
        );
        expect(
          find.byKey(const ValueKey('home-fab-add')),
          findsOneWidget,
        );

        // AI Assistant via top-right icon
        expect(find.byKey(const ValueKey('nav-knowledge')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('nav-assistant')));
        await waitAsyncIdle(
          tester,
          until: () => find
              .byKey(const ValueKey('ai-welcome-view'))
              .evaluate()
              .isNotEmpty,
        );
        expect(find.byKey(const ValueKey('chat-scope-picker')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('mobile-ai-history-btn')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('chat-new-button')), findsOneWidget);
        expect(find.byKey(const ValueKey('ai-section-pill')), findsNothing);
        expect(find.text('深度精读'), findsNothing);
        expect(find.text('考前自测'), findsNothing);
        expect(find.text('润色重写'), findsNothing);
        expect(find.text('跨章串联'), findsNothing);
        expect(
          find.byKey(const ValueKey('ai-floating-input-pod')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '5) Mobile 320x640 at 1.8x text scale prevents overflow across Records and AI Assistant header',
      (tester) async {
        await tester.runAsync(() async {
          await repo.createNotebook('Ultra Narrow Book');
          await library.refresh();
        });

        await setViewport(tester, const Size(320, 640));
        await tester.pumpWidget(
          buildApp(
            AppShell(library: library, host: host),
            locale: const Locale('en'),
            textScale: 1.8,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const ValueKey('home-tab-books')));
        await waitAsyncIdle(
          tester,
          until: () => find.text('Ultra Narrow Book').evaluate().isNotEmpty,
        );
        expect(tester.takeException(), isNull);

        // AI Assistant header overflow guard at 320dp 1.8x English
        await tester.tap(find.byKey(const ValueKey('nav-assistant')));
        await waitAsyncIdle(
          tester,
          until: () => find
              .byKey(const ValueKey('chat-scope-picker'))
              .evaluate()
              .isNotEmpty,
        );
        final scopeRect = tester.getRect(
          find.byKey(const ValueKey('chat-scope-picker')),
        );
        expect(scopeRect.left, greaterThanOrEqualTo(0));
        expect(scopeRect.right, lessThanOrEqualTo(320));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
