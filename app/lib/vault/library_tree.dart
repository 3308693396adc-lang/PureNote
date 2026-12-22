import 'dart:convert';

import '../util/hash.dart';
import '../util/ids.dart';
import 'vault_fs.dart';
import 'vault_changes.dart';

String libraryJoin(String parent, String name) =>
    parent.isEmpty ? name : '$parent/$name';
String libraryParent(String path) =>
    path.contains('/') ? path.substring(0, path.lastIndexOf('/')) : '';
String libraryName(String path) => path.split('/').last;

/// Additive V1 manifest. Physical Markdown/Book folders remain the source of
/// truth. Stable IDs, Book favourites and mixed manual order never alter bodies.
class LibraryTree {
  LibraryTree(this.fs, {this.onChanged});
  final void Function()? onChanged;
  static const path = '.recording/hierarchy.json';
  static const journal = '.recording/move-pending.json';
  final VaultFs fs;
  Map<String, dynamic> raw = {
    'version': 1,
    'nodes': <String, dynamic>{},
    'order': <String, dynamic>{},
    'bookStars': <dynamic>[],
  };
  String? _revision;
  bool dirty = false;
  Map<String, dynamic> get nodes =>
      Map<String, dynamic>.from(raw['nodes'] as Map);
  Map<String, dynamic> get order =>
      Map<String, dynamic>.from(raw['order'] as Map);
  Set<String> get bookStars =>
      (raw['bookStars'] as List).cast<String>().toSet();
  Map<String, int> get bookTimestamps {
    final map = raw['bookTimestamps'];
    if (map is! Map) return const {};
    return {
      for (final e in map.entries)
        if (e.key is String && e.value is int) e.key as String: e.value as int,
    };
  }

  int? bookTimestampOf(String bookId) {
    final map = raw['bookTimestamps'];
    if (map is Map) {
      final v = map[bookId];
      if (v is int && v > 86400000) return v;
    }
    return null;
  }

  void setBookTimestamp(String bookId, int epochMs) {
    if (bookId.isEmpty || epochMs <= 86400000) return;
    final currentMap = raw['bookTimestamps'];
    if (currentMap is Map && currentMap[bookId] == epochMs) return;
    final next = <String, dynamic>{
      if (currentMap is Map) ...Map<String, dynamic>.from(currentMap),
      bookId: epochMs,
    };
    raw = {...raw, 'bookTimestamps': next};
    dirty = true;
  }

  static Map<String, dynamic> decode(String source) {
    final data = jsonDecode(source);
    if (data is! Map ||
        data['version'] != 1 ||
        data['nodes'] is! Map ||
        data['order'] is! Map ||
        data['bookStars'] is! List) {
      throw const FormatException(
        "Books hierarchy is damaged or uses an unknown version. Original was not overwritten.",
      );
    }
    if (data.containsKey('bookTimestamps')) {
      final ts = data['bookTimestamps'];
      if (ts is! Map ||
          ts.entries.any((e) => e.key is! String || e.value is! int)) {
        throw const FormatException("Book timestamps are damaged");
      }
    }
    final value = Map<String, dynamic>.from(data);
    final ids = <String>{};
    for (final e in (value['nodes'] as Map).entries) {
      final p = e.key as String;
      normalizeVaultRelative(p);
      if (p.isEmpty ||
          p.endsWith('/') ||
          e.value is! String ||
          (e.value as String).isEmpty ||
          !ids.add(e.value as String)) {
        throw const FormatException("Conflicting Book node IDs or paths");
      }
    }
    for (final e in (value['order'] as Map).entries) {
      normalizeVaultRelative(e.key as String);
      if (e.value is! List ||
          (e.value as List).any((v) => v is! String) ||
          (e.value as List).toSet().length != (e.value as List).length) {
        throw const FormatException("Books order is damaged");
      }
    }
    if ((value['bookStars'] as List).any((v) => v is! String)) {
      throw const FormatException("Book favorites are damaged");
    }
    return value;
  }

  /// Safely decodes a V1 hierarchy manifest, automatically healing duplicate
  /// node IDs (e.g. from cross-device sync merging a renamed/moved path with
  /// its stale path) or invalid path/order entries without touching user files.
  ///
  /// Unrecognized future versions (`version != 1`) or structurally damaged
  /// files still throw [FormatException] so original metadata is never altered.
  static Future<({Map<String, dynamic> data, bool repaired})> decodeOrRepairV1(
    String source, {
    Future<bool> Function(String path)? existsOnDisk,
  }) async {
    try {
      return (data: decode(source), repaired: false);
    } on FormatException {
      // Fall through to V1-only structural conflict healing.
    }

    final parsed = jsonDecode(source);
    if (parsed is! Map ||
        parsed['version'] != 1 ||
        parsed['nodes'] is! Map ||
        parsed['order'] is! Map ||
        parsed['bookStars'] is! List) {
      throw const FormatException(
        "Books hierarchy is damaged or uses an unknown version. Original was not overwritten.",
      );
    }

    final rawNodes = parsed['nodes'] as Map;
    final idToPaths = <String, List<String>>{};
    final pathOrder = <String>[];
    final pathToIdRaw = <String, String>{};

    for (final entry in rawNodes.entries) {
      if (entry.key is! String || entry.value is! String) continue;
      final rawKey = entry.key as String;
      final nodeId = (entry.value as String).trim();
      if (rawKey.isEmpty || rawKey.endsWith('/') || nodeId.isEmpty) continue;
      String normalized;
      try {
        normalized = normalizeVaultRelative(rawKey);
      } catch (_) {
        continue;
      }
      if (normalized.isEmpty || normalized.endsWith('/')) continue;
      if (!pathToIdRaw.containsKey(normalized)) {
        pathOrder.add(normalized);
      }
      pathToIdRaw[normalized] = nodeId;
    }

    for (final p in pathOrder) {
      final nodeId = pathToIdRaw[p]!;
      (idToPaths[nodeId] ??= <String>[]).add(p);
    }

    final cleanNodes = <String, dynamic>{};
    final usedIds = <String>{};
    final addedOrderByParent = <String, List<String>>{};

    for (final entry in idToPaths.entries) {
      final nodeId = entry.key;
      final paths = entry.value;
      if (paths.length == 1) {
        cleanNodes[paths.first] = nodeId;
        usedIds.add(nodeId);
        continue;
      }

      // Same node ID mapped to multiple paths (typically rename/move + sync merge).
      final existing = <String>[];
      if (existsOnDisk != null) {
        for (final p in paths) {
          try {
            if (await existsOnDisk(p)) existing.add(p);
          } catch (_) {}
        }
      }

      if (existing.isNotEmpty) {
        // Keep the latest existing path on the original ID so annotations,
        // favorites and reading state stay attached to the real file.
        final winner = existing.last;
        cleanNodes[winner] = nodeId;
        usedIds.add(nodeId);
        for (final extra in existing) {
          if (extra == winner) continue;
          var fresh = newId();
          while (usedIds.contains(fresh)) {
            fresh = newId();
          }
          cleanNodes[extra] = fresh;
          usedIds.add(fresh);
          (addedOrderByParent[libraryParent(extra)] ??= <String>[]).add(fresh);
        }
      } else {
        // None of the conflicting paths exist on disk right now; keep one entry
        // so the manifest stays valid without duplicate IDs.
        cleanNodes[paths.last] = nodeId;
        usedIds.add(nodeId);
      }
    }

    final cleanOrder = <String, dynamic>{};
    final rawOrder = parsed['order'] as Map;
    for (final entry in rawOrder.entries) {
      if (entry.key is! String || entry.value is! List) continue;
      String parentKey;
      try {
        parentKey = normalizeVaultRelative(entry.key as String);
      } catch (_) {
        continue;
      }
      final seenInList = <String>{};
      final deduped = <String>[];
      for (final item in entry.value as List) {
        if (item is! String || item.isEmpty) continue;
        if (!usedIds.contains(item)) continue;
        if (seenInList.add(item)) deduped.add(item);
      }
      final extras = addedOrderByParent.remove(parentKey);
      if (extras != null) {
        for (final extraId in extras) {
          if (seenInList.add(extraId)) deduped.add(extraId);
        }
      }
      if (deduped.isNotEmpty) cleanOrder[parentKey] = deduped;
    }
    for (final entry in addedOrderByParent.entries) {
      final deduped = entry.value.toSet().toList();
      if (deduped.isNotEmpty) cleanOrder[entry.key] = deduped;
    }

    final seenStars = <String>{};
    final cleanStars = <String>[];
    for (final item in parsed['bookStars'] as List) {
      if (item is! String || !usedIds.contains(item)) continue;
      if (seenStars.add(item)) cleanStars.add(item);
    }

    final repairedMap = <String, dynamic>{
      ...Map<String, dynamic>.from(parsed),
      'version': 1,
      'nodes': cleanNodes,
      'order': cleanOrder,
      'bookStars': cleanStars,
    };

    if (parsed.containsKey('bookTimestamps')) {
      final rawTs = parsed['bookTimestamps'];
      if (rawTs is Map) {
        final cleanTs = <String, int>{};
        for (final e in rawTs.entries) {
          if (e.key is String &&
              e.value is int &&
              usedIds.contains(e.key) &&
              (e.value as int) > 86400000) {
            cleanTs[e.key as String] = e.value as int;
          }
        }
        if (cleanTs.isNotEmpty) {
          repairedMap['bookTimestamps'] = cleanTs;
        } else {
          repairedMap.remove('bookTimestamps');
        }
      } else {
        repairedMap.remove('bookTimestamps');
      }
    }

    final verified = decode(jsonEncode(repairedMap));
    return (data: verified, repaired: true);
  }

  Future<void> load() async {
    if (await fs.exists(path)) {
      final text = await fs.readString(path);
      final outcome = await decodeOrRepairV1(
        text,
        existsOnDisk: fs.exists,
      );
      raw = outcome.data;
      if (outcome.repaired) {
        try {
          await fs.ensureDir('.recording/trash');
          await fs.writeStringAtomic(
            '.recording/trash/hierarchy-conflict-${newId()}.json',
            text,
          );
        } catch (_) {
          // Best-effort backup of raw conflicting V1 manifest.
        }
        final fixed = jsonEncode(raw);
        try {
          await fs.writeStringAtomic(path, fixed);
          _revision = sha256Text(fixed);
          dirty = false;
          if (onChanged == null) VaultChanges.bump(fs);
          onChanged?.call();
        } catch (_) {
          _revision = sha256Text(text);
          dirty = true;
        }
        return;
      }
      _revision = sha256Text(text);
      dirty = false;
    } else {
      _revision = null;
    }
  }

  String id(String relative, {String? preferred}) {
    final clean = normalizeVaultRelative(relative);
    if (clean.isEmpty || clean.endsWith('/')) {
      throw ArgumentError('Invalid Book or Note path: "$relative"');
    }
    // Sorting calls this thousands of times. Existing identity lookup must be
    // O(1), without copying the complete manifest for every comparison.
    if ((raw['nodes'] as Map)[clean] case final String found) return found;
    final values = nodes;
    final value =
        preferred != null &&
            preferred.isNotEmpty &&
            !values.containsValue(preferred)
        ? preferred
        : newId();
    values[clean] = value;
    final parent = libraryParent(clean), positions = order;
    final previous = (positions[parent] as List?) ?? const [];
    positions[parent] = [...previous, if (!previous.contains(value)) value];
    raw = {...raw, 'nodes': values, 'order': positions};
    dirty = true;
    return value;
  }

  void forget(String prefix) {
    final values = nodes;
    final removed = values.entries
        .where((e) => e.key == prefix || e.key.startsWith('$prefix/'))
        .map((e) => e.value)
        .toSet();
    values.removeWhere((p, _) => p == prefix || p.startsWith('$prefix/'));
    final positions = order
      ..removeWhere((p, _) => p == prefix || p.startsWith('$prefix/'));
    for (final key in positions.keys.toList()) {
      positions[key] = (positions[key] as List)
          .where((id) => !removed.contains(id))
          .toList();
    }
    final nextTimestamps = raw['bookTimestamps'] is Map
        ? (Map<String, dynamic>.from(raw['bookTimestamps'] as Map)
            ..removeWhere((id, _) => removed.contains(id)))
        : null;
    raw = {
      ...raw,
      'nodes': values,
      'order': positions,
      'bookStars': bookStars.where((id) => !removed.contains(id)).toList(),
      'bookTimestamps': ?nextTimestamps,
    };
    dirty = true;
  }

  List<T> sort<T>(String parent, List<T> values, String Function(T) idOf) {
    final ids = (order[parent] as List? ?? const []).cast<String>();
    final positions = {for (var i = 0; i < ids.length; i++) ids[i]: i};
    final result = List<T>.of(values);
    // New entries append, independent of timestamps; ordinal fallback is stable.
    result.sort((a, b) {
      final ai = idOf(a), bi = idOf(b);
      final p = (positions[ai] ?? ids.length).compareTo(
        positions[bi] ?? ids.length,
      );
      return p != 0 ? p : ai.compareTo(bi);
    });
    return result;
  }

  void arrange(String parent, List<String> ids) {
    if (ids.toSet().length != ids.length) {
      throw StateError("Duplicate order node");
    }
    final direct = nodes.entries
        .where((e) => libraryParent(e.key) == parent)
        .map((e) => e.value as String)
        .toSet();
    if (ids.any((id) => !direct.contains(id))) {
      throw StateError("Ordering can only include siblings");
    }
    raw = {
      ...raw,
      'order': {...order, parent: ids},
    };
    dirty = true;
  }

  void relocate(String from, String to) {
    if (to == from || to.startsWith('$from/')) {
      throw StateError("Cannot move a Book into itself or a descendant");
    }
    final values = nodes;
    final moved = values.entries
        .where((e) => e.key == from || e.key.startsWith('$from/'))
        .toList();
    final movingId = values[from];
    final displacedIds = <String>{};
    for (final e in moved) {
      values.remove(e.key);
    }
    for (final e in moved) {
      final destPath = '$to${e.key.substring(from.length)}';
      final previousAtDest = values[destPath];
      if (previousAtDest is String && previousAtDest != e.value) {
        displacedIds.add(previousAtDest);
      }
      values[destPath] = e.value;
    }
    final nextOrder = <String, dynamic>{};
    for (final e in order.entries) {
      final destKey = e.key == from || e.key.startsWith('$from/')
          ? '$to${e.key.substring(from.length)}'
          : e.key;
      final merged = <String>[
        if (nextOrder[destKey] is List) ...(nextOrder[destKey] as List).cast<String>(),
        ...(e.value as List).cast<String>().where((id) => !displacedIds.contains(id)),
      ];
      nextOrder[destKey] = merged.toSet().toList();
    }
    if (libraryParent(from) != libraryParent(to) && movingId != null) {
      for (final list in nextOrder.values) {
        (list as List).remove(movingId);
      }
      final parent = libraryParent(to);
      final parentList = <String>[
        ...((nextOrder[parent] as List?) ?? const []).cast<String>(),
      ];
      if (!parentList.contains(movingId)) parentList.add(movingId);
      nextOrder[parent] = parentList;
    }
    final nextStars = displacedIds.isEmpty
        ? raw['bookStars']
        : bookStars.where((id) => !displacedIds.contains(id)).toList();
    final nextTimestamps = displacedIds.isNotEmpty && raw['bookTimestamps'] is Map
        ? (Map<String, dynamic>.from(raw['bookTimestamps'] as Map)
            ..removeWhere((id, _) => displacedIds.contains(id)))
        : raw['bookTimestamps'];
    raw = {
      ...raw,
      'nodes': values,
      'order': nextOrder,
      'bookStars': nextStars,
      'bookTimestamps': ?nextTimestamps,
    };
    dirty = true;
  }

  void toggleBook(String relative) {
    final values = bookStars, node = id(relative);
    if (!values.add(node)) values.remove(node);
    raw = {...raw, 'bookStars': values.toList()};
    dirty = true;
  }

  Future<bool> hasExternalChange() async {
    final current = await fs.exists(path)
        ? sha256Text(await fs.readString(path))
        : null;
    return current != _revision;
  }

  Future<void> save() async {
    if (!dirty) return;
    final current = await fs.exists(path)
        ? sha256Text(await fs.readString(path))
        : null;
    if (current != _revision) {
      throw StateError("Books were changed externally. Reload and retry.");
    }
    final text = jsonEncode(raw);
    decode(text); // Guard against ever persisting conflicting node IDs/paths.
    await fs.writeStringAtomic(path, text);
    _revision = sha256Text(text);
    dirty = false;
    if (onChanged == null) VaultChanges.bump(fs);
    onChanged?.call();
  }

  Future<void> apply(Map<String, dynamic> value) async {
    decode(jsonEncode(value));
    raw = value;
    dirty = true;
    await save();
  }
}
