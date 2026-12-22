import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../calendar/calendar_event.dart';
import '../l10n/ui_text.dart';
import '../theme/app_theme.dart';
import 'components.dart';

class CalendarMonth extends StatelessWidget {
  const CalendarMonth({
    super.key,
    required this.month,
    required this.selected,
    required this.today,
    required this.counts,
    required this.onSelect,
    required this.onMonth,
    required this.onPickDate,
    this.cellHeight,
    this.dateScale = 1,
  });
  final CalendarDay month, selected, today;
  final Map<int, int> counts;
  final ValueChanged<CalendarDay> onSelect, onMonth;
  final VoidCallback onPickDate;
  final double? cellHeight;
  final double dateScale;

  void _move(int offset) {
    final moved = DateTime.utc(month.year, month.month + offset, 1);
    onMonth(CalendarDay.fromLocal(moved));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final scheme = theme.colorScheme;
    final first = CalendarDay(month.year, month.month, 1);
    final leading = first.weekday - 1;
    final rows = ((leading + month.daysInMonth) / 7).ceil();
    final cellHeight = math.max(
      this.cellHeight ?? 48.0,
      MediaQuery.textScalerOf(context).scale(14 * dateScale) * 1.2 + 16,
    );
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final weekdayLabels = chinese
        ? const ['一', '二', '三', '四', '五', '六', '日']
        : const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

    return LiquidCard(
      radius: 16,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: uiLabel(context, 'Previous Month'),
                visualDensity: VisualDensity.compact,
                onPressed: month.year == 1 && month.month == 1
                    ? null
                    : () => _move(-1),
                icon: Icon(
                  Icons.chevron_left_rounded,
                  color: paper.inkMuted,
                ),
              ),
              Expanded(
                child: Center(
                  child: TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      backgroundColor: paper.subtleFill,
                      shape: const StadiumBorder(),
                    ),
                    onPressed: onPickDate,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            chinese
                                ? '${month.year}年${month.month}月'
                                : '${month.year}-${month.month}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: EditorialStyle.tabular(
                              TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.2,
                                color: paper.ink,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 16,
                          color: paper.inkMuted,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: uiLabel(context, 'Next Month'),
                visualDensity: VisualDensity.compact,
                onPressed: month.year == 9999 && month.month == 12
                    ? null
                    : () => _move(1),
                icon: Icon(
                  Icons.chevron_right_rounded,
                  color: paper.inkMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.only(bottom: 6),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: paper.listDividerSoft)),
            ),
            child: Row(
              children: [
                for (var idx = 0; idx < weekdayLabels.length; idx++)
                  Expanded(
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          weekdayLabels[idx],
                          maxLines: 1,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 11.5,
                            color: idx >= 5 ? paper.inkSubtle : paper.inkMuted,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Table(
            children: [
              for (var row = 0; row < rows; row++)
                TableRow(
                  children: [
                    for (var col = 0; col < 7; col++)
                      if (row * 7 + col - leading + 1 < 1 ||
                          row * 7 + col - leading + 1 > month.daysInMonth)
                        SizedBox(height: cellHeight)
                      else
                        _day(
                          context,
                          CalendarDay(
                            month.year,
                            month.month,
                            row * 7 + col - leading + 1,
                          ),
                          cellHeight,
                          scheme,
                          paper,
                        ),
                  ],
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _day(
    BuildContext context,
    CalendarDay day,
    double height,
    ColorScheme scheme,
    PaperPalette paper,
  ) {
    final active = selected == day;
    final isToday = today == day;
    final count = counts[day.day] ?? 0;
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final label = chinese
        ? '${day.year}-${day.month}-${day.day}${isToday ? '，今天' : ''}${count > 0 ? '，日程：$count' : ''}'
        : '${day.year}-${day.month}-${day.day}${isToday ? ', today' : ''}${count > 0 ? ', events: $count' : ''}';
    return SizedBox(
      height: height,
      child: Semantics(
        label: label,
        selected: active,
        button: true,
        onTap: () => onSelect(day),
        child: ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: TextButton(
              key: ValueKey('calendar-day-$day'),
              onPressed: () => onSelect(day),
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                foregroundColor: active
                    ? scheme.onPrimary
                    : isToday
                    ? scheme.primary
                    : paper.ink,
                backgroundColor: active
                    ? scheme.primary
                    : isToday
                    ? paper.accentSoft
                    : Colors.transparent,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: !active && isToday
                      ? BorderSide(
                          color: scheme.primary.withValues(alpha: 0.35),
                        )
                      : BorderSide.none,
                ),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '${day.day}',
                      maxLines: 1,
                      style: EditorialStyle.tabular(
                        TextStyle(
                          fontSize: 13.5 * dateScale,
                          height: 1.2,
                          fontWeight: active || isToday
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Container(
                    key: count > 0 ? ValueKey('calendar-dot-$day') : null,
                    width: active && count > 0 ? 10 : 4.5,
                    height: 4.5,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: count > 0
                          ? (active
                                ? scheme.onPrimary.withValues(alpha: 0.92)
                                : scheme.primary)
                          : Colors.transparent,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
