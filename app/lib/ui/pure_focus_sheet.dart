import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../focus/focus_controller.dart';
import '../focus/focus_summary.dart';
import '../state/app_host.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import 'pure_sidebar_icons.dart';

/// Opens the ultra-minimal, unobtrusive Pure focus recorder.
/// Uses a translucent liquid-glass bottom sheet on narrow screens and a
/// restrained floating liquid-glass dialog on desktop/wide viewports.
Future<void> showPureFocusSheet(
  BuildContext context, {
  required AppHost host,
  String? book,
  String? note,
  String? initialActivity,
}) async {
  // Lazily initialize FocusController only when the user actually enters focus.
  final controller = host.focus;
  final width = MediaQuery.sizeOf(context).width;
  final isWide = width >= 640;

  if (isWide) {
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Focus',
      barrierColor: const Color(0xFF0F172A).withValues(alpha: 0.16),
      transitionDuration: const Duration(milliseconds: 240),
      pageBuilder: (dialogCtx, _, _) {
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400, maxHeight: 620),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
              child: Material(
                color: Colors.transparent,
                child: PureFocusSheet(
                  controller: controller,
                  book: book,
                  note: note,
                  initialActivity: initialActivity,
                  isDialog: true,
                ),
              ),
            ),
          ),
        );
      },
      transitionBuilder: (ctx, anim, _, child) {
        final curved = CurvedAnimation(
          parent: anim,
          curve: LiquidCurves.springSettle,
          reverseCurve: Curves.easeInCubic,
        );
        final opacity = CurvedAnimation(
          parent: anim,
          curve: const Interval(0.0, 0.72, curve: Curves.easeOut),
        );
        return FadeTransition(
          opacity: opacity,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
            child: child,
          ),
        );
      },
    );
    return;
  }

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: const Color(0xFF0F172A).withValues(alpha: 0.18),
    builder: (sheetCtx) {
      final inset = MediaQuery.viewInsetsOf(sheetCtx).bottom;
      return Padding(
        padding: EdgeInsets.fromLTRB(12, 0, 12, inset + 12),
        child: PureFocusSheet(
          controller: controller,
          book: book,
          note: note,
          initialActivity: initialActivity,
          isDialog: false,
        ),
      );
    },
  );
}

/// Discreet trigger for the mobile home top-left quiet corner.
/// Never initializes [FocusController] on mount; stays a subtle low-contrast
/// concentric ring with zero timers while idle, and gracefully expands into a
/// tiny live elapsed pill only while a session is actively running or paused.
class PureFocusTrigger extends StatelessWidget {
  const PureFocusTrigger({
    super.key,
    required this.host,
    required this.onTap,
  });

  final AppHost host;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<FocusController?>(
      valueListenable: host.focusNotifier,
      builder: (context, controller, _) {
        if (controller == null) {
          return _PureFocusTriggerVisual(
            active: false,
            running: false,
            elapsed: Duration.zero,
            onTap: onTap,
          );
        }
        return ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final isActive = controller.running || controller.paused;
            return _PureFocusTriggerVisual(
              active: isActive,
              running: controller.running,
              elapsed: controller.elapsed,
              onTap: onTap,
            );
          },
        );
      },
    );
  }
}

class _PureFocusTriggerVisual extends StatelessWidget {
  const _PureFocusTriggerVisual({
    required this.active,
    required this.running,
    required this.elapsed,
    required this.onTap,
  });

  final bool active;
  final bool running;
  final Duration elapsed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final label = zh ? '专注' : 'Focus';

    if (!active) {
      return Tooltip(
        message: label,
        child: SpringPressScale(
          pressedScale: 0.92,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: SizedBox(
                width: 34,
                height: 34,
                child: Center(
                  child: PureSidebarIcon(
                    PureSidebarIconKind.focus,
                    size: 17.0,
                    color: paper.inkMuted.withValues(alpha: 0.48),
                    tintColor: tokens.accent,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Tooltip(
      message: label,
      child: SpringPressScale(
        pressedScale: 0.95,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: paper.surfacePillWhiteTop.withValues(
                  alpha: tokens.isDark ? 0.78 : 0.88,
                ),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: tokens.accent.withValues(alpha: running ? 0.28 : 0.16),
                  width: 0.85,
                ),
                boxShadow: paper.waterDropPillShadows,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 6.5,
                      height: 6.5,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: running
                            ? tokens.accent
                            : paper.inkMuted.withValues(alpha: 0.6),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _compactElapsedText(elapsed),
                      style: TextStyle(
                        fontSize: 12.0,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: running ? tokens.accentText : paper.inkMuted,
                        height: 1.1,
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
}

/// Passive live badge rendered at the trailing edge of the desktop sidebar
/// Focus item. Emits zero widgets and zero timers while idle.
class PureFocusSidebarBadge extends StatelessWidget {
  const PureFocusSidebarBadge({super.key, required this.host});

  final AppHost host;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<FocusController?>(
      valueListenable: host.focusNotifier,
      builder: (context, controller, _) {
        if (controller == null) return const SizedBox.shrink();
        return ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            if (!controller.running && !controller.paused) {
              return const SizedBox.shrink();
            }
            final paper = PaperPalette.of(context);
            final tokens = paper.tokens;
            return Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Text(
                _compactElapsedText(controller.elapsed),
                style: TextStyle(
                  fontSize: 11.2,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: controller.running
                      ? tokens.accentText
                      : paper.inkMuted,
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class PureFocusSheet extends StatefulWidget {
  const PureFocusSheet({
    super.key,
    required this.controller,
    this.book,
    this.note,
    this.initialActivity,
    this.isDialog = false,
  });

  final FocusController controller;
  final String? book;
  final String? note;
  final String? initialActivity;
  final bool isDialog;

  @override
  State<PureFocusSheet> createState() => _PureFocusSheetState();
}

class _PureFocusSheetState extends State<PureFocusSheet> {
  static const _presets = <int?>[null, 25, 45, 60];

  int? _selectedMinutes;
  bool _showAllHistory = false;
  bool _busy = false;
  late final TextEditingController _activityController;

  FocusController get _focus => widget.controller;

  @override
  void initState() {
    super.initState();
    final presetActivity = (widget.initialActivity ?? '').trim();
    _activityController = TextEditingController(text: presetActivity);
  }

  @override
  void dispose() {
    _activityController.dispose();
    super.dispose();
  }

  Future<void> _runAction(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      if (mounted) {
        final zh = Localizations.localeOf(context).languageCode == 'zh';
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            duration: const Duration(milliseconds: 1800),
            content: Text(zh ? '操作失败：$e' : 'Action failed: $e'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _startFocus() => _runAction(() async {
    HapticFeedback.selectionClick();
    final target = _selectedMinutes == null
        ? null
        : Duration(minutes: _selectedMinutes!);
    await _focus.start(
      target: target,
      book: widget.book,
      note: widget.note,
      activity: _activityController.text.trim(),
    );
  });

  Future<void> _pauseFocus() => _runAction(() async {
    HapticFeedback.selectionClick();
    await _focus.pause();
  });

  Future<void> _resumeFocus() => _runAction(() async {
    HapticFeedback.selectionClick();
    await _focus.resume();
  });

  Future<void> _finishFocus() => _runAction(() async {
    HapticFeedback.lightImpact();
    await _focus.finish();
  });

  Future<void> _discardFocus() => _runAction(() async {
    HapticFeedback.selectionClick();
    await _focus.discard();
  });

  Future<void> _confirmDeleteRecord(
    BuildContext context,
    String id,
    bool zh,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(zh ? '移除专注记录' : 'Remove focus record'),
        content: Text(
          zh ? '记录将移入回收站，不会影响其他笔记。' : 'This record will be moved to Trash.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(zh ? '取消' : 'Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(zh ? '移除' : 'Remove'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _runAction(() => _focus.deleteRecord(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final zh = Localizations.localeOf(context).languageCode == 'zh';

    return ListenableBuilder(
      listenable: _focus,
      builder: (context, _) {
        final running = _focus.running;
        final paused = _focus.paused;
        final inSession = running || paused;
        final elapsed = _focus.elapsed;
        final targetMs = inSession ? (_focus.active?['targetMs'] as int?) : null;
        final displaySeconds = _resolveDisplaySeconds(
          inSession: inSession,
          elapsed: elapsed,
          targetMs: targetMs,
          selectedMinutes: _selectedMinutes,
        );

        final days = focusDays(_focus.records);
        final todayKey = DateTime(
          _focus.now.year,
          _focus.now.month,
          _focus.now.day,
        );
        var todaySeconds = 0;
        var totalSeconds = 0;
        for (final day in days) {
          totalSeconds += day.seconds;
          if (day.date == todayKey) {
            todaySeconds += day.seconds;
          }
        }
        if (inSession) {
          todaySeconds += elapsed.inSeconds;
          totalSeconds += elapsed.inSeconds;
        }

        final activeActivity =
            '${_focus.active?['activity'] ?? ''}'.trim();
        final visibleRecords = _showAllHistory
            ? _focus.records
            : _focus.records.take(5).toList();

        return GlassSurface(
          radius: widget.isDialog ? 24 : 26,
          crispSurface: true,
          elevation: 1.4,
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!widget.isDialog)
                  Center(
                    child: Container(
                      width: 34,
                      height: 3.5,
                      margin: const EdgeInsets.only(bottom: 14),
                      decoration: BoxDecoration(
                        color: paper.inkSubtle.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                Row(
                  children: [
                    PureSidebarIcon(
                      PureSidebarIconKind.focus,
                      size: 16.5,
                      selected: running,
                      color: running ? tokens.accentText : paper.inkMuted,
                      tintColor: tokens.accent,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      zh ? '专注' : 'Focus',
                      style: TextStyle(
                        fontSize: 15.0,
                        fontWeight: FontWeight.w600,
                        color: paper.ink,
                        letterSpacing: -0.2,
                      ),
                    ),
                    const Spacer(),
                    if (todaySeconds > 0 || totalSeconds > 0)
                      Text(
                        todaySeconds > 0
                            ? (zh
                                  ? '今日 ${_humanDuration(todaySeconds, zh: true)}'
                                  : 'Today ${_humanDuration(todaySeconds, zh: false)}')
                            : (zh
                                  ? '累计 ${_humanDuration(totalSeconds, zh: true)}'
                                  : 'Total ${_humanDuration(totalSeconds, zh: false)}'),
                        key: const ValueKey('pure-focus-today-summary'),
                        style: TextStyle(
                          fontSize: 12.0,
                          fontWeight: FontWeight.w500,
                          color: paper.inkMuted,
                        ),
                      ),
                    if (widget.isDialog) ...[
                      const SizedBox(width: 8),
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => Navigator.of(context).maybePop(),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.close_rounded,
                            size: 17,
                            color: paper.inkMuted,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 20),
                Center(
                  child: Text(
                    focusDurationText(displaySeconds),
                    key: const ValueKey('pure-focus-clock'),
                    style: TextStyle(
                      fontSize: 44,
                      fontWeight: FontWeight.w200,
                      letterSpacing: 1.8,
                      height: 1.05,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      color: running
                          ? tokens.accentText
                          : (paused ? paper.inkMuted : paper.ink),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Center(
                  child: Text(
                    inSession
                        ? _sessionSubtitle(
                            zh: zh,
                            running: running,
                            activity: activeActivity,
                            targetMs: targetMs,
                            elapsed: elapsed,
                          )
                        : (_selectedMinutes == null
                              ? (zh ? '自由正计时 · 结束自动留存' : 'Stopwatch · Saved on finish')
                              : (zh
                                    ? '倒计时 $_selectedMinutes 分钟'
                                    : '$_selectedMinutes min countdown')),
                    style: TextStyle(
                      fontSize: 12.0,
                      color: paper.inkSubtle,
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                if (!inSession) ...[
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (final minutes in _presets) ...[
                        _ModeChip(
                          key: ValueKey(
                            minutes == null
                                ? 'pure-focus-mode-stopwatch'
                                : 'pure-focus-mode-$minutes',
                          ),
                          label: minutes == null
                              ? (zh ? '正计时' : 'Open')
                              : (zh ? '$minutes分' : '${minutes}m'),
                          selected: _selectedMinutes == minutes,
                          onTap: () => setState(() => _selectedMinutes = minutes),
                        ),
                        if (minutes != _presets.last) const SizedBox(width: 8),
                      ],
                    ],
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    decoration: BoxDecoration(
                      color: dark
                          ? Colors.white.withValues(alpha: 0.05)
                          : Colors.black.withValues(alpha: 0.03),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: TextField(
                      key: const ValueKey('pure-focus-activity-input'),
                      controller: _activityController,
                      maxLines: 1,
                      textInputAction: TextInputAction.done,
                      style: TextStyle(fontSize: 13.5, color: paper.ink),
                      decoration: InputDecoration(
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(vertical: 11),
                        hintText: zh ? '专注内容（可选）' : 'Focus topic (optional)',
                        hintStyle: TextStyle(
                          fontSize: 13.0,
                          color: paper.inkSubtle,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  _PureActionButton(
                    key: const ValueKey('pure-focus-start-btn'),
                    label: zh ? '开始专注' : 'Start Focus',
                    primary: true,
                    busy: _busy || _focus.loading,
                    onTap: _startFocus,
                  ),
                ] else ...[
                  Row(
                    children: [
                      Expanded(
                        child: _PureActionButton(
                          key: ValueKey(
                            running
                                ? 'pure-focus-pause-btn'
                                : 'pure-focus-resume-btn',
                          ),
                          label: running
                              ? (zh ? '暂停' : 'Pause')
                              : (zh ? '继续' : 'Resume'),
                          primary: false,
                          busy: _busy,
                          onTap: running ? _pauseFocus : _resumeFocus,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _PureActionButton(
                          key: const ValueKey('pure-focus-finish-btn'),
                          label: zh ? '结束并保存' : 'Save & Finish',
                          primary: true,
                          busy: _busy,
                          onTap: _finishFocus,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Center(
                    child: TextButton(
                      key: const ValueKey('pure-focus-discard-btn'),
                      style: TextButton.styleFrom(
                        foregroundColor: paper.inkSubtle,
                        minimumSize: const Size(0, 30),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 4,
                        ),
                      ),
                      onPressed: _busy ? null : _discardFocus,
                      child: Text(
                        zh ? '放弃本次' : 'Discard session',
                        style: const TextStyle(fontSize: 12.0),
                      ),
                    ),
                  ),
                ],
                if (_focus.error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _focus.error!,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                Divider(
                  height: 1,
                  color: tokens.border.withValues(alpha: 0.7),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Text(
                      zh ? '专注记录' : 'History',
                      style: TextStyle(
                        fontSize: 12.0,
                        fontWeight: FontWeight.w600,
                        color: paper.inkMuted,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      _focus.records.isEmpty
                          ? (zh ? '暂无记录' : 'No sessions yet')
                          : (zh
                                ? '共 ${_focus.records.length} 次 · 累计 ${_humanDuration(totalSeconds, zh: true)}'
                                : '${_focus.records.length} sessions · ${_humanDuration(totalSeconds, zh: false)}'),
                      key: const ValueKey('pure-focus-history-meta'),
                      style: TextStyle(
                        fontSize: 11.5,
                        color: paper.inkSubtle,
                      ),
                    ),
                  ],
                ),
                if (visibleRecords.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  for (final record in visibleRecords)
                    _FocusRecordRow(
                      record: record,
                      zh: zh,
                      now: _focus.now,
                      onDelete: () {
                        final id = record['id'] as String?;
                        if (id != null) {
                          unawaited(_confirmDeleteRecord(context, id, zh));
                        }
                      },
                    ),
                  if (_focus.records.length > 5)
                    Align(
                      alignment: Alignment.center,
                      child: TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor: paper.inkMuted,
                          minimumSize: const Size(0, 30),
                        ),
                        onPressed: () =>
                            setState(() => _showAllHistory = !_showAllHistory),
                        child: Text(
                          _showAllHistory
                              ? (zh ? '收起' : 'Show less')
                              : (zh
                                    ? '查看全部 ${_focus.records.length} 条'
                                    : 'View all ${_focus.records.length}'),
                          style: const TextStyle(fontSize: 12.0),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  int _resolveDisplaySeconds({
    required bool inSession,
    required Duration elapsed,
    required int? targetMs,
    required int? selectedMinutes,
  }) {
    if (!inSession) {
      return selectedMinutes == null ? 0 : selectedMinutes * 60;
    }
    if (targetMs != null) {
      final remainingMs = targetMs - elapsed.inMilliseconds;
      return remainingMs <= 0 ? 0 : (remainingMs / 1000).ceil();
    }
    return elapsed.inSeconds;
  }

  String _sessionSubtitle({
    required bool zh,
    required bool running,
    required String activity,
    required int? targetMs,
    required Duration elapsed,
  }) {
    final parts = <String>[];
    if (activity.isNotEmpty) parts.add(activity);
    if (!running) {
      parts.add(zh ? '已暂停' : 'Paused');
    } else if (targetMs != null) {
      parts.add(
        zh
            ? '已专注 ${_humanDuration(elapsed.inSeconds, zh: true)}'
            : 'Elapsed ${_humanDuration(elapsed.inSeconds, zh: false)}',
      );
    } else {
      parts.add(zh ? '专注中' : 'Focusing');
    }
    return parts.join(' · ');
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    return SpringPressScale(
      pressedScale: 0.95,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6.5),
          decoration: BoxDecoration(
            color: selected
                ? tokens.accent.withValues(alpha: dark ? 0.22 : 0.12)
                : (dark
                      ? Colors.white.withValues(alpha: 0.05)
                      : Colors.black.withValues(alpha: 0.03)),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected
                  ? tokens.accent.withValues(alpha: 0.34)
                  : Colors.transparent,
              width: 0.85,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.2,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? tokens.accentText : paper.inkMuted,
            ),
          ),
        ),
      ),
    );
  }
}

class _PureActionButton extends StatelessWidget {
  const _PureActionButton({
    super.key,
    required this.label,
    required this.primary,
    required this.busy,
    required this.onTap,
  });

  final String label;
  final bool primary;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    return SpringPressScale(
      enabled: !busy,
      pressedScale: 0.97,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: busy ? null : onTap,
        child: Container(
          height: 42,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: primary
                ? tokens.accent.withValues(alpha: dark ? 0.85 : 0.90)
                : (dark
                      ? Colors.white.withValues(alpha: 0.07)
                      : Colors.black.withValues(alpha: 0.045)),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13.8,
              fontWeight: FontWeight.w600,
              color: primary ? Colors.white : paper.ink,
            ),
          ),
        ),
      ),
    );
  }
}

class _FocusRecordRow extends StatelessWidget {
  const _FocusRecordRow({
    required this.record,
    required this.zh,
    required this.now,
    required this.onDelete,
  });

  final Map<String, dynamic> record;
  final bool zh;
  final DateTime now;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final activity = '${record['activity'] ?? ''}'.trim();
    final elapsedMs = (record['elapsedMs'] as int?) ?? 0;
    final seconds = elapsedMs ~/ 1000;
    final endedAt = DateTime.tryParse(
      '${record['endedAt'] ?? record['createdAt'] ?? ''}',
    )?.toLocal();

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  activity.isEmpty ? (zh ? '专注' : 'Focus') : activity,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.0,
                    fontWeight: FontWeight.w500,
                    color: paper.ink,
                  ),
                ),
                if (endedAt != null)
                  Text(
                    _formatRecordTime(endedAt, now: now, zh: zh),
                    style: TextStyle(
                      fontSize: 11.0,
                      color: paper.inkSubtle,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            _humanDuration(seconds, zh: zh),
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
              color: paper.inkMuted,
            ),
          ),
          const SizedBox(width: 4),
          GestureDetector(
            key: ValueKey('pure-focus-delete-${record['id']}'),
            behavior: HitTestBehavior.opaque,
            onTap: onDelete,
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(
                Icons.close_rounded,
                size: 14.5,
                color: paper.inkSubtle.withValues(alpha: 0.65),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _compactElapsedText(Duration duration) {
  final totalSeconds = duration.inSeconds.clamp(0, 359999);
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds ~/ 60) % 60;
  final seconds = totalSeconds % 60;
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }
  return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
}

String _humanDuration(int totalSeconds, {required bool zh}) {
  final safe = totalSeconds < 0 ? 0 : totalSeconds;
  final hours = safe ~/ 3600;
  final minutes = (safe % 3600) ~/ 60;
  final seconds = safe % 60;
  if (hours > 0) {
    if (minutes > 0) {
      return zh ? '$hours小时$minutes分' : '${hours}h ${minutes}m';
    }
    return zh ? '$hours小时' : '${hours}h';
  }
  if (minutes > 0) {
    return zh ? '$minutes分钟' : '${minutes}m';
  }
  return zh ? '$seconds秒' : '${seconds}s';
}

String _formatRecordTime(
  DateTime dt, {
  required DateTime now,
  required bool zh,
}) {
  final hhmm =
      '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  final today = DateTime(now.year, now.month, now.day);
  final target = DateTime(dt.year, dt.month, dt.day);
  final diffDays = today.difference(target).inDays;
  if (diffDays == 0) return zh ? '今天 $hhmm' : 'Today $hhmm';
  if (diffDays == 1) return zh ? '昨天 $hhmm' : 'Yesterday $hhmm';
  final mm = dt.month.toString().padLeft(2, '0');
  final dd = dt.day.toString().padLeft(2, '0');
  return '$mm-$dd $hhmm';
}
