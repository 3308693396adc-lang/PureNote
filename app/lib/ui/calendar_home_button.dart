import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../calendar/calendar_controller.dart';
import '../calendar/calendar_event.dart';
import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../settings/app_settings.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import 'calendar_page.dart';
import 'components.dart';

class CalendarHomeButton extends StatelessWidget {
  const CalendarHomeButton({
    super.key,
    required this.controller,
    required this.settings,
    this.compact = false,
    this.asSidebarItem = false,
    this.collapsed = false,
    this.beforeOpen,
  });

  final CalendarController controller;
  final AppSettings settings;
  final bool compact;
  final bool asSidebarItem;
  final bool collapsed;
  final VoidCallback? beforeOpen;

  void _open(BuildContext context, {CalendarDay? day, bool create = false}) {
    beforeOpen?.call();
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => CalendarPage(
          controller: controller,
          settings: settings,
          initialDay: day,
          createOnOpen: create,
        ),
      ),
    );
  }

  Future<void> _preview(BuildContext home) async {
    controller.updateToday();
    unawaited(controller.refresh());
    final alignLeft = asSidebarItem;
    await showDialog<void>(
      context: home,
      barrierColor: Colors.black.withValues(alpha: 0.16),
      builder: (popup) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        alignment: alignLeft ? Alignment.topLeft : Alignment.topRight,
        insetPadding: EdgeInsets.fromLTRB(
          alignLeft ? (collapsed ? 76 : 236) : 16,
          60,
          16,
          16,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 400,
            maxHeight: math.min(480, MediaQuery.sizeOf(popup).height * .72),
          ),
          child: GlassSurface(
            radius: 18,
            elevation: 1.4,
            crispSurface: true,
            child: AnimatedBuilder(
              animation: controller,
              builder: (context, _) {
                final items = controller.upcoming();
                final paper = PaperPalette.of(context);
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 8, 6),
                      child: Row(
                        children: [
                          Icon(
                            Icons.calendar_month_rounded,
                            size: 18,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: UiText(
                              "Upcoming Events",
                              style: Theme.of(context).textTheme.titleSmall
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: uiLabel(context, "Close Preview"),
                            onPressed: () => Navigator.pop(popup),
                            icon: const Icon(Icons.close_rounded, size: 19),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 4),
                    if (controller.loading)
                      const LinearProgressIndicator(minHeight: 2),
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        children: [
                          if (controller.hasIssue)
                            Padding(
                              padding: const EdgeInsets.all(8),
                              child: UiText(
                                controller.error ??
                                    "Some events could not be read. Original files are retained.",
                              ),
                            ),
                          if (items.isEmpty)
                            Padding(
                              padding: const EdgeInsets.all(20),
                              child: UiText(
                                "No pending events in the next 30 days",
                                textAlign: TextAlign.center,
                                style: TextStyle(color: paper.inkMuted),
                              ),
                            ),
                          for (final item in items)
                            ListTile(
                              dense: true,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              title: Text(
                                item.event.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                '${item.day == controller.today ? uiLabel(context, AppText.today) : item.day.toString()} · ${item.event.timeLabel}',
                              ),
                              onTap: () {
                                Navigator.pop(popup);
                                _open(home, day: item.day);
                              },
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                      child: Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          TextButton.icon(
                            onPressed: () {
                              Navigator.pop(popup);
                              _open(home, day: controller.today, create: true);
                            },
                            icon: const Icon(Icons.add_rounded, size: 17),
                            label: const UiText(AppText.addEvent),
                          ),
                          FilledButton.tonal(
                            onPressed: () {
                              Navigator.pop(popup);
                              _open(home);
                            },
                            child: const UiText("View All"),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final paper = PaperPalette.of(context);
    final chinese = Localizations.localeOf(context).languageCode == 'zh';

    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final dot = controller.hasToday
            ? Container(
                key: const ValueKey('calendar-today-dot'),
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: scheme.primary,
                  border: Border.all(
                    color: dark ? paper.sidebar : Colors.white,
                    width: 1.2,
                  ),
                ),
              )
            : (controller.hasIssue
                  ? Icon(Icons.error_outline, size: 12, color: scheme.error)
                  : null);

        if (asSidebarItem) {
          return StudioSidebarNavItem(
            icon: Icons.calendar_today_outlined,
            label: chinese ? '日程' : 'Calendar',
            collapsed: collapsed,
            badge: dot,
            tooltip: uiLabel(
              context,
              controller.hasIssue
                  ? "Calendar could not be loaded. Tap to check."
                  : AppText.calendar,
            ),
            onTap: () => _open(context),
            onLongPress: () => _preview(context),
          );
        }

        final boxSize = compact ? 32.0 : 44.0;
        final iconSize = compact ? 16.5 : 21.0;
        return Tooltip(
          message: uiLabel(
            context,
            controller.hasIssue
                ? "Calendar could not be loaded. Tap to check."
                : AppText.calendar,
          ),
          triggerMode: TooltipTriggerMode.manual,
          child: Semantics(
            label: uiLabel(context, AppText.calendar),
            hint: uiLabel(
              context,
              "Tap to open; hold to preview upcoming events",
            ),
            button: true,
            child: DecoratedBox(
              decoration: compact
                  ? BoxDecoration(
                      color: paper.surfacePillWhiteTop.withValues(alpha: 0.90),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: paper.specularTopColor.withValues(alpha: 0.72),
                        width: 1,
                      ),
                      boxShadow: paper.waterDropPillShadows,
                    )
                  : const BoxDecoration(),
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  borderRadius: BorderRadius.circular(compact ? 10 : 22),
                  onTap: () => _open(context),
                  onLongPress: () => _preview(context),
                  child: SizedBox(
                    width: boxSize,
                    height: boxSize,
                    child: Center(
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Icon(
                            Icons.calendar_today_outlined,
                            size: iconSize,
                            color: compact ? paper.ink : null,
                          ),
                          if (dot != null)
                            Positioned(right: -3, top: -3, child: dot),
                        ],
                      ),
                    ),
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
