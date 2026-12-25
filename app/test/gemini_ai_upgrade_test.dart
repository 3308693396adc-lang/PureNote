import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:recording/ai/agent_tools.dart';
import 'package:recording/ai/deepseek_client.dart';
import 'package:recording/ai/gemini_client.dart';
import 'package:recording/ai/local_llm/llm_model_registry.dart';
import 'package:recording/ai/local_llm/local_model_manager.dart';
import 'package:recording/ai/sse.dart';
import 'package:recording/ai/translation_service.dart';
import 'package:recording/cloud/purenote_mirror_service.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/scan/note_image_recognizer.dart';
import 'package:recording/scan/scan_service.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/ai_brand_icon.dart';
import 'package:recording/ui/ai_panel.dart';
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

class _DualMemSecrets extends SecretStore {
  _DualMemSecrets({this.deepSeekKey, this.geminiKey});

  String? deepSeekKey;
  String? geminiKey;

  @override
  Future<String?> read() async => deepSeekKey;

  @override
  Future<void> write(String? value) async {
    deepSeekKey = (value == null || value.trim().isEmpty) ? null : value.trim();
  }

  @override
  Future<String?> readGeminiKey() async => geminiKey;

  @override
  Future<void> writeGeminiKey(String? value) async {
    geminiKey = (value == null || value.trim().isEmpty) ? null : value.trim();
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

  group('1) Official Gemini & DeepSeek capability matrix & clamping', () {
    test('registers exact Gemini official API IDs and per-model thinking capabilities', () {
      expect(LlmModelRegistry.geminiHelium.apiModelId, 'gemini-helium');
      expect(LlmModelRegistry.geminiNeon.apiModelId, 'gemini-4-neon');
      expect(LlmModelRegistry.geminiCarbon.apiModelId, 'gemini-4-carbon');

      expect(LlmModelRegistry.geminiHelium.supportedThinkingLevels, [
        AiThinkingLevel.minimal,
        AiThinkingLevel.low,
        AiThinkingLevel.medium,
        AiThinkingLevel.high,
        AiThinkingLevel.xhigh,
      ]);
      expect(LlmModelRegistry.geminiNeon.supportedThinkingLevels, [
        AiThinkingLevel.low,
        AiThinkingLevel.medium,
        AiThinkingLevel.high,
        AiThinkingLevel.xhigh,
      ]);
      expect(LlmModelRegistry.geminiCarbon.supportedThinkingLevels, [
        AiThinkingLevel.low,
        AiThinkingLevel.medium,
        AiThinkingLevel.high,
      ]);
      expect(LlmModelRegistry.deepSeekCloud.supportedThinkingLevels, [
        AiThinkingLevel.none,
        AiThinkingLevel.low,
        AiThinkingLevel.high,
        AiThinkingLevel.max,
      ]);
      expect(LlmModelRegistry.qwen306bLocal.supportedThinkingLevels, isEmpty);
      expect(LlmModelRegistry.qwen34bLocal.supportedThinkingLevels, isEmpty);
      expect(LlmModelRegistry.qwen306bLocal.supportsThinking, isFalse);
      expect(LlmModelRegistry.qwen34bLocal.supportsThinking, isFalse);

      // Invalid combinations are clamped strictly before hitting remote APIs.
      expect(
        LlmModelRegistry.clampThinkingLevel(
          geminiNeonModelId,
          AiThinkingLevel.minimal,
        ),
        AiThinkingLevel.low,
      );
      expect(
        LlmModelRegistry.clampThinkingLevel(
          geminiCarbonModelId,
          AiThinkingLevel.xhigh,
        ),
        AiThinkingLevel.high,
      );
      expect(
        LlmModelRegistry.clampThinkingLevel(
          geminiCarbonModelId,
          AiThinkingLevel.minimal,
        ),
        AiThinkingLevel.low,
      );
      expect(
        LlmModelRegistry.clampThinkingLevel(
          qwen306bLocalModelId,
          AiThinkingLevel.high,
        ),
        isNull,
      );

      expect(scanSupportsVision(geminiOfficialBaseUrl, 'gemini-helium'), isTrue);
      expect(scanSupportsVision(geminiOfficialBaseUrl, 'gemini-4-neon'), isTrue);
      expect(
        scanSupportsVision(geminiOfficialBaseUrl, 'gemini-4-carbon'),
        isTrue,
      );
    });

    test('settings default quick actions to Helium minimal and persist per-model chat preferences independently', () {
      final fresh = AppSettings();
      expect(fresh.defaultAiModelId, geminiHeliumModelId);
      expect(fresh.defaultAiThinkingLevel, 'minimal');
      expect(fresh.effectiveDefaultAiThinkingLevel, AiThinkingLevel.minimal);

      // Independent per-model chat thinking preferences never overwrite quick defaults.
      fresh.setChatThinkingLevel(geminiNeonModelId, AiThinkingLevel.xhigh);
      fresh.setChatThinkingLevel(geminiCarbonModelId, AiThinkingLevel.low);
      fresh.setChatThinkingLevel(deepseekCloudModelId, AiThinkingLevel.max);

      final roundTrip = AppSettings.fromJson(fresh.toJson());
      expect(roundTrip.defaultAiModelId, geminiHeliumModelId);
      expect(roundTrip.defaultAiThinkingLevel, 'minimal');
      expect(
        roundTrip.chatThinkingLevelFor(geminiNeonModelId),
        AiThinkingLevel.xhigh,
      );
      expect(
        roundTrip.chatThinkingLevelFor(geminiCarbonModelId),
        AiThinkingLevel.low,
      );
      expect(
        roundTrip.chatThinkingLevelFor(deepseekCloudModelId),
        AiThinkingLevel.max,
      );
      expect(
        roundTrip.chatThinkingLevelFor(qwen306bLocalModelId),
        isNull,
      );

      // Legacy app.json without new fields migrates cleanly to Helium minimal.
      final legacy = AppSettings.fromJson({
        'aiBaseUrl': 'https://api.deepseek.com',
        'aiModel': 'deepseek-flash',
        'activeChatModelId': 'deepseek_cloud',
      });
      expect(legacy.defaultAiModelId, geminiHeliumModelId);
      expect(legacy.defaultAiThinkingLevel, 'minimal');
      expect(legacy.defaultAiModelExplicit, isFalse);
      expect(legacy.activeChatModelId, deepseekCloudModelId);
    });
  });

  group('2) Real HTTP loopback transport for Gemini official REST API & DeepSeek thinking', () {
    test('GeminiClient sends official v1beta SSE request with x-goog-api-key, thinkingLevel, thoughts, tools, thoughtSignature, and redacts errors', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      final recordedRequests = <({
        String path,
        String query,
        String? apiKeyHeader,
        Map<String, dynamic> body,
      })>[];

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        final rawBody = await utf8.decoder.bind(req).join();
        final decoded = jsonDecode(rawBody) as Map<String, dynamic>;
        final idx = recordedRequests.length;
        recordedRequests.add((
          path: req.uri.path,
          query: req.uri.query,
          apiKeyHeader: req.headers.value('x-goog-api-key'),
          body: decoded,
        ));

        if (req.uri.path.contains('gemini-4-carbon')) {
          req.response.statusCode = 400;
          req.response.write(
            '{"error":{"message":"invalid key AIzaSyDemoSecretKey1234567890"}}',
          );
          await req.response.close();
          return;
        }

        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        if (idx == 0) {
          req.response.add(
            utf8.encode(
              'data: {"candidates":[{"content":{"role":"model","parts":[{"thought":true,"text":"先核对工具需求"},{"functionCall":{"id":"fc_1","name":"notes_search","args":{"query":"心衰"}},"thoughtSignature":"sig_round_1"}]}}],"usageMetadata":{"promptTokenCount":120,"candidatesTokenCount":18,"thoughtsTokenCount":22,"totalTokenCount":160}}\n\n',
            ),
          );
        } else {
          req.response.add(
            utf8.encode(
              'data: {"candidates":[{"content":{"role":"model","parts":[{"thought":true,"text":"整理结果"},{"text":"找到 2 条相关笔记。"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":180,"candidatesTokenCount":15,"thoughtsTokenCount":10,"totalTokenCount":205,"cachedContentTokenCount":60}}\n\n',
            ),
          );
        }
        await req.response.close();
      });

      final baseUrl = 'http://127.0.0.1:${server.port}';
      final client = GeminiClient(thinkingLevel: AiThinkingLevel.xhigh);
      addTearDown(client.close);

      // Round 1: Neon with XHIGH thinking + image inlineData + tools -> returns thought + tool call + thoughtSignature.
      final callsRound1 = ToolCallAccumulator();
      final thoughts1 = StringBuffer();
      String? capturedSig;
      Map<String, dynamic>? usage1;
      await client.streamWithTools(
        baseUrl: baseUrl,
        apiKey: 'AIzaSyDemoSecretKey1234567890',
        model: geminiNeonApiModel,
        systemPrompt: '你是笔记助手',
        tools: agentToolDefinitions(phone: false),
        messages: const [
          AiMessage(
            role: 'user',
            content: '帮我查心衰笔记',
            imageDataUrl: 'data:image/png;base64,iVBORw0KGgo=',
          ),
        ],
        onDelta: (delta) {
          thoughts1.write(delta.reasoning);
          if (delta.toolCalls.isNotEmpty) callsRound1.addAll(delta.toolCalls);
          if (delta.thoughtSignature != null) {
            capturedSig = delta.thoughtSignature;
          }
          if (delta.usage != null) usage1 = delta.usage;
        },
      );

      expect(recordedRequests.length, 1);
      final req1 = recordedRequests[0];
      expect(req1.path, '/v1beta/models/gemini-4-neon:streamGenerateContent');
      expect(req1.query, 'alt=sse');
      expect(req1.query.contains('AIza'), isFalse);
      expect(req1.apiKeyHeader, 'AIzaSyDemoSecretKey1234567890');
      final genCfg1 = req1.body['generationConfig'] as Map<String, dynamic>;
      final thinkingCfg1 = genCfg1['thinkingConfig'] as Map<String, dynamic>;
      expect(thinkingCfg1['thinkingLevel'], 'XHIGH');
      expect(thinkingCfg1['includeThoughts'], isTrue);
      expect(thinkingCfg1.containsKey('thinkingBudget'), isFalse);
      final userParts =
          ((req1.body['contents'] as List).first as Map)['parts'] as List;
      expect(userParts.last['inlineData']['mimeType'], 'image/png');
      expect(req1.body['tools'], isNotEmpty);

      expect(thoughts1.toString(), '先核对工具需求');
      expect(capturedSig, 'sig_round_1');
      expect(usage1?['input'], 120);
      expect(usage1?['output'], 40);
      expect(usage1?['total'], 160);
      final builtCalls = callsRound1.build();
      expect(builtCalls, hasLength(1));
      expect(builtCalls.single.name, 'notes_search');
      expect(builtCalls.single.thoughtSignature, 'sig_round_1');

      // Round 2: Echo thoughtSignature & functionResponse back cleanly.
      final text2 = StringBuffer();
      Map<String, dynamic>? usage2;
      await client.streamWithTools(
        baseUrl: baseUrl,
        apiKey: 'AIzaSyDemoSecretKey1234567890',
        model: geminiNeonApiModel,
        systemPrompt: '你是笔记助手',
        messages: [
          const AiMessage(role: 'user', content: '帮我查心衰笔记'),
          AiMessage(
            role: 'assistant',
            content: '',
            toolCalls: builtCalls,
            thoughtSignature: capturedSig,
          ),
          const AiMessage(
            role: 'tool',
            toolCallId: 'fc_1',
            toolName: 'notes_search',
            content: '{"count":2}',
          ),
        ],
        onDelta: (delta) {
          text2.write(delta.content);
          if (delta.usage != null) usage2 = delta.usage;
        },
      );

      expect(recordedRequests.length, 2);
      final req2Contents = recordedRequests[1].body['contents'] as List;
      expect(req2Contents.length, 3);
      final modelParts = (req2Contents[1] as Map)['parts'] as List;
      expect(modelParts.first['thoughtSignature'], 'sig_round_1');
      final fnRespParts = (req2Contents[2] as Map)['parts'] as List;
      expect(fnRespParts.first['functionResponse']['name'], 'notes_search');
      expect(text2.toString(), '找到 2 条相关笔记。');
      expect(usage2?['cached'], 60);

      // Carbon clamps XHIGH -> HIGH and redacts leaked Gemini API keys on error.
      await expectLater(
        client.stream(
          baseUrl: baseUrl,
          apiKey: 'AIzaSyDemoSecretKey1234567890',
          model: geminiCarbonApiModel,
          messages: const [AiMessage(role: 'user', content: 'test')],
          onDelta: (_) {},
        ),
        throwsA(
          predicate(
            (e) =>
                !'$e'.contains('AIzaSyDemoSecretKey1234567890') &&
                '$e'.contains('***'),
          ),
        ),
      );
      expect(recordedRequests.length, 3);
      final carbonThinking =
          (recordedRequests[2].body['generationConfig']
                  as Map<String, dynamic>)['thinkingConfig']
              as Map<String, dynamic>;
      expect(carbonThinking['thinkingLevel'], 'HIGH');
    });

    test('DeepSeekClient sends official thinking & reasoning_effort parameters for none/low/high/max', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      final recordedRequests = <Map<String, dynamic>>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        final raw = await utf8.decoder.bind(req).join();
        recordedRequests.add(jsonDecode(raw) as Map<String, dynamic>);
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        req.response.add(
          utf8.encode(
            'data: {"choices":[{"delta":{"reasoning_content":"步骤1","content":"结论"}}]}\n\ndata: [DONE]\n\n',
          ),
        );
        await req.response.close();
      });

      final baseUrl = 'http://127.0.0.1:${server.port}';
      for (final level in [
        AiThinkingLevel.none,
        AiThinkingLevel.low,
        AiThinkingLevel.high,
        AiThinkingLevel.max,
      ]) {
        final client = DeepSeekClient(thinkingLevel: level);
        final out = StringBuffer();
        final reason = StringBuffer();
        try {
          await client.stream(
            baseUrl: baseUrl,
            apiKey: 'sk-test-key',
            model: 'deepseek-flash',
            messages: const [AiMessage(role: 'user', content: 'hi')],
            onDelta: (d) {
              out.write(d.content);
              reason.write(d.reasoning);
            },
          );
        } finally {
          client.close();
        }
        expect(out.toString(), '结论');
        expect(reason.toString(), '步骤1');
      }

      expect(recordedRequests.length, 4);
      expect(recordedRequests[0]['thinking'], {'type': 'disabled'});
      expect(recordedRequests[0].containsKey('reasoning_effort'), isFalse);

      expect(recordedRequests[1]['thinking'], {'type': 'enabled'});
      expect(recordedRequests[1]['reasoning_effort'], 'low');

      expect(recordedRequests[2]['thinking'], {'type': 'enabled'});
      expect(recordedRequests[2]['reasoning_effort'], 'high');

      expect(recordedRequests[3]['thinking'], {'type': 'enabled'});
      expect(recordedRequests[3]['reasoning_effort'], 'max');
    });

    test('Quick actions (Translation & OCR Polish) default to Gemini Helium minimal thinking and honor Settings overrides', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      final recordedRequests = <({String path, Map<String, dynamic> body})>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        final decoded =
            jsonDecode(await utf8.decoder.bind(req).join())
                as Map<String, dynamic>;
        recordedRequests.add((path: req.uri.path, body: decoded));
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        req.response.add(
          utf8.encode(
            'data: {"candidates":[{"content":{"role":"model","parts":[{"text":"优雅的译文"}]},"finishReason":"STOP"}]}\n\n',
          ),
        );
        await req.response.close();
      });

      final tempDir = await Directory.systemTemp.createTemp('quick-ai-test-');
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });
      final repo = VaultRepository(DirectoryVaultFs(tempDir));
      await repo.init();
      final library = _FastLibrary(repo);
      final serverVault = VaultServer(repo.fs);
      final settings = _MemSettings(tempDir.path);
      final secrets = _DualMemSecrets(
        deepSeekKey: 'sk-deepseek-key',
        geminiKey: 'AIzaGeminiQuickKey123456',
      );
      final host = AppHost(
        library: library,
        settings: settings,
        server: serverVault,
        secrets: secrets,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        onSettingsChanged: () async {},
      );
      addTearDown(() {
        host.dispose();
        serverVault.stop();
        library.dispose();
      });

      // Chat selects Neon XHigh independently.
      settings.activeChatModelId = geminiNeonModelId;
      settings.setChatThinkingLevel(geminiNeonModelId, AiThinkingLevel.xhigh);

      // Quick action MUST still resolve to Helium + minimal!
      final quick = await host.resolveQuickAiRequest();
      expect(quick.target.ready, isTrue);
      expect(quick.target.model.id, geminiHeliumModelId);
      expect(quick.target.model.effectiveApiModel, 'gemini-helium');
      expect(quick.target.thinkingLevel, AiThinkingLevel.minimal);
      expect(quick.apiKey, 'AIzaGeminiQuickKey123456');

      final loopback = 'http://127.0.0.1:${server.port}';
      final translationService = TranslationService(router: host.llmRouter);
      final translated = await translationService.translateStream(
        text: 'organic growth',
        baseUrl: loopback,
        apiKey: quick.apiKey,
        model: quick.target.model.effectiveApiModel,
        providerModelId: quick.target.model.id,
        thinkingLevel: quick.target.thinkingLevel,
        onProgress: (_) {},
      );
      expect(translated, '优雅的译文');

      final recognizer = NoteImageRecognizer(llmRouter: host.llmRouter);
      final polished = await recognizer.polishOcrWithAi(
        ocrMarkdown: '原文本',
        plainText: '原文本',
        providerModelId: quick.target.model.id,
        cloudBaseUrl: settings.aiBaseUrl,
        cloudApiKey: quick.deepSeekApiKey,
        cloudModelName: settings.aiModel,
        geminiBaseUrl: loopback,
        geminiApiKey: quick.geminiApiKey,
        thinkingLevel: quick.target.thinkingLevel,
      );
      expect(polished.markdown, '优雅的译文');

      expect(recordedRequests.length, 2);
      for (final req in recordedRequests) {
        expect(req.path, '/v1beta/models/gemini-helium:streamGenerateContent');
        final tc =
            (req.body['generationConfig']
                    as Map<String, dynamic>)['thinkingConfig']
                as Map<String, dynamic>;
        expect(tc['thinkingLevel'], 'MINIMAL');
        expect(tc['includeThoughts'], isFalse);
      }
    });
  });

  group('3) Official vector brand icons geometry & rendering', () {
    test('official Gemini, DeepSeek, and Qwen SVG paths parse into valid 24x24 vector bounds', () {
      for (final brand in AiBrand.values) {
        final bounds = OfficialAiBrandPaths.pathFor(brand).getBounds();
        expect(bounds.isEmpty, isFalse, reason: '${brand.name} bounds empty');
        expect(bounds.width, greaterThan(18.0));
        expect(bounds.height, greaterThan(16.0));
        expect(bounds.left, greaterThanOrEqualTo(-0.5));
        expect(bounds.top, greaterThanOrEqualTo(-0.5));
        expect(bounds.right, lessThanOrEqualTo(24.5));
        expect(bounds.bottom, lessThanOrEqualTo(24.5));
      }
    });
  });

  group('4) Floating liquid-glass dual capsules, per-model memory & simplified Settings AI section', () {
    late Directory vaultDir;
    late Directory modelsDir;
    late Directory supportDir;
    late VaultRepository repo;
    late _FastLibrary library;
    late VaultServer server;
    late _MemSettings settings;
    late _DualMemSecrets secrets;
    late LocalModelManager localModels;
    late PureNoteMirrorService mirror;
    late AppHost host;

    setUp(() async {
      vaultDir = await Directory.systemTemp.createTemp('gemini-ui-v-');
      modelsDir = await Directory.systemTemp.createTemp('gemini-ui-m-');
      supportDir = await Directory.systemTemp.createTemp('gemini-ui-s-');

      final fs = DirectoryVaultFs(vaultDir);
      repo = VaultRepository(fs);
      await repo.init();
      library = _FastLibrary(repo);
      server = VaultServer(fs);
      settings = _MemSettings(vaultDir.path)
        ..activeChatModelId = geminiHeliumModelId;
      secrets = _DualMemSecrets(
        deepSeekKey: 'sk-deepseek-demo',
        geminiKey: 'AIzaGeminiDemoKey123456',
      );

      final fakeQwenSpec = LlmModelSpec(
        id: qwen306bLocalModelId,
        displayName: 'Qwen3-0.6B (本地)',
        compactName: 'Qwen3-0.6B',
        shortBadge: '0.6B',
        providerKind: LlmProviderKind.localLlamaCpp,
        brand: AiBrand.qwen,
        description: 'test qwen',
        fileName: 'qwen-test.gguf',
        expectedBytes: 16,
      );
      await File(
        p.join(modelsDir.path, 'qwen-test.gguf'),
      ).writeAsBytes(List.filled(16, 7), flush: true);

      localModels = LocalModelManager(
        modelsDirectoryProvider: () async => modelsDir,
        catalogOverride: [fakeQwenSpec],
        verifySha256: false,
      );
      await localModels.refresh();

      mirror = PureNoteMirrorService(
        repoProvider: () => repo,
        settings: settings,
        supportDirProvider: () async => supportDir,
        bridgeConfigLoader: () async => null,
        useDpapiOverride: false,
      );
      host = AppHost(
        library: library,
        settings: settings,
        server: server,
        secrets: secrets,
        localModels: localModels,
        cloudMirror: mirror,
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
      for (final dir in [vaultDir, modelsDir, supportDir]) {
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
      'AiPanel shows two independent liquid-glass capsules, opens floating popover (no BottomSheet), remembers per-model thinking, hides thinking pill for local Qwen, and never mutates Settings defaults',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(412, 892);
        await tester.binding.setSurfaceSize(const Size(412, 892));
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });

        await tester.pumpWidget(
          wrap(Scaffold(body: AiPanel(host: host, onClose: () {}))),
        );
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump(const Duration(milliseconds: 30));
        }
        await tester.pumpAndSettle();

        final modelPill = find.byKey(const ValueKey('ai-chat-model-switcher'));
        final thinkingPill = find.byKey(
          const ValueKey('ai-chat-thinking-switcher'),
        );
        expect(modelPill, findsOneWidget);
        expect(thinkingPill, findsOneWidget);
        expect(
          find.descendant(
            of: modelPill,
            matching: find.byKey(const ValueKey('ai-brand-vector-gemini')),
          ),
          findsOneWidget,
        );

        // Open model floating glass popover (must NOT use BottomSheet).
        await tester.tap(modelPill);
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing);
        expect(
          find.byKey(const ValueKey('ai-model-popover-menu')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('llm-pick-gemini_helium')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('llm-pick-gemini_neon')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('llm-pick-gemini_carbon')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('llm-pick-deepseek_cloud')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('llm-pick-qwen3_0_6b_local')),
          findsOneWidget,
        );
        // Zero redundant description text inside the popover menu.
        expect(find.textContaining('零思考直出'), findsNothing);
        expect(find.textContaining('云端 API'), findsNothing);

        // Pick Gemini Neon -> open thinking popover -> minimal is absent, xhigh is selectable.
        await tester.tap(find.byKey(const ValueKey('llm-pick-gemini_neon')));
        await tester.pumpAndSettle();
        expect(settings.activeChatModelId, geminiNeonModelId);

        await tester.tap(thinkingPill);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('ai-thinking-popover-menu')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('thinking-pick-minimal')), findsNothing);
        expect(
          find.byKey(const ValueKey('thinking-pick-xhigh')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('thinking-pick-xhigh')));
        await tester.pumpAndSettle();
        expect(
          settings.chatThinkingLevelFor(geminiNeonModelId),
          AiThinkingLevel.xhigh,
        );

        // Switch to Gemini Carbon -> only low/medium/high available; pick low.
        await tester.tap(modelPill);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('llm-pick-gemini_carbon')));
        await tester.pumpAndSettle();
        await tester.tap(thinkingPill);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('thinking-pick-minimal')), findsNothing);
        expect(find.byKey(const ValueKey('thinking-pick-xhigh')), findsNothing);
        expect(find.byKey(const ValueKey('thinking-pick-low')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('thinking-pick-low')));
        await tester.pumpAndSettle();
        expect(
          settings.chatThinkingLevelFor(geminiCarbonModelId),
          AiThinkingLevel.low,
        );

        // Switch back to Neon -> remembers XHigh independently!
        await tester.tap(modelPill);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('llm-pick-gemini_neon')));
        await tester.pumpAndSettle();
        expect(
          settings.chatThinkingLevelFor(geminiNeonModelId),
          AiThinkingLevel.xhigh,
        );
        expect(
          find.descendant(of: thinkingPill, matching: find.textContaining('极高')),
          findsOneWidget,
        );

        // Switch to Local Qwen -> thinking capsule hides completely!
        await tester.tap(modelPill);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('llm-pick-qwen3_0_6b_local')),
        );
        await tester.pumpAndSettle();
        expect(thinkingPill, findsNothing);
        expect(
          find.descendant(
            of: modelPill,
            matching: find.byKey(const ValueKey('ai-brand-vector-qwen')),
          ),
          findsOneWidget,
        );

        // Quick action Settings defaults remain untouched (Helium + minimal).
        expect(settings.defaultAiModelId, geminiHeliumModelId);
        expect(settings.defaultAiThinkingLevel, 'minimal');
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'Settings AI section exposes strictly 5 simplified items with official brand icons, stores Gemini & DeepSeek keys securely without syncing, and keeps quick defaults independent from chat',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(420, 960);
        await tester.binding.setSurfaceSize(const Size(420, 960));
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });

        secrets.geminiKey = null;
        secrets.deepSeekKey = null;
        settings.activeChatModelId = deepseekCloudModelId;
        settings.setChatThinkingLevel(deepseekCloudModelId, AiThinkingLevel.high);

        await tester.pumpWidget(wrap(SettingsPage(host: host)));
        await tester.pumpAndSettle();

        final scroller = find.byType(Scrollable).first;
        final remoteAgentsTile = find.byKey(
          const ValueKey('settings-remote-agents-tile'),
        );
        final deepSeekKeyTile = find.byKey(
          const ValueKey('settings-api-key-tile'),
        );
        final moreAiExpansion = find.byKey(
          const ValueKey('settings-more-ai-expansion'),
        );
        final defaultModelTile = find.byKey(
          const ValueKey('settings-default-model-tile'),
        );
        final defaultThinkingTile = find.byKey(
          const ValueKey('settings-default-thinking-tile'),
        );
        final geminiKeyTile = find.byKey(
          const ValueKey('settings-gemini-api-key-tile'),
        );
        final localModelsTile = find.byKey(
          const ValueKey('settings-local-models-tile'),
        );

        await tester.scrollUntilVisible(
          moreAiExpansion,
          180,
          scrollable: scroller,
        );
        await tester.pumpAndSettle();

        // Top-level AI section keeps desktop agents & DeepSeek front-and-center,
        // while folding secondary APIs, local models, and defaults cleanly.
        expect(remoteAgentsTile, findsOneWidget);
        expect(deepSeekKeyTile, findsOneWidget);
        expect(moreAiExpansion, findsOneWidget);
        expect(geminiKeyTile, findsNothing);

        await tester.tap(moreAiExpansion);
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          defaultThinkingTile,
          180,
          scrollable: scroller,
        );
        await tester.pumpAndSettle();

        expect(defaultModelTile, findsOneWidget);
        expect(defaultThinkingTile, findsOneWidget);
        expect(geminiKeyTile, findsOneWidget);
        expect(deepSeekKeyTile, findsOneWidget);
        expect(localModelsTile, findsOneWidget);

        // Official vector icons present in Settings AI tiles.
        expect(
          find.descendant(
            of: geminiKeyTile,
            matching: find.byKey(const ValueKey('ai-brand-vector-gemini')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: deepSeekKeyTile,
            matching: find.byKey(const ValueKey('ai-brand-vector-deepseek')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: localModelsTile,
            matching: find.byKey(const ValueKey('ai-brand-vector-qwen')),
          ),
          findsOneWidget,
        );

        // Configure Gemini API key securely (obscured, never echoed, never persisted to settings JSON).
        await tester.tap(geminiKeyTile);
        await tester.pumpAndSettle();
        final geminiInput = find.byKey(
          const ValueKey('settings-gemini-api-key-input'),
        );
        final innerField = find.descendant(
          of: geminiInput,
          matching: find.byType(TextField),
        );
        expect(tester.widget<TextField>(innerField).obscureText, isTrue);
        await tester.enterText(geminiInput, 'AIzaSyTestOnlySecret987654321');
        await tester.tap(find.text('保存密钥'));
        await tester.pumpAndSettle();
        expect(secrets.geminiKey, 'AIzaSyTestOnlySecret987654321');
        expect(secrets.deepSeekKey, isNull);
        expect(
          find.textContaining('AIzaSyTestOnlySecret987654321'),
          findsNothing,
        );
        final serializedSettings = jsonEncode(settings.toJson());
        expect(
          serializedSettings.contains('AIzaSyTestOnlySecret987654321'),
          isFalse,
        );

        // Change default model to Gemini Carbon and default thinking to High.
        await tester.scrollUntilVisible(
          defaultModelTile,
          180,
          scrollable: scroller,
        );
        await tester.pumpAndSettle();
        await tester.tap(defaultModelTile);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('settings-model-option-gemini_carbon')),
        );
        await tester.pumpAndSettle();
        expect(settings.defaultAiModelId, geminiCarbonModelId);
        // Minimal clamped to Low automatically when switching from Helium to Carbon.
        expect(settings.defaultAiThinkingLevel, 'low');

        await tester.tap(defaultThinkingTile);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('settings-thinking-option-high')),
        );
        await tester.pumpAndSettle();
        expect(settings.defaultAiThinkingLevel, 'high');

        // Chat assistant selection stays untouched!
        expect(settings.activeChatModelId, deepseekCloudModelId);
        expect(
          settings.chatThinkingLevelFor(deepseekCloudModelId),
          AiThinkingLevel.high,
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
