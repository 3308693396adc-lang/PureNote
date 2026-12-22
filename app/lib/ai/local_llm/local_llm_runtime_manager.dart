import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:llamadart/llamadart.dart';

import '../deepseek_client.dart';
import '../sse.dart';
import 'llm_model_registry.dart';
import 'local_llm_output_sanitizer.dart';
import 'local_model_manager.dart';

/// Sampling & context configuration for local llama.cpp inference.
@immutable
class LocalLlmInferenceOptions {
  const LocalLlmInferenceOptions({
    this.contextSize = 4096,
    this.maxTokens = 1024,
    this.temperature = 0.7,
    this.topP = 0.8,
    this.topK = 20,
    this.repeatPenalty = 1.05,
  });

  final int contextSize;
  final int maxTokens;
  final double temperature;
  final double topP;
  final int topK;
  final double repeatPenalty;
}

/// Abstract handle over one loaded local LLM instance so unit tests can verify
/// the single-instance "unload-before-load" RAM state machine without needing
/// native GGUF weights.
abstract class LocalLlmEngineHandle {
  Stream<String> generateStream(
    String prompt, {
    required LocalLlmInferenceOptions options,
  });

  void cancelGeneration();

  Future<void> dispose();
}

typedef LocalLlmEngineLoader = Future<LocalLlmEngineHandle> Function(
  LlmModelSpec spec,
  String filePath,
  LocalLlmInferenceOptions options,
);

class _LlamaDartEngineHandle implements LocalLlmEngineHandle {
  _LlamaDartEngineHandle(this._engine);

  final LlamaEngine _engine;

  static Future<LocalLlmEngineHandle> load(
    LlmModelSpec spec,
    String filePath,
    LocalLlmInferenceOptions options,
  ) async {
    final threads = _recommendedThreads();
    final engine = await LlamaEngine.load(
      LlamaModel(ModelSource.path(filePath)),
      params: ModelParams(
        contextSize: options.contextSize,
        device: ComputeDevice.cpu,
        gpuLayers: 0,
        preferredBackend: GpuBackend.cpu,
        numberOfThreads: threads,
        numberOfThreadsBatch: threads,
        useMmap: true,
        useMlock: false,
      ),
    );
    return _LlamaDartEngineHandle(engine);
  }

  static int _recommendedThreads() {
    final cores = Platform.numberOfProcessors;
    if (Platform.isAndroid) {
      return cores <= 4 ? cores : (cores >= 8 ? 6 : 4);
    }
    return cores <= 4 ? cores : (cores >= 12 ? 8 : 6);
  }

  @override
  Stream<String> generateStream(
    String prompt, {
    required LocalLlmInferenceOptions options,
  }) {
    return _engine.generate(
      prompt,
      params: GenerationParams(
        maxTokens: options.maxTokens,
        temp: options.temperature,
        topP: options.topP,
        topK: options.topK,
        penalty: options.repeatPenalty,
        stopSequences: const ['<|im_end|>', '<|endoftext|>'],
      ),
    );
  }

  @override
  void cancelGeneration() {
    _engine.cancelGeneration();
  }

  @override
  Future<void> dispose() => _engine.dispose();
}

/// Builds a Qwen ChatML prompt while strictly disabling thinking mode:
/// - `Qwen3-4B-Instruct-2507`: natively non-thinking, standard ChatML.
/// - `Qwen3-0.6B`: injects `/no_think` and prefills an empty `<think>\n\n</think>\n`
///   tag so generation starts directly with the answer.
String buildQwenChatMlPrompt({
  required LlmModelSpec spec,
  required List<AiMessage> messages,
  String? systemPrompt,
}) {
  final buf = StringBuffer();
  final baseSystem = (systemPrompt ?? '你是一个简洁、准确的本地离线学习助手。').trim();
  final effectiveSystem = spec.requiresNoThinkDirective
      ? (baseSystem.contains('/no_think')
            ? baseSystem
            : '$baseSystem\n/no_think')
      : baseSystem;

  buf.write('<|im_start|>system\n');
  buf.write(effectiveSystem);
  buf.write('<|im_end|>\n');

  final lastUserIdx = messages.lastIndexWhere((m) => m.role == 'user');
  for (var i = 0; i < messages.length; i++) {
    final msg = messages[i];
    if (msg.role == 'tool') continue;
    final role = msg.role == 'assistant' ? 'assistant' : 'user';
    var content = msg.content.trim();
    if (role == 'user' &&
        spec.requiresNoThinkDirective &&
        i == lastUserIdx &&
        !content.contains('/no_think')) {
      content = '$content /no_think';
    }
    buf.write('<|im_start|>$role\n');
    buf.write(content);
    buf.write('<|im_end|>\n');
  }

  buf.write('<|im_start|>assistant\n');
  if (spec.requiresNoThinkDirective) {
    // Hard-prefill empty think block so Qwen3-0.6B never emits reasoning tokens.
    buf.write('<think>\n\n</think>\n');
  }
  return buf.toString();
}

/// Global singleton runtime manager for local GGUF models.
///
/// Guarantees:
/// 1. At most ONE local model occupies RAM at any moment (disk files remain intact).
/// 2. All load/generate/unload lifecycle transitions are serialized by an async mutex.
/// 3. Switching local model A -> B always disposes A completely BEFORE loading B.
/// 4. Switching back to cloud DeepSeek, 3 minutes of inactivity, or Android
///    `onTrimMemory` / Flutter `didHaveMemoryPressure` automatically unloads RAM.
class LocalLlmRuntimeManager extends ChangeNotifier {
  LocalLlmRuntimeManager({
    LocalModelManager? modelManager,
    LocalLlmEngineLoader? engineLoader,
    this.idleTimeout = const Duration(minutes: 3),
    this.defaultOptions = const LocalLlmInferenceOptions(),
  }) : _modelManager = modelManager ?? LocalModelManager.instance,
       _engineLoader = engineLoader ?? _LlamaDartEngineHandle.load;

  static final LocalLlmRuntimeManager instance = LocalLlmRuntimeManager();

  final LocalModelManager _modelManager;
  final LocalLlmEngineLoader _engineLoader;
  final Duration idleTimeout;
  final LocalLlmInferenceOptions defaultOptions;

  static const _systemChannel = MethodChannel('app.recording/system');
  bool _disposed = false;
  Future<void> _mutexTail = Future<void>.value();

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _checkAndroidMemoryHeadroom(LlmModelSpec spec, String filePath) async {
    if (!Platform.isAndroid || Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    try {
      final raw = await _systemChannel.invokeMethod<Map<Object?, Object?>>(
        'memoryInfo',
      );
      if (raw == null || raw.isEmpty) return;
      final availMem = (raw['availMem'] as num?)?.toInt() ?? 0;
      final lowMemory = raw['lowMemory'] == true;
      if (availMem <= 0) return;
      final fileSize = await File(filePath).length();
      // Require at least ~1.1x model file + 320 MB headroom for KV cache & runtime
      // so Android LMK does not kill the whole app mid-load.
      final needed = (fileSize * 1.1).round() + 320 * 1024 * 1024;
      if (lowMemory || availMem < needed) {
        final availMb = (availMem / (1024 * 1024)).round();
        final needMb = (needed / (1024 * 1024)).round();
        throw StateError(
          '当前设备可用运存约 ${availMb}MB，不足以安全加载 ${spec.displayName}（建议至少 ${needMb}MB 可用运存），已自动拦截加载以防止闪退。建议切换轻量模型或云端 DeepSeek。',
        );
      }
    } on MissingPluginException {
      // Test or older host without memoryInfo support.
    } on PlatformException {
      // Best-effort check only.
    }
  }
  LocalLlmEngineHandle? _activeHandle;
  String? _loadedModelId;
  String? _loadingModelId;
  bool _generating = false;
  Timer? _idleTimer;
  int _idleEpoch = 0;

  String? get loadedModelId => _loadedModelId;
  String? get loadingModelId => _loadingModelId;
  bool get isModelLoaded => _activeHandle != null && _loadedModelId != null;
  bool get isGenerating => _generating;

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final prev = _mutexTail;
    final completer = Completer<T>();
    _mutexTail = prev.catchError((Object _) {}).then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  /// Ensures [modelId] is loaded in RAM. If a different local model is resident,
  /// it is disposed FIRST to avoid peak double-RAM allocation.
  Future<void> ensureLoaded(
    String modelId, {
    LocalLlmInferenceOptions? options,
  }) => _synchronized(() => _ensureLoadedLocked(modelId, options: options));

  Future<void> _ensureLoadedLocked(
    String modelId, {
    LocalLlmInferenceOptions? options,
  }) async {
    final spec = LlmModelRegistry.byId(modelId);
    if (spec == null || !spec.isLocal) {
      throw StateError('无效的本地模型标识：$modelId');
    }
    _cancelIdleTimer();

    if (_loadedModelId == modelId && _activeHandle != null) {
      return;
    }

    // Step 1: Always unload previous resident model BEFORE loading the next one.
    if (_activeHandle != null) {
      await _unloadLocked();
    }

    if (!_modelManager.initialized) {
      await _modelManager.refresh();
    }
    final filePath = _modelManager.resolvedFilePath(modelId);
    if (filePath == null || filePath.isEmpty || !await File(filePath).exists()) {
      throw StateError('${spec.displayName} 尚未下载，请先在「设置 -> 本地模型管理」中下载。');
    }

    await _checkAndroidMemoryHeadroom(spec, filePath);

    _loadingModelId = modelId;
    _safeNotify();
    try {
      final effectiveOptions = options ??
          LocalLlmInferenceOptions(
            contextSize: spec.defaultContextSize,
            maxTokens: defaultOptions.maxTokens,
            temperature: defaultOptions.temperature,
            topP: defaultOptions.topP,
            topK: defaultOptions.topK,
            repeatPenalty: defaultOptions.repeatPenalty,
          );
      final handle = await _engineLoader(spec, filePath, effectiveOptions);
      _activeHandle = handle;
      _loadedModelId = modelId;
    } finally {
      _loadingModelId = null;
      _safeNotify();
    }
  }

  /// Streams clean (no-think) completion deltas from local model [modelId].
  Future<void> streamGenerate({
    required String modelId,
    required List<AiMessage> messages,
    required void Function(ChatDelta delta) onDelta,
    String? systemPrompt,
    AiCancelToken? cancelToken,
    LocalLlmInferenceOptions? options,
  }) async {
    final token = cancelToken ?? AiCancelToken();
    if (token.isCancelled) throw const AiRequestCancelled();

    await _synchronized(() async {
      if (token.isCancelled) throw const AiRequestCancelled();
      await _ensureLoadedLocked(modelId, options: options);
      if (token.isCancelled) throw const AiRequestCancelled();

      final handle = _activeHandle;
      final spec = LlmModelRegistry.byId(modelId);
      if (handle == null || spec == null) {
        throw StateError('本地模型引擎未就绪');
      }

      final prompt = buildQwenChatMlPrompt(
        spec: spec,
        messages: messages,
        systemPrompt: systemPrompt,
      );
      final effectiveOptions = options ??
          LocalLlmInferenceOptions(
            contextSize: spec.defaultContextSize,
            maxTokens: defaultOptions.maxTokens,
            temperature: defaultOptions.temperature,
            topP: defaultOptions.topP,
            topK: defaultOptions.topK,
            repeatPenalty: defaultOptions.repeatPenalty,
          );

      _generating = true;
      _cancelIdleTimer();
      notifyListeners();

      final filter = ThinkTagStreamFilter();
      var cancelWired = false;
      token.whenCancelled.then((_) {
        if (cancelWired) {
          try {
            handle.cancelGeneration();
          } catch (_) {}
        }
      });
      cancelWired = true;

      try {
        await for (final rawChunk in handle.generateStream(
          prompt,
          options: effectiveOptions,
        )) {
          if (token.isCancelled) {
            handle.cancelGeneration();
            throw const AiRequestCancelled();
          }
          final clean = filter.add(rawChunk);
          if (clean.isNotEmpty) {
            onDelta(ChatDelta(content: clean));
          }
        }
        if (token.isCancelled) throw const AiRequestCancelled();
        final tail = filter.flush();
        if (tail.isNotEmpty) {
          onDelta(ChatDelta(content: tail));
        }
        onDelta(const ChatDelta(done: true, finishReason: 'stop'));
      } catch (error) {
        if (token.isCancelled) throw const AiRequestCancelled();
        rethrow;
      } finally {
        cancelWired = false;
        _generating = false;
        notifyListeners();
        _armIdleTimer();
      }
    });
  }

  /// Unloads the resident local model from RAM (keeping the `.gguf` file on disk).
  Future<void> unload({String? onlyIfModelId}) {
    if (onlyIfModelId != null &&
        _loadedModelId != onlyIfModelId &&
        _loadingModelId != onlyIfModelId) {
      return Future<void>.value();
    }
    if (_generating) {
      try {
        _activeHandle?.cancelGeneration();
      } catch (_) {}
    }
    return _synchronized(() async {
      if (onlyIfModelId != null && _loadedModelId != onlyIfModelId) {
        return;
      }
      await _unloadLocked();
    });
  }

  /// Called when user switches active model back to cloud DeepSeek.
  Future<void> onSwitchedToCloud() => unload();

  /// Called from Android `onTrimMemory` or Flutter `didHaveMemoryPressure`.
  Future<void> handleMemoryPressure() => unload();

  Future<void> _unloadLocked() async {
    _cancelIdleTimer();
    final handle = _activeHandle;
    _activeHandle = null;
    _loadedModelId = null;
    if (handle != null) {
      try {
        handle.cancelGeneration();
      } catch (_) {}
      try {
        await handle.dispose();
      } catch (_) {}
    }
    _safeNotify();
  }

  void _cancelIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = null;
    _idleEpoch++;
  }

  void _armIdleTimer() {
    _cancelIdleTimer();
    if (_disposed || _activeHandle == null || idleTimeout <= Duration.zero) return;
    final epoch = _idleEpoch;
    _idleTimer = Timer(idleTimeout, () {
      if (_disposed || epoch != _idleEpoch || _generating || _activeHandle == null) return;
      unawaited(unload().catchError((Object _) {}));
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelIdleTimer();
    unawaited(unload().catchError((Object _) {}));
    super.dispose();
  }
}
