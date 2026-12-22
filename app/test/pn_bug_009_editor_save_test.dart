import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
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
import 'package:recording/vault/vault_repository.dart';

class _Settings extends AppSettings {
  _Settings(String path) : super(vaultPath: path);

  @override
  Future<void> save() async {}
}

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

class _CountingVault extends DirectoryVaultFs {
  _CountingVault(super.root);

  String? trackedPath;
  int writes = 0;
  VoidCallback? duringSecondWrite;

  @override
  Future<void> writeStringAtomic(String relative, String data) async {
    if (relative == trackedPath && ++writes == 2) duringSecondWrite?.call();
    await super.writeStringAtomic(relative, data);
  }
}

// File I/O runs on the real event loop. Keep the debounce clock frozen.
Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 250 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(done(), isTrue);
}

Future<(_CountingVault, VaultRepository, String, NoteEditorEmbedController)>
_mountEditor(WidgetTester tester) async {
  final root = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('pn009-'),
  ))!;
  addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));
  final fs = _CountingVault(root);
  final repo = VaultRepository(fs);
  final library = LibraryController(repo);
  final host = AppHost(
    library: library,
    settings: _Settings(root.path),
    server: VaultServer(repo.fs),
    secrets: _NoSecrets(),
    openAi: () {},
    themeMode: ThemeMode.light,
    setThemeMode: (_) {},
    onSettingsChanged: () async {},
  );
  addTearDown(host.dispose);
  final path = (await tester.runAsync(() async {
    await repo.init();
    final note = await repo.createNote('', title: 'Save test');
    await library.refresh();
    return note.relativePath;
  }))!;
  final controller = NoteEditorEmbedController();
  await tester.pumpWidget(
    MaterialApp(
      home: NoteEditorPage(
        library: library,
        host: host,
        relativePath: path,
        embedded: true,
        embedController: controller,
      ),
    ),
  );
  return (fs, repo, path, controller);
}

void main() {
  testWidgets(
    'Linux edits Markdown without a mobile WebView and reopens from disk',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        final (fs, repo, path, controller) = await _mountEditor(tester);
        final source = find.byKey(const ValueKey('linux-markdown-editor'));
        await _pumpUntil(
          tester,
          () =>
              source.evaluate().isNotEmpty ||
              find.byType(EditorView).evaluate().isNotEmpty,
        );
        expect(find.byType(EditorView), findsNothing);
        expect(source, findsOneWidget);
        await tester.enterText(source, 'Linux **editor**');
        var saved = false;
        final save = controller.saveNow().then((_) => saved = true);
        await _pumpUntil(tester, () => saved);
        await save;
        await tester.pumpWidget(const SizedBox.shrink());
        final reopened = await tester.runAsync(
          () => VaultRepository(DirectoryVaultFs(fs.root)).readNote(path),
        );
        expect(reopened!.markdown, contains('Linux **editor**'));
        expect(reopened.title, 'Save test');
        expect(repo.fs, same(fs));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  test('explicit callers wait for edits made during a one-shot save', () async {
    final queue = SaveQueue()..markDirty();
    final first = Completer<void>();
    final writes = <String>[];
    final background = queue.flush(() async {
      writes.add('one');
      await first.future;
    }, drainAll: false);
    queue.markDirty();
    var text = 'two';
    final manual = queue.flush(() async {
      writes.add(text);
      if (text == 'two') {
        text = 'three';
        queue.markDirty();
      }
    });
    final exit = queue.flush(() async => fail('duplicate writer'));
    expect(writes, ['one']);
    first.complete();
    await Future.wait([background, manual, exit]);
    expect(writes, ['one', 'two', 'three']);
    expect(queue.dirty, isFalse);
  });

  test(
    'a failed follow-up stays dirty until the next explicit retry',
    () async {
      final queue = SaveQueue()..markDirty();
      final first = Completer<void>();
      final background = queue.flush(() => first.future, drainAll: false);
      queue.markDirty();
      var attempts = 0;
      final manual = queue.flush(() async {
        attempts++;
        throw StateError('disk full');
      });
      final result = expectLater(
        Future.wait([background, manual]),
        throwsStateError,
      );
      first.complete();
      await result;
      expect(attempts, 1);
      expect(queue.dirty, isTrue);
      await queue.flush(() async {
        attempts++;
      });
      expect(attempts, 2);
      expect(queue.dirty, isFalse);
    },
  );

  test(
    'discard during an in-flight write does not resurrect discarded edits',
    () async {
      final queue = SaveQueue()..markDirty();
      final first = Completer<void>();
      var writes = 0;
      final saving = queue.flush(() async {
        writes++;
        await first.future;
      });
      queue
        ..markDirty()
        ..discard();
      first.complete();
      await saving;
      expect(writes, 1);
      expect(queue.dirty, isFalse);
    },
  );

  for (final lateEdit in [null, 'second edit', 'third edit']) {
    testWidgets(
      'saveNow during autosave persists the latest editor HTML before returning (late update: $lateEdit)',
      (tester) async {
        final (fs, repo, path, controller) = await _mountEditor(tester);
        await _pumpUntil(
          tester,
          () => find.byType(EditorView).evaluate().isNotEmpty,
        );
        final view = tester.widget<EditorView>(find.byType(EditorView));
        fs.trackedPath = path;
        var current = 'second edit';
        if (lateEdit != null) {
          fs.duringSecondWrite = () {
            current = lateEdit;
            view.onMessage(const EditorMessage('update', {}));
          };
        }
        final first = Completer<String>();
        var reads = 0;
        view.handle
          ..ready = true
          ..run = (_) async {}
          ..eval = (_) async {}
          ..readHtml = () async =>
              ++reads == 1 ? first.future : '<p>$current</p>';
        view.onMessage(const EditorMessage('ready', {}));
        await tester.pump();
        view.onMessage(const EditorMessage('update', {}));
        await tester.pump(const Duration(milliseconds: 1200));
        expect(reads, 1);

        view.onMessage(const EditorMessage('update', {}));
        var returned = false;
        final save = controller.saveNow().then((_) => returned = true);
        await tester.pump();
        expect(returned, isFalse);
        first.complete('<p>first edit</p>');
        await _pumpUntil(tester, () => returned);
        await save;
        final persisted = await tester.runAsync(() => repo.readNote(path));
        await tester.pumpWidget(const SizedBox.shrink());
        expect(persisted!.markdown, contains(lateEdit ?? 'second edit'));
        expect(persisted.markdown, isNot(contains('first edit')));
        expect(reads, lateEdit == null ? 2 : 3);
        expect(fs.writes, lateEdit == 'third edit' ? 3 : 2);
      },
    );
  }
}
