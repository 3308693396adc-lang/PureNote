import 'package:flutter/material.dart';

import '../calendar/calendar_controller.dart';
import '../calendar/calendar_event.dart';
import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import '../util/ids.dart';
import 'components.dart';
import 'page_backdrop.dart';

class CalendarEventPage extends StatefulWidget {
  const CalendarEventPage({
    super.key,
    required this.controller,
    required this.day,
    this.event,
  });
  final CalendarController controller;
  final CalendarDay day;
  final CalendarEvent? event;
  @override
  State<CalendarEventPage> createState() => _CalendarEventPageState();
}

class _CalendarEventPageState extends State<CalendarEventPage> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _title, _note;
  late final String _id;
  late final Object _vault;
  late CalendarDay _date;
  late bool _allDay;
  late int _start, _end;
  late CalendarRepeat _repeat;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final event = widget.event;
    _vault = widget.controller.vaultIdentity;
    _id = event?.id ?? newId();
    _title = TextEditingController(text: event?.title ?? '');
    _note = TextEditingController(text: event?.note ?? '');
    _date = event?.date ?? widget.day;
    _allDay = event?.allDay ?? false;
    _start = event?.startMinute ?? 540;
    _end = event?.endMinute ?? 600;
    _repeat = event?.repeat ?? CalendarRepeat.none;
  }

  @override
  void dispose() {
    _title.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _date.localDateTime,
      currentDate: widget.controller.today.localDateTime,
      firstDate: DateTime(1),
      lastDate: DateTime(9999, 12, 31),
    );
    if (date != null && mounted) {
      setState(() => _date = CalendarDay.fromLocal(date));
    }
  }

  Future<void> _pickTime(bool start) async {
    final minute = start ? _start : _end;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minute ~/ 60, minute: minute % 60),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (time == null || !mounted) return;
    setState(() {
      if (start) {
        _start = time.hour * 60 + time.minute;
      } else {
        _end = time.hour * 60 + time.minute;
      }
      _error = null;
    });
  }

  Future<void> _deleteEvent() async {
    final existing = widget.event;
    if (existing == null || _saving) return;
    final repeated = existing.repeat != CalendarRepeat.none;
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
              padding: const EdgeInsets.fromLTRB(22, 22, 22, 16),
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
                        'This event repeats ${existing.repeatLabel}. Choose what to delete.',
                        style: Theme.of(dialogContext).textTheme.bodyMedium
                            ?.copyWith(color: paper.inkMuted),
                      )
                    : Text(
                        existing.title,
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
                      OutlinedButton(
                        onPressed: () => Navigator.pop(dialogContext, 'day'),
                        child: const UiText('This Occurrence'),
                      ),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: Theme.of(
                          dialogContext,
                        ).colorScheme.error,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () => Navigator.pop(dialogContext, 'series'),
                      child: UiText(
                        repeated ? 'Entire Series' : AppText.delete,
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
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.controller.delete(
        existing,
        widget.day,
        entireSeries: choice == 'series',
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = uiLabel(
            context,
            '$error'.replaceFirst('Bad state: ', ''),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    if (!_allDay && _end <= _start) {
      setState(
        () => _error = uiLabel(
          context,
          'The end must be later than the start and on the same day.',
        ),
      );
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      if (!identical(_vault, widget.controller.vaultIdentity)) {
        throw StateError(
          uiLabel(
            context,
            'The vault changed. Reopen the event before editing.',
          ),
        );
      }
      final previous = widget.event;
      var completed = {...?previous?.completedDates};
      if (_repeat == CalendarRepeat.none) {
        final done = previous != null && previous.completedOn(previous.date);
        completed = done ? {'$_date'} : {};
      }
      final draft = CalendarEvent(
        id: _id,
        title: _title.text.trim(),
        date: _date,
        allDay: _allDay,
        startMinute: _allDay ? null : _start,
        endMinute: _allDay ? null : _end,
        note: _note.text.trim(),
        repeat: _repeat,
        completedDates: completed,
        excludedDates: _repeat == CalendarRepeat.none
            ? {}
            : previous?.excludedDates ?? {},
        revision: previous?.revision,
        original: previous?.original ?? {},
      );
      await widget.controller.save(draft);
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = uiLabel(
            context,
            '$error'.replaceFirst('Bad state: ', ''),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _weekdayLabel(BuildContext context, int weekday) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    const zhDays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    const enDays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return zh ? zhDays[weekday - 1] : enDays[weekday - 1];
  }

  String _durationBadge(BuildContext context) {
    final diff = _end - _start;
    if (diff <= 0) return uiLabel(context, 'Invalid range');
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final hours = diff ~/ 60;
    final mins = diff % 60;
    if (hours > 0 && mins > 0) {
      return zh ? '$hours小时$mins分' : '${hours}h ${mins}m';
    }
    if (hours > 0) {
      return zh ? '$hours小时' : '${hours}h';
    }
    return zh ? '$mins分钟' : '${mins}m';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final compactBar = screenWidth < 380;

    return PopScope(
      canPop: !_saving,
      child: PageBackdrop(
        slot: 'records',
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            flexibleSpace: const DesktopTitleBarDragRegion(),
            titleSpacing: 6,
            title: UiText(
              widget.event == null ? AppText.newEvent : AppText.editEvent,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: EditorialStyle.bookCoverTitle(context, size: 17),
            ),
            actions: [
              if (widget.event != null)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: IconButton(
                    key: const ValueKey('event-delete-button'),
                    tooltip: uiLabel(context, 'Delete Event'),
                    onPressed: _saving ? null : _deleteEvent,
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      color: scheme.error,
                      size: 20,
                    ),
                  ),
                ),
              Padding(
                padding: EdgeInsets.only(right: compactBar ? 8 : 14),
                child: Center(
                  child: FilledButton(
                    key: const ValueKey('event-save-capsule'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 38),
                      padding: EdgeInsets.symmetric(
                        horizontal: compactBar ? 14 : 18,
                        vertical: 8,
                      ),
                      shape: const StadiumBorder(),
                    ),
                    onPressed: _saving ? null : _save,
                    child: UiText(_saving ? 'Saving...' : AppText.save),
                  ),
                ),
              ),
              const DesktopWindowControls(inAppBar: true),
            ],
          ),
          body: SafeArea(
            top: false,
            child: PureCenteredBody(
              maxWidth: RecordingStyle.innerPageMaxWidth,
              child: Form(
                key: _form,
                child: ListView(
                  padding: EdgeInsets.fromLTRB(
                    compactBar ? 12 : 20,
                    16,
                    compactBar ? 12 : 20,
                    32 + MediaQuery.viewInsetsOf(context).bottom * .05,
                  ),
                  children: [
                    // Precision Studio Event Sheet Canvas
                    LiquidCard(
                      key: const ValueKey('calendar-event-stationery'),
                      radius: 22,
                      padding: EdgeInsets.zero,
                      child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Padding(
                                padding: EdgeInsets.fromLTRB(
                                  compactBar ? 16 : 26,
                                  22,
                                  compactBar ? 16 : 26,
                                  24,
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    // Eyebrow + civil date seal
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 6,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      alignment: WrapAlignment.spaceBetween,
                                      children: [
                                        UiText(
                                          'Almanac Schedule',
                                          style: EditorialStyle.eyebrow(
                                            context,
                                          ),
                                        ),
                                        PaperStatusBadge(
                                          icon: Icons.wb_sunny_outlined,
                                          label: _weekdayLabel(
                                            context,
                                            _date.weekday,
                                          ),
                                          localize: false,
                                        ),
                                      ],
                                    ),
                                    if (widget.event?.repeat != null &&
                                        widget.event!.repeat !=
                                            CalendarRepeat.none) ...[
                                      const SizedBox(height: 12),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 9,
                                        ),
                                        decoration: BoxDecoration(
                                          color: paper.accentSoft,
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                          border: Border.all(
                                            color: scheme.primary.withValues(
                                              alpha: 0.25,
                                            ),
                                          ),
                                        ),
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Icon(
                                              Icons.repeat_rounded,
                                              size: 16,
                                              color: scheme.primary,
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: UiText(
                                                'Changes apply to the entire repeating series. The date is its first occurrence.',
                                                style: theme.textTheme.bodySmall
                                                    ?.copyWith(
                                                      color: paper.ink,
                                                    ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: 14),

                                    // Borderless Stationery Title Input
                                    TextFormField(
                                      key: const ValueKey('event-title'),
                                      controller: _title,
                                      enabled: !_saving,
                                      maxLength: 200,
                                      textInputAction: TextInputAction.next,
                                      style: EditorialStyle.mastheadTitle(
                                        context,
                                        size: compactBar ? 20 : 24,
                                      ),
                                      decoration: InputDecoration(
                                        hintText: uiLabel(
                                          context,
                                          AppText.title,
                                        ),
                                        hintStyle:
                                            EditorialStyle.mastheadTitle(
                                              context,
                                              size: compactBar ? 20 : 24,
                                            ).copyWith(
                                              color: paper.inkSubtle,
                                              fontWeight: FontWeight.w500,
                                            ),
                                        counterText: '',
                                        filled: false,
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                              vertical: 6,
                                            ),
                                        border: InputBorder.none,
                                        enabledBorder: InputBorder.none,
                                        focusedBorder: InputBorder.none,
                                        errorBorder: InputBorder.none,
                                        focusedErrorBorder: InputBorder.none,
                                      ),
                                      validator: (value) =>
                                          value == null || value.trim().isEmpty
                                          ? uiLabel(
                                              context,
                                              'Enter an event title.',
                                            )
                                          : null,
                                    ),
                                    Divider(
                                      height: 12,
                                      color: paper.listDividerSoft,
                                    ),
                                    const SizedBox(height: 14),

                                    // Date Selection Engraved Plaque
                                    Material(
                                      color: paper.subtleFill.withValues(
                                        alpha: dark ? 0.65 : 0.72,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(16),
                                        side: BorderSide(
                                          color: paper.listDividerSoft,
                                        ),
                                      ),
                                      child: InkWell(
                                        key: const ValueKey(
                                          'event-date-plaque',
                                        ),
                                        borderRadius: BorderRadius.circular(16),
                                        onTap: _saving ? null : _pickDate,
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 12,
                                          ),
                                          child: Row(
                                            children: [
                                              IconBadge(
                                                Icons.calendar_today_outlined,
                                                size: 38,
                                                color: scheme.primary,
                                              ),
                                              const SizedBox(width: 12),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    UiText(
                                                      'Civil Date',
                                                      style: theme
                                                          .textTheme
                                                          .labelSmall
                                                          ?.copyWith(
                                                            color:
                                                                paper.inkMuted,
                                                          ),
                                                    ),
                                                    const SizedBox(height: 2),
                                                    UiText(
                                                      '${_repeat == CalendarRepeat.none ? 'Date' : 'First Date'}: ${_date.year}-${_date.month}-${_date.day}',
                                                      style:
                                                          EditorialStyle.tabular(
                                                            EditorialStyle.bookCoverTitle(
                                                              context,
                                                              size: 15.5,
                                                            ),
                                                          ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              Icon(
                                                Icons.unfold_more_rounded,
                                                size: 18,
                                                color: paper.inkMuted,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 12),

                                    // All-Day vs Timed Segmented Switcher
                                    _buildScheduleModeSegment(context),

                                    // Start / End Time Twin Plaques
                                    if (!_allDay) ...[
                                      const SizedBox(height: 12),
                                      _buildTimeRangePlaques(context),
                                    ],

                                    const SizedBox(height: 22),

                                    // Repeat Rule Segmented Panel
                                    PaperSectionHeader(
                                      title: 'Repeat',
                                      icon: Icons.repeat_rounded,
                                      padding: const EdgeInsets.only(
                                        bottom: 10,
                                      ),
                                    ),
                                    _buildRepeatSelector(context),

                                    const SizedBox(height: 22),

                                    // Stationery Notes Folio
                                    PaperSectionHeader(
                                      title: 'Notes (optional)',
                                      icon: Icons.notes_rounded,
                                      padding: const EdgeInsets.only(
                                        bottom: 10,
                                      ),
                                    ),
                                    Container(
                                      decoration: BoxDecoration(
                                        color: paper.subtleFill.withValues(
                                          alpha: 0.55,
                                        ),
                                        borderRadius: BorderRadius.circular(16),
                                        border: Border.all(
                                          color: paper.listDividerSoft,
                                        ),
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                        vertical: 10,
                                      ),
                                      child: TextFormField(
                                        key: const ValueKey('event-note'),
                                        controller: _note,
                                        enabled: !_saving,
                                        minLines: 4,
                                        maxLines: 9,
                                        maxLength: 10000,
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(height: 1.68),
                                        decoration: InputDecoration(
                                          hintText: uiLabel(
                                            context,
                                            'Jot down context, agenda or preparation notes…',
                                          ),
                                          counterText: '',
                                          filled: false,
                                          contentPadding: EdgeInsets.zero,
                                          border: InputBorder.none,
                                          enabledBorder: InputBorder.none,
                                          focusedBorder: InputBorder.none,
                                        ),
                                      ),
                                    ),

                                    if (_error != null) ...[
                                      const SizedBox(height: 16),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 10,
                                        ),
                                        decoration: BoxDecoration(
                                          color: scheme.errorContainer,
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                          border: Border.all(
                                            color: scheme.error.withValues(
                                              alpha: 0.35,
                                            ),
                                          ),
                                        ),
                                        child: Row(
                                          children: [
                                            Icon(
                                              Icons.error_outline_rounded,
                                              size: 18,
                                              color: scheme.error,
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                _error!,
                                                style: theme.textTheme.bodySmall
                                                    ?.copyWith(
                                                      color: scheme
                                                          .onErrorContainer,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                    if (_saving)
                                      const Padding(
                                        padding: EdgeInsets.only(top: 16),
                                        child: LinearProgressIndicator(
                                          minHeight: 2.5,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
  }

  Widget _buildScheduleModeSegment(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final textScale = MediaQuery.textScalerOf(context).scale(14);

    Widget option({
      required Key key,
      required IconData icon,
      required String label,
      required bool selected,
      required VoidCallback? onTap,
    }) {
      return Material(
        color: selected ? paper.elevated : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(11),
          side: selected
              ? BorderSide(
                  color: scheme.primary.withValues(alpha: 0.45),
                  width: 1.1,
                )
              : BorderSide.none,
        ),
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(11),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: selected ? scheme.primary : paper.inkMuted,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: UiText(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? scheme.primary : paper.inkMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: paper.slotTrackFill,
        borderRadius: BorderRadius.circular(14),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final timedChip = option(
            key: const ValueKey('event-mode-timed'),
            icon: Icons.schedule_rounded,
            label: 'Time Slot',
            selected: !_allDay,
            onTap: _saving
                ? null
                : () => setState(() {
                    _allDay = false;
                    _error = null;
                  }),
          );
          final allDayChip = option(
            key: const ValueKey('event-mode-all-day'),
            icon: Icons.wb_twilight_rounded,
            label: 'All Day',
            selected: _allDay,
            onTap: _saving
                ? null
                : () => setState(() {
                    _allDay = !_allDay;
                    _error = null;
                  }),
          );
          if (constraints.maxWidth < 290 && textScale > 18) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [timedChip, const SizedBox(height: 4), allDayChip],
            );
          }
          return Row(
            children: [
              Expanded(child: timedChip),
              const SizedBox(width: 6),
              Expanded(child: allDayChip),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTimeRangePlaques(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final invalid = _end <= _start;
    final textScale = MediaQuery.textScalerOf(context).scale(14);

    Widget timePlaque({
      required Key key,
      required String label,
      required int minute,
      required VoidCallback? onTap,
    }) {
      final formatted = CalendarEvent.formatMinute(minute);
      return Material(
        color: paper.surfacePillWhiteTop.withValues(alpha: 0.90),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(15),
          side: BorderSide(
            color: invalid
                ? scheme.error.withValues(alpha: 0.65)
                : paper.specularTopColor.withValues(alpha: 0.70),
          ),
        ),
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(15),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: UiText(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: paper.inkMuted,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.access_time_rounded,
                      size: 14,
                      color: invalid ? scheme.error : scheme.primary,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  formatted,
                  style: EditorialStyle.tabular(
                    EditorialStyle.bookCoverTitle(context, size: 19),
                  ).copyWith(color: invalid ? scheme.error : paper.ink),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final startCard = timePlaque(
          key: const ValueKey('event-start-plaque'),
          label: 'Start',
          minute: _start,
          onTap: _saving ? null : () => _pickTime(true),
        );
        final endCard = timePlaque(
          key: const ValueKey('event-end-plaque'),
          label: 'End',
          minute: _end,
          onTap: _saving ? null : () => _pickTime(false),
        );
        final badge = PaperStatusBadge(
          icon: invalid
              ? Icons.warning_amber_rounded
              : Icons.timelapse_rounded,
          label: _durationBadge(context),
          color: invalid ? scheme.error : scheme.primary,
          localize: false,
        );

        if (constraints.maxWidth < 360 || textScale > 19) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              startCard,
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Center(child: badge),
              ),
              endCard,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: startCard),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Icon(
                    Icons.arrow_forward_rounded,
                    size: 18,
                    color: paper.inkSubtle,
                  ),
                ),
                Expanded(child: endCard),
              ],
            ),
            const SizedBox(height: 8),
            Align(alignment: Alignment.centerRight, child: badge),
          ],
        );
      },
    );
  }

  Widget _buildRepeatSelector(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final textScale = MediaQuery.textScalerOf(context).scale(14);
    const items = <(CalendarRepeat, String, IconData)>[
      (CalendarRepeat.none, 'Does Not Repeat', Icons.looks_one_outlined),
      (CalendarRepeat.daily, AppText.daily, Icons.wb_sunny_outlined),
      (CalendarRepeat.weekly, AppText.weekly, Icons.date_range_outlined),
    ];

    Widget chip(CalendarRepeat value, String label, IconData icon) {
      final active = _repeat == value;
      return Material(
        color: active ? paper.accentSoft : paper.subtleFill,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(13),
          side: BorderSide(
            color: active
                ? scheme.primary.withValues(alpha: 0.55)
                : paper.listDividerSoft,
            width: active ? 1.2 : 1.0,
          ),
        ),
        child: InkWell(
          key: ValueKey('event-repeat-${value.name}'),
          borderRadius: BorderRadius.circular(13),
          onTap: _saving ? null : () => setState(() => _repeat = value),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  active ? Icons.check_circle_rounded : icon,
                  size: 16,
                  color: active ? scheme.primary : paper.inkMuted,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: UiText(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                      color: active ? scheme.primary : paper.ink,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 430 || textScale > 18) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0) const SizedBox(height: 6),
                chip(items[i].$1, items[i].$2, items[i].$3),
              ],
            ],
          );
        }
        return Row(
          children: [
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(child: chip(items[i].$1, items[i].$2, items[i].$3)),
            ],
          ],
        );
      },
    );
  }
}
