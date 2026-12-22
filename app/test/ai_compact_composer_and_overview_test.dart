import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/projects/chat_store.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');

  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          pathChannel,
          (call) async => Directory.systemTemp.path,
        );
  });

  group('Spacious floating AI composer, safe-area dock & single-row citations', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late AppSettings settings;
    late VaultServer server;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('ai-compact-overview-');
      repo = VaultRepository(DirectoryVaultFs(root));
      library = LibraryController(repo);
      settings = AppSettings(vaultPath: root.path, language: 'zh');
      server = VaultServer(repo.fs);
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

    Widget buildApp(Widget home) {
      return MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: recordingTheme(Brightness.light, glassEffects: 'reduced'),
        home: home,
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

    testWidgets(
      'Mobile 390x844 renders spacious 2-row floating composer pod above bottom gesture bar without overflow',
      (tester) async {
        await setViewport(tester, const Size(390, 844));
        tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
        addTearDown(() {
          tester.view.resetPadding();
          tester.view.resetViewPadding();
        });

        await tester.pumpWidget(
          buildApp(
            Scaffold(
              body: AiPanel(host: host, onClose: () {}),
            ),
          ),
        );
        for (var i = 0; i < 12; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        final podFinder = find.byKey(const ValueKey('ai-floating-input-pod'));
        expect(podFinder, findsOneWidget);
        final podRect = tester.getRect(podFinder);
        // Composer floats cleanly above the 34dp system gesture bar + breathing margin
        expect(podRect.bottom, lessThanOrEqualTo(844.0 - 34.0 - 12.0));
        expect(podRect.height, greaterThanOrEqualTo(76.0));
        expect(podRect.height, lessThanOrEqualTo(140.0));

        // Verify 2-row layout: TextField on top, '+' / model switcher / send button on bottom toolbar
        final fieldFinder = find.byType(TextField).last;
        final plusFinder = find.byKey(const ValueKey('ai-composer-plus-menu'));
        final sendFinder = find.byIcon(Icons.arrow_upward_rounded);
        expect(plusFinder, findsOneWidget);
        expect(find.byIcon(Icons.photo_camera_outlined), findsNothing);
        expect(find.byIcon(Icons.attach_file_rounded), findsNothing);
        expect(find.byIcon(Icons.alternate_email_rounded), findsNothing);

        final fieldRect = tester.getRect(fieldFinder);
        final plusCenter = tester.getCenter(plusFinder);
        final sendCenter = tester.getCenter(sendFinder);
        expect(fieldRect.bottom, lessThanOrEqualTo(plusCenter.dy));
        expect((plusCenter.dy - sendCenter.dy).abs(), lessThan(6.0));

        // Verify '+' menu reveals camera and file actions (legacy @ KB reference removed)
        await tester.tap(plusFinder);
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.photo_camera_outlined), findsOneWidget);
        expect(find.byIcon(Icons.attach_file_rounded), findsOneWidget);
        expect(find.byIcon(Icons.alternate_email_rounded), findsNothing);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Verify AppShell omits top-left drawer menu and exposes AI & Settings on top-right
        await tester.pumpWidget(buildApp(AppShell(library: library, host: host)));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(const ValueKey('shell-menu-btn')), findsNothing);
        expect(find.byKey(const ValueKey('shell-liquid-drawer')), findsNothing);
        expect(find.byKey(const ValueKey('nav-assistant')), findsOneWidget);
        expect(find.byKey(const ValueKey('top-settings-btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('nav-knowledge')), findsNothing);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'Multi-page citation sources render as a single horizontal scrollable bar <= 80dp instead of stacking 6 rows',
      (tester) async {
        await setViewport(tester, const Size(390, 844));
        await tester.runAsync(() async {
          await repo.init();
          await saveScopedChat(
            repo,
            const LegacyChatScope(),
            {
              'id': 'chat_multi_cite',
              'schema': 1,
              'title': '电学测试',
              'updated': '2026-11-15T16:34:00Z',
              'messages': [
                {'id': 'm1', 'role': 'user', 'content': '列出书中电学的全部知识点'},
                {
                  'id': 'm2',
                  'role': 'assistant',
                  'content': '已整理电学核心知识点，见第 79、81、94、112、114、205 页。',
                  'citations': [
                    for (final page in [79, 81, 94, 112, 114, 205])
                      {
                        'fileId': 'phys_1',
                        'fileName': '义务教育教科书 物理 九年级 全一册.pdf',
                        'path': '.recording/knowledge/originals/phys_1.pdf',
                        'page': page,
                        'text': '第 $page 页电学知识点原文。',
                        'citedInAnswer': true,
                      },
                  ],
                },
              ],
            },
          );
          await writeChatPointer(
            repo,
            const LegacyChatScope(),
            'chat_multi_cite',
            const {},
          );
          await library.refresh();
        });

        await tester.runAsync(() async {
          await tester.pumpWidget(
            buildApp(
              Scaffold(
                body: AiPanel(host: host, onClose: () {}),
              ),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 250));
        });
        await tester.pumpAndSettle();

        final headerFinder = find.byKey(
          const ValueKey('ai-top-citation-sources'),
        );
        expect(headerFinder, findsOneWidget);
        final headerRect = tester.getRect(headerFinder);
        expect(headerRect.height, lessThanOrEqualTo(80.0));
        final chips = find.descendant(
          of: headerFinder,
          matching: find.byType(ActionChip),
        );
        expect(chips, findsNWidgets(6));
        final firstChipCenter = tester.getCenter(chips.at(0));
        final secondChipCenter = tester.getCenter(chips.at(1));
        expect((firstChipCenter.dy - secondChipCenter.dy).abs(), lessThan(1.0));
        expect(find.textContaining('p.79'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
