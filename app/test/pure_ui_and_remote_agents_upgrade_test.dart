import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/ai/agents/agent_account_manager.dart';
import 'package:recording/ai/agents/agent_models.dart';
import 'package:recording/ai/agents/cli_agent_adapter.dart';
import 'package:recording/ai/agents/cli_stream_parsers.dart';
import 'package:recording/ai/agents/desktop_agent_bridge_server.dart';
import 'package:recording/ai/agents/remote_agent_bridge_client.dart';
import 'package:recording/ai/anthropic_client.dart';
import 'package:recording/ai/deepseek_client.dart';
import 'package:recording/ai/local_llm/llm_model_registry.dart';
import 'package:recording/cloud/purenote_mirror_service.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/sync/tsnet_ffi.dart';
import 'package:recording/sync/tsnet_models.dart';
import 'package:recording/sync/tsnet_service.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/theme/glass_surface.dart';
import 'package:recording/ui/ai_brand_icon.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/ui/remote_agents_settings_page.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _MemSettings extends AppSettings {
  _MemSettings(String path) : super(vaultPath: path, language: 'zh');

  int saveCount = 0;

  @override
  Future<void> save() async {
    saveCount++;
  }
}

class _SlotMemSecrets extends SecretStore {
  final Map<String, String> _slots = {};

  @override
  Future<String?> read() async => _slots[SecretStore.deepseekSlot];

  @override
  Future<void> write(String? value) =>
      writeSlot(SecretStore.deepseekSlot, value);

  @override
  Future<String?> readGeminiKey() async => _slots[SecretStore.geminiSlot];

  @override
  Future<void> writeGeminiKey(String? value) =>
      writeSlot(SecretStore.geminiSlot, value);

  @override
  Future<String?> readOpenAiKey() async => _slots[SecretStore.openaiSlot];

  @override
  Future<void> writeOpenAiKey(String? value) =>
      writeSlot(SecretStore.openaiSlot, value);

  @override
  Future<String?> readClaudeKey() async => _slots[SecretStore.claudeSlot];

  @override
  Future<void> writeClaudeKey(String? value) =>
      writeSlot(SecretStore.claudeSlot, value);

  @override
  Future<String?> readSlot(String slot) async => _slots[slot];

  @override
  Future<void> writeSlot(String slot, String? value) async {
    final clean = value?.trim() ?? '';
    if (clean.isEmpty) {
      _slots.remove(slot);
    } else {
      _slots[slot] = clean;
    }
  }
}

class _FastLibrary extends LibraryController {
  _FastLibrary(super.repo) {
    loading = false;
  }

  @override
  Future<void> refresh() async {
    notifyListeners();
  }
}

class _NullIoSink implements IOSink {
  @override
  Encoding encoding = utf8;

  @override
  void add(List<int> data) {}

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.drain<void>();

  @override
  Future<void> close() async {}

  @override
  Future<void> get done => Future<void>.value();

  @override
  Future<void> flush() async {}

  @override
  void write(Object? object) {}

  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) {}

  @override
  void writeCharCode(int charCode) {}

  @override
  void writeln([Object? object = '']) {}
}

class _FakeRunningProcess implements CliRunningProcess {
  _FakeRunningProcess({
    required List<String> stdoutLines,
    List<String> stderrLines = const [],
    int exitCode = 0,
  }) : _stdoutController = StreamController<List<int>>(),
       _stderrController = StreamController<List<int>>(),
       _exitCompleter = Completer<int>() {
    Future<void>.microtask(() async {
      for (final line in stdoutLines) {
        if (!_stdoutController.isClosed) {
          _stdoutController.add(utf8.encode('$line\n'));
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      for (final line in stderrLines) {
        if (!_stderrController.isClosed) {
          _stderrController.add(utf8.encode('$line\n'));
        }
      }
      if (!_stdoutController.isClosed) await _stdoutController.close();
      if (!_stderrController.isClosed) await _stderrController.close();
      if (!_exitCompleter.isCompleted) _exitCompleter.complete(exitCode);
    });
  }

  final StreamController<List<int>> _stdoutController;
  final StreamController<List<int>> _stderrController;
  final Completer<int> _exitCompleter;
  bool killed = false;

  @override
  int get pid => 12345;

  @override
  IOSink get stdin => _NullIoSink();

  @override
  Stream<List<int>> get stdout => _stdoutController.stream;

  @override
  Stream<List<int>> get stderr => _stderrController.stream;

  @override
  Future<int> get exitCode => _exitCompleter.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    if (!_stdoutController.isClosed) unawaited(_stdoutController.close());
    if (!_stderrController.isClosed) unawaited(_stderrController.close());
    if (!_exitCompleter.isCompleted) _exitCompleter.complete(-1);
    return true;
  }
}

class _FakeCliRunner implements CliProcessRunner {
  final List<({String executable, List<String> args, Map<String, String>? env})>
  invocations = [];

  @override
  Future<String?> resolveExecutable(AgentEngineKind engine) async =>
      switch (engine) {
        AgentEngineKind.agy => '/fake/bin/agy',
        AgentEngineKind.codex => '/fake/bin/codex',
        _ => null,
      };

  @override
  Future<ProcessResult> run(
    String executable,
    List<String> args, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    invocations.add((executable: executable, args: args, env: environment));
    if (executable.endsWith('agy')) {
      if (args.contains('login') && args.contains('--status')) {
        final home = environment?['USERPROFILE'] ?? 'default';
        if (home.contains('work')) {
          return ProcessResult(1, 0, 'Signed in as work@example.com\n', '');
        }
        return ProcessResult(1, 0, 'Signed in as main@example.com\n', '');
      }
      if (args.contains('models')) {
        return ProcessResult(
          1,
          0,
          '''
gemini-4-neon-high       Gemini Neon (High)
gemini-4-neon-low        Gemini Neon (Low)
claude-opus-5-5-high     Claude Opus 5.5 (High)
claude-opus-5-5-medium   Claude Opus 5.5 (Medium)
claude-sonnet-5-5-low    Claude Sonnet 5.5 (Low)
''',
          '',
        );
      }
      if (args.contains('usage')) {
        return ProcessResult(
          1,
          0,
          'Model\tWindow\tRemaining\tResets\nGemini Models\tFive Hour\t92%\t2026-12-25T15:00:00Z\n',
          '',
        );
      }
    }
    if (executable.endsWith('codex')) {
      if (args.contains('login') && args.contains('status')) {
        return ProcessResult(1, 0, 'Logged in using ChatGPT\n', '');
      }
    }
    return ProcessResult(1, 0, '', '');
  }

  @override
  Future<CliRunningProcess> start(
    String executable,
    List<String> args, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    invocations.add((executable: executable, args: args, env: environment));
    if (executable.endsWith('agy')) {
      return _FakeRunningProcess(
        stdoutLines: [
          jsonEncode({
            'event': 'step_update',
            'step_update': {
              'step_type': 'thought',
              'text_delta': '先确认权限并读取内容',
            },
          }),
          jsonEncode({
            'event': 'step_update',
            'step_update': {
              'step_type': 'agent_response',
              'text_delta': '来自电脑 AGY 的流式回复',
            },
          }),
          jsonEncode({
            'event': 'result',
            'result': {
              'status': 'SUCCESS',
              'response': '来自电脑 AGY 的流式回复',
            },
          }),
        ],
      );
    }
    return _FakeRunningProcess(
      stdoutLines: [
        jsonEncode({
          'type': 'item.completed',
          'item': {
            'type': 'agent_message',
            'text': '来自电脑 Codex 的流式回复',
          },
        }),
        jsonEncode({'type': 'turn.completed'}),
      ],
    );
  }
}

class _FakeTsnetBackend implements TsnetBridgeBackend {
  _FakeTsnetBackend(this.nodeStatus);

  TsnetNodeStatus nodeStatus;

  @override
  bool get isNativeAvailable => true;

  @override
  String get loadError => '';

  @override
  Map<String, dynamic> getVersion() => {'ok': true, 'version': 'test'};

  @override
  Map<String, dynamic> startNode({
    required String stateDir,
    required String hostname,
    String authKey = '',
  }) => {'ok': true};

  @override
  Map<String, dynamic> stopNode() => {'ok': true};

  @override
  TsnetNodeStatus getNodeStatus() => nodeStatus;

  @override
  Map<String, dynamic> startForwardServer({
    required int tsPort,
    required String localTargetAddr,
  }) => {'ok': true};

  @override
  Map<String, dynamic> stopForwardServer(int tsPort) => {'ok': true};

  @override
  Map<String, dynamic> startLocalProxy(String remoteTailscaleAddr) => {
    'ok': true,
    'localAddr': remoteTailscaleAddr,
  };

  @override
  Map<String, dynamic> stopLocalProxy(int localPort) => {'ok': true};

  @override
  TsnetDialProbe dialCheck(
    String remoteTailscaleAddr, {
    int timeoutMs = 5000,
  }) => const TsnetDialProbe(reachable: true, rttMs: 1);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');

  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          pathChannel,
          (call) async => Directory.systemTemp.path,
        );
  });

  group('1) Brand vector icons & AGY/Codex model parsers', () {
    test('OpenAI/GPT and Claude brand vectors have valid 24x24 geometry & AGY maps Claude models to Claude icon', () {
      for (final brand in [AiBrand.openai, AiBrand.claude, AiBrand.gemini]) {
        final bounds = OfficialAiBrandPaths.pathFor(brand).getBounds();
        expect(bounds.isEmpty, isFalse, reason: '${brand.name} bounds=$bounds');
        expect(bounds.width, greaterThan(18.0), reason: '${brand.name} bounds=$bounds');
        expect(bounds.height, greaterThan(16.0), reason: '${brand.name} bounds=$bounds');
        expect(bounds.left, greaterThanOrEqualTo(-0.5), reason: '${brand.name} bounds=$bounds');
        expect(bounds.top, greaterThanOrEqualTo(-0.5), reason: '${brand.name} bounds=$bounds');
        expect(bounds.right, lessThanOrEqualTo(24.5), reason: '${brand.name} bounds=$bounds');
        expect(bounds.bottom, lessThanOrEqualTo(24.5), reason: '${brand.name} bounds=$bounds');
      }

      final agyModels = CliModelDiscoveryParser.parseAgyModelsOutput('''
gemini-4-neon-low        Gemini Neon (Low)
gemini-4-neon-high       Gemini Neon (High)
gemini-4-neon-xhigh      Gemini Neon (XHigh)
claude-opus-5-5-medium   Claude Opus 5.5 (Medium)
claude-opus-5-5-high     Claude Opus 5.5 (High)
claude-sonnet-5-5-low    Claude Sonnet 5.5 (Low)
''');
      expect(agyModels.length, 3);

      final neon = agyModels.firstWhere((m) => m.slug.contains('neon'));
      expect(neon.effectiveBrand(AgentEngineKind.agy), AiBrand.gemini);
      expect(neon.supportedThinkingLevels, [
        AiThinkingLevel.low,
        AiThinkingLevel.high,
        AiThinkingLevel.xhigh,
      ]);
      expect(neon.resolveCliModelArg(AiThinkingLevel.xhigh), 'gemini-4-neon-xhigh');

      final claudeOpus = agyModels.firstWhere((m) => m.slug.contains('opus'));
      expect(claudeOpus.effectiveBrand(AgentEngineKind.agy), AiBrand.claude);
      expect(claudeOpus.supportedThinkingLevels, [
        AiThinkingLevel.medium,
        AiThinkingLevel.high,
      ]);
      expect(
        claudeOpus.resolveCliModelArg(AiThinkingLevel.high),
        'claude-opus-5-5-high',
      );

      final claudeSonnet = agyModels.firstWhere((m) => m.slug.contains('sonnet'));
      expect(claudeSonnet.effectiveBrand(AgentEngineKind.agy), AiBrand.claude);

      final quotas = CliModelDiscoveryParser.parseAgyUsageOutput(
        'Model\tWindow\tRemaining\tResets\nGemini Models\tFive Hour\t85%\t2026-12-25T15:00:00Z\n',
      );
      expect(quotas, hasLength(1));
      expect(quotas.single.remainingPercent, 85);

      final codexModels = CliModelDiscoveryParser.parseCodexModelsCache(
        jsonEncode({
          'models': [
            {
              'slug': 'gpt-6.3-astra',
              'display_name': 'GPT-6.3 Astra',
              'supported_reasoning_levels': [
                {'effort': 'low'},
                {'effort': 'high'},
                {'effort': 'ultra'},
              ],
              'default_reasoning_level': 'high',
            },
          ],
        }),
      );
      expect(codexModels, hasLength(1));
      expect(codexModels.single.effectiveBrand(AgentEngineKind.codex), AiBrand.openai);
      expect(codexModels.single.supportedThinkingLevels, contains(AiThinkingLevel.ultra));
    });

    test('extractRemoteOAuthUrl skips localhost callback and error lines', () {
      expect(
        AgentAccountManager.extractRemoteOAuthUrl(
          'Listening on http://localhost:1455. Open https://auth.openai.com/authorize?code=123',
        ),
        'https://auth.openai.com/authorize?code=123',
      );
      expect(
        AgentAccountManager.extractRemoteOAuthUrl('http://localhost:1455.'),
        isNull,
      );
      expect(
        AgentAccountManager.extractRemoteOAuthUrl(
          'error sending request for url (https://auth.openai.com/oauth/token)',
        ),
        isNull,
      );
    });
  });

  group('2) Multi-account isolation, read-only guard, and real TCP loopback bridge + Anthropic SSE', () {
    test('isolates multiple AGY & Codex accounts, enforces desktop read-only guard over real HTTP SSE bridge, and supports Tailnet peer allowlist', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      final appDir = await Directory.systemTemp.createTemp('pn-agents-bridge-');
      addTearDown(() async {
        if (appDir.existsSync()) await appDir.delete(recursive: true);
      });

      final runner = _FakeCliRunner();
      final secrets = _SlotMemSecrets();
      var allowWrite = false;
      final tsBackend = _FakeTsnetBackend(
        const TsnetNodeStatus(
          nativeAvailable: true,
          running: true,
          backendState: 'Running',
          hostname: 'PureNote-Desktop',
          tailscaleIps: ['100.64.0.10'],
          peers: [
            TsnetPeer(
              id: 'peer_mobile_1',
              hostname: 'PureNote-Mobile',
              dnsName: 'purenote-mobile.tail.ts.net',
              tailscaleIps: ['100.64.0.22'],
              online: true,
              os: 'android',
              isPureRead: false,
              isRecording: true,
            ),
          ],
        ),
      );
      final tsnet = TsnetService(backend: tsBackend);

      final manager = AgentAccountManager(
        appDataDirProvider: () async => appDir,
        secrets: secrets,
        runner: runner,
        tsnet: tsnet,
        allowWriteFilesProvider: () => allowWrite,
        isDesktopOverride: true,
      );
      addTearDown(manager.dispose);

      await manager.initialize(probeLocalClis: true, startSilentBridge: false);
      final workAcc = await manager.addIsolatedAccount(
        engine: AgentEngineKind.agy,
        alias: '工作 AGY',
      );
      expect(workAcc.useSystemHome, isFalse);
      expect(workAcc.homeDir.contains('agy'), isTrue);
      final workEnv = await CliAgentAdapter.buildAccountEnvironment(workAcc);
      expect(workEnv['USERPROFILE'], workAcc.homeDir);
      expect(workEnv['HOME'], workAcc.homeDir);

      final codex2 = await manager.addIsolatedAccount(
        engine: AgentEngineKind.codex,
        alias: '备用 Codex',
      );
      final codexEnv = await CliAgentAdapter.buildAccountEnvironment(codex2);
      expect(codexEnv['CODEX_HOME'], codex2.homeDir);

      await manager.refreshAllLocalAccounts();
      expect(manager.readyAccountsFor(AgentEngineKind.agy).length, 2);
      expect(manager.readyAccountsFor(AgentEngineKind.codex).length, 2);

      // Start real loopback bridge server on random port.
      final token = await manager.ensureBridgeServerToken();
      final server = DesktopAgentBridgeServer(
        accountManager: manager,
        isEnabledProvider: () => true,
        allowWriteFilesProvider: () => allowWrite,
        preferredPort: 0,
      );
      final started = await server.start(bindAnyAddress: false);
      addTearDown(server.stop);
      expect(started, isTrue);

      final endpoint = 'http://127.0.0.1:${server.port}';
      final bundle = AgentPairingBundle(
        name: 'My-PC',
        endpoint: endpoint,
        token: token,
      );
      final parsedBundle = AgentPairingBundle.tryParse(bundle.encode());
      expect(parsedBundle, isNotNull);
      expect(parsedBundle!.endpoint, endpoint);
      expect(parsedBundle.token, token);

      final client = RemoteAgentBridgeClient(tsnet: tsnet);
      final node = RemoteBridgeNode(
        id: 'node_1',
        name: 'My-PC',
        endpoint: endpoint,
      );

      // Unauthorized request without token or Tailnet peer header MUST fail (401).
      final rawClient = HttpClient();
      addTearDown(() => rawClient.close(force: true));
      final unauthReq = await rawClient.getUrl(
        Uri.parse('$endpoint/v1/agents/catalog'),
      );
      final unauthResp = await unauthReq.close();
      expect(unauthResp.statusCode, HttpStatus.unauthorized);
      await unauthResp.drain<void>();

      // Authorized via Bearer token -> fetches catalog with read-only flag & both AGY accounts.
      final catalog = await client.fetchCatalog(node: node, authToken: token);
      expect(catalog.allowWriteFiles, isFalse);
      expect(catalog.accounts.length, 4);
      final agyCatalogAcc = catalog.accounts.firstWhere(
        (a) => a.engine == AgentEngineKind.agy,
      );
      expect(
        agyCatalogAcc.models.any(
          (m) => m.effectiveBrand(AgentEngineKind.agy) == AiBrand.claude,
        ),
        isTrue,
      );

      // Remote chat attempts allowWriteFilesOverride: true while desktop is read-only -> MUST stay read-only!
      runner.invocations.clear();
      final thoughts = StringBuffer();
      final content = StringBuffer();
      await client.streamChat(
        node: node,
        authToken: token,
        engine: AgentEngineKind.agy,
        accountId: agyCatalogAcc.id,
        modelSlug: 'claude-opus-5-5-high',
        thinkingLevel: AiThinkingLevel.high,
        allowWriteFilesOverride: true,
        messages: const [AiMessage(role: 'user', content: '检查我的项目')],
        onDelta: (d) {
          thoughts.write(d.reasoning);
          content.write(d.content);
        },
      );
      expect(thoughts.toString(), contains('先确认权限'));
      expect(content.toString(), contains('来自电脑 AGY 的流式回复'));
      final agyChatCall = runner.invocations.last;
      expect(agyChatCall.args, contains('--sandbox'));
      expect(agyChatCall.args, contains('plan'));
      expect(agyChatCall.args, isNot(contains('accept-edits')));

      // Flip desktop switch to allowWrite = true -> AGY now runs in accept-edits mode!
      allowWrite = true;
      runner.invocations.clear();
      await client.streamChat(
        node: node,
        authToken: token,
        engine: AgentEngineKind.agy,
        accountId: agyCatalogAcc.id,
        modelSlug: 'claude-opus-5-5-high',
        thinkingLevel: AiThinkingLevel.high,
        messages: const [AiMessage(role: 'user', content: '修改文件')],
        onDelta: (_) {},
      );
      final agyWriteCall = runner.invocations.last;
      expect(agyWriteCall.args, contains('accept-edits'));
      expect(agyWriteCall.args, isNot(contains('--sandbox')));

      // Same Tailnet peer IP allowlist allows zero-token access (seamless Tailscale UX).
      final peerReq = await rawClient.getUrl(
        Uri.parse('$endpoint/v1/agents/catalog'),
      );
      peerReq.headers.set('x-purenote-tailnet-ip', '100.64.0.22');
      final peerResp = await peerReq.close();
      expect(peerResp.statusCode, HttpStatus.ok);
      await peerResp.drain<void>();
    });

    test('AnthropicClient sends official headers, thinking budget, parses SSE deltas, and redacts leaked keys', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      final recorded = <({
        String path,
        String? apiKey,
        String? version,
        Map<String, dynamic> body,
      })>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        final body = jsonDecode(await utf8.decoder.bind(req).join())
            as Map<String, dynamic>;
        recorded.add((
          path: req.uri.path,
          apiKey: req.headers.value('x-api-key'),
          version: req.headers.value('anthropic-version'),
          body: body,
        ));
        if (body['model'] == 'bad-model') {
          req.response.statusCode = 401;
          req.response.write('invalid sk-ant-api03-SecretTestValue123456789');
          await req.response.close();
          return;
        }
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        req.response.add(
          utf8.encode(
            'event: content_block_delta\ndata: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"深度思考中"}}\n\n'
            'event: content_block_delta\ndata: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Claude 回复完成"}}\n\n'
            'event: message_stop\ndata: {"type":"message_stop"}\n\n',
          ),
        );
        await req.response.close();
      });

      final client = AnthropicClient(thinkingLevel: AiThinkingLevel.high);
      addTearDown(client.close);

      final reason = StringBuffer();
      final out = StringBuffer();
      await client.stream(
        baseUrl: 'http://127.0.0.1:${server.port}',
        apiKey: 'sk-ant-api03-SecretTestValue123456789',
        model: 'claude-sonnet-4-5',
        systemPrompt: '你是笔记助手',
        messages: const [AiMessage(role: 'user', content: '你好')],
        onDelta: (d) {
          reason.write(d.reasoning);
          out.write(d.content);
        },
      );
      expect(recorded.single.path, '/v1/messages');
      expect(recorded.single.apiKey, 'sk-ant-api03-SecretTestValue123456789');
      expect(recorded.single.version, '2023-06-01');
      expect(recorded.single.body['thinking']['type'], 'enabled');
      expect(reason.toString(), '深度思考中');
      expect(out.toString(), 'Claude 回复完成');

      await expectLater(
        client.stream(
          baseUrl: 'http://127.0.0.1:${server.port}',
          apiKey: 'sk-ant-api03-SecretTestValue123456789',
          model: 'bad-model',
          messages: const [AiMessage(role: 'user', content: 'hi')],
          onDelta: (_) {},
        ),
        throwsA(
          predicate((e) => !'$e'.contains('SecretTestValue123456789')),
        ),
      );
    });
  });

  group('3) PureCloud UI alignment, grouped multi-account model switcher & simplified Settings', () {
    late Directory vaultDir;
    late Directory supportDir;
    late VaultRepository repo;
    late _FastLibrary library;
    late VaultServer server;
    late _MemSettings settings;
    late _SlotMemSecrets secrets;
    late PureNoteMirrorService mirror;
    late AgentAccountManager agentManager;
    late AppHost host;

    setUp(() async {
      vaultDir = await Directory.systemTemp.createTemp('pn-pureui-v-');
      supportDir = await Directory.systemTemp.createTemp('pn-pureui-s-');
      final fs = DirectoryVaultFs(vaultDir);
      repo = VaultRepository(fs);
      await repo.init();
      library = _FastLibrary(repo);
      server = VaultServer(fs);
      settings = _MemSettings(vaultDir.path);
      secrets = _SlotMemSecrets();
      await secrets.write('sk-deepseek-ready');
      mirror = PureNoteMirrorService(
        repoProvider: () => repo,
        settings: settings,
        supportDirProvider: () async => supportDir,
        bridgeConfigLoader: () async => null,
        useDpapiOverride: false,
      );
      agentManager = AgentAccountManager(
        appDataDirProvider: () async => supportDir,
        secrets: secrets,
        runner: _FakeCliRunner(),
        allowWriteFilesProvider: () => settings.agentAllowFileEdits,
        silentAutoConnectProvider: () =>
            settings.silentAutoConnectDesktopAgents,
        isDesktopOverride: true,
      );
      await agentManager.initialize(
        probeLocalClis: true,
        startSilentBridge: false,
      );
      await agentManager.addIsolatedAccount(
        engine: AgentEngineKind.agy,
        alias: '工作号',
      );
      await agentManager.refreshAllLocalAccounts();

      host = AppHost(
        library: library,
        settings: settings,
        server: server,
        secrets: secrets,
        cloudMirror: mirror,
        agentAccounts: agentManager,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        onSettingsChanged: () async {},
      );
    });

    tearDown(() async {
      host.dispose();
      mirror.dispose();
      server.stop();
      library.dispose();
      for (final dir in [vaultDir, supportDir]) {
        for (var i = 0; i < 6 && dir.existsSync(); i++) {
          try {
            await dir.delete(recursive: true);
            break;
          } on FileSystemException {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        }
      }
    });

    Widget wrap(Widget home) => MaterialApp(
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: recordingTheme(Brightness.light, glassEffects: 'reduced'),
      home: home,
    );

    testWidgets(
      'AiPanel uses grouped multi-account model switcher (AGY Gemini/Claude icons, Codex GPT icon, DeepSeek), removes redundant top bar & clock pill',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1180, 820);
        await tester.binding.setSurfaceSize(const Size(1180, 820));
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });

        await tester.pumpWidget(
          wrap(Scaffold(body: AiPanel(host: host, onClose: () {}))),
        );
        for (var i = 0; i < 12; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump(const Duration(milliseconds: 30));
        }
        await tester.pumpAndSettle();

        // Zero bulky top segmented white bar & zero PureCloud optical regressions.
        expect(find.byKey(const ValueKey('ai-section-pill')), findsNothing);
        expect(find.byType(PureCloudOpticalSurface), findsWidgets);

        final modelPill = find.byKey(const ValueKey('ai-chat-model-switcher'));
        expect(modelPill, findsOneWidget);
        await tester.tap(modelPill);
        await tester.pumpAndSettle();

        // Grouped tabs for AGY, Codex, and DeepSeek.
        expect(find.byKey(const ValueKey('llm-group-tab-agy')), findsOneWidget);
        expect(find.byKey(const ValueKey('llm-group-tab-codex')), findsOneWidget);
        expect(find.byKey(const ValueKey('llm-group-tab-deepseek')), findsOneWidget);

        // Tap AGY tab -> shows 2 isolated AGY account chips & Claude brand icon for Claude Opus 5.5!
        await tester.tap(find.byKey(const ValueKey('llm-group-tab-agy')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('llm-account-chip-::agy_system')),
          findsOneWidget,
        );
        final claudeRow = find.byKey(
          const ValueKey('llm-pick-agent:local:agy:agy_system:claude-opus-5-5'),
        );
        expect(claudeRow, findsOneWidget);
        expect(
          find.descendant(
            of: claudeRow,
            matching: find.byKey(const ValueKey('ai-brand-vector-claude')),
          ),
          findsOneWidget,
        );

        // Select AGY Claude Opus 5.5 -> thinking pill appears with Medium/High.
        await tester.tap(claudeRow);
        await tester.pumpAndSettle();
        expect(
          settings.activeChatModelId,
          'agent:local:agy:agy_system:claude-opus-5-5',
        );
        final thinkingPill = find.byKey(
          const ValueKey('ai-chat-thinking-switcher'),
        );
        expect(thinkingPill, findsOneWidget);

        // Switch to Codex tab -> GPT/OpenAI icon shown.
        await tester.tap(modelPill);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('llm-group-tab-codex')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('ai-brand-vector-openai')),
          findsWidgets,
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'SettingsPage AI section stays pure & RemoteAgentsSettingsPage persists silent auto-connect and read-only/write file switch',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(440, 920);
        await tester.binding.setSurfaceSize(const Size(440, 920));
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });

        await tester.pumpWidget(wrap(SettingsPage(host: host)));
        await tester.pumpAndSettle();

        expect(find.textContaining('Tailscale'), findsNothing);
        final agentsTile = find.byKey(
          const ValueKey('settings-remote-agents-tile'),
        );
        await tester.scrollUntilVisible(
          agentsTile,
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(agentsTile, findsOneWidget);

        await tester.tap(agentsTile);
        await tester.pumpAndSettle();
        expect(find.byType(RemoteAgentsSettingsPage), findsOneWidget);

        // Verify defaults: silent connect ON, allow file edits OFF (read-only).
        expect(settings.silentAutoConnectDesktopAgents, isTrue);
        expect(settings.agentAllowFileEdits, isFalse);

        final writeSwitch = find.byKey(
          const ValueKey('agent-allow-write-switch'),
        );
        await tester.tap(writeSwitch);
        await tester.pumpAndSettle();
        expect(settings.agentAllowFileEdits, isTrue);

        final silentSwitch = find.byKey(
          const ValueKey('agent-silent-connect-switch'),
        );
        await tester.tap(silentSwitch);
        await tester.pumpAndSettle();
        expect(settings.silentAutoConnectDesktopAgents, isFalse);

        // Round-trip persistence check.
        final restored = AppSettings.fromJson(settings.toJson());
        expect(restored.agentAllowFileEdits, isTrue);
        expect(restored.silentAutoConnectDesktopAgents, isFalse);
        expect(tester.takeException(), isNull);

        await tester.runAsync(() async {
          await agentManager.bridgeServer?.stop();
        });
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
