import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/projects/chat_store.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _TestSettings extends AppSettings {
  _TestSettings(String path) : super(vaultPath: path);

  @override
  Future<void> save() async {}
}

class _TestSecrets extends SecretStore {
  @override
  Future<String?> read() async => 'local-test-only';
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  int maxAttempts = 600,
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 30));
    if (predicate()) return;
  }
  fail('Condition did not become true within timeout');
}

Future<void> _drainWrites(WidgetTester tester, AppHost host) async {
  for (var round = 0; round < 10; round++) {
    final queue = host.chatWriteQueue;
    var done = false;
    queue.then((_) => done = true, onError: (Object _) => done = true);
    await _pumpUntil(tester, () => done);
    if (identical(queue, host.chatWriteQueue)) return;
  }
}

void main() {
  test(
    'resilient loader isolates corrupt, future-schema, temp, and conflict files without weakening strict contracts',
    () async {
      final root = await Directory.systemTemp.createTemp('recording-chat-res-');
      addTearDown(() => root.delete(recursive: true));
      final repo = VaultRepository(DirectoryVaultFs(root));
      await repo.fs.ensureDir('.recording/chats');

      const futureRaw = '{"id":"future","schema":2,"private":"keep-me","messages":[]}';
      const brokenRaw = '{not valid json';
      final okBase = jsonEncode({
        'id': 'chat_ok',
        'schema': 1,
        'title': '基础对话',
        'updated': '2026-11-10T08:00:00.000Z',
        'messages': [
          {'id': 'u1', 'role': 'user', 'content': '原始问题'},
        ],
      });
      final okConflict = jsonEncode({
        'id': 'chat_ok',
        'schema': 1,
        'title': '更完整冲突副本',
        'updated': '2026-11-10T09:00:00.000Z',
        'messages': [
          {'id': 'u1', 'role': 'user', 'content': '原始问题'},
          {'id': 'a1', 'role': 'assistant', 'content': '原始回答'},
          {'id': 'u2', 'role': 'user', 'content': '追问细节'},
        ],
      });
      final conflictOnly = jsonEncode({
        'id': 'chat_conflict',
        'schema': 1,
        'title': '仅冲突副本对话',
        'updated': '2026-11-10T10:00:00.000Z',
        'messages': [
          {'id': 'u3', 'role': 'user', 'content': '冲突副本内容'},
        ],
      });
      const tmpArtifact = '{"id":"chat_ok","messages":[]}';

      await repo.fs.writeStringAtomic('.recording/chats/chat_ok.json', okBase);
      await repo.fs.writeStringAtomic(
        '.recording/chats/chat_ok (1).json',
        okConflict,
      );
      await repo.fs.writeStringAtomic(
        '.recording/chats/chat_conflict (1).json',
        conflictOnly,
      );
      await repo.fs.writeStringAtomic('.recording/chats/broken.json', brokenRaw);
      await repo.fs.writeStringAtomic('.recording/chats/future.json', futureRaw);
      await repo.fs.writeStringAtomic(
        '.recording/chats/chat_ok.json.tmp.json',
        tmpArtifact,
      );

      // Strict contracts must still reject unknown schema and never overwrite it.
      await expectLater(loadChats(repo), throwsFormatException);
      await expectLater(
        saveChat(repo, {'id': 'future', 'messages': []}),
        throwsFormatException,
      );
      expect(await repo.fs.readString('.recording/chats/future.json'), futureRaw);

      final result = await loadScopedChatsResilient(
        repo,
        const LegacyChatScope(),
      );
      expect(result.entries.map((e) => e.id).toList(), [
        'chat_conflict',
        'chat_ok',
      ]);
      expect(
        (result.entries.firstWhere((e) => e.id == 'chat_ok').chat['messages']
                as List)
            .length,
        3,
      );
      expect(
        result.entries.firstWhere((e) => e.id == 'chat_conflict').fromConflictCopy,
        isTrue,
      );
      expect(result.skippedCount, 2);
      expect(
        result.skippedFiles,
        containsAll([
          '.recording/chats/broken.json',
          '.recording/chats/future.json',
        ]),
      );
      // Original files (including temp/corrupt/future/conflict) remain intact.
      expect(await repo.fs.readString('.recording/chats/broken.json'), brokenRaw);
      expect(await repo.fs.readString('.recording/chats/future.json'), futureRaw);
      expect(
        await repo.fs.readString('.recording/chats/chat_ok.json.tmp.json'),
        tmpArtifact,
      );
    },
  );

  testWidgets(
    'openHistorySheet surfaces other-scope chats when active scope is empty and opens selected chat',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('recording-cross-scope-'),
      ))!;
      final repo = VaultRepository(DirectoryVaultFs(root));
      final library = LibraryController(repo);
      final host = AppHost(
        library: library,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        settings: _TestSettings(root.path),
        secrets: _TestSecrets(),
        server: VaultServer(repo.fs),
        onSettingsChanged: () async {},
      );

      await tester.runAsync(() async {
        await saveScopedChat(repo, const LegacyChatScope(), {
          'id': 'legacy_old_01',
          'schema': 1,
          'title': '跨作用域普通对话',
          'updated': '2026-11-10T09:00:00.000Z',
          'messages': [
            {'id': 'u1', 'role': 'user', 'content': '普通作用域历史消息'},
            {'id': 'a1', 'role': 'assistant', 'content': '普通作用域历史回复'},
          ],
        });
        final extraProj = await host.projects.createProject('历史项目');
        await saveScopedChat(repo, ProjectChatScope(extraProj.id), {
          'id': 'proj_old_01',
          'schema': 1,
          'title': '项目早期问答',
          'updated': '2026-11-10T08:00:00.000Z',
          'messages': [
            {'id': 'u2', 'role': 'user', 'content': '项目内的问题'},
          ],
        });
        final emptyProj = await host.projects.createProject('空白当前项目');
        await host.projects.writeUiState(projectId: emptyProj.id);
      });

      final aiKey = GlobalKey<AiPanelState>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AiPanel(key: aiKey, host: host, onClose: () {}),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => aiKey.currentState?.canChooseScope == true,
      );

      expect(find.text('普通作用域历史消息'), findsNothing);

      unawaitedFuture() => aiKey.currentState!.openHistorySheet();
      unawaitedFuture();
      await _pumpUntil(
        tester,
        () => find.text('跨作用域普通对话').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      expect(find.text('项目早期问答'), findsOneWidget);

      await tester.tap(find.text('跨作用域普通对话'));
      await _pumpUntil(
        tester,
        () =>
            find.text('普通作用域历史消息').evaluate().isNotEmpty &&
            aiKey.currentState?.canChooseScope == true,
      );
      await tester.pumpAndSettle();
      expect(find.text('普通作用域历史回复'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await _drainWrites(tester, host);
      await tester.runAsync(() async {
        host.dispose();
        library.dispose();
        await root.delete(recursive: true);
      });
    },
  );

  testWidgets(
    'AiPanel inside IndexedStack reloads history when library switches vault',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final vaultA = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('recording-vault-a-'),
      ))!;
      final vaultB = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('recording-vault-b-'),
      ))!;
      final repoA = VaultRepository(DirectoryVaultFs(vaultA));
      final library = LibraryController(repoA);
      final host = AppHost(
        library: library,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        settings: _TestSettings(vaultA.path),
        secrets: _TestSecrets(),
        server: VaultServer(repoA.fs),
        onSettingsChanged: () async {},
      );

      await tester.runAsync(() async {
        final repoB = VaultRepository(DirectoryVaultFs(vaultB));
        await saveScopedChat(repoB, const LegacyChatScope(), {
          'id': 'vault_b_chat',
          'schema': 1,
          'title': '新库保留会话',
          'updated': '2026-11-11T10:00:00.000Z',
          'messages': [
            {'id': 'ub1', 'role': 'user', 'content': '切换到VaultB后的历史问题'},
            {'id': 'ab1', 'role': 'assistant', 'content': 'VaultB的完整回答'},
          ],
        });
        await writeChatPointer(repoB, const LegacyChatScope(), 'vault_b_chat', {});
        await repoB.fs.writeStringAtomic('.recording/chats/bad.json', '{broken');
      });

      final aiKey = GlobalKey<AiPanelState>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: IndexedStack(
              index: 0,
              children: [
                const SizedBox.expand(),
                AiPanel(key: aiKey, host: host, onClose: () {}),
              ],
            ),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => aiKey.currentState?.canChooseScope == true,
      );
      expect(find.text('切换到VaultB后的历史问题'), findsNothing);

      await tester.runAsync(() => library.useVault(vaultB.path));
      await _pumpUntil(
        tester,
        () =>
            aiKey.currentState?.canChooseScope == true &&
            find
                .text('切换到VaultB后的历史问题', skipOffstage: false)
                .evaluate()
                .isNotEmpty,
      );
      expect(
        find.text('VaultB的完整回答', skipOffstage: false),
        findsOneWidget,
      );
      expect(
        await tester.runAsync(
          () => library.repo.fs.readString('.recording/chats/bad.json'),
        ),
        '{broken',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await _drainWrites(tester, host);
      await tester.runAsync(() async {
        host.dispose();
        library.dispose();
        await vaultA.delete(recursive: true);
        await vaultB.delete(recursive: true);
      });
    },
  );

  testWidgets(
    '5-hour expired chat stays visible in history sheet and rename updates saved list immediately',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('recording-5h-rename-'),
      ))!;
      final repo = VaultRepository(DirectoryVaultFs(root));
      final library = LibraryController(repo);
      final host = AppHost(
        library: library,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        settings: _TestSettings(root.path),
        secrets: _TestSecrets(),
        server: VaultServer(repo.fs),
        onSettingsChanged: () async {},
      );
      final t0 = DateTime.utc(2026, 11, 6, 8);
      final now = t0.add(const Duration(hours: 6));

      await tester.runAsync(() async {
        await saveScopedChat(repo, const LegacyChatScope(), {
          'id': 'stale_chat_01',
          'schema': 1,
          'title': '旧标题会话',
          'cycleStartedAt': t0.toIso8601String(),
          'lastActiveAt': t0.add(const Duration(minutes: 15)).toIso8601String(),
          'updated': t0.add(const Duration(minutes: 15)).toIso8601String(),
          'messages': [
            {'id': 'u1', 'role': 'user', 'content': '六小时前的问题'},
            {'id': 'a1', 'role': 'assistant', 'content': '六小时前的回复'},
          ],
        });
        await writeChatPointer(repo, const LegacyChatScope(), 'stale_chat_01', {});
      });

      final aiKey = GlobalKey<AiPanelState>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AiPanel(
              key: aiKey,
              host: host,
              onClose: () {},
              clock: () => now,
            ),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () =>
            aiKey.currentState?.canChooseScope == true &&
            find.text('六小时前的问题').evaluate().isNotEmpty,
      );
      // After 5h inactivity, the conversation stays restored without auto-resetting.
      expect(find.text('六小时前的问题'), findsOneWidget);

      // History sheet also surfaces the saved chat without data loss.
      aiKey.currentState!.openHistorySheet();
      await _pumpUntil(
        tester,
        () => find.text('旧标题会话').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('旧标题会话'));
      await _pumpUntil(
        tester,
        () =>
            find.text('六小时前的问题').evaluate().isNotEmpty &&
            aiKey.currentState?.canChooseScope == true,
      );
      await tester.pumpAndSettle();

      // Rename the opened chat and confirm the saved list reflects the new title.
      await tester.tap(find.byKey(const ValueKey('chat-more-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename Chat'));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      expect(dialog, findsOneWidget);
      await tester.enterText(
        find.descendant(of: dialog, matching: find.byType(TextField)),
        '重命名后会话',
      );
      await tester.tap(
        find.descendant(of: dialog, matching: find.text('Save')),
      );
      await _pumpUntil(tester, () => dialog.evaluate().isEmpty);
      await _drainWrites(tester, host);
      await tester.pumpAndSettle();

      aiKey.currentState!.openHistorySheet();
      await _pumpUntil(
        tester,
        () => find.text('重命名后会话').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      expect(find.text('旧标题会话'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await _drainWrites(tester, host);
      await tester.runAsync(() async {
        host.dispose();
        library.dispose();
        await root.delete(recursive: true);
      });
    },
  );
}
