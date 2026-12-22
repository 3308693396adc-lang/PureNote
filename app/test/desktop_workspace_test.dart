import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/ui/desktop_book_cover.dart';
import 'package:recording/ui/desktop_library.dart';
import 'package:recording/ui/desktop_workspace.dart';
import 'package:recording/ui/journal_book_view.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _LocalSettings extends AppSettings {
  _LocalSettings(String path)
    : super(vaultPath: path, language: 'zh', booksViewMode: 'list');

  int saves = 0;
  @override
  Future<void> save() async {
    saves++;
  }
}

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);
  late Directory root;
  late VaultRepository repo;
  late LibraryController library;
  late VaultServer server;
  late AppHost host;
  late _LocalSettings settings;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('purenote-workspace-');
    repo = VaultRepository(DirectoryVaultFs(root));
    await repo.init();
    library = LibraryController(repo);
    server = VaultServer(repo.fs);
    settings = _LocalSettings(root.path);
    host = AppHost(
      settings: settings,
      server: server,
      library: library,
      secrets: _NoSecrets(),
      themeMode: ThemeMode.light,
      openAi: () {},
      setThemeMode: (_) {},
      onSettingsChanged: () async {},
    );
  });

  tearDown(() async {
    host.dispose();
    await server.stop();
    library.dispose();
    await root.delete(recursive: true);
  });

  Finder key(String value) => find.byKey(ValueKey(value));

  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 240 && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 12)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    expect(finder, findsWidgets);
  }

  Future<void> launch(
    WidgetTester tester, {
    Size size = const Size(1280, 720),
    bool dark = false,
    bool empty = false,
    bool mixedBook = false,
    double scale = 1,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(() async {
      if (!empty) {
        await repo.createNotebook('课程');
        await repo.createNotebook('第一个单元', parent: '课程');
        await repo.createNotebook('第二个单元', parent: '课程');
        await repo.createNotebook('阅读');
        await repo.createNote('课程/第一个单元', title: '课前笔记');
        await repo.createNote('', title: '未归档速记');
      }
      await library.refresh();
      if (mixedBook) {
        await repo.createNote('课程', title: '总览');
        await library.createMindMap(title: '复习导图', bookPath: '课程');
      }
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: recordingTheme(
          dark ? Brightness.dark : Brightness.light,
          accent: 'custom',
          accentHex: '#EC4899',
        ),
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: AppShell(library: library, host: host),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Desktop directory opens sub-books and retains context when the rail collapses',
    (tester) async {
      await launch(tester);
      await waitFor(tester, key('desktop-continue'));
      expect(find.byType(PureSectionFloatingIsland), findsNothing);
      expect(find.byType(DesktopWindowControls), findsOneWidget);
      expect(find.byType(DesktopTitleBarDragRegion), findsWidgets);
      expect(
        tester.getRect(key('desktop-sidebar')).right,
        lessThanOrEqualTo(tester.getRect(key('records-main-panel')).left),
      );
      expect(
        tester.getRect(key('desktop-continue')).bottom,
        lessThanOrEqualTo(tester.getRect(key('home-frameless-toolbar')).top),
      );
      expect(find.text('课前笔记'), findsOneWidget);
      expect(find.text('未归档速记'), findsNothing);
      expect(find.byType(DesktopBookCover), findsNWidgets(2));
      expect(key('directory-book-课程/第一个单元'), findsNothing);
      await tester.tap(key('directory-expand-课程'));
      await tester.pumpAndSettle();
      expect(library.notebook, isNull);
      await tester.tap(key('directory-book-课程/第一个单元'));
      await waitFor(tester, find.byType(JournalBookHeader));
      expect(library.notebook, '课程/第一个单元');
      expect(key('desktop-continue'), findsNothing);
      expect(key('book-new-mindmap'), findsOneWidget);
      expect(key('crumb-root-books-drop'), findsOneWidget);
      final oldWidth = tester.getSize(key('desktop-sidebar')).width;
      await tester.tap(key('desktop-toggle-sidebar'));
      await tester.pumpAndSettle();
      expect(tester.getSize(key('desktop-sidebar')).width, lessThan(oldWidth));
      expect(library.notebook, '课程/第一个单元');
      await tester.tap(key('home-tab-quick'));
      await waitFor(tester, find.text('未归档速记'));
      expect(library.section, 'quick');
      expect(library.notebook, isNull);
      expect(find.text('课前笔记'), findsNothing);
      expect(key('section-quick-drop'), findsOneWidget);
      await tester.tap(key('home-tab-books'));
      await waitFor(tester, key('desktop-continue'));
      expect(library.section, 'all');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: windows,
  );

  testWidgets('Real mouse drag onto the directory moves the book on disk', (
    tester,
  ) async {
    await launch(tester);
    await waitFor(tester, key('desktop-continue'));
    final drag = await tester.startGesture(
      tester.getCenter(key('阅读')),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 460));
    expect(key('library-drag-feedback-阅读'), findsOneWidget);
    await drag.moveTo(tester.getCenter(key('directory-drop-课程')));
    await tester.pump(const Duration(milliseconds: 50));
    expect(key('book-drop-hover-课程'), findsOneWidget);
    await drag.up();
    await waitFor(tester, find.byType(SnackBar));
    expect(await tester.runAsync(() => repo.fs.exists('课程/阅读')), isTrue);
    expect(await tester.runAsync(() => repo.fs.exists('阅读')), isFalse);
    expect(library.items.map((item) => item.path), ['课程']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: windows);

  testWidgets(
    'Book toolbar and document rows fit the desktop without repeating the book title',
    (tester) async {
      await launch(tester);
      await waitFor(tester, key('desktop-continue'));
      await tester.tap(key('directory-expand-课程'));
      await tester.pumpAndSettle();
      final second = key('directory-book-课程/第二个单元');
      final before = tester.getTopLeft(second);
      await tester.tap(second);
      await waitFor(tester, find.byType(JournalBookHeader));
      expect(library.notebook, '课程/第二个单元');
      expect(tester.getTopLeft(second), before);
      await tester.tap(key('directory-book-课程/第一个单元'));
      final row = key('journal-entry-card-课程/第一个单元/课前笔记.md');
      await waitFor(tester, row);
      final header = find.byType(JournalBookHeader);
      expect(
        find.descendant(of: header, matching: find.text('第一个单元')),
        findsOneWidget,
      );
      final toolbar = tester.getRect(header);
      final note = tester.getRect(row);
      debugPrint(
        'Desktop book header ${toolbar.height}, row ${note.height}, first row from header ${note.top - toolbar.top}',
      );
      expect(toolbar.height, lessThanOrEqualTo(60));
      expect(note.top - toolbar.top, lessThanOrEqualTo(64));
      expect(note.height, inInclusiveRange(48, 74));
      expect(find.text('1 篇笔记'), findsOneWidget);
      final star = key('journal-star-课程/第一个单元/课前笔记.md');
      final menu = key('journal-menu-课程/第一个单元/课前笔记.md');
      expect(star.hitTestable(), findsOneWidget);
      expect(menu.hitTestable(), findsOneWidget);
      await tester.tap(star);
      await waitFor(
        tester,
        find.descendant(
          of: star,
          matching: find.byIcon(Icons.bookmark_rounded),
        ),
      );
      expect(library.entries.single.starred, isTrue);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(key('global-search-input'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: windows,
  );

  testWidgets(
    'Sub-books, notes and mind maps share aligned actions at desktop sizes',
    (tester) async {
      await launch(tester, dark: true, scale: 1.4, mixedBook: true);
      await waitFor(tester, key('desktop-continue'));
      await tester.tap(key('directory-book-课程'));
      await waitFor(tester, find.byType(JournalBookHeader));
      final mapId = library.currentMindMaps.single.id;
      final mapPath = '.recording/mindmaps/$mapId.json';
      final bookMenu = key('book-menu-课程/第一个单元');
      final noteMenu = key('journal-menu-课程/总览.md');
      final mapMenu = key('journal-menu-$mapPath');
      expect(find.byType(DesktopJournalRow), findsNWidgets(4));
      expect(find.text('4 项'), findsOneWidget);
      expect(tester.getCenter(bookMenu).dx, tester.getCenter(noteMenu).dx);
      expect(tester.getCenter(mapMenu).dx, tester.getCenter(noteMenu).dx);
      for (final (star, check) in [
        (
          key('journal-star-$mapPath'),
          () => library.currentMindMaps.single.starred,
        ),
        (
          key('journal-star-课程/第一个单元'),
          () =>
              library.notebooks.singleWhere((b) => b.title == '第一个单元').starred,
        ),
      ]) {
        expect(check(), isFalse);
        await tester.tap(star);
        await waitFor(
          tester,
          find.descendant(
            of: star,
            matching: find.byIcon(Icons.bookmark_rounded),
          ),
        );
        expect(check(), isTrue);
        expect(library.notebook, '课程');
      }
      await tester.tap(key('journal-subbook-课程/第一个单元'));
      await waitFor(tester, key('journal-entry-card-课程/第一个单元/课前笔记.md'));
      for (final size in const [
        Size(480, 380),
        Size(880, 660),
        Size(1440, 900),
      ]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpAndSettle();
        expect(key('book-new-mindmap').hitTestable(), findsOneWidget);
        expect(key('current-book-actions').hitTestable(), findsOneWidget);
        expect(
          key('journal-menu-课程/第一个单元/课前笔记.md').hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
      await tester.tap(key('crumb-root-books-drop'));
      await waitFor(tester, key('desktop-continue'));
      expect(library.notebook, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: windows,
  );

  testWidgets(
    'Desktop view controls persist, global search and Recent remain reachable',
    (tester) async {
      await launch(tester, dark: true);
      await waitFor(tester, key('desktop-continue'));
      await tester.tap(key('toggle-book-grid'));
      await tester.pumpAndSettle();
      expect(find.byType(DesktopShelfBook), findsNWidgets(2));
      expect(settings.booksViewMode, 'grid');
      expect(settings.saves, 1);
      await tester.tap(key('toggle-book-grid'));
      await tester.pumpAndSettle();
      expect(settings.booksViewMode, 'list');
      expect(settings.saves, 2);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(key('global-search-input'), findsOneWidget);
      await tester.enterText(key('global-search-input'), '课前');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await waitFor(tester, find.byTooltip('清除搜索'));
      expect(library.query, '课前');
      expect(library.entries.single.title, '课前笔记');
      expect(key('desktop-continue'), findsNothing);
      await tester.tap(find.byTooltip('清除搜索'));
      await waitFor(tester, key('desktop-see-recent'));
      await tester.tap(key('desktop-see-recent'));
      await waitFor(tester, find.text('未归档速记'));
      expect(library.section, 'recent');
      expect(find.text('课前笔记'), findsOneWidget);
      expect(key('desktop-new-book'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: windows,
  );

  testWidgets(
    'Desktop stays usable at minimum window size, enlarged text and wide screens',
    (tester) async {
      await launch(tester, size: const Size(480, 380), scale: 1.4);
      expect(find.byType(DesktopWorkspace), findsOneWidget);
      expect(key('desktop-continue'), findsNothing);
      expect(key('home-fab-add'), findsNothing);
      expect(tester.getSize(key('desktop-sidebar')).width, lessThan(90));
      expect(key('desktop-new-book').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(key('toggle-book-grid'));
      await tester.pumpAndSettle();
      for (final size in const [
        Size(720, 550),
        Size(880, 660),
        Size(1024, 600),
        Size(1920, 1080),
      ]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpAndSettle();
        expect(key('desktop-refresh-books').hitTestable(), findsOneWidget);
        expect(find.byType(DesktopShelfBook), findsNWidgets(2));
        expect(tester.takeException(), isNull);
      }
      expect(tester.getSize(key('desktop-sidebar')).width, greaterThan(190));
      expect(settings.booksViewMode, 'grid');
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: windows,
  );

  testWidgets(
    'Empty workspace never populates placeholder recents or a sync spinner',
    (tester) async {
      await launch(tester, empty: true);
      expect(find.text('暂无书本'), findsOneWidget);
      expect(key('desktop-new-book'), findsOneWidget);
      expect(key('desktop-continue'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: windows,
  );

  testWidgets(
    'Android phone, landscape and tablet keep the original segmented library',
    (tester) async {
      await launch(tester, size: const Size(390, 844));
      for (final size in const [
        Size(390, 844),
        Size(844, 390),
        Size(1280, 720),
      ]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpAndSettle();
        expect(find.byType(DesktopWorkspace), findsNothing);
        expect(find.byType(DesktopBookCover), findsNothing);
        expect(key('desktop-continue'), findsNothing);
        expect(find.byType(PureSectionFloatingIsland), findsOneWidget);
        expect(find.byType(CloudGlassPanel), findsOneWidget);
        expect(key('top-settings-btn'), findsOneWidget);
        expect(find.text('课前笔记'), findsNothing);
        expect(tester.takeException(), isNull);
      }
      await tester.runAsync(() => library.openBook('课程/第一个单元'));
      await waitFor(tester, find.byType(JournalEntryCard));
      expect(find.byType(DesktopJournalRow), findsNothing);
      expect(find.byType(JournalMonthHeader), findsOneWidget);
      expect(
        tester
            .widget<JournalBookHeader>(find.byType(JournalBookHeader))
            .compactDesktop,
        isFalse,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  test('Recent preview follows reading order, includes maps and leaves the shelf unchanged', () async {
    await repo.createNotebook('资料');
    final first = await repo.createNote('资料', title: '较早的章节');
    for (final name in ['章节二', '章节三', '章节四']) {
      await repo.createNote('资料', title: name);
    }
    await repo.createNote('', title: '未归档');
    await library.refresh();
    final map = await library.createMindMap(title: '章节导图', bookPath: '资料');
    await library.recordOpened(first.relativePath);
    final before = library.items;
    final documents = await library.recentBookDocuments();
    expect(documents, hasLength(3));
    expect(documents.first.item.path, first.relativePath);
    expect(documents.map((d) => d.item.mindMap?.id), contains(map.id));
    expect(documents.map((d) => d.item.title), isNot(contains('未归档')));
    expect(library.items, same(before));
    expect(library.section, 'all');
    await library.setSection('recent');
    expect(
      library.items
          .where((item) => item.entry?.notebook != '')
          .take(3)
          .map((item) => item.path),
      documents.map((doc) => doc.item.path),
    );
  });
}
