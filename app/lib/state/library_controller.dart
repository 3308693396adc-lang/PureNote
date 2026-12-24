import 'dart:async';
import 'dart:isolate';

import '../vault/library_tree.dart';
import '../model/library_item.dart';
import 'library_reading_order.dart';

import 'dart:io';

import 'package:flutter/foundation.dart';

import '../docx/ooxml_codec.dart';
import '../calendar/calendar_controller.dart';
import '../mindmap/mindmap_models.dart';
import '../mindmap/mindmap_store.dart';
import '../model/visual_identity.dart';
import '../pdf/pdf_reading_state.dart';
import '../projects/chat_store.dart';
import '../util/ids.dart';
import '../vault/directory_vault_fs.dart';
import '../vault/vault_changes.dart';
import '../vault/vault_fs.dart';
import '../vault/vault_repository.dart';
import '../l10n/app_text.dart';

/// Most recently opened (or newest modified) record inside a book or any of its
/// descendant sub-books, used to render Apple Journal style live book covers.
@immutable
class BookRecentRecord {
  const BookRecentRecord({
    required this.item,
    required this.time,
    required this.fromOpenHistory,
  });

  final LibraryItem item;
  final DateTime time;
  final bool fromOpenHistory;

  String get signature =>
      '${item.readingKey}:${item.path}:${item.title}:${item.entry?.coverImage ?? ''}:'
      '${item.entry?.preview.length ?? item.mindMap?.nodeCount ?? 0}:'
      '${time.microsecondsSinceEpoch}:$fromOpenHistory';
}

class LibraryController extends ChangeNotifier {
  LibraryController(
    this.repo, {
    String initialSortMode = 'manual',
    this.onSortModeChanged,
  }) : calendar = CalendarController(repo.fs),
       sortMode = initialSortMode == 'name' ? 'name' : 'manual';

  VaultRepository repo;
  late LibraryReadingOrder _reading = LibraryReadingOrder(repo.fs);
  final CalendarController calendar;
  final ValueChanged<String>? onSortModeChanged;
  MindMapStore get mindMapStore => MindMapStore(repo.fs);
  List<NotebookInfo> notebooks = [];
  List<EntryInfo> entries = [];
  List<MindMapDocument> allMindMaps = const [];
  List<MindMapDocument> currentMindMaps = const [];
  String section = 'all';
  String? notebook;
  String query = '';
  bool loading = true;
  String? error;
  int visualRevision = 0;

  List<NotebookInfo> allBooks = [];
  List<LibraryItem> items = [];
  Map<String, int> _childBookCounts = const {};
  Map<String, BookRecentRecord> _recentByBook = const {};
  bool _mindMapLoaded = false;
  int? _mindMapChangeToken;
  bool _disposed = false;
  int _epoch = 0;
  // Loading a book can wait on a file move or reading history. A later
  // navigation must win even if it completes synchronously from the cache.
  int _navigation = 0;
  String sortMode = 'manual';

  bool get _mindMapCacheFresh =>
      _mindMapLoaded && _mindMapChangeToken == VaultChanges.read(repo.fs);

  void _rebuildBookCountCache() {
    final counts = <String, int>{};
    for (final book in allBooks) {
      final parent = book.parent;
      if (parent.isNotEmpty) {
        counts[parent] = (counts[parent] ?? 0) + 1;
      }
    }
    _childBookCounts = counts;
  }

  int childBookCountOf(String bookPath) => _childBookCounts[bookPath] ?? 0;

  /// O(1) lookup of the most recently opened (or newest modified) record inside
  /// [bookPath] or any of its descendant sub-books.
  BookRecentRecord? recentRecordForBook(String bookPath) {
    final clean = normalizeVaultRelative(bookPath);
    if (clean.isEmpty) return null;
    return _recentByBook[clean];
  }

  static bool _isPreferredBookRecord(
    BookRecentRecord candidate,
    BookRecentRecord? current,
  ) {
    if (current == null) return true;
    if (candidate.fromOpenHistory != current.fromOpenHistory) {
      return candidate.fromOpenHistory;
    }
    final byTime = candidate.time.microsecondsSinceEpoch.compareTo(
      current.time.microsecondsSinceEpoch,
    );
    if (byTime != 0) return byTime > 0;
    return candidate.item.path.compareTo(current.item.path) < 0;
  }

  bool _rebuildBookRecentCache() {
    final next = <String, BookRecentRecord>{};
    final bookIdToPath = <String, String>{
      for (final book in allBooks)
        if (book.id.isNotEmpty) book.id: normalizeVaultRelative(book.name),
    };

    void consider(String rawBookPath, LibraryItem item) {
      final clean = normalizeVaultRelative(rawBookPath);
      if (clean.isEmpty) return;
      final openedUs = _reading.openedTimeOf(item);
      final record = BookRecentRecord(
        item: item,
        time: DateTime.fromMicrosecondsSinceEpoch(
          openedUs ?? _reading.timeOf(item),
        ),
        fromOpenHistory: openedUs != null,
      );
      var cursor = clean;
      while (cursor.isNotEmpty) {
        if (_isPreferredBookRecord(record, next[cursor])) {
          next[cursor] = record;
        }
        cursor = libraryParent(cursor);
      }
    }

    for (final entry in repo.indexedEntries) {
      if (entry.notebook.isNotEmpty) {
        consider(entry.notebook, LibraryItem.note(entry));
      }
    }
    for (final doc in allMindMaps) {
      if (doc.isTrashed) continue;
      final resolvedPath =
          (doc.bookId.isNotEmpty ? bookIdToPath[doc.bookId] : null) ??
          doc.bookPath;
      if (resolvedPath.isNotEmpty) {
        consider(resolvedPath, LibraryItem.map(doc));
      }
    }

    var changed = next.length != _recentByBook.length;
    if (!changed) {
      for (final entry in next.entries) {
        if (_recentByBook[entry.key]?.signature != entry.value.signature) {
          changed = true;
          break;
        }
      }
    }
    _recentByBook = next;
    return changed;
  }

  List<MindMapDocument> _mindMapsForBook(String bookPath, {String? bookId}) {
    final normalized = normalizeVaultRelative(bookPath);
    final filtered = allMindMaps.where((m) {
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

  void _applyWarmSnapshot() {
    allBooks = repo.peekAllNotebooks();
    _rebuildBookCountCache();
    if (notebook != null &&
        notebook!.isNotEmpty &&
        !allBooks.any((b) => b.name == notebook)) {
      var candidate = libraryParent(notebook!);
      while (candidate.isNotEmpty &&
          !allBooks.any((b) => b.name == candidate)) {
        candidate = libraryParent(candidate);
      }
      notebook = candidate.isEmpty ? null : candidate;
      if (notebook == null && section.isEmpty) {
        section = 'all';
      }
    }
    final parent = notebook ?? '';
    if (notebook == null && (section == 'recent' || section == 'starred')) {
      notebooks = section == 'starred'
          ? allBooks.where((b) => b.starred).toList()
          : [];
      final all = repo.peekRecentEntries();
      entries = section == 'starred'
          ? all.where((e) => e.starred).toList()
          : all;
      currentMindMaps = section == 'starred'
          ? allMindMaps.where((m) => m.starred).toList()
          : allMindMaps;
    } else if (notebook == null && section == 'quick') {
      notebooks = [];
      entries = repo.peekEntriesIn('');
      currentMindMaps = const [];
    } else if (notebook == null) {
      notebooks = repo.peekNotebooks(parent: '');
      final rootEntries = repo.peekEntriesIn('');
      entries = rootEntries.where((e) => e.kind == EntryKind.pdf).toList();
      currentMindMaps = const [];
    } else {
      notebooks = repo.peekNotebooks(parent: parent);
      entries = repo.peekEntriesIn(parent);
      if (parent.isNotEmpty) {
        final currentBook = allBooks
            .where((b) => b.name == parent)
            .firstOrNull;
        currentMindMaps = _mindMapsForBook(parent, bookId: currentBook?.id);
      } else {
        currentMindMaps = const [];
      }
    }
    _rebuildItems();
    _rebuildBookRecentCache();
  }

  List<LibraryItem> _orderedSiblings(String parent, List<LibraryItem> files, List<MindMapDocument> maps) {
    final byPath = {for (final item in files) item.path: item};
    final paths = repo.orderOf(parent, byPath.keys.toList());
    return _reading.merge(
      [for (final path in paths) byPath[path]!],
      maps.map(LibraryItem.map).toList(),
    );
  }

  void _rebuildItems() {
    final files = [
      ...notebooks.map(LibraryItem.book),
      ...entries.map(LibraryItem.note),
    ];
    if (query.isEmpty && section != 'starred' && section != 'recent' && sortMode == 'manual') {
      items = _orderedSiblings(notebook ?? '', files, currentMindMaps);
      return;
    }
    items = [...files, ...currentMindMaps.map(LibraryItem.map)];
    if (section == 'recent' && notebook == null && query.isEmpty) {
      items.sort(_reading.newestFirst);
    } else if (sortMode == 'name') {
      items.sort((a,b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    } else if (currentMindMaps.isNotEmpty) {
      items.sort(_reading.newestFirst);
    }
  }

  Future<void> setSortMode(String mode) async {
    final normalized = mode == 'name' ? 'name' : 'manual';
    if (sortMode == normalized) return;
    sortMode = normalized;
    onSortModeChanged?.call(normalized);
    if (!loading) {
      _rebuildItems();
      notifyListeners();
      return;
    }
    await refresh();
  }
  Future<void> refresh() async {
    final epoch = ++_epoch, currentRepo = repo;
    final first = loading;
    try {
      await currentRepo.ensureIndex(allowDisk: first);
      if (notebook != null || section == 'recent' || section == 'starred' || query.isNotEmpty) {
        await _reading.load();
      }
      if (_disposed || epoch != _epoch || repo != currentRepo) return;
      allBooks = await repo.allNotebooks();
      _rebuildBookCountCache();
      if (notebook != null &&
          notebook!.isNotEmpty &&
          !allBooks.any((b) => b.name == notebook)) {
        var candidate = libraryParent(notebook!);
        while (candidate.isNotEmpty &&
            !allBooks.any((b) => b.name == candidate)) {
          candidate = libraryParent(candidate);
        }
        notebook = candidate.isEmpty ? null : candidate;
        if (notebook == null && section.isEmpty) {
          section = 'all';
        }
      }
      final deferMindMaps =
          first &&
          notebook == null &&
          section == 'all' &&
          query.trim().isEmpty;
      MindMapSnapshot? mindSnap;
      if (!deferMindMaps) {
        if (!_mindMapCacheFresh) {
          mindSnap = await mindMapStore.load();
          allMindMaps = mindSnap.maps;
          _mindMapLoaded = true;
          _mindMapChangeToken = VaultChanges.read(repo.fs);
        }
      }
      final parent = notebook ?? '';
      if (query.trim().isNotEmpty) {
        final q = query.trim().toLowerCase();
        notebooks = allBooks
            .where((b) => b.name.toLowerCase().contains(q))
            .toList();
        entries = await repo.search(query);
        currentMindMaps = allMindMaps
            .where(
              (m) =>
                  m.title.toLowerCase().contains(q) ||
                  m.bookPath.toLowerCase().contains(q),
            )
            .toList();
      } else if (notebook == null &&
          (section == 'recent' || section == 'starred')) {
        notebooks = section == 'starred'
            ? allBooks.where((b) => b.starred).toList()
            : [];
        final all = await repo.recent();
        entries = section == 'starred'
            ? all.where((e) => e.starred).toList()
            : all;
        currentMindMaps = section == 'starred'
            ? allMindMaps.where((m) => m.starred).toList()
            : allMindMaps;
      } else if (notebook == null && section == 'quick') {
        // Strict Quick Notes isolation: only unfiled root-level entries
        notebooks = [];
        entries = await repo.entriesIn('');
        currentMindMaps = const [];
      } else if (notebook == null) {
        // Books tab (`section == 'all'`): show top-level Book containers as well
        // as root-level imported PDFs (electronic books/papers), while keeping
        // unfiled Markdown/text Quick Notes strictly isolated in Quick Notes.
        notebooks = await repo.notebooks(parent: '');
        final rootEntries = await repo.entriesIn('');
        entries = rootEntries.where((e) => e.kind == EntryKind.pdf).toList();
        currentMindMaps = const [];
      } else {
        notebooks = await repo.notebooks(parent: parent);
        entries = await repo.entriesIn(parent);
        if (parent.isNotEmpty) {
          final currentBook = allBooks
              .where((b) => b.name == parent)
              .firstOrNull;
          currentMindMaps = mindSnap != null
              ? mindSnap.forBook(parent, bookId: currentBook?.id)
              : _mindMapsForBook(parent, bookId: currentBook?.id);
        } else {
          currentMindMaps = const [];
        }
      }
      if (_disposed || epoch != _epoch) return;
      _rebuildItems();
      _rebuildBookRecentCache();
      error = null;
      loading = false;
      notifyListeners();
      if (first) {
        if (deferMindMaps && !repo.loadedFromDisk) {
          unawaited(_loadMindMapsDeferred(epoch, currentRepo));
        }
        if (!_reading.isLoaded) {
          unawaited(_loadReadingDeferred(epoch, currentRepo));
        }
        unawaited(calendar.refresh());
        if (repo.loadedFromDisk) unawaited(refreshExternal());
      }
    } catch (caught) {
      if (!_disposed && epoch == _epoch) {
        error = '$caught';
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> _loadMindMapsDeferred(int epoch, VaultRepository currentRepo) async {
    try {
      final mindSnap = await mindMapStore.load();
      if (_disposed || repo != currentRepo || epoch != _epoch) return;
      allMindMaps = mindSnap.maps;
      _mindMapLoaded = true;
      _mindMapChangeToken = VaultChanges.read(repo.fs);
      _rebuildBookRecentCache();
      notifyListeners();
    } catch (_) {
      // Non-fatal: mind maps will reload on next book entry or refresh.
    }
  }

  Future<void> _loadReadingDeferred(int epoch, VaultRepository currentRepo) async {
    try {
      await _reading.load();
      if (_disposed || repo != currentRepo || epoch != _epoch) return;
      if (_rebuildBookRecentCache()) {
        notifyListeners();
      }
    } catch (_) {
      // Non-fatal: reading order falls back to modification timestamps.
    }
  }

  Future<void> refreshExternal() async {
    final current = repo;
    try {
      _mindMapLoaded = false;
      _mindMapChangeToken = null;
      await current.ensureIndex(verify: true);
      if (!_disposed && current == repo) await refresh();
    } catch (e) {
      if (!_disposed) {
        error = '$e';
        notifyListeners();
      }
    }
  }

  String? get activeNotebook => notebook;

  List<({LibraryItem item, DateTime time})> _computeRecentBookDocuments(
    VaultRepository source,
    LibraryReadingOrder reading,
  ) {
    final recent = <LibraryItem>[];
    void consider(LibraryItem item) {
      final index = recent.indexWhere(
        (other) => reading.newestFirst(item, other) < 0,
      );
      if (index < 0 && recent.length == 3) return;
      recent.insert(index < 0 ? recent.length : index, item);
      if (recent.length > 3) recent.removeLast();
    }

    for (final entry in source.indexedEntries) {
      if (entry.notebook.isNotEmpty) consider(LibraryItem.note(entry));
    }
    for (final doc in allMindMaps) {
      if (!doc.isTrashed && doc.bookPath.isNotEmpty) {
        consider(LibraryItem.map(doc));
      }
    }
    return [
      for (final item in recent)
        (
          item: item,
          time: DateTime.fromMicrosecondsSinceEpoch(reading.timeOf(item)),
        ),
    ];
  }

  /// Synchronous zero-I/O snapshot when the reading order and vault index are
  /// already warm in memory.
  List<({LibraryItem item, DateTime time})>? peekRecentBookDocuments() {
    if (_disposed || !_reading.isLoaded || !repo.isIndexWarm) return null;
    return _computeRecentBookDocuments(repo, _reading);
  }

  /// Read-only shelf preview. Unfiled Quick Notes stay out of Books, and
  /// opening a preview uses the same ordering as the full Recent view.
  Future<List<({LibraryItem item, DateTime time})>>
  recentBookDocuments() async {
    final reading = _reading;
    final source = repo;
    await reading.load();
    if (_disposed || source != repo) return const [];
    return _computeRecentBookDocuments(source, reading);
  }

  Future<void> showAll() => openBook('');
  Future<void> setSection(String nextSection) async {
    final request = ++_navigation;
    if (!loading &&
        !repo.hasPendingMoves &&
        repo.isIndexWarm &&
        _mindMapCacheFresh &&
        (nextSection == 'all' || nextSection == 'quick' || _reading.isLoaded)) {
      _epoch++;
      notebook = null;
      section = nextSection;
      query = '';
      _applyWarmSnapshot();
      error = null;
      notifyListeners();
      return;
    }
    await repo.settleMoves();
    if (_disposed || request != _navigation) return;
    notebook = null;
    section = nextSection;
    query = '';
    await refresh();
  }

  /// Freeze the visible legacy name order once so upgrading never shuffles the shelf.
  Future<bool> preserveNamedShelf() async {
    if (loading || error != null || notebook != null || section != 'all' || query.isNotEmpty) {
      return false;
    }
    final named = [...items]
      ..sort((a,b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    if (named.length > 1) {
      await reorder([for (final item in named) item.path]);
    }
    return true;
  }

  void markEntryOpenedInMemory(EntryInfo entry) {
    _reading.markOpenedInMemory(LibraryItem.note(entry));
    if (_rebuildBookRecentCache() && !_disposed) {
      notifyListeners();
    }
  }

  void markMindMapOpenedInMemory(MindMapDocument doc) {
    _reading.markOpenedInMemory(LibraryItem.map(doc));
    if (_rebuildBookRecentCache() && !_disposed) {
      notifyListeners();
    }
  }

  Future<void> recordMapOpened(MindMapDocument doc) async {
    final parent = allBooks.where((b) => b.id == doc.bookId).firstOrNull?.name ?? doc.bookPath;
    await _recordOpen(parent, LibraryItem.map(doc).path, map: doc);
  }

  Future<void> recordOpened(String path) => _recordOpen(libraryParent(path), path);

  Future<void> _recordOpen(String parent, String path, {MindMapDocument? map}) async {
    try {
      final notes = repo.isIndexWarm
          ? repo.peekEntriesIn(parent)
          : await repo.entriesIn(parent);
      if (parent.isEmpty) {
        final entry = notes.where((e) => e.relativePath == path).firstOrNull;
        if (map != null || entry != null) {
          await _reading.remember([], opened: map != null ? LibraryItem.map(map) : LibraryItem.note(entry!));
        }
        return;
      }
      await _reading.load();
      final books = repo.isIndexWarm
          ? repo.peekNotebooks(parent: parent)
          : await repo.notebooks(parent: parent);
      final bookId = allBooks.where((b) => b.name == parent).firstOrNull?.id;
      final List<MindMapDocument> maps;
      if (parent == notebook && query.isEmpty) {
        maps = [...currentMindMaps];
      } else if (_mindMapCacheFresh) {
        maps = _mindMapsForBook(parent, bookId: bookId);
      } else {
        final loaded = await mindMapStore.load();
        allMindMaps = loaded.maps;
        _mindMapLoaded = true;
        _mindMapChangeToken = VaultChanges.read(repo.fs);
        maps = loaded.forBook(parent, bookId: bookId);
      }
      if (map != null && !maps.any((m) => m.id == map.id)) maps.add(map);
      final siblings = _orderedSiblings(parent, [
        ...books.map(LibraryItem.book), ...notes.map(LibraryItem.note),
      ], maps);
      final index = siblings.indexWhere((e) => e.path == path);
      if (index < 0) return;
      final opened = siblings.removeAt(index);
      siblings.insert(0, opened);
      // Hovering a sub-book during a drag is navigation, not a document
      // read. Preserve its existing shelf order without writing reading history.
      if (!opened.isBook || (maps.isNotEmpty && index > 0)) {
        await _reading.remember(siblings, opened: opened.isBook ? null : opened);
        if (!opened.isBook && _rebuildBookRecentCache() && !_disposed) {
          notifyListeners();
        }
      }
      if (index > 0 && map == null) {
        final mindMapsStillFresh = _mindMapCacheFresh;
        await repo.reorder(parent, [for (final item in siblings) if (item.mindMap == null) item.path]);
        if (mindMapsStillFresh) {
          _mindMapChangeToken = VaultChanges.read(repo.fs);
        }
      }
    } on Exception catch (error) {
      debugPrint('Could not persist reading order: ${error.runtimeType}');
    }
  }

  Future<void> openBook(String path) async {
    final request = ++_navigation;
    final shouldRecord =
        path.isNotEmpty && !(notebook ?? '').startsWith('$path/');
    if (!loading &&
        !repo.hasPendingMoves &&
        repo.isIndexWarm &&
        _mindMapCacheFresh &&
        _reading.isLoaded) {
      final epoch = ++_epoch;
      notebook = path.isEmpty ? null : path;
      section = path.isEmpty ? 'all' : 'notebook';
      query = '';
      _applyWarmSnapshot();
      error = null;
      notifyListeners();
      if (shouldRecord) {
        await recordOpened(path);
        if (!_disposed && epoch == _epoch && _mindMapLoaded) {
          _mindMapChangeToken = VaultChanges.read(repo.fs);
        }
      }
      return;
    }
    await repo.settleMoves();
    if (_disposed || request != _navigation) return;
    if (shouldRecord) {
      await recordOpened(path);
      if (_disposed || request != _navigation) return;
    }
    notebook = path.isEmpty ? null : path;
    section = path.isEmpty ? 'all' : 'notebook';
    query = '';
    await refresh();
  }

  Future<void> up() => openBook(libraryParent(notebook ?? ''));
  Future<String> createNotebook(String name, {String? parent}) async {
    final created = await repo.createNotebook(
      name,
      parent: parent ?? notebook ?? '',
    );
    await openBook(created.name);
    return created.name;
  }

  Future<EntryInfo> createNote({String? title, String? parent}) async {
    final targetParent = parent ?? notebook ?? '';
    final note = await repo.createNote(
      targetParent,
      title: title ?? '',
    );
    // A brand new root Quick Note is already newest by creation time and
    // has no mixed book order to update. Open it without another disk write.
    if (targetParent.isNotEmpty) await recordOpened(note.relativePath);
    if (targetParent.isEmpty && notebook == null && section == 'all') {
      section = 'quick';
    }
    await refresh();
    return note;
  }

  int mindMapCountOf(String bookPath, {bool includeDescendants = true}) {
    final clean = normalizeVaultRelative(bookPath);
    if (clean.isEmpty) return 0;
    final bookId = allBooks.where((b) => b.name == clean).firstOrNull?.id;
    var total = 0;
    for (final m in allMindMaps) {
      if (m.isTrashed) continue;
      if (m.bookPath == clean ||
          (bookId != null && bookId.isNotEmpty && m.bookId == bookId) ||
          (includeDescendants && m.bookPath.startsWith('$clean/'))) {
        total++;
      }
    }
    return total;
  }

  Future<MindMapDocument> createMindMap({
    required String title,
    String? bookPath,
    MindMapNode? initialRoot,
    List<MindMapCrossLink> crossLinks = const [],
    List<MindMapSummaryGroup> summaries = const [],
  }) async {
    final targetBook = normalizeVaultRelative(bookPath ?? notebook ?? '');
    final bookId =
        allBooks.where((b) => b.name == targetBook).firstOrNull?.id ?? '';
    final created = await mindMapStore.create(
      bookPath: targetBook,
      bookId: bookId,
      title: title,
      initialRoot: initialRoot,
      crossLinks: crossLinks,
      summaries: summaries,
    );
    await recordMapOpened(created);
    await refresh();
    return created;
  }

  Future<MindMapDocument> saveMindMap(MindMapDocument doc) async {
    final saved = await mindMapStore.save(doc);
    await refresh();
    return saved;
  }

  Future<MindMapDocument> renameMindMap(
    MindMapDocument doc,
    String newTitle,
  ) async {
    final clean = newTitle.trim();
    if (clean.isEmpty) return doc;
    final nextRoot = doc.root.title == doc.title
        ? doc.root.copyWith(title: clean)
        : doc.root;
    final saved = await mindMapStore.save(
      doc.copyWith(title: clean, root: nextRoot),
    );
    await refresh();
    return saved;
  }

  Future<MindMapDocument> toggleMindMapStar(MindMapDocument doc) async {
    final saved = await mindMapStore.save(doc.copyWith(starred: !doc.starred));
    await refresh();
    return saved;
  }

  Future<void> deleteMindMap(MindMapDocument doc) async {
    await mindMapStore.delete(doc);
    await refresh();
  }

  Future<void> renameNotebook(String name, String next) async {
    final to = libraryJoin(libraryParent(name), sanitizeFileName(next));
    await repo.renameNotebook(name, next);
    if (notebook == name || notebook?.startsWith('$name/') == true) {
      notebook = '$to${notebook!.substring(name.length)}';
    }
    await refresh();
  }

  Future<EntryInfo> renameEntry(EntryInfo entry, String nextTitle) async {
    final from = entry.relativePath;
    final pdfStore = kindOf(from) == EntryKind.pdf ? PdfReadingStore(repo) : null;
    String? pdfId;
    if (pdfStore != null) {
      try {
        pdfId = await pdfStore.entryIdFor(from);
      } catch (_) {}
    }
    final updated = await repo.renameEntry(from, nextTitle);
    if (pdfStore != null && pdfId != null && updated.relativePath != from) {
      try {
        await pdfStore.relocate(
          pdfId,
          updated.relativePath,
          libraryParent(updated.relativePath),
        );
      } catch (_) {}
    }
    await refresh();
    return updated;
  }

  Future<void> toggleBookStar(NotebookInfo book) async {
    await repo.toggleBookStar(book.name);
    await refresh();
  }

  Future<void> reorder(List<String> paths) async {
    final parent = notebook ?? '';
    if (parent.isEmpty) {
      final books = await repo.notebooks(parent: '');
      final notes = await repo.entriesIn('');
      final existingAll = repo.orderOf('', [
        ...books.map((b) => b.name),
        ...notes.map((e) => e.relativePath),
      ]);
      final providedSet = paths.toSet();
      final preserved = existingAll.where((p) => !providedSet.contains(p));
      await repo.reorder('', [...paths, ...preserved]);
    } else {
      await repo.reorder(parent, paths);
    }
    await refresh();
  }

  Future<String> moveItem(LibraryItem item, String parent) async {
    final from = item.path;
    final pdfStore = !item.isBook && kindOf(from) == EntryKind.pdf
        ? PdfReadingStore(repo)
        : null;
    String? pdfId;
    if (pdfStore != null) {
      try {
        pdfId = await pdfStore.entryIdFor(from);
      } catch (_) {
        /* moving must still work without reading state */
      }
    }
    final to = item.isBook
        ? await repo.moveNotebook(from, parent)
        : await repo.moveEntry(from, parent);
    if (pdfStore != null && pdfId != null && to != from) {
      try {
        await pdfStore.relocate(pdfId, to, parent);
      } catch (_) {
        /* state can be healed on next open */
      }
    }
    if (notebook == from || notebook?.startsWith('$from/') == true) {
      notebook = '$to${notebook!.substring(from.length)}';
    }
    await refresh();
    return to;
  }

  Future<void> insertItem(LibraryItem item, String parent, int position) async {
    var path = item.path;
    if (libraryParent(path) != parent) path = await moveItem(item, parent);
    final books = await repo.notebooks(parent: parent),
        notes = await repo.entriesIn(parent);
    if (parent.isEmpty && notebook == null && (section == 'all' || section == 'quick')) {
      final rootPdfs = notes.where((e) => e.kind == EntryKind.pdf).toList();
      final rootOtherNotes =
          notes.where((e) => e.kind != EntryKind.pdf).toList();
      final bookAndPdfPaths = repo.orderOf('', [
        ...books.map((b) => b.name),
        ...rootPdfs.map((e) => e.relativePath),
      ]);
      final notePaths = repo.orderOf('', notes.map((e) => e.relativePath).toList());
      final activePaths = section == 'all' ? bookAndPdfPaths : notePaths;
      final before = activePaths.indexOf(path);
      if (libraryParent(item.path) == parent &&
          before >= 0 &&
          before < position) {
        position--;
      }
      activePaths.remove(path);
      activePaths.insert(position.clamp(0, activePaths.length), path);
      final trailingPaths = section == 'all'
          ? repo.orderOf('', rootOtherNotes.map((e) => e.relativePath).toList())
          : repo.orderOf('', books.map((b) => b.name).toList());
      final combined = <String>[
        ...activePaths,
        for (final p in trailingPaths)
          if (!activePaths.contains(p)) p,
      ];
      await repo.reorder('', combined);
      await refresh();
      return;
    }
    final siblings = _orderedSiblings(parent, [
      ...books.map(LibraryItem.book), ...notes.map(LibraryItem.note),
    ], parent == notebook ? currentMindMaps : const []);
    final paths = siblings.map((e) => e.path).toList();
    final before = paths.indexOf(path);
    if (libraryParent(item.path) == parent &&
        before >= 0 &&
        before < position) {
      position--;
    }
    paths.remove(path);
    paths.insert(position.clamp(0, paths.length), path);
    final byPath = {for (final e in siblings) e.path: e};
    final ordered = [for (final p in paths) byPath[p]!];
    await repo.reorder(parent, [for (final e in ordered) if (e.mindMap == null) e.path]);
    if (currentMindMaps.isNotEmpty) await _reading.remember(ordered);
    await refresh();
  }

  Future<void> setNotebookVisual(String notebook, VisualChoice choice) async {
    await repo.appearances.saveBook(notebook, choice);
    await refresh();
  }

  Future<void> setEntryVisual(String relative, VisualChoice choice) async {
    await repo.appearances.saveEntry(relative, choice);
    await refresh();
  }

  Future<void> trashNotebook(String name) async {
    await repo.trashNotebook(name);
    if (notebook == name) notebook = null;
    await refresh();
  }

  Future<void> trashEntry(EntryInfo entry) async {
    if (kindOf(entry.relativePath) == EntryKind.pdf) {
      try {
        final store = PdfReadingStore(repo);
        await store.archive(await store.entryIdFor(entry.relativePath));
      } catch (_) {
        /* the PDF must still be removable if its reading state is unreadable */
      }
    }
    await repo.trashEntry(entry.relativePath);
    await refresh();
  }

  Future<void> toggleStar(EntryInfo entry) async {
    await repo.toggleStar(entry);
    await refresh();
  }

  Future<String> moveEntry(EntryInfo entry, String notebook) async {
    final moved = await repo.moveEntry(entry.relativePath, notebook);
    await refresh();
    return moved;
  }

  Future<String> importFile(
    String notebook,
    String fileName,
    List<int> bytes,
  ) async {
    final relative = await repo.importBytes(
      notebook: notebook,
      fileName: fileName,
      bytes: bytes,
    );
    await refresh();
    return relative;
  }

  Future<void> useVault(String path) async {
    final directory = Directory(path);
    await directory.create(recursive: true);
    await useTree(DirectoryVaultFs(directory));
  }

  Future<void> useTree(VaultFs fs) async {
    _navigation++;
    repo = VaultRepository(fs);
    _reading = LibraryReadingOrder(fs);
    calendar.useVault(fs);
    allMindMaps = const [];
    currentMindMaps = const [];
    _childBookCounts = const {};
    _recentByBook = const {};
    _mindMapLoaded = false;
    _mindMapChangeToken = null;
    notebook = null;
    section = 'all';
    query = '';
    await refresh();
  }

  @override
  void dispose() {
    _disposed = true;
    _epoch++;
    calendar.dispose();
    super.dispose();
  }
}

class OpenDocument {
  const OpenDocument({
    required this.restricted,
    required this.reasons,
    required this.preview,
    this.bytes,
    this.docx,
  });

  final bool restricted;
  final List<String> reasons;
  final String preview;
  final List<int>? bytes;
  final DocxFile? docx;
}

Future<OpenDocument> inspectDocx(VaultRepository repo, String relative) async {
  final bytes = await repo.fs.readBytes(relative);
  final uint8 = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  final transferable = TransferableTypedData.fromList([uint8]);
  final docx = await Isolate.run(
    () => readDocx(transferable.materialize().asUint8List()),
  );
  return OpenDocument(
    restricted: docx.restricted,
    reasons: docx.reasons,
    preview: docx.preview,
    bytes: uint8,
    docx: docx,
  );
}

String chatTitle(String text) {
  final line = text.trim().split('\n').first.trim();
  if (line.isEmpty) return AppText.chat;
  return line.length > 24 ? '${line.substring(0, 24)}…' : line;
}

Future<void> saveChat(VaultRepository repo, Map<String, dynamic> chat) =>
    saveScopedChat(repo, const LegacyChatScope(), chat);

Future<List<Map<String, dynamic>>> loadChats(VaultRepository repo) =>
    loadScopedChats(repo, const LegacyChatScope());

String vaultFilePath(DirectoryVaultFs fs, String relative) =>
    fs.resolve(relative);

String notebookOf(String relative) => libraryParent(relative);
