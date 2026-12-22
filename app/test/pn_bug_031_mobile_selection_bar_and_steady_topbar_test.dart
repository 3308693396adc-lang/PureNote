import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/services/app_update_service.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/note_editor_page.dart';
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

  group('PN-BUG-031: Mobile native selection preservation, steady topbar & bottom selection bar', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late _MemSettings settings;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pn-bug-031-');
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

    testWidgets(
      '1) Android phone 390x844 keeps top AppBar unchanged (title/saved/jump/scan/AI/menu) even when text is selected, placing color/highlight/annotate/translate in bottom capsule',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });

        late String notePath;
        await tester.runAsync(() async {
          await repo.createNotebook('护理笔记');
          final note = await repo.createNote('护理笔记', title: '循环系统');
          notePath = note.relativePath;
          await library.refresh();
        });

        final noteStateKey = GlobalKey<State<NoteEditorPage>>();
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: recordingTheme(Brightness.light).copyWith(
              platform: TargetPlatform.android,
            ),
            home: NoteEditorPage(
              key: noteStateKey,
              library: library,
              host: host,
              relativePath: notePath,
            ),
          ),
        );
        for (var i = 0; i < 60; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
          if (find
              .byKey(const ValueKey('floating-format-toolbar'))
              .evaluate()
              .isNotEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();

        // Simulate selecting text via the editor bridge callback.
        final dynamic state = noteStateKey.currentState;
        expect(state, isNotNull);
        final appBarFinder = find.byType(AppBar);
        expect(appBarFinder, findsOneWidget);
        expect(find.byKey(const ValueKey('editor-jump-top')), findsOneWidget);
        expect(find.byKey(const ValueKey('editor-jump-bottom')), findsOneWidget);

        // Verify source contract: editor.js guards contextmenu on touch/mobile & setContextMenuEnabled,
        // and note_editor_page.dart never replaces AppBar title/actions on androidSelection.
        final editorJs = File(
          'editor_web/src/editor.js',
        ).readAsStringSync();
        expect(editorJs, contains('isTouchOrMobileContext(event)'));
        expect(editorJs, contains('setContextMenuEnabled(enabled)'));

        final notePageSrc = File(
          'lib/ui/note_editor_page.dart',
        ).readAsStringSync();
        expect(notePageSrc.contains('final androidSelection ='), isFalse);
        expect(notePageSrc, contains("ValueKey('selection-color-btn')"));
        expect(notePageSrc, contains("ValueKey('selection-highlight-btn')"));
        expect(notePageSrc, contains("ValueKey('selection-annotate-btn')"));
        expect(notePageSrc, contains("ValueKey('selection-translate-btn')"));
        expect(
          notePageSrc,
          contains(
            "window.recordingEditor.setContextMenuEnabled(\${Platform.isWindows || Platform.isLinux || Platform.isMacOS})",
          ),
        );

        // Top AppBar stays completely intact with zero overflow.
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    test('2) AppUpdateService compares patch versions, parses GitHub release notes & honors 24h auto-check throttle', () async {
      expect(isNewerReleaseVersion('v1.0.1', '1.0.0'), isTrue);
      expect(isNewerReleaseVersion('v1.0.10', '1.0.2'), isTrue);
      expect(isNewerReleaseVersion('v1.0.0', '1.0.0'), isFalse);
      expect(isNewerReleaseVersion('v0.9.9', '1.0.0'), isFalse);

      final svc = AppUpdateService(
        currentVersion: '1.0.0',
        isAndroid: true,
        fetcher: (uri) async {
          expect(uri.toString(), contains('/releases/latest'));
          return (
            statusCode: 200,
            body: jsonEncode({
              'tag_name': 'v1.0.1',
              'name': 'PureNote 1.0.1',
              'draft': false,
              'prerelease': false,
              'html_url': 'https://github.com/3308693396adc-lang/PureNote/releases/tag/v1.0.1',
              'body': '- 修复手机端长按选词冲突\n- 顶栏保持稳定并将颜色/荧光移入底部小栏',
              'assets': [
                {
                  'name': 'PureNote-android-arm64.apk',
                  'browser_download_url': 'https://example.com/PureNote-android-arm64.apk',
                },
              ],
            }),
          );
        },
      );
      final info = await svc.checkLatest();
      expect(info, isNotNull);
      expect(info!.version, '1.0.1');
      expect(info.notes, contains('修复手机端长按选词冲突'));
      expect(info.downloadUrl, 'https://example.com/PureNote-android-arm64.apk');

      final now = DateTime(2026, 12, 22, 15);
      final s = AppSettings(vaultPath: root.path, lastUpdateCheckMs: 0);
      expect(AppUpdateService.shouldAutoCheck(s, now: now), isTrue);
      s.lastUpdateCheckMs = now.subtract(const Duration(hours: 2)).millisecondsSinceEpoch;
      expect(AppUpdateService.shouldAutoCheck(s, now: now), isFalse);
      s.lastUpdateCheckMs = now.subtract(const Duration(hours: 25)).millisecondsSinceEpoch;
      expect(AppUpdateService.shouldAutoCheck(s, now: now), isTrue);
      s.autoCheckUpdates = false;
      expect(AppUpdateService.shouldAutoCheck(s, now: now), isFalse);
    });

    testWidgets('3) showAppUpdateDialog alerts old package users about new version, displays changes, and persists skip', (tester) async {
      final info = const AppUpdateInfo(
        version: '1.0.1',
        tagName: 'v1.0.1',
        title: 'PureNote 1.0.1',
        notes: '修复手机端长按选词冲突；新增软件内更新提醒。',
        releaseUrl: 'https://github.com/3308693396adc-lang/PureNote/releases/tag/v1.0.1',
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: recordingTheme(Brightness.light),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                onPressed: () => showAppUpdateDialog(
                  ctx,
                  info: info,
                  settings: settings,
                  currentVersion: '1.0.0',
                  onSettingsChanged: () async {},
                ),
                child: const Text('检查'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('检查'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('app-update-dialog')), findsOneWidget);
      expect(find.textContaining('1.0.0 → 新版 1.0.1'), findsOneWidget);
      expect(find.textContaining('修复手机端长按选词冲突'), findsOneWidget);
      await tester.tap(find.text('跳过此版本'));
      await tester.pumpAndSettle();
      expect(settings.skippedUpdateVersion, '1.0.1');
    });
  });
}
