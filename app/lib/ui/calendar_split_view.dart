import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../l10n/ui_text.dart';
import '../theme/app_theme.dart';

/// Drag updates are confined to this split, not the calendar store or whole page.
class CalendarSplitView extends StatefulWidget {
  const CalendarSplitView({
    super.key,
    required this.fraction,
    required this.rows,
    required this.minCellHeight,
    required this.headerHeight,
    required this.monthBuilder,
    required this.agenda,
    required this.onChanged,
  });
  final double fraction, minCellHeight, headerHeight;
  final int rows;
  final Widget Function(double cellHeight) monthBuilder;
  final Widget agenda;
  final ValueChanged<double> onChanged;
  @override
  State<CalendarSplitView> createState() => _CalendarSplitViewState();
}

class _CalendarSplitViewState extends State<CalendarSplitView> {
  late double _fraction;
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    _fraction = widget.fraction;
  }

  @override
  void didUpdateWidget(covariant CalendarSplitView old) {
    super.didUpdateWidget(old);
    if (old.fraction != widget.fraction) _fraction = widget.fraction;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final paper = PaperPalette.of(context);
      final scheme = Theme.of(context).colorScheme;
      final minimum = widget.headerHeight + widget.rows * widget.minCellHeight;
      final height = math.max(constraints.maxHeight, minimum + 180);
      final monthHeight = (_fraction * height).clamp(minimum, height - 180);
      void move(double delta) => setState(
        () => _fraction =
            ((monthHeight + delta).clamp(minimum, height - 180) / height).clamp(
              .3,
              .8,
            ),
      );
      final content = SizedBox(
        height: height,
        child: Column(
          children: [
            SizedBox(
              height: monthHeight,
              child: widget.monthBuilder(
                (monthHeight - widget.headerHeight) / widget.rows,
              ),
            ),
            Semantics(
              label: uiLabel(context, "Resize Month Grid and Agenda"),
              hint: uiLabel(
                context,
                "Drag up or down, or use the increase and decrease actions",
              ),
              onIncrease: () {
                move(24);
                widget.onChanged(_fraction);
              },
              onDecrease: () {
                move(-24);
                widget.onChanged(_fraction);
              },
              child: MouseRegion(
                cursor: SystemMouseCursors.resizeUpDown,
                onEnter: (_) => setState(() => _hovered = true),
                onExit: (_) => setState(() => _hovered = false),
                child: GestureDetector(
                  key: const ValueKey('calendar-resize-handle'),
                  behavior: HitTestBehavior.opaque,
                  onVerticalDragUpdate: (details) => move(details.delta.dy),
                  onVerticalDragEnd: (_) => widget.onChanged(_fraction),
                  onDoubleTap: () {
                    setState(() => _fraction = .53);
                    widget.onChanged(_fraction);
                  },
                  child: SizedBox(
                    height: 24,
                    width: double.infinity,
                    child: Center(
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 120),
                        width: _hovered ? 48 : 38,
                        height: 4,
                        decoration: BoxDecoration(
                          color: _hovered
                              ? scheme.primary.withValues(alpha: 0.65)
                              : paper.listDividerSoft,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(child: widget.agenda),
          ],
        ),
      );
      return height > constraints.maxHeight + 1
          ? SingleChildScrollView(child: content)
          : content;
    },
  );
}
