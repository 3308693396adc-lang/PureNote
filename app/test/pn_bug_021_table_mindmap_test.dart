import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/mindmap_page.dart';
import 'package:recording/ui/mini_map_sheet.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

import 'package:recording/markdown/html_codec.dart';
import 'package:recording/markdown/markdown_codec.dart';
import 'package:recording/model/document.dart' show TableBlock;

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
  testWidgets('A mini map can be edited in place and stored with the note', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    String? outline;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                outline = await showModalBottomSheet<String>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => MiniMapSheet(outline: outline ?? ''),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, '机制');
    await tester.enterText(find.byType(TextFormField).last, '诱因 A & B');
    await tester.tap(find.byTooltip('Add child').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).last, '结果');
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(outline, '- 机制\n  - 诱因 A & B\n    - 结果');
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('结果'), findsOneWidget);
    await tester.tap(find.byTooltip('Add sibling').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).last, '结果二');
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    final html =
        '<p>前</p><pre><code class="language-purenote-map-v1">${outline!.replaceAll('&', '&amp;')}</code></pre><p>后</p>';
    final source = writeMarkdown(htmlToBlocks(html));
    expect(source, contains('    - 结果二'));
    final parsed = parseMarkdown(source);
    expect(parsed.protected, isFalse);
    expect(blocksToHtml(parsed.blocks), html);
  });

  test('One remaining column is still an editable table after saving', () {
    final cells = htmlToBlocks(
      '<table><tr><td>甲</td></tr><tr><td>乙</td></tr></table>',
    );
    final body = parseMarkdown(writeMarkdown(cells));
    expect(body.protected, isFalse);
    expect(body.blocks.single, isA<TableBlock>());
    expect((body.blocks.single as TableBlock).rows, hasLength(2));
    expect(blocksToHtml(body.blocks), contains('乙'));
  });

  test(
    'Book and Recent interleave maps and documents by actual opens',
    () async {
      final root = await Directory.systemTemp.createTemp('pn021-order-');
      addTearDown(() => root.delete(recursive: true));
      final library = LibraryController(
        VaultRepository(DirectoryVaultFs(root)),
      );
      addTearDown(library.dispose);
      await library.createNotebook('A');
      final entry = await library.createNote(title: '原理');
      final map = await library.createMindMap(title: '机制');
      expect(library.items.map((e) => e.title), ['机制', '原理']);
      await library.setSection('recent');
      expect(library.items.map((e) => e.title), ['机制', '原理']);
      await library.recordOpened(entry.relativePath);
      await library.refresh();
      expect(library.items.map((e) => e.title), ['原理', '机制']);
      final reopened = LibraryController(
        VaultRepository(DirectoryVaultFs(root)),
      );
      addTearDown(reopened.dispose);
      await reopened.openBook('A');
      expect(reopened.items.map((e) => e.title), ['原理', '机制']);
      await reopened.recordMapOpened(map);
      await reopened.refresh();
      expect(reopened.items.map((e) => e.title), ['机制', '原理']);
      await reopened.insertItem(reopened.items.last, 'A', 0);
      expect(reopened.items.map((e) => e.title), ['原理', '机制']);
      await reopened.setSection('recent');
      expect(reopened.items.map((e) => e.title), ['机制', '原理']);
      await reopened.recordOpened(entry.relativePath);
      await reopened.refresh();
      expect(reopened.items.map((e) => e.title), ['原理', '机制']);
    },
  );

  testWidgets(
    'Adding a child commits the previous title and follows the editor on a phone',
    (tester) async {
      tester.view.physicalSize = const Size(390, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('mindmap-ui-'),
      ))!;
      final library = LibraryController(
        VaultRepository(DirectoryVaultFs(root)),
      );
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

      final doc = (await tester.runAsync(() async {
        await library.createNotebook('A');
        return library.createMindMap(title: '机制');
      }))!;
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
          home: MindMapPage(library: library, host: host, initialDocument: doc),
        ),
      );
      await tester.pumpAndSettle();
      final add = find.byKey(const ValueKey('mindmap-add-child'));
      await tester.tap(add);
      await tester.pump();
      await tester.pump();
      await tester.pump();
      await tester.enterText(find.byType(TextField), '已输入的分支');
      await tester.tap(add);
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(find.text('已输入的分支'), findsOneWidget);
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      addTearDown(tester.view.resetViewInsets);
      await tester.pump();
      await tester.pump();
      final rect = tester.getRect(find.byType(TextField));
      expect(rect.left, greaterThan(0));
      expect(rect.right, lessThan(390));
      expect(rect.bottom, lessThan(540));
      await tester.enterText(find.byType(TextField), '细节');
      await tester.tap(find.byKey(const ValueKey('mindmap-add-sibling')));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(find.text('细节'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '另一个细节');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump(const Duration(milliseconds: 400));
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      final saved = await tester.runAsync(
        () => library.mindMapStore.read(doc.id),
      );
      expect(saved?.root.children.single.title, '已输入的分支');
      expect(saved?.root.children.single.children.map((n) => n.title), [
        '细节',
        '另一个细节',
      ]);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        host.dispose();
        await server.stop();
        await root.delete(recursive: true);
      });
      library.dispose();
    },
  );
}
