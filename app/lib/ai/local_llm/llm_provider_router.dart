import 'dart:async';

import '../deepseek_client.dart';
import '../sse.dart';
import 'llm_model_registry.dart';
import 'local_llm_runtime_manager.dart';
import 'local_model_manager.dart';

/// Unified inference router abstracting cloud DeepSeek API and local on-device
/// Qwen GGUF models behind one consistent streaming/text interface.
class LlmProviderRouter {
  LlmProviderRouter({
    LocalModelManager? modelManager,
    LocalLlmRuntimeManager? runtimeManager,
    this.cloudClientFactory,
  }) : modelManager = modelManager ?? LocalModelManager.instance,
       runtimeManager = runtimeManager ?? LocalLlmRuntimeManager.instance;

  final LocalModelManager modelManager;
  final LocalLlmRuntimeManager runtimeManager;
  final DeepSeekClient Function()? cloudClientFactory;

  List<ResolvedLlmModel> availableModels({
    required bool hasCloudApiKey,
    required String cloudModelName,
  }) => LlmModelRegistry.availableForQuickSwitch(
    hasCloudApiKey: hasCloudApiKey,
    downloadedLocalIds: modelManager.downloadedModelIds,
    cloudModelName: cloudModelName,
  );

  ResolvedLlmModel? resolveActive({
    required String? preferredId,
    required bool hasCloudApiKey,
    required String cloudModelName,
  }) => LlmModelRegistry.resolveActive(
    preferredId: preferredId,
    hasCloudApiKey: hasCloudApiKey,
    downloadedLocalIds: modelManager.downloadedModelIds,
    cloudModelName: cloudModelName,
  );

  /// Notifies the runtime when the user changes active model selection.
  /// Switching back to cloud DeepSeek releases local RAM immediately.
  Future<void> onModelSelected(String modelId) async {
    if (!LlmModelRegistry.isLocalId(modelId)) {
      await runtimeManager.onSwitchedToCloud();
    }
  }

  /// Creates a [DeepSeekClient]-compatible client that routes calls to either
  /// cloud DeepSeek or local Qwen based on [providerModelId].
  DeepSeekClient createClientFor(
    String providerModelId, {
    LocalLlmInferenceOptions? localOptions,
  }) {
    if (LlmModelRegistry.isLocalId(providerModelId)) {
      return RoutedLocalLlmClient(
        modelId: providerModelId,
        runtimeManager: runtimeManager,
        options: localOptions,
      );
    }
    return cloudClientFactory?.call() ?? DeepSeekClient();
  }

  /// Unified streaming chat/generation entry point.
  Future<void> streamChat({
    required String providerModelId,
    required String cloudBaseUrl,
    required String cloudApiKey,
    required String cloudModelName,
    required List<AiMessage> messages,
    required void Function(ChatDelta delta) onDelta,
    String? systemPrompt,
    List<Map<String, dynamic>>? tools,
    AiCancelToken? cancelToken,
    LocalLlmInferenceOptions? localOptions,
  }) async {
    if (LlmModelRegistry.isLocalId(providerModelId)) {
      await runtimeManager.streamGenerate(
        modelId: providerModelId,
        messages: messages,
        onDelta: onDelta,
        systemPrompt: systemPrompt,
        cancelToken: cancelToken,
        options: localOptions,
      );
      return;
    }
    final client = cloudClientFactory?.call() ?? DeepSeekClient();
    try {
      if (tools != null && tools.isNotEmpty) {
        await client.streamWithTools(
          baseUrl: cloudBaseUrl,
          apiKey: cloudApiKey,
          model: cloudModelName,
          messages: messages,
          tools: tools,
          systemPrompt: systemPrompt,
          cancelToken: cancelToken,
          onDelta: onDelta,
        );
      } else {
        await client.stream(
          baseUrl: cloudBaseUrl,
          apiKey: cloudApiKey,
          model: cloudModelName,
          messages: messages,
          systemPrompt: systemPrompt,
          cancelToken: cancelToken,
          onDelta: onDelta,
        );
      }
    } finally {
      client.close();
    }
  }

  /// Unified non-streaming convenience helper returning the final clean text.
  Future<String> completeText({
    required String providerModelId,
    required String cloudBaseUrl,
    required String cloudApiKey,
    required String cloudModelName,
    required List<AiMessage> messages,
    String? systemPrompt,
    AiCancelToken? cancelToken,
    LocalLlmInferenceOptions? localOptions,
  }) async {
    final buffer = StringBuffer();
    await streamChat(
      providerModelId: providerModelId,
      cloudBaseUrl: cloudBaseUrl,
      cloudApiKey: cloudApiKey,
      cloudModelName: cloudModelName,
      messages: messages,
      systemPrompt: systemPrompt,
      cancelToken: cancelToken,
      localOptions: localOptions,
      onDelta: (delta) {
        if (delta.content.isNotEmpty) buffer.write(delta.content);
      },
    );
    return buffer.toString();
  }
}

/// Drop-in [DeepSeekClient] adapter for local Qwen GGUF models so existing
/// Knowledge Base pipelines (`AiKbExtractor`, `ChapterFeynmanAssessor`,
/// `ChapterQuizGenerator`) work seamlessly with zero breaking changes.
class RoutedLocalLlmClient extends DeepSeekClient {
  RoutedLocalLlmClient({
    required this.modelId,
    LocalLlmRuntimeManager? runtimeManager,
    this.options,
  }) : _runtime = runtimeManager ?? LocalLlmRuntimeManager.instance;

  final String modelId;
  final LocalLlmRuntimeManager _runtime;
  final LocalLlmInferenceOptions? options;
  final Set<AiCancelToken> _activeTokens = {};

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
    final token = cancelToken ?? AiCancelToken();
    _activeTokens.add(token);
    try {
      await _runtime.streamGenerate(
        modelId: modelId,
        messages: messages,
        onDelta: onDelta,
        systemPrompt: systemPrompt,
        cancelToken: token,
        options: options,
      );
    } finally {
      _activeTokens.remove(token);
    }
  }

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
  }) => stream(
    baseUrl: baseUrl,
    apiKey: apiKey,
    model: model,
    messages: messages,
    onDelta: onDelta,
    systemPrompt: systemPrompt,
    cancelToken: cancelToken,
  );

  @override
  void stop() {
    for (final token in _activeTokens.toList()) {
      token.cancel();
    }
    super.stop();
  }
}
