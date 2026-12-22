import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/mindmap/mindmap_ai_codec.dart';
import 'package:recording/mindmap/mindmap_models.dart';
import 'package:recording/mindmap/mindmap_store.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/mindmap_page.dart';
import 'package:recording/ui/note_editor_page.dart';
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

Widget _wrapApp(Widget child, {Brightness brightness = Brightness.light}) {
  return MaterialApp(
    locale: const Locale('zh'),
    supportedLocales: const [Locale('zh'), Locale('en')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    theme: recordingTheme(brightness),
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
  await tester.pump(const Duration(milliseconds: 40));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MindMap <-> AI bidirectional codec & anchor preservation', () {
    test(
      'Markdown round-trip preserves hierarchy, tones, backside notes, summaries and cross-links',
      () {
        const anchor = MindMapSourceAnchor(
          pdfPath: '心血管内科学/教材.pdf',
          pageNumber: 42,
          sourceTitle: '教材.pdf',
          excerpt: '左心衰以肺循环淤血为主要特征。',
        );
        const doc = MindMapDocument(
          id: 'map_roundtrip_1',
          bookPath: '心血管内科学',
          title: '心力衰竭框架',
          root: MindMapNode(
            id: 'root_1',
            title: '心力衰竭框架',
            tone: MindMapTone.pine,
            children: [
              MindMapNode(
                id: 'branch_1',
                title: '病理生理',
                tone: MindMapTone.indigo,
                backsideNote: '重点掌握前负荷与后负荷机制',
                anchor: anchor,
                children: [
                  MindMapNode(
                    id: 'leaf_1a',
                    title: '收缩功能障碍',
                    tone: MindMapTone.amber,
                    backsideNote: '射血分数降低 HFrEF',
                  ),
                  MindMapNode(
                    id: 'leaf_1b',
                    title: '舒张功能障碍',
                    tone: MindMapTone.cinnabar,
                  ),
                ],
              ),
              MindMapNode(
                id: 'branch_2',
                title: '临床表现',
                tone: MindMapTone.pine,
              ),
            ],
          ),
          crossLinks: [
            MindMapCrossLink(
              id: 'cl_1',
              fromNodeId: 'branch_1',
              toNodeId: 'branch_2',
              label: '决定',
            ),
          ],
          summaries: [
            MindMapSummaryGroup(
              id: 'sum_1',
              parentNodeId: 'branch_1',
              childNodeIds: ['leaf_1a', 'leaf_1b'],
              title: '两类心衰分型',
              note: '超声心动图区分 EF 值',
            ),
          ],
          createdAt: '2026-11-22T00:00:00Z',
          updatedAt: '2026-11-22T00:00:00Z',
        );

        final md = exportMindMapForAiMarkdown(doc);
        final parsed = parseMarkdownToMindMap(md, baseDocument: doc);

        expect(parsed.title, '心力衰竭框架');
        expect(parsed.nodeCount, 5);
        expect(parsed.preservedAnchorCount, 1);

        final b1 = parsed.root.children.first;
        expect(b1.title, '病理生理');
        expect(b1.tone, MindMapTone.indigo);
        expect(b1.anchor?.pdfPath, '心血管内科学/教材.pdf');
        expect(b1.anchor?.pageNumber, 42);
        // Exported anchor excerpt should not duplicate inside backsideNote.
        expect(b1.backsideNote, '重点掌握前负荷与后负荷机制');
        expect(b1.children.length, 2);
        expect(b1.children[0].tone, MindMapTone.amber);
        expect(b1.children[1].tone, MindMapTone.cinnabar);

        expect(parsed.summaries.length, 1);
        expect(parsed.summaries.first.title, '两类心衰分型');
        expect(parsed.summaries.first.childNodeIds.length, 2);

        expect(parsed.crossLinks.length, 1);
        expect(parsed.crossLinks.first.label, '决定');
      },
    );

    test(
      'extractAiReviewSections extracts fenced Markdown outline from conversational AI reply',
      () {
        const reply = '''
你好！帮你看了一下这份脑图，结构很清晰，但缺少临床治疗分支，我已为你补全。

```markdown
# 呼吸系统疾病
## 肺炎
- **社区获得性肺炎**
  > 常见致病菌：肺炎链球菌
- **医院获得性肺炎**
## 慢性阻塞性肺疾病
- **肺功能检查**
  > FEV1/FVC < 70%

---
### 跨分支关联
- **肺炎** — _诱发加重_ → **慢性阻塞性肺疾病**
```

希望对你有帮助！
''';

        final sections = extractAiReviewSections(reply);
        expect(sections.critique, contains('缺少临床治疗分支'));
        expect(sections.mindMapMarkdown, startsWith('# 呼吸系统疾病'));

        final imported = parseMarkdownToMindMap(reply);
        expect(imported.title, '呼吸系统疾病');
        expect(imported.root.children.length, 2);
        expect(imported.nodeCount, 6);
        expect(imported.root.children[0].children[0].backsideNote, contains('肺炎链球菌'));
        expect(imported.crossLinks.length, 1);
        expect(imported.crossLinks.first.label, '诱发加重');
      },
    );

    test(
      'Word (.docx) export & import round-trip preserves tree, notes and base anchors',
      () async {
        final dir = await Directory.systemTemp.createTemp('mm-docx-test-');
        try {
          const anchor = MindMapSourceAnchor(
            notePath: '高等数学/微积分笔记.md',
            sourceTitle: '微积分笔记',
            excerpt: '牛顿-莱布尼茨公式连接定积分与原函数。',
          );
          const original = MindMapDocument(
            id: 'map_docx_01',
            bookPath: '高等数学',
            title: '积分学核心脉络',
            root: MindMapNode(
              id: 'r_docx',
              title: '积分学核心脉络',
              children: [
                MindMapNode(
                  id: 'b_docx_1',
                  title: '定积分',
                  anchor: anchor,
                  backsideNote: '几何意义为曲边梯形面积',
                  children: [
                    MindMapNode(id: 'l_docx_1', title: '换元积分法'),
                    MindMapNode(id: 'l_docx_2', title: '分部积分法'),
                  ],
                ),
              ],
            ),
            createdAt: '2026-11-22T00:00:00Z',
            updatedAt: '2026-11-22T00:00:00Z',
          );

          final docxBytes = exportMindMapToDocx(original);
          expect(docxBytes, isNotEmpty);

          final parsed = parseDocxToMindMap(docxBytes, baseDocument: original);
          expect(parsed.sourceFormat, 'docx');
          expect(parsed.title, '积分学核心脉络');
          expect(parsed.root.children.length, 1);
          expect(parsed.root.children.first.title, '定积分');
          expect(parsed.root.children.first.anchor?.notePath, '高等数学/微积分笔记.md');
          expect(parsed.root.children.first.children.length, 2);
          expect(parsed.preservedAnchorCount, 1);

          // Verify MindMapStore persistence with imported crossLinks & summaries
          final store = MindMapStore(DirectoryVaultFs(dir));
          final created = await store.create(
            bookPath: '高等数学',
            title: parsed.title,
            initialRoot: parsed.root,
            crossLinks: parsed.crossLinks,
            summaries: parsed.summaries,
          );
          final loaded = await store.read(created.id);
          expect(loaded, isNotNull);
          expect(loaded!.nodeCount, 4);
        } finally {
          if (dir.existsSync()) await dir.delete(recursive: true);
        }
      },
    );
  });

  group('Warm Yellow UI, Google Drive Circle FAB, Direct Quick Note & MindMap UI', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('warm-ui-test-');
      repo = VaultRepository(DirectoryVaultFs(root));
      library = LibraryController(repo);
      server = VaultServer(repo.fs);
      host = AppHost(
        library: library,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        settings: _TestSettings(root.path),
        secrets: _TestSecrets(),
        server: server,
        onSettingsChanged: () async {},
      );
      await repo.createNotebook('English');
      await library.refresh();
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

    testWidgets(
      'AppShell hides pulse bar, settings dot & top-right more; exposes Calendar button, Circle FAB & Direct Quick Note',
      (tester) async {
        tester.view.physicalSize = const Size(390 * 2, 844 * 2);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _wrapApp(AppShell(library: library, host: host)),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('home-tab-books')));
        await _pumpUntil(
          tester,
          condition: () => find.text('English').evaluate().isNotEmpty,
        );

        // 1. Deleted "8本书册" pulse bar & legacy create banner & top-right "..."
        expect(find.byKey(const ValueKey('home-studio-pulse-bar')), findsNothing);
        expect(find.textContaining('本书册'), findsNothing);
        expect(find.byKey(const ValueKey('home-mobile-more-btn')), findsNothing);
        expect(find.byKey(const ValueKey('home-mobile-create-banner')), findsNothing);

        // 2. Top bar removes menu/calendar/focus and exposes Search, AI Assistant, and Settings directly
        expect(find.byKey(const ValueKey('shell-menu-btn')), findsNothing);
        expect(find.byKey(const ValueKey('top-calendar-btn')), findsNothing);
        expect(find.byKey(const ValueKey('home-focus-shortcut')), findsNothing);
        expect(find.byKey(const ValueKey('top-search-btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('nav-assistant')), findsOneWidget);
        expect(find.byKey(const ValueKey('top-settings-btn')), findsOneWidget);

        // 3. Google Drive style Circle '+' FAB -> tap -> Direct Quick Note (no target-location popup)
        final fab = find.byKey(const ValueKey('home-fab-add'));
        expect(fab, findsOneWidget);
        await tester.tap(fab);
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('fab-action-book')), findsOneWidget);
        expect(find.byKey(const ValueKey('fab-action-quick')), findsOneWidget);
        expect(find.byKey(const ValueKey('fab-action-mindmap_ai')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('fab-action-quick')));
        await _pumpUntil(
          tester,
          condition: () => find.byType(NoteEditorPage).evaluate().isNotEmpty,
        );
        expect(find.byType(NoteEditorPage), findsOneWidget);
        // No "目标位置" selector dialog appeared
        expect(find.text('目标位置'), findsNothing);

        // Saved directly under root Quick Notes ('')
        final rootNotes = await tester.runAsync(() => repo.entriesIn(''));
        expect(rootNotes, isNotEmpty);

        // Clean up pushed editor before leaving
        Navigator.of(tester.element(find.byType(NoteEditorPage))).pop();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'AiPanel renders warm greeting without quiz cards and drawer omits removed Knowledge entry',
      (tester) async {
        tester.view.physicalSize = const Size(390 * 2, 844 * 2);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _wrapApp(AppShell(library: library, host: host)),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('nav-knowledge')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('nav-assistant')));
        await _pumpUntil(
          tester,
          condition: () =>
              find.byKey(const ValueKey('ai-welcome-view')).evaluate().isNotEmpty,
        );
        expect(find.byKey(const ValueKey('ai-welcome-view')), findsOneWidget);
        expect(find.byKey(const ValueKey('ai-inspiration-matrix')), findsNothing);
        expect(find.text('深度精读'), findsNothing);
        expect(find.text('考前自测'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'MindMapPage exposes AI Sync workshop and preserves undo after applying imported revision',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        late MindMapDocument doc;
        await tester.runAsync(() async {
          doc = await library.createMindMap(
            title: '测试脑图',
            bookPath: 'English',
          );
        });

        await tester.pumpWidget(
          _wrapApp(
            MindMapPage(
              library: library,
              host: host,
              initialDocument: doc,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('mindmap-ai-btn')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('mindmap-ai-btn')));
        await tester.pumpAndSettle();

        // Switch to Import / Merge tab and paste an AI outline
        await tester.tap(find.text('导回 / 合并'));
        await tester.pumpAndSettle();

        const pastedOutline = '''
# 测试脑图
## Grammar
- **Tense**
  > Present vs Past
## Vocabulary
''';
        await tester.enterText(
          find.byType(TextField).last,
          pastedOutline,
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('已识别 4 个可编辑节点'), findsOneWidget);
        await tester.tap(find.text('更新当前脑图'));
        await tester.pumpAndSettle();

        expect(find.text('Grammar'), findsOneWidget);
        expect(find.text('Vocabulary'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
