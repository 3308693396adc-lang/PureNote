import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/mindmap/mindmap_models.dart';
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
import 'package:recording/ui/mindmap_canvas.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

class _FastLibrary extends LibraryController {
  _FastLibrary(super.repo) {
    loading = false;
  }

  @override
  Future<void> refresh() async {
    notifyListeners();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'White Liquid Glass theme tokens, mindmap tones and settings migration preserve user & unknown fields',
    () async {
      final fresh = AppSettings();
      expect(fresh.accent, 'obsidian');
      expect(
        accentColor(fresh.accent, fresh.accentHex),
        const Color(0xFF09090B),
      );

      final lightTheme = recordingTheme(Brightness.light, accent: fresh.accent);
      final darkTheme = recordingTheme(Brightness.dark, accent: fresh.accent);
      final lightPaper = lightTheme.extension<PaperPalette>()!;
      final darkPaper = darkTheme.extension<PaperPalette>()!;

      expect(lightPaper.canvas, const Color(0xFFEBECEE));
      expect(lightPaper.sheet, const Color(0xFFFDFEFE));
      expect(lightPaper.subtleFill, const Color(0xFFF5F6F7));
      expect(lightPaper.hairline.toARGB32(), 0x2E767E8C);
      expect(lightPaper.ink, const Color(0xFF182032));
      expect(darkPaper.canvas, const Color(0xFF111214));
      expect(darkPaper.sheet, const Color(0xFF202228));
      expect(darkPaper.subtleFill, const Color(0xFF0C0E13));
      expect(darkPaper.ink, const Color(0xFFF1F5FF));

      expect(
        mindMapToneColor(MindMapTone.pine, lightPaper),
        const Color(0xFF15803D),
      );
      expect(
        mindMapToneColor(MindMapTone.amber, lightPaper),
        const Color(0xFFF59E0B),
      );
      expect(
        mindMapToneColor(MindMapTone.indigo, lightPaper),
        const Color(0xFF525252),
      );
      expect(
        mindMapToneColor(MindMapTone.cinnabar, lightPaper),
        const Color(0xFFB84B59),
      );

      // Legacy config with untouched previous default 'amber' upgrades to 'obsidian' once
      // while preserving unknown future fields.
      final upgraded = AppSettings.fromJson({
        'accent': 'amber',
        'paperThemeVersion': 1,
        'theme': 'system',
        'futureExperimentalFlag': {'keep': true, 'version': 99},
      });
      expect(upgraded.accent, 'obsidian');
      expect(upgraded.paperThemeVersion, 4);
      final savedMap =
          jsonDecode(jsonEncode(upgraded.toJson())) as Map<String, dynamic>;
      expect(savedMap['accent'], 'obsidian');
      expect(savedMap['paperThemeVersion'], 4);
      expect(savedMap['futureExperimentalFlag'], {'keep': true, 'version': 99});

      // v3 config where user explicitly chose 'graphite' keeps 'graphite'.
      final preserved = AppSettings.fromJson({
        'paperThemeVersion': 3,
        'accent': 'graphite',
        'theme': 'dark',
      });
      expect(preserved.accent, 'graphite');
    },
  );

  test(
    'AppSettings pure-notes contract preserves legacy audio/voice JSON keys without exposing recording code',
    () async {
      final legacy = AppSettings.fromJson({
        'theme': 'dark',
        'language': 'zh',
        'accent': 'mono',
        'paperThemeVersion': 3,
        'recordingPrompt': 'legacy-prompt-data',
        'aiVoiceCallEnabled': true,
        'aiVoiceEngine': 'deepseek',
        'aiVoiceId': 'stella',
        'aiVoiceAudioRoute': 'speaker',
        'futureNoteFlag': 'preserve-me',
      });
      expect(legacy.theme, 'dark');
      expect(legacy.language, 'zh');
      expect(legacy.accent, 'obsidian');
      expect(legacy.paperThemeVersion, 4);
      final encoded = jsonDecode(jsonEncode(legacy.toJson())) as Map<String, dynamic>;
      expect(encoded['theme'], 'dark');
      expect(encoded['language'], 'zh');
      expect(encoded['accent'], 'obsidian');
      expect(encoded['recordingPrompt'], 'legacy-prompt-data');
      expect(encoded['aiVoiceCallEnabled'], isTrue);
      expect(encoded['aiVoiceEngine'], 'deepseek');
      expect(encoded['aiVoiceId'], 'stella');
      expect(encoded['aiVoiceAudioRoute'], 'speaker');
      expect(encoded['futureNoteFlag'], 'preserve-me');

      final fresh = AppSettings();
      final freshMap = jsonDecode(jsonEncode(fresh.toJson())) as Map<String, dynamic>;
      expect(freshMap.containsKey('recordingPrompt'), isFalse);
      expect(freshMap.containsKey('aiVoiceCallEnabled'), isFalse);
      expect(freshMap.containsKey('aiVoiceEngine'), isFalse);
      expect(freshMap.containsKey('aiVoiceId'), isFalse);
      expect(freshMap.containsKey('aiVoiceAudioRoute'), isFalse);
      expect(fresh.pureCloudSyncRoot, '/gdrive/Pure Series/PureNote');
      expect(fresh.aiStyle, 'balanced');
      expect(fresh.aiAgentTools, isTrue);
    },
  );

  group('Warm Paper responsive shell, studio recorder and settings UI', () {
    late Directory root;
    late _FastLibrary library;
    late AppSettings settings;
    late VaultServer server;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('warm-paper-ui-');
      library = _FastLibrary(VaultRepository(DirectoryVaultFs(root)));
      settings = AppSettings(vaultPath: root.path, language: 'zh');
      server = VaultServer(library.repo.fs);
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

    Widget wrap(Widget home, {Brightness brightness = Brightness.light}) {
      return MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('zh'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: recordingTheme(brightness, accent: settings.accent),
        home: home,
      );
    }

    testWidgets(
      'AppShell enforces clean top-right utility navigation across desktop and mobile without menu drawer, bottom dock or brand clutter',
      (tester) async {
        addTearDown(() => tester.binding.setSurfaceSize(null));

        for (final size in const [Size(768, 820), Size(767, 844)]) {
          await tester.binding.setSurfaceSize(size);
          await tester.pumpWidget(wrap(AppShell(library: library, host: host)));
          await tester.pump(const Duration(milliseconds: 200));

          expect(find.byKey(const ValueKey('shell-menu-btn')), findsNothing);
          expect(
            find.byKey(const ValueKey('shell-liquid-drawer')),
            findsNothing,
          );
          expect(find.byKey(const ValueKey('top-search-btn')), findsOneWidget);
          expect(find.byKey(const ValueKey('nav-assistant')), findsOneWidget);
          expect(
            find.byKey(const ValueKey('top-settings-btn')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('home-focus-shortcut')),
            findsNothing,
          );
          expect(find.byKey(const ValueKey('top-calendar-btn')), findsNothing);
          expect(find.byType(RecordingBrandMark), findsNothing);
          expect(find.text('Recording'), findsNothing);
          expect(find.byType(LiquidDock), findsNothing);
          expect(
            find.byKey(const ValueKey('studio-desktop-sidebar')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('desktop-workspace-pill')),
            findsNothing,
          );
          expect(find.byKey(const ValueKey('nav-knowledge')), findsNothing);
          expect(tester.takeException(), isNull);
        }

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'AppShell and HomePage render valid MaterialIcons across desktop and mobile with zero recording UI',
      (tester) async {
        addTearDown(() => tester.binding.setSurfaceSize(null));

        for (final size in const [Size(1280, 820), Size(390, 844)]) {
          await tester.binding.setSurfaceSize(size);
          await tester.pumpWidget(wrap(AppShell(library: library, host: host)));
          await tester.pumpAndSettle();

          final icons = tester.widgetList<Icon>(find.byType(Icon)).toList();
          expect(icons, isNotEmpty);
          for (final iconWidget in icons) {
            expect(iconWidget.icon?.fontFamily, 'MaterialIcons');
            expect(iconWidget.icon?.codePoint, greaterThan(0));
          }
          expect(find.text('本地录音'), findsNothing);
          expect(find.text('数字录音舱'), findsNothing);
          expect(find.textContaining('录音'), findsNothing);
          if (size.width < 720) {
            expect(find.byKey(const ValueKey('home-fab-add')), findsOneWidget);
          } else {
            expect(find.byKey(const ValueKey('home-fab-add')), findsNothing);
            expect(find.byTooltip('新建书本'), findsWidgets);
          }
          expect(tester.takeException(), isNull);
        }

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'SettingsPage renders minimal 4-group layout on desktop and mobile with Developer options reachable',
      (tester) async {
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.binding.setSurfaceSize(const Size(1200, 800));
        await tester.pumpWidget(
          wrap(SettingsPage(host: host), brightness: Brightness.dark),
        );
        await tester.pumpAndSettle();

        final desktopScroll = find
            .descendant(
              of: find.byType(SettingsPage),
              matching: find.byType(Scrollable),
            )
            .first;
        expect(find.text('自定义网盘同步'), findsOneWidget);
        expect(find.text('AI'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('外观'),
          200,
          scrollable: desktopScroll,
        );
        expect(find.text('外观'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('黑色'),
          200,
          scrollable: desktopScroll,
        );
        expect(find.text('黑色'), findsOneWidget);
        final advancedTile = find.byKey(
          const ValueKey('settings-more-advanced-expansion'),
        );
        await tester.scrollUntilVisible(
          advancedTile,
          200,
          scrollable: desktopScroll,
        );
        await tester.pumpAndSettle();
        await tester.tap(advancedTile);
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('备份整个记录库'),
          200,
          scrollable: desktopScroll,
        );
        await tester.pumpAndSettle();
        expect(find.text('数据与安全'), findsOneWidget);
        expect(find.text('备份整个记录库'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.binding.setSurfaceSize(const Size(360, 800));
        await tester.pumpAndSettle();
        final mobileScroll = find
            .descendant(
              of: find.byType(SettingsPage),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('settings-developer-entry')),
          240,
          scrollable: mobileScroll,
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('settings-developer-entry')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(DeveloperSettingsPage), findsOneWidget);
        final devScroll = find
            .descendant(
              of: find.byType(DeveloperSettingsPage),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          find.text('视觉效果'),
          240,
          scrollable: devScroll,
        );
        await tester.pumpAndSettle();
        expect(find.text('视觉效果'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
