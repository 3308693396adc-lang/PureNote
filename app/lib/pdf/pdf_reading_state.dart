import 'dart:convert';

import '../util/hash.dart';
import '../util/ids.dart';
import '../vault/vault_changes.dart';
import '../vault/vault_fs.dart';
import '../vault/vault_repository.dart';

/// Per-PDF reading state. It is stored beside the vault metadata, keyed by the
/// PDF's stable tree id, so it survives restarts, Book moves and renames and
/// is shared by every AI project that uses the same textbook.
class PdfBookmark {
  const PdfBookmark({
    required this.id,
    required this.page,
    required this.label,
    required this.created,
  });

  final String id;
  final int page;
  final String label;
  final DateTime created;

  Map<String, dynamic> toJson() => {
    'id': id,
    'page': page,
    'label': label,
    'created': created.toIso8601String(),
  };

  static PdfBookmark? fromJson(Object? value) {
    if (value is! Map) return null;
    final page = value['page'];
    final id = value['id'];
    if (page is! int || page < 1 || id is! String || id.isEmpty) return null;
    return PdfBookmark(
      id: id,
      page: page,
      label: value['label'] is String
          ? value['label'] as String
          : "Page $page",
      created:
          DateTime.tryParse('${value['created']}') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

/// A reader mark with an optional note. Marks never alter the PDF itself.
class PdfMark {
  const PdfMark({
    required this.id,
    required this.page,
    required this.note,
    required this.created,
    this.color = 'yellow',
  });

  final String id;
  final int page;
  final String note;
  final DateTime created;
  final String color;

  Map<String, dynamic> toJson() => {
    'id': id,
    'page': page,
    'note': note,
    'color': color,
    'created': created.toIso8601String(),
  };

  static PdfMark? fromJson(Object? value) {
    if (value is! Map) return null;
    final page = value['page'];
    final id = value['id'];
    if (page is! int || page < 1 || id is! String || id.isEmpty) return null;
    return PdfMark(
      id: id,
      page: page,
      note: value['note'] is String ? value['note'] as String : '',
      created:
          DateTime.tryParse('${value['created']}') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      color: value['color'] is String ? value['color'] as String : 'yellow',
    );
  }
}

class PdfReadingState {
  const PdfReadingState({
    required this.entryId,
    required this.file,
    required this.bookPath,
    this.bookId = '',
    this.totalPages = 0,
    this.page = 1,
    this.bookmarks = const [],
    this.marks = const [],
    this.updated,
    this.extra = const {},
  });

  final String entryId;
  final String file;
  final String bookPath;
  final String bookId;
  final int totalPages;
  final int page;
  final List<PdfBookmark> bookmarks;
  final List<PdfMark> marks;
  final DateTime? updated;
  final Map<String, dynamic> extra;

  String get title => file.split('/').last;

  /// Clamps a stored page to the actual document so a changed file can never
  /// open beyond its end.
  int pageFor(int actualTotal) {
    final max = actualTotal < 1 ? 1 : actualTotal;
    return page.clamp(1, max);
  }

  PdfReadingState copyWith({
    String? file,
    String? bookPath,
    String? bookId,
    int? totalPages,
    int? page,
    List<PdfBookmark>? bookmarks,
    List<PdfMark>? marks,
    Map<String, dynamic>? extra,
  }) => PdfReadingState(
    entryId: entryId,
    file: file ?? this.file,
    bookPath: bookPath ?? this.bookPath,
    bookId: bookId ?? this.bookId,
    totalPages: totalPages ?? this.totalPages,
    page: page ?? this.page,
    bookmarks: bookmarks ?? this.bookmarks,
    marks: marks ?? this.marks,
    updated: DateTime.now(),
    extra: extra ?? this.extra,
  );

  Map<String, dynamic> toJson() => {
    ...extra,
    'schema': 1,
    'kind': 'pdfReading',
    'entryId': entryId,
    'file': file,
    'bookPath': bookPath,
    'bookId': bookId,
    'totalPages': totalPages,
    'page': page,
    'bookmarks': [for (final item in bookmarks) item.toJson()],
    'marks': [for (final item in marks) item.toJson()],
    'updated': (updated ?? DateTime.now()).toIso8601String(),
  };

  static PdfReadingState? fromJson(Object? value, {required String entryId}) {
    if (value is! Map) return null;
    final schema = value['schema'];
    if (schema != null && schema != 1) return null;
    final file = value['file'];
    if (file is! String || file.isEmpty) return null;
    String text(Object? raw, String fallback) => raw is String ? raw : fallback;
    final page = value['page'];
    return PdfReadingState(
      entryId: entryId,
      file: file,
      bookPath: text(value['bookPath'], ''),
      bookId: text(value['bookId'], ''),
      totalPages: value['totalPages'] is int && (value['totalPages'] as int) > 0
          ? value['totalPages'] as int
          : 0,
      page: page is int && page > 0 ? page : 1,
      bookmarks: [
        for (final item
            in (value['bookmarks'] is List
                ? value['bookmarks'] as List
                : const []))
          ?PdfBookmark.fromJson(item),
      ],
      marks: [
        for (final item
            in (value['marks'] is List ? value['marks'] as List : const []))
          ?PdfMark.fromJson(item),
      ],
      updated: DateTime.tryParse('${value['updated']}'),
      extra: {
        for (final entry in value.entries)
          if (!_known.contains(entry.key)) entry.key: entry.value,
      },
    );
  }

  static const _known = {
    'schema',
    'kind',
    'entryId',
    'file',
    'bookPath',
    'bookId',
    'totalPages',
    'page',
    'bookmarks',
    'marks',
    'updated',
  };
}

class PdfReadingStore {
  PdfReadingStore(this.repo);

  final VaultRepository repo;

  static const root = '.recording/pdf';

  /// Stable id for a PDF entry. Its tree id follows moves; if the tree does
  /// not know the file (imported outside the app), a content-path hash keeps
  /// the state stable until the next index refresh.
  Future<String> entryIdFor(String relativePath) async {
    final normalized = normalizeVaultRelative(relativePath);
    try {
      await repo.ensureIndex();
      final found = repo.tree.id(normalized);
      if (repo.tree.dirty) await repo.tree.save();
      return found;
    } catch (_) {
      /* fall through to the deterministic id */
    }
    return 'pdf_${sha256Text(normalized).substring(0, 24)}';
  }

  String pathFor(String entryId) => '$root/$entryId.json';

  static final _writes = <(String, String), Future<void>>{};
  static final _inFlight = <(String, String), PdfReadingState>{};

  Future<PdfReadingState?> read(String entryId) async {
    final path = pathFor(entryId);
    final inflight = _inFlight[(repo.fs.label, path)];
    if (inflight != null) return inflight;
    if (!await repo.fs.exists(path)) return null;
    try {
      return PdfReadingState.fromJson(
        jsonDecode(await repo.fs.readString(path)),
        entryId: entryId,
      );
    } catch (_) {
      return null;
    }
  }

  Future<PdfReadingState> save(PdfReadingState state) {
    final path = pathFor(state.entryId);
    final key = (repo.fs.label, path);
    final next = PdfReadingState(
      entryId: state.entryId,
      file: state.file,
      bookPath: state.bookPath,
      bookId: state.bookId,
      totalPages: state.totalPages,
      page: state.page,
      bookmarks: state.bookmarks,
      marks: state.marks,
      updated: state.updated ?? DateTime.now(),
      extra: state.extra,
    );
    _inFlight[key] = next;
    final previous = _writes[key] ?? Future<void>.value();
    final operation = previous
        .catchError((Object _) {})
        .then((_) => _saveUnlocked(path, next));
    final tail = operation.then<void>((_) {}, onError: (Object _) {});
    _writes[key] = tail;
    tail.whenComplete(() {
      if (identical(_writes[key], tail)) {
        _writes.remove(key);
        if (identical(_inFlight[key], next)) {
          _inFlight.remove(key);
        }
      }
    });
    return operation;
  }

  Future<PdfReadingState> _saveUnlocked(
    String path,
    PdfReadingState next,
  ) async {
    await repo.fs.ensureDir(root);
    await repo.fs.writeStringAtomic(path, jsonEncode(next.toJson()));
    VaultChanges.bump(repo.fs);
    return next;
  }

  /// Keeps reading state attached when the PDF is moved. The entry id travels
  /// with the tree, so only the displayed paths need to change.
  Future<void> relocate(
    String entryId,
    String newFile,
    String newBookPath,
  ) async {
    final state = await read(entryId);
    if (state == null) return;
    await save(
      state.copyWith(file: newFile, bookPath: newBookPath, extra: state.extra),
    );
  }

  Future<void> archive(String entryId) async {
    final path = pathFor(entryId);
    _inFlight.remove((repo.fs.label, path));
    if (!await repo.fs.exists(path)) return;
    await repo.fs.ensureDir('.recording/trash/pdf');
    await repo.fs.move(path, '.recording/trash/pdf/$entryId-${newId()}.json');
    VaultChanges.bump(repo.fs);
  }
}
