import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/accent.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/theme/glass_surface.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/ui/home_atelier_header.dart';
import 'package:recording/ui/note_editor_page.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/ui/visual_identity_picker.dart';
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

  group('White Liquid Glass & Collapsible Sidebar Redesign Regressions', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late _MemSettings settings;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('white-liquid-glass-');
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
      double textScale = 1.0,
    }) {
      return MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: recordingTheme(brightness, accent: settings.accent),
        builder: (context, inner) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: inner ?? const SizedBox.shrink(),
        ),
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
      bool Function() condition, {
      int maxTicks = 80,
    }) async {
      for (var i = 0; i < maxTicks; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        if (condition()) break;
      }
      await tester.pumpAndSettle();
    }

    testWidgets(
      '1) Collapsible sidebar shell: hamburger-only top-left, no brand/logo, no bottom bar, no clock/motto, Books first, Records & AI merged into spring drawer',
      (tester) async {
        await setViewport(tester, const Size(390, 844));
        await tester.runAsync(() async {
          await repo.createNotebook('临床医学');
          final older = await repo.createNote('临床医学', title: '较早复习笔记');
          final latest = await repo.createNote('临床医学', title: '刚刚编辑的记录');
          await File('${root.path}/${older.relativePath}')
              .setLastModified(DateTime(2026, 1, 10));
          await File('${root.path}/${latest.relativePath}')
              .setLastModified(DateTime(2026, 11, 20));
          await library.refresh();
        });

        await tester.pumpWidget(wrap(AppShell(library: library, host: host)));
        await pumpUntil(
          tester,
          () => find.text('临床医学').evaluate().isNotEmpty,
        );

        // Pure Series Spec v1.0 §4.6 default Obsidian neutral canvas & accent tokens
        final theme = Theme.of(tester.element(find.byType(AppShell)));
        final paper = theme.extension<PaperPalette>()!;
        expect(paper.canvas, const Color(0xFFEBECEE));
        expect(paper.surface, const Color(0xFFFDFEFE));
        expect(theme.colorScheme.primary, const Color(0xFF141923));
        expect(accentColor('obsidian', ''), const Color(0xFF09090B));
        expect(accentColor('mono', ''), const Color(0xFF09090B));
        expect(accentColor('blue', ''), const Color(0xFF09090B));
        expect(accentColor('glacier', ''), const Color(0xFF2563EB));

        // Pure top bar: zero top-left hamburger menu, zero brand/logo, Search + AI + Settings on top-right
        expect(find.byKey(const ValueKey('shell-menu-btn')), findsNothing);
        expect(find.byKey(const ValueKey('shell-liquid-drawer')), findsNothing);
        expect(find.byKey(const ValueKey('home-focus-shortcut')), findsNothing);
        expect(find.byKey(const ValueKey('top-calendar-btn')), findsNothing);
        expect(find.byKey(const ValueKey('top-search-btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('nav-assistant')), findsOneWidget);
        expect(find.byKey(const ValueKey('top-settings-btn')), findsOneWidget);
        expect(find.byType(RecordingBrandMark), findsNothing);
        expect(find.text('Recording'), findsNothing);
        expect(find.byType(LiquidDock), findsNothing);

        // Clock & encouraging motto header completely removed
        expect(find.byKey(const ValueKey('home-atelier-header')), findsNothing);
        expect(find.byType(ModernMinimalClock), findsNothing);
        expect(find.byType(ArtisticMottoDisplay), findsNothing);

        // Opens directly onto Books first
        expect(library.section, 'all');
        expect(find.text('临床医学'), findsOneWidget);

        // Segmented order: 书本 | 最近 | 速记 | 收藏
        final booksX =
            tester.getCenter(find.byKey(const ValueKey('home-tab-books'))).dx;
        final recentX =
            tester.getCenter(find.byKey(const ValueKey('home-tab-recent'))).dx;
        final quickX =
            tester.getCenter(find.byKey(const ValueKey('home-tab-quick'))).dx;
        final starredX =
            tester.getCenter(find.byKey(const ValueKey('home-tab-starred'))).dx;
        expect(booksX, lessThan(recentX));
        expect(recentX, lessThan(quickX));
        expect(quickX, lessThan(starredX));

        // Switch to Recent tab: newest record appears first, and rows render without leading icons
        await tester.tap(find.byKey(const ValueKey('home-tab-recent')));
        await pumpUntil(
          tester,
          () => find.text('刚刚编辑的记录').evaluate().isNotEmpty,
        );
        expect(find.text('刚刚编辑的记录'), findsOneWidget);
        expect(find.text('较早复习笔记'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('刚刚编辑的记录')).dy,
          lessThan(tester.getTopLeft(find.text('较早复习笔记')).dy),
        );
        final noteRow = find.ancestor(
          of: find.text('刚刚编辑的记录'),
          matching: find.byType(CloudGlassRowTile),
        );
        expect(tester.widget<CloudGlassRowTile>(noteRow).showLeading, isFalse);
        expect(
          find.descendant(
            of: noteRow,
            matching: find.byIcon(Icons.description_outlined),
          ),
          findsNothing,
        );

        // Navigate directly to AI Assistant via top-right icon -> back arrow returns home
        await tester.tap(find.byKey(const ValueKey('nav-assistant')));
        await pumpUntil(
          tester,
          () => find.byKey(const ValueKey('ai-welcome-view')).evaluate().isNotEmpty,
        );
        expect(find.byKey(const ValueKey('chat-scope-picker')), findsOneWidget);
        expect(find.byKey(const ValueKey('ai-back-btn')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('ai-back-btn')));
        await tester.pumpAndSettle();

        // Open Settings via top-right icon -> verify home clock/motto setting is gone and Trash is present
        await tester.tap(find.byKey(const ValueKey('top-settings-btn')));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsPage), findsOneWidget);
        expect(
          find.byKey(const ValueKey('settings-motto-entry')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '2) Books & records remove all leading icons & icon editors while preserving legacy appearance sidecars intact',
      (tester) async {
        await setViewport(tester, const Size(412, 860));
        late String legacyAppearancePath;
        late String notePath;
        const legacySidecar = '{"schema":1,"icon":"health","color":4281174632}';
        await tester.runAsync(() async {
          await repo.createNotebook('内科笔记本');
          final note = await repo.createNote('内科笔记本', title: '呼吸系统整理');
          notePath = note.relativePath;
          legacyAppearancePath = '内科笔记本/.recording/appearance.json';
          await repo.fs.ensureDir('内科笔记本/.recording');
          await repo.fs.writeStringAtomic(legacyAppearancePath, legacySidecar);
          await library.refresh();
        });

        await tester.pumpWidget(wrap(AppShell(library: library, host: host)));
        await pumpUntil(
          tester,
          () => find.text('内科笔记本').evaluate().isNotEmpty,
        );

        // Mobile 412x860 Books uses compact single-column CloudGlassRowTile without leading icons
        final bookRow = find.ancestor(
          of: find.text('内科笔记本'),
          matching: find.byType(CloudGlassRowTile),
        );
        expect(bookRow, findsOneWidget);
        expect(tester.widget<CloudGlassRowTile>(bookRow).showLeading, isFalse);
        expect(find.byType(PaperHardcoverBookCard), findsNothing);
        expect(
          find.descendant(
            of: bookRow,
            matching: find.byIcon(Icons.menu_book_outlined),
          ),
          findsNothing,
        );

        // Book menu no longer exposes icon/color customization
        await tester.tap(find.byKey(const ValueKey('book-menu-内科笔记本')));
        await tester.pumpAndSettle();
        expect(find.text('修改图标与颜色'), findsNothing);
        expect(find.text('重命名'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // New book dialog also omits icon selection row
        await tester.tap(find.byKey(const ValueKey('home-fab-add')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('fab-action-book')));
        await tester.pumpAndSettle();
        expect(find.text('选择图标与颜色'), findsNothing);
        expect(find.text('使用默认样式'), findsNothing);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

        // Records in Recent tab omit leading icons and icon customization menu
        await tester.tap(find.byKey(const ValueKey('home-tab-recent')));
        await pumpUntil(
          tester,
          () => find.text('呼吸系统整理').evaluate().isNotEmpty,
        );
        final recordRow = find.ancestor(
          of: find.text('呼吸系统整理'),
          matching: find.byType(CloudGlassRowTile),
        );
        expect(recordRow, findsOneWidget);
        expect(tester.widget<CloudGlassRowTile>(recordRow).showLeading, isFalse);
        expect(find.byType(IdentityAvatar), findsNothing);
        await tester.longPress(find.text('呼吸系统整理'));
        await tester.pumpAndSettle();
        expect(find.text('图标与封面'), findsNothing);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // NoteEditorPage also omits IdentityAvatar and icon editor menu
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
        expect(find.byType(IdentityAvatar), findsNothing);
        await tester.tap(find.byKey(const ValueKey('note-more-menu')));
        await tester.pumpAndSettle();
        expect(find.text('图标与封面'), findsNothing);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // Legacy sidecar file on disk remains untouched byte-for-byte
        final afterSidecar = await tester.runAsync(
          () => repo.fs.readString(legacyAppearancePath),
        );
        expect(afterSidecar, legacySidecar);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '3) NoteEditorPage keeps top jump-to-top/bottom capsule and removes redundant bottom-right jump buttons in both expanded & collapsed toolbars',
      (tester) async {
        await setViewport(tester, const Size(390, 844));
        late String notePath;
        await tester.runAsync(() async {
          await repo.createNotebook('基础');
          final note = await repo.createNote('基础', title: '第二节');
          notePath = note.relativePath;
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
          () => find.byKey(const ValueKey('floating-format-toolbar')).evaluate().isNotEmpty,
        );

        // Top AppBar retains jump-top and jump-bottom
        expect(find.byKey(const ValueKey('editor-jump-top')), findsOneWidget);
        expect(find.byKey(const ValueKey('editor-jump-bottom')), findsOneWidget);

        // Bottom expanded toolbar has NO duplicate jump-top/jump-bottom buttons
        expect(find.byKey(const ValueKey('toolbar-jump-top')), findsNothing);
        expect(find.byKey(const ValueKey('toolbar-jump-bottom')), findsNothing);

        // Collapse toolbar -> still NO bottom-right jump-top/jump-bottom buttons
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
        expect(find.text('格式'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '4) Ultra-narrow 320x680 with 1.45x text scale in both light & dark modes renders cleanly with zero overflow',
      (tester) async {
        await tester.runAsync(() async {
          await repo.createNotebook('医学英语');
          await repo.createNote('医学英语', title: '逻辑连接词整理');
          await library.refresh();
        });

        for (final brightness in [Brightness.light, Brightness.dark]) {
          await setViewport(tester, const Size(320, 680));
          await tester.pumpWidget(
            wrap(
              AppShell(library: library, host: host),
              brightness: brightness,
              textScale: 1.45,
            ),
          );
          await pumpUntil(
            tester,
            () => find.text('医学英语').evaluate().isNotEmpty,
          );
          expect(tester.takeException(), isNull);

          await tester.tap(find.byKey(const ValueKey('nav-assistant')));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('ai-back-btn')), findsOneWidget);
          expect(tester.takeException(), isNull);

          await tester.tap(find.byKey(const ValueKey('ai-back-btn')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        }
      },
    );
  });
}
