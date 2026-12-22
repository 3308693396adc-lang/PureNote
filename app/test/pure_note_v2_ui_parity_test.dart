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
import 'package:recording/ui/developer_settings_page.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/ui/trash_page.dart';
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

  group('PureNote v2 Glacial Aurora & Obsidian Crystal UI Parity', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late _MemSettings settings;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pure-note-v2-parity-');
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

    Widget buildApp(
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

    Future<void> seedSixBooks() async {
      await repo.createNotebook('English');
      await repo.toggleBookStar('English');
      await repo.createNote('English', title: 'Vocabulary');
      await repo.createNotebook('杂事');
      await repo.createNotebook('ECMO-RAFT');
      await repo.createNotebook('选题');
      await repo.createNotebook('油管AI视频');
      await repo.fs.writeBytesAtomic(
        'test.pdf',
        '%PDF-1.4\n%%EOF\n'.codeUnits,
      );
      await library.refresh();
    }

    test('1) Pure Series v1.0 Obsidian/Glacier tokens and 6 accent presets match spec', () {
      expect(accentPresets.keys.toList(), [
        'obsidian',
        'glacier',
        'aurora',
        'lavender',
        'emerald',
        'amber',
      ]);

      final lightMono = recordingTheme(Brightness.light, accent: 'mono');
      final darkMono = recordingTheme(Brightness.dark, accent: 'mono');
      final lightGlacier = recordingTheme(Brightness.light, accent: 'glacier');

      final lightPaper = lightMono.extension<PaperPalette>()!;
      final darkPaper = darkMono.extension<PaperPalette>()!;
      final glacierPaper = lightGlacier.extension<PaperPalette>()!;

      expect(lightPaper.canvas, const Color(0xFFEBECEE));
      expect(lightPaper.ink, const Color(0xFF182032));
      expect(
        lightPaper.hairline,
        const Color.fromARGB(255, 118, 126, 140).withValues(alpha: 0.18),
      );
      expect(darkPaper.canvas, const Color(0xFF111214));
      expect(darkPaper.ink, const Color(0xFFF1F5FF));
      expect(
        darkPaper.hairline,
        const Color.fromARGB(255, 216, 222, 232).withValues(alpha: 0.14),
      );

      expect(lightMono.colorScheme.primary, const Color(0xFF141923));
      expect(darkMono.colorScheme.primary, const Color(0xFFF1F5FF));
      expect(darkMono.colorScheme.onPrimary, const Color(0xFF0B101B));
      expect(lightGlacier.colorScheme.primary, const Color(0xFF2563EB));
      expect(glacierPaper.canvas, const Color(0xFFD5DFF6));
    });

    testWidgets(
      '2) Desktop 1366x820 matches pure_v2_note: centered 4-slot island, 3 top circles, +新建书本/导入 header, 4-column hardcover shelf, zero home-fab-add',
      (tester) async {
        await setViewport(tester, const Size(1366, 820));
        await tester.runAsync(seedSixBooks);

        await tester.pumpWidget(buildApp(AppShell(library: library, host: host)));
        await tester.pumpAndSettle();

        // Top bar: centered 4-slot island + 3 white circular action buttons, no sidebar
        expect(find.byType(LiquidAmbientCanvas), findsWidgets);
        expect(find.byKey(const ValueKey('shell-liquid-drawer')), findsNothing);
        expect(find.byKey(const ValueKey('home-section-pill')), findsOneWidget);
        for (final tabKey in const [
          'home-tab-books',
          'home-tab-recent',
          'home-tab-quick',
          'home-tab-starred',
        ]) {
          expect(find.byKey(ValueKey(tabKey)), findsOneWidget);
        }
        expect(find.byKey(const ValueKey('top-search-btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('nav-assistant')), findsOneWidget);
        expect(find.byKey(const ValueKey('top-settings-btn')), findsOneWidget);

        // Desktop body header: 书本 + count, +新建书本 & 导入
        expect(find.text('书本'), findsWidgets);
        expect(find.text('新建书本'), findsOneWidget);
        expect(find.byKey(const ValueKey('top-import-btn')),findsOneWidget);
        expect(find.byTooltip('导入文件'),findsOneWidget);
        expect(find.text('导入'),findsNothing);

        // 4-column micro-spine water-drop book cards (5th wraps to row 2)
        final cards = find.byType(PaperHardcoverBookCard);
        expect(cards, findsNWidgets(6));
        final r0 = tester.getRect(cards.at(0));
        final r3 = tester.getRect(cards.at(3));
        final r4 = tester.getRect(cards.at(4));
        expect(r3.top, closeTo(r0.top, 2.0));
        expect(r4.top, greaterThan(r0.bottom + 8.0));

        // Desktop removes redundant floating action button completely
        expect(find.byKey(const ValueKey('home-fab-add')), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '3) Android 390x844 matches android_v3_note: top 3 white buttons, full-width recessed slot, compact single-column list panel, white water-drop FAB',
      (tester) async {
        await setViewport(tester, const Size(390, 844));
        await tester.runAsync(seedSixBooks);

        await tester.pumpWidget(buildApp(AppShell(library: library, host: host)));
        await tester.pumpAndSettle();

        // Top bar right has 3 white circular buttons & full-width 4-slot bar below
        expect(find.byKey(const ValueKey('top-search-btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('nav-assistant')), findsOneWidget);
        expect(find.byKey(const ValueKey('top-settings-btn')), findsOneWidget);

        final pillRect = tester.getRect(
          find.byKey(const ValueKey('home-section-pill')),
        );
        expect(pillRect.width, greaterThan(300));
        expect(pillRect.top, greaterThan(48));

        // Mobile uses single-column compact white-crystal panel, no 2-col book cards, no chevron
        expect(find.byType(PaperHardcoverBookCard), findsNothing);
        expect(find.byType(CloudGlassPanel), findsOneWidget);
        expect(find.byType(CloudGlassRowTile), findsNWidgets(6));
        expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
        expect(find.text('PDF'), findsWidgets);

        // Mobile retains home-fab-add in luminous white water-drop style (never black)
        final fab = find.byKey(const ValueKey('home-fab-add'));
        expect(fab, findsOneWidget);
        final fabFinder = find.descendant(
          of: fab,
          matching: find.byType(StudioCircleFab),
          matchRoot: true,
        );
        expect(fabFinder, findsOneWidget);
        final decorated = tester
            .widgetList<DecoratedBox>(
              find.descendant(
                of: fabFinder,
                matching: find.byType(DecoratedBox),
              ),
            )
            .where((b) => b.decoration is BoxDecoration)
            .map((b) => b.decoration as BoxDecoration)
            .where((d) => d.shape == BoxShape.circle && d.gradient != null)
            .first;
        final gradColors = (decorated.gradient! as LinearGradient).colors;
        expect(gradColors.first.computeLuminance(), greaterThan(0.80));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '4) Desktop inner pages enforce 720px centered constraint & SettingsPage exposes appearance presets, PureCloud §5.2 status, and collapsed advanced expansion',
      (tester) async {
        await setViewport(tester, const Size(1366, 820));

        // SettingsPage: maxWidth 720 centered + 5 accent dots + collapsed More Advanced Settings
        await tester.pumpWidget(buildApp(SettingsPage(host: host)));
        await tester.pumpAndSettle();

        final settingsShell = find.byType(PureCenteredBody);
        expect(settingsShell, findsOneWidget);
        final settingsWidth = tester.getRect(
          find.descendant(
            of: settingsShell,
            matching: find.byKey(const ValueKey('settings-main-list')),
          ),
        ).width;
        expect(settingsWidth, lessThanOrEqualTo(720.0));

        for (final key in accentPresets.keys) {
          expect(
            find.byKey(ValueKey('settings-accent-dot-$key')),
            findsOneWidget,
          );
        }
        await tester.tap(find.byKey(const ValueKey('settings-accent-dot-glacier')));
        await tester.pumpAndSettle();
        expect(settings.accent, 'glacier');

        // Core PureCloud sync controls visible on first screen; advanced font/backup hidden initially
        expect(find.text('自定义网盘同步'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('drive-selector')),
          findsOneWidget,
        );
        expect(find.text('备份整个记录库'), findsNothing);
        expect(
          find.byKey(const ValueKey('settings-font-scale-slider')),
          findsNothing,
        );

        final advBtn = find.byKey(
          const ValueKey('settings-more-advanced-expansion'),
        );
        await tester.scrollUntilVisible(
          advBtn,
          200,
          scrollable: find
              .descendant(
                of: find.byType(SettingsPage),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        await tester.tap(advBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('settings-font-scale-slider')),
          findsOneWidget,
        );
        expect(find.text('备份整个记录库'), findsOneWidget);

        // DeveloperSettingsPage & TrashPage also obey 720px maxWidth constraint
        await tester.pumpWidget(buildApp(TrashPage(library: library)));
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
          if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
        }
        await tester.pumpAndSettle();
        final trashCentered = find.byType(PureCenteredBody);
        expect(trashCentered, findsOneWidget);
        expect(
          tester.widget<PureCenteredBody>(trashCentered).maxWidth,
          720.0,
        );

        await tester.pumpWidget(buildApp(DeveloperSettingsPage(host: host)));
        await tester.pumpAndSettle();
        final devRect = tester.getRect(
          find.byKey(const ValueKey('developer-settings-list')),
        );
        expect(devRect.width, lessThanOrEqualTo(720.0));
        expect(devRect.center.dx, closeTo(1366 / 2, 2.0));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
