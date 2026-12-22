import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../util/ids.dart';
import '../vault/vault_changes.dart';
import '../vault/vault_fs.dart';
import 'focus_foreground.dart';

/// Sum confirmed segment intersections, including sessions spanning midnight.
int focusMillisecondsBetween(
  Iterable<Map<String, dynamic>> records,
  DateTime from,
  DateTime to,
) {
  final lower = from.toUtc().millisecondsSinceEpoch;
  final upper = to.toUtc().millisecondsSinceEpoch;
  if (upper <= lower) return 0;
  var total = 0;
  for (final record in records) {
    final segments = record['segments'];
    if (segments is! List) continue;
    for (final item in segments) {
      if (item is! Map ||
          item['durationMs'] is! int ||
          (item['durationMs'] as int) < 0) {
        continue;
      }
      final start = DateTime.tryParse('${item['start']}')
          ?.toUtc()
          .millisecondsSinceEpoch;
      if (start == null) continue;
      final end = start + (item['durationMs'] as int);
      total += math.max(0, math.min(end, upper) - math.max(start, lower));
    }
  }
  return total;
}

/// Additive vault files; the existing Note and Book formats are never changed.
class FocusController extends ChangeNotifier with WidgetsBindingObserver {
  FocusController(this._fs, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;
  final VaultFs Function() _fs;
  final DateTime Function() _clock;
  static const activePath = '.recording/focus/active.json';
  static const recordsPath = '.recording/focus/sessions';
  Map<String, dynamic>? active;
  List<Map<String, dynamic>> records = [];
  String? error;
  bool loading = true;
  bool _closed = false;
  bool _checkpointing = false;
  Timer? _ticker;
  Future<void> _operations = Future.value();

  /// Completes when all queued focus state disk operations have settled.
  Future<void> get idle => _operations;

  bool get running => active?['status'] == 'running';
  bool get paused => active?['status'] == 'paused';
  DateTime get now => _clock().toLocal();
  Map<String, dynamic>? get currentSummary => running || paused
      ? {
          ..._snapshot(active!['status'] as String),
          'endedAt': _clock().toUtc().toIso8601String(),
        }
      : null;

  Future<void> initialize() async {
    try {
      final fs = _fs();
      if (await fs.exists(activePath)) {
        final decoded = jsonDecode(await fs.readString(activePath));
        if (decoded is! Map ||
            decoded['schema'] != 1 ||
            decoded['id'] is! String ||
            decoded['elapsedMs'] is! int ||
            (decoded['elapsedMs'] as int) < 0 ||
            (decoded['targetMs'] != null &&
                (decoded['targetMs'] is! int ||
                    (decoded['targetMs'] as int) <= 0)) ||
            (decoded['segments'] != null && decoded['segments'] is! List) ||
            (decoded['status'] == 'running' &&
                DateTime.tryParse('${decoded['startedAt']}') == null)) {
          throw const FormatException("Cannot safely read focus timer state");
        }
        final item = Map<String, dynamic>.from(decoded);
        final id = item['id'] as String;
        if (!RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id)) {
          throw const FormatException("Invalid focus timer ID");
        }
        if (await fs.exists('$recordsPath/$id.json')) {
          // A crash after the completed record was written must never duplicate it.
          item['status'] = 'finished';
        } else if (item['status'] == 'running') {
          // Running means the user has not paused/finished it. Wall-clock time
          // survives Activity destruction, process death and phone reboot.
          // Preserve the anchor until a serialized checkpoint folds it in.
          item['interrupted'] = false;
        } else if (item['status'] != 'paused' && item['status'] != 'finished') {
          throw const FormatException("Unknown focus timer state");
        }
        active = item;
      }
      final target = active?['targetMs'] as int?;
      if (running && target != null && elapsed.inMilliseconds >= target) {
        await finish();
      }
      unawaited(FocusForeground.sync(active));
      await refresh();
      if (!_closed) {
        WidgetsBinding.instance.addObserver(this);
        _syncTicker();
      }
    } catch (_) {
      error = "Focus record cannot be safely read. Original file is unchanged.";
    } finally {
      loading = false;
      if (!_closed) notifyListeners();
    }
  }

  Duration get elapsed {
    final current = active;
    if (current == null) return Duration.zero;
    var ms = (current['elapsedMs'] as int?) ?? 0;
    if (current['status'] == 'running') {
      final start = DateTime.tryParse('${current['startedAt']}');
      if (start != null) {
        ms += math.max(0, _clock().difference(start).inMilliseconds);
      }
    }
    final target = current['targetMs'] as int?;
    if (target != null) ms = math.min(ms, target);
    return Duration(milliseconds: math.max(0, ms));
  }

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = Completer<T>();
    _operations = _operations.catchError((_) {}).then((_) async {
      try {
        result.complete(await operation());
      } catch (e, s) {
        result.completeError(e, s);
      }
    });
    return result.future;
  }

  Future<void> start({
    Duration? target,
    String? book,
    String? note,
    String activity = '',
  }) => _serialize(() async {
    if (loading || error != null || running || paused) {
      throw StateError("Finish the current focus session first");
    }
    if (target != null &&
        (target <= Duration.zero || target > const Duration(hours: 24))) {
      throw ArgumentError("Invalid focus duration");
    }
    final now = _clock();
    final item = <String, dynamic>{
      'schema': 1,
      'id': newId(),
      'status': 'running',
      'createdAt': now.toUtc().toIso8601String(),
      'startedAt': now.toUtc().toIso8601String(),
      'elapsedMs': 0,
      'segments': <Map<String, dynamic>>[],
      'targetMs': target?.inMilliseconds,
      'book': book,
      'note': note,
      'activity': activity.trim(),
      'interrupted': false,
    };
    await _fs().writeStringAtomic(activePath, jsonEncode(item));
    VaultChanges.bump(_fs());
    active = item;
    _syncTicker();
    unawaited(FocusForeground.sync(active, requestPermission: true));
    if (!_closed) notifyListeners();
  });

  Map<String, dynamic> _snapshot(String status) {
    final current = active!;
    final now = _clock();
    final segments = List<dynamic>.from(
      current['segments'] as List? ?? const [],
    );
    var durationMs = current['elapsedMs'] as int;
    var clockChanged = current['clockChanged'] == true;
    if (current['status'] == 'running') {
      final start = DateTime.parse(current['startedAt'] as String);
      final difference = now.difference(start).inMilliseconds;
      if (difference < 0) clockChanged = true;
      var increment = math.max(0, difference);
      final target = current['targetMs'] as int?;
      if (target != null) {
        increment = math.min(increment, math.max(0, target - durationMs));
      }
      if (increment > 0) {
        segments.add({
          'start': start.toUtc().toIso8601String(),
          'durationMs': increment,
        });
        durationMs += increment;
      }
    }
    return {
      ...current,
      'status': status,
      'elapsedMs': durationMs,
      'segments': segments,
      'clockChanged': clockChanged,
      'startedAt': status == 'running' ? now.toUtc().toIso8601String() : null,
    };
  }

  Future<void> pause() => _serialize(() async {
    if (!running) return;
    final next = _snapshot('paused');
    await _fs().writeStringAtomic(activePath, jsonEncode(next));
    VaultChanges.bump(_fs());
    active = next;
    _syncTicker();
    unawaited(FocusForeground.sync(active));
    if (!_closed) notifyListeners();
  });

  Future<void> resume() => _serialize(() async {
    if (!paused) return;
    final next = <String, dynamic>{
      ...active!,
      'status': 'running',
      'startedAt': _clock().toUtc().toIso8601String(),
    };
    await _fs().writeStringAtomic(activePath, jsonEncode(next));
    VaultChanges.bump(_fs());
    active = next;
    _syncTicker();
    unawaited(FocusForeground.sync(active, requestPermission: true));
    if (!_closed) notifyListeners();
  });

  Future<void> checkpoint() => _serialize(() async {
    if (!running) return;
    final next = _snapshot('running');
    await _fs().writeStringAtomic(activePath, jsonEncode(next));
    active = next;
  });

  Future<void> finish() => _serialize(() async {
    if (!running && !paused) return;
    var item = _snapshot('finished');
    item['endedAt'] = _clock().toUtc().toIso8601String();
    final fs = _fs();
    final path = '$recordsPath/${item['id']}.json';
    if (await fs.exists(path)) {
      final existing = jsonDecode(await fs.readString(path));
      if (existing is! Map ||
          existing['schema'] != 1 ||
          existing['id'] != item['id'] ||
          existing['createdAt'] != item['createdAt'] ||
          existing['status'] != 'finished') {
        throw StateError(
          "Focus record conflict. Original file was not overwritten.",
        );
      }
      item = Map<String, dynamic>.from(existing);
    } else {
      await fs.writeStringAtomic(path, jsonEncode(item));
    }
    // If this write fails the record already exists; recovery recognizes its ID.
    await fs.writeStringAtomic(activePath, jsonEncode(item));
    VaultChanges.bump(fs);
    active = item;
    _syncTicker();
    unawaited(FocusForeground.sync(active));
    await refresh();
    if (!_closed) notifyListeners();
  });

  /// Discards an in-progress (running or paused) session without writing a
  /// completed history record to `.recording/focus/sessions/`.
  Future<void> discard() => _serialize(() async {
    if (!running && !paused) return;
    final fs = _fs();
    if (await fs.exists(activePath)) {
      await fs.delete(activePath);
      VaultChanges.bump(fs);
    }
    active = null;
    _syncTicker();
    unawaited(FocusForeground.sync(null));
    if (!_closed) notifyListeners();
  });

  Future<void> updateRecord(
    String id, {
    required String activity,
    String? book,
    String? note,
  }) => _serialize(() async {
    if (!RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id)) {
      throw ArgumentError('Invalid focus record ID');
    }
    final path = '$recordsPath/$id.json';
    final value = jsonDecode(await _fs().readString(path));
    if (value is! Map ||
        value['schema'] != 1 ||
        value['id'] != id ||
        value['status'] != 'finished') {
      throw StateError(
        'Focus record cannot be edited safely. Original file is unchanged.',
      );
    }
    final updated = <String, dynamic>{
      ...Map<String, dynamic>.from(value),
      'activity': activity.trim(),
      'book': book == null || book.isEmpty
          ? null
          : normalizeVaultRelative(book),
      'note': note == null || note.isEmpty
          ? null
          : normalizeVaultRelative(note),
    };
    await _fs().writeStringAtomic(path, jsonEncode(updated));
    VaultChanges.bump(_fs());
    if (active?['id'] == id && active?['status'] == 'finished') {
      active = updated;
    }
    await refresh();
    if (!_closed) notifyListeners();
  });

  Future<void> deleteRecord(String id) => _serialize(() async {
    if (!RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id)) {
      throw ArgumentError("Invalid focus record ID");
    }
    final fs = _fs();
    final source = '$recordsPath/$id.json';
    if (await fs.exists(source)) {
      await fs.ensureDir('.recording/trash/focus');
      await fs.move(source, '.recording/trash/focus/$id-${newId()}.json');
      VaultChanges.bump(fs);
    }
    await refresh();
    if (!_closed) notifyListeners();
  });

  /// Reloads completed focus records (and idle active timer state) after external cloud sync.
  Future<void> reloadExternal() async {
    if (_closed) return;
    try {
      final fs = _fs();
      if (!running && await fs.exists(activePath)) {
        final decoded = jsonDecode(await fs.readString(activePath));
        if (decoded is Map &&
            decoded['schema'] == 1 &&
            decoded['id'] is String &&
            decoded['elapsedMs'] is int) {
          active = Map<String, dynamic>.from(decoded);
        }
      }
      await refresh();
      if (!_closed) notifyListeners();
    } catch (_) {}
  }

  Future<void> refresh() async {
    final fs = _fs();
    final nodes = await fs.list(recordsPath);
    final loaded = <Map<String, dynamic>>[];
    for (final node in nodes.where(
      (n) => !n.isDirectory && n.name.endsWith('.json'),
    )) {
      try {
        final value = jsonDecode(
          await fs.readString('$recordsPath/${node.name}'),
        );
        if (value is Map &&
            value['schema'] == 1 &&
            value['id'] is String &&
            value['elapsedMs'] is int) {
          loaded.add(Map<String, dynamic>.from(value));
        } else {
          error = "Some focus records use an unknown version. Originals are retained.";
        }
      } catch (_) {
        error = "Some focus records could not be read. Originals are retained.";
      }
    }
    loaded.sort((a, b) => '${b['endedAt']}'.compareTo('${a['endedAt']}'));
    records = loaded;
  }

  void _syncTicker() {
    if (_closed || !running) {
      _ticker?.cancel();
      _ticker = null;
      return;
    }
    _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  void _tick() {
    if (_closed) return;
    if (running) {
      final target = active?['targetMs'] as int?;
      if (target != null &&
          elapsed.inMilliseconds >= target &&
          !_checkpointing) {
        _checkpointing = true;
        unawaited(
          finish()
              .catchError((_) {
                error = "Focus record has not been saved. Please retry.";
              })
              .whenComplete(() {
                _checkpointing = false;
                if (!_closed) notifyListeners();
              }),
        );
      } else if (!_checkpointing && _clock().second % 15 == 0) {
        _checkpointing = true;
        unawaited(
          checkpoint()
              .catchError((_) {
                error = "Focus progress has not been saved. Check the vault folder.";
              })
              .whenComplete(() => _checkpointing = false),
        );
      }
      notifyListeners();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (running &&
        (state == AppLifecycleState.inactive ||
            state == AppLifecycleState.paused ||
            state == AppLifecycleState.detached)) {
      unawaited(
        checkpoint().catchError((_) {
          error = "Focus progress has not been saved. Check the vault folder.";
        }),
      );
    }
  }

  @override
  void dispose() {
    _closed = true;
    _ticker?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
