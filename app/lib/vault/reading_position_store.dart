import 'dart:convert';

import 'vault_fs.dart';
import 'vault_repository.dart';

/// Persisted last-exit reading/editing position for a single Note, Word
/// document, protected read-only record, or plain-text file.
class NoteReadingPosition {
  const NoteReadingPosition({
    this.scrollY = 0,
    this.maxScrollY = 0,
    this.ratio = 0,
    this.atBottom = false,
    this.anchorIndex,
    this.anchorOffsetRatio = 0,
    this.anchorText = '',
    this.viewportWidth = 0,
    this.viewportHeight = 0,
    this.mode = 'visual',
    this.sourceOffset,
    this.sourceMaxExtent,
    this.sourceRatio,
    this.protectedOffset,
    this.textOffset,
    this.path = '',
    this.updatedAtMs = 0,
  });

  final double scrollY;
  final double maxScrollY;
  final double ratio;
  final bool atBottom;
  final int? anchorIndex;
  final double anchorOffsetRatio;
  final String anchorText;
  final double viewportWidth;
  final double viewportHeight;
  final String mode;
  final double? sourceOffset;
  final double? sourceMaxExtent;
  final double? sourceRatio;
  final double? protectedOffset;
  final double? textOffset;
  final String path;
  final int updatedAtMs;

  bool get hasVisualPosition =>
      atBottom ||
      scrollY > 4.0 ||
      ratio > 0.002 ||
      (anchorIndex != null && anchorIndex! > 0);

  bool get shouldFoldTitleOnOpen =>
      atBottom ||
      scrollY > 32.0 ||
      ratio > 0.02 ||
      (anchorIndex != null && anchorIndex! >= 2);

  bool hasPositionForMode(String targetMode) {
    if (targetMode == 'text') {
      return (textOffset != null && textOffset! > 4.0) ||
          atBottom ||
          ratio > 0.002;
    }
    if (targetMode == 'protected') {
      return (protectedOffset != null && protectedOffset! > 4.0) ||
          atBottom ||
          ratio > 0.002;
    }
    if (targetMode == 'source') {
      return (sourceOffset != null && sourceOffset! > 4.0) ||
          (sourceRatio != null && sourceRatio! > 0.002) ||
          hasVisualPosition;
    }
    return hasVisualPosition;
  }

  /// Resolves a target scroll offset for native Flutter ScrollControllers
  /// (`source`, `protected`, or `text`).
  double? resolveNativeOffset({
    required double maxScrollExtent,
    required String targetMode,
  }) {
    if (!maxScrollExtent.isFinite || maxScrollExtent <= 0) return null;
    if (targetMode == 'source') {
      if (sourceOffset != null && sourceOffset!.isFinite) {
        if (atBottom && mode == 'source') return maxScrollExtent;
        if (sourceMaxExtent != null &&
            sourceMaxExtent! > 0 &&
            sourceRatio != null &&
            (maxScrollExtent - sourceMaxExtent!).abs() >
                maxScrollExtent * 0.25 + 120) {
          return (sourceRatio!.clamp(0.0, 1.0) * maxScrollExtent)
              .clamp(0.0, maxScrollExtent);
        }
        return sourceOffset!.clamp(0.0, maxScrollExtent);
      }
      if (atBottom) return maxScrollExtent;
      if (ratio > 0.002) {
        return (ratio.clamp(0.0, 1.0) * maxScrollExtent)
            .clamp(0.0, maxScrollExtent);
      }
      return null;
    }
    if (targetMode == 'protected') {
      if (protectedOffset != null && protectedOffset!.isFinite) {
        if (atBottom && mode == 'protected') return maxScrollExtent;
        return protectedOffset!.clamp(0.0, maxScrollExtent);
      }
      if (atBottom) return maxScrollExtent;
      if (ratio > 0.002) {
        return (ratio.clamp(0.0, 1.0) * maxScrollExtent)
            .clamp(0.0, maxScrollExtent);
      }
      return null;
    }
    if (targetMode == 'text') {
      if (textOffset != null && textOffset!.isFinite) {
        if (atBottom && mode == 'text') return maxScrollExtent;
        return textOffset!.clamp(0.0, maxScrollExtent);
      }
      if (atBottom) return maxScrollExtent;
      if (ratio > 0.002) {
        return (ratio.clamp(0.0, 1.0) * maxScrollExtent)
            .clamp(0.0, maxScrollExtent);
      }
      return null;
    }
    return null;
  }

  Map<String, dynamic> toEditorPayload() => {
    'scrollY': scrollY.round(),
    'maxScrollY': maxScrollY.round(),
    'ratio': double.parse(ratio.clamp(0.0, 1.0).toStringAsFixed(4)),
    'atBottom': atBottom,
    if (anchorIndex != null) 'anchorIndex': anchorIndex,
    'anchorOffsetRatio': double.parse(
      anchorOffsetRatio.clamp(0.0, 1.0).toStringAsFixed(4),
    ),
    if (anchorText.isNotEmpty) 'anchorText': anchorText,
    'viewportWidth': viewportWidth.round(),
    'viewportHeight': viewportHeight.round(),
  };

  NoteReadingPosition copyWith({
    double? scrollY,
    double? maxScrollY,
    double? ratio,
    bool? atBottom,
    int? anchorIndex,
    bool clearAnchor = false,
    double? anchorOffsetRatio,
    String? anchorText,
    double? viewportWidth,
    double? viewportHeight,
    String? mode,
    double? sourceOffset,
    double? sourceMaxExtent,
    double? sourceRatio,
    double? protectedOffset,
    double? textOffset,
    String? path,
    int? updatedAtMs,
  }) => NoteReadingPosition(
    scrollY: scrollY ?? this.scrollY,
    maxScrollY: maxScrollY ?? this.maxScrollY,
    ratio: ratio ?? this.ratio,
    atBottom: atBottom ?? this.atBottom,
    anchorIndex: clearAnchor ? null : (anchorIndex ?? this.anchorIndex),
    anchorOffsetRatio: clearAnchor
        ? 0
        : (anchorOffsetRatio ?? this.anchorOffsetRatio),
    anchorText: clearAnchor ? '' : (anchorText ?? this.anchorText),
    viewportWidth: viewportWidth ?? this.viewportWidth,
    viewportHeight: viewportHeight ?? this.viewportHeight,
    mode: mode ?? this.mode,
    sourceOffset: sourceOffset ?? this.sourceOffset,
    sourceMaxExtent: sourceMaxExtent ?? this.sourceMaxExtent,
    sourceRatio: sourceRatio ?? this.sourceRatio,
    protectedOffset: protectedOffset ?? this.protectedOffset,
    textOffset: textOffset ?? this.textOffset,
    path: path ?? this.path,
    updatedAtMs: updatedAtMs ?? this.updatedAtMs,
  );

  Map<String, dynamic> toJson() => {
    'scrollY': double.parse(scrollY.toStringAsFixed(2)),
    'maxScrollY': double.parse(maxScrollY.toStringAsFixed(2)),
    'ratio': double.parse(ratio.clamp(0.0, 1.0).toStringAsFixed(4)),
    'atBottom': atBottom,
    if (anchorIndex != null) 'anchorIndex': anchorIndex,
    if (anchorIndex != null)
      'anchorOffsetRatio': double.parse(
        anchorOffsetRatio.clamp(0.0, 1.0).toStringAsFixed(4),
      ),
    if (anchorText.isNotEmpty) 'anchorText': anchorText,
    if (viewportWidth > 0) 'viewportWidth': viewportWidth.round(),
    if (viewportHeight > 0) 'viewportHeight': viewportHeight.round(),
    'mode': mode,
    if (sourceOffset != null)
      'sourceOffset': double.parse(sourceOffset!.toStringAsFixed(2)),
    if (sourceMaxExtent != null)
      'sourceMaxExtent': double.parse(sourceMaxExtent!.toStringAsFixed(2)),
    if (sourceRatio != null)
      'sourceRatio': double.parse(
        sourceRatio!.clamp(0.0, 1.0).toStringAsFixed(4),
      ),
    if (protectedOffset != null)
      'protectedOffset': double.parse(protectedOffset!.toStringAsFixed(2)),
    if (textOffset != null)
      'textOffset': double.parse(textOffset!.toStringAsFixed(2)),
    if (path.isNotEmpty) 'path': path,
    'updatedAtMs': updatedAtMs,
  };

  static double _nonNeg(Object? raw, {double fallback = 0}) {
    if (raw is num && raw.isFinite && raw >= 0) return raw.toDouble();
    return fallback;
  }

  static double? _optionalNonNeg(Object? raw) {
    if (raw is num && raw.isFinite && raw >= 0) return raw.toDouble();
    return null;
  }

  static double _unit(Object? raw, {double fallback = 0}) {
    if (raw is num && raw.isFinite) return raw.toDouble().clamp(0.0, 1.0);
    return fallback;
  }

  static NoteReadingPosition? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final rawAnchor = raw['anchorIndex'];
    final anchorIndex = rawAnchor is num && rawAnchor.isFinite && rawAnchor >= 0
        ? rawAnchor.toInt()
        : null;
    final rawMode = raw['mode'];
    final mode =
        rawMode is String &&
            const {'visual', 'source', 'protected', 'text'}.contains(rawMode)
        ? rawMode
        : 'visual';
    final rawText = raw['anchorText'];
    final anchorText = rawText is String
        ? rawText.trim().substring(
            0,
            rawText.trim().length > 64 ? 64 : rawText.trim().length,
          )
        : '';
    final rawUpdated = raw['updatedAtMs'];
    final updatedAtMs = rawUpdated is num && rawUpdated.isFinite && rawUpdated >= 0
        ? rawUpdated.toInt()
        : 0;
    final rawPath = raw['path'];
    final path = rawPath is String ? normalizeVaultRelative(rawPath) : '';
    final scrollY = _nonNeg(raw['scrollY']);
    final maxScrollY = _nonNeg(raw['maxScrollY']);
    final derivedRatio = maxScrollY > 0
        ? (scrollY / maxScrollY).clamp(0.0, 1.0)
        : 0.0;
    final ratio = raw['ratio'] is num
        ? _unit(raw['ratio'])
        : derivedRatio;
    final sourceRatio = raw['sourceRatio'] is num
        ? _unit(raw['sourceRatio'])
        : null;
    return NoteReadingPosition(
      scrollY: scrollY,
      maxScrollY: maxScrollY,
      ratio: ratio,
      atBottom: raw['atBottom'] == true,
      anchorIndex: anchorIndex,
      anchorOffsetRatio: _unit(raw['anchorOffsetRatio']),
      anchorText: anchorText,
      viewportWidth: _nonNeg(raw['viewportWidth']),
      viewportHeight: _nonNeg(raw['viewportHeight']),
      mode: mode,
      sourceOffset: _optionalNonNeg(raw['sourceOffset']),
      sourceMaxExtent: _optionalNonNeg(raw['sourceMaxExtent']),
      sourceRatio: sourceRatio,
      protectedOffset: _optionalNonNeg(raw['protectedOffset']),
      textOffset: _optionalNonNeg(raw['textOffset']),
      path: path,
      updatedAtMs: updatedAtMs,
    );
  }
}

class _ListScrollEntry {
  const _ListScrollEntry({required this.offset, required this.updatedAtMs});

  final double offset;
  final int updatedAtMs;

  Map<String, dynamic> toJson() => {
    'offset': double.parse(offset.toStringAsFixed(2)),
    'updatedAtMs': updatedAtMs,
  };

  static _ListScrollEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final offset = raw['offset'];
    if (offset is! num || !offset.isFinite || offset < 0) return null;
    final updated = raw['updatedAtMs'];
    return _ListScrollEntry(
      offset: offset.toDouble(),
      updatedAtMs: updated is num && updated.isFinite && updated >= 0
          ? updated.toInt()
          : 0,
    );
  }
}

class _ReadingPositionBucket {
  bool loaded = false;
  bool writable = false;
  final Map<String, NoteReadingPosition> notes = {};
  final Map<String, String> pathIndex = {};
  final Map<String, _ListScrollEntry> lists = {};
  Future<void>? loadFuture;
  Future<void> writeQueue = Future<void>.value();
}

/// Device-local, atomic persistence for last-exit reading/editing positions.
///
/// Stored under `.recording/cache/reading_positions.json` so:
/// - User Markdown/DOCX/TXT files are never mutated or re-hashed;
/// - Cloud sync manifests ignore `.recording/cache/` (zero noisy sync churn);
/// - Entries follow stable note/tree IDs across renames and Book moves;
/// - Unknown future schemas are preserved untouched (refusing overwrite).
class ReadingPositionStore {
  ReadingPositionStore(this.fs);

  factory ReadingPositionStore.of(VaultRepository repo) =>
      ReadingPositionStore(repo.fs);

  final VaultFs fs;

  static const storagePath = '.recording/cache/reading_positions.json';
  static const cacheDir = '.recording/cache';
  static const maxNotes = 500;
  static const maxLists = 200;

  static final _buckets = Expando<_ReadingPositionBucket>(
    'ReadingPositionStore',
  );

  _ReadingPositionBucket _bucket() =>
      _buckets[fs] ??= _ReadingPositionBucket();

  static String _keyFor({required String entryId, required String path}) {
    final cleanId = entryId.trim();
    if (cleanId.isNotEmpty) return cleanId;
    return 'path:$path';
  }

  Future<void> warmUp() => _ensureLoaded();

  Future<void> _ensureLoaded() async {
    final bucket = _bucket();
    if (bucket.loaded) return;
    final existing = bucket.loadFuture;
    if (existing != null) {
      await existing;
      return;
    }
    final future = _loadInto(bucket);
    bucket.loadFuture = future;
    try {
      await future;
    } finally {
      if (identical(bucket.loadFuture, future)) {
        bucket.loadFuture = null;
      }
    }
  }

  Future<void> _loadInto(_ReadingPositionBucket bucket) async {
    try {
      if (!await fs.exists(storagePath)) {
        bucket.writable = true;
        return;
      }
      final raw = await fs.readString(storagePath);
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      if (decoded['schema'] != null && decoded['schema'] != 1) return;
      final rawNotes = decoded['notes'];
      final rawPathIndex = decoded['pathIndex'];
      final rawLists = decoded['lists'];
      // Read usable entries from legacy or partial files, but only replace
      // the on-disk cache when we understood the complete document.
      var valid = decoded['schema'] == 1 &&
          rawNotes is Map &&
          rawPathIndex is Map &&
          rawLists is Map;
      if (rawNotes is Map) {
        for (final entry in rawNotes.entries) {
          final key = entry.key;
          final parsed = NoteReadingPosition.fromJson(entry.value);
          if (key is! String || key.isEmpty || parsed == null) {
            valid = false;
            continue;
          }
          bucket.notes[key] = parsed;
          if (rawPathIndex == null && parsed.path.isNotEmpty) {
            bucket.pathIndex[parsed.path] = key;
          }
        }
      }
      if (rawPathIndex is Map) {
        for (final entry in rawPathIndex.entries) {
          final path = normalizeVaultRelative(entry.key as String);
          final key = entry.value;
          if (path.isEmpty || key is! String || bucket.notes[key]?.path != path) {
            valid = false;
            continue;
          }
          bucket.pathIndex[path] = key;
        }
      }
      if (rawLists is Map) {
        for (final entry in rawLists.entries) {
          final key = entry.key;
          final parsed = _ListScrollEntry.fromJson(entry.value);
          if (key is! String || key.isEmpty || parsed == null) {
            valid = false;
            continue;
          }
          bucket.lists[key] = parsed;
        }
      }
      bucket.writable = valid;
    } catch (_) {
      // I/O and decoding errors leave the original file untouched.
    } finally {
      bucket.loaded = true;
    }
  }

  Future<NoteReadingPosition?> readNote({
    String entryId = '',
    required String relativePath,
  }) async {
    await _ensureLoaded();
    final bucket = _bucket();
    final cleanPath = normalizeVaultRelative(relativePath);
    final cleanId = entryId.trim();
    // A path can be reused by a different record. Only a path-only entry
    // may migrate to a previously unseen stable ID.
    final key = cleanId.isEmpty ? bucket.pathIndex[cleanPath] : cleanId;
    return bucket.notes[key] ?? bucket.notes['path:$cleanPath'];
  }

  Future<void> saveNote({
    String entryId = '',
    required String relativePath,
    required NoteReadingPosition position,
  }) async {
    await _ensureLoaded();
    final bucket = _bucket();
    final cleanPath = normalizeVaultRelative(relativePath);
    final key = _keyFor(entryId: entryId, path: cleanPath);
    if (key == 'path:') return;

    final nowMs = position.updatedAtMs > 0
        ? position.updatedAtMs
        : DateTime.now().millisecondsSinceEpoch;
    final stored = position.copyWith(path: cleanPath, updatedAtMs: nowMs);

    // If an older path-based entry existed before entryId became available,
    // consolidate it under the stable entryId.
    if (entryId.trim().isNotEmpty && cleanPath.isNotEmpty) {
      final oldPathKey = 'path:$cleanPath';
      if (oldPathKey != key) {
        bucket.notes.remove(oldPathKey);
      }
    }
    final previous = bucket.notes[key];
    if (previous != null &&
        previous.path.isNotEmpty &&
        previous.path != cleanPath &&
        bucket.pathIndex[previous.path] == key) {
      bucket.pathIndex.remove(previous.path);
    }
    bucket.notes[key] = stored;
    if (cleanPath.isNotEmpty) {
      bucket.pathIndex[cleanPath] = key;
    }
    _pruneNotes(bucket);
    await _scheduleWrite(bucket);
  }

  Future<void> removeNote({
    String entryId = '',
    required String relativePath,
  }) async {
    await _ensureLoaded();
    final bucket = _bucket();
    final cleanPath = normalizeVaultRelative(relativePath);
    final cleanId = entryId.trim();
    var removed = false;
    if (cleanId.isNotEmpty) {
      final prev = bucket.notes.remove(cleanId);
      if (prev != null) {
        removed = true;
        if (prev.path.isNotEmpty && bucket.pathIndex[prev.path] == cleanId) {
          bucket.pathIndex.remove(prev.path);
        }
      }
    }
    if (cleanPath.isNotEmpty) {
      final mapped = bucket.pathIndex[cleanPath];
      if (mapped != null && (cleanId.isEmpty || mapped == 'path:$cleanPath')) {
        bucket.pathIndex.remove(cleanPath);
        removed = bucket.notes.remove(mapped) != null || removed;
      }
      if (bucket.notes.remove('path:$cleanPath') != null) {
        removed = true;
      }
    }
    if (removed) {
      await _scheduleWrite(bucket);
    }
  }

  /// Synchronous best-effort lookup for already-loaded list offsets so a
  /// freshly created ScrollController starts at the saved offset on frame 0.
  double? peekListOffset(String viewKey) {
    final bucket = _buckets[fs];
    if (bucket == null || !bucket.loaded) return null;
    final entry = bucket.lists[viewKey];
    if (entry == null || entry.offset <= 0.5) return null;
    return entry.offset;
  }

  Future<double?> readListOffset(String viewKey) async {
    await _ensureLoaded();
    final entry = _bucket().lists[viewKey];
    if (entry == null || entry.offset <= 0.5) return null;
    return entry.offset;
  }

  Future<void> saveListOffset(String viewKey, double offset) async {
    final cleanKey = viewKey.trim();
    if (cleanKey.isEmpty || !offset.isFinite) return;
    await _ensureLoaded();
    final bucket = _bucket();
    final clamped = offset < 0 ? 0.0 : offset;
    final existing = bucket.lists[cleanKey];
    if (clamped <= 0.5) {
      if (existing == null) return;
      bucket.lists.remove(cleanKey);
    } else {
      if (existing != null && (existing.offset - clamped).abs() < 1.0) return;
      bucket.lists[cleanKey] = _ListScrollEntry(
        offset: clamped,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      _pruneLists(bucket);
    }
    await _scheduleWrite(bucket);
  }

  Future<void> flush() async {
    final bucket = _buckets[fs];
    if (bucket == null) return;
    await bucket.writeQueue;
  }

  void _pruneNotes(_ReadingPositionBucket bucket) {
    if (bucket.notes.length <= maxNotes) return;
    final entries = bucket.notes.entries.toList()
      ..sort((a, b) => a.value.updatedAtMs.compareTo(b.value.updatedAtMs));
    final toRemove = entries.length - maxNotes;
    for (var i = 0; i < toRemove; i++) {
      final entry = entries[i];
      bucket.notes.remove(entry.key);
      if (entry.value.path.isNotEmpty &&
          bucket.pathIndex[entry.value.path] == entry.key) {
        bucket.pathIndex.remove(entry.value.path);
      }
    }
    bucket.pathIndex.removeWhere((_, key) => !bucket.notes.containsKey(key));
  }

  void _pruneLists(_ReadingPositionBucket bucket) {
    if (bucket.lists.length <= maxLists) return;
    final entries = bucket.lists.entries.toList()
      ..sort((a, b) => a.value.updatedAtMs.compareTo(b.value.updatedAtMs));
    final toRemove = entries.length - maxLists;
    for (var i = 0; i < toRemove; i++) {
      bucket.lists.remove(entries[i].key);
    }
  }

  Future<void> _scheduleWrite(_ReadingPositionBucket bucket) {
    if (!bucket.writable) return Future<void>.value();
    final payload = jsonEncode({
      'schema': 1,
      'notes': {
        for (final entry in bucket.notes.entries)
          entry.key: entry.value.toJson(),
      },
      'pathIndex': Map<String, String>.from(bucket.pathIndex),
      'lists': {
        for (final entry in bucket.lists.entries)
          entry.key: entry.value.toJson(),
      },
    });
    final operation = bucket.writeQueue
        .catchError((Object _) {})
        .then((_) async {
          try {
            await fs.ensureDir(cacheDir);
            await fs.writeStringAtomic(storagePath, payload);
          } catch (_) {
            // Non-fatal: unavailable or read-only storage must never fail exits.
          }
        });
    bucket.writeQueue = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }
}
