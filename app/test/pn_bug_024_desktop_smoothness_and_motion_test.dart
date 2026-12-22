import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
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
import 'package:recording/ui/desktop_library.dart';
import 'package:recording/ui/desktop_motion.dart';
import 'package:recording/ui/desktop_workspace.dart';
import 'package:recording/ui/library_browser.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _CountingVaultFs implements VaultFs {
  _CountingVaultFs(this.inner);

  final VaultFs inner;
  int existsCalls = 0;
  int listCalls = 0;
  int readCalls = 0;
  int writeCalls = 0;

  void reset() {
    existsCalls = 0;
    listCalls = 0;
    readCalls = 0;
    writeCalls = 0;
  }

  @override
  String get label => inner.label;

  @override
  Future<bool> exists(String relative) {
    existsCalls++;
    return inner.exists(relative);
  }

  @override
  Future<List<VaultNode>> list(String relative) {
    listCalls++;
    return inner.list(relative);
  }

  @override
  Future<String> readString(String relative) {
    readCalls++;
    return inner.readString(relative);
  }

  @override
  Future<List<int>> readBytes(String relative) {
    readCalls++;
    return inner.readBytes(relative);
  }

  @override
  Future<void> writeStringAtomic(String relative, String data) {
    writeCalls++;
    return inner.writeStringAtomic(relative, data);
  }

  @override
  Future<void> writeBytesAtomic(String relative, List<int> data) {
    writeCalls++;
    return inner.writeBytesAtomic(relative, data);
  }

  @override
  Future<void> delete(String relative) => inner.delete(relative);

  @override
  Future<void> move(String from, String to) => inner.move(from, to);

  @override
  Future<void> ensureDir(String relative) => inner.ensureDir(relative);

  @override
  Future<void> recoverInterruptedWrites() => inner.recoverInterruptedWrites();
}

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
  final android = TargetPlatformVariant.only(TargetPlatform.android);

  late Directory root;
  late _CountingVaultFs fs;
  late VaultRepository repo;
  late LibraryController library;
  late VaultServer server;
  late _LocalSettings settings;
  late AppHost host;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('pn-bug-024-');
    fs = _CountingVaultFs(DirectoryVaultFs(root));
    repo = VaultRepository(fs);
    await repo.init();
    await repo.createNotebook('课程');
    await repo.createNotebook('第一单元', parent: '课程');
    await repo.createNotebook('第二单元', parent: '课程');
    await repo.createNotebook('阅读');
    await repo.createNote('课程/第一单元', title: '笔记A');
    await repo.createNote('课程/第二单元', title: '笔记B');
    await repo.createNote('', title: '未归档速记');
    library = LibraryController(repo);
    await library.refresh();
    await library.createMindMap(title: '复习导图', bookPath: '课程');
    await library.refresh();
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

  Future<void> pumpShell(
    WidgetTester tester, {
    Size size = const Size(1280, 720),
    bool dark = false,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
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
        home: AppShell(library: library, host: host),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder appIconImageFinder() => find.byWidgetPredicate(
    (widget) =>
        widget is Image &&
        widget.image is AssetImage &&
        (widget.image as AssetImage).assetName == 'assets/icon/app_icon.png',
  );

  testWidgets(
    'Desktop omits PureNote app icon and animates sidebar collapse smoothly',
    (tester) async {
      await pumpShell(tester);

      // PureCloud-aligned header: plain brand text + circular toggle pill, no app icon.
      expect(appIconImageFinder(), findsNothing);
      expect(find.text('PureNote'), findsOneWidget);
      expect(find.byType(DesktopSidebarToggleGlyph), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      final sidebarFinder = find.byWidgetPredicate(
        (widget) =>
            widget is AnimatedContainer &&
            widget.key == const ValueKey('desktop-sidebar'),
      );
      expect(sidebarFinder, findsOneWidget);

      final expandedWidth = tester.getSize(key('desktop-sidebar')).width;
      expect(expandedWidth, greaterThan(190));

      // Trigger user collapse and verify intermediate animated transition frame.
      await tester.tap(key('desktop-toggle-sidebar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      final midWidth = tester.getSize(key('desktop-sidebar')).width;
      expect(midWidth, lessThan(expandedWidth));
      expect(midWidth, greaterThan(68.0));

      await tester.pumpAndSettle();
      final railWidth = tester.getSize(key('desktop-sidebar')).width;
      expect(railWidth, closeTo(68.0, 0.5));
      expect(appIconImageFinder(), findsNothing);

      // Expand back and verify minimum window size keeps zero app icon & zero overflow.
      await tester.tap(key('desktop-toggle-sidebar'));
      await tester.pumpAndSettle();
      expect(tester.getSize(key('desktop-sidebar')).width, greaterThan(190));

      await tester.binding.setSurfaceSize(const Size(480, 380));
      await tester.pumpAndSettle();
      expect(appIconImageFinder(), findsNothing);
      expect(tester.getSize(key('desktop-sidebar')).width, closeTo(68.0, 0.5));
      expect(tester.takeException(), isNull);
    },
    variant: windows,
  );

  test(
    'Hot openBook notifies UI before disk writes and setSection performs zero disk I/O',
    () async {
      fs.reset();
      var writesBeforeFirstNotify = -1;
      var listsBeforeFirstNotify = -1;
      String? bookAtFirstNotify;
      var itemCountAtFirstNotify = -1;

      void onNotify() {
        if (writesBeforeFirstNotify < 0) {
          writesBeforeFirstNotify = fs.writeCalls;
          listsBeforeFirstNotify = fs.listCalls;
          bookAtFirstNotify = library.notebook;
          itemCountAtFirstNotify = library.items.length;
        }
      }

      library.addListener(onNotify);
      await library.openBook('课程/第二单元');
      library.removeListener(onNotify);

      // First UI notification must fire immediately from memory before any atomic disk write.
      expect(writesBeforeFirstNotify, 0);
      expect(listsBeforeFirstNotify, 0);
      expect(bookAtFirstNotify, '课程/第二单元');
      expect(itemCountAtFirstNotify, greaterThanOrEqualTo(1));
      // MindMap store cache avoids directory enumeration during hot openBook.
      expect(fs.listCalls, 0);
      // Reading order persistence still completes to disk.
      expect(fs.writeCalls, greaterThanOrEqualTo(1));

      // Section switches on a warm repository perform zero disk I/O.
      fs.reset();
      await library.setSection('recent');
      expect(library.section, 'recent');
      await library.setSection('quick');
      expect(library.section, 'quick');
      await library.setSection('favorites');
      expect(library.section, 'favorites');
      await library.setSection('all');
      expect(library.section, 'all');
      expect(fs.listCalls, 0);
      expect(fs.existsCalls, 0);
      expect(fs.writeCalls, 0);
    },
  );

  testWidgets(
    'LibraryBrowser builds drag feedback lazily on drag rather than doubling idle builds',
    (tester) async {
      var cardBuilds = 0;
      final items = List.generate(5, (_) => library.items.first);

      await tester.pumpWidget(
        MaterialApp(
          theme: recordingTheme(Brightness.light),
          home: Scaffold(
            body: LibraryBrowser(
              items: items,
              parent: '',
              viewKey: 'pn24-lazy-feedback',
              heading: '',
              manual: true,
              empty: const SizedBox.shrink(),
              cardBuilder: (item) {
                cardBuilds++;
                return SizedBox(height: 52, child: Text(item.title));
              },
              onInsert: (_, _, _) async {},
              onMove: (_, _) async {},
              onNavigate: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Prior bug built card + eager feedbackContent twice per row (30 builds for 5 items).
      expect(cardBuilds, lessThanOrEqualTo(15));
      expect(
        find.byKey(ValueKey('library-drag-feedback-${items.first.path}')),
        findsNothing,
      );

      // Dragging builds feedback on demand without errors.
      final firstItem = find.text(items.first.title).first;
      final gesture = await tester.startGesture(
        tester.getCenter(firstItem),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.moveBy(const Offset(0, 60));
      await tester.pump();
      expect(
        find.byKey(ValueKey('library-drag-feedback-${items.first.path}')),
        findsOneWidget,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
    variant: windows,
  );

  testWidgets(
    'Desktop directory collapse, spring view toggle, page switch and spring dialog work smoothly',
    (tester) async {
      await pumpShell(tester);

      // Directory branch expands via DesktopCollapse + AnimatedRotation and unmounts on close.
      expect(key('directory-book-课程/第一单元'), findsNothing);
      await tester.tap(key('directory-expand-课程'));
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byType(DesktopCollapse), findsWidgets);
      await tester.pumpAndSettle();
      expect(key('directory-book-课程/第一单元'), findsOneWidget);

      await tester.tap(key('directory-expand-课程'));
      await tester.pumpAndSettle();
      expect(key('directory-book-课程/第一单元'), findsNothing);

      // View switcher uses physics spring AnimatedBuilder and DesktopSpringPageSwitch wraps body.
      expect(
        find.descendant(
          of: find.byType(DesktopShelfActions),
          matching: find.byType(AnimatedBuilder),
        ),
        findsWidgets,
      );
      expect(find.byType(DesktopSpringPageSwitch), findsOneWidget);

      await tester.tap(key('toggle-book-grid'));
      await tester.pump(const Duration(milliseconds: 90));
      await tester.pumpAndSettle();
      expect(settings.booksViewMode, 'grid');
      await tester.tap(key('toggle-book-grid'));
      await tester.pumpAndSettle();
      expect(settings.booksViewMode, 'list');

      // Wide desktop action modal uses spring ScaleTransition dialog.
      final shellContext = tester.element(find.byType(DesktopWorkspace));
      final future = showRecordingActions<String>(
        shellContext,
        title: '快捷操作',
        actions: const [
          RecordingAction<String>(
            'rename',
            Icons.edit_outlined,
            '重命名测试',
          ),
        ],
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      expect(find.text('快捷操作'), findsOneWidget);
      expect(find.byType(ScaleTransition), findsWidgets);
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名测试'));
      await tester.pumpAndSettle();
      final picked = await future;
      expect(picked, 'rename');
    },
    variant: windows,
  );

  testWidgets(
    'Desktop home stays idle without FAB timers or pointer-driven rebuild noise',
    (tester) async {
      await pumpShell(tester);

      expect(find.byType(FloatingActionButton), findsNothing);
      final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(pointer.removePointer);
      await pointer.addPointer(location: const Offset(300, 260));
      await pointer.moveTo(const Offset(520, 310));
      await tester.pump(const Duration(seconds: 4));

      // Switching tabs and opening books via desktop shell remains exception-free.
      await tester.tap(key('home-tab-recent'));
      await tester.pumpAndSettle();
      expect(library.section, 'recent');
      await tester.tap(key('home-tab-books'));
      await tester.pumpAndSettle();
      expect(library.section, 'all');
      expect(tester.takeException(), isNull);
    },
    variant: windows,
  );

  testWidgets(
    'Android phone and tablet keep original mobile layout without desktop chrome',
    (tester) async {
      for (final size in const [Size(390, 844), Size(1280, 720)]) {
        await pumpShell(tester, size: size);
        expect(find.byType(DesktopWorkspace), findsNothing);
        expect(find.byType(DesktopShelfActions), findsNothing);
        expect(find.byType(DesktopSpringPageSwitch), findsNothing);
        expect(find.byType(PureSectionFloatingIsland), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    },
    variant: android,
  );
}
