import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:recording/ai/agent_tools.dart';
import 'package:recording/ai/ai_preferences.dart';
import 'package:recording/ai/deepseek_client.dart';
import 'package:recording/ai/phone_agent_bridge.dart';
import 'package:recording/ai/sse.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/focus/focus_controller.dart';
import 'package:recording/l10n/ui_translations.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/ui/ai_writing_settings_page.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/developer_settings_page.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _StaticSecrets extends SecretStore {
  _StaticSecrets(this.value);
  final String? value;
  @override
  Future<String?> read() async => value;
}

class _MemSettings extends AppSettings {
  _MemSettings(String path) : super(vaultPath: path, language: 'zh');
  @override
  Future<void> save() async {}
}

class _FakeChatClient extends DeepSeekClient {
  _FakeChatClient({required this.deltas});
  final List<ChatDelta> deltas;
  final List<String> capturedSystemPrompts = <String>[];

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
    if (systemPrompt != null) {
      capturedSystemPrompts.add(systemPrompt);
    }
    for (final delta in deltas) {
      onDelta(delta);
    }
  }
}

Directory _appRoot() {
  final cwd = Directory.current;
  if (File(p.join(cwd.path, 'pubspec.yaml')).existsSync()) return cwd;
  return Directory(p.join(cwd.path, 'app'));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PureNote audio/voice-call permanent removal & endpoint invariants', () {
    test('resolveDeepSeekEndpoint normalizes chat completion URLs cleanly', () {
      expect(
        resolveDeepSeekEndpoint('https://api.deepseek.com', '/v1/chat/completions').toString(),
        'https://api.deepseek.com/v1/chat/completions',
      );
      expect(
        resolveDeepSeekEndpoint('https://api.deepseek.com/', '/v1/chat/completions').toString(),
        'https://api.deepseek.com/v1/chat/completions',
      );
      expect(
        resolveDeepSeekEndpoint('https://api.deepseek.com/v1', '/v1/chat/completions').toString(),
        'https://api.deepseek.com/v1/chat/completions',
      );
      expect(
        resolveDeepSeekEndpoint('https://relay.example.com/openai/v1/', '/v1/chat/completions').toString(),
        'https://relay.example.com/openai/v1/chat/completions',
      );
      expect(
        resolveDeepSeekEndpoint('https://relay.example.com/custom', '/v1/chat/completions').toString(),
        'https://relay.example.com/custom/v1/chat/completions',
      );
    });

    test('deleted voice-call and TTS source files do not exist in app/lib/ai', () {
      final aiDir = p.join(_appRoot().path, 'lib', 'ai');
      expect(File(p.join(aiDir, 'voice_call_controller.dart')).existsSync(), isFalse);
      expect(File(p.join(aiDir, 'deepseek_tts_client.dart')).existsSync(), isFalse);
      expect(File(p.join(aiDir, 'system_tts_service.dart')).existsSync(), isFalse);
      expect(File(p.join(aiDir, 'tts_text_pipeline.dart')).existsSync(), isFalse);
      expect(File(p.join(aiDir, 'deepseek_client.dart')).existsSync(), isTrue);
      expect(File(p.join(aiDir, 'agent_tools.dart')).existsSync(), isTrue);
    });

    test('ui_translations maps contain zero recording, transcription, SenseVoice or voice-call keys', () {
      final banned = RegExp(r'录音|转写|转文字|麦克风|语音对话|SenseVoice|sherpa', caseSensitive: false);
      final zhHits = chineseToEnglish.entries
          .where((e) => banned.hasMatch(e.key) || banned.hasMatch(e.value))
          .toList();
      final enHits = englishToChinese.entries
          .where((e) => banned.hasMatch(e.key) || banned.hasMatch(e.value))
          .toList();
      expect(zhHits, isEmpty);
      expect(enHits, isEmpty);
      expect(chineseToEnglish['导出 Word'], 'Export Word');
      expect(englishToChinese['Export Word'], '导出 Word');
      expect(chineseToEnglish['最近'], 'Recent');
      expect(englishToChinese['Recent'], '最近');
    });

    test('buildSystemPrompt never injects recording or voice-call instructions across all styles', () {
      for (final style in aiStyles.keys) {
        final prompt = buildSystemPrompt(style: style);
        expect(prompt, contains('PureNote'));
        expect(prompt, isNot(contains('录音')));
        expect(prompt, isNot(contains('语音通话')));
        expect(prompt, isNot(contains('Voice Call')));
      }
      final customPrompt = buildSystemPrompt(style: 'balanced', custom: '优先使用要点列表');
      expect(customPrompt, contains('优先使用要点列表'));
      expect(customPrompt, isNot(contains('录音')));
    });

    test('agentToolDefinitions omits all recordings_* schemas on desktop and Android', () {
      final desktop = agentToolDefinitions(phone: false)
          .map((e) => (e['function'] as Map)['name'] as String)
          .toList();
      final android = agentToolDefinitions(phone: true)
          .map((e) => (e['function'] as Map)['name'] as String)
          .toList();
      expect(desktop.where((n) => n.startsWith('recordings')), isEmpty);
      expect(android.where((n) => n.startsWith('recordings')), isEmpty);
      expect(desktop, containsAll(['notes_search', 'notes_read', 'notes_create', 'books_create']));
      expect(desktop, containsAll(['calendar_list_events', 'calendar_create_event', 'focus_status']));
      expect(android, containsAll(['phone_set_alarm', 'phone_set_timer', 'phone_send_sms', 'phone_call']));
      expect(desktop, isNot(contains('phone_call')));
    });

    test('agentSystemPrompt excludes recording directives in both desktop and phone modes', () {
      final now = DateTime(2026, 12, 4, 22, 0);
      final desk = agentSystemPrompt(now, phone: false);
      final mob = agentSystemPrompt(now, phone: true);
      expect(desk, contains('PureNote'));
      expect(desk, isNot(contains('查录音')));
      expect(desk, isNot(contains('录音')));
      expect(mob, contains('PureNote'));
      expect(mob, isNot(contains('查录音')));
      expect(mob, isNot(contains('录音')));
    });

    test('AgentConfirmKind contains no recordingSummary entry', () {
      final names = AgentConfirmKind.values.map((e) => e.name).toList();
      expect(names, isNot(contains('recordingSummary')));
      expect(names, contains('noteReplace'));
      expect(names, contains('noteTrash'));
      expect(names, contains('calendarUpdate'));
      expect(names, contains('calendarDelete'));
      expect(names, contains('sms'));
      expect(names, contains('call'));
    });

    test('AgentToolExecutor rejects legacy recording tool invocations cleanly', () async {
      final temp = await Directory.systemTemp.createTemp('pn-agent-no-rec-');
      addTearDown(() => temp.delete(recursive: true));
      final repo = VaultRepository(DirectoryVaultFs(temp));
      await repo.init();
      final lib = LibraryController(repo);
      final focus = FocusController(() => repo.fs);
      addTearDown(() {
        focus.dispose();
        lib.dispose();
      });
      final exec = AgentToolExecutor(
        library: lib,
        focus: () => focus,
        phone: PhoneAgentBridge(forceAndroidChannel: false),
        confirm: (_) async => const AgentConfirmDecision.rejected(),
      );
      for (final tool in ['recordings_list', 'recordings_read', 'recordings_save_summary']) {
        final res = await exec.run(AiToolCall(id: 'c-$tool', name: tool, arguments: '{}'));
        expect(res.status, 'error');
        expect(res.tool, tool);
      }
    });

    test('AppSettings preserves legacy voice/recording JSON keys transparently via _original without emitting them on fresh configs', () {
      final fresh = AppSettings();
      final freshJson = jsonDecode(jsonEncode(fresh.toJson())) as Map<String, dynamic>;
      expect(freshJson.containsKey('recordingPrompt'), isFalse);
      expect(freshJson.containsKey('aiVoiceCallEnabled'), isFalse);
      expect(freshJson.containsKey('aiVoiceEngine'), isFalse);
      expect(freshJson.containsKey('aiVoiceId'), isFalse);
      expect(freshJson.containsKey('aiVoiceAudioRoute'), isFalse);

      final legacy = AppSettings.fromJson({
        'language': 'zh',
        'recordingPrompt': 'legacy-template',
        'aiVoiceCallEnabled': true,
        'aiVoiceEngine': 'system',
        'aiVoiceId': 'tide',
        'aiVoiceAudioRoute': 'headset',
      });
      final out = jsonDecode(jsonEncode(legacy.toJson())) as Map<String, dynamic>;
      expect(out['recordingPrompt'], 'legacy-template');
      expect(out['aiVoiceCallEnabled'], isTrue);
      expect(out['aiVoiceEngine'], 'system');
      expect(out['aiVoiceId'], 'tide');
      expect(out['aiVoiceAudioRoute'], 'headset');
    });

    test('app/lib contains zero imports of record, audioplayers, or sherpa_onnx packages', () {
      final libDir = Directory(p.join(_appRoot().path, 'lib'));
      final dartFiles = libDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList();
      expect(dartFiles, isNotEmpty);
      final forbiddenImport = RegExp(
        r"""import\s+['"]package:(?:record|audioplayers|sherpa_onnx)/""",
      );
      final offenders = <String>[];
      for (final f in dartFiles) {
        if (forbiddenImport.hasMatch(f.readAsStringSync())) {
          offenders.add(f.path);
        }
      }
      expect(offenders, isEmpty);
      expect(dartFiles.any((f) => f.path.endsWith('home_page.dart')), isTrue);
      expect(dartFiles.any((f) => f.path.endsWith('pdf_reader_page.dart')), isTrue);
      expect(dartFiles.any((f) => f.path.endsWith('scan_page.dart')), isTrue);
    });
  });

  group('PureNote UI & Icon Integrity Regression (PN-BUG-001 + Zero Recording/Voice UI)', () {
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late _MemSettings settings;
    late VaultServer server;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pn-voice-removal-ui-');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, (call) async => root.path);
      repo = VaultRepository(DirectoryVaultFs(root));
      await repo.init();
      await repo.createNotebook('English');
      await repo.createNote('English', title: '阅读摘录');
      library = LibraryController(repo);
      await library.refresh();
      settings = _MemSettings(root.path);
      server = VaultServer(repo.fs);
      host = AppHost(
        library: library,
        settings: settings,
        server: server,
        secrets: _StaticSecrets('sk-test-ui-key'),
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        onSettingsChanged: () async {},
      );
    });

    tearDown(() async {
      host.dispose();
      server.stop();
      library.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, null);
      for (var i = 0; i < 6; i++) {
        if (!root.existsSync()) return;
        try {
          await root.delete(recursive: true);
          return;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 60));
        }
      }
    });

    Widget buildApp(Widget home) {
      return MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: recordingTheme(Brightness.light, glassEffects: 'reduced'),
        home: home,
      );
    }

    testWidgets('Home AppShell renders search, AI, settings, book list chevrons and FAB using valid MaterialIcons', (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(buildApp(AppShell(library: library, host: host)));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('top-search-btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('nav-assistant')), findsOneWidget);
      expect(find.byKey(const ValueKey('top-settings-btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('home-fab-add')), findsOneWidget);
      expect(find.text('English'), findsOneWidget);

      final icons = tester.widgetList<Icon>(find.byType(Icon)).toList();
      expect(icons.length, greaterThanOrEqualTo(4));
      for (final icon in icons) {
        expect(icon.icon?.fontFamily, 'MaterialIcons');
        expect(icon.icon?.codePoint, greaterThan(0));
      }
      expect(find.textContaining('录音'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('SettingsPage renders 4 sections cleanly with valid MaterialIcons and zero recording/voice strings', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(buildApp(SettingsPage(host: host)));
      await tester.pumpAndSettle();

      expect(find.text('自定义网盘同步'), findsOneWidget);
      expect(find.text('AI'), findsOneWidget);
      expect(find.textContaining('录音'), findsNothing);
      expect(find.textContaining('语音对话'), findsNothing);
      expect(find.textContaining('播报音色'), findsNothing);

      final icons = tester.widgetList<Icon>(find.byType(Icon)).toList();
      expect(icons, isNotEmpty);
      for (final icon in icons) {
        expect(icon.icon?.fontFamily, 'MaterialIcons');
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('DeveloperSettingsPage omits recording descriptions in sync and about sections', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(buildApp(DeveloperSettingsPage(host: host)));
      await tester.pumpAndSettle();

      expect(find.text('开发者选项与说明'), findsOneWidget);
      expect(find.textContaining('录音'), findsNothing);
      expect(find.textContaining('转写'), findsNothing);
      expect(find.textContaining('SenseVoice'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('AiWritingSettingsPage renders cleanly with zero recording prompt controls', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(buildApp(AiWritingSettingsPage(host: host)));
      await tester.pumpAndSettle();

      expect(find.text('回答风格与提示词'), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-custom-prompt')), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-recording-prompt')), findsNothing);
      expect(find.textContaining('录音'), findsNothing);
      expect(find.textContaining('转写'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'AiPanel omits all voice call controls and does not inject voice call prompt',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(360, 780);
        await tester.binding.setSurfaceSize(const Size(360, 780));
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });

        final chatClient = _FakeChatClient(
          deltas: const [
            ChatDelta(reasoning: '内部思考'),
            ChatDelta(content: '你好，这是普通文本回复。'),
            ChatDelta(done: true),
          ],
        );

        Future<void> pumpUntil(bool Function() ready, String what) async {
          for (var i = 0; i < 120; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump(const Duration(milliseconds: 10));
            if (ready()) return;
          }
          fail('Timed out waiting for $what');
        }

        await tester.pumpWidget(
          buildApp(
            Scaffold(
              body: AiPanel(
                host: host,
                onClose: () {},
                clientFactory: () => chatClient,
              ),
            ),
          ),
        );
        final scopeFinder = find.byKey(const ValueKey('chat-scope-picker'));
        await pumpUntil(
          () =>
              scopeFinder.evaluate().isNotEmpty &&
              tester.widget<TextButton>(scopeFinder).onPressed != null,
          'AiPanel chat ready',
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('ai-voice-call-toggle')), findsNothing);
        expect(find.byKey(const ValueKey('ai-voice-call-bar')), findsNothing);
        expect(find.byKey(const ValueKey('ai-voice-wave')), findsNothing);
        expect(find.textContaining('录音'), findsNothing);

        await tester.enterText(find.byType(TextField).last, '讲一下今天的重点');
        await tester.pump();
        await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
        await pumpUntil(
          () => find.textContaining('你好，这是普通文本回复。').evaluate().isNotEmpty,
          'chat reply rendered',
        );
        await tester.pumpAndSettle();

        expect(chatClient.capturedSystemPrompts, isNotEmpty);
        expect(
          chatClient.capturedSystemPrompts.last,
          isNot(contains('语音通话模式')),
        );
        expect(
          chatClient.capturedSystemPrompts.last,
          isNot(contains('查录音')),
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
