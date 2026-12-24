import 'dart:convert';
import 'dart:io';

import '../pdf/pdf_file_access.dart';

import 'dart:typed_data';
import 'dart:isolate';

import 'library_tree.dart';
import 'vault_changes.dart';

import '../markdown/html_codec.dart';
import '../markdown/markdown_codec.dart';
import '../mindmap/mindmap_store.dart';
import '../model/visual_identity.dart';
import 'appearance_store.dart';
import '../util/hash.dart';
import '../util/ids.dart';
import 'vault_fs.dart';
import 'note_videos.dart';
import '../l10n/app_text.dart';

enum EntryKind { markdown, text, docx, pdf, image, other }

class EntryInfo {
  const EntryInfo({
    required this.notebook,
    required this.relativePath,
    required this.fileName,
    required this.kind,
    required this.title,
    required this.modified,
    required this.created,
    required this.starred,
    this.id,
    this.preview = '',
    this.coverImage,
    this.appearance = const VisualIdentity(),
  });

  final String notebook;
  final String relativePath;
  final String fileName;
  final EntryKind kind;
  final String title;
  final DateTime modified;
  final DateTime created;
  final bool starred;
  final String? id;
  final String preview;
  final String? coverImage;
  final VisualIdentity appearance;
}

class NotebookInfo {
  const NotebookInfo({
    required this.name,
    required this.count,
    required this.modified,
    this.appearance = const VisualIdentity(),
    this.id = '',
    this.starred = false,
  });

  final String id;
  final bool starred;
  String get title => libraryName(name);
  String get parent => libraryParent(name);
  final String name;
  final int count;
  final DateTime modified;
  final VisualIdentity appearance;
}

class TrashItem {
  const TrashItem({
    required this.id,
    required this.originalPath,
    required this.isDirectory,
    required this.deletedAt,
  });

  final String id;
  final String originalPath;
  final bool isDirectory;
  final DateTime deletedAt;
}

class NoteSnapshot {
  const NoteSnapshot({
    required this.relativePath,
    required this.title,
    this.generatedTitle = false,
    required this.markdown,
    required this.html,
    required this.hash,
    required this.starred,
    required this.protected,
    required this.reasons,
    required this.created,
    required this.id,
  });

  final String relativePath;
  final String title;
  // The library can display a unique filename while the editor still has
  // an empty title. Explicitly naming a note "Untitled" is valid.
  final bool generatedTitle;
  String get editableTitle => generatedTitle ? '' : title;
  final String markdown;
  final String html;
  final String hash;
  final bool starred;
  final bool protected;
  final List<String> reasons;
  final DateTime created;
  final String id;
}

class SaveConflict implements Exception {
  const SaveConflict(this.current);
  final String current;
}

class VaultRepository {
  VaultRepository(this.fs) {
    _seenChange = VaultChanges.read(fs);
    appearances = AppearanceStore(fs, onChanged: _visualChanged);
    tree = LibraryTree(
      fs,
      onChanged: () {
        _diskCacheAllowed = false;
        _bumpLocalMutation();
      },
    );
  }
  static const String localDeletionsPath = '.recording/cache/local_deletions.json';
  static final _moves = Expando<Future<void>>();
  static final _hasDeletionsCache = Expando<bool>();
  bool get hasPendingMoves => _moves[fs] != null;
  Future<void> settleMoves() => _moves[fs] ?? Future<void>.value();

  static Future<({Map<String, int> files, Map<String, int> dirs})>
      readLocalDeletions(VaultFs fs) async {
    try {
      if (_hasDeletionsCache[fs] == false) {
        return (files: <String, int>{}, dirs: <String, int>{});
      }
      if (!await fs.exists(localDeletionsPath)) {
        _hasDeletionsCache[fs] = false;
        return (files: <String, int>{}, dirs: <String, int>{});
      }
      _hasDeletionsCache[fs] = true;
      final decoded = jsonDecode(await fs.readString(localDeletionsPath));
      if (decoded is! Map) {
        return (files: <String, int>{}, dirs: <String, int>{});
      }
      final files = <String, int>{};
      final rawFiles = decoded['files'];
      if (rawFiles is Map) {
        for (final e in rawFiles.entries) {
          if (e.key is String && e.value is num) {
            files[e.key as String] = (e.value as num).toInt();
          }
        }
      }
      final dirs = <String, int>{};
      final rawDirs = decoded['dirs'];
      if (rawDirs is Map) {
        for (final e in rawDirs.entries) {
          if (e.key is String && e.value is num) {
            dirs[e.key as String] = (e.value as num).toInt();
          }
        }
      }
      return (files: files, dirs: dirs);
    } catch (_) {
      return (files: <String, int>{}, dirs: <String, int>{});
    }
  }

  static Future<void> writeLocalDeletions(
    VaultFs fs, {
    required Map<String, int> files,
    required Map<String, int> dirs,
  }) async {
    try {
      if (files.isEmpty && dirs.isEmpty) {
        _hasDeletionsCache[fs] = false;
        if (await fs.exists(localDeletionsPath)) {
          await fs.delete(localDeletionsPath);
        }
        return;
      }
      await fs.ensureDir('.recording/cache');
      await fs.writeStringAtomic(
        localDeletionsPath,
        jsonEncode({'version': 1, 'files': files, 'dirs': dirs}),
      );
      _hasDeletionsCache[fs] = true;
    } catch (_) {}
  }

  static Future<void> recordLocalDeletion(
    VaultFs fs,
    String relative, {
    required bool isDirectory,
    Iterable<String> nestedFiles = const <String>[],
  }) async {
    final clean = normalizeVaultRelative(relative);
    if (clean.isEmpty) return;
    _hasDeletionsCache[fs] = null;
    final current = await readLocalDeletions(fs);
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    if (isDirectory) {
      current.dirs[clean] = nowMs;
      for (final f in nestedFiles) {
        final nf = normalizeVaultRelative(f);
        if (nf.isNotEmpty) current.files[nf] = nowMs;
      }
    } else {
      current.files[clean] = nowMs;
    }
    await writeLocalDeletions(fs, files: current.files, dirs: current.dirs);
  }

  static Future<void> clearLocalDeletion(
    VaultFs fs,
    String relative, {
    bool isDirectory = false,
  }) async {
    if (_hasDeletionsCache[fs] == false) return;
    final clean = normalizeVaultRelative(relative);
    if (clean.isEmpty) return;
    final current = await readLocalDeletions(fs);
    if (current.files.isEmpty && current.dirs.isEmpty) return;
    var changed = false;
    if (isDirectory) {
      if (current.dirs.remove(clean) != null) changed = true;
      final prefix = '$clean/';
      final rmDirs = current.dirs.keys.where((k) => k.startsWith(prefix)).toList();
      for (final k in rmDirs) {
        current.dirs.remove(k);
        changed = true;
      }
      final rmFiles = current.files.keys.where((k) => k.startsWith(prefix)).toList();
      for (final k in rmFiles) {
        current.files.remove(k);
        changed = true;
      }
    } else {
      if (current.files.remove(clean) != null) changed = true;
    }
    var parent = libraryParent(clean);
    while (parent.isNotEmpty) {
      if (current.dirs.remove(parent) != null) changed = true;
      parent = libraryParent(parent);
    }
    if (changed) {
      await writeLocalDeletions(fs, files: current.files, dirs: current.dirs);
    }
  }

  static bool _isExternalTreeChangeError(Object error) =>
      error is StateError &&
      error.message.contains('Books were changed externally');

  Future<void> _ensureTreeFresh() async {
    if (_reloadTree || _seenChange != VaultChanges.read(fs)) {
      await tree.load();
      _reloadTree = false;
      _seenChange = VaultChanges.read(fs);
    }
  }

  Future<T> _mutateTreeSafe<T>(T Function() apply) async {
    await _ensureTreeFresh();
    for (var attempt = 0; attempt < 3; attempt++) {
      final result = apply();
      try {
        await tree.save();
        return result;
      } catch (error) {
        if (_isExternalTreeChangeError(error) && attempt < 2) {
          await tree.load();
          _reloadTree = false;
          _seenChange = VaultChanges.read(fs);
          continue;
        }
        try {
          await tree.load();
        } catch (_) {
          tree.dirty = false;
        }
        rethrow;
      }
    }
    throw StateError("Books were changed externally. Reload and retry.");
  }

  Future<void> _collectDescendantFiles(
    String dir,
    List<String> out, {
    int depth = 0,
  }) async {
    if (depth > 20) return;
    try {
      for (final node in await fs.list(dir)) {
        if (node.name.startsWith('.')) continue;
        final child = libraryJoin(dir, node.name);
        if (node.isDirectory) {
          await _collectDescendantFiles(child, out, depth: depth + 1);
        } else {
          out.add(child);
        }
      }
    } catch (_) {}
  }
  final VaultFs fs;
  late final AppearanceStore appearances;
  late final LibraryTree tree;
  Future<void>? _initializing, _scanning;
  bool _indexed = false;
  late int _seenChange;
  bool _reloadTree = false;
  bool _diskCacheAllowed = true;
  bool loadedFromDisk = false;
  final _books = <String, NotebookInfo>{};
  final _entries = <String, List<EntryInfo>>{};
  final _dirtyFolders = <String>{};
  final _dirtyContents = <String>{};
  final _dirtyEntries = <String>{};
  int _mutation = 0;

  void _bumpLocalMutation() {
    final hadPendingExternal = _seenChange != VaultChanges.read(fs);
    VaultChanges.bump(fs);
    if (!hadPendingExternal) {
      _seenChange = VaultChanges.read(fs);
    }
  }

  void invalidateEntry(String path) {
    _mutation++;
    _diskCacheAllowed = false;
    _dirtyFolders.add(libraryParent(path));
    _dirtyEntries.add(path);
    final old = _searchText.remove(path);
    if (old != null) _searchBytes -= old.length * 2;
    _bumpLocalMutation();
  }

  void _visualChanged(String p) {
    _mutation++;
    _diskCacheAllowed = false;
    _dirtyFolders.add(p);
    _bumpLocalMutation();
  }

  final _searchText = <String, String>{};
  int _searchBytes = 0;
  String _cacheSearch(String path, String text) {
    final lower = text.toLowerCase();
    final old = _searchText.remove(path);
    if (old != null) _searchBytes -= old.length * 2;
    if (lower.length > 512 * 1024) return lower;
    while (_searchBytes + lower.length * 2 > 16 * 1024 * 1024 &&
        _searchText.isNotEmpty) {
      final key = _searchText.keys.first;
      _searchBytes -= _searchText.remove(key)!.length * 2;
    }
    _searchText[path] = lower;
    _searchBytes += lower.length * 2;
    return lower;
  }

  void invalidate([String? path]) {
    _mutation++;
    _diskCacheAllowed = false;
    final keys = _searchText.keys
        .where((p) => path == null || libraryParent(p) == path)
        .toList();
    for (final key in keys) {
      _searchBytes -= _searchText.remove(key)!.length * 2;
    }
    if (path == null) {
      _reloadTree = true;
      _indexed = false;
      loadedFromDisk = false;
      _entries.clear();
      return;
    }
    _dirtyFolders.add(path);
    _dirtyContents.add(path);
  }

  Future<void> init() {
    final current = _initializing;
    if (current != null) return current;
    final task = _init();
    _initializing = task;
    task.catchError((Object _) {
      if (identical(_initializing, task)) _initializing = null;
    });
    return task;
  }
  Future<void> _init() async {
    await _moves[fs];
    await fs.ensureDir('.recording');
    await fs.ensureDir('.recording/trash');
    await fs.ensureDir('.recording/chats');
    await fs.ensureDir('.recording/originals');
    await fs.recoverInterruptedWrites();
    await tree.load();
    await _recoverMove();
  }

  Future<void> ensureIndex({
    bool verify = false,
    bool allowDisk = false,
  }) async {
    if (loadedFromDisk &&
        _initializing == null &&
        _indexed &&
        !verify &&
        _dirtyFolders.isEmpty &&
        !_reloadTree &&
        _seenChange == VaultChanges.read(fs)) {
      return;
    }
    // Cold-start fast path: load cached home entries immediately before running
    // directory setup and recovery scans so mobile SAF home screens open fast.
    if (_initializing == null &&
        !_indexed &&
        !verify &&
        allowDisk &&
        _diskCacheAllowed) {
      _diskCacheAllowed = false;
      try {
        if (!await fs.exists(LibraryTree.journal)) {
          await tree.load();
          if (await _loadIndex()) {
            _seenChange = VaultChanges.read(fs);
            _reloadTree = false;
            return;
          }
        }
      } catch (_) {
        // Fall through to full initialization and directory scan.
      }
    }
    await init();
    if (_seenChange != VaultChanges.read(fs)) {
      _seenChange = VaultChanges.read(fs);
      invalidate();
    }
    if (_reloadTree || verify) {
      await tree.load();
      _reloadTree = false;
    }
    if (_indexed && !verify && _dirtyFolders.isEmpty) return;
    if (_scanning != null) {
      await _scanning;
      return ensureIndex(verify: verify, allowDisk: allowDisk);
    }
    if (!_indexed && !verify && allowDisk && _diskCacheAllowed) {
      _diskCacheAllowed = false;
      if (await _loadIndex()) return;
    }
    if (_indexed && !verify && _dirtyFolders.isEmpty) return;
    final task = _scan(verify: verify);
    _scanning = task;
    try {
      await task;
    } finally {
      _scanning = null;
    }
    if (!_indexed) await ensureIndex();
  }

  static bool _isValidTimestamp(DateTime dt) =>
      dt.millisecondsSinceEpoch > 86400000 && dt.year > 1970;

  static DateTime _ensureValidTime(DateTime candidate, [DateTime? fallback]) {
    if (_isValidTimestamp(candidate)) return candidate;
    if (fallback != null && _isValidTimestamp(fallback)) return fallback;
    return DateTime.now();
  }

  Future<void> _scan({required bool verify}) async {
    final mutation = _mutation;
    final stars = await _meta();
    final full = verify || !_indexed;
    final queue = full ? <String>[''] : _dirtyFolders.toList();
    final seen = <String>{};
    final dirModified = <String, DateTime>{};
    for (var i = 0; i < queue.length; i++) {
      final parent = queue[i];
      seen.add(parent);
      final nodes = await fs.list(parent);
      AppearanceIndex? visual;
      try {
        visual = await appearances.read(parent);
      } catch (_) {
        /* preserve readable records */
      }
      final previous = {
        for (final e in _entries[parent] ?? <EntryInfo>[]) e.fileName: e,
      };
      final fileSlots = <({
        int slotIdx,
        String path,
        String name,
        EntryKind kind,
        DateTime safeModified,
        VisualIdentity identity,
        EntryInfo? cached,
      })>[];
      for (final node in nodes) {
        if (node.name.startsWith('.') ||
            node.name == 'assets' ||
            node.name.startsWith(r'~$') ||
            node.name.endsWith('.tmp') ||
            node.name.endsWith('.bak')) {
          continue;
        }
        final path = libraryJoin(parent, node.name);
        if (node.isDirectory) {
          dirModified[path] = node.modified;
          if (full) queue.add(path);
          continue;
        }
        final kind = kindOf(node.name);
        if (kind == EntryKind.other) continue;
        final old = previous[node.name];
        final identity =
            visual?.entry(node.name) ?? const VisualIdentity(unavailable: true);
        final safeNodeModified = _ensureValidTime(node.modified);
        final cached =
            old != null &&
                old.modified == safeNodeModified &&
                !_dirtyContents.contains(parent) &&
                !_dirtyEntries.contains(path)
            ? EntryInfo(
                notebook: parent,
                relativePath: path,
                fileName: node.name,
                kind: kind,
                title: old.title,
                modified: _ensureValidTime(old.modified, safeNodeModified),
                created: _ensureValidTime(old.created, safeNodeModified),
                starred: old.starred,
                id: old.id,
                preview: old.preview,
                coverImage: old.coverImage,
                appearance: identity,
              )
            : null;
        fileSlots.add((
          slotIdx: fileSlots.length,
          path: path,
          name: node.name,
          kind: kind,
          safeModified: safeNodeModified,
          identity: identity,
          cached: cached,
        ));
      }

      final resolved = List<EntryInfo?>.filled(fileSlots.length, null);
      final toDescribe = <({
        int slotIdx,
        String path,
        String name,
        EntryKind kind,
        DateTime safeModified,
        VisualIdentity identity,
      })>[];
      for (final slot in fileSlots) {
        if (slot.cached != null) {
          resolved[slot.slotIdx] = slot.cached;
        } else {
          toDescribe.add((
            slotIdx: slot.slotIdx,
            path: slot.path,
            name: slot.name,
            kind: slot.kind,
            safeModified: slot.safeModified,
            identity: slot.identity,
          ));
        }
      }
      for (var offset = 0; offset < toDescribe.length; offset += 8) {
        final batch = toDescribe.skip(offset).take(8);
        await Future.wait(
          batch.map((job) async {
            resolved[job.slotIdx] = await _describe(
              parent,
              job.path,
              job.name,
              job.kind,
              job.safeModified,
              stars,
              job.identity,
            );
          }),
        );
      }

      final items = <EntryInfo>[];
      for (final entry in resolved) {
        if (entry == null) continue;
        tree.id(entry.relativePath, preferred: entry.id);
        items.add(entry);
      }
      _entries[parent] = items;
      if (parent.isNotEmpty) {
        final id = tree.id(parent);
        final savedMs = tree.bookTimestampOf(id);
        DateTime bookModified;
        if (items.isNotEmpty) {
          final latestItem = items
              .map((e) => e.modified)
              .reduce((a, b) => a.isAfter(b) ? a : b);
          bookModified =
              savedMs != null && savedMs > latestItem.millisecondsSinceEpoch
              ? DateTime.fromMillisecondsSinceEpoch(savedMs)
              : latestItem;
          if (savedMs == null ||
              bookModified.millisecondsSinceEpoch > savedMs) {
            tree.setBookTimestamp(id, bookModified.millisecondsSinceEpoch);
          }
        } else if (savedMs != null) {
          bookModified = DateTime.fromMillisecondsSinceEpoch(savedMs);
        } else {
          final existingBook = _books[parent];
          bookModified = _ensureValidTime(
            existingBook?.modified ??
                dirModified[parent] ??
                DateTime.fromMillisecondsSinceEpoch(0),
          );
          tree.setBookTimestamp(id, bookModified.millisecondsSinceEpoch);
        }
        _books[parent] = NotebookInfo(
          name: parent,
          id: id,
          count: items.length,
          modified: bookModified,
          appearance: visual?.book ?? const VisualIdentity(unavailable: true),
          starred: tree.bookStars.contains(id),
        );
      }
    }
    if (full) {
      _entries.removeWhere((p, _) => !seen.contains(p));
      _books.removeWhere((p, _) => !seen.contains(p));
    }
    // A save/restore may invalidate metadata while this scan awaits filesystem I/O.
    // Never clear those changes or publish a partial snapshot as authoritative.
    if (_mutation != mutation) {
      _indexed = false;
      return;
    }
    _dirtyFolders.clear();
    _dirtyContents.clear();
    _dirtyEntries.clear();
    _indexed = true;
    try {
      await tree.save();
    } catch (error) {
      if (_isExternalTreeChangeError(error)) {
        await tree.load();
        _reloadTree = false;
        _indexed = false;
      } else {
        rethrow;
      }
    }
    await _saveIndex();
    if (_mutation != mutation) _indexed = false;
  }

  /// True when the in-memory index matches the latest vault mutation token and
  /// can serve navigation switches synchronously without filesystem I/O.
  bool get isIndexWarm =>
      _indexed &&
      _dirtyFolders.isEmpty &&
      !_reloadTree &&
      _seenChange == VaultChanges.read(fs);

  List<NotebookInfo> peekNotebooks({String parent = ''}) => tree.sort(
    parent,
    _books.values.where((b) => b.parent == parent).toList(),
    (b) => b.id,
  );

  List<NotebookInfo> peekAllNotebooks() => _books.values.toList();

  List<EntryInfo> peekEntriesIn(String notebook) =>
      List.of(_entries[notebook] ?? const []);

  List<EntryInfo> peekRecentEntries() {
    final values = indexedEntries.toList()
      ..sort((a, b) => b.modified.compareTo(a.modified));
    return values;
  }

  Future<List<NotebookInfo>> notebooks({String parent = ''}) async {
    await ensureIndex();
    return tree.sort(
      parent,
      _books.values.where((b) => b.parent == parent).toList(),
      (b) => b.id,
    );
  }

  Future<List<NotebookInfo>> allNotebooks() async {
    await ensureIndex();
    return _books.values.toList();
  }

  List<String> orderOf(String parent, List<String> paths) =>
      tree.sort(parent, paths, (p) => tree.id(p));
  Future<void> reorder(String parent, List<String> paths) async {
    await ensureIndex();
    if (paths.any(
      (p) =>
          libraryParent(p) != parent ||
          (!_books.containsKey(p) &&
              !(_entries[parent] ?? []).any((e) => e.relativePath == p)),
    )) {
      throw StateError("Only items at the current level can be reordered");
    }
    await _mutateTreeSafe(() {
      tree.arrange(parent, paths.map((p) => tree.id(p)).toList());
    });
  }

  Future<List<EntryInfo>> entriesIn(String notebook) async {
    await ensureIndex();
    return List.of(_entries[notebook] ?? const []);
  }

  /// Read the current index synchronously without a rescan or a sorted copy.
  Iterable<EntryInfo> get indexedEntries => _entries.values.expand((v) => v);

  Future<List<EntryInfo>> recent() async {
    await ensureIndex();
    final values = indexedEntries.toList()
      ..sort((a, b) => b.modified.compareTo(a.modified));
    return values;
  }

  Future<NotebookInfo> createNotebook(String name, {String parent = ''}) async {
    await init();
    parent = normalizeVaultRelative(parent);
    if (parent.isNotEmpty && !await fs.exists(parent)) {
      throw StateError("Destination Book does not exist");
    }
    final clean = sanitizeFileName(name);
    if (clean.startsWith('.') || clean == 'assets') {
      throw StateError("This name cannot be used");
    }
    final path = libraryJoin(parent, clean);
    if (await fs.exists(path)) throw StateError("Book already exists");
    await fs.ensureDir(path);
    await clearLocalDeletion(fs, path, isDirectory: true);
    final now = DateTime.now();
    final id = await _mutateTreeSafe(() {
      if ((tree.raw['nodes'] as Map).containsKey(path)) {
        tree.forget(path);
        _books.removeWhere((p, _) => p == path || p.startsWith('$path/'));
        _entries.removeWhere((p, _) => p == path || p.startsWith('$path/'));
      }
      final bookId = tree.id(path);
      tree.setBookTimestamp(bookId, now.millisecondsSinceEpoch);
      return bookId;
    });
    final book = NotebookInfo(
      name: path,
      id: id,
      count: 0,
      modified: now,
    );
    _books[path] = book;
    _entries[path] = [];
    _visualChanged(parent);
    _visualChanged(path);
    return book;
  }

  Future<void> renameNotebook(String name, String next) async {
    final clean = sanitizeFileName(next);
    if (clean.startsWith('.') || clean == 'assets') {
      throw StateError("This name cannot be used");
    }
    final dest = libraryJoin(libraryParent(name), clean);
    if (dest == name) return;
    await _relocate(name, dest, isBook: true);
  }

  Future<EntryInfo> renameEntry(String relativePath, String nextTitle) async {
    await init();
    await ensureIndex();
    relativePath = normalizeVaultRelative(relativePath);
    final cleanTitle = nextTitle.trim();
    if (cleanTitle.isEmpty) {
      throw StateError("Title cannot be empty");
    }
    final cleanBase = sanitizeFileName(cleanTitle);
    if (cleanBase.startsWith('.') || cleanBase == 'assets') {
      throw StateError("This name cannot be used");
    }
    final notebook = libraryParent(relativePath);
    final currentName = libraryName(relativePath);
    final dot = currentName.lastIndexOf('.');
    final ext = dot > 0 ? currentName.substring(dot) : '';
    final kind = kindOf(relativePath);
    final now = DateTime.now();

    if (kind == EntryKind.markdown) {
      final current = await fs.readString(relativePath);
      final existing = parseNoteSource(current);
      if (!existing.protected) {
        final id = existing.fields['id']?.isNotEmpty == true
            ? existing.fields['id']!
            : tree.id(relativePath);
        final created = existing.fields['created']?.isNotEmpty == true
            ? existing.fields['created']!
            : now.toIso8601String();
        final source = writeNoteSource(
          fields: {
            ...existing.fields,
            'id': id,
            'title': cleanTitle,
            'created': created,
            'updated': now.toIso8601String(),
          },
          blocks: existing.body.blocks,
        );
        await fs.writeStringAtomic(relativePath, source);
      }
    }

    final fileName = await _unique(
      notebook,
      cleanBase,
      ext,
      keep: relativePath,
    );
    final nextPath = libraryJoin(notebook, fileName);
    if (nextPath != relativePath) {
      await _relocate(relativePath, nextPath, isBook: false);
      await clearLocalDeletion(fs, nextPath);
    }
    await _mutateTreeSafe(() {});
    invalidateEntry(nextPath);
    await ensureIndex();
    final updatedList = await entriesIn(notebook);
    return updatedList.firstWhere((e) => e.relativePath == nextPath);
  }

  Future<String> moveNotebook(String from, String parent) async {
    final dest = libraryJoin(parent, libraryName(from));
    if (dest == from) return from;
    await _relocate(from, dest, isBook: true);
    return dest;
  }

  Future<void> toggleBookStar(String path) async {
    await ensureIndex();
    await _mutateTreeSafe(() {
      tree.toggleBook(path);
    });
    final b = _books[path];
    if (b != null) {
      _books[path] = NotebookInfo(
        name: b.name,
        id: b.id,
        count: b.count,
        modified: b.modified,
        appearance: b.appearance,
        starred: !b.starred,
      );
    }
    await _saveIndex();
  }

  Future<EntryInfo> createNote(String notebook, {String title = ''}) async {
    await init();
    notebook = normalizeVaultRelative(notebook);
    if (notebook.isNotEmpty && !await fs.exists(notebook)) {
      throw StateError("Destination Book does not exist");
    }
    final id = newId(), now = DateTime.now();
    final stamp = now.toIso8601String(), safeTitle = title.trim();
    final file = await _unique(
      notebook,
      sanitizeFileName(safeTitle.isEmpty ? AppText.untitled : safeTitle),
      '.md',
    );
    final relative = libraryJoin(notebook, file);
    await fs.writeStringAtomic(
      relative,
      writeNoteSource(
        fields: {
          'id': id,
          'title': safeTitle,
          'created': stamp,
          'updated': stamp,
          'starred': 'false',
        },
        blocks: const [],
      ),
    );
    await clearLocalDeletion(fs, relative);
    try {
      await _mutateTreeSafe(() {
        tree.forget(relative);
        tree.id(relative, preferred: id);
      });
    } catch (_) {
      try {
        if (await fs.exists(relative)) await fs.delete(relative);
      } catch (_) {}
      rethrow;
    }
    invalidateEntry(relative);
    return EntryInfo(
      notebook: notebook,
      relativePath: relative,
      fileName: file,
      kind: EntryKind.markdown,
      title: safeTitle.isEmpty ? AppText.untitled : safeTitle,
      modified: now,
      created: now,
      starred: false,
      id: id,
    );
  }

  Future<NoteSnapshot> readNote(String relative) async {
    final raw = await fs.readString(relative);
    if (raw.length > 65536) {
      return Isolate.run(() => _noteSnapshot(relative, raw));
    }
    return _noteSnapshot(relative, raw);
  }

  Future<NoteSnapshot> saveNote({
    required String relativePath,
    required String expectedHash,
    required String title,
    required String html,
    required bool starred,
    bool force = false,
  }) async {
    await init();
    final current = await fs.readString(relativePath);
    final peekedId = _peekFrontMatterId(current);
    final fallbackId = peekedId.isNotEmpty ? peekedId : tree.id(relativePath);
    final now = DateTime.now().toIso8601String();
    final heavyPayload = current.length + html.length > 16384;
    final prepared = heavyPayload
        ? await Isolate.run(
            () => _prepareSavedNote(
              relativePath: relativePath,
              current: current,
              expectedHash: expectedHash,
              title: title,
              html: html,
              starred: starred,
              force: force,
              fallbackId: fallbackId,
              nowIso: now,
            ),
          )
        : _prepareSavedNote(
            relativePath: relativePath,
            current: current,
            expectedHash: expectedHash,
            title: title,
            html: html,
            starred: starred,
            force: force,
            fallbackId: fallbackId,
            nowIso: now,
          );
    if (prepared.conflict) {
      throw SaveConflict(current);
    }
    if (prepared.protected) {
      throw StateError(
        "This Note contains content that cannot be safely rewritten",
      );
    }
    final notebook = libraryParent(relativePath);
    final fileName = await _unique(
      notebook,
      sanitizeFileName(title.trim().isEmpty ? AppText.untitled : title.trim()),
      '.md',
      keep: relativePath,
    );
    final nextPath = libraryJoin(notebook, fileName);
    await fs.writeStringAtomic(relativePath, prepared.source);
    await clearLocalDeletion(fs, relativePath);
    if (nextPath != relativePath) {
      await _relocate(relativePath, nextPath, isBook: false);
      await clearLocalDeletion(fs, nextPath);
    }
    await _mutateTreeSafe(() {});
    invalidateEntry(nextPath);
    final snap = prepared.snapshot!;
    if (nextPath == relativePath) return snap;
    return NoteSnapshot(
      relativePath: nextPath,
      title: title.trim().isEmpty ? _fileTitle(nextPath) : snap.title,
      generatedTitle: snap.generatedTitle,
      markdown: snap.markdown,
      html: snap.html,
      hash: snap.hash,
      starred: snap.starred,
      protected: snap.protected,
      reasons: snap.reasons,
      created: snap.created,
      id: snap.id,
    );
  }

  Future<void> saveRawText(
    String relative,
    String text, {
    required String expectedHash,
    bool force = false,
  }) async {
    final current = await fs.readString(relative);
    if (!force && sha256Text(current) != expectedHash) {
      throw SaveConflict(current);
    }
    await fs.writeStringAtomic(
      relative,
      text.endsWith('\n') ? text : '$text\n',
    );
    invalidateEntry(relative);
  }

  Future<void> trashEntry(String relative) =>
      _trash(relative, isDirectory: false);

  Future<void> trashNotebook(String name) => _trash(name, isDirectory: true);

  Future<List<TrashItem>> trash() async {
    final nodes = await fs.list('.recording/trash');
    final items = <TrashItem>[];
    for (final node in nodes.where((n) => n.isDirectory)) {
      try {
        final manifestPath = '.recording/trash/${node.name}/manifest.json';
        if (!await fs.exists(manifestPath)) continue;
        final decoded = jsonDecode(await fs.readString(manifestPath));
        if (decoded is! Map) continue;
        items.add(
          TrashItem(
            id: node.name,
            originalPath: decoded['original'] as String? ?? '',
            isDirectory: decoded['directory'] == true,
            deletedAt:
                DateTime.tryParse(decoded['deletedAt'] as String? ?? '') ??
                node.modified,
          ),
        );
      } catch (_) {
        // Ignore corrupted individual trash entry so the rest of Trash remains usable.
      }
    }
    items.sort((a, b) => b.deletedAt.compareTo(a.deletedAt));
    return items;
  }

  Future<void> restoreTrash(String id) async {
    await ensureIndex();
    final manifestPath = '.recording/trash/$id/manifest.json';
    final json =
        jsonDecode(await fs.readString(manifestPath)) as Map<String, dynamic>;
    final original = json['original'] as String;
    final savedTree = json['hierarchy'] is Map
        ? LibraryTree.decode(jsonEncode(json['hierarchy']))
        : null;
    final directory = json['directory'] == true;
    final payload = '.recording/trash/$id/payload';
    final nodes = await fs.list(payload);
    if (nodes.isEmpty) throw StateError("Trash entry is empty");
    final source = '$payload/${nodes.first.name}';
    var dest = original;
    if (await fs.exists(dest)) {
      final parent = original.contains('/')
          ? original.substring(0, original.lastIndexOf('/'))
          : '';
      final name = original.split('/').last;
      final dot = !directory ? name.lastIndexOf('.') : -1;
      final base = dot > 0 ? name.substring(0, dot) : name;
      final ext = dot > 0 ? name.substring(dot) : '';
      final file = await _unique(parent, "$base-Restored", ext);
      dest = parent.isEmpty ? file : '$parent/$file';
    }
    final destParent = libraryParent(dest);
    if (destParent.isNotEmpty) {
      await fs.ensureDir(destParent);
    }
    await _moveTrashPayload(source, dest, directory);
    try {
      if (!directory && json['appearance'] is Map) {
        final identity = VisualIdentity.fromJson(json['appearance']);
        final coverPath = '.recording/trash/$id/cover.png';
        final data = await fs.exists(coverPath)
            ? Uint8List.fromList(await fs.readBytes(coverPath))
            : null;
        await appearances.saveEntry(
          dest,
          VisualChoice(identity, pngBytes: data),
        );
      }
    } catch (_) {
      await fs.move(dest, source);
      rethrow;
    }
    if (savedTree != null) {
      final existingRestoredPaths = <String, String>{};
      for (final e in (savedTree['nodes'] as Map).entries) {
        final path = '$dest${(e.key as String).substring(original.length)}';
        if (await fs.exists(path)) {
          existingRestoredPaths[path] = e.value as String;
        }
      }
      await _mutateTreeSafe(() {
        final remap = <String, String>{};
        for (final e in existingRestoredPaths.entries) {
          remap[e.value] = tree.id(e.key, preferred: e.value);
        }
        final order = tree.order;
        for (final e in (savedTree['order'] as Map).entries) {
          final path = '$dest${(e.key as String).substring(original.length)}';
          order[path] = (e.value as List)
              .where(remap.containsKey)
              .map((v) => remap[v]!)
              .toList();
        }
        final stars = tree.bookStars;
        stars.addAll(
          (savedTree['bookStars'] as List)
              .where(remap.containsKey)
              .map((v) => remap[v]!),
        );
        tree.raw = {...tree.raw, 'order': order, 'bookStars': stars.toList()};
        tree.dirty = true;
      });
    }
    await clearLocalDeletion(fs, dest, isDirectory: directory);
    if (json['starredPaths'] is List) {
      final stars = await _meta();
      for (final old in (json['starredPaths'] as List).cast<String>()) {
        if (old != original && !old.startsWith('$original/')) {
          throw const FormatException("Unsafe favorite path in Trash");
        }
        final next = '$dest${old.substring(original.length)}';
        if (await fs.exists(next)) stars.add(next);
      }
      await _writeMeta(stars);
    }
    if (directory) {
      await MindMapStore(fs).restoreBookTrashed(
        trashId: id,
        originalBook: original,
        restoredBook: dest,
      );
    }
    await fs.delete('.recording/trash/$id');
    invalidate();
    _bumpLocalMutation();
  }

  Future<void> deleteTrash(String id) async {
    await MindMapStore(fs).purgeTrashId(id);
    await fs.delete('.recording/trash/$id');
  }

  Future<String> importPdfFile({
    required String notebook,
    required String fileName,
    required File source,
  }) async {
    final dot = fileName.lastIndexOf('.');
    final base = sanitizeFileName(
      dot > 0 ? fileName.substring(0, dot) : fileName,
    );
    final name = await _unique(notebook, base, '.pdf');
    final relative = libraryJoin(notebook, name);
    final staged = libraryJoin(
      notebook,
      '.recording-import-${newId()}.pending',
    );
    try {
      await fs.ensureDir(notebook);
      await copyPdfToVault(fs, staged, source);
      await fs.move(staged, relative);
      await clearLocalDeletion(fs, relative);
      invalidateEntry(relative);
      return relative;
    } finally {
      if (await fs.exists(staged)) await fs.delete(staged);
    }
  }

  Future<String> importBytes({
    required String notebook,
    required String fileName,
    required List<int> bytes,
  }) async {
    final dot = fileName.lastIndexOf('.');
    final ext = dot >= 0 ? fileName.substring(dot) : '';
    final base = sanitizeFileName(
      dot > 0 ? fileName.substring(0, dot) : fileName,
    );
    final name = await _unique(notebook, base, ext.isEmpty ? '' : ext);
    final relative = libraryJoin(notebook, name);
    if (ext.toLowerCase() == '.md' || ext.toLowerCase() == '.markdown') {
      final text = utf8.decode(bytes, allowMalformed: true);
      final parsed = parseNoteSource(text);
      if (parsed.fields['id']?.isNotEmpty == true) {
        await fs.writeBytesAtomic(relative, bytes);
      } else {
        final now = DateTime.now().toIso8601String();
        final source = writeNoteSource(
          fields: {
            'id': newId(),
            'title': base,
            'created': now,
            'updated': now,
            'starred': 'false',
          },
          blocks: parsed.protected ? const [] : parsed.body.blocks,
        );
        if (parsed.protected) {
          await fs.writeBytesAtomic(relative, bytes);
        } else {
          await fs.writeStringAtomic(relative, source);
        }
      }
    } else {
      await fs.writeBytesAtomic(relative, bytes);
    }
    await clearLocalDeletion(fs, relative);
    invalidateEntry(relative);
    return relative;
  }

  Future<String> moveEntry(String relative, String notebook) async {
    final fromBook = libraryParent(relative);
    if (fromBook == notebook) return relative;
    final name = libraryName(relative),
        dot = libraryName(relative).lastIndexOf('.');
    final file = await _unique(
      notebook,
      dot > 0 ? name.substring(0, dot) : name,
      dot > 0 ? name.substring(dot) : '',
    );
    final dest = libraryJoin(notebook, file);
    await _relocate(relative, dest, isBook: false);
    return dest;
  }

  Future<void> _relocate(String from, String to, {required bool isBook}) async {
    await init();
    final before = _moves[fs] ?? Future<void>.value();
    final next = before.then((_) => _relocateImpl(from, to, isBook: isBook));
    _moves[fs] = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    await next;
  }

  Future<void> _relocateImpl(
    String from,
    String to, {
    required bool isBook,
  }) async {
    await _scanning;
    await ensureIndex();
    from = normalizeVaultRelative(from);
    to = normalizeVaultRelative(to);
    if (from.isEmpty || to.isEmpty || from == to || to.startsWith('$from/')) {
      throw StateError("Cannot move a Book into itself or a descendant");
    }
    final parent = libraryParent(to);
    if (parent.isNotEmpty && !_books.containsKey(parent)) {
      throw StateError("Destination Book does not exist");
    }
    if (await fs.exists(to)) {
      throw StateError(
        "Destination contains an item with this name. Rename it first.",
      );
    }
    if (await fs.exists(LibraryTree.journal)) {
      throw StateError("A move needs recovery. Reopen the vault.");
    }
    // Check metadata compatibility/concurrent edits before touching the source.
    await _mutateTreeSafe(() {
      tree.id(from);
    });
    String? newRaw;
    if (!isBook) {
      final sourceBook = libraryParent(from);
      final visual = await appearances.entry(from);
      if (visual.unavailable) {
        throw const FormatException("Invalid icon settings. Nothing moved.");
      }
      await appearances.read(parent);
      if (visual.cover != null) {
        await appearances.coverBytes(sourceBook, visual.cover!);
      }
      if (kindOf(from) == EntryKind.markdown && sourceBook != parent) {
        final raw = await fs.readString(from);
        var changed = raw;
        for (final m in RegExp(r'\]\((assets/[^)]+)\)').allMatches(raw)) {
          final rel = m.group(1)!;
          normalizeVaultRelative(rel);
          final source = libraryJoin(sourceBook, rel);
          if (!await fs.exists(source)) {
            throw StateError("Attachment missing. Move stopped: $rel");
          }
          final data = await fs.readBytes(source);
          var targetRel = rel;
          var target = libraryJoin(parent, rel);
          if (await fs.exists(target) &&
              sha256Bytes(await fs.readBytes(target)) != sha256Bytes(data)) {
            targetRel = 'assets/moved/${sha256Bytes(data)}/${libraryName(rel)}';
            target = libraryJoin(parent, targetRel);
          }
          if (!await fs.exists(target)) await fs.writeBytesAtomic(target, data);
          if (sha256Bytes(await fs.readBytes(target)) != sha256Bytes(data)) {
            throw StateError(
              "Attachment checksum failed. Original is retained.",
            );
          }
          if (targetRel != rel) {
            changed = changed.replaceAll(']($rel)', ']($targetRel)');
          }
        }
        if (changed != raw) newRaw = changed;
      }
    }
    final before = jsonDecode(jsonEncode(tree.raw)) as Map<String, dynamic>;
    tree.relocate(from, to);
    final next = jsonDecode(jsonEncode(tree.raw));
    tree.raw = before;
    tree.dirty = false;
    final stars = (await _meta())
        .map(
          (p) => p == from || p.startsWith('$from/')
              ? '$to${p.substring(from.length)}'
              : p,
        )
        .toList();
    // SAF providers move under the current name before allowing a rename.
    // A unique sibling name avoids a collision with the old name at destination.
    // Both intermediate paths are journaled so termination at any step is safe.
    final staging = <String>[];
    if (libraryParent(from) != parent && libraryName(from) != libraryName(to)) {
      String name;
      do {
        name = '.recording-move-${newId()}';
      } while (await fs.exists(libraryJoin(libraryParent(from), name)) ||
          await fs.exists(libraryJoin(parent, name)));
      staging.addAll([
        libraryJoin(libraryParent(from), name),
        libraryJoin(parent, name),
      ]);
    }
    await fs.writeStringAtomic(
      LibraryTree.journal,
      jsonEncode({
        'version': 1,
        'from': from,
        'to': to,
        'book': isBook,
        'tree': next,
        'starred': stars,
        if (staging.isNotEmpty) 'staging': staging,
        'newRaw': ?newRaw,
      }),
    );
    try {
      var source = from;
      for (final intermediate in staging) {
        await fs.move(source, intermediate);
        source = intermediate;
      }
      await fs.move(source, to);
      await _recoverMove();
    } catch (_) {
      invalidate();
      rethrow;
    }
    _rebaseIndex(from, to, isBook: isBook);
    await MindMapStore(fs).relocatePaths(from, to, isBook: isBook);
  }

  void _rebaseIndex(String from, String to, {required bool isBook}) {
    final books = _books.values.toList(),
        all = _entries.values.expand((v) => v).toList();
    _books.clear();
    _entries.clear();
    String next(String p) => p == from || isBook && p.startsWith('$from/')
        ? '$to${p.substring(from.length)}'
        : p;
    for (final b in books) {
      final p = next(b.name);
      _books[p] = NotebookInfo(
        name: p,
        id: b.id,
        count: b.count,
        modified: b.modified,
        appearance: b.appearance,
        starred: b.starred,
      );
    }
    for (final e in all) {
      final p = next(e.relativePath), parent = libraryParent(p);
      (_entries[parent] ??= []).add(
        EntryInfo(
          notebook: parent,
          relativePath: p,
          fileName: libraryName(p),
          kind: e.kind,
          title: e.title,
          modified: e.modified,
          created: e.created,
          starred: e.starred,
          id: e.id,
          preview: e.preview,
          appearance: e.appearance,
        ),
      );
    }
    _visualChanged(libraryParent(from));
    _visualChanged(libraryParent(to));
  }

  Future<void> _recoverMove() async {
    if (!await fs.exists(LibraryTree.journal)) return;
    final j = jsonDecode(
      await fs.readString(LibraryTree.journal),
    ) as Map<String, dynamic>;
    if (j['version'] != 1) {
      throw const FormatException(
        "Unknown move version. Original is retained.",
      );
    }
    final from = normalizeVaultRelative(j['from'] as String),
        to = normalizeVaultRelative(j['to'] as String);
    LibraryTree.decode(jsonEncode(j['tree']));
    if (from.isEmpty || to.isEmpty || to.startsWith('$from/')) {
      throw const FormatException("Invalid move recovery path");
    }
    final hasFrom = await fs.exists(from), hasTo = await fs.exists(to);
    final staged = <String>[];
    for (final value in (j['staging'] as List? ?? const [])) {
      final path = normalizeVaultRelative(value as String);
      if (!libraryName(path).startsWith('.recording-move-') ||
          !{
            libraryParent(from),
            libraryParent(to),
          }.contains(libraryParent(path))) {
        throw const FormatException(
          "Invalid move staging path. Original is retained.",
        );
      }
      if (await fs.exists(path)) staged.add(path);
    }
    if (!hasFrom && !hasTo && staged.length == 1) {
      await fs.move(staged.single, from);
      await fs.delete(LibraryTree.journal);
      return;
    }
    if (staged.isNotEmpty) {
      throw StateError(
        "Move staging state is unclear. Originals and recovery journal are retained.",
      );
    }
    if (hasFrom && !hasTo) {
      await fs.delete(LibraryTree.journal);
      return;
    }
    if (hasFrom || !hasTo) {
      throw StateError(
        "Move state is unclear. Originals and recovery journal are retained.",
      );
    }
    if (j['book'] != true) await appearances.moveEntry(from, to);
    if (j['newRaw'] is String) {
      await fs.writeStringAtomic(to, j['newRaw'] as String);
    }
    await _writeMeta((j['starred'] as List).cast<String>().toSet());
    await tree.apply(Map<String, dynamic>.from(j['tree'] as Map));
    // Publish the old path only once the journal confirms the move succeeded.
    await recordLocalDeletion(fs, from, isDirectory: j['book'] == true);
    await clearLocalDeletion(fs, to, isDirectory: j['book'] == true);
    await fs.delete(LibraryTree.journal);
  }

  Future<void> toggleStar(EntryInfo entry) async {
    invalidateEntry(entry.relativePath);
    if (entry.kind == EntryKind.markdown) {
      final raw = await fs.readString(entry.relativePath);
      final parsed = parseNoteSource(raw);
      if (parsed.protected) {
        await _toggleMeta(entry.relativePath);
        return;
      }
      final next = parsed.fields['starred'] == 'true' ? 'false' : 'true';
      final source = writeNoteSource(
        fields: {
          ...parsed.fields,
          'starred': next,
          'updated': DateTime.now().toIso8601String(),
        },
        blocks: parsed.body.blocks,
      );
      await fs.writeStringAtomic(entry.relativePath, source);
      invalidateEntry(entry.relativePath);
      return;
    }
    await _toggleMeta(entry.relativePath);
    invalidateEntry(entry.relativePath);
  }

  Future<List<EntryInfo>> search(String query) async {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return recent();
    final hits = <EntryInfo>[];
    for (final entry in await recent()) {
      if (entry.title.toLowerCase().contains(needle) ||
          entry.fileName.toLowerCase().contains(needle)) {
        hits.add(entry);
        continue;
      }
      if (entry.kind == EntryKind.markdown || entry.kind == EntryKind.text) {
        final cached = _searchText[entry.relativePath];
        final lower =
            cached ??
            _cacheSearch(
              entry.relativePath,
              await fs.readString(entry.relativePath),
            );
        if (lower.contains(needle)) hits.add(entry);
      }
    }
    return hits;
  }

  Future<void> keepOriginalDocx(String relative, List<int> bytes) async {
    final hash = sha256Bytes(bytes).substring(0, 12);
    final name = relative.split('/').last;
    final copy = '.recording/originals/$hash-$name';
    if (!await fs.exists(copy)) await fs.writeBytesAtomic(copy, bytes);
  }

  // Some Android document providers reject moving a populated directory.
  // Move leaves individually, retaining the original tree until all succeed.
  Future<void> _moveTrashPayload(String from, String to, bool directory) async {
    try {
      await fs.move(from, to);
      return;
    } on VaultAccessException {
      if (!directory || !await fs.exists(from) || await fs.exists(to)) rethrow;
    }

    final directories = <String>[];
    final moved = <String>[];
    Future<void> transfer(String suffix) async {
      if (await fs.exists('$to$suffix')) {
        throw StateError('Destination already exists');
      }
      await fs.ensureDir('$to$suffix');
      directories.add(suffix);
      for (final node in await fs.list('$from$suffix')) {
        final child = '$suffix/${node.name}';
        if (node.isDirectory) {
          await transfer(child);
        } else {
          await fs.move('$from$child', '$to$child');
          moved.add(child);
        }
      }
    }

    try {
      await transfer('');
      for (final suffix in directories.reversed) {
        final path = '$from$suffix';
        if ((await fs.list(path)).isNotEmpty) {
          throw StateError('Book changed during move');
        }
        await fs.delete(path);
      }
    } catch (_) {
      for (final suffix in directories) {
        await fs.ensureDir('$from$suffix');
      }
      for (final child in moved.reversed) {
        await fs.move('$to$child', '$from$child');
      }
      for (final suffix in directories.reversed) {
        final path = '$to$suffix';
        if ((await fs.list(path)).isEmpty) await fs.delete(path);
      }
      rethrow;
    }
  }

  Future<void> _trash(String relative, {required bool isDirectory}) async {
    await settleMoves();
    await ensureIndex();
    final starredBefore = await _meta();
    final savedStars = starredBefore
        .where(
          (p) => p == relative || isDirectory && p.startsWith('$relative/'),
        )
        .toSet();
    final savedNodes = tree.nodes
      ..removeWhere(
        (p, _) =>
            p != relative && (!isDirectory || !p.startsWith('$relative/')),
      );
    final savedOrder = tree.order
      ..removeWhere(
        (p, _) =>
            !isDirectory || (p != relative && !p.startsWith('$relative/')),
      );
    final savedIds = savedNodes.values.toSet();
    final savedTree = {
      'version': 1,
      'nodes': savedNodes,
      'order': savedOrder,
      'bookStars': tree.bookStars.where(savedIds.contains).toList(),
    };
    final id = newId();
    final payload = '.recording/trash/$id/payload';
    await fs.ensureDir(payload);
    VisualIdentity? identity;
    if (!isDirectory) {
      identity = await appearances.entry(relative);
      if (identity.unavailable) {
        throw const FormatException(
          "Icon settings are damaged. Note was not moved to Trash.",
        );
      }
      if (identity.cover != null) {
        await fs.writeBytesAtomic(
          '.recording/trash/$id/cover.png',
          await appearances.coverBytes(
            libraryParent(relative),
            identity.cover!,
          ),
        );
      }
    }
    await fs.writeStringAtomic(
      '.recording/trash/$id/manifest.json',
      jsonEncode({
        'original': relative,
        'directory': isDirectory,
        'deletedAt': DateTime.now().toIso8601String(),
        'hierarchy': savedTree,
        'starredPaths': savedStars.toList(),
        if (identity != null && !identity.isDefault)
          'appearance': identity.toJson(),
      }),
    );
    final nestedFiles = <String>[];
    if (isDirectory) {
      await _collectDescendantFiles(relative, nestedFiles);
    }
    final name = relative.split('/').last;
    try {
      await _moveTrashPayload(relative, '$payload/$name', isDirectory);
    } catch (_) {
      if (await fs.exists(relative) && (await fs.list(payload)).isEmpty) {
        await fs.delete('.recording/trash/$id/manifest.json');
      }
      rethrow;
    }
    if (!isDirectory) {
      try {
        await appearances.saveEntry(
          relative,
          const VisualChoice(VisualIdentity()),
        );
      } catch (_) {
        await fs.move('$payload/$name', relative);
        rethrow;
      }
    }
    if (isDirectory) {
      await MindMapStore(fs).markBookTrashed(relative, id);
    }
    await recordLocalDeletion(
      fs,
      relative,
      isDirectory: isDirectory,
      nestedFiles: nestedFiles,
    );
    await _writeMeta(starredBefore.difference(savedStars));
    await _mutateTreeSafe(() {
      tree.forget(relative);
    });
    invalidate();
    _bumpLocalMutation();
  }

  Future<EntryInfo> _describe(
    String notebook,
    String relative,
    String fileName,
    EntryKind kind,
    DateTime modified,
    Set<String> meta,
    VisualIdentity appearance,
  ) async {
    final safeModified = _ensureValidTime(modified);
    var title = _fileTitle(relative);
    var starred = meta.contains(relative);
    String? id;
    var created = safeModified;
    var preview = '';
    String? coverImage = kind == EntryKind.image ? relative : null;
    if (kind == EntryKind.markdown) {
      try {
        final text = await fs.readString(relative);
        _cacheSearch(relative, text);
        final summary = readNoteSummary(text);
        final fields = summary.fields;
        final fieldTitle = (fields['title'] ?? '').trim();
        if (fieldTitle.isNotEmpty) title = fieldTitle;
        if (fields['starred'] == 'true') starred = true;
        if (fields['starred'] == 'false') starred = false;
        id = fields['id'];
        final parsedCreated = DateTime.tryParse(fields['created'] ?? '');
        created = _ensureValidTime(
          parsedCreated ?? safeModified,
          safeModified,
        );
        for (final imageMatch in RegExp(
          r'!\[[^\]]*\]\((assets/[^)\s]+)\)',
        ).allMatches(summary.body)) {
          final rawSrc = imageMatch.group(1)!;
          final decodedSrc = Uri.decodeFull(rawSrc);
          if (isVideoAssetPath(decodedSrc)) continue;
          coverImage = libraryJoin(notebook, decodedSrc);
          break;
        }
        preview = stripMarkdownForPreview(summary.body);
        if (preview.length > 240) {
          preview = preview.substring(0, 240).trimRight();
        }
      } on Object {
        preview = '';
      }
    }
    return EntryInfo(
      notebook: notebook,
      relativePath: relative,
      fileName: fileName,
      kind: kind,
      title: title,
      modified: safeModified,
      created: created,
      starred: starred,
      id: id,
      preview: preview,
      coverImage: coverImage,
      appearance: appearance,
    );
  }

  static const _indexPath = '.recording/cache/library-v1.json';
  String? _lastIndexText;
  Future<bool> _loadIndex() async {
    if (!await fs.exists(_indexPath)) return false;
    try {
      final rawText = await fs.readString(_indexPath);
      final data = jsonDecode(rawText) as Map;
      // Version 3 strips all Markdown syntax from cached previews and
      // eliminates epoch-0 (1970-01-01) book/entry timestamps.
      if (data['version'] != 3) return false;
      for (final b in data['books'] as List) {
        final p = normalizeVaultRelative(b['path'] as String);
        final bookId = tree.id(p);
        final rawBookTime = DateTime.parse(b['modified'] as String);
        final savedBookMs = tree.bookTimestampOf(bookId);
        final bookTime = _ensureValidTime(
          rawBookTime,
          savedBookMs != null
              ? DateTime.fromMillisecondsSinceEpoch(savedBookMs)
              : null,
        );
        _books[p] = NotebookInfo(
          name: p,
          id: bookId,
          count: b['count'] as int,
          modified: bookTime,
          appearance: VisualIdentity.fromJson(b['appearance']),
          starred: tree.bookStars.contains(bookId),
        );
      }
      for (final v in data['entries'] as List) {
        final p = normalizeVaultRelative(v['path'] as String),
            parent = libraryParent(p);
        final safeMod = _ensureValidTime(
          DateTime.parse(v['modified'] as String),
        );
        final safeCreated = _ensureValidTime(
          DateTime.parse(v['created'] as String),
          safeMod,
        );
        (_entries[parent] ??= []).add(
          EntryInfo(
            notebook: parent,
            relativePath: p,
            fileName: libraryName(p),
            kind: EntryKind.values.byName(v['kind'] as String),
            title: v['title'] as String,
            modified: safeMod,
            created: safeCreated,
            starred: v['starred'] as bool,
            id: v['id'] as String?,
            preview: stripMarkdownForPreview(v['preview'] as String),
            coverImage: v['coverImage'] as String?,
            appearance: VisualIdentity.fromJson(v['appearance']),
          ),
        );
      }
      _lastIndexText = rawText;
      _indexed = true;
      loadedFromDisk = true;
      return true;
    } catch (_) {
      _books.clear();
      _entries.clear();
      return false;
    }
  }

  Future<void> _saveIndex() async {
    try {
      final entriesPayload = [
        for (final e in _entries.values.expand((v) => v))
          {
            'path': e.relativePath,
            'kind': e.kind.name,
            'title': e.title,
            'modified': e.modified.toIso8601String(),
            'created': e.created.toIso8601String(),
            'starred': e.starred,
            'id': e.id,
            'preview': e.preview,
            if (e.coverImage != null) 'coverImage': e.coverImage,
            'appearance': e.appearance.toJson(),
          },
      ];
      final payload = <String, dynamic>{
        'version': 3,
        'books': [
          for (final b in _books.values)
            {
              'path': b.name,
              'count': b.count,
              'modified': b.modified.toIso8601String(),
              'appearance': b.appearance.toJson(),
            },
        ],
        'entries': entriesPayload,
      };
      String encoded;
      if (entriesPayload.length > 300) {
        try {
          encoded = await Isolate.run(() => jsonEncode(payload));
        } catch (_) {
          encoded = jsonEncode(payload);
        }
      } else {
        encoded = jsonEncode(payload);
      }
      if (encoded == _lastIndexText) return;
      await fs.writeStringAtomic(_indexPath, encoded);
      _lastIndexText = encoded;
    } catch (_) {
      /* cache failure never invalidates source documents */
    }
  }

  Future<String> _unique(
    String notebook,
    String base,
    String ext, {
    String? keep,
  }) async {
    var index = 2;
    var candidate = '$base$ext';
    while (true) {
      final relative = notebook.isEmpty ? candidate : '$notebook/$candidate';
      if (keep != null && relative == keep) return candidate;
      if (!await fs.exists(relative)) return candidate;
      candidate = '$base-$index$ext';
      index++;
    }
  }

  Future<Set<String>> _meta() async {
    if (!await fs.exists('.recording/meta.json')) return {};
    final json = jsonDecode(await fs.readString('.recording/meta.json'));
    final list = (json as Map<String, dynamic>)['starred'];
    if (list is! List) return {};
    return list.map((e) => '$e').toSet();
  }

  Future<void> _writeMeta(Set<String> starred) async {
    final previous = await fs.exists('.recording/meta.json')
        ? jsonDecode(await fs.readString('.recording/meta.json'))
        : <String, dynamic>{};
    if (previous is! Map<String, dynamic>) {
      throw const FormatException(
        "Favorites are damaged. Original was not overwritten.",
      );
    }
    await fs.writeStringAtomic(
      '.recording/meta.json',
      jsonEncode({...previous, 'starred': starred.toList()}),
    );
  }

  Future<void> _toggleMeta(String relative) async {
    final meta = await _meta();
    if (!meta.add(relative)) meta.remove(relative);
    await _writeMeta(meta);
  }
}

EntryKind kindOf(String name) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  return switch (ext) {
    'md' || 'markdown' => EntryKind.markdown,
    'txt' => EntryKind.text,
    'docx' => EntryKind.docx,
    'pdf' => EntryKind.pdf,
    'png' || 'jpg' || 'jpeg' || 'gif' || 'webp' => EntryKind.image,
    _ => EntryKind.other,
  };
}

String _fileTitle(String relative) {
  final name = relative.split('/').last;
  final dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}

String _peekFrontMatterId(String raw) {
  final normalized = raw.startsWith('\uFEFF') ? raw.substring(1) : raw;
  if (!normalized.startsWith('---\n') && !normalized.startsWith('---\r\n')) {
    return '';
  }
  final lines = normalized.split('\n');
  final limit = lines.length < 40 ? lines.length : 40;
  for (var i = 1; i < limit; i++) {
    final line = lines[i].trimRight();
    if (line == '---') break;
    if (line.startsWith('id:')) {
      var val = line.substring(3).trim();
      if (val.length >= 2 &&
          ((val.startsWith('"') && val.endsWith('"')) ||
              (val.startsWith("'") && val.endsWith("'")))) {
        val = val.substring(1, val.length - 1);
      }
      return val.trim();
    }
  }
  return '';
}

({bool conflict, bool protected, String source, NoteSnapshot? snapshot})
_prepareSavedNote({
  required String relativePath,
  required String current,
  required String expectedHash,
  required String title,
  required String html,
  required bool starred,
  required bool force,
  required String fallbackId,
  required String nowIso,
}) {
  final currentHash = sha256Text(current);
  if (!force && currentHash != expectedHash) {
    return (conflict: true, protected: false, source: '', snapshot: null);
  }
  final existing = parseNoteSource(current);
  if (existing.protected) {
    return (conflict: false, protected: true, source: '', snapshot: null);
  }
  final blocks = htmlToBlocks(html);
  final id = existing.fields['id']?.isNotEmpty == true
      ? existing.fields['id']!
      : fallbackId;
  final created = existing.fields['created']?.isNotEmpty == true
      ? existing.fields['created']!
      : nowIso;
  final trimmedTitle = title.trim();
  final source = writeNoteSource(
    fields: {
      ...existing.fields,
      'id': id,
      'title': trimmedTitle,
      'created': created,
      'updated': nowIso,
      // A sync may publish an intermediate autosave before the device can
      // checkpoint its baseline. Retain only recent exact predecessor hashes.
      'pureNoteParents': [
        currentHash,
        if (!force)
          ...(existing.fields['pureNoteParents'] ?? '')
              .split(' ')
              .where(RegExp(r'^[0-9a-f]{64}$').hasMatch)
              .take(15),
      ].join(' '),
      'starred': starred ? 'true' : 'false',
    },
    blocks: blocks,
  );
  final body = writeMarkdown(blocks).trimRight();
  final markdown = body.isEmpty ? '' : '$body\n';
  final renderedHtml = blocksToHtml(blocks);
  final snapshot = NoteSnapshot(
    relativePath: relativePath,
    title: trimmedTitle.isEmpty ? _fileTitle(relativePath) : trimmedTitle,
    generatedTitle: trimmedTitle.isEmpty,
    markdown: markdown,
    html: renderedHtml,
    hash: sha256Text(source),
    starred: starred,
    protected: false,
    reasons: const [],
    created: DateTime.tryParse(created) ?? DateTime.now(),
    id: id,
  );
  return (
    conflict: false,
    protected: false,
    source: source,
    snapshot: snapshot,
  );
}

NoteSnapshot _noteSnapshot(String relative, String raw) {
  final parsed = parseNoteSource(raw);
  final title = (parsed.fields['title'] ?? '').trim();
  final fileTitle = _fileTitle(relative);
  final created =
      DateTime.tryParse(parsed.fields['created'] ?? '') ?? DateTime.now();
  final html = parsed.protected ? '' : blocksToHtml(parsed.body.blocks);
  return NoteSnapshot(
    relativePath: relative,
    title: title.isEmpty ? fileTitle : title,
    generatedTitle:
        title.isEmpty &&
        parsed.fields.containsKey('title') &&
        (parsed.fields['id']?.isNotEmpty ?? false) &&
        (fileTitle == AppText.untitled ||
            (fileTitle.startsWith('${AppText.untitled}-') &&
                int.tryParse(
                      fileTitle.substring(AppText.untitled.length + 1),
                    ) !=
                    null)),
    markdown: parsed.rawBody,
    html: html,
    hash: sha256Text(raw),
    starred: parsed.fields['starred'] == 'true',
    protected: parsed.protected,
    reasons: [
      ...parsed.body.reasons,
      if (parsed.complexFrontMatter)
        "Front matter contains a structure that cannot be safely rewritten",
    ],
    created: created,
    id: parsed.fields['id'] ?? '',
  );
}
