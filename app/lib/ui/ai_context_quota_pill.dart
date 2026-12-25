import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../ai/agents/agent_models.dart';
import '../ai/local_llm/llm_model_registry.dart';
import '../state/app_host.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';

/// Compact AGY-style context-window ring + 5h/weekly quota micro-indicator
/// placed at the bottom-right of the AI composer (just left of the send button).
class AiContextQuotaPill extends StatelessWidget {
  const AiContextQuotaPill({
    super.key,
    required this.host,
    required this.activeModel,
    required this.contextTokens,
    required this.cachedTokens,
    this.compact = false,
  });

  final AppHost host;
  final ResolvedLlmModel? activeModel;
  final int contextTokens;
  final int cachedTokens;
  final bool compact;

  /// Estimates the model's context window ceiling in tokens for ring visualization.
  static int contextWindowLimitFor(ResolvedLlmModel? model) {
    if (model == null) return 200000;
    final probe = '${model.id} ${model.effectiveApiModel}'.toLowerCase();
    if (model.spec.isLocal) {
      return model.spec.defaultContextSize > 0
          ? model.spec.defaultContextSize
          : 8192;
    }
    if (probe.contains('gemini') ||
        probe.contains('helium') ||
        probe.contains('neon') ||
        probe.contains('carbon') ||
        probe.contains('hydrogen')) {
      return 1000000;
    }
    if (probe.contains('gpt-6') || probe.contains('gpt-5')) {
      return 400000;
    }
    if (probe.contains('claude') ||
        probe.contains('opus') ||
        probe.contains('sonnet')) {
      return 200000;
    }
    if (probe.contains('deepseek')) {
      return 128000;
    }
    return 200000;
  }

  static String formatTokensShort(int count) {
    if (count >= 1000000) {
      return '${(count / 1000000).toStringAsFixed(1)}M';
    }
    if (count >= 1000) {
      final k = count / 1000;
      return k >= 100 ? '${k.round()}K' : '${k.toStringAsFixed(1)}K';
    }
    return '$count';
  }

  AgentAccount? _resolveActiveAgentAccount() {
    final model = activeModel;
    if (model == null || !model.isAgent) return null;
    for (final acc in host.agentAccounts.allActiveAccounts) {
      if (acc.id == model.accountId && acc.remoteNodeId == model.remoteNodeId) {
        return acc;
      }
    }
    return null;
  }

  Future<void> _openDetailPopover(
    BuildContext anchorContext,
    AgentAccount? account,
    int limit,
    double ratio,
  ) async {
    final box = anchorContext.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final navigator = Navigator.of(anchorContext, rootNavigator: false);
    final overlayBox =
        navigator.overlay?.context.findRenderObject() as RenderBox?;
    final origin = box.localToGlobal(Offset.zero, ancestor: overlayBox);
    final anchorRect = origin & box.size;

    await navigator.push<void>(
      _QuotaPopoverRoute(
        anchorRect: anchorRect,
        host: host,
        activeModel: activeModel,
        account: account,
        contextTokens: contextTokens,
        contextLimit: limit,
        cachedTokens: cachedTokens,
        ratio: ratio,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final zh = Localizations.localeOf(context).languageCode == 'zh';

    return ListenableBuilder(
      listenable: host.agentAccounts,
      builder: (context, _) {
        final account = _resolveActiveAgentAccount();
        final pair = account?.quotaPairForModel(
          activeModel?.effectiveApiModel ?? activeModel?.id,
        );
        final hasQuota =
            pair != null && (pair.fiveHour != null || pair.weekly != null);
        final limit = contextWindowLimitFor(activeModel);
        final ratio = limit > 0 ? (contextTokens / limit).clamp(0.0, 1.0) : 0.0;
        final pct = (ratio * 100).round();

        final ringColor = ratio >= 0.9
            ? const Color(0xFFEF4444)
            : (ratio >= 0.72
                  ? const Color(0xFFF59E0B)
                  : paper.tokens.accentText);

        final quotaParts = <String>[];
        if (hasQuota) {
          if (pair.fiveHour != null) {
            quotaParts.add('5h ${pair.fiveHour!.remainingPercent}%');
          }
          if (!compact && pair.weekly != null) {
            quotaParts.add(
              '${zh ? '周' : '7d'} ${pair.weekly!.remainingPercent}%',
            );
          } else if (compact && pair.fiveHour == null && pair.weekly != null) {
            quotaParts.add(
              '${zh ? '周' : '7d'} ${pair.weekly!.remainingPercent}%',
            );
          }
        }

        final showRingPct = contextTokens > 0 || !hasQuota;

        return Builder(
          builder: (anchorCtx) => Tooltip(
            message: zh ? '上下文窗口与额度详情' : 'Context window & quota',
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: const ValueKey('ai-composer-quota-pill'),
                borderRadius: BorderRadius.circular(999),
                onTap: () => unawaited(
                  _openDetailPopover(anchorCtx, account, limit, ratio),
                ),
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 7 : 9,
                    vertical: 4.5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: dark
                        ? Colors.white.withValues(alpha: 0.055)
                        : paper.tokens.accent.withValues(alpha: 0.055),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CustomPaint(
                          painter: _MiniRingPainter(
                            progress: ratio,
                            color: ringColor,
                            trackColor: paper.inkSubtle.withValues(
                              alpha: dark ? 0.28 : 0.22,
                            ),
                          ),
                        ),
                      ),
                      if (showRingPct) ...[
                        const SizedBox(width: 4.5),
                        Text(
                          '$pct%',
                          key: const ValueKey('ai-composer-context-pct'),
                          style: TextStyle(
                            fontSize: 11.2,
                            fontWeight: FontWeight.w600,
                            color: paper.inkMuted,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                      if (quotaParts.isNotEmpty) ...[
                        if (showRingPct)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 5),
                            child: Text(
                              '·',
                              style: TextStyle(
                                fontSize: 11,
                                color: paper.inkSubtle,
                              ),
                            ),
                          )
                        else
                          const SizedBox(width: 5),
                        Text(
                          quotaParts.join(' · '),
                          key: const ValueKey('ai-composer-quota-text'),
                          style: TextStyle(
                            fontSize: 11.2,
                            fontWeight: FontWeight.w600,
                            color: paper.inkMuted,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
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

class _MiniRingPainter extends CustomPainter {
  const _MiniRingPainter({
    required this.progress,
    required this.color,
    required this.trackColor,
  });

  final double progress;
  final Color color;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) - 2.2) / 2;
    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;
    canvas.drawCircle(center, radius, trackPaint);

    final sweep = (progress.clamp(0.0, 1.0)) * 2 * math.pi;
    if (sweep > 0.01) {
      final fgPaint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        sweep,
        false,
        fgPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MiniRingPainter old) =>
      old.progress != progress ||
      old.color != color ||
      old.trackColor != trackColor;
}

class _QuotaPopoverRoute extends PopupRoute<void> {
  _QuotaPopoverRoute({
    required this.anchorRect,
    required this.host,
    required this.activeModel,
    required this.account,
    required this.contextTokens,
    required this.contextLimit,
    required this.cachedTokens,
    required this.ratio,
  });

  final Rect anchorRect;
  final AppHost host;
  final ResolvedLlmModel? activeModel;
  final AgentAccount? account;
  final int contextTokens;
  final int contextLimit;
  final int cachedTokens;
  final double ratio;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Dismiss';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 170);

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

    final width = math.min(310.0, screen.width - margin * 2);
    final rightEdge = anchorRect.right;
    final left = (rightEdge - width)
        .clamp(margin, math.max(margin, screen.width - width - margin))
        .toDouble();
    final bottom = (screen.height - anchorRect.top + gap)
        .clamp(pad.bottom + margin, screen.height - pad.top - 160)
        .toDouble();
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
            bottom: bottom,
            width: width,
            child: FadeTransition(
              opacity: curved,
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
                alignment: Alignment.bottomRight,
                child: _QuotaDetailCard(
                  host: host,
                  activeModel: activeModel,
                  initialAccount: account,
                  contextTokens: contextTokens,
                  contextLimit: contextLimit,
                  cachedTokens: cachedTokens,
                  ratio: ratio,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _QuotaDetailCard extends StatefulWidget {
  const _QuotaDetailCard({
    required this.host,
    required this.activeModel,
    required this.initialAccount,
    required this.contextTokens,
    required this.contextLimit,
    required this.cachedTokens,
    required this.ratio,
  });

  final AppHost host;
  final ResolvedLlmModel? activeModel;
  final AgentAccount? initialAccount;
  final int contextTokens;
  final int contextLimit;
  final int cachedTokens;
  final double ratio;

  @override
  State<_QuotaDetailCard> createState() => _QuotaDetailCardState();
}

class _QuotaDetailCardState extends State<_QuotaDetailCard> {
  var _refreshing = false;

  AgentAccount? _currentAccount() {
    final init = widget.initialAccount;
    if (init == null) return null;
    for (final a in widget.host.agentAccounts.allActiveAccounts) {
      if (a.id == init.id && a.remoteNodeId == init.remoteNodeId) return a;
    }
    return init;
  }

  Future<void> _refresh() async {
    final acc = _currentAccount();
    if (acc == null || _refreshing) return;
    setState(() => _refreshing = true);
    try {
      if (acc.isRemote) {
        await widget.host.agentAccounts.refreshRemoteNode(acc.remoteNodeId);
      } else {
        await widget.host.agentAccounts.refreshLocalAccount(acc.id);
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final zh = Localizations.localeOf(context).languageCode == 'zh';

    return ListenableBuilder(
      listenable: widget.host.agentAccounts,
      builder: (context, _) {
        final acc = _currentAccount();
        final windows = acc?.quotaWindows ?? const <AgentQuotaWindow>[];
        final cachePct = widget.contextTokens > 0 && widget.cachedTokens > 0
            ? ((widget.cachedTokens / widget.contextTokens) * 100)
                  .clamp(0, 100)
                  .round()
            : 0;

        // Group windows by quota group name (e.g. Gemini Models, Claude and GPT models, Codex)
        final groups = <String, List<AgentQuotaWindow>>{};
        for (final w in windows) {
          final gName = w.group.isNotEmpty ? w.group : (acc?.engine.label ?? 'Agent');
          groups.putIfAbsent(gName, () => <AgentQuotaWindow>[]).add(w);
        }

        return PureCloudOpticalSurface(
          key: const ValueKey('ai-quota-popover'),
          radius: 20,
          tier: PureCloudOpticalTier.elevated,
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      zh ? '上下文窗口' : 'Context Window',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: paper.ink,
                      ),
                    ),
                  ),
                  Text(
                    '${AiContextQuotaPill.formatTokensShort(widget.contextTokens)} / ${AiContextQuotaPill.formatTokensShort(widget.contextLimit)} (${(widget.ratio * 100).round()}%)',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: paper.inkMuted,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: widget.ratio,
                  minHeight: 5,
                  backgroundColor: paper.inkSubtle.withValues(
                    alpha: dark ? 0.22 : 0.16,
                  ),
                  valueColor: AlwaysStoppedAnimation<Color>(
                    widget.ratio >= 0.9
                        ? const Color(0xFFEF4444)
                        : paper.tokens.accent,
                  ),
                ),
              ),
              if (widget.cachedTokens > 0) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Icon(
                      Icons.bolt_rounded,
                      size: 13.5,
                      color: Color(0xFF10B981),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      zh
                          ? '缓存命中 $cachePct% (${AiContextQuotaPill.formatTokensShort(widget.cachedTokens)})'
                          : 'Cache hit $cachePct% (${AiContextQuotaPill.formatTokensShort(widget.cachedTokens)})',
                      style: TextStyle(
                        fontSize: 11.2,
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFF059669),
                      ),
                    ),
                  ],
                ),
              ],
              if (acc != null) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Container(
                    height: 1,
                    color: paper.tokens.borderRgb.withValues(
                      alpha: dark ? 0.10 : 0.08,
                    ),
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        zh
                            ? '${acc.engine.label} 剩余额度 · ${acc.displayAlias}'
                            : '${acc.engine.label} Quota · ${acc.displayAlias}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.2,
                          fontWeight: FontWeight.w700,
                          color: paper.ink,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 26,
                      height: 26,
                      child: IconButton(
                        key: const ValueKey('ai-quota-refresh-btn'),
                        padding: EdgeInsets.zero,
                        iconSize: 15,
                        tooltip: zh ? '刷新额度' : 'Refresh quota',
                        onPressed: _refreshing ? null : _refresh,
                        icon: _refreshing
                            ? const SizedBox(
                                width: 12,
                                height: 12,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.8,
                                ),
                              )
                            : Icon(
                                Icons.refresh_rounded,
                                color: paper.inkMuted,
                              ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                if (groups.isEmpty)
                  Text(
                    zh ? '暂未获取到额度信息，点击右上角刷新' : 'No quota data yet. Tap refresh.',
                    style: TextStyle(fontSize: 11.5, color: paper.inkMuted),
                  )
                else
                  for (final entry in groups.entries) ...[
                    if (groups.length > 1)
                      Padding(
                        padding: const EdgeInsets.only(top: 4, bottom: 4),
                        child: Text(
                          entry.key,
                          style: TextStyle(
                            fontSize: 11.2,
                            fontWeight: FontWeight.w600,
                            color: paper.inkMuted,
                          ),
                        ),
                      ),
                    for (final w in _sortedQuotaWindows(entry.value))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 7),
                        child: _QuotaBarRow(window: w, zh: zh),
                      ),
                  ],
              ],
            ],
          ),
        );
      },
    );
  }

  static List<AgentQuotaWindow> _sortedQuotaWindows(
    List<AgentQuotaWindow> list,
  ) {
    final copy = List<AgentQuotaWindow>.from(list);
    copy.sort((a, b) {
      if (a.isFiveHour != b.isFiveHour) return a.isFiveHour ? -1 : 1;
      if (a.isWeekly != b.isWeekly) return a.isWeekly ? 1 : -1;
      return a.label.compareTo(b.label);
    });
    return copy;
  }
}

class _QuotaBarRow extends StatelessWidget {
  const _QuotaBarRow({required this.window, required this.zh});

  final AgentQuotaWindow window;
  final bool zh;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final pct = window.remainingPercent.clamp(0, 100);
    final color = pct <= 15
        ? const Color(0xFFEF4444)
        : (pct <= 35 ? const Color(0xFFF59E0B) : const Color(0xFF10B981));
    final title = window.isFiveHour
        ? (zh ? '5 小时额度' : '5-Hour Limit')
        : (window.isWeekly
              ? (zh ? '每周额度' : 'Weekly Limit')
              : window.label);
    final reset = window.resetCountdown(zh: zh);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: paper.ink,
              ),
            ),
            if (reset.isNotEmpty) ...[
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  reset,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.6, color: paper.inkSubtle),
                ),
              ),
            ] else
              const Spacer(),
            Text(
              '$pct%',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 3.5),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LinearProgressIndicator(
            value: pct / 100.0,
            minHeight: 4,
            backgroundColor: paper.inkSubtle.withValues(
              alpha: dark ? 0.20 : 0.14,
            ),
            valueColor: AlwaysStoppedAnimation<Color>(color),
          ),
        ),
      ],
    );
  }
}
