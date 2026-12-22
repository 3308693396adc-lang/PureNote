import 'package:flutter/material.dart';

import '../ai/ai_usage.dart';
import '../focus/focus_foreground.dart';
import '../theme/app_theme.dart';

/// Small bottom-right annotation; long press/hover exposes the accounting basis.
class AiUsageBadge extends StatelessWidget {
  const AiUsageBadge({super.key, required this.usage});
  final AiUsage usage;

  @override
  Widget build(BuildContext context) {
    if (usage.isEmpty) return const SizedBox.shrink();
    final paper = PaperPalette.of(context);
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final tokens = usage.reported == 0
        ? (zh ? 'Token 未返回' : 'Tokens unavailable')
        : '${usage.total} tokens${usage.missing > 0 ? '+' : ''}';
    final cost = usage.reported == 0 || usage.unpriced >= usage.reported
        ? (zh ? '费用未知' : 'Cost unavailable')
        : '≈¥${usage.minCny.toStringAsFixed(4)}–${usage.maxCny.toStringAsFixed(4)}'
              '${usage.missing + usage.unpriced > 0 ? '+' : ''}';
    final detail = zh
        ? '接口已报告：输入 ${usage.input} / 输出 ${usage.output} tokens；缓存命中 ${usage.cached}。'
              '\n${usage.missing} 次请求未返回用量，${usage.unpriced} 次未配置价格。重试用量计入累计。'
              '\n费用按 DeepSeek 官方 2026-11-15 人民币价格估算，范围包含峰谷时段及未知缓存；以服务商账单为准。'
        : 'Reported input ${usage.input} / output ${usage.output} tokens; cached ${usage.cached}.'
              '\n${usage.missing} requests without usage, ${usage.unpriced} without pricing. Retries are included.'
              '\nEstimate uses official DeepSeek CNY tariffs dated 2026-11-15; range covers peak/off-peak and unknown cache. Provider bill is authoritative.';
    return Align(
      alignment: Alignment.centerRight,
      child: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Tooltip(
          message: detail,
          child: Text(
            '$tokens · $cost',
            textAlign: TextAlign.right,
            style: EditorialStyle.tabular(
              Theme.of(context).textTheme.labelSmall?.copyWith(
                fontSize: 11,
                color: paper.inkSubtle,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class KnowledgeUsageBadge extends StatelessWidget {
  const KnowledgeUsageBadge({super.key, required this.ledger, this.live});
  final AiUsageLedger ledger;
  final AiUsage? live;

  @override
  Widget build(BuildContext context) {
    if (live != null) return AiUsageBadge(usage: live!);
    return FutureBuilder<AiUsage>(
      future: ledger.read(),
      builder: (context, snapshot) => snapshot.hasData
          ? AiUsageBadge(usage: snapshot.data!)
          : const SizedBox.shrink(),
    );
  }
}

class BackgroundWorkNotice extends StatelessWidget {
  const BackgroundWorkNotice({super.key, required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 4,
      children: [
        Text(
          message,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: paper.inkMuted),
        ),
        TextButton(
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          onPressed: FocusForeground.openSettings,
          child: const Text('后台设置'),
        ),
      ],
    );
  }
}
