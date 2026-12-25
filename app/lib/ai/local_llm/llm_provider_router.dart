import 'dart:async';

import '../agents/agent_account_manager.dart';
import '../agents/agent_models.dart';
import '../anthropic_client.dart';
import '../deepseek_client.dart';
import '../gemini_client.dart';
import '../sse.dart';
import 'llm_model_registry.dart';
import 'local_llm_runtime_manager.dart';
import 'local_model_manager.dart';

/// Unified inference router abstracting desktop/remote CLI agents (AGY & Codex),
/// cloud APIs (DeepSeek, Gemini, OpenAI GPT, Claude), and local Qwen GGUF models
/// behind one consistent streaming interface.
class LlmProviderRouter {
  LlmProviderRouter({
    LocalModelManager? modelManager,
    LocalLlmRuntimeManager? runtimeManager,
    this.agentAccounts,
    this.allowWriteFilesProvider,
    this.cloudClientFactory,
    this.deepSeekClientFactory,
    this.geminiClientFactory,
    this.anthropicClientFactory,
  }) : modelManager = modelManager ?? LocalModelManager.instance,
       runtimeManager = runtimeManager ?? LocalLlmRuntimeManager.instance;

  final LocalModelManager modelManager;
  final LocalLlmRuntimeManager runtimeManager;
  final AgentAccountManager? agentAccounts;
  final bool Function()? allowWriteFilesProvider;
  final DeepSeekClient Function()? cloudClientFactory;
  final DeepSeekClient Function(AiThinkingLevel? thinkingLevel)?
  deepSeekClientFactory;
  final GeminiClient Function(AiThinkingLevel? thinkingLevel)?
  geminiClientFactory;
  final AnthropicClient Function(AiThinkingLevel? thinkingLevel)?
  anthropicClientFactory;

  List<ResolvedLlmModel> availableModels({
    required bool hasCloudApiKey,
    bool hasGeminiApiKey = false,
    bool hasOpenAiApiKey = false,
    bool hasClaudeApiKey = false,
    required String cloudModelName,
    String? openAiModelName,
    String? claudeModelName,
  }) => LlmModelRegistry.availableForQuickSwitch(
    hasCloudApiKey: hasCloudApiKey,
    hasGeminiApiKey: hasGeminiApiKey,
    hasOpenAiApiKey: hasOpenAiApiKey,
    hasClaudeApiKey: hasClaudeApiKey,
    downloadedLocalIds: modelManager.downloadedModelIds,
    agentModels:
        agentAccounts?.availableAgentLlmModels() ?? const <ResolvedLlmModel>[],
    cloudModelName: cloudModelName,
    openAiModelName: openAiModelName,
    claudeModelName: claudeModelName,
  );

  ResolvedLlmModel? resolveActive({
    required String? preferredId,
    required bool hasCloudApiKey,
    bool hasGeminiApiKey = false,
    bool hasOpenAiApiKey = false,
    bool hasClaudeApiKey = false,
    required String cloudModelName,
    String? openAiModelName,
    String? claudeModelName,
  }) => LlmModelRegistry.resolveActive(
    preferredId: preferredId,
    hasCloudApiKey: hasCloudApiKey,
    hasGeminiApiKey: hasGeminiApiKey,
    hasOpenAiApiKey: hasOpenAiApiKey,
    hasClaudeApiKey: hasClaudeApiKey,
    downloadedLocalIds: modelManager.downloadedModelIds,
    agentModels:
        agentAccounts?.availableAgentLlmModels() ?? const <ResolvedLlmModel>[],
    cloudModelName: cloudModelName,
    openAiModelName: openAiModelName,
    claudeModelName: claudeModelName,
  );

  /// Releases local GGUF RAM immediately when switching back to a cloud or desktop agent.
  Future<void> onModelSelected(String modelId) async {
    if (!LlmModelRegistry.isLocalId(modelId)) {
      await runtimeManager.onSwitchedToCloud();
    }
  }

  /// Creates a [DeepSeekClient]-compatible streaming client for any supported
  /// provider (desktop/remote AGY & Codex, Gemini, DeepSeek, OpenAI, Claude, Local Qwen).
  DeepSeekClient createClientFor(
    String providerModelId, {
    LocalLlmInferenceOptions? localOptions,
    AiThinkingLevel? thinkingLevel,
    LlmModelSpec? dynamicSpec,
  }) {
    if (LlmModelRegistry.isAgentId(providerModelId)) {
      final manager = agentAccounts;
      if (manager == null) {
        throw StateError('智能体连接管理器尚未初始化');
      }
      final clamped = LlmModelRegistry.clampThinkingLevel(
        providerModelId,
        thinkingLevel,
        dynamicSpec: dynamicSpec,
      );
      return RoutedAgentClient(
        modelId: providerModelId,
        accountManager: manager,
        thinkingLevel: clamped,
        allowWriteFilesProvider: allowWriteFilesProvider,
      );
    }
    if (LlmModelRegistry.isLocalId(providerModelId)) {
      return RoutedLocalLlmClient(
        modelId: providerModelId,
        runtimeManager: runtimeManager,
        options: localOptions,
      );
    }
    final clamped = LlmModelRegistry.clampThinkingLevel(
      providerModelId,
      thinkingLevel,
      dynamicSpec: dynamicSpec,
    );
    if (LlmModelRegistry.isGeminiId(providerModelId)) {
      return geminiClientFactory?.call(clamped) ??
          GeminiClient(thinkingLevel: clamped);
    }
    if (LlmModelRegistry.isClaudeApiId(providerModelId)) {
      return anthropicClientFactory?.call(clamped) ??
          AnthropicClient(thinkingLevel: clamped);
    }
    if (LlmModelRegistry.isOpenAiApiId(providerModelId)) {
      return DeepSeekClient(thinkingLevel: clamped);
    }
    if (deepSeekClientFactory != null) {
      return deepSeekClientFactory!(clamped);
    }
    if (cloudClientFactory != null) {
      return cloudClientFactory!();
    }
    return DeepSeekClient(thinkingLevel: clamped);
  }

  /// Unified streaming chat/generation entry point.
  Future<void> streamChat({
    required String providerModelId,
    required String cloudBaseUrl,
    required String cloudApiKey,
    required String cloudModelName,
    String geminiBaseUrl = geminiOfficialBaseUrl,
    String? geminiApiKey,
    String openAiBaseUrl = openaiOfficialBaseUrl,
    String? openAiApiKey,
    String openAiModelName = openaiDefaultApiModel,
    String claudeBaseUrl = claudeOfficialBaseUrl,
    String? claudeApiKey,
    String claudeModelName = claudeDefaultApiModel,
    AiThinkingLevel? thinkingLevel,
    LlmModelSpec? dynamicSpec,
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

    if (LlmModelRegistry.isAgentId(providerModelId)) {
      final client = createClientFor(
        providerModelId,
        thinkingLevel: thinkingLevel,
        dynamicSpec: dynamicSpec,
      );
      try {
        await client.stream(
          baseUrl: '',
          apiKey: '',
          model: providerModelId,
          messages: messages,
          systemPrompt: systemPrompt,
          cancelToken: cancelToken,
          onDelta: onDelta,
        );
      } finally {
        client.close();
      }
      return;
    }

    final isGemini = LlmModelRegistry.isGeminiId(providerModelId);
    final isOpenAi = LlmModelRegistry.isOpenAiApiId(providerModelId);
    final isClaude = LlmModelRegistry.isClaudeApiId(providerModelId);
    final spec = LlmModelRegistry.byId(providerModelId);

    final effectiveBaseUrl = isGemini
        ? geminiBaseUrl
        : isOpenAi
        ? openAiBaseUrl
        : isClaude
        ? claudeBaseUrl
        : cloudBaseUrl;
    final effectiveKey = isGemini
        ? (geminiApiKey ?? cloudApiKey)
        : isOpenAi
        ? (openAiApiKey ?? '')
        : isClaude
        ? (claudeApiKey ?? '')
        : cloudApiKey;
    final effectiveModel = isOpenAi
        ? (openAiModelName.trim().isNotEmpty
              ? openAiModelName.trim()
              : openaiDefaultApiModel)
        : isClaude
        ? (claudeModelName.trim().isNotEmpty
              ? claudeModelName.trim()
              : claudeDefaultApiModel)
        : ((spec != null && spec.apiModelId.isNotEmpty)
              ? spec.apiModelId
              : cloudModelName);

    final client = createClientFor(
      providerModelId,
      localOptions: localOptions,
      thinkingLevel: thinkingLevel,
      dynamicSpec: dynamicSpec,
    );
    try {
      if (tools != null && tools.isNotEmpty) {
        await client.streamWithTools(
          baseUrl: effectiveBaseUrl,
          apiKey: effectiveKey,
          model: effectiveModel,
          messages: messages,
          tools: tools,
          systemPrompt: systemPrompt,
          cancelToken: cancelToken,
          onDelta: onDelta,
        );
      } else {
        await client.stream(
          baseUrl: effectiveBaseUrl,
          apiKey: effectiveKey,
          model: effectiveModel,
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
    String geminiBaseUrl = geminiOfficialBaseUrl,
    String? geminiApiKey,
    String openAiBaseUrl = openaiOfficialBaseUrl,
    String? openAiApiKey,
    String openAiModelName = openaiDefaultApiModel,
    String claudeBaseUrl = claudeOfficialBaseUrl,
    String? claudeApiKey,
    String claudeModelName = claudeDefaultApiModel,
    AiThinkingLevel? thinkingLevel,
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
      geminiBaseUrl: geminiBaseUrl,
      geminiApiKey: geminiApiKey,
      openAiBaseUrl: openAiBaseUrl,
      openAiApiKey: openAiApiKey,
      openAiModelName: openAiModelName,
      claudeBaseUrl: claudeBaseUrl,
      claudeApiKey: claudeApiKey,
      claudeModelName: claudeModelName,
      thinkingLevel: thinkingLevel,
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

/// Drop-in [DeepSeekClient] adapter for desktop/remote AGY & Codex CLI agents.
class RoutedAgentClient extends DeepSeekClient {
  RoutedAgentClient({
    required this.modelId,
    required this.accountManager,
    super.thinkingLevel,
    this.allowWriteFilesProvider,
  });

  final String modelId;
  final AgentAccountManager accountManager;
  final bool Function()? allowWriteFilesProvider;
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
      final resolved = accountManager.resolveAgentModel(modelId);
      if (resolved == null) {
        final parsed = ParsedAgentModelRef.tryParse(modelId);
        throw StateError(
          parsed?.isRemote == true
              ? '电脑端智能体当前离线或未就绪，请检查电脑状态或切换至 DeepSeek API。'
              : '未找到对应的本机智能体账号或模型，请在设置中刷新。',
        );
      }

      final allowWrite = allowWriteFilesProvider?.call() ?? false;
      if (resolved.remoteNode == null) {
        await accountManager.adapter.streamChat(
          account: resolved.account,
          model: resolved.model,
          messages: messages,
          systemPrompt: systemPrompt,
          thinkingLevel: thinkingLevel,
          allowWriteFiles: allowWrite,
          cancelToken: token,
          onDelta: onDelta,
        );
      } else {
        final node = resolved.remoteNode!;
        final authToken =
            (await accountManager.readRemoteNodeToken(node.id)) ?? '';
        await accountManager.bridgeClient.streamChat(
          node: node,
          authToken: authToken,
          engine: resolved.account.engine,
          accountId: resolved.account.id,
          modelSlug: resolved.model.slug,
          messages: messages,
          systemPrompt: systemPrompt,
          thinkingLevel: thinkingLevel,
          allowWriteFilesOverride: allowWrite,
          cancelToken: token,
          onDelta: onDelta,
        );
      }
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

/// Drop-in [DeepSeekClient] adapter for local Qwen GGUF models so existing
/// pipelines work seamlessly with zero breaking changes.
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
