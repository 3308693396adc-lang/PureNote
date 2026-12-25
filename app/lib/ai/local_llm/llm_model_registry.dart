import 'package:flutter/foundation.dart';

/// Built-in model identifiers.
const String geminiHeliumModelId = 'gemini_helium';
const String geminiNeonModelId = 'gemini_neon';
const String geminiCarbonModelId = 'gemini_carbon';
const String deepseekCloudModelId = 'deepseek_cloud';
const String openaiApiModelId = 'openai_gpt_api';
const String claudeApiModelId = 'claude_api';
const String qwen306bLocalModelId = 'qwen3_0_6b_local';
const String qwen34bLocalModelId = 'qwen3_4b_local';

/// Official API model identifiers & default base URLs.
const String geminiHeliumApiModel = 'gemini-helium';
const String geminiNeonApiModel = 'gemini-4-neon';
const String geminiCarbonApiModel = 'gemini-4-carbon';
const String geminiOfficialBaseUrl = 'https://generativelanguage.googleapis.com';
const String openaiOfficialBaseUrl = 'https://api.openai.com/v1';
const String openaiDefaultApiModel = 'gpt-5.4';
const String claudeOfficialBaseUrl = 'https://api.anthropic.com';
const String claudeDefaultApiModel = 'claude-sonnet-4-5';

/// Default quick-action configuration (translation, polishing, etc.).
const String defaultQuickActionModelId = geminiHeliumModelId;
const AiThinkingLevel defaultQuickActionThinkingLevel = AiThinkingLevel.minimal;

enum AiBrand {
  gemini,
  deepseek,
  openai,
  claude,
  qwen,
}

enum LlmProviderKind {
  cloudGemini,
  cloudDeepSeek,
  cloudOpenAi,
  cloudClaude,
  agentAgy,
  agentCodex,
  localLlamaCpp,
}

/// Real thinking depth levels across supported providers & CLI agents:
/// - Gemini API (`gemini-helium` / `gemini-4-neon` / `gemini-4-carbon`)
/// - AGY CLI (`gemini-*` / `claude-*` via `agy`)
/// - Codex CLI (`gpt-*` via `codex`, supporting up to `ultra`)
/// - DeepSeek API (`none`, `low`, `high`, `max`)
/// - OpenAI GPT API (`low`, `medium`, `high`, `xhigh`)
/// - Claude API (`none`, `low`, `medium`, `high`)
/// - Local Qwen: non-thinking only (no levels exposed)
enum AiThinkingLevel {
  none('none'),
  minimal('minimal'),
  low('low'),
  medium('medium'),
  high('high'),
  xhigh('xhigh'),
  max('max'),
  ultra('ultra');

  const AiThinkingLevel(this.wireValue);

  final String wireValue;

  /// Uppercase enum value accepted by Gemini `generationConfig.thinkingConfig.thinkingLevel`.
  String? get geminiWireValue => switch (this) {
    AiThinkingLevel.minimal => 'MINIMAL',
    AiThinkingLevel.low => 'LOW',
    AiThinkingLevel.medium => 'MEDIUM',
    AiThinkingLevel.high => 'HIGH',
    AiThinkingLevel.xhigh => 'XHIGH',
    AiThinkingLevel.none ||
    AiThinkingLevel.max ||
    AiThinkingLevel.ultra => null,
  };

  /// `reasoning_effort` value accepted by DeepSeek / OpenAI Chat Completions API.
  String? get deepSeekEffort => switch (this) {
    AiThinkingLevel.low => 'low',
    AiThinkingLevel.medium => 'medium',
    AiThinkingLevel.high => 'high',
    AiThinkingLevel.xhigh => 'xhigh',
    AiThinkingLevel.max => 'max',
    AiThinkingLevel.ultra => 'ultra',
    _ => null,
  };

  bool get deepSeekThinkingEnabled => this != AiThinkingLevel.none;

  String label({required bool zh, bool compact = false}) {
    if (!zh) {
      return switch (this) {
        AiThinkingLevel.none => 'Off',
        AiThinkingLevel.minimal => compact ? 'Min' : 'Minimal',
        AiThinkingLevel.low => 'Low',
        AiThinkingLevel.medium => compact ? 'Med' : 'Medium',
        AiThinkingLevel.high => 'High',
        AiThinkingLevel.xhigh => 'XHigh',
        AiThinkingLevel.max => 'Max',
        AiThinkingLevel.ultra => 'Ultra',
      };
    }
    return switch (this) {
      AiThinkingLevel.none => compact ? '关闭' : '关闭思考',
      AiThinkingLevel.minimal => '最低',
      AiThinkingLevel.low => '低',
      AiThinkingLevel.medium => '中',
      AiThinkingLevel.high => '高',
      AiThinkingLevel.xhigh => '极高',
      AiThinkingLevel.max => '最高',
      AiThinkingLevel.ultra => '超限',
    };
  }

  /// Concise label shown directly inside the floating thinking capsule.
  String pillLabel({required bool zh, bool compact = false}) {
    if (!zh) {
      return switch (this) {
        AiThinkingLevel.none => compact ? 'Off' : 'No Think',
        AiThinkingLevel.minimal => compact ? 'Min' : 'Minimal',
        AiThinkingLevel.low => 'Low',
        AiThinkingLevel.medium => compact ? 'Med' : 'Medium',
        AiThinkingLevel.high => 'High',
        AiThinkingLevel.xhigh => 'XHigh',
        AiThinkingLevel.max => 'Max',
        AiThinkingLevel.ultra => 'Ultra',
      };
    }
    if (compact) {
      return switch (this) {
        AiThinkingLevel.none => '无思考',
        AiThinkingLevel.minimal => '最低',
        AiThinkingLevel.low => '低',
        AiThinkingLevel.medium => '中',
        AiThinkingLevel.high => '高',
        AiThinkingLevel.xhigh => '极高',
        AiThinkingLevel.max => '最高',
        AiThinkingLevel.ultra => '超限',
      };
    }
    return switch (this) {
      AiThinkingLevel.none => '无思考',
      AiThinkingLevel.minimal => '最低思考',
      AiThinkingLevel.low => '低思考',
      AiThinkingLevel.medium => '中思考',
      AiThinkingLevel.high => '高思考',
      AiThinkingLevel.xhigh => '极高思考',
      AiThinkingLevel.max => '最高思考',
      AiThinkingLevel.ultra => '超限思考',
    };
  }

  static AiThinkingLevel? parse(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    if (normalized.isEmpty) return null;
    for (final level in values) {
      if (level.wireValue == normalized) return level;
    }
    if (normalized == 'disabled' || normalized == 'off') {
      return AiThinkingLevel.none;
    }
    if (normalized == 'med') return AiThinkingLevel.medium;
    if (normalized == 'extra_high') return AiThinkingLevel.xhigh;
    return null;
  }
}

/// Structured specification for a cloud, desktop-agent, or local LLM option.
@immutable
class LlmModelSpec {
  const LlmModelSpec({
    required this.id,
    required this.displayName,
    required this.shortBadge,
    required this.providerKind,
    required this.description,
    this.compactName = '',
    this.apiModelId = '',
    this.brand,
    this.supportedThinkingLevels = const [],
    this.defaultThinkingLevel,
    this.supportsVision = false,
    this.fileName = '',
    this.expectedBytes = 0,
    this.expectedSha256 = '',
    this.primaryUrl = '',
    this.fallbackUrls = const [],
    this.requiresNoThinkDirective = false,
    this.defaultContextSize = 4096,
    this.recommendedRamGb = 0,
  });

  final String id;
  final String displayName;
  final String shortBadge;
  final LlmProviderKind providerKind;
  final String description;
  final String compactName;
  final String apiModelId;
  final AiBrand? brand;
  final List<AiThinkingLevel> supportedThinkingLevels;
  final AiThinkingLevel? defaultThinkingLevel;
  final bool supportsVision;

  final String fileName;
  final int expectedBytes;
  final String expectedSha256;
  final String primaryUrl;
  final List<String> fallbackUrls;
  final bool requiresNoThinkDirective;
  final int defaultContextSize;
  final int recommendedRamGb;

  AiBrand get effectiveBrand =>
      brand ??
      switch (providerKind) {
        LlmProviderKind.cloudGemini || LlmProviderKind.agentAgy => AiBrand.gemini,
        LlmProviderKind.cloudDeepSeek => AiBrand.deepseek,
        LlmProviderKind.cloudOpenAi || LlmProviderKind.agentCodex => AiBrand.openai,
        LlmProviderKind.cloudClaude => AiBrand.claude,
        LlmProviderKind.localLlamaCpp => AiBrand.qwen,
      };

  String get pillName => compactName.isNotEmpty ? compactName : displayName;

  bool get isLocal => providerKind == LlmProviderKind.localLlamaCpp;
  bool get isAgent =>
      providerKind == LlmProviderKind.agentAgy ||
      providerKind == LlmProviderKind.agentCodex;
  bool get isCloud => !isLocal && !isAgent;
  bool get isGemini => providerKind == LlmProviderKind.cloudGemini;
  bool get isDeepSeek => providerKind == LlmProviderKind.cloudDeepSeek;
  bool get isOpenAiApi => providerKind == LlmProviderKind.cloudOpenAi;
  bool get isClaudeApi => providerKind == LlmProviderKind.cloudClaude;
  bool get supportsThinking => supportedThinkingLevels.isNotEmpty;

  List<String> get allDownloadUrls => [
    if (primaryUrl.isNotEmpty) primaryUrl,
    ...fallbackUrls.where((u) => u.isNotEmpty),
  ];

  String get sizeLabel {
    if (expectedBytes <= 0) return isAgent ? '智能体' : '云端';
    const gb = 1024 * 1024 * 1024;
    const mb = 1024 * 1024;
    if (expectedBytes >= gb) {
      return '${(expectedBytes / gb).toStringAsFixed(2)} GB';
    }
    return '${(expectedBytes / mb).round()} MB';
  }
}

/// Active resolved model descriptor used for routing and provenance tagging.
@immutable
class ResolvedLlmModel {
  const ResolvedLlmModel({
    required this.id,
    required this.label,
    required this.spec,
    this.cloudApiModelName = '',
    this.accountId = '',
    this.accountAlias = '',
    this.remoteNodeId = '',
    this.remoteNodeName = '',
  });

  final String id;
  final String label;
  final LlmModelSpec spec;
  final String cloudApiModelName;
  final String accountId;
  final String accountAlias;
  final String remoteNodeId;
  final String remoteNodeName;

  bool get isLocal => spec.isLocal;
  bool get isAgent => spec.isAgent;
  bool get isRemoteAgent => isAgent && remoteNodeId.isNotEmpty;
  bool get isCloud => spec.isCloud;
  bool get isGemini => spec.isGemini;
  bool get isDeepSeek => spec.isDeepSeek;
  bool get isOpenAiApi => spec.isOpenAiApi;
  bool get isClaudeApi => spec.isClaudeApi;
  AiBrand get brand => spec.effectiveBrand;
  String get pillLabel => spec.pillName;
  String get effectiveApiModel =>
      spec.apiModelId.isNotEmpty ? spec.apiModelId : cloudApiModelName;
}

/// Resolved execution target for quick AI actions (translation, polishing, etc.).
@immutable
class ResolvedQuickAiTarget {
  const ResolvedQuickAiTarget({
    required this.model,
    required this.thinkingLevel,
    required this.ready,
    this.missingKeyProvider,
  });

  final ResolvedLlmModel model;
  final AiThinkingLevel? thinkingLevel;
  final bool ready;
  final LlmProviderKind? missingKeyProvider;
}

/// Registry containing Gemini/DeepSeek/OpenAI/Claude cloud APIs and local Qwen models.
/// Desktop/remote AGY & Codex models are registered dynamically via `AgentAccountManager`.
abstract final class LlmModelRegistry {
  static const LlmModelSpec geminiHelium = LlmModelSpec(
    id: geminiHeliumModelId,
    displayName: 'Gemini Helium',
    compactName: 'Helium',
    shortBadge: 'Gemini',
    providerKind: LlmProviderKind.cloudGemini,
    brand: AiBrand.gemini,
    apiModelId: geminiHeliumApiModel,
    description: 'Gemini 官方高速轻量模型（gemini-helium）',
    supportedThinkingLevels: [
      AiThinkingLevel.minimal,
      AiThinkingLevel.low,
      AiThinkingLevel.medium,
      AiThinkingLevel.high,
      AiThinkingLevel.xhigh,
    ],
    defaultThinkingLevel: AiThinkingLevel.high,
    supportsVision: true,
  );

  static const LlmModelSpec geminiNeon = LlmModelSpec(
    id: geminiNeonModelId,
    displayName: 'Gemini Neon',
    compactName: 'Neon',
    shortBadge: 'Gemini',
    providerKind: LlmProviderKind.cloudGemini,
    brand: AiBrand.gemini,
    apiModelId: geminiNeonApiModel,
    description: 'Gemini 官方前沿推理模型（gemini-4-neon）',
    supportedThinkingLevels: [
      AiThinkingLevel.low,
      AiThinkingLevel.medium,
      AiThinkingLevel.high,
      AiThinkingLevel.xhigh,
    ],
    defaultThinkingLevel: AiThinkingLevel.high,
    supportsVision: true,
  );

  static const LlmModelSpec geminiCarbon = LlmModelSpec(
    id: geminiCarbonModelId,
    displayName: 'Gemini Carbon',
    compactName: 'Carbon',
    shortBadge: 'Gemini',
    providerKind: LlmProviderKind.cloudGemini,
    brand: AiBrand.gemini,
    apiModelId: geminiCarbonApiModel,
    description: 'Gemini 官方旗舰深度推理模型（gemini-4-carbon）',
    supportedThinkingLevels: [
      AiThinkingLevel.low,
      AiThinkingLevel.medium,
      AiThinkingLevel.high,
    ],
    defaultThinkingLevel: AiThinkingLevel.medium,
    supportsVision: true,
  );

  static const LlmModelSpec deepSeekCloud = LlmModelSpec(
    id: deepseekCloudModelId,
    displayName: 'DeepSeek',
    compactName: 'DeepSeek',
    shortBadge: '云端',
    providerKind: LlmProviderKind.cloudDeepSeek,
    brand: AiBrand.deepseek,
    description: '云端 DeepSeek API，支持长上下文、完整工具调用与双模推理',
    supportedThinkingLevels: [
      AiThinkingLevel.none,
      AiThinkingLevel.low,
      AiThinkingLevel.high,
      AiThinkingLevel.max,
    ],
    defaultThinkingLevel: AiThinkingLevel.none,
  );

  static const LlmModelSpec openAiCloud = LlmModelSpec(
    id: openaiApiModelId,
    displayName: 'GPT API',
    compactName: 'GPT',
    shortBadge: 'OpenAI',
    providerKind: LlmProviderKind.cloudOpenAi,
    brand: AiBrand.openai,
    apiModelId: openaiDefaultApiModel,
    description: 'OpenAI / 兼容 GPT API',
    supportedThinkingLevels: [
      AiThinkingLevel.low,
      AiThinkingLevel.medium,
      AiThinkingLevel.high,
      AiThinkingLevel.xhigh,
    ],
    defaultThinkingLevel: AiThinkingLevel.medium,
    supportsVision: true,
  );

  static const LlmModelSpec claudeCloud = LlmModelSpec(
    id: claudeApiModelId,
    displayName: 'Claude API',
    compactName: 'Claude',
    shortBadge: 'Anthropic',
    providerKind: LlmProviderKind.cloudClaude,
    brand: AiBrand.claude,
    apiModelId: claudeDefaultApiModel,
    description: 'Anthropic Claude API',
    supportedThinkingLevels: [
      AiThinkingLevel.none,
      AiThinkingLevel.low,
      AiThinkingLevel.medium,
      AiThinkingLevel.high,
    ],
    defaultThinkingLevel: AiThinkingLevel.medium,
    supportsVision: true,
  );

  static const LlmModelSpec qwen306bLocal = LlmModelSpec(
    id: qwen306bLocalModelId,
    displayName: 'Qwen3-0.6B (本地)',
    compactName: 'Qwen3-0.6B',
    shortBadge: '0.6B · 轻量',
    providerKind: LlmProviderKind.localLlamaCpp,
    brand: AiBrand.qwen,
    description: '本地轻量离线档（Q8_0，约 610 MB），适配小运存机型，零思考直出',
    fileName: 'Qwen3-0.6B-Q8_0.gguf',
    expectedBytes: 639446688,
    expectedSha256:
        '9465e63a22add5354d9bb4b99e90117043c7124007664907259bd16d043bb031',
    primaryUrl:
        'https://www.modelscope.cn/api/v1/models/Qwen/Qwen3-0.6B-GGUF/repo?Revision=master&FilePath=Qwen3-0.6B-Q8_0.gguf',
    fallbackUrls: [
      'https://hf-mirror.com/Qwen/Qwen3-0.6B-GGUF/resolve/main/Qwen3-0.6B-Q8_0.gguf',
    ],
    requiresNoThinkDirective: true,
    defaultContextSize: 4096,
    recommendedRamGb: 4,
  );

  static const LlmModelSpec qwen34bLocal = LlmModelSpec(
    id: qwen34bLocalModelId,
    displayName: 'Qwen3-4B (本地)',
    compactName: 'Qwen3-4B',
    shortBadge: '4B · 主力',
    providerKind: LlmProviderKind.localLlamaCpp,
    brand: AiBrand.qwen,
    description:
        '本地主力离线档（Qwen3-4B-Instruct-2507 Q4_K_M，约 2.33 GB），原生无思考直出，适配 12GB 运存机型',
    fileName: 'Qwen3-4B-Instruct-2507-Q4_K_M.gguf',
    expectedBytes: 2497281120,
    expectedSha256:
        '3605803b982cb64aead44f6c1b2ae36e3acdb41d8e46c8a94c6533bc4c67e597',
    primaryUrl:
        'https://www.modelscope.cn/api/v1/models/unsloth/Qwen3-4B-Instruct-2507-GGUF/repo?Revision=master&FilePath=Qwen3-4B-Instruct-2507-Q4_K_M.gguf',
    fallbackUrls: [
      'https://hf-mirror.com/unsloth/Qwen3-4B-Instruct-2507-GGUF/resolve/main/Qwen3-4B-Instruct-2507-Q4_K_M.gguf',
    ],
    requiresNoThinkDirective: false,
    defaultContextSize: 4096,
    recommendedRamGb: 12,
  );

  static const List<LlmModelSpec> geminiModels = [
    geminiHelium,
    geminiNeon,
    geminiCarbon,
  ];

  static const List<LlmModelSpec> cloudModels = [
    geminiHelium,
    geminiNeon,
    geminiCarbon,
    deepSeekCloud,
    openAiCloud,
    claudeCloud,
  ];

  static const List<LlmModelSpec> extendedCloudApiModels = [
    openAiCloud,
    claudeCloud,
  ];

  static const List<LlmModelSpec> localModels = [
    qwen306bLocal,
    qwen34bLocal,
  ];

  static const List<LlmModelSpec> all = [
    geminiHelium,
    geminiNeon,
    geminiCarbon,
    deepSeekCloud,
    qwen306bLocal,
    qwen34bLocal,
  ];

  static const List<LlmModelSpec> allKnown = [
    ...all,
    ...extendedCloudApiModels,
  ];

  static LlmModelSpec? byId(String? id) {
    final clean = (id ?? '').trim();
    if (clean.isEmpty) return null;
    for (final spec in allKnown) {
      if (spec.id == clean ||
          (spec.apiModelId.isNotEmpty && spec.apiModelId == clean)) {
        return spec;
      }
    }
    return null;
  }

  static bool isLocalId(String? id) => byId(id)?.isLocal ?? false;
  static bool isGeminiId(String? id) => byId(id)?.isGemini ?? false;
  static bool isDeepSeekId(String? id) => byId(id)?.isDeepSeek ?? false;
  static bool isOpenAiApiId(String? id) => byId(id)?.isOpenAiApi ?? false;
  static bool isClaudeApiId(String? id) => byId(id)?.isClaudeApi ?? false;
  static bool isAgentId(String? id) => (id ?? '').trim().startsWith('agent:');

  static AiBrand brandForModelId(String? modelId, {String? fallbackLabel}) {
    final spec = byId(modelId);
    if (spec != null) return spec.effectiveBrand;
    final probe = '${modelId ?? ''} ${fallbackLabel ?? ''}'.toLowerCase();
    // Crucial rule: Claude models (including Claude inside AGY) use the Claude icon!
    if (probe.contains('claude') ||
        probe.contains('opus') ||
        probe.contains('sonnet') ||
        probe.contains('haiku')) {
      return AiBrand.claude;
    }
    if (probe.contains('codex') ||
        probe.contains('gpt') ||
        probe.contains('openai') ||
        probe.contains('o3') ||
        probe.contains('o4')) {
      return AiBrand.openai;
    }
    if (probe.contains('gemini') ||
        probe.contains('helium') ||
        probe.contains('neon') ||
        probe.contains('carbon') ||
        probe.contains('hydrogen') ||
        probe.contains('orchestrator') ||
        probe.contains('agy')) {
      return AiBrand.gemini;
    }
    if (probe.contains('qwen')) return AiBrand.qwen;
    return AiBrand.deepseek;
  }

  static List<AiThinkingLevel> supportedThinkingLevelsFor(
    String? modelId, {
    LlmModelSpec? dynamicSpec,
  }) {
    if (dynamicSpec != null) return dynamicSpec.supportedThinkingLevels;
    return byId(modelId)?.supportedThinkingLevels ?? const [];
  }

  static bool supportsThinkingFor(
    String? modelId, {
    LlmModelSpec? dynamicSpec,
  }) => supportedThinkingLevelsFor(modelId, dynamicSpec: dynamicSpec).isNotEmpty;

  /// Clamps [preferred] to a level genuinely accepted by [modelId]'s official API or CLI.
  static AiThinkingLevel? clampThinkingLevel(
    String? modelId,
    AiThinkingLevel? preferred, {
    LlmModelSpec? dynamicSpec,
  }) {
    final spec = dynamicSpec ?? byId(modelId);
    if (spec == null || !spec.supportsThinking) return null;
    final allowed = spec.supportedThinkingLevels;
    if (preferred != null && allowed.contains(preferred)) {
      return preferred;
    }
    if (preferred != null) {
      if (preferred == AiThinkingLevel.none) {
        if (allowed.contains(AiThinkingLevel.minimal)) {
          return AiThinkingLevel.minimal;
        }
        return allowed.first;
      }
      if (preferred == AiThinkingLevel.minimal) {
        if (allowed.contains(AiThinkingLevel.low)) return AiThinkingLevel.low;
        return allowed.first;
      }
      if (preferred == AiThinkingLevel.medium) {
        if (allowed.contains(AiThinkingLevel.low)) return AiThinkingLevel.low;
        if (allowed.contains(AiThinkingLevel.high)) return AiThinkingLevel.high;
      }
      if (preferred == AiThinkingLevel.xhigh ||
          preferred == AiThinkingLevel.max ||
          preferred == AiThinkingLevel.ultra) {
        if (allowed.contains(AiThinkingLevel.ultra) &&
            preferred == AiThinkingLevel.ultra) {
          return AiThinkingLevel.ultra;
        }
        if (allowed.contains(AiThinkingLevel.max)) return AiThinkingLevel.max;
        if (allowed.contains(AiThinkingLevel.xhigh)) {
          return AiThinkingLevel.xhigh;
        }
        if (allowed.contains(AiThinkingLevel.high)) return AiThinkingLevel.high;
        return allowed.last;
      }
    }
    return spec.defaultThinkingLevel ?? allowed.first;
  }

  static ResolvedLlmModel resolveSpec(
    LlmModelSpec spec, {
    String? cloudModelName,
    String? openAiModelName,
    String? claudeModelName,
  }) {
    final apiName = switch (spec.providerKind) {
      LlmProviderKind.cloudDeepSeek => (cloudModelName ?? '').trim(),
      LlmProviderKind.cloudOpenAi =>
        (openAiModelName ?? '').trim().isNotEmpty
            ? openAiModelName!.trim()
            : spec.apiModelId,
      LlmProviderKind.cloudClaude =>
        (claudeModelName ?? '').trim().isNotEmpty
            ? claudeModelName!.trim()
            : spec.apiModelId,
      _ => spec.apiModelId,
    };
    return ResolvedLlmModel(
      id: spec.id,
      label: displayLabelFor(
        spec.id,
        cloudModelName: cloudModelName,
        openAiModelName: openAiModelName,
        claudeModelName: claudeModelName,
      ),
      spec: spec,
      cloudApiModelName: apiName,
    );
  }

  static String displayLabelFor(
    String? modelId, {
    String? cloudModelName,
    String? openAiModelName,
    String? claudeModelName,
    String? fallbackLabel,
  }) {
    final spec = byId(modelId);
    if (spec != null) {
      if (spec.isLocal || spec.isGemini) return spec.displayName;
      if (spec.isOpenAiApi) {
        final name = (openAiModelName ?? '').trim();
        return name.isNotEmpty ? name : spec.displayName;
      }
      if (spec.isClaudeApi) {
        final name = (claudeModelName ?? '').trim();
        return name.isNotEmpty ? name : spec.displayName;
      }
      final cloud = (cloudModelName ?? '').trim();
      if (cloud.isNotEmpty && !cloud.toLowerCase().contains('deepseek')) {
        return cloud;
      }
      return spec.displayName;
    }
    final fallback = (fallbackLabel ?? '').trim();
    if (fallback.isNotEmpty) return fallback;
    final raw = (modelId ?? '').trim();
    if (raw.isNotEmpty) return raw;
    return deepSeekCloud.displayName;
  }

  static List<ResolvedLlmModel> selectableForSettings({
    required Set<String> downloadedLocalIds,
    String? cloudModelName,
    String? openAiModelName,
    String? claudeModelName,
  }) {
    return [
      for (final spec in cloudModels)
        resolveSpec(
          spec,
          cloudModelName: cloudModelName,
          openAiModelName: openAiModelName,
          claudeModelName: claudeModelName,
        ),
      for (final spec in localModels)
        if (downloadedLocalIds.contains(spec.id)) resolveSpec(spec),
    ];
  }

  static List<ResolvedLlmModel> availableForQuickSwitch({
    required bool hasCloudApiKey,
    bool hasGeminiApiKey = false,
    bool hasOpenAiApiKey = false,
    bool hasClaudeApiKey = false,
    required Set<String> downloadedLocalIds,
    List<ResolvedLlmModel> agentModels = const [],
    String? cloudModelName,
    String? openAiModelName,
    String? claudeModelName,
  }) {
    final items = <ResolvedLlmModel>[...agentModels];
    if (hasGeminiApiKey) {
      for (final spec in geminiModels) {
        items.add(resolveSpec(spec));
      }
    }
    if (hasCloudApiKey) {
      items.add(resolveSpec(deepSeekCloud, cloudModelName: cloudModelName));
    }
    if (hasOpenAiApiKey) {
      items.add(resolveSpec(openAiCloud, openAiModelName: openAiModelName));
    }
    if (hasClaudeApiKey) {
      items.add(resolveSpec(claudeCloud, claudeModelName: claudeModelName));
    }
    for (final spec in localModels) {
      if (downloadedLocalIds.contains(spec.id)) {
        items.add(resolveSpec(spec));
      }
    }
    return items;
  }

  static ResolvedLlmModel? resolveActive({
    required String? preferredId,
    required bool hasCloudApiKey,
    bool hasGeminiApiKey = false,
    bool hasOpenAiApiKey = false,
    bool hasClaudeApiKey = false,
    required Set<String> downloadedLocalIds,
    List<ResolvedLlmModel> agentModels = const [],
    String? cloudModelName,
    String? openAiModelName,
    String? claudeModelName,
  }) {
    final available = availableForQuickSwitch(
      hasCloudApiKey: hasCloudApiKey,
      hasGeminiApiKey: hasGeminiApiKey,
      hasOpenAiApiKey: hasOpenAiApiKey,
      hasClaudeApiKey: hasClaudeApiKey,
      downloadedLocalIds: downloadedLocalIds,
      agentModels: agentModels,
      cloudModelName: cloudModelName,
      openAiModelName: openAiModelName,
      claudeModelName: claudeModelName,
    );
    if (available.isEmpty) return null;
    for (final item in available) {
      if (item.id == preferredId) return item;
    }
    return available.first;
  }

  static ResolvedQuickAiTarget resolveQuickActionTarget({
    required String? defaultModelId,
    required String? defaultThinkingLevel,
    required bool explicitlyConfigured,
    required bool hasGeminiApiKey,
    required bool hasDeepSeekApiKey,
    bool hasOpenAiApiKey = false,
    bool hasClaudeApiKey = false,
    required Set<String> downloadedLocalIds,
    String? deepSeekModelName,
    String? openAiModelName,
    String? claudeModelName,
  }) {
    final spec = byId(defaultModelId) ?? geminiHelium;
    final parsedLevel = AiThinkingLevel.parse(defaultThinkingLevel);

    bool isSpecReady(LlmModelSpec candidate) => switch (candidate.providerKind) {
      LlmProviderKind.cloudGemini => hasGeminiApiKey,
      LlmProviderKind.cloudDeepSeek => hasDeepSeekApiKey,
      LlmProviderKind.cloudOpenAi => hasOpenAiApiKey,
      LlmProviderKind.cloudClaude => hasClaudeApiKey,
      LlmProviderKind.localLlamaCpp => downloadedLocalIds.contains(candidate.id),
      LlmProviderKind.agentAgy || LlmProviderKind.agentCodex => false,
    };

    if (isSpecReady(spec)) {
      return ResolvedQuickAiTarget(
        model: resolveSpec(
          spec,
          cloudModelName: deepSeekModelName,
          openAiModelName: openAiModelName,
          claudeModelName: claudeModelName,
        ),
        thinkingLevel: clampThinkingLevel(spec.id, parsedLevel),
        ready: true,
      );
    }

    if (!explicitlyConfigured) {
      final fallback = resolveActive(
        preferredId: spec.id,
        hasCloudApiKey: hasDeepSeekApiKey,
        hasGeminiApiKey: hasGeminiApiKey,
        hasOpenAiApiKey: hasOpenAiApiKey,
        hasClaudeApiKey: hasClaudeApiKey,
        downloadedLocalIds: downloadedLocalIds,
        cloudModelName: deepSeekModelName,
        openAiModelName: openAiModelName,
        claudeModelName: claudeModelName,
      );
      if (fallback != null) {
        final level = fallback.isDeepSeek
            ? AiThinkingLevel.none
            : clampThinkingLevel(fallback.id, parsedLevel);
        return ResolvedQuickAiTarget(
          model: fallback,
          thinkingLevel: level,
          ready: true,
        );
      }
    }

    return ResolvedQuickAiTarget(
      model: resolveSpec(
        spec,
        cloudModelName: deepSeekModelName,
        openAiModelName: openAiModelName,
        claudeModelName: claudeModelName,
      ),
      thinkingLevel: clampThinkingLevel(spec.id, parsedLevel),
      ready: false,
      missingKeyProvider: spec.isCloud ? spec.providerKind : null,
    );
  }
}
