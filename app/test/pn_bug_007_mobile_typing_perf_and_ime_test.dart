import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/editor_view.dart';
import 'package:recording/editor/save_queue.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/ui/note_editor_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/note_image_layout.dart';
import 'package:recording/vault/vault_repository.dart';

class _TestSettings extends AppSettings {
  _TestSettings(String path) : super(vaultPath: path);
  @override
  Future<void> save() async {}
}

class _NullSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

Widget _wrapZh(Widget child) => MaterialApp(
  locale: const Locale('zh'),
  supportedLocales: const [Locale('zh'), Locale('en')],
  localizationsDelegates: const [
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  theme: ThemeData.light(useMaterial3: true),
  home: child,
);

Future<
  ({
    Directory root,
    VaultRepository repo,
    AppHost host,
    LibraryController library,
    String path,
  })
>
_createNoteFixture(WidgetTester tester, {String html = '<p>初始正文</p>'}) async {
  final root = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('pn-bug-007-'),
  ))!;
  addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));

  final repo = VaultRepository(DirectoryVaultFs(root));
  final library = LibraryController(repo);
  final host = AppHost(
    library: library,
    settings: _TestSettings(root.path),
    server: VaultServer(repo.fs),
    secrets: _NullSecrets(),
    openAi: () {},
    themeMode: ThemeMode.light,
    setThemeMode: (_) {},
    onSettingsChanged: () async {},
  );
  addTearDown(host.dispose);

  final path = (await tester.runAsync(() async {
    await repo.init();
    final created = await repo.createNote('', title: 'PN-BUG-007 手机打字稳定性测试');
    final snap = await repo.readNote(created.relativePath);
    final saved = await repo.saveNote(
      relativePath: created.relativePath,
      expectedHash: snap.hash,
      title: 'PN-BUG-007 手机打字稳定性测试',
      html: html,
      starred: false,
    );
    await library.refresh();
    return saved.relativePath;
  }))!;

  return (
    root: root,
    repo: repo,
    host: host,
    library: library,
    path: path,
  );
}

Future<void> _pumpReady(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

Future<void> _drainIo(WidgetTester tester, {int rounds = 15}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

void main() {
  group('PN-BUG-007: Mobile typing performance, IME safety & sync reload guard', () {
    testWidgets(
      '1) Active IME composing defers background auto-save until composition ends so WebView getHtml() never stalls typing',
      (tester) async {
        final fixture = await _createNoteFixture(tester);
        await tester.pumpWidget(
          _wrapZh(
            NoteEditorPage(
              library: fixture.library,
              host: fixture.host,
              relativePath: fixture.path,
            ),
          ),
        );
        await _pumpReady(tester);

        final view = tester.widget<EditorView>(find.byType(EditorView));
        var readHtmlCalls = 0;
        view.handle.ready = true;
        view.handle.run = (_) async {};
        view.handle.eval = (_) async {};
        view.handle.readHtml = () async {
          readHtmlCalls++;
          return '<p>组合输入完成后的新句子</p>';
        };
        view.onMessage(const EditorMessage('ready', {}));
        await tester.pump();

        // User edits text then enters active Chinese IME composition
        view.onMessage(const EditorMessage('update', {}));
        view.onMessage(const EditorMessage('composing', {'active': true}));
        expect(fixture.host.session.hasUnsavedChanges?.call(), isTrue);

        // Even after 1600ms (> 1200ms debounce), composing keeps background readHtml deferred
        await tester.pump(const Duration(milliseconds: 1600));
        expect(
          readHtmlCalls,
          0,
          reason: 'Background auto-save must wait while IME composition is active',
        );

        // Once composition finishes, auto-save flushes cleanly without losing edits
        view.onMessage(const EditorMessage('composing', {'active': false}));
        await tester.pump(const Duration(milliseconds: 1400));
        await _drainIo(tester);
        expect(
          readHtmlCalls,
          greaterThanOrEqualTo(1),
          reason: 'Auto-save must complete once IME composition finishes',
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '2) Background sync reloadFromDiskIfClean never calls setHtml while editor is focused/typing, and safely applies after blur',
      (tester) async {
        final fixture = await _createNoteFixture(tester, html: '<p>本地旧段落</p>');
        await tester.pumpWidget(
          _wrapZh(
            NoteEditorPage(
              library: fixture.library,
              host: fixture.host,
              relativePath: fixture.path,
            ),
          ),
        );
        await _pumpReady(tester);

        final view = tester.widget<EditorView>(find.byType(EditorView));
        final jsCalls = <String>[];
        view.handle.ready = true;
        view.handle.run = (s) async => jsCalls.add(s);
        view.handle.eval = (s) async => jsCalls.add(s);
        view.onMessage(const EditorMessage('ready', {}));
        await tester.pump();
        jsCalls.clear();

        // Editor is focused while user is typing (even if temporarily clean right after a save)
        view.onMessage(const EditorMessage('focus-change', {'focused': true}));
        await tester.pump();

        // Simulate remote cloud sync writing an updated file on disk
        await tester.runAsync(() async {
          final snap = await fixture.repo.readNote(fixture.path);
          await fixture.repo.saveNote(
            relativePath: fixture.path,
            expectedHash: snap.hash,
            title: snap.title,
            html: '<p>远端同步来的更新内容</p>',
            starred: false,
          );
          await fixture.host.session.reloadFromDiskIfClean?.call([fixture.path]);
        });
        await tester.pump();

        expect(
          jsCalls.any((c) => c.contains('window.recordingEditor.setHtml(')),
          isFalse,
          reason: 'Sync reload must NEVER overwrite live WebView DOM while editor is focused',
        );

        // Once editor blurs (user finishes typing), pending reload applies safely
        view.onMessage(const EditorMessage('focus-change', {'focused': false}));
        await _drainIo(tester);

        expect(
          jsCalls.any(
            (c) =>
                c.contains('window.recordingEditor.setHtml(') &&
                c.contains('远端同步来的更新内容'),
          ),
          isTrue,
          reason: 'Deferred remote update should apply cleanly once editor blurs',
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    test(
      '3) VaultRepository.saveNote uses fast isolate/in-memory snapshot path with exact hash parity and NoteImageLayout skips HTML parse when no images exist',
      () async {
        final root = await Directory.systemTemp.createTemp('pn-bug-007-repo-');
        addTearDown(() => root.delete(recursive: true));

        final fs = DirectoryVaultFs(root);
        final repo = VaultRepository(fs);
        await repo.init();
        final created = await repo.createNote('', title: '超长性能笔记');
        final initial = await repo.readNote(created.relativePath);

        // Build > 25 KB HTML to exercise the background Isolate save path
        final longHtml = List.generate(
          260,
          (i) => '<p>第 ${i + 1} 段超长中文笔记正文内容，用于验证后台 Isolate 保存与哈希一致性。</p>',
        ).join();

        final saved = await repo.saveNote(
          relativePath: created.relativePath,
          expectedHash: initial.hash,
          title: '超长性能笔记',
          html: longHtml,
          starred: true,
        );
        final reread = await repo.readNote(saved.relativePath);
        expect(saved.hash, reread.hash);
        expect(saved.markdown, reread.markdown);
        expect(saved.id, reread.id);
        expect(saved.starred, isTrue);

        // NoteImageLayout fast-path: no <img> tag writes nothing and succeeds cleanly
        final layout = NoteImageLayout(fs, saved.id);
        await layout.load();
        await layout.save(longHtml);
        expect(await fs.exists(layout.path), isFalse);
      },
    );

    test(
      '4) SaveQueue supports non-draining background debounce saves while explicit saves drain all revisions',
      () async {
        final queue = SaveQueue();
        var writes = 0;
        queue.markDirty();
        await queue.flush(() async {
          writes++;
          if (writes == 1) {
            // Simulate user typing another character during write
            queue.markDirty();
          }
        }, drainAll: false);
        expect(
          writes,
          1,
          reason:
              'Background debounce save must not spin continuously while user keeps typing',
        );
        expect(queue.dirty, isTrue);

        // Explicit save drains remaining dirty revision completely
        await queue.flush(() async {
          writes++;
        });
        expect(writes, 2);
        expect(queue.dirty, isFalse);
      },
    );

    test(
      '5) Android MainActivity delayed soft-input restore checks IME visibility to avoid resetting an active InputConnection',
      () {
        final ktFile = File(
          'android/app/src/main/kotlin/app/recording/recording/MainActivity.kt',
        );
        expect(ktFile.existsSync(), isTrue);
        final src = ktFile.readAsStringSync();
        expect(src, contains('imeAlreadyVisible'));
        expect(src, contains('isVisible(WindowInsets.Type.ime())'));
      },
    );
  });
}
