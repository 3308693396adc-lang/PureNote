import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/ai/deepseek_client.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/mindmap/mindmap_ai_codec.dart';
import 'package:recording/scan/scan_service.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/ui/home_atelier_header.dart';
import 'package:recording/ui/home_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _TestSettings extends AppSettings {
  _TestSettings(String path) : super(vaultPath: path, language: 'zh');

  @override
  Future<void> save() async {}
}

class _TestSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

Widget _wrapApp(Widget child) {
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

Future<void> _pumpUntil(
  WidgetTester tester, {
  required bool Function() condition,
  int maxTicks = 80,
}) async {
  for (var i = 0; i < maxTicks; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump();
    if (condition()) break;
  }
  await tester.pump(const Duration(milliseconds: 30));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('UI & Vault regressions (Round 3)', () {
    late Directory tempRoot;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late AppHost host;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('round3-ui-test-');
      final fs = DirectoryVaultFs(tempRoot);
      repo = VaultRepository(fs);
      await repo.init();
      await repo.createNotebook('测试书本');
      library = LibraryController(repo);
      await library.refresh();
      server = VaultServer(fs);
      host = AppHost(
        library: library,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        settings: _TestSettings(tempRoot.path),
        secrets: _TestSecrets(),
        server: server,
        onSettingsChanged: () async {},
      );
    });

    tearDown(() async {
      host.dispose();
      server.stop();
      library.dispose();
      for (var i = 0; i < 5; i++) {
        if (!tempRoot.existsSync()) break;
        try {
          await tempRoot.delete(recursive: true);
          break;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }
      }
    });

    testWidgets(
      '1. StudioCircleFab has no inner white ring; HomePage FAB auto-hides when idle and reappears on tap/scroll',
      (tester) async {
        tester.view.physicalSize = const Size(390 * 2, 844 * 2);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _wrapApp(HomePage(library: library, host: host)),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('home-tab-books')));
        await _pumpUntil(
          tester,
          condition: () => find.text('测试书本').evaluate().isNotEmpty,
        );

        final fabFinder = find.byKey(const ValueKey('home-fab-add'));
        expect(fabFinder, findsOneWidget);
        final innerBorderContainers = find.descendant(
          of: fabFinder,
          matching: find.byWidgetPredicate((w) {
            if (w is! Container) return false;
            final dec = w.decoration;
            return dec is BoxDecoration &&
                dec.shape == BoxShape.circle &&
                dec.border != null;
          }),
        );
        expect(innerBorderContainers, findsNothing);

        AnimatedOpacity fabOpacity() => tester.widget<AnimatedOpacity>(
          find.ancestor(
            of: fabFinder,
            matching: find.byType(AnimatedOpacity),
          ).first,
        );
        IgnorePointer fabIgnore() => tester.widget<IgnorePointer>(
          find.ancestor(
            of: fabFinder,
            matching: find.byType(IgnorePointer),
          ).first,
        );
        expect(fabOpacity().opacity, 1.0);
        expect(fabIgnore().ignoring, isFalse);

        // Advance past 2.8s idle timeout -> FAB hides automatically.
        await tester.pump(const Duration(milliseconds: 3000));
        await tester.pump(const Duration(milliseconds: 260));
        expect(fabOpacity().opacity, 0.0);
        expect(fabIgnore().ignoring, isTrue);

        // Tap blank area of screen -> FAB reappears immediately.
        await tester.tapAt(const Offset(300, 620));
        await tester.pump(const Duration(milliseconds: 260));
        expect(fabOpacity().opacity, 1.0);
        expect(fabIgnore().ignoring, isFalse);

        // Hide again, then scroll -> FAB reappears.
        await tester.pump(const Duration(milliseconds: 3000));
        await tester.pump(const Duration(milliseconds: 260));
        expect(fabOpacity().opacity, 0.0);

        await tester.drag(find.text('测试书本'), const Offset(0, -40));
        await tester.pump(const Duration(milliseconds: 260));
        expect(fabOpacity().opacity, 1.0);
        expect(fabIgnore().ignoring, isFalse);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '2. HomePage removes Local/Computer & clock/motto header, opens on Books first, and uses compact liquid-glass capsules',
      (tester) async {
        tester.view.physicalSize = const Size(390 * 2, 844 * 2);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _wrapApp(HomePage(library: library, host: host)),
        );
        await tester.pumpAndSettle();

        expect(library.section, 'all');
        expect(find.byKey(const ValueKey('home-drive-tabs')), findsNothing);
        expect(find.byKey(const ValueKey('home-drive-tab-local')), findsNothing);
        expect(
          find.byKey(const ValueKey('home-drive-tab-computer')),
          findsNothing,
        );
        expect(find.text('Local'), findsNothing);
        expect(find.text('Computer'), findsNothing);

        expect(
          find.byKey(const ValueKey('home-atelier-header')),
          findsNothing,
        );
        expect(find.byType(ModernMinimalClock), findsNothing);
        expect(find.byType(ArtisticMottoDisplay), findsNothing);

        final pillFinder = find.byKey(const ValueKey('home-section-pill'));
        expect(pillFinder, findsOneWidget);
        expect(tester.getSize(pillFinder).height, lessThanOrEqualTo(40.0));
        expect(find.byKey(const ValueKey('home-tab-recent')), findsOneWidget);
        expect(find.byKey(const ValueKey('home-tab-books')), findsOneWidget);
        expect(find.byKey(const ValueKey('home-tab-quick')), findsOneWidget);
        expect(find.byKey(const ValueKey('home-tab-starred')), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '4b. AiPanel accepts up to 10 image drafts and 10 temporary attachments, ignoring overflow beyond 10',
      (tester) async {
        tester.view.physicalSize = const Size(390 * 2, 844 * 2);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        final aiKey = GlobalKey<AiPanelState>();
        await tester.pumpWidget(
          _wrapApp(Scaffold(body: AiPanel(key: aiKey, host: host, onClose: () {}))),
        );
        await _pumpUntil(
          tester,
          condition: () =>
              aiKey.currentState != null &&
              find.byKey(const ValueKey('ai-welcome-view')).evaluate().isNotEmpty,
        );

        final tinyBytes = Uint8List.fromList(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
          ),
        );
        final aiState = aiKey.currentState!;
        aiState.addTestImageDrafts([
          for (var i = 0; i < 12; i++)
            ScanAiDraft(image: tinyBytes, description: 'img-$i'),
        ]);
        aiState.addTestAttachments([
          for (var i = 0; i < 12; i++)
            (name: 'doc-$i.md', kind: 'markdown', excerpt: 'content $i'),
        ]);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(aiState.imageDraftCount, 10);
        expect(aiState.tempAttachmentCount, 10);
        expect(find.byKey(const ValueKey('ai-image-drafts-strip')), findsOneWidget);
        expect(find.byKey(const ValueKey('ai-temp-attachments-bar')), findsOneWidget);
        expect(find.textContaining('10/10'), findsNWidgets(2));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  group('4a. AiMessage multi-image serialization', () {
    test('AiMessage serializes 10 images and keeps single imageDataUrl backward compatibility', () {
      const tinyUrl = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=';
      final msgSingle = AiMessage(
        role: 'user',
        content: 'single',
        imageDataUrl: tinyUrl,
      );
      expect(msgSingle.allImageDataUrls.length, 1);
      expect((msgSingle.toJson()['content'] as List).length, 2);

      final distinctUrls = [
        for (var i = 0; i < 10; i++)
          'data:image/${i.isEven ? 'png' : 'webp'};base64,${base64Encode([137, 80, 78, 71, i])}',
      ];
      final msgTen = AiMessage(
        role: 'user',
        content: 'ten images',
        imageDataUrls: distinctUrls,
      );
      expect(msgTen.allImageDataUrls.length, 10);
      final encoded = msgTen.toJson()['content'] as List;
      expect(encoded.length, 11);
      expect(maxAiImageAttachments, greaterThanOrEqualTo(10));
      expect(maxAiFileAttachments, greaterThanOrEqualTo(10));
    });
  });

  group('5. MindMap parser recognizes tables, tree diagrams, tasks & full structured Markdown', () {
    test(
      'Parses user sample Markdown with YAML frontmatter, Markdown table (Section 2) & tree diagram (Section 4)',
      () {
        const userMd = '''---
id: fe7a2f64-972d-440e-a6c9-87c8ef6be68a
title: 思维导图测试：把一年过成有节奏的样子
created: "2026-11-22T08:24:36.193818"
updated: "2026-11-22T08:24:36.352637"
starred: false
---
# 把一年过成有节奏的样子

> 一份用于测试 Markdown 层级与脑图结构的示例大纲

## 1. 年度主题

- 一句话主题：**稳、慢、有回甘**
- 三个关键词
  - 身体：睡够、吃得干净
  - 脑子：每月读完一本非虚构
  - 关系：每周一次不看手机的晚饭

## 2. 四个季度节奏

| 季度 | 重心 | 关键动作 | 交付物 |
| --- | --- | --- | --- |
| Q1 | 打地基 | 作息回正、清掉旧账 | 一张作息表 |
| Q2 | 发力 | 主项目推进到 60% | 中期复盘 |
| Q3 | 收成 | 输出与分享 | 两篇长文 |
| Q4 | 回望 | 整理、取舍、预留空白 | 年度复盘 |

## 3. 每周固定节律

- 周一：列本周三件大事
- 周三：半天无会议深度时间
- 周五：收尾 + 下周预告
- 周日：留白，什么都不安排

## 4. 树状脑图

```text
年度主题
├── 身体
│   ├── 睡眠 7.5h
│   ├── 每周三次运动
│   └── 每季一次体检
├── 成长
│   ├── 每月一本书
│   ├── 每周写 500 字
│   └── 每季学一门小技能
├── 工作
│   ├── 主项目里程碑
│   ├── 深度时间保护
│   └── 关系维护清单
└── 生活
    ├── 一次长途旅行
    ├── 一件亲手完成的小事
    └── 固定留白日
```

## 5. 反清单

- [ ] 不为了打卡而打卡
- [ ] 不排满每一天
- [ ] 不把休息当成奖励
- [ ] 不追求一次做对

## 6. 复盘模板

1. 这季最值得的一件事？
2. 什么在悄悄消耗我？
3. 下一季要砍掉什么？
4. 如果只留一件，留哪件？''';

        final result = parseMarkdownToMindMap(userMd);
        expect(result.root.title, '把一年过成有节奏的样子');
        expect(result.root.backsideNote, '一份用于测试 Markdown 层级与脑图结构的示例大纲');
        expect(result.root.children.length, 6);

        final sec1 = result.root.children[0];
        expect(sec1.title, '1. 年度主题');
        expect(sec1.children[0].title, '一句话主题：稳、慢、有回甘');
        expect(sec1.children[1].children.length, 3);

        final sec2 = result.root.children[1];
        expect(sec2.title, '2. 四个季度节奏');
        expect(sec2.children.map((c) => c.title).toList(), ['Q1', 'Q2', 'Q3', 'Q4']);
        expect(sec2.children[0].children, isEmpty);
        expect(
          sec2.children[0].backsideNote,
          '【重心】：打地基\n【关键动作】：作息回正、清掉旧账\n【交付物】：一张作息表',
        );
        expect(sec2.children[3].children, isEmpty);
        expect(
          sec2.children[3].backsideNote,
          '【重心】：回望\n【关键动作】：整理、取舍、预留空白\n【交付物】：年度复盘',
        );

        final sec3 = result.root.children[2];
        expect(sec3.children.length, 4);

        final sec4 = result.root.children[3];
        expect(sec4.title, '4. 树状脑图');
        expect(sec4.backsideNote, isEmpty);
        expect(sec4.children.length, 1);
        final treeRoot = sec4.children.first;
        expect(treeRoot.title, '年度主题');
        expect(treeRoot.children.map((c) => c.title).toList(), ['身体', '成长', '工作', '生活']);
        expect(treeRoot.children[0].children.map((c) => c.title).toList(), [
          '睡眠 7.5h',
          '每周三次运动',
          '每季一次体检',
        ]);
        expect(treeRoot.children[3].children.map((c) => c.title).toList(), [
          '一次长途旅行',
          '一件亲手完成的小事',
          '固定留白日',
        ]);

        final sec5 = result.root.children[4];
        expect(sec5.children.length, 4);
        expect(sec5.children.first.title, '☐ 不为了打卡而打卡');

        final sec6 = result.root.children[5];
        expect(sec6.children.length, 4);
        expect(sec6.children.first.title, '这季最值得的一件事？');
      },
    );

    test('Parses standalone table-only and unfenced ASCII tree Markdown cleanly', () {
      const tableOnly = '''
| 阶段 | 目标 |
| - | - |
| 第一周 | 入门 |
| 第二周 | 进阶 |
''';
      final tableMap = parseMarkdownToMindMap(tableOnly, fallbackTitle: '学习计划');
      expect(tableMap.root.title, '学习计划');
      expect(tableMap.root.children.map((c) => c.title).toList(), ['第一周', '第二周']);
      expect(tableMap.root.children[0].children, isEmpty);
      expect(tableMap.root.children[0].backsideNote, '【目标】：入门');
      expect(tableMap.root.children[1].backsideNote, '【目标】：进阶');

      const bareTree = '''
核心知识体系
├── 基础篇
│   ├── 概念A
│   └── 概念B
└── 实战篇
    └── 案例C
''';
      final treeMap = parseMarkdownToMindMap(bareTree);
      expect(treeMap.root.children.length, 1);
      final top = treeMap.root.children.first;
      expect(top.title, '核心知识体系');
      expect(top.children.map((c) => c.title).toList(), ['基础篇', '实战篇']);
      expect(top.children[0].children.map((c) => c.title).toList(), ['概念A', '概念B']);
      expect(top.children[1].children.single.title, '案例C');
    });
  });
}
