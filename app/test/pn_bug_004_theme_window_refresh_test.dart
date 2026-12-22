import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/main.dart';
import 'package:recording/mindmap/mindmap_models.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/services/display_refresh_service.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/theme/glass_surface.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/ui/mindmap_page.dart';
import 'package:recording/ui/note_editor_page.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _ControllableSettings extends AppSettings {
  _ControllableSettings(String path)
    : super(vaultPath: path, language: 'zh', theme: 'light');

  Completer<void>? pendingSave;
  bool shouldFailNextSave = false;
  int saveCalls = 0;

  @override
  Future<void> save() async {
    saveCalls++;
    if (pendingSave != null) {
      await pendingSave!.future;
    }
    if (shouldFailNextSave) {
      shouldFailNextSave = false;
      throw const FileSystemException('Simulated disk write failure');
    }
  }
}

class _NoOpSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PN-BUG-004: Zero white line, instant dark switch, window bar & high-Hz', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late _ControllableSettings settings;

    setUp(() async {
      DesktopWindowController.debugEnableForTest = null;
      DesktopWindowController.instance.resetForTest();
      DisplayRefreshService.instance.resetForTest();

      root = await Directory.systemTemp.createTemp('pn_bug_004_test_');
      final fs = DirectoryVaultFs(root);
      repo = VaultRepository(fs);
      await repo.init();
      library = LibraryController(repo);
      server = VaultServer(fs);
      settings = _ControllableSettings(root.path);
    });

    tearDown(() async {
      DesktopWindowController.debugEnableForTest = null;
      DesktopWindowController.instance.resetForTest();
      DisplayRefreshService.instance.resetForTest();
      await server.stop();
      library.dispose();
      for (var i = 0; i < 5; i++) {
        if (!root.existsSync()) break;
        try {
          await root.delete(recursive: true);
          break;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }
      }
    });

    Future<void> setDesktopViewport(WidgetTester tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 820);
      await tester.binding.setSurfaceSize(const Size(1280, 820));
      addTearDown(() async {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        await tester.binding.setSurfaceSize(null);
      });
    }

    testWidgets(
      '1) Switching theme mode & accent never renders AppBar LinearProgressIndicator white line, never locks AbsorbPointer, and updates synchronously before disk save completes',
      (tester) async {
        await setDesktopViewport(tester);

      final appLibrary = LibraryController(repo);
      await tester.pumpWidget(
        RecordingApp(
          settings: settings,
          library: appLibrary,
          server: server,
          secrets: _NoOpSecrets(),
        ),
      );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final matApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
        expect(matApp.themeAnimationDuration, Duration.zero);
        expect(matApp.themeMode, ThemeMode.light);

        // Open Settings page
        await tester.tap(find.byKey(const ValueKey('top-settings-btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byType(SettingsPage), findsOneWidget);

        // Gate disk save so we can inspect the exact frame right after tapping Dark
        final gate = Completer<void>();
        settings.pendingSave = gate;

        await tester.tap(find.text('深色'));
        await tester.pump();

        // Zero white progress bar under AppBar
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byType(LinearProgressIndicator),
          ),
          findsNothing,
        );
        // Zero page lock / greyed switches
        expect(
          find.descendant(
            of: find.byType(SettingsPage),
            matching: find.byWidgetPredicate(
              (w) => w is AbsorbPointer && w.absorbing,
            ),
          ),
          findsNothing,
        );
        // Theme applied synchronously on the very first frame before disk I/O finishes!
        final updatedMatApp = tester.widget<MaterialApp>(
          find.byType(MaterialApp),
        );
        expect(updatedMatApp.themeMode, ThemeMode.dark);
        expect(settings.theme, 'dark');

        gate.complete();
        settings.pendingSave = null;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(settings.saveCalls, greaterThanOrEqualTo(1));

        // Verify accent dot tap also applies immediately without white bar
        await tester.tap(
          find.byKey(const ValueKey('settings-accent-dot-glacier')),
        );
        await tester.pump();
        expect(settings.accent, 'glacier');
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byType(LinearProgressIndicator),
          ),
          findsNothing,
        );

        // Verify failed disk save cleanly rolls back theme state
        final failGate = Completer<void>();
        settings.pendingSave = failGate;
        settings.shouldFailNextSave = true;
        await tester.tap(find.text('浅色'));
        await tester.pump();
        expect(settings.theme, 'light');
        failGate.complete();
        settings.pendingSave = null;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(settings.theme, 'dark');
        expect(
          tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
          ThemeMode.dark,
        );

        await tester.pump(const Duration(seconds: 3));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      '2) Subtle live refresh-rate label activates only while SettingsPage is mounted and stops immediately on exit',
      (tester) async {
        await setDesktopViewport(tester);

        var nativeQueries = 0;
        final refreshService = DisplayRefreshService(
          isDesktopOverride: true,
          clock: () => DateTime(2026, 12, 6, 22, 30, 0),
          invokeNativeOverride: (method) async {
            nativeQueries++;
            return <Object?, Object?>{
              'currentHz': 165.0,
              'maxHz': 165.0,
              'dwmHz': 165.0,
              'supportedHz': <double>[165.0, 120.0, 60.0],
              'platform': 'windows',
            };
          },
        );

        final host = AppHost(
          library: library,
          openAi: () {},
          themeMode: ThemeMode.light,
          setThemeMode: (_) {},
          settings: settings,
          secrets: _NoOpSecrets(),
          server: server,
          onSettingsChanged: () async {},
        );
        addTearDown(host.dispose);

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: recordingTheme(Brightness.light),
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const ValueKey('open-settings'),
                    onPressed: () => Navigator.of(ctx).push(
                      MaterialPageRoute<void>(
                        builder: (_) => SettingsPage(
                          host: host,
                          refreshService: refreshService,
                        ),
                      ),
                    ),
                    child: const Text('打开设置'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // Home screen has zero active live sampling
        expect(refreshService.isLiveSamplingActive, isFalse);

        await tester.tap(find.byKey(const ValueKey('open-settings')));
        await tester.pumpAndSettle();

        expect(refreshService.isLiveSamplingActive, isTrue);
        expect(nativeQueries, greaterThanOrEqualTo(1));

        final hzFinder = find.byKey(
          const ValueKey('settings-refresh-rate-label'),
        );
        expect(hzFinder, findsOneWidget);
        final initialText = tester.widget<Text>(hzFinder);
        expect(initialText.data, '165 Hz');
        expect(initialText.style?.fontSize, lessThanOrEqualTo(12.0));

        // Feed real 120fps frame timestamps (8333us intervals) and verify live update
        refreshService.recordFrameSamplesForTest(const [
          100000,
          108333,
          116666,
          125000,
          133333,
        ]);
        await tester.pump();
        expect(tester.widget<Text>(hzFinder).data, '120 Hz');

        // Pop SettingsPage -> live sampling detaches immediately
        Navigator.of(tester.element(find.byType(SettingsPage))).pop();
        await tester.pumpAndSettle();
        expect(find.byType(SettingsPage), findsNothing);
        expect(refreshService.isLiveSamplingActive, isFalse);
      },
    );

    testWidgets(
      '3) Embedded desktop window controls (— □ ×) sit to the right of page actions without overlap, dispatch Win32 channel commands, and hide on mobile',
      (tester) async {
        await setDesktopViewport(tester);

        final windowCalls = <String>[];
        var mockMaximized = false;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('app.recording/window'),
              (call) async {
                windowCalls.add(call.method);
                if (call.method == 'isMaximized') return mockMaximized;
                if (call.method == 'toggleMaximize') {
                  mockMaximized = !mockMaximized;
                  return mockMaximized;
                }
                return true;
              },
            );
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                const MethodChannel('app.recording/window'),
                null,
              );
        });

        final host = AppHost(
          library: library,
          openAi: () {},
          themeMode: ThemeMode.light,
          setThemeMode: (_) {},
          settings: settings,
          secrets: _NoOpSecrets(),
          server: server,
          onSettingsChanged: () async {},
        );
        addTearDown(host.dispose);

        // Mobile / non-desktop mode: controls are completely hidden
        DesktopWindowController.debugEnableForTest = false;
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: recordingTheme(Brightness.light),
            home: AppShell(library: library, host: host),
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('desktop-window-minimize')),
          findsNothing,
        );

        // Desktop Windows mode: controls appear cleanly at far right
        await tester.pumpWidget(const SizedBox.shrink());
        DesktopWindowController.debugEnableForTest = true;
        DesktopWindowController.instance.resetForTest();
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: recordingTheme(Brightness.light),
            home: AppShell(library: library, host: host),
          ),
        );
        await tester.pump();

        final settingsBtnRect = tester.getRect(
          find.byKey(const ValueKey('top-settings-btn')),
        );
        final minBtnRect = tester.getRect(
          find.byKey(const ValueKey('desktop-window-minimize')),
        );
        final maxBtnRect = tester.getRect(
          find.byKey(const ValueKey('desktop-window-maximize')),
        );
        final closeBtnRect = tester.getRect(
          find.byKey(const ValueKey('desktop-window-close')),
        );

        // Strictly to the right of existing top-right Settings icon button (zero overlap)
        expect(minBtnRect.left, greaterThan(settingsBtnRect.right));
        expect(maxBtnRect.left, greaterThan(minBtnRect.right));
        expect(closeBtnRect.left, greaterThan(maxBtnRect.right));
        expect(minBtnRect.width, 34.0);
        expect(minBtnRect.height, 34.0);

        windowCalls.clear();
        await tester.tap(find.byKey(const ValueKey('desktop-window-minimize')));
        await tester.pump();
        expect(windowCalls, contains('minimize'));

        await tester.tap(find.byKey(const ValueKey('desktop-window-maximize')));
        await tester.pump();
        expect(windowCalls, contains('toggleMaximize'));
        expect(DesktopWindowController.instance.isMaximized, isTrue);

        await tester.tap(find.byKey(const ValueKey('desktop-window-close')));
        await tester.pump();
        expect(windowCalls, contains('close'));

        // Double-tap blank area of top bar toggles maximize
        windowCalls.clear();
        await tester.tapAt(const Offset(180, 24));
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tapAt(const Offset(180, 24));
        await tester.pump(const Duration(milliseconds: 350));
        expect(windowCalls, contains('toggleMaximize'));
        expect(DesktopWindowController.instance.isMaximized, isFalse);

        // Standalone MindMapPage & embedded vs standalone NoteEditorPage check
        final noteRelPath = (await tester.runAsync(() async {
          final created = await repo.createNote('', title: 'WindowCheck');
          return created.relativePath;
        }))!;
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: recordingTheme(Brightness.light),
            home: NoteEditorPage(
              relativePath: noteRelPath,
              library: library,
              host: host,
              embedded: true,
            ),
          ),
        );
        await tester.pump();
        // Embedded split-pane editor must NOT duplicate window controls
        expect(
          find.byKey(const ValueKey('desktop-window-close')),
          findsNothing,
        );

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: recordingTheme(Brightness.light),
            home: NoteEditorPage(
              relativePath: noteRelPath,
              library: library,
              host: host,
              embedded: false,
            ),
          ),
        );
        await tester.pump();
        final noteMoreRect = tester.getRect(
          find.byKey(const ValueKey('note-more-menu')),
        );
        final noteMinRect = tester.getRect(
          find.byKey(const ValueKey('desktop-window-minimize')),
        );
        expect(noteMinRect.left, greaterThan(noteMoreRect.right));

        final mapDoc = MindMapDocument(
          id: 'mindmap_win_check_001',
          bookPath: '',
          title: 'MapWindowBar',
          root: const MindMapNode(id: 'root', title: '中心主题'),
          createdAt: '2026-12-06T22:00:00Z',
          updatedAt: '2026-12-06T22:00:00Z',
        );
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: recordingTheme(Brightness.light),
            home: MindMapPage(
              initialDocument: mapDoc,
              library: library,
              host: host,
            ),
          ),
        );
        await tester.pump();
        final moreRect = tester.getRect(
          find.byKey(const ValueKey('mindmap-more-menu')),
        );
        final mapMinRect = tester.getRect(
          find.byKey(const ValueKey('desktop-window-minimize')),
        );
        expect(mapMinRect.left, greaterThan(moreRect.right));
      },
    );

    testWidgets(
      '4) Segmented pills provide tactile SpringPressScale compression & smooth spring thumb slide',
      (tester) async {
        await setDesktopViewport(tester);

        var active = 'all';
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: recordingTheme(Brightness.light),
            home: StatefulBuilder(
              builder: (context, setLocal) => Scaffold(
                body: Center(
                  child: PureSectionFloatingIsland(
                    activeSection: active,
                    chinese: true,
                    onSectionChanged: (next) => setLocal(() => active = next),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(
          find.descendant(
            of: find.byType(PureSectionFloatingIsland),
            matching: find.byType(SpringPressScale),
          ),
          findsNWidgets(4),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byKey(const ValueKey('home-tab-starred'))),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Verify pressed slot has active Transform.scale < 1.0
        final scales = tester
            .widgetList<Transform>(
              find.descendant(
                of: find.byType(PureSectionFloatingIsland),
                matching: find.byType(Transform),
              ),
            )
            .map((t) => t.transform.storage[0])
            .toList();
        expect(scales.any((s) => s < 0.98), isTrue);

        await gesture.up();
        await tester.pumpAndSettle();
        expect(active, 'starred');
      },
    );

    test(
      '5) Native Windows frameless DWM + high-refresh channel and Android peak refresh contracts',
      () {
        final appRoot = Directory.current;
        final win32Cpp = File(
          '${appRoot.path}/windows/runner/win32_window.cpp',
        ).readAsStringSync();
        final flutterWinCpp = File(
          '${appRoot.path}/windows/runner/flutter_window.cpp',
        ).readAsStringSync();
        final androidMain = File(
          '${appRoot.path}/android/app/src/main/kotlin/app/recording/recording/MainActivity.kt',
        ).readAsStringSync();
        final editorViewDart = File(
          '${appRoot.path}/lib/editor/editor_view.dart',
        ).readAsStringSync();

        expect(win32Cpp, contains('WM_NCCALCSIZE'));
        expect(win32Cpp, contains('DWMWA_WINDOW_CORNER_PREFERENCE'));
        expect(win32Cpp, contains('DwmExtendFrameIntoClientArea'));
        expect(flutterWinCpp, contains('"app.recording/window"'));
        expect(flutterWinCpp, contains('"app.recording/system"'));
        expect(flutterWinCpp, contains('EnumDisplaySettingsExW'));
        expect(flutterWinCpp, contains('DwmGetCompositionTimingInfo'));
        expect(flutterWinCpp, contains('enableMaxRefreshRate'));

        expect(androidMain, contains('enableMaxRefreshRate'));
        expect(androidMain, contains('preferredDisplayModeId'));
        expect(androidMain, contains('FRAME_RATE_COMPATIBILITY_FIXED_SOURCE'));
        expect(editorViewDart, contains('_scheduleDeferredThemeSync'));
      },
    );
  });
}
