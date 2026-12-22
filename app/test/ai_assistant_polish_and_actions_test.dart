import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/docx/ooxml_codec.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/model/document.dart';
import 'package:recording/projects/chat_store.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/theme/glass_surface.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _TestSettings extends AppSettings {
  _TestSettings(String path) : super(vaultPath: path, language: 'zh');
  @override
  Future<void> save() async {}
}

class _TestSecrets extends SecretStore {
  @override
  Future<String?> read() async => 'sk-local-test';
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

  group('AI assistant Word export helpers', () {
    test('suggestAiWordFileName extracts clean safe stem from Markdown', () {
      expect(
        suggestAiWordFileName('# **心衰护理要点**: 第1章/总结?'),
        '心衰护理要点 第1章 总结',
      );
      expect(suggestAiWordFileName('   \n---\n'), 'Recording-Response');
    });

    test(
      'buildAiResponseDocxBytes produces valid readable DOCX preserving headings, bold, lists, tables, math, and remote images safely',
      () {
        const sample = '''# 呼吸系统复习提纲

这是一段包含 **重点加粗** 与 *斜体* 的段落。

- 支气管哮喘：可逆性气流受限
- 慢阻肺：持续性气流受限

1. 先评估气道通畅度
2. 再监测血氧饱和度

> 临床提示：注意氧疗浓度。

| 指标 | 正常范围 |
| --- | --- |
| PaO2 | 80-100 mmHg |

\$\$
FEV_1 / FVC < 70\\%
\$\$

![示意图](https://example.com/lung.png)
''';
        final bytes = buildAiResponseDocxBytes(sample);
        expect(bytes.length, greaterThan(500));
        // Valid ZIP magic bytes ("PK")
        expect(bytes[0], 0x50);
        expect(bytes[1], 0x4B);

        final decoded = readDocx(bytes);
        expect(decoded.corrupt, isFalse);
        expect(decoded.blocks, isNotEmpty);
        expect(decoded.preview, contains('呼吸系统复习提纲'));
        expect(decoded.preview, contains('重点加粗'));
        expect(decoded.preview, contains('支气管哮喘'));
        expect(decoded.preview, contains('PaO2'));
        expect(decoded.preview, contains('FEV_1 / FVC'));
        expect(decoded.preview, contains('示意图'));

        final hasHeading = decoded.blocks.any(
          (b) => b is ParagraphBlock && b.level == 1,
        );
        final hasList = decoded.blocks.any((b) => b is ListItemBlock);
        final hasTable = decoded.blocks.any((b) => b is TableBlock);
        expect(hasHeading, isTrue);
        expect(hasList, isTrue);
        expect(hasTable, isTrue);
      },
    );
  });

  group('AI assistant UI polish, unified 3-dot menu, safe-area dock & no 5h rollover', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late AppSettings settings;
    late VaultServer server;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('ai-polish-test-');
      repo = VaultRepository(DirectoryVaultFs(root));
      await repo.init();
      library = LibraryController(repo);
      settings = _TestSettings(root.path);
      server = VaultServer(repo.fs);
      host = AppHost(
        library: library,
        settings: settings,
        server: server,
        secrets: _TestSecrets(),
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
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    });

    Widget buildApp(Widget home, {double textScale = 1.0}) {
      return MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: recordingTheme(Brightness.light, glassEffects: 'reduced'),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        ),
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
      'AI response exposes ONLY the 3-dot button with Copy, Export Word, Create Mind Map, and Save',
      (tester) async {
        String? copiedText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<dynamic, dynamic>?;
                copiedText = args?['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        await setViewport(tester, const Size(412, 892));
        const answerMarkdown = '''# 临床鉴别要点

- **核心症状**：发热与咳嗽
- **辅助检查**：胸片与血常规''';

        await tester.runAsync(() async {
          await repo.createNotebook('内科笔记');
          await saveScopedChat(repo, const LegacyChatScope(), {
            'id': 'chat_actions_check',
            'schema': 1,
            'title': '鉴别要点',
            // Intentionally older than 5 hours to also verify legacy compatibility
            'cycleStartedAt': DateTime.utc(2026, 1, 1, 8).toIso8601String(),
            'lastActiveAt': DateTime.utc(2026, 1, 1, 9).toIso8601String(),
            'updated': DateTime.utc(2026, 1, 1, 9).toIso8601String(),
            'messages': [
              {'id': 'u1', 'role': 'user', 'content': '帮我总结临床鉴别要点'},
              {'id': 'a1', 'role': 'assistant', 'content': answerMarkdown},
            ],
          });
          await writeChatPointer(
            repo,
            const LegacyChatScope(),
            'chat_actions_check',
            const {},
          );
          await library.refresh();
        });

        String? exportedFileName;
        Uint8List? exportedBytes;

        await tester.pumpWidget(
          buildApp(
            Scaffold(
              body: AiPanel(
                host: host,
                onClose: () {},
                clock: () => DateTime.utc(2026, 11, 26, 12),
                exportDocxOverride: (fileName, bytes) async {
                  exportedFileName = fileName;
                  exportedBytes = bytes;
                  return '/mock/$fileName';
                },
              ),
            ),
          ),
        );
        for (var i = 0; i < 60; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (find
              .byKey(const ValueKey('ai-magazine-response'))
              .evaluate()
              .isNotEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();

        // Legacy 10-month-old chat is restored intact without any 5-hour rollover notice
        final responseFinder = find.byKey(
          const ValueKey('ai-magazine-response'),
        );
        expect(responseFinder, findsOneWidget);
        expect(find.textContaining('five hours'), findsNothing);
        expect(find.textContaining('5 小时'), findsNothing);

        // No standalone Save, Mind Map, Regenerate, Insert, or Copy buttons below the response
        expect(
          find.descendant(of: responseFinder, matching: find.byType(TextButton)),
          findsNothing,
        );
        expect(find.text('保存'), findsNothing);
        expect(find.text('生成脑图'), findsNothing);
        expect(find.text('制作脑图'), findsNothing);
        expect(find.text('重新生成'), findsNothing);

        // Exactly ONE 3-dot menu trigger below the response
        final moreBtn = find.byKey(const ValueKey('ai-response-more-a1'));
        expect(moreBtn, findsOneWidget);

        // Open 3-dot menu and verify the exact 4 options
        await tester.tap(moreBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('ai-response-action-copy')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('ai-response-action-word')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('ai-response-action-mindmap')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('ai-response-action-save')),
          findsOneWidget,
        );
        expect(find.text('复制'), findsOneWidget);
        expect(find.text('导出 Word'), findsOneWidget);
        expect(find.text('制作脑图'), findsOneWidget);
        expect(find.text('保存'), findsOneWidget);

        // 1) Copy
        await tester.tap(find.byKey(const ValueKey('ai-response-action-copy')));
        await tester.pumpAndSettle();
        expect(copiedText, answerMarkdown);

        // 2) Export Word -> real valid .docx payload
        await tester.tap(moreBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('ai-response-action-word')));
        await tester.pumpAndSettle();
        expect(exportedFileName, '临床鉴别要点.docx');
        expect(exportedBytes, isNotNull);
        final parsedDocx = readDocx(exportedBytes!);
        expect(parsedDocx.corrupt, isFalse);
        expect(parsedDocx.preview, contains('临床鉴别要点'));
        expect(parsedDocx.preview, contains('核心症状'));

        // 3) Save -> opens Book chooser dialog and saves note
        await tester.tap(moreBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('ai-response-action-save')));
        for (var i = 0; i < 12; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 40));
          if (find.text('内科笔记').evaluate().isNotEmpty) break;
        }
        await tester.pumpAndSettle();
        expect(find.text('内科笔记'), findsOneWidget);
        await tester.tap(find.text('内科笔记'));
        await tester.pump();
        final expectedNoteFile = File('${root.path}/内科笔记/临床鉴别要点.md');
        var savedContent = '';
        for (var i = 0; i < 160; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 10));
          if (expectedNoteFile.existsSync()) {
            try {
              savedContent = expectedNoteFile.readAsStringSync();
              if (savedContent.contains('核心症状')) break;
            } on FileSystemException {
              // Retry on next tick while atomic write settles on Windows.
            }
          }
        }
        expect(expectedNoteFile.existsSync(), isTrue);
        expect(savedContent, contains('临床鉴别要点'));
        expect(savedContent, contains('核心症状'));
        final savedNotes = await tester.runAsync(() async {
          repo.invalidate();
          return repo.entriesIn('内科笔记');
        });
        expect(savedNotes, isNotEmpty);

        // 4) Create Mind Map -> opens Mind Map creation sheet
        await tester.tap(moreBtn);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('ai-response-action-mindmap')),
        );
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(BottomSheet), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'Bottom composer clears system gesture bar when keyboard is hidden and avoids double padding when keyboard opens',
      (tester) async {
        await setViewport(tester, const Size(390, 844));
        tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
        addTearDown(() {
          tester.view.resetPadding();
          tester.view.resetViewPadding();
          tester.view.resetViewInsets();
        });

        await tester.pumpWidget(
          buildApp(
            AppShell(library: library, host: host),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Switch to AI Assistant inside AppShell via top-right icon
        await tester.tap(find.byKey(const ValueKey('nav-assistant')));
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump(const Duration(milliseconds: 40));
        }
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        // Embedded AiPanel stays transparent so PageBackdrop ambient tint shows through
        final aiPanelWidget = find.byType(AiPanel);
        expect(aiPanelWidget, findsOneWidget);
        final topMaterial = tester.widget<Material>(
          find
              .descendant(of: aiPanelWidget, matching: find.byType(Material))
              .first,
        );
        expect(topMaterial.type, MaterialType.transparency);
        expect(find.byKey(const ValueKey('ai-welcome-badge')), findsOneWidget);

        // Keyboard hidden: floating pod sits comfortably above 34dp gesture bar
        final podFinder = find.byKey(const ValueKey('ai-floating-input-pod'));
        final hiddenRect = tester.getRect(podFinder);
        expect(hiddenRect.bottom, closeTo(844.0 - 34.0 - 14.0, 2.0));

        // Keyboard open (300dp): Scaffold consumes viewInsets -> padding.bottom and
        // viewPadding.bottom drop to 0, so the pod floats cleanly ~14dp above the
        // keyboard without adding a duplicate 34dp gesture-bar gap.
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        tester.view.padding = const FakeViewPadding(top: 44, bottom: 0);
        await tester.pump(const Duration(milliseconds: 300));

        final keyboardRect = tester.getRect(podFinder);
        expect(keyboardRect.bottom, closeTo(844.0 - 300.0 - 14.0, 2.0));
        expect(keyboardRect.bottom, greaterThan(844.0 - 300.0 - 34.0));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'Standalone AiPanel renders LiquidAmbientCanvas and stays overflow-free at 320x640 with 1.8x text scale',
      (tester) async {
        await setViewport(tester, const Size(320, 640));
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
        tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
        addTearDown(() {
          tester.view.resetPadding();
          tester.view.resetViewPadding();
        });

        await tester.pumpWidget(
          buildApp(
            Scaffold(
              body: AiPanel(host: host, onClose: () {}),
            ),
            textScale: 1.8,
          ),
        );
        for (var i = 0; i < 12; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        expect(find.byType(LiquidAmbientCanvas), findsOneWidget);
        expect(
          find.byKey(const ValueKey('ai-floating-input-pod')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
