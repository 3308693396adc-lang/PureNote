import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../ai/local_llm/llm_model_registry.dart';
import '../state/app_host.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import 'ai_brand_icon.dart';

/// One minimal row inside a floating liquid-glass popover menu.
@immutable
class FloatingGlassMenuItem<T> {
  const FloatingGlassMenuItem({
    required this.value,
    required this.label,
    this.itemKey,
    this.leading,
    this.selected = false,
  });

  final T value;
  final String label;
  final Key? itemKey;
  final Widget? leading;
  final bool selected;
}

/// Displays a lightweight floating liquid-glass menu anchored cleanly above
/// (or below when space is tighter) [anchorContext], with zero bottom-sheet
/// bulk, nested cards, or redundant descriptions.
Future<T?> showLiquidGlassPopoverMenu<T>({
  required BuildContext anchorContext,
  required List<FloatingGlassMenuItem<T>> items,
  Key? menuKey,
  String? emptyMessage,
  double minWidth = 152,
  double maxWidth = 256,
}) {
  final box = anchorContext.findRenderObject() as RenderBox?;
  if (box == null || !box.hasSize) return Future.value(null);
  final navigator = Navigator.of(anchorContext, rootNavigator: false);
  final overlayBox = navigator.overlay?.context.findRenderObject() as RenderBox?;
  final origin = box.localToGlobal(Offset.zero, ancestor: overlayBox);
  final anchorRect = origin & box.size;

  return navigator.push<T>(
    _LiquidGlassPopoverRoute<T>(
      anchorRect: anchorRect,
      items: items,
      menuKey: menuKey,
      emptyMessage: emptyMessage,
      minWidth: minWidth,
      maxWidth: maxWidth,
    ),
  );
}

class _LiquidGlassPopoverRoute<T> extends PopupRoute<T> {
  _LiquidGlassPopoverRoute({
    required this.anchorRect,
    required this.items,
    this.menuKey,
    this.emptyMessage,
    required this.minWidth,
    required this.maxWidth,
  });

  final Rect anchorRect;
  final List<FloatingGlassMenuItem<T>> items;
  final Key? menuKey;
  final String? emptyMessage;
  final double minWidth;
  final double maxWidth;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Dismiss';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 175);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 120);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final media = MediaQuery.of(context);
    final screen = media.size;
    final pad = media.padding;
    const margin = 12.0;
    const gap = 8.0;

    final estimatedHeight = items.isEmpty
        ? 56.0
        : math.min(items.length * 40.0 + 12.0, 280.0);
    final spaceAbove = anchorRect.top - pad.top - margin;
    final spaceBelow = screen.height - pad.bottom - anchorRect.bottom - margin;
    final openUpward = spaceAbove >= estimatedHeight || spaceAbove >= spaceBelow;
    final availableHeight = math.max(
      112.0,
      (openUpward ? spaceAbove : spaceBelow) - gap,
    );

    final width = math
        .min(maxWidth, screen.width - margin * 2)
        .clamp(math.min(minWidth, screen.width - margin * 2), maxWidth)
        .toDouble();
    final left = anchorRect.left
        .clamp(margin, math.max(margin, screen.width - width - margin))
        .toDouble();
    final top = openUpward
        ? null
        : (anchorRect.bottom + gap)
              .clamp(
                pad.top + margin,
                math.max(
                  pad.top + margin,
                  screen.height - pad.bottom - margin - 64,
                ),
              )
              .toDouble();
    final bottom = openUpward
        ? (screen.height - anchorRect.top + gap)
              .clamp(
                pad.bottom + margin,
                math.max(
                  pad.bottom + margin,
                  screen.height - pad.top - margin - 64,
                ),
              )
              .toDouble()
        : null;

    final curved = CurvedAnimation(
      parent: animation,
      curve: LiquidCurves.springSettle,
      reverseCurve: Curves.easeInCubic,
    );

    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned(
            left: left,
            top: top,
            bottom: bottom,
            width: width,
            child: FadeTransition(
              opacity: curved,
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
                alignment: openUpward
                    ? Alignment.bottomLeft
                    : Alignment.topLeft,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: Offset(0, openUpward ? 0.04 : -0.04),
                    end: Offset.zero,
                  ).animate(curved),
                  child: _FloatingGlassMenuSurface<T>(
                    key: menuKey,
                    items: items,
                    emptyMessage: emptyMessage,
                    maxHeight: availableHeight,
                    onPick: (value) => Navigator.of(context).pop(value),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FloatingGlassMenuSurface<T> extends StatelessWidget {
  const _FloatingGlassMenuSurface({
    super.key,
    required this.items,
    required this.maxHeight,
    required this.onPick,
    this.emptyMessage,
  });

  final List<FloatingGlassMenuItem<T>> items;
  final double maxHeight;
  final ValueChanged<T> onPick;
  final String? emptyMessage;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final theme = Theme.of(context);

    return GlassSurface(
      radius: 18,
      elevation: 1.15,
      crispSurface: false,
      padding: const EdgeInsets.all(6),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: items.isEmpty
            ? Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 10,
                ),
                child: Text(
                  emptyMessage ?? '请在设置中配置 API Key 或本地模型',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: paper.inkMuted,
                    height: 1.45,
                  ),
                ),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final item in items)
                      _FloatingGlassMenuRow<T>(
                        item: item,
                        onTap: () => onPick(item.value),
                      ),
                  ],
                ),
              ),
      ),
    );
  }
}

class _FloatingGlassMenuRow<T> extends StatefulWidget {
  const _FloatingGlassMenuRow({
    required this.item,
    required this.onTap,
  });

  final FloatingGlassMenuItem<T> item;
  final VoidCallback onTap;

  @override
  State<_FloatingGlassMenuRow<T>> createState() =>
      _FloatingGlassMenuRowState<T>();
}

class _FloatingGlassMenuRowState<T> extends State<_FloatingGlassMenuRow<T>> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final theme = Theme.of(context);
    final selected = widget.item.selected;
    final dark = theme.brightness == Brightness.dark;
    final bg = selected
        ? paper.menuActiveFill
        : (_hovered
              ? (dark
                    ? Colors.white.withValues(alpha: 0.06)
                    : paper.tokens.accent.withValues(alpha: 0.055))
              : Colors.transparent);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        if (!_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: widget.item.itemKey,
          borderRadius: BorderRadius.circular(12),
          splashColor: paper.tokens.accent.withValues(alpha: 0.08),
          highlightColor: paper.tokens.accent.withValues(alpha: 0.05),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8.5),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                if (widget.item.leading != null) ...[
                  widget.item.leading!,
                  const SizedBox(width: 9),
                ],
                Expanded(
                  child: Text(
                    widget.item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected ? paper.menuActiveInk : paper.ink,
                      height: 1.2,
                    ),
                  ),
                ),
                if (selected) ...[
                  const SizedBox(width: 8),
                  Icon(
                    Icons.check_rounded,
                    size: 16,
                    color: paper.menuActiveInk,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Shared crystalline liquid-glass capsule trigger with subtle refraction rim,
/// spring press feedback, and rotating chevron indicator.
class _LiquidGlassSelectorPill extends StatefulWidget {
  const _LiquidGlassSelectorPill({
    required this.label,
    required this.open,
    required this.enabled,
    required this.compact,
    required this.onTap,
    this.leading,
    this.maxLabelWidth = 124,
  });

  final Widget? leading;
  final String label;
  final bool open;
  final bool enabled;
  final bool compact;
  final double maxLabelWidth;
  final VoidCallback onTap;

  @override
  State<_LiquidGlassSelectorPill> createState() =>
      _LiquidGlassSelectorPillState();
}

class _LiquidGlassSelectorPillState extends State<_LiquidGlassSelectorPill> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = theme.brightness == Brightness.dark;
    final pillRadius = BorderRadius.circular(999);
    final rimShape = RoundedRectangleBorder(borderRadius: pillRadius);
    final active = widget.open || _hovered;

    final topColor = active
        ? Color.alphaBlend(
            tokens.accent.withValues(alpha: dark ? 0.14 : 0.06),
            paper.surfacePillWhiteTop,
          )
        : paper.surfacePillWhiteTop.withValues(alpha: dark ? 0.84 : 0.90);
    final bottomColor = active
        ? Color.alphaBlend(
            tokens.accent.withValues(alpha: dark ? 0.08 : 0.03),
            paper.surfacePillWhiteBottom,
          )
        : paper.surfacePillWhiteBottom.withValues(alpha: dark ? 0.76 : 0.84);

    return SpringPressScale(
      enabled: widget.enabled,
      pressedScale: 0.96,
      child: MouseRegion(
        cursor: widget.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) {
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 140),
          opacity: widget.enabled ? 1.0 : 0.56,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: pillRadius,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [topColor, bottomColor],
              ),
              boxShadow: active
                  ? [
                      BoxShadow(
                        color: (dark ? Colors.black : tokens.shadowRgb)
                            .withValues(alpha: dark ? 0.40 : 0.12),
                        blurRadius: 12,
                        spreadRadius: -3,
                        offset: const Offset(0, 3),
                      ),
                    ]
                  : paper.waterDropPillShadows,
            ),
            child: CustomPaint(
              foregroundPainter: WaterDropRimPainter(
                shape: rimShape,
                dark: dark,
                hovered: active,
                accent: tokens.accent,
                refractColor: tokens.refractRgb,
              ),
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  borderRadius: pillRadius,
                  splashColor: tokens.accent.withValues(alpha: 0.08),
                  highlightColor: tokens.accent.withValues(alpha: 0.04),
                  onTap: widget.enabled ? widget.onTap : null,
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: widget.compact ? 8.5 : 10.5,
                      vertical: widget.compact ? 5.0 : 5.5,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.leading != null) ...[
                          widget.leading!,
                          SizedBox(width: widget.compact ? 5.0 : 6.0),
                        ],
                        Flexible(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: widget.maxLabelWidth,
                            ),
                            child: Text(
                              widget.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: widget.compact ? 12.0 : 12.6,
                                fontWeight: FontWeight.w600,
                                color: paper.ink,
                                letterSpacing: -0.1,
                                height: 1.15,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 2.5),
                        AnimatedRotation(
                          turns: widget.open ? 0.5 : 0.0,
                          duration: const Duration(milliseconds: 160),
                          curve: Curves.easeOutCubic,
                          child: Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: widget.compact ? 14.5 : 15.5,
                            color: paper.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Independent liquid-glass model capsule: `[Brand Icon  Model Name  ˅]`.
/// Tapping opens a lightweight floating glass popover listing ready models.
class LlmModelQuickPill extends StatefulWidget {
  const LlmModelQuickPill({
    super.key,
    required this.host,
    required this.hasCloudApiKey,
    this.hasGeminiApiKey = false,
    required this.activeModelId,
    required this.onSelected,
    this.enabled = true,
    this.compact = false,
  });

  final AppHost host;
  final bool hasCloudApiKey;
  final bool hasGeminiApiKey;
  final String activeModelId;
  final Future<void> Function(ResolvedLlmModel chosen) onSelected;
  final bool enabled;
  final bool compact;

  @override
  State<LlmModelQuickPill> createState() => _LlmModelQuickPillState();
}

class _LlmModelQuickPillState extends State<LlmModelQuickPill> {
  var _open = false;

  Future<void> _openMenu(ResolvedLlmModel? resolved) async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final available = widget.host.llmRouter.availableModels(
      hasCloudApiKey: widget.hasCloudApiKey,
      hasGeminiApiKey: widget.hasGeminiApiKey,
      cloudModelName: widget.host.settings.aiModel,
    );
    final currentId = resolved?.id ?? widget.activeModelId;
    setState(() => _open = true);
    try {
      final picked = await showLiquidGlassPopoverMenu<ResolvedLlmModel>(
        anchorContext: context,
        menuKey: const ValueKey('ai-model-popover-menu'),
        emptyMessage: zh
            ? '暂无可用模型，请在设置中配置 API Key 或下载本地模型'
            : 'No ready models. Configure an API key or local model in Settings.',
        minWidth: 184,
        maxWidth: 248,
        items: [
          for (final option in available)
            FloatingGlassMenuItem<ResolvedLlmModel>(
              value: option,
              itemKey: ValueKey('llm-pick-${option.id}'),
              label: option.label,
              selected: option.id == currentId,
              leading: AiBrandIcon(brand: option.brand, size: 17),
            ),
        ],
      );
      if (picked != null && mounted) {
        await widget.onSelected(picked);
      }
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';

    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.host.localModels,
        widget.host.localLlmRuntime,
      ]),
      builder: (context, _) {
        final resolved = widget.host.llmRouter.resolveActive(
          preferredId: widget.activeModelId,
          hasCloudApiKey: widget.hasCloudApiKey,
          hasGeminiApiKey: widget.hasGeminiApiKey,
          cloudModelName: widget.host.settings.aiModel,
        );
        final brand = resolved?.brand ??
            LlmModelRegistry.brandForModelId(widget.activeModelId);
        final label = resolved?.pillLabel ?? (zh ? '选择模型' : 'Model');

        return _LiquidGlassSelectorPill(
          leading: AiBrandIcon(
            brand: brand,
            size: widget.compact ? 14.0 : 15.0,
            muted: resolved == null,
          ),
          label: label,
          open: _open,
          enabled: widget.enabled,
          compact: widget.compact,
          maxLabelWidth: widget.compact ? 94 : 132,
          onTap: () => unawaited(_openMenu(resolved)),
        );
      },
    );
  }
}

/// Independent liquid-glass thinking-level capsule: `[Thinking Level ˅]`.
/// Automatically hidden for models that do not support thinking (e.g. local Qwen).
class LlmThinkingLevelPill extends StatefulWidget {
  const LlmThinkingLevelPill({
    super.key,
    required this.modelId,
    required this.selectedLevel,
    required this.onSelected,
    this.enabled = true,
    this.compact = false,
  });

  final String modelId;
  final AiThinkingLevel? selectedLevel;
  final Future<void> Function(AiThinkingLevel level) onSelected;
  final bool enabled;
  final bool compact;

  @override
  State<LlmThinkingLevelPill> createState() => _LlmThinkingLevelPillState();
}

class _LlmThinkingLevelPillState extends State<LlmThinkingLevelPill> {
  var _open = false;

  Future<void> _openMenu(
    List<AiThinkingLevel> levels,
    AiThinkingLevel current,
  ) async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    setState(() => _open = true);
    try {
      final picked = await showLiquidGlassPopoverMenu<AiThinkingLevel>(
        anchorContext: context,
        menuKey: const ValueKey('ai-thinking-popover-menu'),
        minWidth: 124,
        maxWidth: 168,
        items: [
          for (final level in levels)
            FloatingGlassMenuItem<AiThinkingLevel>(
              value: level,
              itemKey: ValueKey('thinking-pick-${level.wireValue}'),
              label: level.label(zh: zh),
              selected: level == current,
            ),
        ],
      );
      if (picked != null && mounted) {
        await widget.onSelected(picked);
      }
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final levels = LlmModelRegistry.supportedThinkingLevelsFor(widget.modelId);
    if (levels.isEmpty) return const SizedBox.shrink();

    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final effective = LlmModelRegistry.clampThinkingLevel(
          widget.modelId,
          widget.selectedLevel,
        ) ??
        levels.first;

    return _LiquidGlassSelectorPill(
      label: effective.pillLabel(zh: zh, compact: widget.compact),
      open: _open,
      enabled: widget.enabled,
      compact: widget.compact,
      maxLabelWidth: widget.compact ? 64 : 84,
      onTap: () => unawaited(_openMenu(levels, effective)),
    );
  }
}
