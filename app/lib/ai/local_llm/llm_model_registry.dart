import 'package:flutter/foundation.dart';

/// Built-in model identifiers.
const String deepseekCloudModelId = 'deepseek_cloud';
const String qwen306bLocalModelId = 'qwen3_0_6b_local';
const String qwen34bLocalModelId = 'qwen3_4b_local';

enum LlmProviderKind {
  cloudDeepSeek,
  localLlamaCpp,
}

/// Structured specification for a cloud or local LLM option.
/// Designed so additional fine-tuned Qwen variants can be appended cleanly
/// without changing UI or routing code.
@immutable
class LlmModelSpec {
  const LlmModelSpec({
    required this.id,
    required this.displayName,
    required this.shortBadge,
    required this.providerKind,
    required this.description,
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

  /// Local GGUF file name under the app's external/support `models/` directory.
  final String fileName;

  /// Exact byte length of the GGUF artifact (verified after download).
  final int expectedBytes;

  /// Optional lowercase hex SHA-256 checksum for integrity verification.
  final String expectedSha256;

  /// Primary direct download URL (ModelScope China CDN, no proxy required).
  final String primaryUrl;

  /// Fallback direct download URLs (e.g. hf-mirror.com) used automatically
  /// when the primary source fails.
  final List<String> fallbackUrls;

  /// Whether this model has hybrid thinking that must be explicitly disabled
  /// via `/no_think` + prefilled empty `<think></think>` block.
  final bool requiresNoThinkDirective;

  /// Default KV-cache context length (`n_ctx`).
  final int defaultContextSize;

  /// Advisory device RAM hint in GB for UI display.
  final int recommendedRamGb;

  bool get isLocal => providerKind == LlmProviderKind.localLlamaCpp;
  bool get isCloud => providerKind == LlmProviderKind.cloudDeepSeek;

  List<String> get allDownloadUrls => [
    if (primaryUrl.isNotEmpty) primaryUrl,
    ...fallbackUrls.where((u) => u.isNotEmpty),
  ];

  String get sizeLabel {
    if (expectedBytes <= 0) return '云端';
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
  });

  final String id;
  final String label;
  final LlmModelSpec spec;
  final String cloudApiModelName;

  bool get isLocal => spec.isLocal;
  bool get isCloud => spec.isCloud;
}

/// Registry containing strictly 1 cloud channel (DeepSeek) + 2 on-demand local
/// Qwen GGUF models. No Gemma models and no placeholder slots.
abstract final class LlmModelRegistry {
  static const LlmModelSpec deepSeekCloud = LlmModelSpec(
    id: deepseekCloudModelId,
    displayName: 'DeepSeek',
    shortBadge: '云端',
    providerKind: LlmProviderKind.cloudDeepSeek,
    description: '云端 DeepSeek API，支持长上下文、完整工具调用与高质量推理',
  );

  /// Verified 200 OK / 206 Partial Content via ModelScope CN CDN & hf-mirror.
  static const LlmModelSpec qwen306bLocal = LlmModelSpec(
    id: qwen306bLocalModelId,
    displayName: 'Qwen3-0.6B (本地)',
    shortBadge: '0.6B · 轻量',
    providerKind: LlmProviderKind.localLlamaCpp,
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

  /// Verified 200 OK / 206 Partial Content via ModelScope CN CDN & hf-mirror.
  /// Native non-thinking Instruct-2507 release for fast direct output.
  static const LlmModelSpec qwen34bLocal = LlmModelSpec(
    id: qwen34bLocalModelId,
    displayName: 'Qwen3-4B (本地)',
    shortBadge: '4B · 主力',
    providerKind: LlmProviderKind.localLlamaCpp,
    description: '本地主力离线档（Qwen3-4B-Instruct-2507 Q4_K_M，约 2.33 GB），原生无思考直出，适配 12GB 运存机型',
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

  static const List<LlmModelSpec> all = [
    deepSeekCloud,
    qwen306bLocal,
    qwen34bLocal,
  ];

  static const List<LlmModelSpec> localModels = [
    qwen306bLocal,
    qwen34bLocal,
  ];

  static LlmModelSpec? byId(String? id) {
    if (id == null || id.trim().isEmpty) return null;
    for (final spec in all) {
      if (spec.id == id.trim()) return spec;
    }
    return null;
  }

  static bool isLocalId(String? id) => byId(id)?.isLocal ?? false;

  /// Friendly display label for provenance chips on chat bubbles and KB chapters.
  static String displayLabelFor(
    String? modelId, {
    String? cloudModelName,
    String? fallbackLabel,
  }) {
    final spec = byId(modelId);
    if (spec != null) {
      if (spec.isLocal) return spec.displayName;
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

  /// Returns strictly the models ready for daily quick-switching in AI Assistant
  /// and Knowledge Base:
  /// - Cloud DeepSeek ONLY when configured (`hasCloudApiKey == true`)
  /// - Local Qwen models ONLY when fully downloaded (`downloadedLocalIds`)
  static List<ResolvedLlmModel> availableForQuickSwitch({
    required bool hasCloudApiKey,
    required Set<String> downloadedLocalIds,
    String? cloudModelName,
  }) {
    final items = <ResolvedLlmModel>[];
    if (hasCloudApiKey) {
      items.add(
        ResolvedLlmModel(
          id: deepSeekCloud.id,
          label: displayLabelFor(
            deepSeekCloud.id,
            cloudModelName: cloudModelName,
          ),
          spec: deepSeekCloud,
          cloudApiModelName: (cloudModelName ?? '').trim(),
        ),
      );
    }
    for (final spec in localModels) {
      if (downloadedLocalIds.contains(spec.id)) {
        items.add(
          ResolvedLlmModel(
            id: spec.id,
            label: spec.displayName,
            spec: spec,
          ),
        );
      }
    }
    return items;
  }

  /// Resolves the best active model from [preferredId] given current cloud key
  /// and downloaded local models. Falls back gracefully if a previously selected
  /// local model was deleted.
  static ResolvedLlmModel? resolveActive({
    required String? preferredId,
    required bool hasCloudApiKey,
    required Set<String> downloadedLocalIds,
    String? cloudModelName,
  }) {
    final available = availableForQuickSwitch(
      hasCloudApiKey: hasCloudApiKey,
      downloadedLocalIds: downloadedLocalIds,
      cloudModelName: cloudModelName,
    );
    if (available.isEmpty) return null;
    for (final item in available) {
      if (item.id == preferredId) return item;
    }
    return available.first;
  }
}
