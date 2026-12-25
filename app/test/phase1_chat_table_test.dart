import 'dart:convert';
import 'dart:io';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/ai/deepseek_client.dart';
import 'package:recording/ai/sse.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/ui/ai_markdown.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';
import 'package:recording/vault/vault_fs.dart';

class _FakeSecrets extends SecretStore {
  @override
  Future<String?> read() async => 'local-test-only';
}

class _PendingClient extends DeepSeekClient {
  final done = Completer<void>();
  @override
  Future<void> stream({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiMessage> messages,
    required void Function(ChatDelta delta) onDelta,
    String? systemPrompt,
    AiCancelToken? cancelToken,
  }) async {
    onDelta(const ChatDelta(content: '部分回复中文'));
    await done.future;
  }

  @override
  void stop() {
    if (!done.isCompleted) done.complete();
  }
}

class _MemoryVault implements VaultFs {
  final files = <String, List<int>>{};
  @override
  String get label => 'test';
  @override
  Future<bool> exists(String path) async => files.containsKey(path);
  @override
  Future<void> ensureDir(String path) async {}
  @override
  Future<void> recoverInterruptedWrites() async {}
  @override
  Future<List<int>> readBytes(String path) async => files[path]!;
  @override
  Future<String> readString(String path) async => utf8.decode(files[path]!);
  @override
  Future<void> writeBytesAtomic(String path, List<int> data) async {
    files[path] = List.of(data);
  }

  @override
  Future<void> writeStringAtomic(String path, String data) async {
    files[path] = utf8.encode(data);
  }

  @override
  Future<void> delete(String path) async {
    files.remove(path);
  }

  @override
  Future<void> move(String from, String to) async {
    files[to] = files.remove(from)!;
  }

  @override
  Future<List<VaultNode>> list(String path) async {
    final prefix = '$path/';
    return files.keys
        .where(
          (k) =>
              k.startsWith(prefix) && !k.substring(prefix.length).contains('/'),
        )
        .map(
          (k) => VaultNode(
            name: k.substring(prefix.length),
            isDirectory: false,
            modified: DateTime(2026),
          ),
        )
        .toList();
  }
}

Future<void> _drainChatWrites(WidgetTester tester, AppHost host) async {
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  for (var round = 0; round < 10 && DateTime.now().isBefore(deadline); round++) {
    final queue = host.chatWriteQueue;
    var done = false;
    queue.then((_) => done = true, onError: (Object _) => done = true);
    for (
      var i = 0;
      !done && i < 1200 && DateTime.now().isBefore(deadline);
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(
          i % 8 == 7 ? const Duration(milliseconds: 2) : Duration.zero,
        ),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    if (identical(queue, host.chatWriteQueue)) return;
  }
}

Future<void> _deleteTempDir(Directory dir) async {
  for (var attempt = 0; attempt < 15; attempt++) {
    try {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
      return;
    } on FileSystemException {
      if (attempt == 14) rethrow;
      await Future<void>.delayed(Duration(milliseconds: 50 * (attempt + 1)));
    }
  }
}

void main() {
  test('tables handle CJK, escapes, inline code and fenced code', () {
    final parts = parseAiMarkdown(
      '前文\n| 中文 | English |\n| --- | --- |\n| 甲\\|乙 | A<br>B |\n\n```\n| no | table |\n| --- | --- |\n```',
    );
    final table = parts.whereType<AiMarkdownTable>().single;
    expect(table.rows, [
      ['中文', 'English'],
      ['甲|乙', 'A\nB'],
    ]);
    expect(
      parts.whereType<AiMarkdownText>().last.text,
      contains('| no | table |'),
    );
    expect(
      parseAiMarkdown('| a | b |\n| --- |').whereType<AiMarkdownTable>(),
      isEmpty,
    );
  });

  testWidgets('wide tables remain scrollable on a phone', (tester) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: AiMarkdown(
            '| 中 | English | 特殊 |\n| --- | --- | --- |\n| 文字 | 123 | A\\|B |',
          ),
        ),
      ),
    );
    expect(find.text('文字'), findsOneWidget);
    expect(find.text('A|B'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is SingleChildScrollView && w.scrollDirection == Axis.horizontal,
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'reopening restores the selected legacy chat and keeps unknown fields',
    (tester) async {
      late Directory dir;
      late VaultRepository repo;
      await tester.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('recording-phase1-chat-');
        repo = VaultRepository(DirectoryVaultFs(dir, delay: (_) async {}));
      });
      final library = LibraryController(repo);
      final id = '9c4165ad-e95f-4b34-b234-1ae627dce006';
      await tester.runAsync(() async {
        await saveChat(repo, {
          'id': id,
          'title': '旧聊天',
          'updated': '2026-01-01',
          'future': {'keep': true},
          'messages': [
            {'role': 'user', 'content': '以前的问题', 'extra': 42},
            {'role': 'assistant', 'content': '以前的回答', 'reasoning': '推理'},
          ],
        });
        await repo.fs.writeStringAtomic(
          '.recording/current-chat.json',
          jsonEncode({'id': id}),
        );
      });
      final host = AppHost(
        library: library,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        settings: AppSettings(),
        secrets: SecretStore(),
        server: VaultServer(repo.fs),
        onSettingsChanged: () async {},
      );
      expect((await tester.runAsync(() => loadChats(repo)))!.length, 1);
      Future<void> open() async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: AiPanel(host: host, onClose: () {}),
            ),
          ),
        );
        final scopeButton = find.byKey(const ValueKey('chat-scope-picker'));
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        for (var i = 0; i < 1200 && DateTime.now().isBefore(deadline); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(
              i % 8 == 7 ? const Duration(milliseconds: 2) : Duration.zero,
            ),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (scopeButton.evaluate().isNotEmpty &&
              tester.widget<TextButton>(scopeButton).onPressed != null) {
            break;
          }
        }
        await tester.pumpAndSettle();
      }

      await open();
      // Force a frame after the filesystem read completes.
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('以前的问题'), findsOneWidget);
      expect(find.text('以前的回答'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await _drainChatWrites(tester, host);
      await open();
      expect(find.text('以前的问题'), findsOneWidget);
      final saved = await tester.runAsync(
        () async =>
            jsonDecode(await repo.fs.readString('.recording/chats/$id.json'))
                as Map,
      );
      expect(saved!['future'], {'keep': true});
      expect((saved['messages'] as List).first['extra'], 42);
      expect(
        (saved['messages'] as List).every((m) => m['id'] is String),
        isTrue,
      );
      expect((await tester.runAsync(() => loadChats(repo)))!.length, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await _drainChatWrites(tester, host);
      host.dispose();
      library.dispose();
      await tester.runAsync(() => _deleteTempDir(dir));
    },
  );

  testWidgets(
    'closing a streaming chat preserves partial reply and does not create empty sessions',
    (tester) async {
      late Directory dir;
      late VaultRepository repo;
      await tester.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('recording-stream-chat-');
        repo = VaultRepository(DirectoryVaultFs(dir, delay: (_) async {}));
      });
      final library = LibraryController(repo);
      final host = AppHost(
        library: library,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        settings: AppSettings(),
        secrets: _FakeSecrets(),
        server: VaultServer(repo.fs),
        onSettingsChanged: () async {},
      );
      Future<void> open() async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: AiPanel(
                host: host,
                onClose: () {},
                clientFactory: _PendingClient.new,
              ),
            ),
          ),
        );
        final scopeButton = find.byKey(const ValueKey('chat-scope-picker'));
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        for (var i = 0; i < 1200 && DateTime.now().isBefore(deadline); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(
              i % 8 == 7 ? const Duration(milliseconds: 2) : Duration.zero,
            ),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (scopeButton.evaluate().isNotEmpty &&
              tester.widget<TextButton>(scopeButton).onPressed != null) {
            break;
          }
        }
        await tester.pumpAndSettle();
      }

      await open();
      await tester.enterText(
        find.widgetWithText(TextField, 'Ask a question...'),
        '第一次提问',
      );
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      final replyDeadline = DateTime.now().add(const Duration(seconds: 20));
      for (
        var attempt = 0;
        attempt < 1200 &&
            DateTime.now().isBefore(replyDeadline) &&
            find.text('部分回复中文').evaluate().isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(
            attempt % 8 == 7 ? const Duration(milliseconds: 2) : Duration.zero,
          ),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.text('部分回复中文'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await _drainChatWrites(tester, host);
      await open();
      // Disk-backed history can still be loading under a full-suite/CI load.
      // Wait for the actual restored question, retaining the bounded assertion.
      final restoreDeadline = DateTime.now().add(const Duration(seconds: 20));
      for (
        var attempt = 0;
        attempt < 1200 &&
            DateTime.now().isBefore(restoreDeadline) &&
            find.text('第一次提问').evaluate().isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(
            attempt % 8 == 7 ? const Duration(milliseconds: 2) : Duration.zero,
          ),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.text('第一次提问'), findsOneWidget);
      expect(find.text('部分回复中文'), findsOneWidget);
      final chats = await tester.runAsync(() => loadChats(repo));
      expect(chats!.length, 1);
      final messages = chats.single['messages'] as List;
      expect(messages.length, 2);
      expect(messages.map((m) => m['id']).toSet().length, 2);
      await tester.pumpWidget(const SizedBox.shrink());
      await _drainChatWrites(tester, host);
      host.dispose();
      library.dispose();
      await tester.runAsync(() => _deleteTempDir(dir));
    },
  );

  testWidgets(
    'new conversation is explicit and deletion requires confirmation',
    (tester) async {
      final fs = _MemoryVault();
      final repo = VaultRepository(fs);
      final library = LibraryController(repo);
      const id = '9c4165ad-e95f-4b34-b234-1ae627dce006';
      await saveChat(repo, {
        'id': id,
        'title': '历史',
        'updated': '2026-01-01',
        'messages': [
          {'role': 'user', 'content': '原来的问题'},
          {'role': 'assistant', 'content': '原来的回答'},
        ],
      });
      final host = AppHost(
        library: library,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        settings: AppSettings(),
        secrets: _FakeSecrets(),
        server: VaultServer(fs),
        onSettingsChanged: () async {},
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AiPanel(host: host, onClose: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('原来的问题'), findsOneWidget);
      await tester.tap(find.byTooltip('Chat menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete Chat'));
      await tester.pumpAndSettle();
      expect(find.text('Delete This Chat?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect((await loadChats(repo)).length, 1);
      await tester.tap(find.byTooltip('Chat menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('New Chat'));
      await tester.pumpAndSettle();
      expect(find.text('原来的问题'), findsNothing);
      expect((await loadChats(repo)).length, 1);
      await tester.tap(find.byTooltip('Chat menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Chat History'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('历史'));
      await tester.pumpAndSettle();
      expect(find.text('原来的问题'), findsOneWidget);
      await tester.tap(find.byTooltip('Chat menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete Chat'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      expect(await loadChats(repo), isEmpty);
      expect((await fs.list('.recording/trash/chats')).length, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      host.dispose();
      library.dispose();
    },
  );

  test('unknown chat schema is never overwritten', () async {
    final dir = await Directory.systemTemp.createTemp('recording-future-chat-');
    final repo = VaultRepository(DirectoryVaultFs(dir));
    const raw = '{"id":"future","schema":2,"private":"retain"}';
    await repo.fs.writeStringAtomic('.recording/chats/future.json', raw);
    await expectLater(
      saveChat(repo, {'id': 'future', 'messages': []}),
      throwsFormatException,
    );
    await expectLater(loadChats(repo), throwsFormatException);
    expect(await repo.fs.readString('.recording/chats/future.json'), raw);
    await dir.delete(recursive: true);
  });
}
