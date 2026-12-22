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
import 'package:recording/theme/glass_surface.dart';
import 'package:recording/ui/ai_markdown.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/components.dart';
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
  late Directory root;
  late _FastLibrary library;
  late AppSettings settings;
  late VaultServer server;
  late AppHost host;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('recording-shell-65-');
    library = _FastLibrary(VaultRepository(DirectoryVaultFs(root)));
    settings = AppSettings(vaultPath: root.path);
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

  testWidgets(
    'LiquidAmbientCanvas, LiquidDock, LiquidDropletPill and LiquidCard render cleanly in light and dark optical modes',
    (tester) async {
      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);

      for (final brightness in [Brightness.light, Brightness.dark]) {
        for (final mode in ['full', 'light', 'reduced']) {
          var tapped = 0;
          await tester.pumpWidget(
            MaterialApp(
              theme: recordingTheme(brightness, glassEffects: mode),
              home: LiquidAmbientCanvas(
                slot: 'assistant',
                reduced: mode == 'reduced',
                child: Scaffold(
                  backgroundColor: Colors.transparent,
                  body: Column(
                    children: [
                      LiquidDropletPill(
                        selected: true,
                        onTap: () => tapped++,
                        child: const Text('Selected Droplet'),
                      ),
                      LiquidCard(
                        onTap: () => tapped++,
                        child: const Text('Optical Card Item'),
                      ),
                      const LiquidDock(
                        child: SizedBox(
                          width: 240,
                          height: 44,
                          child: Center(child: Text('Floating Dock')),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Selected Droplet'), findsOneWidget);
          expect(find.text('Optical Card Item'), findsOneWidget);
          expect(find.text('Floating Dock'), findsOneWidget);

          // LiquidCard avoids per-item BackdropFilter so 120Hz scrolling stays smooth,
          // while LiquidDock uses exactly 1 optical BackdropFilter unless reduced.
          expect(
            find.descendant(
              of: find.byType(LiquidCard),
              matching: find.byType(BackdropFilter),
            ),
            findsNothing,
          );
          expect(
            find.descendant(
              of: find.byType(LiquidDock),
              matching: find.byType(BackdropFilter),
            ),
            mode == 'reduced' ? findsNothing : findsOneWidget,
          );

          await gesture.moveTo(tester.getCenter(find.text('Optical Card Item')));
          await tester.pumpAndSettle();

          await tester.tap(find.text('Selected Droplet'));
          await tester.tap(find.text('Optical Card Item'));
          await tester.pumpAndSettle();
          expect(tapped, 2);
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets(
    'AppShell collapsible liquid drawer switches smoothly across Records, AI and Knowledge tabs without bottom dock',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: recordingTheme(Brightness.light, glassEffects: 'full'),
          home: AppShell(library: library, host: host),
        ),
      );
      await tester.pump(const Duration(milliseconds: 120));

      expect(find.byType(LiquidDock), findsNothing);
      expect(find.byType(RecordingBrandMark), findsNothing);
      expect(find.byType(LiquidAmbientCanvas), findsWidgets);
      expect(find.byKey(const ValueKey('shell-menu-btn')), findsNothing);
      expect(find.byKey(const ValueKey('nav-assistant')), findsOneWidget);
      expect(find.byKey(const ValueKey('top-settings-btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('nav-knowledge')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('nav-assistant')));
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.byKey(const ValueKey('ai-back-btn')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('ai-back-btn')));
      await tester.pump(const Duration(milliseconds: 450));
      expect(tester.takeException(), isNull);

      // Unmount AppShell cleanly before test teardown so periodic calendar
      // timers are disposed inside the widget lifecycle.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'showRecordingActions renders a single clean GlassSurface bottom sheet without outer ghost frame',
    (tester) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: recordingTheme(Brightness.light, glassEffects: 'light'),
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showRecordingActions<String>(
                  context,
                  title: '创建',
                  subtitle: '灵感与文件',
                  actions: const [
                    RecordingAction('note', Icons.edit_note, '新建笔记'),
                  ],
                ),
                child: const Text('Open Sheet'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Sheet'));
      await tester.pumpAndSettle();

      expect(find.text('创建'), findsOneWidget);
      expect(find.text('新建笔记'), findsOneWidget);
      final bottomSheet = tester.widget<BottomSheet>(find.byType(BottomSheet));
      expect(bottomSheet.showDragHandle, isFalse);
      expect(bottomSheet.backgroundColor, Colors.transparent);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'AiPanel jump-to-latest pill floats over message list without shrinking viewport height',
    (tester) async {
      tester.view.physicalSize = const Size(420, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      settings
        ..retainChats = true
        ..aiEnabled = true;
      final longParagraph = List.filled(
        40,
        '肥胖还会增加心力衰竭的诊断难度，典型症状如呼吸困难和运动耐量下降。',
      ).join('\n\n');
      final now = DateTime.now().toUtc().toIso8601String();
      await tester.runAsync(() async {
        await library.repo.init();
        await saveChat(library.repo, {
          'schema': 1,
          'id': '9c4165ad-e95f-4b34-b234-1ae627dce066',
          'title': 'Test',
          'updated': now,
          'cycleStartedAt': now,
          'messages': [
            {'id': 'm1', 'role': 'user', 'content': '总结第五页'},
            {'id': 'm2', 'role': 'assistant', 'content': longParagraph},
          ],
        });
        await library.repo.fs.writeStringAtomic(
          '.recording/current-chat.json',
          '{"schema":1,"id":"9c4165ad-e95f-4b34-b234-1ae627dce066"}',
        );
      });

      await tester.runAsync(() async {
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: recordingTheme(Brightness.light, glassEffects: 'light'),
            home: Scaffold(
              body: AiPanel(host: host, onClose: () {}),
            ),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 350));
      });
      await tester.pumpAndSettle();
      expect(find.byType(AiMarkdown), findsWidgets);

      final listFinder = find.byKey(const ValueKey('ai-message-list'));
      expect(listFinder, findsOneWidget);
      final fullHeight = tester.getSize(listFinder).height;

      final controller = tester.widget<ListView>(listFinder).controller!;
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pump();
      expect(find.byKey(const ValueKey('ai-jump-latest')), findsNothing);

      await tester.drag(listFinder, const Offset(0, 260));
      await tester.pump();

      expect(find.byKey(const ValueKey('ai-jump-latest')), findsOneWidget);
      expect(find.text('回到最新'), findsOneWidget);
      // Viewport height must stay 100% identical (no horizontal bar cutting off text!).
      expect(tester.getSize(listFinder).height, equals(fullHeight));

      await tester.tap(find.byKey(const ValueKey('ai-jump-latest')));
      await tester.pump();
      expect(find.byKey(const ValueKey('ai-jump-latest')), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
