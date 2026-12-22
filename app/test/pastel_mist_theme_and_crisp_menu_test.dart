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
import 'package:recording/ui/compact_more_menu.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/ui/home_page.dart';
import 'package:recording/ui/settings_page.dart';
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

  group('Pastel-Mist White Palette & Crisp Non-Frosted Menu Polish', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late _MemSettings settings;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pastel-mist-menu-');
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
      String glassMode = 'full',
      double textScale = 1.0,
    }) {
      return MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: recordingTheme(
          brightness,
          glassEffects: glassMode,
          accent: settings.accent,
        ),
        builder: (context, inner) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: inner ?? const SizedBox.shrink(),
        ),
        home: child,
      );
    }

    test(
      '1) PaperPalette & recordingTheme expose pastel-mist cool tokens, deep ocean ink, and crisp popup/menu themes',
      () {
        final lightTheme = recordingTheme(Brightness.light);
        final darkTheme = recordingTheme(Brightness.dark);
        final light = lightTheme.extension<PaperPalette>()!;
        final dark = darkTheme.extension<PaperPalette>()!;

        // Light mode: Pure Series Obsidian clean frost-silver backdrop + crisp surface tokens
        expect(light.canvas, const Color(0xFFEBECEE));
        expect(light.surface, const Color(0xFFFDFEFE));
        expect(light.mistLavender, const Color(0xFFF5F5F6));
        expect(light.mistMint, isNot(equals(Colors.transparent)));
        expect(light.menuSurface.a, greaterThan(0.95));
        expect(light.menuBorder, light.refractBottomColor);
        expect(light.menuActiveFill, const Color(0xFFF7F7F8));
        expect(light.menuActiveInk, const Color(0xFF141923));
        expect(lightTheme.colorScheme.primary, const Color(0xFF141923));
        expect(accentPresets['obsidian'], const Color(0xFF09090B));

        // Dark mode: Deep carbon obsidian with high-contrast soft-white ink
        expect(dark.canvas, const Color(0xFF111214));
        expect(dark.ink, const Color(0xFFF1F5FF));
        expect(dark.menuSurface.a, greaterThan(0.95));
        expect(dark.menuActiveFill, const Color(0xFF202228));
        expect(
          dark.ink.computeLuminance(),
          greaterThan(dark.canvas.computeLuminance() + 0.7),
        );

        // PopupMenuTheme, MenuTheme, BottomSheetTheme and DialogTheme share crisp menu surface
        expect(lightTheme.popupMenuTheme.color, light.menuSurface);
        expect(lightTheme.popupMenuTheme.surfaceTintColor, Colors.transparent);
        expect(lightTheme.bottomSheetTheme.backgroundColor, light.menuSurface);
        expect(lightTheme.dialogTheme.backgroundColor, light.menuSurface);
        expect(darkTheme.popupMenuTheme.color, dark.menuSurface);
        expect(light.menuShadows.length, greaterThanOrEqualTo(2));
      },
    );

    testWidgets(
      '2) AppShell drawer, drawer scrim, action sheets, and FAB create menu render crisp surfaces with zero frosted BackdropFilter blur',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });

        await tester.runAsync(() async {
          await repo.createNotebook('内科护理学');
          await library.refresh();
        });

        await tester.pumpWidget(
          wrap(AppShell(library: library, host: host), glassMode: 'full'),
        );
        await tester.pumpAndSettle();

        // Ambient pastel-mist canvas wraps full shell including the top bar
        final canvasFinder = find.byType(LiquidAmbientCanvas);
        expect(canvasFinder, findsOneWidget);
        expect(find.byKey(const ValueKey('shell-menu-btn')), findsNothing);
        expect(find.byKey(const ValueKey('shell-liquid-drawer')), findsNothing);
        expect(
          find.descendant(
            of: canvasFinder,
            matching: find.byKey(const ValueKey('top-search-btn')),
          ),
          findsOneWidget,
        );

        // Embedded HomePage scaffold stays transparent so the pastel-mist canvas shines through
        final homeScaffold = tester.widget<Scaffold>(
          find.descendant(
            of: find.byType(HomePage),
            matching: find.byType(Scaffold),
          ),
        );
        expect(homeScaffold.backgroundColor, Colors.transparent);

        // Verify pure FAB create sheet uses crisp non-frosted surface without Recording/Trash clutter
        await tester.tap(find.byKey(const ValueKey('home-fab-add')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('fab-action-quick')), findsOneWidget);
        expect(find.byKey(const ValueKey('fab-action-book')), findsOneWidget);
        expect(find.byKey(const ValueKey('fab-action-audio')), findsNothing);
        expect(find.byKey(const ValueKey('fab-action-trash')), findsNothing);
        expect(find.byType(BackdropFilter), findsNothing);

        // Dismiss sheet & open Settings directly via top-right icon -> transparent AppBar lets pastel canvas breathe
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('top-settings-btn')));
        await tester.pumpAndSettle();
        final settingsAppBar = tester.widget<AppBar>(
          find.descendant(
            of: find.byType(SettingsPage),
            matching: find.byType(AppBar),
          ),
        );
        expect(settingsAppBar.backgroundColor, Colors.transparent);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      '3) showRecordingActions and CompactMoreMenu use crisp porcelain menu surfaces without frosted blur',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(420, 860);
        await tester.binding.setSurfaceSize(const Size(420, 860));
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });

        String? picked;
        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: Builder(
                builder: (context) => Column(
                  children: [
                    ElevatedButton(
                      onPressed: () async {
                        picked = await showRecordingActions<String>(
                          context,
                          title: '菜单操作',
                          actions: const [
                            RecordingAction('copy', Icons.copy_rounded, '复制'),
                            RecordingAction(
                              'delete',
                              Icons.delete_outline_rounded,
                              '删除',
                              destructive: true,
                            ),
                          ],
                        );
                      },
                      child: const Text('Open Action Menu'),
                    ),
                    CompactMoreMenu<String>(
                      tooltip: '更多',
                      onSelected: (v) => picked = v,
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'export', child: Text('导出文档')),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            glassMode: 'full',
          ),
        );

        await tester.tap(find.text('Open Action Menu'));
        await tester.pumpAndSettle();
        expect(find.text('菜单操作'), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);
        await tester.tap(find.text('复制'));
        await tester.pumpAndSettle();
        expect(picked, 'copy');

        await tester.tap(find.byTooltip('更多'));
        await tester.pumpAndSettle();
        expect(find.text('导出文档'), findsOneWidget);
        await tester.tap(find.text('导出文档'));
        await tester.pumpAndSettle();
        expect(picked, 'export');
        expect(tester.takeException(), isNull);
      },
    );
  });
}
