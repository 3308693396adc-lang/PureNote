import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/backup/backup_service.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/mindmap/mindmap_models.dart';
import 'package:recording/mindmap/mindmap_store.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/home_page.dart';
import 'package:recording/ui/mindmap_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _MemorySettings extends AppSettings {
  _MemorySettings(String path) : super(vaultPath: path, language: 'zh');

  @override
  Future<void> save() async {}
}

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Atelier 2.0 1px ceramic hairline border contract holds across light and dark recordingTheme', () {
    for (final brightness in [Brightness.light, Brightness.dark]) {
      final theme = recordingTheme(brightness);
      final paper = theme.extension<PaperPalette>()!;
      final cardShape = theme.cardTheme.shape as OutlinedBorder?;
      expect(cardShape, isNotNull);
      expect(cardShape!.side.color, paper.hairline);
      expect(cardShape.side.width, 1.0);

      final dialogShape = theme.dialogTheme.shape as OutlinedBorder?;
      expect(dialogShape, isNotNull);
      expect(dialogShape!.side.color, paper.menuBorder);
      expect(dialogShape.side.width, 1.0);

      final inputBorder = theme.inputDecorationTheme.enabledBorder;
      expect(inputBorder, isNotNull);
      expect(inputBorder!.borderSide.color, paper.hairline);
      expect(inputBorder.borderSide.width, 1.0);
    }
  });

  test(
    'MindMapDocument tree operations, cross-links, summaries, Markdown export and future-version guard',
    () {
      const root = MindMapNode(
        id: 'root01',
        title: '内科学总论',
        tone: MindMapTone.pine,
        children: [
          MindMapNode(
            id: 'ch0001',
            title: '呼吸系统',
            tone: MindMapTone.amber,
            backsideNote: '重点掌握慢阻肺与哮喘鉴别',
            anchor: MindMapSourceAnchor(
              notePath: '内科学/慢阻肺笔记.md',
              pdfPath: '内科学/第九版内科学.pdf',
              pageNumber: 42,
              sourceTitle: '第九版内科学',
              excerpt: '不完全可逆的气流受限',
            ),
          ),
          MindMapNode(
            id: 'ch0002',
            title: '循环系统',
            tone: MindMapTone.cinnabar,
          ),
        ],
      );

      var doc = MindMapDocument(
        id: 'map_alpha_01',
        bookPath: '内科学',
        title: '内科学总论',
        root: root,
        crossLinks: const [
          MindMapCrossLink(
            id: 'lnk001',
            fromNodeId: 'ch0001',
            toNodeId: 'ch0002',
            label: '肺源性心脏病演变',
          ),
        ],
        summaries: const [
          MindMapSummaryGroup(
            id: 'sum001',
            parentNodeId: 'root01',
            childNodeIds: ['ch0001', 'ch0002'],
            title: '心肺耦合核心章节',
            note: '期末高频大题',
          ),
        ],
        createdAt: '2026-11-19T00:00:00Z',
        updatedAt: '2026-11-19T00:00:00Z',
        extra: const {'futureRootFlag': true},
      );

      // Indent ch0002 under ch0001, then outdent back to root01.
      final indentedRoot = doc.root.indentNode('ch0002');
      expect(indentedRoot.findParent('ch0002')?.id, 'ch0001');
      final outdentedRoot = indentedRoot.outdentNode('ch0002');
      expect(outdentedRoot.findParent('ch0002')?.id, 'root01');

      // Reorder ch0002 before ch0001 and prevent ancestor-into-descendant cycles.
      final reordered = outdentedRoot.moveNode(
        draggedId: 'ch0002',
        targetId: 'ch0001',
        relation: MindMapDropRelation.before,
      );
      expect(reordered.children.map((c) => c.id).toList(), ['ch0002', 'ch0001']);
      final cycleGuard = indentedRoot.moveNode(
        draggedId: 'ch0001',
        targetId: 'ch0002',
        relation: MindMapDropRelation.inside,
      );
      expect(cycleGuard.findParent('ch0002')?.id, 'ch0001');

      // Markdown export includes hierarchy, backside notes, source citation, summary & cross-link.
      final md = doc.toMarkdown();
      expect(md, contains('# 内科学总论'));
      expect(md, contains('## 呼吸系统'));
      expect(md, contains('> 重点掌握慢阻肺与哮喘鉴别'));
      expect(md, contains('第九版内科学 · P.42'));
      expect(md, contains('心肺耦合核心章节'));
      expect(md, contains('肺源性心脏病演变'));

      // Unknown fields survive round-trip; future schema versions reject decode/overwrite.
      final encoded = doc.encode();
      final decoded = MindMapDocument.decode(encoded);
      expect(decoded.extra['futureRootFlag'], isTrue);

      final futureJson = jsonEncode({
        ...jsonDecode(encoded) as Map<String, dynamic>,
        'version': 99,
      });
      expect(
        () => MindMapDocument.decode(futureJson),
        throwsA(isA<UnsupportedMindMapVersionException>()),
      );

      // Pruning cleans dangling links & summaries when a branch is deleted.
      final (afterRemove, _) = doc.root.removeById('ch0002');
      final pruned = doc.copyWith(root: afterRemove).pruned();
      expect(pruned.crossLinks, isEmpty);
      expect(pruned.summaries.single.childNodeIds, ['ch0001']);
    },
  );

  test(
    'MindMapStore rebase on Book rename/move, Trash soft-archive/restore, and Backup merge conflict safety',
    () async {
      final dirA = await Directory.systemTemp.createTemp('mindmap-vault-a-');
      final dirB = await Directory.systemTemp.createTemp('mindmap-vault-b-');
      addTearDown(() async {
        if (dirA.existsSync()) await dirA.delete(recursive: true);
        if (dirB.existsSync()) await dirB.delete(recursive: true);
      });

      final repoA = VaultRepository(DirectoryVaultFs(dirA));
      await repoA.createNotebook('医学讲义');
      final note = await repoA.createNote('医学讲义', title: '病理提纲');
      final storeA = MindMapStore(repoA.fs);

      var created = await storeA.create(bookPath: '医学讲义', title: '病理脉络图');
      created = await storeA.save(
        created.copyWith(
          root: created.root.addChildTo(
            created.root.id,
            MindMapNode(
              id: 'node_note_1',
              title: '细胞水肿',
              anchor: MindMapSourceAnchor(
                notePath: note.relativePath,
                sourceTitle: '病理提纲',
              ),
            ),
          ),
        ),
      );

      // Rename book -> bookPath and anchor.notePath automatically rebase.
      await repoA.renameNotebook('医学讲义', '临床病理学');
      final afterRename = await storeA.read(created.id);
      expect(afterRename, isNotNull);
      expect(afterRename!.bookPath, '临床病理学');
      expect(
        afterRename.root.findNode('node_note_1')!.anchor!.notePath,
        startsWith('临床病理学/'),
      );

      // Future-version file in .recording/mindmaps is preserved without breaking load or allowing overwrite.
      final futureRaw = jsonEncode({
        'version': 88,
        'id': 'future_map_99',
        'bookPath': '临床病理学',
        'title': '未来脑图',
        'root': {'id': 'r1', 'title': '未来节点'},
        'createdAt': '2026-11-19T00:00:00Z',
        'updatedAt': '2026-11-19T00:00:00Z',
      });
      await repoA.fs.writeStringAtomic(
        MindMapStore.path('future_map_99'),
        futureRaw,
      );
      final snapWithIssue = await storeA.load();
      expect(snapWithIssue.maps.map((m) => m.id), contains(created.id));
      expect(snapWithIssue.issues, isNotEmpty);
      await expectLater(
        () => storeA.save(
          afterRename.copyWith(id: 'future_map_99', clearTrashed: true),
        ),
        throwsA(isA<UnsupportedMindMapVersionException>()),
      );
      await repoA.fs.delete(MindMapStore.path('future_map_99'));

      // Trash book -> mind map soft-archived; restore trash -> mind map restored cleanly.
      await repoA.trashNotebook('临床病理学');
      expect((await storeA.load()).maps, isEmpty);
      expect((await storeA.load(includeTrashed: true)).maps, hasLength(1));

      final trashedItems = await repoA.trash();
      await repoA.restoreTrash(trashedItems.single.id);
      final restoredMaps = (await storeA.load()).maps;
      expect(restoredMaps, hasLength(1));
      expect(restoredMaps.single.bookPath, '临床病理学');

      // Backup export (single book & full vault) and RestoreMode.merge conflict copy protection.
      const backup = BackupService();
      final singleZip = await backup.exportVault(repoA.fs, prefix: '临床病理学');

      final fsB = DirectoryVaultFs(dirB);
      await backup.restore(fsB, singleZip, RestoreMode.replace);
      final storeB = MindMapStore(fsB);
      final onB = await storeB.read(created.id);
      expect(onB, isNotNull);

      // Diverge map on B, then merge-restore from A -> both versions preserved!
      await storeB.save(onB!.copyWith(title: 'B端本地修改版'));
      await backup.restore(fsB, singleZip, RestoreMode.merge);
      final mergedMaps = (await storeB.load()).maps;
      expect(mergedMaps, hasLength(2));
      expect(
        mergedMaps.map((m) => m.title).toSet(),
        containsAll(['B端本地修改版', '病理脉络图']),
      );
    },
  );

  testWidgets(
    'Book detail creates Mind Map, switches Map/Outline views, and pins manuscript from Card Deck',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1100, 820);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('mindmap-ui-'),
      ))!;
      final library = LibraryController(VaultRepository(DirectoryVaultFs(root)));
      final settings = _MemorySettings(root.path);
      final server = VaultServer(library.repo.fs);
      final host = AppHost(
        library: library,
        settings: settings,
        server: server,
        secrets: _NoSecrets(),
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        onSettingsChanged: () async {},
      );

      await tester.runAsync(() async {
        await library.repo.createNotebook('生理学');
        await library.repo.createNote('生理学', title: '动作电位机制');
        await library.openBook('生理学');
      });

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: const [Locale('zh'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: recordingTheme(Brightness.light),
          home: HomePage(library: library, host: host),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('book-new-mindmap')), findsOneWidget);
      expect(find.byKey(const ValueKey('records-main-panel')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('current-book-actions')),
        findsOneWidget,
      );

      // Tap "+ 新建脑图" and enter MindMapPage.
      await tester.tap(find.byKey(const ValueKey('book-new-mindmap')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '细胞电生理导图');
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(FilledButton),
        ),
      );
      await tester.pumpAndSettle();
      for (
        var i = 0;
        i < 80 && find.byType(MindMapPage).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 450));

      expect(find.byType(MindMapPage), findsOneWidget);
      expect(find.byKey(const ValueKey('mindmap-mode-switch')), findsOneWidget);

      // Add a child branch via floating capsule toolbar.
      await tester.tap(find.byKey(const ValueKey('mindmap-add-child')));
      await tester.pump();

      // Open Card Deck drawer and pin manuscript "动作电位机制" onto canvas.
      await tester.tap(find.byKey(const ValueKey('mindmap-deck-toggle')));
      await tester.pump();
      for (
        var i = 0;
        i < 60 && find.text('动作电位机制').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('mindmap-deck-sheet')), findsOneWidget);
      expect(find.text('动作电位机制'), findsWidgets);
      await tester.tap(find.text('+ 上墙').first);
      await tester.pump();

      // Switch to Outline view and verify pinned manuscript node is listed.
      await tester.tap(find.text('大纲'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byKey(const ValueKey('mindmap-outline-list')), findsOneWidget);

      // Flush debounced auto-save (350ms fake timer -> real disk IO) and verify persistence.
      await tester.pump(const Duration(milliseconds: 400));
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      final savedMaps = await tester.runAsync(
        () => MindMapStore(library.repo.fs).load(),
      );
      expect(savedMaps!.maps, hasLength(1));
      expect(savedMaps.maps.single.nodeCount, greaterThanOrEqualTo(3));
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        host.dispose();
        await server.stop();
        library.dispose();
        for (var i = 0; i < 5; i++) {
          if (!root.existsSync()) break;
          try {
            await root.delete(recursive: true);
            break;
          } on FileSystemException {
            await Future<void>.delayed(const Duration(milliseconds: 80));
          }
        }
      });
    },
  );
}
