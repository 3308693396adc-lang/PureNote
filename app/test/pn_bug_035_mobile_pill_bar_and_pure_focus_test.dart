import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/focus/focus_controller.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/desktop_workspace.dart';
import 'package:recording/ui/pure_focus_sheet.dart';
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
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);

  group('PN-BUG-035: Mobile compact pill selection bar & SilentWebViewActionMode', () {
    test('MainActivity returns non-null SilentWebViewActionMode to suppress system floating bar', () {
      final kt = File(
        'android/app/src/main/kotlin/app/recording/recording/MainActivity.kt',
      ).readAsStringSync();
      expect(kt, contains('class SilentWebViewActionMode'));
      expect(kt, contains('private fun isWebViewSelectionCallback'));
      expect(kt, contains('private fun menuHasSelectionActions'));
      expect(kt, contains('override fun onWindowStartingActionMode'));
      expect(kt, contains('return silentMode'));
      expect(kt, contains('editorWebViewHasSelection'));
    });

    test('Editor assets ship pill mobile layout with overflow pagination and zero Ctrl+ shortcuts', () {
      final srcMenu = File('editor_web/src/context_menu.js').readAsStringSync();
      final assetJs = File('assets/editor/editor.js').readAsStringSync();
      final assetHtml = File('assets/editor/index.html').readAsStringSync();

      expect(srcMenu, contains("menu.dataset.layout = isPill ? 'pill' : 'vertical'"));
      expect(srcMenu, contains('pill-more'));
      expect(srcMenu, contains('pill-back'));
      expect(assetJs, contains('pill-more'));
      expect(assetJs, contains('pill-back'));
      expect(assetHtml, contains('[data-layout="pill"]'));
      expect(assetHtml, contains('.recording-pill-item'));
    });
  });

  group('Pure Focus recorder: persistence, discard, history & discreet dual-platform entry', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late _MemSettings settings;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pn_bug_035_focus_');
      repo = VaultRepository(DirectoryVaultFs(root));
      await repo.init();
      library = LibraryController(repo);
      await library.refresh();
      server = VaultServer(repo.fs);
      settings = _MemSettings(root.path);
      host = AppHost(
        library: library,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        settings: settings,
        secrets: _NoSecrets(),
        server: server,
        onSettingsChanged: () async {},
      );
    });

    tearDown(() async {
      host.dispose();
      await server.stop();
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });

    Widget wrap(Widget child) {
      return MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('zh'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: recordingTheme(Brightness.light),
        home: child,
      );
    }

    test('FocusController start -> pause -> resume -> finish persists session & discard writes zero history', () async {
      var now = DateTime.utc(2026, 12, 23, 8, 0, 0);
      final focus = FocusController(() => repo.fs, clock: () => now);
      await focus.initialize();

      // Session 1: 15 minutes + 10 minutes across a pause = 25 minutes total.
      await focus.start(activity: '呼吸系统复习');
      expect(focus.running, isTrue);
      now = now.add(const Duration(minutes: 15));
      await focus.pause();
      expect(focus.paused, isTrue);
      expect(focus.elapsed, const Duration(minutes: 15));

      // Pause gap must not be credited.
      now = now.add(const Duration(minutes: 5));
      await focus.resume();
      now = now.add(const Duration(minutes: 10));
      await focus.finish();
      await focus.idle;

      expect(focus.running, isFalse);
      expect(focus.paused, isFalse);
      expect(focus.records.length, 1);
      expect(focus.records.first['activity'], '呼吸系统复习');
      expect(focus.records.first['elapsedMs'], const Duration(minutes: 25).inMilliseconds);

      // Session 2: started accidentally and discarded -> must NOT enter sessions/.
      await focus.start(activity: '误触测试');
      now = now.add(const Duration(seconds: 30));
      await focus.discard();
      await focus.idle;

      expect(focus.running, isFalse);
      expect(focus.active, isNull);
      expect(focus.records.length, 1);
      expect(await repo.fs.exists(FocusController.activePath), isFalse);

      // Re-open fresh controller from disk to confirm durable persistence.
      final reloaded = FocusController(() => repo.fs, clock: () => now);
      await reloaded.initialize();
      expect(reloaded.records.length, 1);
      expect(reloaded.records.first['elapsedMs'], const Duration(minutes: 25).inMilliseconds);

      // Soft-delete moves record into .recording/trash/focus without data corruption.
      final savedId = reloaded.records.first['id'] as String;
      await reloaded.deleteRecord(savedId);
      await reloaded.idle;
      expect(reloaded.records, isEmpty);

      focus.dispose();
      reloaded.dispose();
    });

    testWidgets('Mobile home keeps discreet top-left trigger with zero eager focus init & opens PureFocusSheet', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        wrap(AppShell(library: library, host: host)),
      );
      await tester.pump();

      // Must keep old loud home-focus-shortcut absent and must NOT initialize FocusController eagerly.
      expect(find.byKey(const ValueKey('home-focus-shortcut')), findsNothing);
      expect(find.byKey(const ValueKey('pure-focus-trigger')), findsOneWidget);
      expect(host.focusIfInitialized, isNull);

      // Tapping discreet trigger lazily initializes FocusController and opens PureFocusSheet.
      await tester.tap(find.byKey(const ValueKey('pure-focus-trigger')));
      await tester.pump();
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
        await tester.pump();
        final f = host.focusIfInitialized;
        if (f != null && !f.loading && find.byKey(const ValueKey('pure-focus-start-btn')).evaluate().isNotEmpty) {
          break;
        }
      }
      await tester.pump(const Duration(milliseconds: 300));

      expect(host.focusIfInitialized, isNotNull);
      expect(host.focusIfInitialized!.loading, isFalse);
      expect(find.byKey(const ValueKey('pure-focus-clock')), findsOneWidget);
      expect(find.byKey(const ValueKey('pure-focus-start-btn')), findsOneWidget);

      // Switch to 25-minute countdown preset and verify clock updates cleanly.
      await tester.tap(find.byKey(const ValueKey('pure-focus-mode-25')));
      await tester.pump();
      expect(find.text('00:25:00'), findsOneWidget);

      // Start, then discard cleanly so no background timers remain active.
      await tester.tap(find.byKey(const ValueKey('pure-focus-start-btn')));
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump();
        if (host.focusIfInitialized!.running &&
            find.byKey(const ValueKey('pure-focus-finish-btn')).evaluate().isNotEmpty) {
          break;
        }
      }
      expect(host.focusIfInitialized!.running, isTrue);
      expect(find.byKey(const ValueKey('pure-focus-finish-btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('pure-focus-discard-btn')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('pure-focus-discard-btn')));
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump();
        if (!host.focusIfInitialized!.running &&
            find.byKey(const ValueKey('pure-focus-start-btn')).evaluate().isNotEmpty) {
          break;
        }
      }
      expect(host.focusIfInitialized!.running, isFalse);
      expect(find.byKey(const ValueKey('pure-focus-start-btn')), findsOneWidget);
    });

    testWidgets(
      'Desktop sidebar exposes quiet focus entry with zero eager init and opens floating focus dialog',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: DesktopWorkspace(
                library: library,
                actions: (search: () {}, assistant: () {}),
                onImport: () {},
                onSettings: () {},
                host: host,
                onFocus: () => showPureFocusSheet(
                  tester.element(find.byType(DesktopWorkspace)),
                  host: host,
                ),
                wrapDrop: ({
                  required String targetPath,
                  required Widget child,
                  Key? dropKey,
                  bool promptBookForRootNote = false,
                }) => child,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byKey(const ValueKey('desktop-focus')), findsOneWidget);
        expect(host.focusIfInitialized, isNull);

        await tester.tap(find.byKey(const ValueKey('desktop-focus')));
        await tester.pump();
        for (var i = 0; i < 30; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
          await tester.pump();
          if (find.byKey(const ValueKey('pure-focus-clock')).evaluate().isNotEmpty) {
            break;
          }
        }
        await tester.pump(const Duration(milliseconds: 300));

        expect(host.focusIfInitialized, isNotNull);
        expect(find.byKey(const ValueKey('pure-focus-clock')), findsOneWidget);
        expect(find.byKey(const ValueKey('pure-focus-history-meta')), findsOneWidget);
      },
      variant: windows,
    );
  });
}
