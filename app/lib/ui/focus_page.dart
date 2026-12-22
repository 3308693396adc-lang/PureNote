import 'dart:async';
import 'dart:math' as math;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../focus/focus_controller.dart';
import '../focus/focus_foreground.dart';
import '../focus/focus_summary.dart';
import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../state/app_host.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import '../vault/vault_repository.dart';
import 'book_navigation.dart';
import 'components.dart';
import 'page_backdrop.dart';

typedef _Link = ({String? book, String? note});

class FocusPage extends StatefulWidget {
  const FocusPage({super.key, required this.host, this.book, this.note});
  final AppHost host;
  final String? book, note;
  @override
  State<FocusPage> createState() => _FocusPageState();
}

class _FocusPageState extends State<FocusPage> {
  final _activity = TextEditingController();
  int _minutes = 0;
  bool _busy = false, _individual = false;
  late String? _book = widget.book, _note = widget.note;
  List<Map<String, dynamic>>? _previousRecords;
  List<FocusDay> _days = [];
  bool _wasFocusActive = false;
  int _prevRecordCount = 0;
  int _completionWaveBursts = 0;
  FocusController? _boundController;
  FocusController get controller => widget.host.focus;

  @override
  void initState() {
    super.initState();
    _bindFocusController();
  }

  @override
  void didUpdateWidget(covariant FocusPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.host != widget.host) {
      _bindFocusController();
    }
  }

  void _bindFocusController() {
    _boundController?.removeListener(_handleFocusChange);
    final c = controller;
    _boundController = c;
    _wasFocusActive = c.running || c.paused;
    _prevRecordCount = c.records.length;
    c.addListener(_handleFocusChange);
  }

  void _handleFocusChange() {
    final c = _boundController;
    if (c == null || !mounted) return;
    final activeNow = c.running || c.paused;
    final recordCountNow = c.records.length;
    if (_wasFocusActive && !activeNow && recordCountNow > _prevRecordCount) {
      setState(() => _completionWaveBursts++);
    }
    _wasFocusActive = activeNow;
    _prevRecordCount = recordCountNow;
  }

  @override
  void dispose() {
    _boundController?.removeListener(_handleFocusChange);
    _activity.dispose();
    super.dispose();
  }

  String _date(DateTime date) =>
      DateFormat(uiLabel(context, 'yyyy-MM-dd')).format(date.toLocal());
  String _time(Object? value) {
    final date = DateTime.tryParse('$value');
    return date == null
        ? uiLabel(context, 'Not recorded')
        : '${_date(date)} ${DateFormat('HH:mm').format(date.toLocal())}';
  }

  Future<_Link?> _pickAssociation(String? initialBook) async {
    final type = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
        child: GlassSurface(
          radius: 22,
          elevation: 1.3,
          crispSurface: true,
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final item in [
                  ('none', 'No Link', Icons.link_off),
                  ('book', 'Choose Book', Icons.menu_book_outlined),
                  ('note', 'Choose Note', Icons.description_outlined),
                ])
                  ListTile(
                    leading: Icon(item.$3),
                    title: UiText(item.$2),
                    onTap: () => Navigator.pop(sheetContext, item.$1),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (type == null || !mounted) return null;
    if (type == 'none') return (book: null, note: null);
    final book = await pickBook(
      context,
      repo: widget.host.library.repo,
      initial: initialBook ?? '',
      title: 'Choose Linked Book',
    );
    if (book == null || !mounted) return null;
    if (type == 'book') return book.isEmpty ? null : (book: book, note: null);
    final entries = (await widget.host.library.repo.entriesIn(book))
        .where((e) => e.kind == EntryKind.markdown)
        .toList();
    if (!mounted) return null;
    if (entries.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: UiText('This Book has no Notes to link.')),
      );
      return null;
    }
    final note = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
        child: GlassSurface(
          radius: 22,
          elevation: 1.3,
          crispSurface: true,
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final entry in entries)
                  ListTile(
                    title: Text(entry.title),
                    onTap: () => Navigator.pop(sheetContext, entry.relativePath),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    return note == null ? null : (book: book, note: note);
  }

  Future<void> _chooseAssociation() async {
    final link = await _pickAssociation(_book);
    if (link != null && mounted) {
      setState(() {
        _book = link.book;
        _note = link.note;
      });
    }
  }

  Future<void> _customDuration() async {
    final input = TextEditingController();
    ModalRoute<dynamic>? dialogRoute;
    try {
      final value = await showDialog<int>(
        context: context,
        builder: (dialogCtx) {
          dialogRoute = ModalRoute.of(dialogCtx);
          return AlertDialog(
            title: const UiText('Custom Focus Duration'),
            content: TextField(
              controller: input,
              autofocus: true,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: uiLabel(dialogCtx, 'Minutes (1-1440)'),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx),
                child: const UiText(AppText.cancel),
              ),
              FilledButton(
                onPressed: () {
                  final n = int.tryParse(input.text);
                  if (n != null && n >= 1 && n <= 1440) {
                    Navigator.pop(dialogCtx, n);
                  }
                },
                child: const UiText(AppText.ok),
              ),
            ],
          );
        },
      );
      if (value != null && mounted) setState(() => _minutes = value);
    } finally {
      if (dialogRoute != null) {
        unawaited(dialogRoute!.completed.whenComplete(input.dispose));
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) => input.dispose());
      }
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: UiText(
              'Focus session not saved. Check vault permissions and retry.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit(Map<String, dynamic> record) async {
    final activity = TextEditingController(text: '${record['activity'] ?? ''}');
    String? book = record['book'] as String?, note = record['note'] as String?;
    ModalRoute<dynamic>? dialogRoute;
    try {
      final saved = await showDialog<bool>(
        context: context,
        builder: (dialogCtx) {
          dialogRoute = ModalRoute.of(dialogCtx);
          return StatefulBuilder(
            builder: (context, change) => AlertDialog(
            title: const UiText('Focus Session'),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      focusDurationText((record['elapsedMs'] as int) ~/ 1000),
                      style: EditorialStyle.tabular(
                        Theme.of(context).textTheme.headlineSmall,
                      ),
                    ),
                    const SizedBox(height: 8),
                    UiText('Started: ${_time(record['createdAt'])}'),
                    UiText('Ended: ${_time(record['endedAt'])}'),
                    if (record['interrupted'] == true)
                      const UiText('Recovered after interruption'),
                    const SizedBox(height: 12),
                    TextField(
                      controller: activity,
                      maxLength: 500,
                      maxLines: 3,
                      decoration: InputDecoration(
                        labelText: uiLabel(
                          context,
                          'Focus Activity / Note (Optional)',
                        ),
                      ),
                    ),
                    Text(note ?? book ?? uiLabel(context, 'Not linked')),
                    TextButton.icon(
                      onPressed: () async {
                        final link = await _pickAssociation(book);
                        if (link != null && context.mounted) {
                          change(() {
                            book = link.book;
                            note = link.note;
                          });
                        }
                      },
                      icon: const Icon(Icons.link),
                      label: const UiText('Change Link'),
                    ),
                    if (book != null || note != null)
                      TextButton(
                        onPressed: () => change(() {
                          book = null;
                          note = null;
                        }),
                        child: const UiText('Remove Link'),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const UiText(AppText.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const UiText(AppText.save),
              ),
            ],
          ),
        );
        },
      );
      if (saved == true && mounted) {
        await _run(
          () => controller.updateRecord(
            record['id'] as String,
            activity: activity.text,
            book: book,
            note: note,
          ),
        );
      }
    } finally {
      if (dialogRoute != null) {
        unawaited(dialogRoute!.completed.whenComplete(activity.dispose));
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) => activity.dispose());
      }
    }
  }

  Future<void> _delete(Map<String, dynamic> record) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const UiText('Delete This Focus Session?'),
        content: const UiText(
          "The session will be moved to the vault's Trash.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const UiText(AppText.delete),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _run(() => controller.deleteRecord(record['id'] as String));
    }
  }

  Widget _record(FocusDayEntry entry) {
    final paper = PaperPalette.of(context);
    final theme = Theme.of(context);
    final record = entry.record;
    final activity = '${record['activity'] ?? ''}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: paper.subtleFill,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: paper.listDividerSoft),
        ),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          dense: true,
          contentPadding: const EdgeInsets.only(left: 12, right: 4),
          leading: Container(
            width: 4,
            height: 28,
            decoration: BoxDecoration(
              color: theme.colorScheme.primary.withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          title: Text(
            '${focusDurationText(entry.seconds)}${activity.isEmpty ? '' : ' · $activity'}',
            style: EditorialStyle.tabular(
              theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (record['interrupted'] == true)
                UiText(
                  'Recovered after interruption',
                  style: TextStyle(fontSize: 12, color: paper.terracotta),
                ),
              Text(
                '${record['note'] ?? record['book'] ?? uiLabel(context, 'Not linked')}',
                style: theme.textTheme.bodySmall?.copyWith(color: paper.inkMuted),
              ),
              if (_individual)
                Text(
                  '${_time(record['createdAt'])} — ${_time(record['endedAt'])}',
                  style: EditorialStyle.tabular(
                    theme.textTheme.labelSmall?.copyWith(color: paper.inkMuted),
                  ),
                ),
              if (entry.legacy)
                const UiText(
                  'Legacy timing is assigned to the end date; original records are retained.',
                ),
            ],
          ),
          onTap: () => _edit(record),
          trailing: PopupMenuButton<String>(
            tooltip: uiLabel(context, 'Session Actions'),
            onSelected: (action) =>
                action == 'delete' ? _delete(record) : _edit(record),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'edit', child: UiText('Edit Details')),
              PopupMenuItem(value: 'delete', child: UiText(AppText.delete)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chronometerPod(
    BuildContext context, {
    required FocusController c,
    required bool isActive,
    required int? target,
    required int seconds,
    required double dialSize,
  }) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final active = c.active;
    final progress = isActive
        ? (target != null && target > 0
              ? (c.elapsed.inMilliseconds / target).clamp(0.0, 1.0)
              : ((c.elapsed.inSeconds % 60) / 60.0))
        : (_minutes > 0 ? 1.0 : 0.0);

    return DistortionWaveBurst(
      triggerCount: _completionWaveBursts,
      tone: DistortionWaveTone.amber,
      radius: 18,
      origin: Alignment.center,
      child: LiquidCard(
        key: const ValueKey('focus-chronometer-card'),
        padding: EdgeInsets.all(dialSize <= 150 ? 14 : 20),
        radius: 18,
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  uiLabel(context, 'Focus Studio'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: EditorialStyle.eyebrow(context),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: PaperStatusBadge(
                  label: c.running
                      ? uiLabel(context, 'Focusing')
                      : (c.paused
                            ? uiLabel(context, 'Paused')
                            : uiLabel(context, 'Chronometer')),
                  color: c.running
                      ? scheme.primary
                      : (c.paused ? paper.terracotta : paper.inkMuted),
                  icon: Icons.timelapse_rounded,
                ),
              ),
            ],
          ),
          SizedBox(height: dialSize <= 150 ? 8 : 14),
          Center(
            child: _ChronometerDial(
              key: const ValueKey('focus-chronometer-dial'),
              size: dialSize,
              progress: progress,
              isActive: isActive,
              isPaused: c.paused,
              timeLabel: focusDurationText(seconds),
              subLabel: isActive || _minutes == 0
                  ? uiLabel(context, 'Chronometer')
                  : (Localizations.localeOf(context).languageCode == 'zh'
                        ? '倒计时 · $_minutes 分钟'
                        : 'Countdown · $_minutes min'),
            ),
          ),
          SizedBox(height: dialSize <= 150 ? 10 : 16),
          if (!isActive) ...[
            Wrap(
              spacing: 6,
              runSpacing: 6,
              alignment: WrapAlignment.center,
              children: [
                for (final minutes in [0, 25, 45, 60])
                  ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: minutes == 0
                        ? const UiText('Count Up')
                        : Text(
                            Localizations.localeOf(context).languageCode == 'zh'
                                ? '$minutes 分钟'
                                : '$minutes min',
                          ),
                    selected: _minutes == minutes,
                    onSelected: (_) => setState(() => _minutes = minutes),
                  ),
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  label: UiText(
                    ![0, 25, 45, 60].contains(_minutes)
                        ? 'Minutes: $_minutes'
                        : 'Custom',
                  ),
                  onPressed: _customDuration,
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _activity,
              maxLength: 500,
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Icons.edit_note_rounded, size: 19),
                labelText: uiLabel(context, 'Focus Activity (Optional)'),
                counterText: '',
              ),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: paper.subtleFill,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: paper.listDividerSoft),
              ),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.menu_book_outlined,
                        size: 16,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: _note == null && _book == null
                            ? UiText(
                                'Not linked',
                                style: TextStyle(color: paper.inkMuted),
                              )
                            : Text(
                                _note ?? _book!,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: _busy ? null : _chooseAssociation,
                        icon: const Icon(Icons.link, size: 16),
                        label: const UiText('Change Link'),
                      ),
                      if (_book != null || _note != null)
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: uiLabel(context, 'Remove Link'),
                          onPressed: () => setState(() {
                            _book = null;
                            _note = null;
                          }),
                          icon: const Icon(Icons.link_off, size: 18),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Center(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(200, 46),
                ),
                onPressed: _busy || c.error != null
                    ? null
                    : () => _run(
                        () => c.start(
                          target: _minutes == 0
                              ? null
                              : Duration(minutes: _minutes),
                          activity: _activity.text,
                          book: _book,
                          note: _note,
                        ),
                      ),
                icon: const Icon(Icons.play_arrow_rounded),
                label: const UiText(AppText.startFocus),
              ),
            ),
          ] else ...[
            Center(
              child: UiText(
                target == null
                    ? 'Count Up'
                    : 'Count Down · Focused ${focusDurationText(c.elapsed.inSeconds)}',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            if ('${active?['activity'] ?? ''}'.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Center(
                  child: Text(
                    '${active!['activity']}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Center(
                child: Text(
                  '${active?['note'] ?? active?['book'] ?? uiLabel(context, 'Not linked')}',
                  style: TextStyle(color: paper.inkMuted),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _run(c.running ? c.pause : c.resume),
                  icon: Icon(
                    c.running
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                  ),
                  label: UiText(c.running ? AppText.pause : AppText.resume),
                ),
                FilledButton.tonal(
                  onPressed: _busy ? null : () => _run(c.finish),
                  child: const UiText('Finish and Save'),
                ),
              ],
            ),
          ],
        ],
      ),
      ),
    );
  }

  List<Widget> _journalWidgets(
    BuildContext context, {
    required int todaySeconds,
    required int weekSeconds,
  }) {
    final paper = PaperPalette.of(context);
    final theme = Theme.of(context);
    return [
      LiquidCard(
        radius: 16,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        child: IntrinsicHeight(
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    UiText('Today', style: EditorialStyle.eyebrow(context)),
                    const SizedBox(height: 6),
                    Text(
                      focusDurationText(todaySeconds),
                      style: EditorialStyle.tabular(
                        theme.textTheme.headlineSmall?.copyWith(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          color: paper.ink,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                width: 1,
                margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                color: paper.hairline,
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    UiText('This Week', style: EditorialStyle.eyebrow(context)),
                    const SizedBox(height: 6),
                    Text(
                      focusDurationText(weekSeconds),
                      style: EditorialStyle.tabular(
                        theme.textTheme.headlineSmall?.copyWith(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          color: paper.ink,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 20),
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: 16,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          UiText(
            AppText.history,
            style: EditorialStyle.bookCoverTitle(context),
          ),
          ToggleButtons(
            isSelected: [!_individual, _individual],
            onPressed: (i) => setState(() => _individual = i == 1),
            borderRadius: BorderRadius.circular(10),
            constraints: const BoxConstraints(minHeight: 34),
            children: const [
              Padding(
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: UiText('Merged'),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: UiText('Individual'),
              ),
            ],
          ),
        ],
      ),
      const SizedBox(height: 10),
      if (_days.isEmpty)
        LiquidCard(
          radius: 16,
          padding: const EdgeInsets.all(24),
          child: Center(
            child: UiText(
              'No focus sessions yet',
              style: TextStyle(color: paper.inkMuted),
            ),
          ),
        ),
      for (final day in _days)
        LiquidCard(
          margin: const EdgeInsets.only(bottom: 10),
          radius: 16,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
          child: ExpansionTile(
            key: ValueKey('${day.date}/$_individual'),
            initiallyExpanded: _individual,
            tilePadding: EdgeInsets.zero,
            shape: const Border(),
            collapsedShape: const Border(),
            title: Text(
              _date(day.date),
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: UiText(
              'Total focus: ${focusDurationText(day.seconds)} · ${day.entries.length} sessions',
              style: EditorialStyle.tabular(
                theme.textTheme.bodySmall?.copyWith(color: paper.inkMuted),
              ),
            ),
            children: [
              const SizedBox(height: 4),
              for (final entry in day.entries) _record(entry),
              const SizedBox(height: 6),
            ],
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return PageBackdrop(
      settings: widget.host.settings,
      slot: 'records',
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          flexibleSpace: const DesktopTitleBarDragRegion(),
          actions: [
            if (Platform.isAndroid)
              IconButton(
                tooltip: '后台与通知设置',
                onPressed: FocusForeground.openSettings,
                icon: const Icon(Icons.notifications_outlined),
              ),
            const DesktopWindowControls(inAppBar: true),
          ],
          title: UiText(
            AppText.focus,
            style: EditorialStyle.bookCoverTitle(context),
          ),
        ),
        body: SafeArea(
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              final c = controller;
              if (c.loading) {
                return const Center(child: CircularProgressIndicator());
              }
              if (!identical(_previousRecords, c.records)) {
                _previousRecords = c.records;
                _days = focusDays(c.records);
              }
              final now = c.now, active = c.active;
              final today = DateTime(now.year, now.month, now.day);
              final week = DateTime(
                today.year,
                today.month,
                today.day - today.weekday + 1,
              );
              final live = c.currentSummary;
              final totals = [
                ..._days,
                if (live != null) ...focusDays([live]),
              ];
              int total(DateTime from) => totals
                  .where((d) => !d.date.isBefore(from) && !d.date.isAfter(today))
                  .fold(0, (sum, day) => sum + day.seconds);
              final isActive = c.running || c.paused;
              final target = active?['targetMs'] as int?;
              final seconds = isActive && target != null
                  ? ((target - c.elapsed.inMilliseconds).clamp(0, target) ~/
                        1000)
                  : isActive
                  ? c.elapsed.inSeconds
                  : (_minutes > 0 ? _minutes * 60 : 0);

              return LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 900;
                  final ultraNarrow =
                      constraints.maxWidth <= 345 || constraints.maxHeight < 660;
                  final dialSize = ultraNarrow
                      ? 132.0
                      : (wide ? 236.0 : 188.0);
                  final banners = <Widget>[
                    if (c.error != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: UiText(
                          c.error!,
                          style: TextStyle(color: scheme.error),
                        ),
                      ),
                    if (active?['interrupted'] == true && isActive)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: LiquidCard(
                          padding: const EdgeInsets.all(12),
                          child: const UiText(
                            'The last session was interrupted. Only its last saved duration is retained; time during the interruption was not estimated.',
                          ),
                        ),
                      ),
                  ];

                  final chronometer = _chronometerPod(
                    context,
                    c: c,
                    isActive: isActive,
                    target: target,
                    seconds: seconds,
                    dialSize: dialSize,
                  );
                  final journal = _journalWidgets(
                    context,
                    todaySeconds: total(today),
                    weekSeconds: total(week),
                  );

                  if (wide) {
                    return Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1120),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 420,
                                child: SingleChildScrollView(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [...banners, chronometer],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 24),
                              Expanded(
                                child: ListView(
                                  children: journal,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }

                  return Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: RecordingStyle.innerPageMaxWidth,
                      ),
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                        children: [
                          ...banners,
                          chronometer,
                          const SizedBox(height: 16),
                          ...journal,
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}

class _ChronometerDial extends StatelessWidget {
  const _ChronometerDial({
    super.key,
    required this.size,
    required this.progress,
    required this.isActive,
    required this.isPaused,
    required this.timeLabel,
    required this.subLabel,
  });

  final double size;
  final double progress;
  final bool isActive;
  final bool isPaused;
  final String timeLabel;
  final String subLabel;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final accent = isPaused
        ? paper.terracotta
        : (isActive ? scheme.primary : scheme.primary.withValues(alpha: 0.72));

    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _ChronometerDialPainter(
          progress: progress,
          accent: accent,
          tickMajor: paper.inkMuted.withValues(alpha: 0.55),
          tickMinor: paper.hairlineStrong,
          wellFill: paper.elevated,
          ringBorder: paper.hairline,
          isActive: isActive,
        ),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    timeLabel,
                    style: EditorialStyle.tabular(
                      Theme.of(context).textTheme.displaySmall?.copyWith(
                        fontSize: size < 200 ? 32 : 38,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.1,
                        color: isActive ? accent : scheme.onSurface,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: paper.inkMuted,
                    letterSpacing: 0.6,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ChronometerDialPainter extends CustomPainter {
  const _ChronometerDialPainter({
    required this.progress,
    required this.accent,
    required this.tickMajor,
    required this.tickMinor,
    required this.wellFill,
    required this.ringBorder,
    required this.isActive,
  });

  final double progress;
  final Color accent;
  final Color tickMajor;
  final Color tickMinor;
  final Color wellFill;
  final Color ringBorder;
  final bool isActive;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final outerRadius = math.min(size.width, size.height) / 2 - 2;
    final innerWellRadius = outerRadius - 20;

    // Outer recessed paper ring
    final bezelPaint = Paint()
      ..color = wellFill
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, outerRadius, bezelPaint);

    final bezelBorder = Paint()
      ..color = ringBorder
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawCircle(center, outerRadius, bezelBorder);

    // 60 radial chronometer ticks
    for (var i = 0; i < 60; i++) {
      final isMajor = i % 5 == 0;
      final angle = -math.pi / 2 + (2 * math.pi * i / 60);
      final rOuter = outerRadius - 6;
      final rInner = rOuter - (isMajor ? 9.0 : 5.0);
      final p1 = Offset(
        center.dx + rInner * math.cos(angle),
        center.dy + rInner * math.sin(angle),
      );
      final p2 = Offset(
        center.dx + rOuter * math.cos(angle),
        center.dy + rOuter * math.sin(angle),
      );
      final tickPaint = Paint()
        ..color = isMajor ? tickMajor : tickMinor
        ..strokeWidth = isMajor ? 1.6 : 1.0
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(p1, p2, tickPaint);
    }

    // Inner amber track & progress sweep
    final arcRadius = innerWellRadius;
    final trackPaint = Paint()
      ..color = ringBorder
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.2;
    canvas.drawCircle(center, arcRadius, trackPaint);

    if (progress > 0 || isActive) {
      final sweep = (progress.clamp(0.0, 1.0)) * 2 * math.pi;
      final glowPaint = Paint()
        ..color = accent.withValues(alpha: isActive ? 0.22 : 0.12)
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 9.0
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.5);
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: arcRadius),
        -math.pi / 2,
        math.max(0.04, sweep),
        false,
        glowPaint,
      );
      final progressPaint = Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 4.2;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: arcRadius),
        -math.pi / 2,
        math.max(0.04, sweep),
        false,
        progressPaint,
      );

      final tipAngle = -math.pi / 2 + sweep;
      final tip = Offset(
        center.dx + arcRadius * math.cos(tipAngle),
        center.dy + arcRadius * math.sin(tipAngle),
      );
      canvas.drawCircle(
        tip,
        6.0,
        Paint()..color = accent.withValues(alpha: 0.24),
      );
      canvas.drawCircle(tip, 4.2, Paint()..color = accent);
    }
  }

  @override
  bool shouldRepaint(covariant _ChronometerDialPainter old) =>
      old.progress != progress ||
      old.accent != accent ||
      old.isActive != isActive ||
      old.wellFill != wellFill;
}
