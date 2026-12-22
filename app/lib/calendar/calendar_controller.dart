import 'dart:async';

import 'package:flutter/foundation.dart';

import '../vault/vault_fs.dart';
import 'calendar_event.dart';
import 'calendar_store.dart';

class CalendarOccurrence {
  const CalendarOccurrence(this.event, this.day);
  final CalendarEvent event;
  final CalendarDay day;
}

class CalendarController extends ChangeNotifier {
  CalendarController(VaultFs fs, {DateTime Function()? now})
    : _fs = fs,
      now = now ?? DateTime.now {
    today = CalendarDay.fromLocal(this.now());
  }
  VaultFs _fs;
  final DateTime Function() now;
  late CalendarDay today;
  CalendarSnapshot snapshot = const CalendarSnapshot([], []);
  bool loading = false;
  String? error;
  bool _disposed = false;
  int _generation = 0, _clockUsers = 0;
  Timer? _clock;
  Future<void>? _inflight;
  CalendarStore get store => CalendarStore(_fs);
  Object get vaultIdentity => _fs;
  bool get hasToday => snapshot.events.any((e) => e.occursOn(today));
  bool get hasIssue => error != null || snapshot.issues.isNotEmpty;
  List<CalendarEvent> on(CalendarDay day) => snapshot.on(day);
  List<CalendarOccurrence> upcoming({int limit = 5, int horizon = 30}) {
    final result = <CalendarOccurrence>[];
    final local = now();
    final current = CalendarDay.fromLocal(local);
    for (var offset = 0; offset <= horizon && result.length < limit; offset++) {
      CalendarDay day;
      try {
        day = current.addDays(offset);
      } on FormatException {
        break;
      }
      for (final event in on(day)) {
        if (event.completedOn(day)) continue;
        // Today's unfinished items remain visible, including elapsed start times.
        result.add(CalendarOccurrence(event, day));
        if (result.length == limit) break;
      }
    }
    return result;
  }

  void useVault(VaultFs fs) {
    if (identical(fs, _fs)) return;
    _generation++;
    _fs = fs;
    _inflight = null;
    snapshot = const CalendarSnapshot([], []);
    error = null;
    loading = false;
    _notify();
  }

  Future<void> refresh({bool silent = false}) {
    if (_disposed) return Future.value();
    final pending = _inflight;
    if (pending != null) return pending;
    final showSpinner = !silent && snapshot.events.isEmpty;
    Future<void>? task;
    task = _load(_generation, showSpinner: showSpinner).whenComplete(() {
      if (identical(_inflight, task)) _inflight = null;
    });
    _inflight = task;
    return task;
  }

  Future<void> _load(int generation, {bool showSpinner = true}) async {
    if (showSpinner) {
      loading = true;
      _notify();
    }
    final reader = store;
    try {
      final loaded = await reader.load();
      if (_disposed || generation != _generation) return;
      snapshot = loaded;
      error = null;
    } catch (_) {
      if (_disposed || generation != _generation) return;
      error = "Unable to load events. Check vault permissions and retry.";
    } finally {
      if (!_disposed && generation == _generation) {
        loading = false;
        updateToday();
        _notify();
      }
    }
  }

  Future<void> save(CalendarEvent event) async {
    final generation = _generation;
    await store.save(event);
    if (generation == _generation) {
      await _inflight;
      await refresh();
    }
  }

  Future<void> setCompleted(
    CalendarEvent event,
    CalendarDay day,
    bool completed,
  ) async {
    final dates = {...event.completedDates};
    if (completed) {
      dates.add('$day');
    } else {
      dates.remove('$day');
    }
    await save(event.copyWith(completedDates: dates));
  }

  Future<void> delete(
    CalendarEvent event,
    CalendarDay day, {
    bool entireSeries = false,
  }) async {
    if (!entireSeries && event.repeat != CalendarRepeat.none) {
      await save(
        event.copyWith(excludedDates: {...event.excludedDates, '$day'}),
      );
    } else {
      final generation = _generation;
      await store.delete(event);
      if (generation == _generation) {
        await _inflight;
        await refresh();
      }
    }
  }

  void updateToday() {
    final value = CalendarDay.fromLocal(now());
    if (value == today) return;
    today = value;
    _notify();
  }

  /// UI leases keep the clock alive while either the home or calendar is open.
  VoidCallback watchClock() {
    _clockUsers++;
    _scheduleClock();
    var detached = false;
    return () {
      if (detached) return;
      detached = true;
      _clockUsers--;
      if (_clockUsers <= 0) {
        _clock?.cancel();
        _clock = null;
      }
    };
  }

  void _scheduleClock() {
    _clock?.cancel();
    if (_disposed || _clockUsers <= 0) return;
    final local = now();
    final midnight = DateTime(local.year, local.month, local.day + 1);
    final untilMidnight =
        midnight.difference(local) + const Duration(milliseconds: 100);
    final delay = untilMidnight > const Duration(seconds: 30)
        ? const Duration(seconds: 30)
        : untilMidnight;
    _clock = Timer(
      delay.isNegative ? const Duration(milliseconds: 100) : delay,
      () {
        updateToday();
        _scheduleClock();
      },
    );
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _clock?.cancel();
    super.dispose();
  }
}
