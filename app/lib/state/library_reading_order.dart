import 'dart:convert';

import '../model/library_item.dart';
import '../vault/vault_fs.dart';

/// Local viewing history. Never change document timestamps or put synthetic
/// map paths into the hierarchy of real files and folders.
class LibraryReadingOrder {
  LibraryReadingOrder(this.fs);
  final VaultFs fs;
  static const _path = '.recording/cache/library_reading_order.json';
  final _opened = <String, int>{};
  final _slots = <String, int>{};
  int _lastOpenedMicros = 0;
  Future<void>? _loading;
  Future<void>? _writes;
  bool _loaded = false;
  bool _writable = true;

  bool get isLoaded => _loaded;

  int _nextOpenedMicros() {
    final now = DateTime.now().microsecondsSinceEpoch;
    final next = now > _lastOpenedMicros ? now : _lastOpenedMicros + 1;
    _lastOpenedMicros = next;
    return next;
  }

  /// Explicit local open timestamp in microseconds, or `null` if never opened
  /// directly on this device.
  int? openedTimeOf(LibraryItem item) => _opened[item.readingKey];

  void markOpenedInMemory(LibraryItem item) {
    _opened[item.readingKey] = _nextOpenedMicros();
  }

  Future<void> load() async {
    if (_loaded) return;
    await (_loading ??= _read());
    _loaded = true;
    _loading = null;
  }

  Future<void> _read() async {
    try {
      if (!await fs.exists(_path)) return;
      final data = jsonDecode(await fs.readString(_path));
      if (data is! Map || data['version'] != 1) {
        _writable = false;
        return;
      }
      _opened.addAll(Map<String, int>.from(data['opened'] as Map));
      for (final ts in _opened.values) {
        if (ts > _lastOpenedMicros) _lastOpenedMicros = ts;
      }
      _slots.addAll(Map<String, int>.from(data['slots'] as Map));
    } catch (_) {
      // Preserve an unknown or damaged cache and allow in-session browsing.
      _writable = false;
    }
  }

  int timeOf(LibraryItem item) {
    final modified = item.modified.microsecondsSinceEpoch;
    final seen = _opened[item.readingKey] ?? 0;
    return seen > modified ? seen : modified;
  }

  int newestFirst(LibraryItem a, LibraryItem b) {
    final byTime = timeOf(b).compareTo(timeOf(a));
    return byTime != 0 ? byTime : a.path.compareTo(b.path);
  }

  List<LibraryItem> merge(List<LibraryItem> files, List<LibraryItem> maps) {
    if (maps.isEmpty) return files;
    final result = [...files];
    final placed = maps.where((e) => _slots.containsKey(e.readingKey)).toList()
      ..sort((a, b) => _slots[a.readingKey]!.compareTo(_slots[b.readingKey]!));
    for (final m in placed) {
      result.insert(_slots[m.readingKey]!.clamp(0, result.length), m);
    }
    for (final m in maps.where((e) => !_slots.containsKey(e.readingKey))) {
      final index = result.indexWhere((item) => newestFirst(m, item) < 0);
      result.insert(index < 0 ? result.length : index, m);
    }
    return result;
  }

  Future<void> remember(
    List<LibraryItem> siblings, {
    LibraryItem? opened,
  }) async {
    await load();
    if (opened != null) {
      _opened[opened.readingKey] = _nextOpenedMicros();
    }
    for (var i = 0; i < siblings.length; i++) {
      if (siblings[i].mindMap != null) _slots[siblings[i].readingKey] = i;
    }
    if (!_writable) return;
    final previous = _writes;
    Future<void> write() async {
      if (previous != null) await previous;
      try {
        await fs.ensureDir('.recording/cache');
        await fs.writeStringAtomic(
          _path,
          jsonEncode({'version': 1, 'opened': _opened, 'slots': _slots}),
        );
      } on Exception {
        // Viewing a read-only vault still works.
      }
    }

    final current = _writes = write();
    try {
      await current;
    } finally {
      if (identical(_writes, current)) _writes = null;
    }
  }
}
