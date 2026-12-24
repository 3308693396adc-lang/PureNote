import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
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
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/ui/desktop_motion.dart';
import 'package:recording/ui/desktop_workspace.dart';
import 'package:recording/ui/library_browser.dart';
import 'package:recording/ui/note_editor_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _LocalSettings extends AppSettings {
  _LocalSettings(String path) : super(vaultPath: path, language: 'zh');

  @override
  Future<void> save() async {}
}

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

// Hold just the first navigation while the previous move settles. Other
// actions use the real, warm vault so that they can finish ahead of it.
class _DelayedVault extends VaultRepository {
  _DelayedVault(super.fs);

  Completer<void>? nextMove;
  @override
  bool get hasPendingMoves => nextMove != null || super.hasPendingMoves;
  @override
  Future<void> settleMoves() {
    final pending = nextMove;
    nextMove = null;
    return pending?.future ?? super.settleMoves();
  }
}

class _MeasuredShelf extends ListBase<LibraryItem> {
  int reads = 0;
  @override
  int get length => 1000;
  @override
  set length(int value) => throw UnsupportedError('read only');
  @override
  LibraryItem operator [](int index) {
    RangeError.checkValidIndex(index, this);
    reads++;
    return LibraryItem.book(
      NotebookInfo(name: '第 $index 本', count: 0, modified: DateTime(2026)),
    );
  }

  @override
  void operator []=(int index, LibraryItem value) =>
      throw UnsupportedError('read only');
}

Finder _key(String id) => find.byKey(ValueKey(id));

Widget _app(Widget child, {bool reduced = false}) => MaterialApp(
  theme: recordingTheme(
    Brightness.light,
    accent: 'custom',
    accentHex: '#E02476',
  ),
  locale: const Locale('zh', 'CN'),
  supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
  localizationsDelegates: GlobalMaterialLocalizations.delegates,
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
      child: Scaffold(body: child),
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);
  final both = TargetPlatformVariant(<TargetPlatform>{
    TargetPlatform.windows,
    TargetPlatform.android,
  });
  late Directory root;
  late _DelayedVault repo;
  late LibraryController library;
  late AppHost host;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('pn036-');
    repo = _DelayedVault(DirectoryVaultFs(root));
    await repo.init();
    await repo.createNotebook('课程');
    await repo.createNotebook('上册', parent: '课程');
    await repo.createNotebook('第一章', parent: '课程/上册');
    await repo.createNotebook('选题');
    await repo.createNotebook('资料', parent: '选题');
    library = LibraryController(repo);
    await library.refresh();
    // Prime the same recent-document and map caches as the real shelf. The
    // repeat-click assertion compares the actual completed library snapshot.
    await library.recentBookDocuments();
    await library.refresh();
    host = AppHost(
      settings: _LocalSettings(root.path),
      server: VaultServer(repo.fs),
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
    await host.server.stop();
    library.dispose();
    await root.delete(recursive: true);
  });

  Future<void> workspace(
    WidgetTester tester, {
    Widget? body,
    bool reduced = false,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        ListenableBuilder(
          listenable: library,
          child: body ?? const SizedBox.expand(),
          builder: (context, child) => DesktopWorkspace(
            library: library,
            actions: (search: () {}, assistant: () {}),
            onImport: () {},
            onSettings: () {},
            wrapDrop: ({
              required String targetPath,
              required Widget child,
              Key? dropKey,
              bool promptBookForRootNote = false,
            }) => KeyedSubtree(key: dropKey, child: child),
            child: child!,
          ),
        ),
        reduced: reduced,
      ),
    );
    await tester.pumpAndSettle();
  }

  final toggle = _key('desktop-toggle-sidebar');
  final sidebar = _key('desktop-sidebar');

  test(
    'PN036 last navigation wins when an older book is still waiting for a move',
    () async {
      final move = Completer<void>();
      repo.nextMove = move;
      final opening = library.openBook('课程');
      expect(repo.nextMove, isNull);
      await library.setSection('quick');
      move.complete();
      await opening;
      expect(library.notebook, isNull);
      expect(library.section, 'quick');
    },
  );

  testWidgets(
    'PN036 a collapse made during slow navigation survives its completion',
    (tester) async {
      await workspace(tester);
      final move = Completer<void>();
      repo.nextMove = move;
      final row = _key('directory-book-课程');
      final child = _key('directory-book-课程/上册');
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(repo.nextMove, isNull);
      expect(child, findsOneWidget);
      await tester.tap(_key('directory-expand-课程'));
      await tester.pumpAndSettle();
      expect(child, findsNothing);
      var notified = false;
      library.addListener(() {
        if (library.notebook == '课程') notified = true;
      });
      move.complete();
      for (var i = 0; i < 80 && !notified; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 8)),
        );
      }
      await tester.pumpAndSettle();
      expect(notified, isTrue);
      expect(library.notebook, '课程');
      expect(child, findsNothing);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(child, findsOneWidget);
    },
    variant: windows,
  );

  testWidgets(
    'PN036 native Windows drag region must not defer a single toggle for double click',
    (tester) async {
      final previous = DesktopWindowController.debugEnableForTest;
      DesktopWindowController.debugEnableForTest = true;
      addTearDown(() => DesktopWindowController.debugEnableForTest = previous);
      await workspace(tester);
      final before = tester.getSize(sidebar).width;
      await tester.tap(toggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        tester.getSize(sidebar).width,
        lessThan(before),
        reason: 'a single click must not wait for the OS double-click gesture',
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(sidebar).width, 68);
      expect(tester.takeException(), isNull);
    },
    variant: windows,
  );

  testWidgets(
    'PN036 keeps one live shelf and one scroll position through both endpoints',
    (tester) async {
      final widths = <double>[];
      final list = _key('pn036-rows');
      await workspace(
        tester,
        body: LayoutBuilder(
          builder: (_, constraints) {
            widths.add(constraints.maxWidth);
            return ListView.builder(
              key: const ValueKey('pn036-rows'),
              itemCount: 80,
              itemExtent: 56,
              itemBuilder: (_, i) => Text('第 $i 行'),
            );
          },
        ),
      );
      final scroll = find.descendant(
        of: list,
        matching: find.byType(Scrollable),
      );
      final state = tester.state<ScrollableState>(scroll);
      state.position.jumpTo(720);
      await tester.pumpAndSettle();
      final initial = widths.last;
      for (final collapse in [true, false]) {
        widths.clear();
        await tester.tap(toggle);
        await tester.pump();
        for (var i = 0; i < 10; i++) {
          expect(
            tester.state<ScrollableState>(scroll),
            same(state),
            reason: 'frame $i remounted the shelf',
          );
          expect(state.position.pixels, 720);
          expect(
            widths,
            isEmpty,
            reason: 'frame $i rebuilt the layout with $widths',
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pumpAndSettle();
        expect(tester.state<ScrollableState>(scroll), same(state));
        expect(state.position.pixels, 720);
        expect(widths, hasLength(1));
        expect(
          widths.single,
          collapse ? greaterThan(initial + 100) : closeTo(initial, .01),
        );
      }
      expect(tester.takeException(), isNull);
    },
    variant: windows,
  );

  testWidgets(
    'PN036 keeps both edges of the shelf aligned throughout a toggle',
    (tester) async {
      await workspace(
        tester,
        body: const SizedBox.expand(key: ValueKey('pn036-surface')),
      );
      final surface = _key('pn036-surface');
      final toolbar = _key('desktop-toolbar');
      void expectAligned() {
        final box = tester.renderObject<RenderBox>(surface);
        final target = tester.getRect(toolbar);
        expect(box.localToGlobal(Offset.zero).dx, closeTo(target.left, .5));
        expect(
          box.localToGlobal(Offset(box.size.width, 0)).dx,
          closeTo(target.right, .5),
        );
      }

      expectAligned();
      for (var pass = 0; pass < 2; pass++) {
        await tester.tap(toggle);
        await tester.pump();
        for (var i = 0; i < 7; i++) {
          await tester.pump(const Duration(milliseconds: 32));
          expectAligned();
        }
        await tester.pumpAndSettle();
        expectAligned();
      }
    },
    variant: windows,
  );

  testWidgets(
    'PN036 toggle stays inside the rail and can reverse a running transition',
    (tester) async {
      await workspace(tester);
      final full = tester.getSize(sidebar).width;
      await tester.tap(toggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      final mid = tester.getSize(sidebar).width;
      expect(mid, inExclusiveRange(68, full));
      expect(
        tester.getRect(sidebar).contains(tester.getCenter(toggle)),
        isTrue,
      );
      expect(toggle.hitTestable(), findsOneWidget);
      await tester.tap(toggle);
      await tester.pump();
      expect(tester.getSize(sidebar).width, closeTo(mid, .01));
      await tester.pump(const Duration(milliseconds: 34));
      expect(tester.getSize(sidebar).width, greaterThan(mid));
      await tester.pumpAndSettle();
      expect(tester.getSize(sidebar).width, closeTo(full, .01));
      expect(tester.takeException(), isNull);
    },
    variant: windows,
  );

  testWidgets(
    'PN036 resize during motion can enter and leave the compact layout',
    (tester) async {
      await workspace(tester);
      await tester.tap(toggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      await tester.binding.setSurfaceSize(const Size(600, 520));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getSize(sidebar).width, 68);
      await tester.binding.setSurfaceSize(const Size(1150, 720));
      await tester.pumpAndSettle();
      expect(tester.getSize(sidebar).width, 68);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.getSize(sidebar).width, greaterThan(190));
    },
    variant: windows,
  );

  testWidgets(
    'PN036 repeat book clicks toggle only that branch, chevrons never navigate',
    (tester) async {
      await workspace(tester);
      final row = _key('directory-book-课程');
      final arrow = _key('directory-expand-课程');
      final child = _key('directory-book-课程/上册');
      final other = _key('directory-book-选题/资料');
      Future<void> click(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await click(_key('directory-expand-选题'));
      expect(library.notebook, isNull);
      expect(other, findsOneWidget);
      await click(row);
      expect(library.notebook, '课程');
      expect(child, findsOneWidget);
      final snapshot = library.items;
      await click(arrow);
      expect(child, findsNothing);
      await click(row);
      expect(child, findsOneWidget);
      expect(
        library.items,
        same(snapshot),
        reason: 'toggle should not reload or record the same book',
      );
      await click(row);
      expect(child, findsNothing);
      expect(other, findsOneWidget);
      await click(arrow);
      await click(child);
      expect(library.notebook, '课程/上册');
      expect(_key('directory-book-课程/上册/第一章'), findsOneWidget);
      await click(arrow);
      expect(library.notebook, '课程/上册');
      expect(child, findsNothing);
      await click(arrow);
      expect(_key('directory-book-课程/上册/第一章'), findsOneWidget);
      await click(toggle);
      await click(toggle);
      expect(child, findsOneWidget);
      expect(other, findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: windows,
  );

  testWidgets('PN036 rapid reversal disables closing descendants immediately', (
    tester,
  ) async {
    await workspace(tester);
    final arrow = _key('directory-expand-课程');
    final child = _key('directory-book-课程/上册');
    await tester.tap(arrow);
    await tester.pumpAndSettle();
    expect(child.hitTestable(), findsOneWidget);
    await tester.tap(arrow);
    await tester.pump();
    expect(child.hitTestable(), findsNothing);
    await tester.pump(const Duration(milliseconds: 56));
    await tester.tap(arrow);
    await tester.pumpAndSettle();
    expect(child.hitTestable(), findsOneWidget);
    expect(library.notebook, isNull);
  }, variant: windows);

  testWidgets('PN036 reduced motion snaps both sidebar and branch state', (
    tester,
  ) async {
    await workspace(tester, reduced: true);
    await tester.tap(_key('directory-expand-课程'));
    await tester.pump();
    expect(_key('directory-book-课程/上册').hitTestable(), findsOneWidget);
    await tester.tap(toggle);
    await tester.pump();
    expect(tester.getSize(sidebar).width, 68);
    await tester.tap(toggle);
    await tester.pump();
    expect(tester.getSize(sidebar).width, greaterThan(190));
    expect(_key('directory-book-课程/上册').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: windows);

  testWidgets(
    'PN036 page switch retains the mounted child during and after spring settle',
    (tester) async {
      Widget page(int index) => _app(
        DesktopSpringPageSwitch(
          transitionKey: index,
          child: ListView(children: const [Text('同一个工作区')]),
        ),
      );
      await tester.pumpWidget(page(0));
      final state = tester.state<ScrollableState>(find.byType(Scrollable));
      await tester.pumpWidget(page(1));
      await tester.pump(const Duration(milliseconds: 48));
      expect(
        tester.state<ScrollableState>(find.byType(Scrollable)),
        same(state),
      );
      await tester.pumpAndSettle();
      expect(
        tester.state<ScrollableState>(find.byType(Scrollable)),
        same(state),
      );
    },
    variant: windows,
  );

  testWidgets(
    'PN036 only fetches visible rows of a long shelf and keeps scrolling lazy',
    (tester) async {
      final items = _MeasuredShelf();
      await tester.pumpWidget(
        _app(
          LibraryBrowser(
            items: items,
            parent: '',
            viewKey: 'shelf',
            heading: '',
            manual: false,
            onInsert: (_, _, _) async {},
            onMove: (_, _) async {},
            onNavigate: (_) {},
            empty: const SizedBox.shrink(),
            cardBuilder: (item) =>
                SizedBox(height: 60, child: Text(item.title)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('第 0 本'), findsOneWidget);
      expect(items.reads, inInclusiveRange(1, 60));
      if (defaultTargetPlatform == TargetPlatform.windows) {
        // Dragging a desktop card moves the book. Scroll it with the wheel.
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(find.byType(ListView)),
            scrollDelta: const Offset(0, 620),
          ),
        );
      } else {
        await tester.drag(find.byType(ListView), const Offset(0, -620));
      }
      await tester.pumpAndSettle();
      expect(
        tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
        greaterThan(200),
      );
      expect(items.reads, lessThan(180));
      expect(tester.takeException(), isNull);
    },
    variant: both,
  );

  testWidgets(
    'PN036 Windows actions stay reachable at the minimum window and across breakpoints',
    (tester) async {
      final previous = DesktopWindowController.debugEnableForTest;
      DesktopWindowController.debugEnableForTest = true;
      addTearDown(() => DesktopWindowController.debugEnableForTest = previous);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(480, 380);
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await library.setSection('quick');
      });
      await tester.pumpWidget(_app(AppShell(library: library, host: host)));
      await tester.pumpAndSettle();
      for (final width in [480, 479, 840, 960, 1280, 480]) {
        tester.view.physicalSize = Size(width.toDouble(), 380);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'width $width');
        final search = _key('top-search-btn');
        final upload = _key('top-import-btn');
        final assistant = _key('nav-assistant');
        for (final action in [search, upload, assistant]) {
          expect(action.hitTestable(), findsOneWidget);
        }
        expect(
          tester.getRect(search).overlaps(tester.getRect(upload)),
          isFalse,
        );
        if (width >= 480) {
          expect(_key('desktop-toolbar'), findsOneWidget);
          expect(
            tester.getSize(sidebar).width,
            width < 960 ? 68 : greaterThan(190),
          );
        } else {
          expect(_key('top-settings-btn').hitTestable(), findsOneWidget);
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: windows,
  );

  testWidgets(
    'PN036 Android header fits a narrow screen and idle FAB does not rebuild the shelf',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 700);
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        for (var i = 0; i < 14; i++) {
          await repo.createNotebook('书本 $i');
        }
        await library.refresh();
      });
      await tester.pumpWidget(_app(AppShell(library: library, host: host)));
      await tester.pumpAndSettle();
      final title = _key('mobile-workspace-title');
      final focus = _key('pure-focus-trigger');
      final actions = [
        'top-import-btn',
        'top-search-btn',
        'nav-assistant',
        'top-settings-btn',
      ].map(_key);
      expect(find.text('PureNote'), findsOneWidget);
      expect(
        tester.getRect(title).right,
        lessThanOrEqualTo(tester.getRect(focus).left),
      );
      expect(
        tester.getRect(focus).right,
        lessThanOrEqualTo(tester.getRect(actions.first).left),
      );
      for (final finder in actions) {
        expect(finder.hitTestable(), findsOneWidget);
        expect(
          tester.widget<CloudGlassIconButton>(finder).glassSurface,
          isFalse,
        );
      }
      final shelf = find.byType(LibraryBrowser);
      final screen = tester.widget<LibraryBrowser>(shelf);
      expect(screen.shrinkWrap, isFalse);
      final fab = _key('home-fab-add');
      expect(fab.hitTestable(), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 2900));
      await tester.pumpAndSettle();
      expect(fab.hitTestable(), findsNothing);
      expect(tester.widget<LibraryBrowser>(shelf), same(screen));
      await tester.drag(shelf, const Offset(0, -180));
      await tester.pumpAndSettle();
      expect(fab.hitTestable(), findsOneWidget);
      expect(tester.widget<LibraryBrowser>(shelf), same(screen));
      await tester.pump(const Duration(milliseconds: 2900));
      await tester.pumpAndSettle();
      expect(fab.hitTestable(), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  final header = _key('note-title-header');
  final field = find.descendant(of: header, matching: find.byType(TextField));
  Future<EditorView> openEditor(
    WidgetTester tester,
    String path, {
    bool autoFocus = true,
    NoteEditorEmbedController? controls,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = defaultTargetPlatform == TargetPlatform.windows
        ? const Size(1280, 800)
        : const Size(412, 915);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(
      _app(
        NoteEditorPage(
          key: ValueKey(path),
          library: library,
          host: host,
          relativePath: path,
          autoFocus: autoFocus,
          embedController: controls,
        ),
      ),
    );
    for (
      var i = 0;
      i < 100 && find.byType(EditorView).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 12)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    return tester.widget<EditorView>(find.byType(EditorView));
  }

  testWidgets(
    'PN036 body-first autosave and rename preserve title intent, data and note ID',
    (tester) async {
      final original = (await tester.runAsync(() async {
        final item = await repo.createNote('');
        return repo.readNote(item.relativePath);
      }))!;
      final controls = NoteEditorEmbedController();
      final editor = await openEditor(
        tester,
        original.relativePath,
        controls: controls,
      );
      final scriptCalls = <String>[];
      editor.handle
        ..ready = true
        ..run = (js) async {
          scriptCalls.add(js);
        }
        ..eval = (js) async {
          scriptCalls.add(js);
        }
        ..readHtml = () async => '<p>先记下正文</p>';
      editor.onMessage(const EditorMessage('ready', {}));
      await tester.pumpAndSettle();
      expect(scriptCalls, contains('window.recordingEditor.focus()'));
      editor.onMessage(const EditorMessage('focus-change', {'focused': true}));
      editor.onMessage(const EditorMessage('update', {}));
      await tester.runAsync(() async {
        await controls.saveNow();
      });
      await tester.pumpAndSettle();
      final saved = (await tester.runAsync(
        () => repo.readNote(original.relativePath),
      ))!;
      expect(saved.markdown, contains('先记下正文'));
      expect(saved.id, original.id);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(field.hitTestable(), findsOneWidget);
      await tester.enterText(field, '命名后的速记');
      await tester.runAsync(() async {
        await controls.saveNow();
      });
      await tester.pumpAndSettle();
      final path = host.session.activeEditingPath!;
      final renamed = (await tester.runAsync(() => repo.readNote(path)))!;
      expect(renamed.title, '命名后的速记');
      expect(renamed.id, original.id);
      expect(renamed.markdown, contains('先记下正文'));
      expect(path, '命名后的速记.md');
      await tester.pumpWidget(const SizedBox.shrink());
      await openEditor(tester, path, autoFocus: false);
      expect(tester.widget<TextField>(field).controller!.text, '命名后的速记');
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: both,
  );

  testWidgets(
    'PN036 unnamed quick note keeps editable title through body focus, keyboard and scroll until committed',
    (tester) async {
      final path = (await tester.runAsync(() async {
        await repo.createNote('');
        return (await repo.createNote('')).relativePath;
      }))!;
      expect(path, 'Untitled-2.md');
      final editor = await openEditor(tester, path);
      editor.onMessage(const EditorMessage('focus-change', {'focused': true}));
      tester.view.viewInsets = const FakeViewPadding(bottom: 290);
      await tester.pumpAndSettle();
      expect(
        tester.getSize(header).height,
        greaterThan(40),
        reason: 'autofocus hid the empty title',
      );
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(field.hitTestable(), findsOneWidget);
      editor.onMessage(
        const EditorMessage('scroll', {'y': 170, 'delta': 140, 'max': 1600}),
      );
      await tester.pumpAndSettle();
      expect(field.hitTestable(), findsOneWidget);
      await tester.enterText(field, '   ');
      tester.widget<TextField>(field).focusNode!.unfocus();
      await tester.pumpAndSettle();
      expect(tester.getSize(header).height, greaterThan(40));
      await tester.enterText(field, '课堂笔记');
      await tester.pumpAndSettle();
      expect(
        tester.getSize(header).height,
        greaterThan(40),
        reason: 'still editing the title',
      );
      await tester.testTextInput.receiveAction(TextInputAction.next);
      editor.onMessage(const EditorMessage('focus-change', {'focused': true}));
      await tester.pumpAndSettle();
      expect(tester.getSize(header).height, lessThan(1));
      expect(host.session.title, '课堂笔记');
      tester.view.resetViewInsets();
      await tester.tap(_key('editor-jump-top'));
      await tester.pumpAndSettle();
      expect(field.hitTestable(), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, '课堂笔记');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: both,
  );

  testWidgets(
    'PN036 reopening distinguishes generated names from an explicit Untitled',
    (tester) async {
      final paths = (await tester.runAsync(() async {
        final named = await repo.createNote('课程', title: 'Untitled');
        final pending = await repo.createNote('课程');
        return (named.relativePath, pending.relativePath);
      }))!;
      final pending = await openEditor(tester, paths.$2, autoFocus: false);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      pending.onMessage(
        const EditorMessage('reading-position-restored', {
          'y': 200,
          'max': 1400,
        }),
      );
      await tester.pumpAndSettle();
      expect(field.hitTestable(), findsOneWidget);
      final named = await openEditor(tester, paths.$1);
      expect(tester.widget<TextField>(field).controller!.text, 'Untitled');
      named.onMessage(
        const EditorMessage('scroll', {'y': 200, 'delta': 120, 'max': 1400}),
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(header).height, lessThan(1));
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: both,
  );
}
