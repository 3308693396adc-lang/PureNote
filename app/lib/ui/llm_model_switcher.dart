import 'dart:async';

import 'package:flutter/material.dart';

import '../ai/local_llm/llm_model_registry.dart';
import '../state/app_host.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import 'local_llm_models_page.dart';

/// Shows a crisp soft-white modal picker listing ONLY:
/// 1) Configured cloud DeepSeek (when API key exists)
/// 2) Already-downloaded local Qwen models.
/// Undownloaded models are strictly excluded from daily quick-switching; a
/// clean shortcut to "Local Model Management" is offered at the bottom.
Future<ResolvedLlmModel?> showReadyLlmModelPicker(
  BuildContext context, {
  required AppHost host,
  required bool hasCloudApiKey,
  required String currentModelId,
  required String title,
  String? subtitle,
}) async {
  final available = host.llmRouter.availableModels(
    hasCloudApiKey: hasCloudApiKey,
    cloudModelName: host.settings.aiModel,
  );
  final paper = PaperPalette.of(context);
  final theme = Theme.of(context);
  final dark = theme.brightness == Brightness.dark;
  final accentInk = paper.menuActiveInk;
  final selectedBg = paper.menuActiveFill;
  final selectedBorder = paper.menuActiveBorder;
  final surfaceBg = paper.menuSurface;
  final surfaceBorder = paper.menuBorder;

  return showModalBottomSheet<ResolvedLlmModel>(
    context: context,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    elevation: 0,
    builder: (sheetCtx) {
      final safeBottom = MediaQuery.paddingOf(sheetCtx).bottom;
      return Padding(
        padding: EdgeInsets.fromLTRB(12, 0, 12, safeBottom + 12),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: dark
                  ? [const Color(0xFF1B2333), surfaceBg]
                  : [const Color(0xFFF6F9FF), surfaceBg, const Color(0xFFF6FBF9)],
            ),
            border: Border.all(color: surfaceBorder, width: 1.0),
            boxShadow: dark
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.48),
                      blurRadius: 28,
                      offset: const Offset(0, 12),
                    ),
                  ]
                : const [
                    BoxShadow(
                      color: Color(0x0E1E2E5C),
                      blurRadius: 8,
                      offset: Offset(0, 2),
                    ),
                    BoxShadow(
                      color: Color(0x182B3B6B),
                      blurRadius: 30,
                      spreadRadius: -2,
                      offset: Offset(0, 12),
                    ),
                  ],
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 14),
                      decoration: BoxDecoration(
                        color: dark
                            ? Colors.white.withValues(alpha: 0.18)
                            : const Color(0xFFD2DCEB),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: paper.ink,
                      ),
                    ),
                  ),
                  if (subtitle != null && subtitle.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        subtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: paper.inkMuted,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  if (available.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 14,
                        horizontal: 4,
                      ),
                      child: Text(
                        '暂无可用模型。请在设置中配置 DeepSeek API Key，或前往下载本地离线 Qwen 模型。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: paper.inkMuted,
                          height: 1.5,
                        ),
                      ),
                    )
                  else
                    for (final option in available)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Material(
                          color: option.id == currentModelId
                              ? selectedBg
                              : (dark
                                    ? Colors.white.withValues(alpha: 0.03)
                                    : const Color(0xFFF9FBFF)),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: BorderSide(
                              color: option.id == currentModelId
                                  ? selectedBorder
                                  : (dark
                                        ? Colors.white.withValues(alpha: 0.08)
                                        : const Color(0xFFE7EEF8)),
                            ),
                          ),
                          child: ListTile(
                            key: ValueKey('llm-pick-${option.id}'),
                            dense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 2,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            leading: Container(
                              width: 32,
                              height: 32,
                              decoration: BoxDecoration(
                                color: option.id == currentModelId
                                    ? accentInk.withValues(
                                        alpha: dark ? 0.22 : 0.12,
                                      )
                                    : (dark
                                          ? Colors.white.withValues(alpha: 0.06)
                                          : const Color(0xFFEEF3FC)),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                option.isLocal
                                    ? Icons.memory_rounded
                                    : Icons.cloud_outlined,
                                size: 17,
                                color: option.id == currentModelId
                                    ? accentInk
                                    : paper.ink,
                              ),
                            ),
                            title: Text(
                              option.label,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: option.id == currentModelId
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: paper.ink,
                              ),
                            ),
                            subtitle: Text(
                              option.isLocal
                                  ? '本地离线 · 零思考直出 · 无需联网'
                                  : '云端 API · ${option.cloudApiModelName.isEmpty ? 'deepseek-flash' : option.cloudApiModelName}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: paper.inkMuted,
                              ),
                            ),
                            trailing: option.id == currentModelId
                                ? Icon(
                                    Icons.check_rounded,
                                    size: 18,
                                    color: accentInk,
                                  )
                                : null,
                            onTap: () => Navigator.pop(sheetCtx, option),
                          ),
                        ),
                      ),
                  Divider(
                    height: 16,
                    color: paper.rowDivider,
                  ),
                  ListTile(
                    dense: true,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                    leading: Icon(
                      Icons.download_for_offline_outlined,
                      size: 18,
                      color: accentInk,
                    ),
                    title: Text(
                      '管理本地离线模型（Qwen）',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: paper.ink,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    trailing: Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: paper.inkSubtle,
                    ),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => LocalLlmModelsPage(host: host),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// Crisp floating capsule pill showing the currently active model and allowing
/// instant switching among ready models (cloud DeepSeek + downloaded Qwen).
class LlmModelQuickPill extends StatelessWidget {
  const LlmModelQuickPill({
    super.key,
    required this.host,
    required this.hasCloudApiKey,
    required this.activeModelId,
    required this.onSelected,
    this.enabled = true,
    this.pickerTitle = '切换推理模型',
    this.pickerSubtitle,
    this.compact = false,
  });

  final AppHost host;
  final bool hasCloudApiKey;
  final String activeModelId;
  final Future<void> Function(ResolvedLlmModel chosen) onSelected;
  final bool enabled;
  final String pickerTitle;
  final String? pickerSubtitle;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final pillFill = paper.mistIce;
    final pillBorder = paper.menuBorder;
    final iconColor = dark ? paper.menuActiveInk : const Color(0xFF3A56C5);

    return ListenableBuilder(
      listenable: Listenable.merge([host.localModels, host.localLlmRuntime]),
      builder: (context, _) {
        final resolved = host.llmRouter.resolveActive(
          preferredId: activeModelId,
          hasCloudApiKey: hasCloudApiKey,
          cloudModelName: host.settings.aiModel,
        );
        final isLocal = resolved?.isLocal ?? false;
        final label = resolved?.label ?? '选择模型';

        return SpringPressScale(
          enabled: enabled,
          pressedScale: 0.96,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: pillFill,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: pillBorder, width: 0.95),
              boxShadow: dark
                  ? null
                  : const [
                      BoxShadow(
                        color: Color(0x0A2B3B6B),
                        blurRadius: 8,
                        offset: Offset(0, 2),
                      ),
                    ],
            ),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: !enabled
                    ? null
                    : () async {
                        final picked = await showReadyLlmModelPicker(
                          context,
                          host: host,
                          hasCloudApiKey: hasCloudApiKey,
                          currentModelId: resolved?.id ?? activeModelId,
                          title: pickerTitle,
                          subtitle: pickerSubtitle,
                        );
                        if (picked != null) {
                          await onSelected(picked);
                        }
                      },
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 9 : 11,
                    vertical: compact ? 5 : 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isLocal ? Icons.memory_rounded : Icons.cloud_outlined,
                        size: compact ? 13.5 : 14.5,
                        color: iconColor,
                      ),
                      const SizedBox(width: 5.5),
                      Flexible(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: compact ? 132 : 168,
                          ),
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: compact ? 12.0 : 12.5,
                              fontWeight: FontWeight.w600,
                              color: paper.ink,
                              letterSpacing: -0.1,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 2.5),
                      Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: compact ? 14.5 : 15.5,
                        color: paper.inkMuted,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
