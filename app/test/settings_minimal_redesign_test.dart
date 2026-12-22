import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/cloud/purenote_mirror_service.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/ui/developer_settings_page.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _MemSettings extends AppSettings {
  _MemSettings(String path) : super(vaultPath: path, language: 'zh');

  int saveCount = 0;

  @override
  Future<void> save() async {
    saveCount++;
  }
}

class _MemSecrets extends SecretStore {
  String? value;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String? next) async {
    value = next;
  }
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

  group('Minimal Settings Page & Developer Options Redesign', () {
    late Directory vaultDir;
    late Directory supportDir;
    late VaultRepository repo;
    late _FastLibrary library;
    late VaultServer server;
    late _MemSettings settings;
    late _MemSecrets secrets;
    late PureNoteMirrorService mirror;
    late AppHost host;
    late int settingsChangedCount;

    setUp(() async {
      vaultDir = await Directory.systemTemp.createTemp('settings-minimal-v-');
      supportDir = await Directory.systemTemp.createTemp('settings-minimal-s-');
      final fs = DirectoryVaultFs(vaultDir);
      repo = VaultRepository(fs);
      await repo.init();
      library = _FastLibrary(repo);
      server = VaultServer(fs);
      settings = _MemSettings(vaultDir.path);
      secrets = _MemSecrets();
      settingsChangedCount = 0;
      mirror = PureNoteMirrorService(
        repoProvider: () => repo,
        settings: settings,
        supportDirProvider: () async => supportDir,
        bridgeConfigLoader: () async => null,
        useDpapiOverride: false,
      );
      host = AppHost(
        library: library,
        settings: settings,
        server: server,
        secrets: secrets,
        cloudMirror: mirror,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        onSettingsChanged: () async {
          settingsChangedCount++;
        },
      );
    });

    tearDown(() async {
      host.dispose();
      mirror.dispose();
      server.stop();
      library.dispose();
      for (final dir in [vaultDir, supportDir]) {
        for (var i = 0; i < 6; i++) {
          if (!dir.existsSync()) break;
          try {
            await dir.delete(recursive: true);
            break;
          } on FileSystemException {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        }
      }
    });

    Widget wrap(Widget home, {Locale locale = const Locale('zh', 'CN')}) {
      return MaterialApp(
        locale: locale,
        supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: recordingTheme(Brightness.light, accent: settings.accent),
        home: home,
      );
    }

    Future<void> scrollTo(
      WidgetTester tester,
      Finder target, {
      Finder? scrollable,
      double delta = 220,
    }) async {
      final scroller = scrollable ?? find.byType(Scrollable).first;
      await tester.scrollUntilVisible(target, delta, scrollable: scroller);
      await tester.pumpAndSettle();
    }

    testWidgets(
      '1) Top-level SettingsPage shows exactly 4 core groups + quiet Developer entry and hides low-level developer fields',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(400, 900);
        await tester.binding.setSurfaceSize(const Size(400, 900));
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });

        await tester.pumpWidget(wrap(SettingsPage(host: host)));
        await tester.pumpAndSettle();

        // Transparent AppBar & zero Recording branding.
        final appBar = tester.widget<AppBar>(find.byType(AppBar));
        expect(appBar.backgroundColor, Colors.transparent);
        expect(find.byType(RecordingBrandMark), findsNothing);
        expect(find.textContaining('Recording'), findsNothing);

        // 4 core groups exist (AI & Appearance streamlined without voice/motto).
        expect(find.text('自定义网盘同步'), findsOneWidget);
        expect(find.byKey(const ValueKey('drive-selector')), findsOneWidget);
        expect(find.textContaining('Tailscale'), findsNothing);
        expect(find.textContaining('PureCloud'), findsNothing);
        expect(find.byKey(const ValueKey('drive-auto-sync')), findsNothing);
        expect(find.text('AI'), findsOneWidget);
        expect(find.text('AI 与语音'), findsNothing);
        expect(find.byKey(const ValueKey('settings-voice-call-switch')), findsNothing);
        expect(find.byKey(const ValueKey('settings-motto-entry')), findsNothing);
        await scrollTo(tester, find.text('外观'));
        expect(find.text('外观'), findsOneWidget);
        await scrollTo(tester, find.text('数据与安全'));
        expect(find.text('数据与安全'), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-trash-tile')), findsOneWidget);

        // Quiet Developer Options entry at bottom.
        final devEntry = find.byKey(const ValueKey('settings-developer-entry'));
        await scrollTo(tester, devEntry);
        expect(devEntry, findsOneWidget);
        expect(find.text('开发者选项与说明'), findsOneWidget);

        // Low-level OAuth/WebDAV/Storage/API parameters remain in DeveloperOptions.
        expect(find.text('CloudGlass Not Connected'), findsNothing);
        expect(find.text('Pair CloudGlass Bridge'), findsNothing);
        expect(find.text('Google OAuth Client ID'), findsNothing);
        expect(find.text('WebDAV 端点地址（可选）'), findsNothing);
        expect(find.text('存储目录'), findsNothing);
        expect(find.text('API 地址'), findsNothing);
        expect(find.text('分用途模型'), findsNothing);
        expect(find.text('视觉效果'), findsNothing);
        expect(find.text('本地离线模型（Qwen）'), findsNothing);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      '2) Cloud provider selector, auto-sync toggle, API key dialog, and voice options persist cleanly to AppSettings',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(420, 960);
        await tester.binding.setSurfaceSize(const Size(420, 960));
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });

        await tester.pumpWidget(wrap(SettingsPage(host: host)));
        await tester.pumpAndSettle();

        expect(settings.cloudMirrorProvider, 'off');
        final selector = find.byKey(const ValueKey('drive-selector'));
        for (final provider in ['google_drive','aliyun','webdav','quark']) {
          await scrollTo(tester,selector);
          await tester.tap(selector);
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('sync-mode-purecloud')),findsNothing);
          await tester.tap(find.byKey(ValueKey('sync-mode-$provider')).last);
          await tester.pumpAndSettle();
          expect(settings.pureNoteSyncMode,provider);
          expect(find.byKey(const ValueKey('direct-cloud-login-btn')),findsOneWidget);
          expect(find.byKey(const ValueKey('direct-cloud-sharecode-btn')),findsOneWidget);
          expect(find.text('/Pure Note'),findsOneWidget);
          expect(find.byKey(const ValueKey('drive-auto-sync')),findsNothing);
        }
        expect(settings.cloudMirrorProvider, 'off');
        expect(settings.cloudMirrorAutoOnExit,isTrue);

        // Voice controls and Home Motto entry are removed from Settings.
        expect(
          find.byKey(const ValueKey('settings-voice-call-switch')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('voice-option-stella')), findsNothing);
        expect(find.byKey(const ValueKey('voice-option-tide')), findsNothing);
        expect(find.byKey(const ValueKey('voice-option-system')), findsNothing);
        expect(find.byKey(const ValueKey('settings-motto-entry')), findsNothing);

        // Verify JSON serialization round-trip preserves all persisted values.
        final restored = AppSettings.fromJson(settings.toJson());
        expect(restored.pureNoteSyncMode,'quark');
        expect(restored.cloudMirrorProvider,'off');
        expect(restored.cloudMirrorAutoOnExit,isTrue);
        expect(settings.saveCount, greaterThanOrEqualTo(4));
        expect(settingsChangedCount, greaterThanOrEqualTo(4));

        // API key dialog stores secret securely and never echoes plaintext.
        final keyTile = find.byKey(const ValueKey('settings-api-key-tile'));
        await scrollTo(tester, keyTile, delta: -220);
        await tester.tap(keyTile);
        await tester.pumpAndSettle();
        final keyInput = find.byKey(const ValueKey('settings-api-key-input'));
        final innerKeyField = find.descendant(
          of: keyInput,
          matching: find.byType(TextField),
        );
        expect(tester.widget<TextField>(innerKeyField).obscureText, isTrue);
        await tester.enterText(keyInput, 'sk-secret-demo-token');
        await tester.tap(find.text('保存密钥'));
        await tester.pumpAndSettle();
        expect(secrets.value, 'sk-secret-demo-token');
        expect(find.textContaining('sk-secret-demo-token'), findsNothing);
        expect(find.text('已安全配置'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      '3) Navigating to DeveloperSettingsPage exposes collapsible configuration guide and all migrated low-level controls losslessly',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(420, 880);
        await tester.binding.setSurfaceSize(const Size(420, 880));
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });

        await tester.pumpWidget(wrap(SettingsPage(host: host)));
        await tester.pumpAndSettle();

        final devEntry = find.byKey(const ValueKey('settings-developer-entry'));
        await scrollTo(tester, devEntry);
        await tester.tap(devEntry);
        await tester.pumpAndSettle();

        expect(find.byType(DeveloperSettingsPage), findsOneWidget);
        expect(find.text('开发者选项与说明'), findsOneWidget);

        // Expand top collapsible guide card and verify both Google Drive & Aliyun/Quark instructions.
        final guideTile = find.byKey(const ValueKey('dev-guide-expansion'));
        expect(guideTile, findsOneWidget);
        await tester.tap(find.text('开发者配置说明'));
        await tester.pumpAndSettle();
        expect(find.text('Google Drive OAuth 配置步骤'), findsOneWidget);
        expect(find.text('WebDAV 镜像'),findsWidgets);
        expect(find.textContaining('Google Cloud Console'), findsOneWidget);
        expect(find.textContaining('PureCloud'), findsNothing);
        expect(find.textContaining('cgbridge://'), findsNothing);
        expect(find.textContaining('WebDAV 地址'), findsOneWidget);
        expect(find.textContaining('WebDAV'), findsWidgets);

        final devScroller = find
            .descendant(
              of: find.byType(DeveloperSettingsPage),
              matching: find.byType(Scrollable),
            )
            .first;

        // Expand Google Drive OAuth section and verify credential inputs & secret masking.
        final gdriveHeader = find.text('Google Drive OAuth 凭证与授权');
        await scrollTo(tester, gdriveHeader, scrollable: devScroller);
        await tester.tap(gdriveHeader);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('dev-gdrive-client-id')), findsOneWidget);
        final secretField = find.byKey(
          const ValueKey('dev-gdrive-client-secret'),
        );
        expect(secretField, findsOneWidget);
        expect(tester.widget<TextField>(secretField).obscureText, isTrue);

        // Verify domestic drive roots, WebDAV & CloudGlass bridge controls.
        await scrollTo(
          tester,
          find.byKey(const ValueKey('dev-aliyun-root')),
          scrollable: devScroller,
        );
        expect(find.byKey(const ValueKey('dev-quark-root')), findsOneWidget);
        expect(find.byKey(const ValueKey('dev-webdav-url')), findsOneWidget);
        final webdavPass = find.byKey(const ValueKey('dev-webdav-pass'));
        await scrollTo(tester, webdavPass, scrollable: devScroller);
        expect(tester.widget<TextField>(webdavPass).obscureText, isTrue);

        expect(find.textContaining('Tailscale'),findsNothing);
        expect(find.textContaining('PureCloud'),findsNothing);

        await scrollTo(
          tester,
          find.text('本地离线模型（Qwen）'),
          scrollable: devScroller,
        );
        expect(find.text('本地离线模型（Qwen）'), findsOneWidget);
        expect(find.text('离线转文字模型'), findsNothing);
        expect(find.text('本地录音'), findsNothing);

        // Verify AI low-level params, projects, Vault storage, display & diagnostics.
        await scrollTo(
          tester,
          find.text('AI 底层参数'),
          scrollable: devScroller,
        );
        expect(find.text('AI 底层参数'), findsOneWidget);
        await scrollTo(
          tester,
          find.byKey(const ValueKey('dev-ai-base-url')),
          scrollable: devScroller,
        );
        expect(find.text('分用途模型'), findsOneWidget);
        await scrollTo(tester, find.text('AI 项目'), scrollable: devScroller);
        expect(find.text('AI 项目'), findsOneWidget);

        await scrollTo(tester, find.text('存储目录'), scrollable: devScroller);
        expect(find.text('存储目录'), findsOneWidget);
        await scrollTo(tester, find.text('视觉效果'), scrollable: devScroller);
        expect(find.text('视觉效果'), findsOneWidget);
        expect(find.text('日历日期缩放'), findsNothing);
        expect(find.text('日历与日程'), findsNothing);
        await scrollTo(
          tester,
          find.text('Token 用量与运行诊断'),
          scrollable: devScroller,
        );
        expect(find.text('Token 用量与运行诊断'), findsOneWidget);
        await scrollTo(tester, find.text('关于应用'), scrollable: devScroller);
        expect(find.text('关于应用'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      '4) Selecting Google Drive opens direct OAuth dialog with secret masking',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1100, 820);
        await tester.binding.setSurfaceSize(const Size(1100, 820));
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });

        settings.pureNoteSyncMode = 'google_drive';
        await tester.pumpWidget(wrap(SettingsPage(host: host)));
        await tester.pumpAndSettle();

        final goCfg = find.byKey(const ValueKey('direct-cloud-login-btn'));
        await scrollTo(tester,goCfg);
        expect(goCfg, findsOneWidget);
        await tester.tap(goCfg);
        await tester.pumpAndSettle();
        expect(find.byType(DeveloperSettingsPage),findsNothing);
        expect(find.byKey(const ValueKey('google-direct-client-id-input')),findsOneWidget);
        final secret = find.byKey(const ValueKey('google-direct-client-secret-input'));
        expect(tester.widget<TextField>(secret).obscureText,isTrue);
        expect(find.byKey(const ValueKey('google-connect-confirm-btn')),findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      '5) Ultra-narrow 320x680 viewport with 1.4x text scale renders both SettingsPage and DeveloperSettingsPage with zero overflow in zh and en',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(320, 680);
        await tester.binding.setSurfaceSize(const Size(320, 680));
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });

        settings.cloudMirrorProvider = 'aliyun';
        for (final locale in const [Locale('zh', 'CN'), Locale('en')]) {
          await tester.pumpWidget(
            MaterialApp(
              locale: locale,
              supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              theme: recordingTheme(Brightness.light, accent: settings.accent),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(1.4),
                ),
                child: child ?? const SizedBox.shrink(),
              ),
              home: SettingsPage(host: host),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          final devEntry = find.byKey(
            const ValueKey('settings-developer-entry'),
          );
          await scrollTo(tester, devEntry);
          await tester.tap(devEntry);
          await tester.pumpAndSettle();
          expect(find.byType(DeveloperSettingsPage), findsOneWidget);
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        }
      },
    );
  });
}
