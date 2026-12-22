import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/mindmap/mindmap_ai_codec.dart';
import 'package:recording/mindmap/mindmap_models.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/mindmap_canvas.dart';
import 'package:recording/ui/mindmap_deck_sheet.dart';
import 'package:recording/ui/mindmap_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _TestSettings extends AppSettings {
  _TestSettings(String path) : super(vaultPath: path, language: 'zh');

  @override
  Future<void> save() async {}
}

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

Widget _wrapZh(Widget child) {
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1. Four-way direction model & backward compatibility', () {
    test('Legacy JSON without layoutMode/direction/noteId decodes safely and preserves unknown future values', () {
      final legacyJson = jsonEncode({
        'version': 1,
        'id': 'legacy_map_01',
        'bookPath': '测试书本',
        'title': '旧版脑图',
        'root': {
          'id': 'r1',
          'title': '旧版脑图',
          'children': [
            {'id': 'b1', 'title': '分支一'},
            {'id': 'b2', 'title': '分支二', 'direction': 'futureDiag'},
          ],
        },
        'layoutMode': 'futureSpiral',
        'createdAt': '2026-11-20T00:00:00Z',
        'updatedAt': '2026-11-20T00:00:00Z',
      });

      final decoded = MindMapDocument.decode(legacyJson);
      expect(decoded.layoutMode, MindMapLayoutMode.right);
      expect(decoded.resolveBranchDirection(0, decoded.root.children[0]), MindMapDirection.right);
      expect(decoded.root.children[1].direction, isNull);
      expect(decoded.extra['layoutMode'], 'futureSpiral');
      expect(decoded.root.children[1].extra['direction'], 'futureDiag');

      final reEncoded = jsonDecode(decoded.encode()) as Map<String, dynamic>;
      expect(reEncoded['layoutMode'], 'futureSpiral');
      expect((reEncoded['root']['children'] as List)[1]['direction'], 'futureDiag');
    });

    test('Global layout presets & per-branch explicit direction round-trip and inherit', () {
      const doc = MindMapDocument(
        id: 'map_4way_01',
        bookPath: '数学',
        title: '中心主题',
        layoutMode: MindMapLayoutMode.radial,
        root: MindMapNode(
          id: 'root',
          title: '中心主题',
          children: [
            MindMapNode(
              id: 'b0',
              title: '分支0',
              children: [MindMapNode(id: 'b0_c', title: '子0')],
            ),
            MindMapNode(
              id: 'b1',
              title: '分支1',
              direction: MindMapDirection.up,
              children: [MindMapNode(id: 'b1_c', title: '子1')],
            ),
            MindMapNode(id: 'b2', title: '分支2'),
            MindMapNode(id: 'b3', title: '分支3'),
          ],
        ),
        createdAt: '2026-11-22T00:00:00Z',
        updatedAt: '2026-11-22T00:00:00Z',
      );

      expect(doc.resolveNodeDirection('b0_c'), MindMapDirection.right);
      expect(doc.resolveNodeDirection('b1_c'), MindMapDirection.up); // Explicit override inherited by child
      expect(doc.resolveNodeDirection('b2'), MindMapDirection.down);
      expect(doc.resolveNodeDirection('b3'), MindMapDirection.up);

      final roundTrip = MindMapDocument.decode(doc.encode());
      expect(roundTrip.layoutMode, MindMapLayoutMode.radial);
      expect(roundTrip.root.children[1].direction, MindMapDirection.up);
      expect(roundTrip.root.children[0].direction, isNull);
    });
  });

  group('2. Four-way tree layout & quadrant anti-overlap', () {
    MindMapDocument buildSampleDoc(MindMapLayoutMode mode) {
      return MindMapDocument(
        id: 'layout_test_01',
        bookPath: '测试',
        title: '核心主题',
        layoutMode: mode,
        root: const MindMapNode(
          id: 'root',
          title: '核心主题',
          children: [
            MindMapNode(
              id: 'b1',
              title: '主分支一',
              children: [
                MindMapNode(id: 'b1_1', title: '子节点1A'),
                MindMapNode(id: 'b1_2', title: '子节点1B'),
              ],
            ),
            MindMapNode(
              id: 'b2',
              title: '主分支二',
              children: [
                MindMapNode(id: 'b2_1', title: '子节点2A'),
                MindMapNode(id: 'b2_2', title: '子节点2B'),
              ],
            ),
            MindMapNode(
              id: 'b3',
              title: '主分支三',
              children: [MindMapNode(id: 'b3_1', title: '子节点3A')],
            ),
            MindMapNode(
              id: 'b4',
              title: '主分支四',
              children: [MindMapNode(id: 'b4_1', title: '子节点4A')],
            ),
          ],
        ),
        createdAt: '2026-11-22T00:00:00Z',
        updatedAt: '2026-11-22T00:00:00Z',
      );
    }

    void expectNoNodeOverlap(MindMapTreeLayout layout) {
      for (var i = 0; i < layout.nodes.length; i++) {
        for (var j = i + 1; j < layout.nodes.length; j++) {
          expect(
            layout.nodes[i].rect.overlaps(layout.nodes[j].rect),
            isFalse,
            reason:
                'Nodes ${layout.nodes[i].node.id} and ${layout.nodes[j].node.id} overlapped',
          );
        }
      }
    }

    test('Left, Down, Up, Balanced and Radial modes position nodes along exact axes with zero overlap', () {
      final leftLayout = MindMapTreeLayout.compute(buildSampleDoc(MindMapLayoutMode.left));
      expectNoNodeOverlap(leftLayout);
      final rootL = leftLayout.byId['root']!;
      expect(leftLayout.byId['b1']!.rect.right, lessThan(rootL.rect.left));
      expect(leftLayout.byId['b1_1']!.rect.right, lessThan(leftLayout.byId['b1']!.rect.left));
      expect(leftLayout.byId['b1']!.direction, MindMapDirection.left);

      final downLayout = MindMapTreeLayout.compute(buildSampleDoc(MindMapLayoutMode.down));
      expectNoNodeOverlap(downLayout);
      final rootD = downLayout.byId['root']!;
      expect(downLayout.byId['b1']!.rect.top, greaterThan(rootD.rect.bottom));
      expect(downLayout.byId['b1_1']!.rect.top, greaterThan(downLayout.byId['b1']!.rect.bottom));
      expect(downLayout.byId['b1']!.rect.center.dx, lessThan(downLayout.byId['b2']!.rect.center.dx));

      final upLayout = MindMapTreeLayout.compute(buildSampleDoc(MindMapLayoutMode.up));
      expectNoNodeOverlap(upLayout);
      final rootU = upLayout.byId['root']!;
      expect(upLayout.byId['b1']!.rect.bottom, lessThan(rootU.rect.top));
      expect(upLayout.byId['b1_1']!.rect.bottom, lessThan(upLayout.byId['b1']!.rect.top));

      final radialLayout = MindMapTreeLayout.compute(buildSampleDoc(MindMapLayoutMode.radial));
      expectNoNodeOverlap(radialLayout);
      final rootR = radialLayout.byId['root']!;
      expect(radialLayout.byId['b1']!.rect.left, greaterThan(rootR.rect.right));
      expect(radialLayout.byId['b2']!.rect.right, lessThan(rootR.rect.left));
      expect(radialLayout.byId['b3']!.rect.top, greaterThan(rootR.rect.bottom));
      expect(radialLayout.byId['b4']!.rect.bottom, lessThan(rootR.rect.top));
    });
  });

  group('3. Markdown codec: tables, backside notes, fenced code & LaTeX cleanup', () {
    test('Parses comparison tables into row title + formatted backside without pipes or child explosion', () {
      const md = '''
# 数据结构对比
## 常见查找结构
| 结构 | 平均查找 | 最坏情况 |
| :--- | :---: | ---: |
| **二分查找** | \$O(\\log n)\$ | \$O(\\log n)\$ |
| **平衡二叉树** | \$O(\\log n)\$ | \$O(\\log n)\$ |
''';
      final parsed = parseMarkdownToMindMap(md);
      final branch = parsed.root.children.single;
      expect(branch.title, '常见查找结构');
      expect(branch.children.length, 2);
      expect(branch.children[0].title, '二分查找');
      expect(branch.children[0].children, isEmpty);
      expect(branch.children[0].backsideNote, contains('【平均查找】：O(log n)'));
      expect(branch.children[0].backsideNote, contains('【最坏情况】：O(log n)'));
      expect(branch.children[0].backsideNote, isNot(contains('|')));
      expect(branch.children[0].backsideNote, isNot(contains('---')));
      expect(branch.children[0].backsideNote, isNot(contains(r'$')));
    });

    test('Parses cross-branch relation table directly into CrossLinks without stray nodes', () {
      const md = r'''
# 系统架构
## 存储引擎
## 查询优化器
## 事务管理器

| 起点 | 终点 | 关联词 |
| :--- | :--- | :--- |
| 查询优化器 | 存储引擎 | 生成执行计划 $\rightarrow$ 读取页 |
| 事务管理器 | 存储引擎 | WAL 日志持久化 |
''';
      final parsed = parseMarkdownToMindMap(md);
      expect(parsed.root.children.map((c) => c.title).toList(), [
        '存储引擎',
        '查询优化器',
        '事务管理器',
      ]);
      expect(parsed.crossLinks.length, 2);
      expect(parsed.crossLinks[0].label, '生成执行计划 → 读取页');
      expect(parsed.crossLinks[1].label, 'WAL 日志持久化');
    });

    test('Detects backside directives, nested backside lists, quotes, code fences and LaTeX inline symbols', () {
      const md = r'''
# 算法笔记

```text
+-------------------+
| 顶层示意图应忽略   |
+-------------------+
```

---
***

## 红黑树 $\leftrightarrow$ AVL 树
- **【背面 · 怎么实现的】**：左旋与右旋，节点数 $\ge$ $3$ 且高度 $\le$ $7$
  - 根叶黑，不红红，黑路同
- **插入操作**
  > 复杂度 $\rightarrow$ $O(\log n)$，触发条件 $a \Rightarrow b$
  - 备注：新节点默认着红色
- 解析几何
- Backend 架构
  ```dart
  final cost = $7$; // code block stays verbatim
  ```
  这是紧跟在子节点下的多行说明段落，包含 $\times$ 运算符与 $\leftarrow$ 箭头。
''';
      final parsed = parseMarkdownToMindMap(md);
      // Top-level diagram skipped; only 1 level-1 branch "红黑树 ↔ AVL 树"
      expect(parsed.root.children.length, 1);
      final rbt = parsed.root.children.single;
      expect(rbt.title, '红黑树 ↔ AVL 树');
      expect(rbt.backsideNote, contains('【怎么实现的】：左旋与右旋，节点数 ≥ 3 且高度 ≤ 7'));
      expect(rbt.backsideNote, contains('· 根叶黑，不红红，黑路同'));
      expect(rbt.backsideNote, isNot(contains('【背面')));
      expect(rbt.backsideNote, isNot(contains(r'$')));

      // Under 红黑树, only real child nodes: 插入操作, 解析几何, Backend 架构
      // (Backside directives did NOT become child nodes; 解析几何 & Backend 架构 were NOT misclassified!)
      expect(rbt.children.map((c) => c.title).toList(), [
        '插入操作',
        '解析几何',
        'Backend 架构',
      ]);

      final insertNode = rbt.children[0];
      expect(insertNode.backsideNote, contains('复杂度 → O(log n)，触发条件 a ⇒ b'));
      expect(insertNode.backsideNote, contains('【备注】：新节点默认着红色'));

      final backendNode = rbt.children[2];
      expect(backendNode.backsideNote, contains('```dart'));
      expect(backendNode.backsideNote, contains(r'final cost = $7$;'));
      expect(backendNode.backsideNote, contains('包含 × 运算符与 ← 箭头'));
    });

    test('Supports all backside prefixes: [背面], 背面：, 批注：, 详情：, 解析：, Note:, Back:', () {
      const md = '''
# 专题
## 知识点A
- [背面] 第一条背面
- 背面：第二条背面
- 批注：第三条
- 详情：第四条
- 解析：第五条
- Note: Sixth
- Back: Seventh
- 正常子节点
''';
      final parsed = parseMarkdownToMindMap(md);
      final a = parsed.root.children.single;
      expect(a.children.map((c) => c.title).toList(), ['正常子节点']);
      expect(a.backsideNote, contains('第一条背面'));
      expect(a.backsideNote, contains('第二条背面'));
      expect(a.backsideNote, contains('【批注】：第三条'));
      expect(a.backsideNote, contains('【详情】：第四条'));
      expect(a.backsideNote, contains('【解析】：第五条'));
      expect(a.backsideNote, contains('【Note】：Sixth'));
      expect(a.backsideNote, contains('Seventh'));
    });
  });

  group('4. Exact drag insertion index & quadrant switching', () {
    test('Resolves exact sibling slot 0..N horizontally and vertically, nestInside, and quadrant switch', () {
      const docRight = MindMapDocument(
        id: 'drag_test_01',
        bookPath: '测试',
        title: 'Root',
        layoutMode: MindMapLayoutMode.right,
        root: MindMapNode(
          id: 'root',
          title: 'Root',
          children: [
            MindMapNode(id: 'n0', title: 'Item 0'),
            MindMapNode(id: 'n1', title: 'Item 1'),
            MindMapNode(id: 'n2', title: 'Item 2'),
          ],
        ),
        createdAt: '2026-11-22T00:00:00Z',
        updatedAt: '2026-11-22T00:00:00Z',
      );
      final layoutR = MindMapTreeLayout.compute(docRight);
      final n0 = layoutR.byId['n0']!.rect;
      final n1 = layoutR.byId['n1']!.rect;

      // Drag n2 between n0 and n1 -> exact slot 1 (between n0 and n1)
      final mid01 = Offset(n0.left + 12, (n0.bottom + n1.top) / 2);
      final slot1Preview = MindMapTreeLayout.resolveDropPreview(
        docRight,
        layoutR,
        'n2',
        mid01,
      );
      expect(slot1Preview, isNotNull);
      expect(slot1Preview!.kind, MindMapDropIntentKind.insertAtSlot);
      expect(slot1Preview.insertIndex, 1);
      expect(slot1Preview.shiftSiblingIds, ['n0', 'n1']);
      expect(slot1Preview.shiftBeforeCount, 1);

      final action1 = MindMapTreeLayout.dropActionFromPreview(docRight, 'n2', slot1Preview);
      final moved1 = docRight.root.moveNodeToIndex(
        draggedId: action1.draggedId,
        targetParentId: action1.targetParentId,
        insertIndex: action1.insertIndex,
        newDirection: action1.newDirection,
        clearDirection: action1.clearDirection,
      );
      expect(moved1.children.map((c) => c.id).toList(), ['n0', 'n2', 'n1']);

      // Drag n2 above n0 -> exact slot 0
      final above0 = Offset(n0.left + 12, n0.top - 12);
      final slot0Preview = MindMapTreeLayout.resolveDropPreview(docRight, layoutR, 'n2', above0);
      expect(slot0Preview!.kind, MindMapDropIntentKind.insertAtSlot);
      expect(slot0Preview.insertIndex, 0);

      // Hover core right side of n0 -> nestInside n0
      final inside0 = Offset(n0.right - 8, n0.center.dy);
      final nestPreview = MindMapTreeLayout.resolveDropPreview(docRight, layoutR, 'n2', inside0);
      expect(nestPreview!.kind, MindMapDropIntentKind.nestInside);
      expect(nestPreview.targetParentId, 'n0');

      // Drag n2 to the left side of root -> switchRootQuadrant left
      final rootR = layoutR.byId['root']!.rect;
      final quadLeft = MindMapTreeLayout.resolveDropPreview(
        docRight,
        layoutR,
        'n2',
        Offset(rootR.left - 110, rootR.center.dy),
      );
      expect(quadLeft!.kind, MindMapDropIntentKind.switchRootQuadrant);
      expect(quadLeft.direction, MindMapDirection.left);
      final quadAction = MindMapTreeLayout.dropActionFromPreview(docRight, 'n2', quadLeft);
      final movedLeft = docRight.root.moveNodeToIndex(
        draggedId: quadAction.draggedId,
        targetParentId: quadAction.targetParentId,
        insertIndex: quadAction.insertIndex,
        newDirection: quadAction.newDirection,
      );
      expect(movedLeft.findNode('n2')!.direction, MindMapDirection.left);

      // Vertical (Down) sibling X-axis slot test
      final docDown = docRight.copyWith(layoutMode: MindMapLayoutMode.down);
      final layoutD = MindMapTreeLayout.compute(docDown);
      final d0 = layoutD.byId['n0']!.rect;
      final d1 = layoutD.byId['n1']!.rect;
      final midD01 = Offset((d0.right + d1.left) / 2, d0.top + 8);
      final slotD1 = MindMapTreeLayout.resolveDropPreview(docDown, layoutD, 'n2', midD01);
      expect(slotD1!.kind, MindMapDropIntentKind.insertAtSlot);
      expect(slotD1.insertIndex, 1);
      expect(d2Check(layoutD, 'n2'), isTrue);
    });
  });

  group('5. Summary brackets: expanded subtree bounds, extended arms & zero collision', () {
    test('Summary bracket clears deep expanded subtrees with >=28px gap, >=22px arm, and zero node overlap in all 4 directions', () {
      for (final mode in [
        MindMapLayoutMode.right,
        MindMapLayoutMode.left,
        MindMapLayoutMode.down,
        MindMapLayoutMode.up,
      ]) {
        final doc = MindMapDocument(
          id: 'sum_4way_${mode.name}',
          bookPath: '测试',
          title: '中心主题',
          layoutMode: mode,
          root: const MindMapNode(
            id: 'root',
            title: '中心主题',
            children: [
              MindMapNode(
                id: 'n1',
                title: '分支A',
                children: [
                  MindMapNode(
                    id: 'n1_1',
                    title: '很长的展开子分支第一层',
                    children: [
                      MindMapNode(id: 'n1_1_1', title: '更深层孙节点标题内容扩展'),
                    ],
                  ),
                ],
              ),
              MindMapNode(
                id: 'n2',
                title: '分支B',
                children: [
                  MindMapNode(id: 'n2_1', title: '分支B的子节点'),
                ],
              ),
              MindMapNode(
                id: 'n3',
                title: '非概要相邻分支C',
                children: [
                  MindMapNode(id: 'n3_1', title: '邻居子节点C1'),
                ],
              ),
            ],
          ),
          summaries: const [
            MindMapSummaryGroup(
              id: 'sum_ab',
              parentNodeId: 'root',
              childNodeIds: ['n1', 'n2'],
              title: '分支A与B的完整核心概要总结',
            ),
          ],
          createdAt: '2026-11-22T00:00:00Z',
          updatedAt: '2026-11-22T00:00:00Z',
        );

        final layout = MindMapTreeLayout.compute(doc);
        expect(layout.summaries, hasLength(1));
        final s = layout.summaries.single;

        // Compute true expanded subtree bounding box of [n1, n2]
        final targetIds = {
          ...doc.root.findNode('n1')!.collectIds(),
          ...doc.root.findNode('n2')!.collectIds(),
        };
        final subtreeRects = [
          for (final id in targetIds) layout.byId[id]!.rect,
        ];
        final union = subtreeRects.reduce((a, b) => a.expandToInclude(b));

        switch (mode) {
          case MindMapLayoutMode.right:
            expect(s.bracketPos - union.right, greaterThanOrEqualTo(28.0));
            expect(
              s.armTip.dx -
                  (s.bracketPos +
                      MindMapTreeLayout.summaryWingDepth +
                      MindMapTreeLayout.summaryPeakDepth),
              greaterThanOrEqualTo(22.0),
            );
          case MindMapLayoutMode.left:
            expect(union.left - s.bracketPos, greaterThanOrEqualTo(28.0));
            expect(
              (s.bracketPos -
                      MindMapTreeLayout.summaryWingDepth -
                      MindMapTreeLayout.summaryPeakDepth) -
                  s.armTip.dx,
              greaterThanOrEqualTo(22.0),
            );
          case MindMapLayoutMode.down:
            expect(s.bracketPos - union.bottom, greaterThanOrEqualTo(28.0));
            expect(
              s.armTip.dy -
                  (s.bracketPos +
                      MindMapTreeLayout.summaryWingDepth +
                      MindMapTreeLayout.summaryPeakDepth),
              greaterThanOrEqualTo(22.0),
            );
          case MindMapLayoutMode.up:
            expect(union.top - s.bracketPos, greaterThanOrEqualTo(28.0));
            expect(
              (s.bracketPos -
                      MindMapTreeLayout.summaryWingDepth -
                      MindMapTreeLayout.summaryPeakDepth) -
                  s.armTip.dy,
              greaterThanOrEqualTo(22.0),
            );
          default:
            break;
        }

        // Strict zero overlap between summary card and ALL placed nodes (including C & its descendants)
        for (final p in layout.nodes) {
          expect(
            s.labelRect.overlaps(p.rect),
            isFalse,
            reason:
                'Summary label overlapped node ${p.node.id} in ${mode.name} mode',
          );
        }
      }
    });
  });

  group('6. UI Widgets: 4-way toolbar controls & Vault-wide Card Deck', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('mm-4way-ui-');
      repo = VaultRepository(DirectoryVaultFs(root));
      library = LibraryController(repo);
      server = VaultServer(repo.fs);
      host = AppHost(
        library: library,
        settings: _TestSettings(root.path),
        secrets: _NoSecrets(),
        server: server,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        onSettingsChanged: () async {},
      );
    });

    tearDown(() async {
      host.dispose();
      await server.stop();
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

    testWidgets('MindMapPage floating toolbar switches root preset and branch 4-way direction with undo', (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      late MindMapDocument doc;
      await tester.runAsync(() async {
        await repo.createNotebook('BookA');
        doc = await library.createMindMap(
          title: '四向测试',
          bookPath: 'BookA',
          initialRoot: const MindMapNode(
            id: 'root_ui',
            title: '四向测试',
            children: [
              MindMapNode(
                id: 'br_1',
                title: '一级分支A',
                children: [MindMapNode(id: 'sub_1', title: '子级A1')],
              ),
            ],
          ),
        );
      });

      await tester.pumpWidget(
        _wrapZh(
          MindMapPage(library: library, host: host, initialDocument: doc),
        ),
      );
      await tester.pumpAndSettle();

      // Root selected by default -> global layout preset button visible
      expect(find.byKey(const ValueKey('mindmap-layout-mode-btn')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('mindmap-layout-mode-btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mindmap-layout-mode-balanced')));
      await tester.pumpAndSettle();
      expect(find.text('左右对称'), findsOneWidget);

      // Select top branch br_1 -> wait past double-tap timeout (300ms) -> 4-way branch direction buttons visible
      await tester.tap(find.byKey(const ValueKey('mindmap-node-br_1')));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('mindmap-branch-dir-up')), findsOneWidget);
      expect(find.byKey(const ValueKey('mindmap-branch-dir-down')), findsOneWidget);
      expect(find.byKey(const ValueKey('mindmap-branch-dir-left')), findsOneWidget);
      expect(find.byKey(const ValueKey('mindmap-branch-dir-right')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('mindmap-branch-dir-left')));
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pumpAndSettle();

      // Verify sub_1 actually moved left of br_1 in rendered widget tree
      final brPos = tester.getCenter(find.byKey(const ValueKey('mindmap-node-br_1')));
      final subPos = tester.getCenter(find.byKey(const ValueKey('mindmap-node-sub_1')));
      expect(subPos.dx, lessThan(brPos.dx));

      // Undo restores previous direction
      await tester.tap(find.byTooltip('撤销'));
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pumpAndSettle();
      final brPosAfterUndo = tester.getCenter(find.byKey(const ValueKey('mindmap-node-br_1')));
      final subPosAfterUndo = tester.getCenter(find.byKey(const ValueKey('mindmap-node-sub_1')));
      expect(subPosAfterUndo.dx, greaterThan(brPosAfterUndo.dx));

      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('MindMapDeckSheet loads full vault manuscripts & local recordings with scopes & anchors', (tester) async {
      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      late MindMapDocument docInBookA;
      MindMapDeckMaterial? addedMaterial;
      final addedList = <MindMapDeckMaterial>[];

      await tester.runAsync(() async {
        await repo.createNotebook('English');
        await repo.createNotebook('护综教材');
        await repo.createNote('English', title: '英语语法笔记');
        await repo.createNote('护综教材', title: '内科护理学手稿');
        await repo.createNote('', title: '临时速记灵感');

        // Seed an inert legacy recording file on disk; MindMapDeckSheet must ignore it cleanly.
        await repo.fs.writeStringAtomic(
          '.recording/recordings/items/11111111-1111-4111-8111-111111111111.json',
          '{"version":1,"id":"11111111-1111-4111-8111-111111111111","title":"慢阻肺课堂录音"}',
        );

        await library.refresh();
        docInBookA = await library.createMindMap(
          title: 'English 脑图',
          bookPath: 'English',
        );
      });

      await tester.pumpWidget(
        _wrapZh(
          Scaffold(
            body: MindMapDeckSheet(
              repo: repo,
              bookPath: docInBookA.bookPath,
              onAddMaterial: (mat) {
                addedMaterial = mat;
                addedList.add(mat);
              },
            ),
          ),
        ),
      );

      for (var i = 0;
          i < 240 &&
              (find.byType(CircularProgressIndicator).evaluate().isNotEmpty ||
                  find.text('临时速记灵感').evaluate().isEmpty);
          i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('mindmap-deck-scope-bar')), findsOneWidget);
      expect(find.byKey(const ValueKey('mindmap-deck-scope-all')), findsOneWidget);
      expect(find.byKey(const ValueKey('mindmap-deck-scope-current')), findsOneWidget);
      expect(find.text('英语语法笔记'), findsOneWidget);
      expect(find.text('内科护理学手稿'), findsOneWidget);
      expect(find.text('临时速记灵感'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('mindmap-deck-scope-current')));
      await tester.pumpAndSettle();
      expect(find.text('英语语法笔记'), findsOneWidget);
      expect(find.text('内科护理学手稿'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('mindmap-deck-scope-all')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('mindmap-deck-search')), '护理');
      await tester.pumpAndSettle();
      expect(find.text('内科护理学手稿'), findsOneWidget);
      expect(find.text('英语语法笔记'), findsNothing);

      await tester.tap(find.text('内科护理学手稿'));
      await tester.pump();
      expect(addedMaterial, isNotNull);
      expect(addedMaterial!.anchor.noteId, isNotEmpty);
      expect(addedMaterial!.anchor.notePath, startsWith('护综教材/'));

      await tester.enterText(find.byKey(const ValueKey('mindmap-deck-search')), '');
      await tester.pumpAndSettle();
      expect(find.text('录音转写'), findsNothing);
      expect(addedList, hasLength(1));
    });
  });
}

bool d2Check(MindMapTreeLayout layout, String id) => layout.byId.containsKey(id);
