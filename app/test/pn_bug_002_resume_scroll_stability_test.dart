import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/editor_view.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/ui/note_editor_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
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

Future<({Directory root, AppHost host, LibraryController library, String path})>
_createNoteFixture(WidgetTester tester, {String body = ''}) async {
  final root = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('pn-bug-002-'),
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
    final created = await repo.createNote('', title: 'PN-BUG-002 切后台视口稳定测试');
    if (body.isNotEmpty) {
      await repo.fs.writeBytesAtomic(
        created.relativePath,
        utf8.encode('# PN-BUG-002 切后台视口稳定测试\n\n$body'),
      );
    }
    await library.refresh();
    return created.relativePath;
  }))!;

  return (root: root, host: host, library: library, path: path);
}

Future<void> _pumpEditorReady(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void main() {
  group('PN-BUG-002: Resume scroll & viewport stability across app switching', () {
    testWidgets(
      '1) Mid-collapse IME animation frame during backgrounding never clears resume target on short inactive->resumed switch',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetViewInsets);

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
        await _pumpEditorReady(tester);

        final editorView = tester.widget<EditorView>(find.byType(EditorView));
        final jsCalls = <String>[];
        editorView.handle.run = (script) async => jsCalls.add(script);
        editorView.handle.eval = (script) async => jsCalls.add(script);

        // Open keyboard and trigger inactive (e.g. notification shade / app switcher peek)
        tester.view.viewInsets = const FakeViewPadding(bottom: 320);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        // Trailing collapse frame still has bottom > 0 while backgrounding
        tester.view.viewInsets = const FakeViewPadding(bottom: 160);
        await tester.pump(const Duration(milliseconds: 16));
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pump(const Duration(milliseconds: 16));

        expect(
          jsCalls.any((c) => c.contains('captureResumeCaret')),
          isTrue,
        );

        // Return directly from inactive -> resumed
        jsCalls.clear();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump(const Duration(milliseconds: 120));

        expect(
          jsCalls.any((c) => c.contains('prepareResumeViewport')),
          isTrue,
          reason: 'Should arm viewport scroll lock immediately on resume',
        );
        expect(
          jsCalls.any((c) => c.contains('restoreResumeCaret')),
          isTrue,
          reason: 'Trailing collapse frame in background must not cancel resume restore',
        );

        await tester.pump(const Duration(milliseconds: 1700));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '2) Fast OS auto-IME (< 80ms) on resume still restores caret, syncs viewport across all IME animation frames, and keeps title collapsed',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetViewInsets);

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
        await _pumpEditorReady(tester);

        final editorView = tester.widget<EditorView>(find.byType(EditorView));
        final headerFinder = find.byKey(const ValueKey('note-title-header'));
        final jsCalls = <String>[];
        editorView.handle.run = (script) async => jsCalls.add(script);
        editorView.handle.eval = (script) async => jsCalls.add(script);

        // User is typing at bottom with keyboard open
        tester.view.viewInsets = const FakeViewPadding(bottom: 320);
        await tester.pumpAndSettle();
        expect(tester.getSize(headerFinder).height, lessThan(1.0));

        // Switch away to another app: IME collapses then lifecycle backgrounds
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pump(const Duration(milliseconds: 50));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();

        // Return to PureNote: OS stateUnchanged immediately pops IME at 30ms (< 80ms timer)
        jsCalls.clear();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump(const Duration(milliseconds: 30));

        // Multi-frame IME open animation: 120 -> 240 -> 320
        tester.view.viewInsets = const FakeViewPadding(bottom: 120);
        await tester.pump(const Duration(milliseconds: 16));
        tester.view.viewInsets = const FakeViewPadding(bottom: 240);
        await tester.pump(const Duration(milliseconds: 16));
        tester.view.viewInsets = const FakeViewPadding(bottom: 320);
        await tester.pump(const Duration(milliseconds: 16));

        expect(
          jsCalls.any((c) => c.contains('restoreResumeCaret')),
          isTrue,
          reason: 'Fast OS IME popup must still invoke restoreResumeCaret()',
        );
        final syncCountDuringAnim =
            jsCalls.where((c) => c.contains('syncResumeViewport')).length;
        expect(
          syncCountDuringAnim,
          greaterThanOrEqualTo(2),
          reason: 'Each IME height animation frame must sync the WebView scroll viewport',
        );

        // Settle timer fires final sync after IME stabilizes
        await tester.pump(const Duration(milliseconds: 260));
        final syncCountAfterSettle =
            jsCalls.where((c) => c.contains('syncResumeViewport')).length;
        expect(
          syncCountAfterSettle,
          greaterThan(syncCountDuringAnim),
          reason: 'Post-animation settle timer must issue a final syncResumeViewport()',
        );
        expect(
          tester.getSize(headerFinder).height,
          lessThan(1.0),
          reason: 'Title header must remain collapsed without bouncing during resume',
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '3) Delayed IME open after 80ms restoreResumeCaret still triggers post-IME syncResumeViewport',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetViewInsets);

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
        await _pumpEditorReady(tester);

        final editorView = tester.widget<EditorView>(find.byType(EditorView));
        final jsCalls = <String>[];
        editorView.handle.run = (script) async => jsCalls.add(script);
        editorView.handle.eval = (script) async => jsCalls.add(script);

        tester.view.viewInsets = const FakeViewPadding(bottom: 340);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pump();

        jsCalls.clear();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        // 80ms timer triggers restoreResumeCaret BEFORE IME appears
        await tester.pump(const Duration(milliseconds: 100));
        expect(jsCalls.any((c) => c.contains('restoreResumeCaret')), isTrue);

        // IME arrives later (at 180ms after resume)
        final beforeImeSyncs =
            jsCalls.where((c) => c.contains('syncResumeViewport')).length;
        tester.view.viewInsets = const FakeViewPadding(bottom: 180);
        await tester.pump(const Duration(milliseconds: 16));
        tester.view.viewInsets = const FakeViewPadding(bottom: 340);
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 260));

        final afterImeSyncs =
            jsCalls.where((c) => c.contains('syncResumeViewport')).length;
        expect(
          afterImeSyncs,
          greaterThan(beforeImeSyncs),
          reason: 'Delayed IME open must trigger post-resize syncResumeViewport()',
        );

        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '4) Reading-only resume never opens IME or calls restoreResumeCaret, but protects scroll via captureResumeScroll/restoreResumeScroll',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetViewInsets);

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
        await _pumpEditorReady(tester);

        final editorView = tester.widget<EditorView>(find.byType(EditorView));
        final jsCalls = <String>[];
        editorView.handle.run = (script) async => jsCalls.add(script);
        editorView.handle.eval = (script) async => jsCalls.add(script);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(jsCalls.any((c) => c.contains('captureResumeScroll')), isTrue);
        expect(jsCalls.any((c) => c.contains('captureResumeCaret')), isFalse);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump(const Duration(milliseconds: 300));

        expect(jsCalls.any((c) => c.contains('restoreResumeScroll')), isTrue);
        expect(jsCalls.any((c) => c.contains('restoreResumeCaret')), isFalse);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '5) Source-mode TextField restores bottom scroll offset after keyboard collapse on background and reopen on resume',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetViewInsets);

        final longMarkdown = List<String>.generate(
          90,
          (i) => 'Line ${i + 1}: This craft dates back to the Ming Dynasty.',
        ).join('\n\n');
        final fixture = await _createNoteFixture(tester, body: longMarkdown);
        await tester.pumpWidget(
          _wrapZh(
            NoteEditorPage(
              library: fixture.library,
              host: fixture.host,
              relativePath: fixture.path,
            ),
          ),
        );
        await _pumpEditorReady(tester);

        // Switch to Markdown source mode via More menu
        final moreBtn = find.byKey(const ValueKey('note-more-menu'));
        expect(moreBtn, findsOneWidget);
        await tester.tap(moreBtn);
        await tester.pumpAndSettle();
        final sourceItem = find.byKey(const ValueKey('menu-toggle-source'));
        expect(sourceItem, findsOneWidget);
        await tester.ensureVisible(sourceItem);
        await tester.pumpAndSettle();
        await tester.tap(sourceItem);
        await tester.pumpAndSettle();

        final sourceFieldFinder = find.byWidgetPredicate(
          (w) => w is TextField && w.scrollController != null && w.expands,
        );
        expect(sourceFieldFinder, findsOneWidget);
        final sourceField = tester.widget<TextField>(sourceFieldFinder);
        final scrollCtrl = sourceField.scrollController!;
        sourceField.focusNode!.requestFocus();
        tester.view.viewInsets = const FakeViewPadding(bottom: 320);
        await tester.pumpAndSettle();

        final bottomWithIme = scrollCtrl.position.maxScrollExtent;
        expect(bottomWithIme, greaterThan(400));
        scrollCtrl.jumpTo(bottomWithIme);
        await tester.pump();
        expect(scrollCtrl.offset, closeTo(bottomWithIme, 1.0));

        // Background: keyboard hides -> scroll clamps upward
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pumpAndSettle();
        final clampedOffset = scrollCtrl.offset;
        expect(clampedOffset, lessThan(bottomWithIme - 200));

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();

        // Resume: keyboard reopens -> scroll offset restores to bottomWithIme
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump(const Duration(milliseconds: 100));
        tester.view.viewInsets = const FakeViewPadding(bottom: 320);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 260));

        expect(
          scrollCtrl.offset,
          closeTo(bottomWithIme, 2.0),
          reason: 'Source mode must restore bottom scroll offset after resume',
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
