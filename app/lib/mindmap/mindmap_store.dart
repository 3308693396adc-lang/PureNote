import '../util/hash.dart';
import '../util/ids.dart';
import '../vault/vault_changes.dart';
import '../vault/vault_fs.dart';
import 'mindmap_models.dart';

class MindMapSaveConflictError extends StateError {
  MindMapSaveConflictError([
    super.message = 'Mind map was changed elsewhere. Reopen it before saving.',
  ]);
}

class MindMapSnapshot {
  const MindMapSnapshot(this.maps, this.issues);

  final List<MindMapDocument> maps;
  final List<String> issues;

  List<MindMapDocument> forBook(String bookPath, {String? bookId}) {
    final normalized = normalizeVaultRelative(bookPath);
    final filtered = maps.where((m) {
      if (m.isTrashed) return false;
      if (normalizeVaultRelative(m.bookPath) == normalized) return true;
      if (bookId != null && bookId.isNotEmpty && m.bookId == bookId) {
        return true;
      }
      return false;
    }).toList();
    filtered.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return filtered;
  }
}

class _MindMapQueue {
  Future<void> tail = Future.value();
}

class _MindMapCacheEntry {
  const _MindMapCacheEntry({
    required this.size,
    required this.modified,
    required this.doc,
  });

  final int? size;
  final DateTime modified;
  final MindMapDocument doc;
}

class MindMapStore {
  MindMapStore(this.fs);

  final VaultFs fs;

  static const directory = '.recording/mindmaps';
  static final _queues = Expando<_MindMapQueue>();
  static final _caches = Expando<Map<String, _MindMapCacheEntry>>();

  Map<String, _MindMapCacheEntry> get _cache =>
      _caches[fs] ??= <String, _MindMapCacheEntry>{};

  void _invalidate(String id) {
    _caches[fs]?.remove('$id.json');
  }

  static String path(String id) {
    if (!MindMapDocument.idPattern.hasMatch(id)) {
      throw const FormatException('Invalid mind map ID');
    }
    return '$directory/$id.json';
  }

  static bool isMapPath(String name) {
    final lower = name.toLowerCase();
    return lower.startsWith('$directory/') &&
        name.split('/').length == 3 &&
        lower.endsWith('.json');
  }

  static MindMapDocument decodeFile(String name, String text) {
    final doc = MindMapDocument.decode(text, revision: sha256Text(text));
    if (name != path(doc.id)) {
      throw const FormatException('Mind map file name and ID do not match');
    }
    return doc;
  }

  Future<T> _serial<T>(Future<T> Function() action) {
    final queue = _queues[fs] ??= _MindMapQueue();
    final next = queue.tail.then((_) => action());
    queue.tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<MindMapSnapshot> load({bool includeTrashed = false}) async {
    if (!await fs.exists(directory)) {
      _caches[fs]?.clear();
      return const MindMapSnapshot([], []);
    }
    final nodes = (await fs.list(directory))
        .where(
          (n) =>
              !n.isDirectory &&
              !n.name.startsWith('.') &&
              n.name.toLowerCase().endsWith('.json') &&
              !n.name.endsWith('.tmp') &&
              !n.name.endsWith('.bak') &&
              !n.name.endsWith('.lock'),
        )
        .toList();
    final cache = _cache;
    final presentNames = {for (final node in nodes) node.name};
    cache.removeWhere((name, _) => !presentNames.contains(name));

    final maps = <MindMapDocument>[];
    final issues = <String>[];
    final toRead = <VaultNode>[];
    for (final node in nodes) {
      final cached = cache[node.name];
      if (cached != null &&
          node.modified.millisecondsSinceEpoch > 0 &&
          cached.size == node.size &&
          cached.modified == node.modified) {
        if (includeTrashed || !cached.doc.isTrashed) {
          maps.add(cached.doc);
        }
      } else {
        toRead.add(node);
      }
    }
    for (var offset = 0; offset < toRead.length; offset += 8) {
      await Future.wait(
        toRead.skip(offset).take(8).map((node) async {
          final relative = '$directory/${node.name}';
          try {
            final decoded = decodeFile(relative, await fs.readString(relative));
            cache[node.name] = _MindMapCacheEntry(
              size: node.size,
              modified: node.modified,
              doc: decoded,
            );
            if (includeTrashed || !decoded.isTrashed) {
              maps.add(decoded);
            }
          } catch (_) {
            // Preserve unreadable or future-version metadata without failing vault load.
            cache.remove(node.name);
            issues.add('Unable to read ${node.name}. Original is retained.');
          }
        }),
      );
    }
    maps.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return MindMapSnapshot(
      List.unmodifiable(maps),
      List.unmodifiable(issues),
    );
  }

  Future<MindMapDocument?> read(String id) async {
    final relative = path(id);
    if (!await fs.exists(relative)) return null;
    return decodeFile(relative, await fs.readString(relative));
  }

  Future<MindMapDocument> create({
    required String bookPath,
    String bookId = '',
    required String title,
    MindMapLayoutMode layoutMode = MindMapLayoutMode.right,
    MindMapNode? initialRoot,
    List<MindMapCrossLink> crossLinks = const [],
    List<MindMapSummaryGroup> summaries = const [],
  }) => _serial(() async {
    await fs.ensureDir(directory);
    var id = newId();
    while (await fs.exists(path(id))) {
      id = newId();
    }
    final cleanTitle = title.trim().isEmpty ? '未命名思维导图' : title.trim();
    final now = DateTime.now().toUtc().toIso8601String();
    final root =
        initialRoot ??
        MindMapNode(
          id: newId(),
          title: cleanTitle,
          tone: MindMapTone.pine,
        );
    final doc = MindMapDocument(
      id: id,
      bookPath: normalizeVaultRelative(bookPath),
      bookId: bookId,
      title: cleanTitle,
      layoutMode: layoutMode,
      root: root,
      crossLinks: List.unmodifiable(crossLinks),
      summaries: List.unmodifiable(summaries),
      createdAt: now,
      updatedAt: now,
    ).pruned();
    final relative = path(id);
    final text = doc.encode();
    await fs.writeStringAtomic(relative, text);
    _invalidate(id);
    VaultChanges.bump(fs);
    return decodeFile(relative, text);
  });

  static List<String> _appendPriorRevision(
    List<String> existing,
    String? latestHash,
  ) {
    final out = <String>[];
    if (latestHash != null && latestHash.isNotEmpty) {
      out.add(latestHash);
    }
    for (final item in existing) {
      if (item.isNotEmpty && !out.contains(item)) {
        out.add(item);
        if (out.length >= 16) break;
      }
    }
    return out;
  }

  Future<MindMapDocument> save(MindMapDocument doc, {bool force = false}) =>
      _serial(() async {
        doc.validate();
        await fs.ensureDir(directory);
        final relative = path(doc.id);
        final diskHash = await _checkRevision(
          doc.revision,
          relative,
          force: force,
        );
        final nextPriors = _appendPriorRevision(
          doc.priorRevisions,
          diskHash ?? doc.revision,
        );
        final pruned = doc.pruned().copyWith(
          bookPath: normalizeVaultRelative(doc.bookPath),
          updatedAt: DateTime.now().toUtc().toIso8601String(),
          priorRevisions: nextPriors,
        );
        final text = pruned.encode();
        await fs.writeStringAtomic(relative, text);
        _invalidate(doc.id);
        VaultChanges.bump(fs);
        return decodeFile(relative, text);
      });

  Future<void> delete(MindMapDocument doc) => _serial(() async {
    final relative = path(doc.id);
    if (!await fs.exists(relative)) return;
    await _checkRevision(doc.revision, relative);
    await fs.delete(relative);
    _invalidate(doc.id);
    VaultChanges.bump(fs);
  });

  Future<void> relocatePaths(
    String from,
    String to, {
    required bool isBook,
  }) => _serial(() async {
    if (!await fs.exists(directory)) return;
    final cleanFrom = normalizeVaultRelative(from);
    final cleanTo = normalizeVaultRelative(to);
    if (cleanFrom == cleanTo) return;
    final snap = await load(includeTrashed: true);
    var mutated = false;
    for (final doc in snap.maps) {
      var nextBook = doc.bookPath;
      if (isBook) {
        if (doc.bookPath == cleanFrom) {
          nextBook = cleanTo;
        } else if (doc.bookPath.startsWith('$cleanFrom/')) {
          nextBook = '$cleanTo${doc.bookPath.substring(cleanFrom.length)}';
        }
      }
      final nextRoot = doc.root.rebasePaths(
        cleanFrom,
        cleanTo,
        isBook: isBook,
      );
      if (nextBook != doc.bookPath || !identical(nextRoot, doc.root)) {
        final updated = doc.copyWith(bookPath: nextBook, root: nextRoot);
        final text = updated.encode();
        await fs.writeStringAtomic(path(doc.id), text);
        _invalidate(doc.id);
        mutated = true;
      }
    }
    if (mutated) VaultChanges.bump(fs);
  });

  Future<void> markBookTrashed(String bookPath, String trashId) =>
      _serial(() async {
        if (!await fs.exists(directory)) return;
        final cleanBook = normalizeVaultRelative(bookPath);
        final snap = await load(includeTrashed: true);
        var mutated = false;
        for (final doc in snap.maps) {
          if (doc.isTrashed) continue;
          if (doc.bookPath == cleanBook ||
              doc.bookPath.startsWith('$cleanBook/')) {
            final updated = doc.copyWith(trashedByTrashId: trashId);
            await fs.writeStringAtomic(path(doc.id), updated.encode());
            _invalidate(doc.id);
            mutated = true;
          }
        }
        if (mutated) VaultChanges.bump(fs);
      });

  Future<void> restoreBookTrashed({
    required String trashId,
    required String originalBook,
    required String restoredBook,
  }) => _serial(() async {
    if (!await fs.exists(directory)) return;
    final cleanOrig = normalizeVaultRelative(originalBook);
    final cleanDest = normalizeVaultRelative(restoredBook);
    final snap = await load(includeTrashed: true);
    var mutated = false;
    for (final doc in snap.maps) {
      if (doc.trashedByTrashId != trashId) continue;
      var nextBook = doc.bookPath;
      if (doc.bookPath == cleanOrig) {
        nextBook = cleanDest;
      } else if (doc.bookPath.startsWith('$cleanOrig/')) {
        nextBook = '$cleanDest${doc.bookPath.substring(cleanOrig.length)}';
      }
      final nextRoot = doc.root.rebasePaths(
        cleanOrig,
        cleanDest,
        isBook: true,
      );
      final updated = doc.copyWith(
        bookPath: nextBook,
        root: nextRoot,
        clearTrashed: true,
      );
      await fs.writeStringAtomic(path(doc.id), updated.encode());
      _invalidate(doc.id);
      mutated = true;
    }
    if (mutated) VaultChanges.bump(fs);
  });

  Future<void> purgeTrashId(String trashId) => _serial(() async {
    if (!await fs.exists(directory)) return;
    final snap = await load(includeTrashed: true);
    var mutated = false;
    for (final doc in snap.maps) {
      if (doc.trashedByTrashId == trashId) {
        await fs.delete(path(doc.id));
        _invalidate(doc.id);
        mutated = true;
      }
    }
    if (mutated) VaultChanges.bump(fs);
  });

  Future<String?> _checkRevision(
    String? revision,
    String relative, {
    bool force = false,
  }) async {
    final exists = await fs.exists(relative);
    if (!exists && (revision == null || force)) return null;
    if (exists) {
      final text = await fs.readString(relative);
      // Protect future-version or corrupt files from ever being overwritten/deleted.
      decodeFile(relative, text);
      final currentHash = sha256Text(text);
      if (force || (revision != null && currentHash == revision)) {
        return currentHash;
      }
    }
    throw MindMapSaveConflictError();
  }
}
