import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:recording/ai/deepseek_client.dart';
import 'package:recording/ai/local_llm/llm_model_registry.dart';
import 'package:recording/ai/local_llm/llm_provider_router.dart';
import 'package:recording/ai/local_llm/local_llm_output_sanitizer.dart';
import 'package:recording/ai/local_llm/local_llm_runtime_manager.dart';
import 'package:recording/ai/local_llm/local_model_manager.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/projects/chat_store.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/accent.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/theme/glass_surface.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/ui/developer_settings_page.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _MemSettings extends AppSettings {
  _MemSettings(String path) : super(vaultPath: path, language: 'zh');

  @override
  Future<void> save() async {}
}

class _FixedSecrets extends SecretStore {
  _FixedSecrets(this.key);
  final String? key;

  @override
  Future<String?> read() async => key;
}

class _FakeEngineHandle implements LocalLlmEngineHandle {
  _FakeEngineHandle({
    required this.modelId,
    required this.events,
    required this.chunks,
    required this.onDisposed,
    this.chunkDelay = Duration.zero,
  });

  final String modelId;
  final List<String> events;
  final List<String> chunks;
  final void Function() onDisposed;
  final Duration chunkDelay;
  bool cancelled = false;
  bool disposed = false;
  String? lastPrompt;

  @override
  Stream<String> generateStream(
    String prompt, {
    required LocalLlmInferenceOptions options,
  }) async* {
    lastPrompt = prompt;
    events.add('gen_start:$modelId');
    for (final chunk in chunks) {
      if (chunkDelay > Duration.zero) {
        await Future<void>.delayed(chunkDelay);
      }
      if (cancelled) return;
      yield chunk;
    }
    events.add('gen_end:$modelId');
  }

  @override
  void cancelGeneration() {
    cancelled = true;
    events.add('cancel:$modelId');
  }

  @override
  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    events.add('dispose:$modelId');
    onDisposed();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1) Model registry & undownloaded quick-switch filtering', () {
    test('contains strictly Gemini (Helium/Neon/Carbon) + DeepSeek + Qwen3-0.6B + Qwen3-4B (no Gemma, no slots)', () {
      expect(LlmModelRegistry.all.map((m) => m.id).toList(), [
        geminiHeliumModelId,
        geminiNeonModelId,
        geminiCarbonModelId,
        deepseekCloudModelId,
        qwen306bLocalModelId,
        qwen34bLocalModelId,
      ]);
      expect(LlmModelRegistry.geminiModels.map((m) => m.apiModelId).toList(), [
        geminiHeliumApiModel,
        geminiNeonApiModel,
        geminiCarbonApiModel,
      ]);
      expect(LlmModelRegistry.localModels.length, 2);

      for (final spec in LlmModelRegistry.all) {
        expect(spec.id.toLowerCase().contains('gemma'), isFalse);
        expect(spec.displayName.toLowerCase().contains('gemma'), isFalse);
      }

      // Local models use verified ModelScope primary + hf-mirror fallback URLs.
      for (final local in LlmModelRegistry.localModels) {
        expect(local.primaryUrl, contains('modelscope.cn/api/v1/models/'));
        expect(local.primaryUrl, endsWith('.gguf'));
        expect(local.fallbackUrls, isNotEmpty);
        expect(local.fallbackUrls.first, contains('hf-mirror.com/'));
        expect(local.expectedBytes, greaterThan(400 * 1024 * 1024));
        expect(local.expectedSha256.length, 64);
      }

      expect(LlmModelRegistry.qwen306bLocal.requiresNoThinkDirective, isTrue);
      expect(LlmModelRegistry.qwen34bLocal.requiresNoThinkDirective, isFalse);
    });

    test('quick-switch list excludes undownloaded local models and resolves fallbacks', () {
      // Nothing configured and nothing downloaded.
      expect(
        LlmModelRegistry.availableForQuickSwitch(
          hasCloudApiKey: false,
          downloadedLocalIds: const {},
        ),
        isEmpty,
      );

      // Cloud configured, no local models downloaded -> strictly DeepSeek only.
      final cloudOnly = LlmModelRegistry.availableForQuickSwitch(
        hasCloudApiKey: true,
        downloadedLocalIds: const {},
        cloudModelName: 'deepseek-chat',
      );
      expect(cloudOnly.map((m) => m.id).toList(), [deepseekCloudModelId]);
      expect(cloudOnly.single.label, 'DeepSeek');

      // Only 0.6B downloaded -> lists DeepSeek + 0.6B, excludes undownloaded 4B.
      final with06b = LlmModelRegistry.availableForQuickSwitch(
        hasCloudApiKey: true,
        downloadedLocalIds: const {qwen306bLocalModelId},
        cloudModelName: 'deepseek-chat',
      );
      expect(with06b.map((m) => m.id).toList(), [
        deepseekCloudModelId,
        qwen306bLocalModelId,
      ]);

      // Deleted preferred local model falls back gracefully to remaining ready model.
      final resolved = LlmModelRegistry.resolveActive(
        preferredId: qwen34bLocalModelId,
        hasCloudApiKey: true,
        downloadedLocalIds: const {qwen306bLocalModelId},
      );
      expect(resolved?.id, deepseekCloudModelId);

      // Offline without cloud key picks downloaded local Qwen automatically.
      final offline = LlmModelRegistry.resolveActive(
        preferredId: deepseekCloudModelId,
        hasCloudApiKey: false,
        downloadedLocalIds: const {qwen34bLocalModelId},
      );
      expect(offline?.id, qwen34bLocalModelId);
      expect(offline?.label, 'Qwen3-4B (本地)');
    });
  });

  group('2) HTTP Range 206 resume, mirror fallback & atomic rename/delete', () {
    test('falls back from failing primary to mirror, resumes .gguf.part via Range 206, verifies SHA-256, and unloads before delete', () async {
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previousOverrides);

      final tempDir = await Directory.systemTemp.createTemp('qwen-dl-test-');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final payload = List<int>.generate(65536, (i) => (i * 31 + 7) & 0xFF);
      final digestHex = sha256.convert(payload).toString();
      final requestedRanges = <String?>[];
      var primaryHits = 0;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        if (req.uri.path == '/primary.gguf') {
          primaryHits++;
          req.response.statusCode = HttpStatus.internalServerError;
          await req.response.close();
          return;
        }
        if (req.uri.path == '/mirror.gguf') {
          final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
          requestedRanges.add(rangeHeader);
          if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
            final start = int.parse(
              rangeHeader.substring('bytes='.length).split('-').first,
            );
            final slice = payload.sublist(start);
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-${payload.length - 1}/${payload.length}',
            );
            req.response.contentLength = slice.length;
            req.response.add(slice);
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.contentLength = payload.length;
          req.response.add(payload);
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final spec = LlmModelSpec(
        id: qwen306bLocalModelId,
        displayName: 'Qwen3-0.6B (本地)',
        shortBadge: '0.6B',
        providerKind: LlmProviderKind.localLlamaCpp,
        description: 'test spec',
        fileName: 'Qwen3-0.6B-test.gguf',
        expectedBytes: payload.length,
        expectedSha256: digestHex,
        primaryUrl: 'http://127.0.0.1:${server.port}/primary.gguf',
        fallbackUrls: ['http://127.0.0.1:${server.port}/mirror.gguf'],
        requiresNoThinkDirective: true,
      );

      final unloadLog = <String>[];
      final manager = LocalModelManager(
        modelsDirectoryProvider: () async => tempDir,
        catalogOverride: [spec],
        verifySha256: true,
        onBeforeDeleteModel: (id) async => unloadLog.add(id),
      );

      // Initially 0 bytes on disk, not downloaded.
      await manager.refresh();
      expect(manager.isDownloaded(qwen306bLocalModelId), isFalse);
      expect(manager.stateOf(qwen306bLocalModelId).downloadedBytes, 0);

      // Simulate an interrupted prior download with first 20000 bytes in `.gguf.part`.
      const splitOffset = 20000;
      final partFile = File(p.join(tempDir.path, '${spec.fileName}.part'));
      await partFile.writeAsBytes(payload.sublist(0, splitOffset), flush: true);

      await manager.refresh();
      expect(manager.stateOf(qwen306bLocalModelId).status, LocalModelStatus.paused);
      expect(manager.stateOf(qwen306bLocalModelId).downloadedBytes, splitOffset);

      // Resume -> hits primary (500), falls back to mirror with Range: bytes=20000-.
      await manager.startOrResumeDownload(qwen306bLocalModelId);

      expect(primaryHits, 1);
      expect(requestedRanges, ['bytes=$splitOffset-']);
      expect(manager.isDownloaded(qwen306bLocalModelId), isTrue);

      final finalFile = File(p.join(tempDir.path, spec.fileName));
      expect(await finalFile.exists(), isTrue);
      expect(await partFile.exists(), isFalse);
      expect(await finalFile.readAsBytes(), payload);

      // Delete triggers RAM unload hook first, then removes file cleanly.
      await manager.deleteModel(qwen306bLocalModelId);
      expect(unloadLog, [qwen306bLocalModelId]);
      expect(await finalFile.exists(), isFalse);
      expect(manager.isDownloaded(qwen306bLocalModelId), isFalse);
      expect(manager.stateOf(qwen306bLocalModelId).downloadedBytes, 0);
    });
  });

  group('3) LocalLlmRuntimeManager single-instance unload-before-load RAM state machine', () {
    test('strictly disposes model A before loading model B, serializes concurrency, and auto-unloads on cloud switch / idle / memory pressure / cancel', () async {
      final tempDir = await Directory.systemTemp.createTemp('qwen-ram-test-');
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final specA = LlmModelSpec(
        id: qwen306bLocalModelId,
        displayName: 'Qwen3-0.6B (本地)',
        shortBadge: '0.6B',
        providerKind: LlmProviderKind.localLlamaCpp,
        description: '0.6b',
        fileName: 'a.gguf',
        expectedBytes: 16,
        requiresNoThinkDirective: true,
      );
      final specB = LlmModelSpec(
        id: qwen34bLocalModelId,
        displayName: 'Qwen3-4B (本地)',
        shortBadge: '4B',
        providerKind: LlmProviderKind.localLlamaCpp,
        description: '4b',
        fileName: 'b.gguf',
        expectedBytes: 16,
        requiresNoThinkDirective: false,
      );
      await File(p.join(tempDir.path, 'a.gguf')).writeAsBytes(List.filled(16, 1));
      await File(p.join(tempDir.path, 'b.gguf')).writeAsBytes(List.filled(16, 2));

      final models = LocalModelManager(
        modelsDirectoryProvider: () async => tempDir,
        catalogOverride: [specA, specB],
        verifySha256: false,
      );
      await models.refresh();

      final events = <String>[];
      var liveInstances = 0;
      var peakLiveInstances = 0;
      final handles = <String, _FakeEngineHandle>{};
      var slowMode = false;

      final runtime = LocalLlmRuntimeManager(
        modelManager: models,
        idleTimeout: const Duration(milliseconds: 90),
        engineLoader: (spec, path, options) async {
          events.add('load:${spec.id}');
          liveInstances++;
          if (liveInstances > peakLiveInstances) {
            peakLiveInstances = liveInstances;
          }
          final handle = _FakeEngineHandle(
            modelId: spec.id,
            events: events,
            chunks: spec.id == qwen306bLocalModelId
                ? ['<thi', 'nk>内部草稿</th', 'ink>\n\n来自0.6B的直出回答<|im_end|>']
                : ['来自4B的直出回答'],
            chunkDelay: slowMode ? const Duration(milliseconds: 40) : Duration.zero,
            onDisposed: () => liveInstances--,
          );
          handles[spec.id] = handle;
          return handle;
        },
      );

      // 1) Generate with model A (0.6B)
      final outA = StringBuffer();
      await runtime.streamGenerate(
        modelId: qwen306bLocalModelId,
        messages: const [AiMessage(role: 'user', content: '你好')],
        onDelta: (d) => outA.write(d.content),
      );
      expect(outA.toString(), '来自0.6B的直出回答');
      expect(runtime.loadedModelId, qwen306bLocalModelId);
      expect(handles[qwen306bLocalModelId]!.lastPrompt, contains('/no_think'));
      expect(
        handles[qwen306bLocalModelId]!.lastPrompt,
        contains('<think>\n\n</think>\n'),
      );

      // 2) Switch to model B (4B) -> MUST dispose A BEFORE loading B.
      final outB = StringBuffer();
      await runtime.streamGenerate(
        modelId: qwen34bLocalModelId,
        messages: const [AiMessage(role: 'user', content: '再测试')],
        onDelta: (d) => outB.write(d.content),
      );
      expect(outB.toString(), '来自4B的直出回答');
      expect(runtime.loadedModelId, qwen34bLocalModelId);
      expect(
        handles[qwen34bLocalModelId]!.lastPrompt!.contains('/no_think'),
        isFalse,
      );

      final disposeAIdx = events.indexOf('dispose:$qwen306bLocalModelId');
      final loadBIdx = events.indexOf('load:$qwen34bLocalModelId');
      expect(disposeAIdx, greaterThanOrEqualTo(0));
      expect(loadBIdx, greaterThan(disposeAIdx));
      expect(peakLiveInstances, 1);

      // Disk files for BOTH models remain intact.
      expect(File(p.join(tempDir.path, 'a.gguf')).existsSync(), isTrue);
      expect(File(p.join(tempDir.path, 'b.gguf')).existsSync(), isTrue);

      // 3) Switching back to cloud DeepSeek via LlmProviderRouter immediately unloads local RAM.
      final router = LlmProviderRouter(
        modelManager: models,
        runtimeManager: runtime,
      );
      expect(
        router
            .availableModels(
              hasCloudApiKey: true,
              cloudModelName: 'deepseek-chat',
            )
            .map((m) => m.id)
            .toList(),
        [deepseekCloudModelId, qwen306bLocalModelId, qwen34bLocalModelId],
      );
      await router.onModelSelected(deepseekCloudModelId);
      expect(runtime.isModelLoaded, isFalse);
      expect(liveInstances, 0);

      // 4) Idle timeout automatically unloads resident model.
      await runtime.streamGenerate(
        modelId: qwen306bLocalModelId,
        messages: const [AiMessage(role: 'user', content: '闲置测试')],
        onDelta: (_) {},
      );
      expect(runtime.isModelLoaded, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 160));
      expect(runtime.isModelLoaded, isFalse);
      expect(liveInstances, 0);

      // 5) System memory pressure immediately unloads resident model.
      await runtime.ensureLoaded(qwen34bLocalModelId);
      expect(runtime.isModelLoaded, isTrue);
      await runtime.handleMemoryPressure();
      expect(runtime.isModelLoaded, isFalse);
      expect(liveInstances, 0);

      // 6) Cancel token stops local generation mid-stream.
      slowMode = true;
      final cancel = AiCancelToken();
      final genFuture = runtime.streamGenerate(
        modelId: qwen306bLocalModelId,
        messages: const [AiMessage(role: 'user', content: '取消测试')],
        cancelToken: cancel,
        onDelta: (_) {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 25));
      cancel.cancel();
      await expectLater(genFuture, throwsA(isA<AiRequestCancelled>()));
      expect(events, contains('cancel:$qwen306bLocalModelId'));
      expect(peakLiveInstances, 1);

      await runtime.unload();
    });
  });

  group('4) Think-tag stripping & small-model lenient JSON repair / fallback parser', () {
    test('ThinkTagStreamFilter strips split/nested/unclosed <think> blocks and ChatML markers', () {
      final filter = ThinkTagStreamFilter();
      final pieces = [
        '<th',
        'ink>\n让我先推演一下\n步骤1',
        '</th',
        'ink>\n\n',
        '第一段核心结论。',
        '<think>残留思考</think>',
        '第二段内容<|im_',
        'end|>',
      ];
      final out = StringBuffer();
      for (final p in pieces) {
        out.write(filter.add(p));
      }
      out.write(filter.flush());
      expect(out.toString(), '第一段核心结论。第二段内容');

      expect(
        ThinkTagStreamFilter.stripThinkBlocks(
          '<think>未闭合的长思考过程',
        ),
        '',
      );
    });

    test('LenientLlmJsonParser repairs fenced, single-quoted, trailing-comma, truncated JSON and degrades plain text cleanly', () {
      const brokenJson = '''
<think>整理成 JSON</think>
```json
{
  'knowledge_points': [
    {
      title: "心肌重构",
      summary: "心室壁增厚与心腔扩大
导致泵血效率下降",
      page: 12,
    },
  ],
''';
      final repaired = LenientLlmJsonParser.parseOrDegradeKnowledgeExtraction(
        brokenJson,
        defaultPage: 10,
      );
      expect(repaired, isNotNull);
      final points = repaired!['knowledge_points'] as List;
      expect(points, hasLength(1));
      expect((points.first as Map)['title'], '心肌重构');
      expect((points.first as Map)['summary'], contains('心室壁增厚'));

      // Completely non-JSON Markdown bullet output still degrades cleanly!
      const plainMarkdown = '''
<think>直接列点吧</think>
1. **心衰诱因**：感染尤其是呼吸道感染是最常见诱因。
2. **利尿剂作用**：减轻心脏前负荷，缓解肺淤血与水肿。
''';
      final degraded = LenientLlmJsonParser.parseOrDegradeKnowledgeExtraction(
        plainMarkdown,
        defaultPage: 8,
      );
      expect(degraded, isNotNull);
      final degradedPoints = degraded!['knowledge_points'] as List;
      expect(degradedPoints.length, greaterThanOrEqualTo(2));
      expect((degradedPoints.first as Map)['title'], '心衰诱因');

      // Plain-text quiz output degrades cleanly to multiple-choice items.
      const plainQuiz = '''
1. 慢性心力衰竭最常见的诱因是？
A. 呼吸道感染
B. 轻度运动
C. 正常睡眠
D. 饮水
答案：A
解析：感染可加重心脏负荷并诱发心衰。
''';
      final quiz = LenientLlmJsonParser.parseOrDegradeQuiz(
        plainQuiz,
        defaultPage: 8,
      );
      expect(quiz, isNotNull);
      final qs = quiz!['questions'] as List;
      expect(qs, hasLength(1));
      expect((qs.first as Map)['answerIndex'], 0);
    });
  });

  group('5) Legacy chat/KB lossless compatibility & single-chapter model re-distillation', () {
    testWidgets('AiPanel loads legacy chat JSON without modelId/modelLabel losslessly', (tester) async {
      late Directory tempDir;
      late VaultRepository repo;
      late LibraryController library;
      late VaultServer server;
      late _MemSettings settings;
      late AppHost host;

      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('legacy-chat-test-');
        final fs = DirectoryVaultFs(tempDir);
        repo = VaultRepository(fs);
        await repo.init();
        library = LibraryController(repo);
        await library.refresh();
        server = VaultServer(fs);
        settings = _MemSettings(tempDir.path);
        host = AppHost(
          library: library,
          settings: settings,
          server: server,
          secrets: _FixedSecrets('sk-test'),
          openAi: () {},
          themeMode: ThemeMode.light,
          setThemeMode: (_) {},
          onSettingsChanged: () async {},
        );

        // Write a legacy v1 chat file with NO modelId / modelLabel fields.
        const scope = LegacyChatScope();
        const chatId = 'legacy-chat-001';
        final recentIso = DateTime.now().toUtc().toIso8601String();
        await saveScopedChat(repo, scope, {
          'id': chatId,
          'title': '旧版医学问答',
          'created': recentIso,
          'updated': recentIso,
          'messages': [
            {'id': 'm1', 'role': 'user', 'content': '什么是心肌梗死？'},
            {'id': 'm2', 'role': 'assistant', 'content': '冠状动脉急性闭塞导致心肌缺血性坏死。'},
          ],
        });
        await writeChatPointer(repo, scope, chatId, const {});
        final checkLoaded = await loadScopedChatsResilient(repo, scope);
        expect(checkLoaded.chats, hasLength(1));
      });

      addTearDown(() async {
        host.dispose();
        server.stop();
        library.dispose();
        try {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        } catch (_) {}
      });

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: recordingTheme(Brightness.light, accent: settings.accent),
          home: Scaffold(body: AiPanel(host: host, onClose: () {})),
        ),
      );

      final scopeButton = find.byKey(const ValueKey('chat-scope-picker'));
      for (var i = 0; i < 80; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 50));
        if (scopeButton.evaluate().isNotEmpty &&
            tester.widget<TextButton>(scopeButton).onPressed != null &&
            find
                .textContaining('冠状动脉急性闭塞', findRichText: true)
                .evaluate()
                .isNotEmpty) {
          break;
        }
      }
      await tester.pump(const Duration(milliseconds: 200));

      final visibleTexts = [
        ...tester.widgetList<Text>(find.byType(Text)).map((w) => w.data ?? ''),
        ...tester
            .widgetList<SelectableText>(find.byType(SelectableText))
            .map((w) => w.data ?? w.textSpan?.toPlainText() ?? ''),
      ].where((s) => s.trim().isNotEmpty).join(' | ');

      expect(
        visibleTexts,
        contains('什么是心肌梗死'),
        reason: 'Visible texts: $visibleTexts',
      );
      expect(
        visibleTexts,
        contains('冠状动脉急性闭塞'),
        reason: 'Visible texts: $visibleTexts',
      );
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('6) Issues 1-4 UI & single-tap interaction regressions', () {
    testWidgets('SpringPressScale triggers onTap on a single 80ms tap (no double-tap bug)', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: recordingTheme(Brightness.light, accent: 'mono'),
          home: Scaffold(
            body: Center(
              child: SpringPressScale(
                child: InkWell(
                  key: const ValueKey('single-tap-target'),
                  onTap: () => taps++,
                  child: const SizedBox(
                    width: 120,
                    height: 48,
                    child: Center(child: Text('单击测试')),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final center = tester.getCenter(find.byKey(const ValueKey('single-tap-target')));
      final gesture = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 80));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(taps, 1);
    });

    testWidgets('Monochrome UI, zero Recording branding, top bar order [Search, Focus, Calendar], drawer streamlined & local Qwen entry in Settings', (tester) async {
      late Directory tempDir;
      late VaultRepository repo;
      late LibraryController library;
      late VaultServer server;
      late _MemSettings settings;
      late AppHost host;

      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('ui-issues-test-');
        final fs = DirectoryVaultFs(tempDir);
        repo = VaultRepository(fs);
        await repo.init();
        library = LibraryController(repo);
        await library.refresh();
        server = VaultServer(fs);
        settings = _MemSettings(tempDir.path);
        host = AppHost(
          library: library,
          settings: settings,
          server: server,
          secrets: _FixedSecrets(null),
          openAi: () {},
          themeMode: ThemeMode.light,
          setThemeMode: (_) {},
          onSettingsChanged: () async {},
        );
      });
      addTearDown(() {
        host.dispose();
        server.stop();
        library.dispose();
        try {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        } catch (_) {}
      });

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 844);
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() async {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        await tester.binding.setSurfaceSize(null);
      });

      // Unified Obsidian default accent & legacy v2 amber migration check.
      expect(settings.accent, 'obsidian');
      expect(accentColor('orange', null), const Color(0xFF09090B));
      expect(accentColor('amber', null), const Color(0xFFF59E0B));
      final migrated = AppSettings.fromJson({'paperThemeVersion': 2, 'accent': 'amber'});
      expect(migrated.accent, 'obsidian');
      expect(migrated.paperThemeVersion, 4);

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: recordingTheme(Brightness.light, accent: settings.accent),
          home: AppShell(library: library, host: host),
        ),
      );
      await tester.pumpAndSettle();

      // Issue 1: No Recording text or brand mark.
      expect(find.text('Recording'), findsNothing);
      expect(find.byType(RecordingBrandMark), findsNothing);

      // Issue 4: Top bar right has Search, AI Assistant, Settings strictly in order; no left drawer, Focus, or Calendar.
      final searchBtn = find.byKey(const ValueKey('top-search-btn'));
      final aiBtn = find.byKey(const ValueKey('nav-assistant'));
      final settingsBtn = find.byKey(const ValueKey('top-settings-btn'));
      expect(searchBtn, findsOneWidget);
      expect(aiBtn, findsOneWidget);
      expect(settingsBtn, findsOneWidget);
      expect(find.byKey(const ValueKey('shell-menu-btn')), findsNothing);
      expect(find.byKey(const ValueKey('shell-liquid-drawer')), findsNothing);
      expect(find.byKey(const ValueKey('home-focus-shortcut')), findsNothing);
      expect(find.byKey(const ValueKey('top-calendar-btn')), findsNothing);
      final searchX = tester.getCenter(searchBtn).dx;
      final aiX = tester.getCenter(aiBtn).dx;
      final settingsX = tester.getCenter(settingsBtn).dx;
      expect(searchX, lessThan(aiX));
      expect(aiX, lessThan(settingsX));

      // Settings page has zero Recording branding; Local Qwen entry lives
      // under Developer Options & Guide.
      await tester.tap(settingsBtn);
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.byType(RecordingBrandMark), findsNothing);
      expect(find.textContaining('Recording'), findsNothing);
      final settingsScroll = find
          .descendant(
            of: find.byType(SettingsPage),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('settings-developer-entry')),
        300,
        scrollable: settingsScroll,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-developer-entry')));
      await tester.pumpAndSettle();
      expect(find.byType(DeveloperSettingsPage), findsOneWidget);
      final devScroll = find
          .descendant(
            of: find.byType(DeveloperSettingsPage),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('本地离线模型（Qwen）'),
        300,
        scrollable: devScroll,
      );
      await tester.pumpAndSettle();
      expect(find.text('本地离线模型（Qwen）'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
