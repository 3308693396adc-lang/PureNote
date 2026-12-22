import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../calendar/calendar_controller.dart';
import '../calendar/calendar_event.dart';
import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../settings/app_settings.dart';
import '../settings/text_scaling.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import 'calendar_event_page.dart';
import 'calendar_month.dart';
import 'calendar_split_view.dart';
import 'components.dart';

class CalendarPage extends StatefulWidget {
  const CalendarPage({
    super.key,
    required this.controller,
    this.settings,
    this.initialDay,
    this.createOnOpen = false,
  });
  final CalendarController controller;
  final AppSettings? settings;
  final CalendarDay? initialDay;
  final bool createOnOpen;
  @override
  State<CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends State<CalendarPage>
    with WidgetsBindingObserver {
  late CalendarDay _selected, _month, _lastToday;
  late VoidCallback _stopClock;
  final Set<String> _busy = {};
  bool _followToday = true;
  CalendarController get calendar => widget.controller;
  late final AppSettings _prefs;

  @override
  void initState() {
    super.initState();
    _prefs = widget.settings ?? AppSettings();
    _lastToday = calendar.today;
    _selected = widget.initialDay ?? calendar.today;
    _followToday = _selected == calendar.today;
    _month = CalendarDay(_selected.year, _selected.month, 1);
    _stopClock = calendar.watchClock();
    calendar.addListener(_calendarChanged);
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        calendar.refresh();
        if (widget.createOnOpen) _edit();
      }
    });
  }

  void _calendarChanged() {
    if (!mounted) return;
    if (calendar.today != _lastToday && _followToday) {
      _selected = calendar.today;
      _month = CalendarDay(_selected.year, _selected.month, 1);
    }
    _lastToday = calendar.today;
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      calendar.updateToday();
      calendar.refresh();
    }
  }

  @override
  void dispose() {
    calendar.removeListener(_calendarChanged);
    WidgetsBinding.instance.removeObserver(this);
    _stopClock();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final value = await showDatePicker(
      context: context,
      initialDate: _selected.localDateTime,
      currentDate: calendar.today.localDateTime,
      firstDate: DateTime(1),
      lastDate: DateTime(9999, 12, 31),
    );
    if (value == null || !mounted) return;
    _select(CalendarDay.fromLocal(value));
  }

  Future<void> _persistView() async {
    if (widget.settings == null) return;
    try {
      await _prefs.save();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: UiText(
              'Calendar display settings were not saved. Please retry.',
            ),
          ),
        );
      }
    }
  }

  Future<void> _viewSettings() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, update) {
          final paper = PaperPalette.of(dialogContext);
          final scheme = Theme.of(dialogContext).colorScheme;
          final datePct = '${(_prefs.calendarDateScale * 100).round()}%';
          final agendaPct = '${(_prefs.calendarAgendaScale * 100).round()}%';
          final isCustom =
              (_prefs.calendarDateScale - 1.0).abs() > 0.01 ||
              (_prefs.calendarAgendaScale - 1.0).abs() > 0.01;

          Widget scaleCard({
            required IconData icon,
            required String title,
            required String percentText,
            required double value,
            required ValueChanged<double> onChanged,
          }) {
            return Container(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
              decoration: BoxDecoration(
                color: paper.subtleFill.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: paper.listDividerSoft),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(icon, size: 17, color: scheme.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: UiText(
                          title,
                          style: Theme.of(dialogContext).textTheme.titleSmall,
                        ),
                      ),
                      PaperStatusBadge(
                        label: percentText,
                        color: scheme.primary,
                        localize: false,
                      ),
                    ],
                  ),
                  Slider(
                    semanticFormatterCallback: (v) => '${(v * 100).round()}%',
                    value: value,
                    min: .8,
                    max: 1.5,
                    divisions: 7,
                    label: percentText,
                    onChanged: onChanged,
                  ),
                ],
              ),
            );
          }

          return Dialog(
            key: const ValueKey('calendar-display-dialog'),
            backgroundColor: Colors.transparent,
            elevation: 0,
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 18,
              vertical: 20,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: GlassSurface(
                radius: 24,
                elevation: 1.35,
                crispSurface: true,
                padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                UiText(
                                  'Typography & Layout',
                                  style: EditorialStyle.eyebrow(dialogContext),
                                ),
                                const SizedBox(height: 4),
                                UiText(
                                  'Calendar Display',
                                  style: EditorialStyle.bookCoverTitle(
                                    dialogContext,
                                    size: 19,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: uiLabel(dialogContext, AppText.close),
                            onPressed: () => Navigator.pop(dialogContext),
                            icon: const Icon(Icons.close_rounded, size: 20),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      scaleCard(
                        icon: Icons.calendar_view_month_rounded,
                        title: 'Date Text Size',
                        percentText: datePct,
                        value: _prefs.calendarDateScale,
                        onChanged: (v) {
                          setState(() => _prefs.calendarDateScale = v);
                          update(() {});
                        },
                      ),
                      const SizedBox(height: 10),
                      scaleCard(
                        icon: Icons.notes_rounded,
                        title: 'Event Text Size',
                        percentText: agendaPct,
                        value: _prefs.calendarAgendaScale,
                        onChanged: (v) {
                          setState(() => _prefs.calendarAgendaScale = v);
                          update(() {});
                        },
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: paper.subtleFill,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: paper.listDividerSoft),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.drag_handle_rounded,
                              size: 17,
                              color: paper.inkMuted,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: UiText(
                                'Adjust relative to app and system text sizes. Drag the handle below the month grid to resize it.',
                                style: Theme.of(dialogContext)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(color: paper.inkMuted),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (isCustom)
                            TextButton(
                              onPressed: () {
                                setState(() {
                                  _prefs.calendarDateScale = 1.0;
                                  _prefs.calendarAgendaScale = 1.0;
                                });
                                update(() {});
                              },
                              child: const UiText(AppText.reset),
                            ),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 42),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 10,
                              ),
                              shape: const StadiumBorder(),
                            ),
                            onPressed: () => Navigator.pop(dialogContext),
                            child: const UiText(AppText.done),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
    await _persistView();
  }

  void _select(CalendarDay day) => setState(() {
    _selected = day;
    _month = CalendarDay(day.year, day.month, 1);
    _followToday = day == calendar.today;
  });

  Future<void> _edit([CalendarEvent? event]) async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => CalendarEventPage(
          controller: calendar,
          day: _selected,
          event: event,
        ),
      ),
    );
  }

  Future<void> _mutate(
    CalendarEvent event,
    Future<void> Function() action,
  ) async {
    if (_busy.contains(event.id)) return;
    setState(() => _busy.add(event.id));
    try {
      await action();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: UiText('$error'.replaceFirst('Bad state: ', '')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy.remove(event.id));
    }
  }

  Future<void> _delete(CalendarEvent event) async {
    final repeated = event.repeat != CalendarRepeat.none;
    final paper = PaperPalette.of(context);
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: GlassSurface(
          radius: 22,
          elevation: 1.4,
          crispSurface: true,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
              child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                UiText(
                  'Almanac Schedule',
                  style: EditorialStyle.eyebrow(dialogContext),
                ),
                const SizedBox(height: 6),
                UiText(
                  'Delete Event?',
                  style: Theme.of(dialogContext).textTheme.titleLarge,
                ),
                const SizedBox(height: 10),
                repeated
                    ? UiText(
                        'This event repeats ${event.repeatLabel}. Choose what to delete.',
                        style: Theme.of(dialogContext).textTheme.bodyMedium
                            ?.copyWith(color: paper.inkMuted),
                      )
                    : Text(
                        event.title,
                        style: Theme.of(dialogContext).textTheme.bodyMedium
                            ?.copyWith(color: paper.inkMuted),
                      ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(dialogContext),
                      child: const UiText(AppText.cancel),
                    ),
                    if (repeated)
                      TextButton(
                        onPressed: () => Navigator.pop(dialogContext, 'day'),
                        child: const UiText('This Occurrence'),
                      ),
                    TextButton(
                      onPressed: () => Navigator.pop(dialogContext, 'series'),
                      child: UiText(
                        repeated ? 'Entire Series' : AppText.delete,
                        style: TextStyle(
                          color: Theme.of(dialogContext).colorScheme.error,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ),
    );
    if (choice == null || !mounted) return;
    await _mutate(
      event,
      () => calendar.delete(event, _selected, entireSeries: choice == 'series'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final days = <int, int>{};
    for (var day = 1; day <= _month.daysInMonth; day++) {
      final count = calendar
          .on(CalendarDay(_month.year, _month.month, day))
          .length;
      if (count > 0) days[day] = count;
    }
    Widget month(double cellHeight) => CalendarMonth(
      cellHeight: cellHeight,
      dateScale: _prefs.calendarDateScale,
      month: _month,
      selected: _selected,
      today: calendar.today,
      counts: days,
      onSelect: _select,
      onPickDate: _pickDate,
      onMonth: (day) => setState(() {
        _month = day;
        _selected = day;
        _followToday = false;
      }),
    );
    final events = calendar.on(_selected);
    final reduced = _prefs.effectiveGlassEffects == 'reduced';
    final scheme = Theme.of(context).colorScheme;
    return LiquidAmbientCanvas(
      slot: 'records',
      reduced: reduced,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          flexibleSpace: const DesktopTitleBarDragRegion(),
          title: const UiText(AppText.calendar),
          actions: [
            IconButton(
              tooltip: uiLabel(context, 'Calendar Display Settings'),
              onPressed: _viewSettings,
              icon: const Icon(Icons.tune_rounded),
            ),
            TextButton(
              onPressed: () => _select(calendar.today),
              child: const UiText(AppText.today),
            ),
            IconButton(
              tooltip: uiLabel(context, 'Choose Date'),
              onPressed: _pickDate,
              icon: const Icon(Icons.date_range_outlined),
            ),
            const SizedBox(width: 8),
            const DesktopWindowControls(inAppBar: true),
          ],
        ),
        body: SafeArea(
          top: false,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final scaler = MediaQuery.textScalerOf(context);
              final rows =
                  ((CalendarDay(_month.year, _month.month, 1).weekday -
                              1 +
                              _month.daysInMonth) /
                          7)
                      .ceil();
              final minCell = math.max(
                48.0,
                scaler.scale(14 * _prefs.calendarDateScale) * 1.2 + 18,
              );
              final agenda = MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: RecordingTextScaler(
                    scaler,
                    _prefs.calendarAgendaScale,
                  ),
                ),
                child: Builder(
                  builder: (context) => ListView(
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 100),
                    children: _agenda(events),
                  ),
                ),
              );
              if (constraints.maxWidth >= 960) {
                return Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1180),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 410,
                            child: SingleChildScrollView(
                              child: month(math.max(54, minCell)),
                            ),
                          ),
                          const SizedBox(width: 24),
                          Expanded(child: agenda),
                        ],
                      ),
                    ),
                  ),
                );
              }
              return Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 840),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                    child: CalendarSplitView(
                      fraction: _prefs.calendarFraction,
                      rows: rows,
                      minCellHeight: minCell,
                      headerHeight:
                          math.max(48, scaler.scale(16) * 1.5 + 16) +
                          scaler.scale(12) * 1.5 +
                          34,
                      monthBuilder: month,
                      agenda: agenda,
                      onChanged: (value) {
                        _prefs.calendarFraction = value;
                        _persistView();
                      },
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        floatingActionButton: FloatingActionButton(
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          tooltip: uiLabel(context, AppText.newEvent),
          onPressed: () => _edit(),
          child: const Icon(Icons.add_rounded),
        ),
      ),
    );
  }

  Widget _buildAlmanacMasthead(
    BuildContext context,
    List<CalendarEvent> events,
  ) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final isToday = _selected == calendar.today;
    const zhWeekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    const enWeekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const enMonths = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final weekday = chinese
        ? zhWeekdays[_selected.weekday - 1]
        : enWeekdays[_selected.weekday - 1];
    final completedCount = events.where((e) => e.completedOn(_selected)).length;
    final pendingCount = events.length - completedCount;

    final dateHeadline = chinese
        ? '${_selected.month}月${_selected.day}日 · $weekday'
        : '${enMonths[_selected.month - 1]} ${_selected.day} · $weekday';

    return LiquidCard(
      key: const ValueKey('calendar-almanac-masthead'),
      margin: const EdgeInsets.only(bottom: 12),
      radius: 16,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: isToday ? scheme.primary : paper.subtleFill,
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Text(
                      _selected.day.toString().padLeft(2, '0'),
                      style: EditorialStyle.tabular(
                        TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: isToday ? scheme.onPrimary : paper.ink,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          dateHeadline,
                          style: EditorialStyle.mastheadTitle(
                            context,
                            size: 18.5,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: UiText(
                                isToday ? "Today's Almanac" : 'Almanac Folio',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: isToday
                                      ? scheme.primary
                                      : paper.inkSubtle,
                                ),
                              ),
                            ),
                            Text(
                              ' · ${_selected.year}',
                              style: EditorialStyle.tabular(
                                TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                  color: paper.inkSubtle,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              OutlinedButton.icon(
                key: const ValueKey('almanac-quick-add'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  shape: const StadiumBorder(),
                ),
                onPressed: () => _edit(),
                icon: Icon(Icons.add_rounded, size: 16, color: scheme.primary),
                label: const UiText(AppText.addEvent),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (events.isEmpty)
                PaperStatusBadge(
                  icon: Icons.check_circle_outline_rounded,
                  label: 'Clear Day',
                  color: paper.inkMuted,
                )
              else ...[
                PaperStatusBadge(
                  icon: Icons.radio_button_unchecked_rounded,
                  label: chinese ? '待办 $pendingCount' : 'Pending $pendingCount',
                  color: pendingCount > 0 ? scheme.primary : paper.inkMuted,
                  localize: false,
                ),
                PaperStatusBadge(
                  icon: Icons.check_circle_outline_rounded,
                  label: chinese
                      ? '已完成 $completedCount'
                      : 'Completed $completedCount',
                  color: completedCount > 0 ? paper.jade : paper.inkMuted,
                  localize: false,
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  List<Widget> _agenda(List<CalendarEvent> events) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final scheme = theme.colorScheme;
    return [
      _buildAlmanacMasthead(context, events),
      if (calendar.loading) const LinearProgressIndicator(minHeight: 2),
      if (calendar.hasIssue)
        LiquidCard(
          margin: const EdgeInsets.only(bottom: 10),
          radius: 16,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                calendar.error ??
                    uiLabel(
                      context,
                      'Unable to read ${calendar.snapshot.issues.length} event files. Originals are retained.',
                    ),
              ),
              TextButton(
                onPressed: calendar.refresh,
                child: const UiText('Retry Loading'),
              ),
            ],
          ),
        ),
      if (events.isEmpty && !calendar.loading)
        LiquidCard(
          radius: 18,
          padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 16),
          child: Column(
            children: [
              IconBadge(
                Icons.event_available_outlined,
                size: 46,
                color: paper.inkMuted,
              ),
              const SizedBox(height: 10),
              UiText(
                'No events on this date',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: paper.inkMuted,
                ),
              ),
            ],
          ),
        ),
      for (final event in events)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: LiquidCard(
            radius: 18,
            padding: const EdgeInsets.fromLTRB(4, 10, 4, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Checkbox(
                  semanticLabel:
                      '${uiLabel(context, event.completedOn(_selected) ? "Mark Incomplete" : AppText.done)}：${event.title}',
                  value: event.completedOn(_selected),
                  onChanged: _busy.contains(event.id)
                      ? null
                      : (value) => _mutate(
                          event,
                          () => calendar.setCompleted(event, _selected, value!),
                        ),
                ),
                Container(
                  width: 3,
                  height: 36,
                  margin: const EdgeInsets.only(top: 6, right: 10),
                  decoration: BoxDecoration(
                    color: event.completedOn(_selected)
                        ? paper.listDividerSoft
                        : scheme.primary.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Expanded(
                  child: InkWell(
                    onTap: _busy.contains(event.id) ? null : () => _edit(event),
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            event.title,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                              decoration: event.completedOn(_selected)
                                  ? TextDecoration.lineThrough
                                  : null,
                              color: event.completedOn(_selected)
                                  ? paper.inkMuted
                                  : paper.ink,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${uiLabel(context, event.timeLabel)}${event.repeat == CalendarRepeat.none ? '' : ' · ${uiLabel(context, event.repeatLabel)}'}',
                            style: EditorialStyle.tabular(
                              theme.textTheme.bodySmall?.copyWith(
                                color: paper.inkMuted,
                              ),
                            ),
                          ),
                          if (event.note.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: paper.subtleFill,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  event.note,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: uiLabel(context, 'Event actions: ${event.title}'),
                  enabled: !_busy.contains(event.id),
                  icon: const Icon(Icons.more_horiz_rounded),
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'edit',
                      child: UiText(
                        event.repeat == CalendarRepeat.none
                            ? AppText.editEvent
                            : 'Edit Repeating Series',
                      ),
                    ),
                    const PopupMenuItem(
                      value: 'delete',
                      child: UiText('Delete Event'),
                    ),
                  ],
                  onSelected: (value) {
                    if (value == 'edit') {
                      _edit(event);
                    } else {
                      _delete(event);
                    }
                  },
                ),
              ],
            ),
          ),
        ),
    ];
  }
}
