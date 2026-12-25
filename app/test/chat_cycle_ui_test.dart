import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/ai/deepseek_client.dart';
import 'package:recording/ai/sse.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/projects/chat_store.dart';
import 'package:recording/projects/project_models.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class TestSettings extends AppSettings {
  TestSettings(String path) : super(vaultPath: path);
  @override
  Future<void> save() async {}
}

class TestSecrets extends SecretStore {
  @override
  Future<String?> read() async => 'local-test-only';
}

class CapturingClient extends DeepSeekClient {
  final requests = <List<AiMessage>>[];
  final prompts = <String>[];
  Completer<void>? hold;
  @override
  Future<void> stream({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiMessage> messages,
    required void Function(ChatDelta) onDelta,
    String? systemPrompt,
    AiCancelToken? cancelToken,
  }) async {
    requests.add(List.of(messages));
    prompts.add(systemPrompt ?? '');
    onDelta(const ChatDelta(content: '回答保持中文。 **Source checked**'));
    if (hold != null) await hold!.future;
  }

  @override
  void stop() {
    if (hold?.isCompleted == false) hold!.complete();
    super.stop();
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
  testWidgets(
    'passing 5+ hours never auto-refreshes into a new chat; reopening restores the same conversation without empty chats',
    (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final root = await tester.runAsync(
        () => Directory.systemTemp.createTemp('recording-cycle-ui-'),
      );
      final repo = VaultRepository(DirectoryVaultFs(root!, delay: (_) async {}));
      final library = LibraryController(repo);
      final server = VaultServer(repo.fs);
      final host = AppHost(
        library: library,
        settings: TestSettings(root.path),
        server: server,
        secrets: TestSecrets(),
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        onSettingsChanged: () async {},
      );
      var now = DateTime.utc(2026, 11, 6, 12);
      final client = CapturingClient();
      Future<void> settle() async {
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      Future<void> ready() async {
        final scopeButton = find.byKey(const ValueKey('chat-scope-picker'));
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        for (var attempt = 0;
            attempt < 1200 && DateTime.now().isBefore(deadline);
            attempt++) {
          await tester.runAsync(
            () => Future<void>.delayed(
              attempt % 8 == 7 ? const Duration(milliseconds: 2) : Duration.zero,
            ),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (scopeButton.evaluate().isNotEmpty &&
              tester.widget<TextButton>(scopeButton).onPressed != null) {
            return;
          }
        }
        fail(
          'The chat did not become ready: ${tester.widgetList<Text>(find.byType(Text)).map((w) => w.data).join(' | ')}',
        );
      }

      Future<void> writesDrained() async {
        var done = false;
        Object? failure;
        host.chatWriteQueue.then(
          (_) => done = true,
          onError: (Object error) {
            failure = error;
            done = true;
          },
        );
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        for (var attempt = 0;
            !done && attempt < 1200 && DateTime.now().isBefore(deadline);
            attempt++) {
          await tester.runAsync(
            () => Future<void>.delayed(
              attempt % 8 == 7 ? const Duration(milliseconds: 2) : Duration.zero,
            ),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(done, isTrue, reason: 'Chat writes did not finish');
        expect(failure, isNull);
      }

      Future<void> open() async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: AiPanel(
                host: host,
                onClose: () {},
                clientFactory: () => client,
                clock: () => now,
              ),
            ),
          ),
        );
        await ready();
      }

      Future<void> send(String text, {bool waitForReply = true}) async {
        await tester.enterText(find.byType(TextField).last, text);
        await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
        if (waitForReply) {
          await ready();
        } else {
          await settle();
        }
        await writesDrained();
      }

      await open();
      await send('第一条问题');
      expect(client.requests, isNotEmpty);

      // Advance 4h 59m and start a second turn while streaming holds across 5h
      now = now.add(const Duration(hours: 4, minutes: 59));
      client.hold = Completer<void>();
      await send('Second message in the same session', waitForReply: false);
      now = now.add(const Duration(minutes: 1));
      expect(client.requests.length, 2);
      expect(find.byIcon(Icons.stop_rounded), findsOneWidget);

      client.hold!.complete();
      await ready();
      await writesDrained();
      client.hold = null;

      final before = (await tester.runAsync(
        () => loadScopedChats(repo, const LegacyChatScope()),
      ))!;
      expect(before.length, 1);
      expect(client.requests.last.where((m) => m.role == 'user').length, 2);

      // Advance well past 5 hours (12 hours total) and send a third message:
      // must remain in the exact same conversation with full history.
      now = now.add(const Duration(hours: 12));
      await send('Question after 12 hours');
      final after = (await tester.runAsync(
        () => loadScopedChats(repo, const LegacyChatScope()),
      ))!;
      expect(after.length, 1);
      expect(after.single['id'], before.single['id']);
      expect(client.requests.last.where((m) => m.role == 'user').length, 3);
      expect(client.requests.last.last.content, 'Question after 12 hours');
      expect(find.textContaining('five hours'), findsNothing);
      expect(find.textContaining('回答保持中文'), findsWidgets);

      // Close and reopen 24 hours later: still restores the same conversation.
      await tester.pumpWidget(const SizedBox.shrink());
      await settle();
      await writesDrained();
      now = now.add(const Duration(hours: 24));
      await open();
      expect(find.text('Question after 12 hours'), findsOneWidget);
      expect(find.textContaining('five hours'), findsNothing);
      expect(
        (await tester.runAsync(
          () => loadScopedChats(repo, const LegacyChatScope()),
        ))!.length,
        1,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await settle();
      await writesDrained();
      host.dispose();
      library.dispose();
      await tester.runAsync(() => _deleteTempDir(root));
    },
  );

  testWidgets(
    'legacy chats with old cycleStartedAt restore cleanly across textbook scopes without auto-resetting, and @ switching preserves scope isolation',
    (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('recording-folder-cycle-'),
      ))!;
      final repo = VaultRepository(DirectoryVaultFs(root, delay: (_) async {}));
      final library = LibraryController(repo);
      final host = AppHost(
        library: library,
        settings: TestSettings(root.path),
        server: VaultServer(repo.fs),
        secrets: TestSecrets(),
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        onSettingsChanged: () async {},
      );
      late Project project;
      late ProjectFolder a;
      late ProjectFolder b;
      final now = DateTime.utc(2026, 11, 6, 18);
      await tester.runAsync(() async {
        await repo.createNotebook('教材A');
        await repo.createNotebook('教材B');
        project = await host.projects.createProject('Course project');
        a = await host.projects.addFolder(project.id, '教材A');
        b = await host.projects.addFolder(project.id, '教材B');
        for (final entry in [
          (a, 'oldA', 16, 'Only A earlier question'),
          (b, 'oldB', 10, 'Only B earlier question'),
        ]) {
          final scope = FolderChatScope(project.id, entry.$1.id);
          await saveScopedChat(repo, scope, {
            'id': entry.$2,
            'schema': 1,
            'cycleStartedAt': DateTime.utc(
              2026,
              11,
              6,
              entry.$3,
            ).toIso8601String(),
            'lastActiveAt': DateTime.utc(
              2026,
              11,
              6,
              entry.$3,
            ).toIso8601String(),
            'updated': now.toIso8601String(),
            'messages': [
              {
                'id': '${entry.$2}-user',
                'role': 'user',
                'content': entry.$4,
                'reasoning': '',
              },
              {
                'id': '${entry.$2}-assistant',
                'role': 'assistant',
                'content': 'Saved response',
                'reasoning': '',
              },
            ],
          });
          await writeChatPointer(repo, scope, entry.$2, {});
        }
        await host.projects.writeUiState(projectId: project.id, folderId: a.id);
      });
      final client = CapturingClient();
      Future<void> ready() async {
        final button = find.byKey(const ValueKey('chat-scope-picker'));
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        for (var i = 0; i < 1200 && DateTime.now().isBefore(deadline); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(
              i % 8 == 7 ? const Duration(milliseconds: 2) : Duration.zero,
            ),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (button.evaluate().isNotEmpty &&
              tester.widget<TextButton>(button).onPressed != null) {
            return;
          }
        }
        fail(
          'Scoped chat never became ready: ${tester.widgetList<Text>(find.byType(Text)).map((w) => w.data).join(' | ')}',
        );
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AiPanel(
              host: host,
              onClose: () {},
              clientFactory: () => client,
              clock: () => now,
            ),
          ),
        ),
      );
      await ready();
      expect(find.text('Only A earlier question'), findsOneWidget);

      await tester.enterText(
        find.byType(TextField).last,
        '@教材B New question for B',
      );
      await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
      await ready();
      expect(client.requests, isEmpty);
      expect(
        (await tester.runAsync(
          () => host.projects.readUiState(),
        ))!['activeFolderId'],
        b.id,
      );
      // Even though oldB's cycleStartedAt was 8 hours earlier, oldB is restored
      // seamlessly without being auto-reset!
      expect(find.text('Only B earlier question'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        'New question for B',
      );

      await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
      await ready();
      expect(
        client.requests.last.map((m) => m.content).join(' '),
        contains('Only B earlier question'),
      );
      expect(client.requests.last.last.content, 'New question for B');
      expect(client.prompts.last, contains('教材B'));
      expect(
        client.requests.last.map((m) => m.content).join(' '),
        isNot(contains('Only A earlier question')),
      );

      final historiesB = (await tester.runAsync(
        () => loadScopedChats(repo, FolderChatScope(project.id, b.id)),
      ))!;
      expect(historiesB.length, 1);
      expect(historiesB.single['id'], 'oldB');

      await tester.tap(find.byKey(const ValueKey('chat-scope-picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('教材A'));
      await ready();
      await tester.enterText(find.byType(TextField).last, 'Continue A');
      await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
      await ready();
      expect(
        client.requests.last.map((m) => m.content).join(' '),
        contains('Only A earlier question'),
      );
      expect(
        client.requests.last.map((m) => m.content).join(' '),
        isNot(contains('Only B earlier question')),
      );
      expect(client.prompts.last, contains('教材A'));
      expect(client.prompts.last, isNot(contains('教材B')));
      expect(
        (await tester.runAsync(
          () => loadScopedChats(repo, FolderChatScope(project.id, a.id)),
        ))!.length,
        1,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      var done = false;
      host.chatWriteQueue.then((_) => done = true);
      final drainDeadline = DateTime.now().add(const Duration(seconds: 20));
      for (var i = 0;
          !done && i < 1200 && DateTime.now().isBefore(drainDeadline);
          i++) {
        await tester.runAsync(
          () => Future<void>.delayed(
            i % 8 == 7 ? const Duration(milliseconds: 2) : Duration.zero,
          ),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(done, isTrue);
      host.dispose();
      library.dispose();
      await tester.runAsync(() => _deleteTempDir(root));
    },
  );
}
