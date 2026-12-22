import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/ai/deepseek_client.dart';
import 'package:recording/ai/phone_agent_bridge.dart';
import 'package:recording/ai/sse.dart';
import 'package:recording/calendar/calendar_store.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/projects/chat_store.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _Settings extends AppSettings {
  _Settings(String path) : super(vaultPath: path);
  @override
  Future<void> save() async {}
}

class _Secrets extends SecretStore {
  @override
  Future<String?> read() async => 'local-test-only';
}

/// Scripted model: each request returns the next list of deltas.
class _ToolClient extends DeepSeekClient {
  _ToolClient(this.script);
  final List<List<ChatDelta>> script;
  final requests = <List<AiMessage>>[];
  final toolsOffered = <bool>[];
  final prompts = <String>[];

  @override
  Future<void> streamWithTools({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiMessage> messages,
    required void Function(ChatDelta delta) onDelta,
    List<Map<String, dynamic>>? tools,
    String? systemPrompt,
    AiCancelToken? cancelToken,
  }) async {
    requests.add(List.of(messages));
    toolsOffered.add(tools != null && tools.isNotEmpty);
    prompts.add(systemPrompt ?? '');
    final round = requests.length - 1;
    for (final delta in round < script.length ? script[round] : const <ChatDelta>[]) {
      onDelta(delta);
    }
    onDelta(const ChatDelta(done: true));
  }
}

ChatDelta _call(String id, String name, Map<String, dynamic> args) => ChatDelta(
  toolCalls: [
    ToolCallDelta(index: 0, id: id, name: name, argumentsDelta: jsonEncode(args)),
  ],
  finishReason: 'tool_calls',
);

Finder _has(String text) => find.textContaining(text, findRichText: true);

void main() {
  late Directory root;
  late VaultRepository repo;
  late LibraryController library;
  late VaultServer server;
  late AppHost host;
  final nativeCalls = <MethodCall>[];

  setUp(() async {
    root = await Directory.systemTemp.createTemp('recording-agent-ui-');
    repo = VaultRepository(DirectoryVaultFs(root));
    library = LibraryController(repo);
    server = VaultServer(repo.fs);
    host = AppHost(
      library: library,
      settings: _Settings(root.path),
      server: server,
      secrets: _Secrets(),
      openAi: () {},
      themeMode: ThemeMode.light,
      setThemeMode: (_) {},
      onSettingsChanged: () async {},
    );
    nativeCalls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PhoneAgentBridge.channel, (call) async {
          nativeCalls.add(call);
          if (call.method == 'makeCall') return {'mode': 'direct', 'called': true};
          return null;
        });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PhoneAgentBridge.channel, null);
    host.dispose();
    server.stop();
    library.dispose();
    for (var i = 0; i < 5 && root.existsSync(); i++) {
      try {
        await root.delete(recursive: true);
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 60));
      }
    }
  });

  Future<void> pumpUntil(WidgetTester tester, bool Function() done, String what) async {
    for (var i = 0; i < 150; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
      if (done()) return;
    }
    fail('Timed out waiting for $what: '
        '${tester.widgetList<Text>(find.byType(Text)).map((w) => w.data).join(' | ')}');
  }

  Future<void> open(WidgetTester tester, _ToolClient client) async {
    tester.view.physicalSize = const Size(420, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AiPanel(
            host: host,
            onClose: () {},
            clientFactory: () => client,
            clock: () => DateTime(2026, 11, 17, 9, 30),
            phoneBridge: PhoneAgentBridge(forceAndroidChannel: true),
          ),
        ),
      ),
    );
    final scope = find.byKey(const ValueKey('chat-scope-picker'));
    await pumpUntil(
      tester,
      () => scope.evaluate().isNotEmpty &&
          tester.widget<TextButton>(scope).onPressed != null,
      'chat ready',
    );
  }

  Future<void> send(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField).last, text);
    await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
    await tester.pump();
  }

  Future<List<Map<String, dynamic>>> savedMessages(WidgetTester tester) async {
    var drained = false;
    host.chatWriteQueue.then(
      (_) => drained = true,
      onError: (Object _) => drained = true,
    );
    await pumpUntil(tester, () => drained, 'chat writes');
    final chats = await tester.runAsync(
      () => loadScopedChats(repo, const LegacyChatScope()),
    );
    final all = <Map<String, dynamic>>[];
    for (final chat in chats ?? const <Map<String, dynamic>>[]) {
      for (final m in (chat['messages'] as List? ?? const [])) {
        all.add(Map<String, dynamic>.from(m as Map));
      }
    }
    return all;
  }

  testWidgets('model tool call creates a calendar event and shows a result card', (
    tester,
  ) async {
    final client = _ToolClient([
      [
        _call('c1', 'calendar_create_event', {
          'title': '组会',
          'date': '2026-11-18',
          'start_time': '15:00',
        }),
      ],
      [const ChatDelta(content: '已添加明天 15:00 的组会。')],
    ]);
    await open(tester, client);
    await send(tester, '明天下午三点组会');
    await pumpUntil(
      tester,
      () => _has('已添加明天 15:00 的组会。').evaluate().isNotEmpty,
      'final answer',
    );
    expect(client.requests.length, 2);
    expect(client.toolsOffered.first, isTrue);
    expect(client.prompts.first, contains('可执行操作'));
    expect(client.prompts.first, contains('2026-11-17'));
    final toolMessage = client.requests.last.last;
    expect(toolMessage.role, 'tool');
    expect(toolMessage.toolCallId, 'c1');
    expect(jsonDecode(toolMessage.content)['ok'], isTrue);
    expect(client.requests.last[client.requests.last.length - 2].toolCalls, isNotEmpty);

    final events = await tester.runAsync(() => CalendarStore(repo.fs).load());
    expect(events!.events.single.title, '组会');
    expect(events.events.single.startMinute, 900);
    expect(find.byKey(const ValueKey('agent-action-card')), findsOneWidget);
    expect(_has('已添加日程'), findsOneWidget);

    final saved = await savedMessages(tester);
    final assistant = saved.lastWhere((m) => m['role'] == 'assistant');
    expect((assistant['agentActions'] as List).single['status'], 'done');
    expect(assistant['content'], '已添加明天 15:00 的组会。');
  });

  testWidgets('phone call waits for the in-chat confirmation card', (tester) async {
    final client = _ToolClient([
      [_call('c1', 'phone_call', {'recipient': '13800000001'})],
      [const ChatDelta(content: '正在为你拨打。')],
      [_call('c2', 'phone_call', {'recipient': '13800000001'})],
      [const ChatDelta(content: '好的，已取消。')],
    ]);
    await open(tester, client);
    await send(tester, '打给 13800000001');
    final card = find.byKey(const ValueKey('agent-confirm-card'));
    await pumpUntil(tester, () => card.evaluate().isNotEmpty, 'confirmation card');
    expect(nativeCalls.where((c) => c.method == 'makeCall'), isEmpty,
        reason: 'nothing is dialed before the user confirms');
    expect(_has('13800000001'), findsWidgets);
    await tester.ensureVisible(find.byKey(const ValueKey('agent-confirm-approve')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('agent-confirm-approve')));
    await pumpUntil(
      tester,
      () => _has('正在为你拨打。').evaluate().isNotEmpty,
      'answer after approval',
    );
    expect(card, findsNothing);
    final dial = nativeCalls.singleWhere((c) => c.method == 'makeCall');
    expect(dial.arguments['phone'], '13800000001');

    final scope = find.byKey(const ValueKey('chat-scope-picker'));
    await pumpUntil(
      tester,
      () => scope.evaluate().isNotEmpty &&
          tester.widget<TextButton>(scope).onPressed != null,
      'idle after first reply',
    );
    await send(tester, '再打一次');
    await pumpUntil(tester, () => card.evaluate().isNotEmpty, 'second card');
    await tester.ensureVisible(find.byKey(const ValueKey('agent-confirm-cancel')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('agent-confirm-cancel')));
    await pumpUntil(
      tester,
      () => client.requests.length == 4 &&
          tester.widget<TextButton>(scope).onPressed != null,
      'answer after cancel (requests=${client.requests.length})',
    );
    expect(card, findsNothing);
    expect(nativeCalls.where((c) => c.method == 'makeCall').length, 1);
    expect(jsonDecode(client.requests.last.last.content)['cancelled'], isTrue);
  });

  testWidgets('disabling AI actions sends no tools', (tester) async {
    host.settings.aiAgentTools = false;
    final client = _ToolClient([
      [const ChatDelta(content: '普通回答')],
    ]);
    await open(tester, client);
    await send(tester, '你好');
    await pumpUntil(
      tester,
      () => _has('普通回答').evaluate().isNotEmpty,
      'plain answer',
    );
    expect(client.toolsOffered.single, isFalse);
    expect(client.prompts.single, isNot(contains('可执行操作')));
  });
}
