import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../util/hash.dart';
import '../util/ids.dart';
import '../vault/vault_changes.dart';
import '../vault/vault_repository.dart';

/// Normalized rectangle (`0.0..1.0`) in top-left PDF visual page space.
@immutable
class PdfNormRect {
  const PdfNormRect({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  factory PdfNormRect.fromRect(Rect r) => PdfNormRect(
    left: r.left.clamp(0.0, 1.0),
    top: r.top.clamp(0.0, 1.0),
    right: r.right.clamp(0.0, 1.0),
    bottom: r.bottom.clamp(0.0, 1.0),
  );

  final double left;
  final double top;
  final double right;
  final double bottom;

  double get width => math.max(0.0, right - left);
  double get height => math.max(0.0, bottom - top);
  bool get isValid => right > left && bottom > top;

  Rect toRect() => Rect.fromLTRB(left, top, right, bottom);

  Rect toCanvasRect(Rect pageRect) => Rect.fromLTRB(
    pageRect.left + left * pageRect.width,
    pageRect.top + top * pageRect.height,
    pageRect.left + right * pageRect.width,
    pageRect.top + bottom * pageRect.height,
  );

  bool containsPoint(Offset p, {double pad = 0.0}) =>
      p.dx >= left - pad &&
      p.dx <= right + pad &&
      p.dy >= top - pad &&
      p.dy <= bottom + pad;

  Map<String, dynamic> toJson() => {
    'l': _r5(left),
    't': _r5(top),
    'r': _r5(right),
    'b': _r5(bottom),
  };

  static PdfNormRect? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final l = _num(raw['l']);
    final t = _num(raw['t']);
    final r = _num(raw['r']);
    final b = _num(raw['b']);
    if (l == null || t == null || r == null || b == null) return null;
    if (r <= l || b <= t) return null;
    return PdfNormRect(
      left: l.clamp(0.0, 1.0),
      top: t.clamp(0.0, 1.0),
      right: r.clamp(0.0, 1.0),
      bottom: b.clamp(0.0, 1.0),
    );
  }
}

/// Normalized point (`0.0..1.0`) for smooth freehand ink strokes.
@immutable
class PdfNormPoint {
  const PdfNormPoint(this.x, this.y, {this.pressure = 1.0});

  final double x;
  final double y;
  final double pressure;

  Offset toCanvasOffset(Rect pageRect) => Offset(
    pageRect.left + x * pageRect.width,
    pageRect.top + y * pageRect.height,
  );

  List<double> toJson() =>
      pressure == 1.0 ? [_r5(x), _r5(y)] : [_r5(x), _r5(y), _r5(pressure)];

  static PdfNormPoint? fromJson(Object? raw) {
    if (raw is List && raw.length >= 2) {
      final x = _num(raw[0]);
      final y = _num(raw[1]);
      if (x == null || y == null) return null;
      final p = raw.length >= 3 ? (_num(raw[2]) ?? 1.0) : 1.0;
      return PdfNormPoint(
        x.clamp(0.0, 1.0),
        y.clamp(0.0, 1.0),
        pressure: p.clamp(0.1, 2.0),
      );
    }
    return null;
  }
}

enum PdfMarkupKind { highlight, underline, squiggly, strikeout }

/// Highlight or line markup (`underline`, `squiggly`, `strikeout`) attached to
/// one or more normalized text rectangles, with optional rich annotation body
/// compatible with [AnnotationRichComposer] and [AnnotationBodyView].
@immutable
class PdfMarkupAnnotation {
  const PdfMarkupAnnotation({
    required this.id,
    required this.page,
    required this.kind,
    required this.rects,
    this.color = 'yellow',
    this.colorArgb,
    this.quote = '',
    this.comment = '',
    required this.created,
    this.updated,
  });

  final String id;
  final int page;
  final PdfMarkupKind kind;
  final List<PdfNormRect> rects;
  final String color;
  final int? colorArgb;
  final String quote;
  final String comment;
  final DateTime created;
  final DateTime? updated;

  PdfMarkupAnnotation copyWith({
    PdfMarkupKind? kind,
    List<PdfNormRect>? rects,
    String? color,
    int? colorArgb,
    String? quote,
    String? comment,
    DateTime? updated,
  }) => PdfMarkupAnnotation(
    id: id,
    page: page,
    kind: kind ?? this.kind,
    rects: rects ?? this.rects,
    color: color ?? this.color,
    colorArgb: colorArgb ?? this.colorArgb,
    quote: quote ?? this.quote,
    comment: comment ?? this.comment,
    created: created,
    updated: updated ?? DateTime.now(),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'page': page,
    'kind': kind.name,
    'rects': [for (final r in rects) r.toJson()],
    'color': color,
    if (colorArgb != null) 'colorArgb': colorArgb,
    if (quote.isNotEmpty) 'quote': quote,
    if (comment.isNotEmpty) 'comment': comment,
    'created': created.toIso8601String(),
    if (updated != null) 'updated': updated!.toIso8601String(),
  };

  static PdfMarkupAnnotation? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final page = raw['page'];
    if (id is! String || id.isEmpty || page is! int || page < 1) return null;
    final kindStr = '${raw['kind'] ?? 'highlight'}';
    final kind = PdfMarkupKind.values.firstWhere(
      (k) => k.name == kindStr,
      orElse: () => PdfMarkupKind.highlight,
    );
    final rects = <PdfNormRect>[
      if (raw['rects'] is List)
        for (final item in raw['rects'] as List) ?PdfNormRect.fromJson(item),
    ];
    if (rects.isEmpty) return null;
    return PdfMarkupAnnotation(
      id: id,
      page: page,
      kind: kind,
      rects: rects,
      color: raw['color'] is String ? raw['color'] as String : 'yellow',
      colorArgb: raw['colorArgb'] is int ? raw['colorArgb'] as int : null,
      quote: raw['quote'] is String ? raw['quote'] as String : '',
      comment: raw['comment'] is String ? raw['comment'] as String : '',
      created:
          DateTime.tryParse('${raw['created']}') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      updated: DateTime.tryParse('${raw['updated']}'),
    );
  }
}

/// Freehand ink stroke on a single PDF page.
@immutable
class PdfInkStroke {
  const PdfInkStroke({
    required this.id,
    required this.page,
    required this.points,
    this.colorArgb = 0xFF1D4ED8,
    this.strokeWidth = 0.0032,
    this.opacity = 1.0,
    this.isHighlighter = false,
    required this.created,
  });

  final String id;
  final int page;
  final List<PdfNormPoint> points;
  final int colorArgb;

  /// Width expressed as a fraction of page width (`~0.0015..0.025`).
  final double strokeWidth;
  final double opacity;
  final bool isHighlighter;
  final DateTime created;

  Map<String, dynamic> toJson() => {
    'id': id,
    'page': page,
    'points': [for (final p in points) p.toJson()],
    'colorArgb': colorArgb,
    'strokeWidth': _r5(strokeWidth),
    'opacity': _r5(opacity),
    if (isHighlighter) 'isHighlighter': true,
    'created': created.toIso8601String(),
  };

  static PdfInkStroke? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final page = raw['page'];
    if (id is! String || id.isEmpty || page is! int || page < 1) return null;
    final points = <PdfNormPoint>[
      if (raw['points'] is List)
        for (final pt in raw['points'] as List) ?PdfNormPoint.fromJson(pt),
    ];
    if (points.isEmpty) return null;
    return PdfInkStroke(
      id: id,
      page: page,
      points: points,
      colorArgb: raw['colorArgb'] is int ? raw['colorArgb'] as int : 0xFF1D4ED8,
      strokeWidth: (_num(raw['strokeWidth']) ?? 0.0032).clamp(0.0008, 0.05),
      opacity: (_num(raw['opacity']) ?? 1.0).clamp(0.1, 1.0),
      isHighlighter: raw['isHighlighter'] == true,
      created:
          DateTime.tryParse('${raw['created']}') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

/// Free-positioned text box annotation on a PDF page.
@immutable
class PdfTextBoxItem {
  const PdfTextBoxItem({
    required this.id,
    required this.page,
    required this.rect,
    required this.text,
    this.fontSizeRatio = 0.022,
    this.fontFamily = 'sans',
    this.colorArgb = 0xFF111827,
    this.backgroundArgb = 0xFFFDF8E7,
    this.bold = false,
    this.italic = false,
    required this.created,
    this.updated,
  });

  final String id;
  final int page;
  final PdfNormRect rect;
  final String text;

  /// Font size expressed relative to page width (`fontSize = ratio * pageWidth`).
  final double fontSizeRatio;
  final String fontFamily;
  final int colorArgb;

  /// `0` means transparent background.
  final int backgroundArgb;
  final bool bold;
  final bool italic;
  final DateTime created;
  final DateTime? updated;

  PdfTextBoxItem copyWith({
    PdfNormRect? rect,
    String? text,
    double? fontSizeRatio,
    String? fontFamily,
    int? colorArgb,
    int? backgroundArgb,
    bool? bold,
    bool? italic,
    DateTime? updated,
  }) => PdfTextBoxItem(
    id: id,
    page: page,
    rect: rect ?? this.rect,
    text: text ?? this.text,
    fontSizeRatio: fontSizeRatio ?? this.fontSizeRatio,
    fontFamily: fontFamily ?? this.fontFamily,
    colorArgb: colorArgb ?? this.colorArgb,
    backgroundArgb: backgroundArgb ?? this.backgroundArgb,
    bold: bold ?? this.bold,
    italic: italic ?? this.italic,
    created: created,
    updated: updated ?? DateTime.now(),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'page': page,
    'rect': rect.toJson(),
    'text': text,
    'fontSizeRatio': _r5(fontSizeRatio),
    if (fontFamily != 'sans') 'fontFamily': fontFamily,
    'colorArgb': colorArgb,
    'backgroundArgb': backgroundArgb,
    if (bold) 'bold': true,
    if (italic) 'italic': true,
    'created': created.toIso8601String(),
    if (updated != null) 'updated': updated!.toIso8601String(),
  };

  static PdfTextBoxItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final page = raw['page'];
    final rect = PdfNormRect.fromJson(raw['rect']);
    if (id is! String ||
        id.isEmpty ||
        page is! int ||
        page < 1 ||
        rect == null) {
      return null;
    }
    return PdfTextBoxItem(
      id: id,
      page: page,
      rect: rect,
      text: raw['text'] is String ? raw['text'] as String : '',
      fontSizeRatio: (_num(raw['fontSizeRatio']) ?? 0.022).clamp(0.008, 0.12),
      fontFamily: switch (raw['fontFamily']) {
        'serif' => 'serif',
        'monospace' => 'monospace',
        _ => 'sans',
      },
      colorArgb: raw['colorArgb'] is int ? raw['colorArgb'] as int : 0xFF111827,
      backgroundArgb: raw['backgroundArgb'] is int
          ? raw['backgroundArgb'] as int
          : 0xFFFDF8E7,
      bold: raw['bold'] == true,
      italic: raw['italic'] == true,
      created:
          DateTime.tryParse('${raw['created']}') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      updated: DateTime.tryParse('${raw['updated']}'),
    );
  }
}

/// Original PDF text replacement overlay: masks the source text bounding box
/// with a matched paper background and draws the edited text in place, both in
/// the live reader and when exported/burned into a PDF.
@immutable
class PdfTextEditItem {
  const PdfTextEditItem({
    required this.id,
    required this.page,
    required this.rect,
    required this.originalText,
    required this.editedText,
    this.fontSizeRatio = 0.019,
    this.colorArgb = 0xFF111111,
    this.coverColorArgb = 0xFFFFFFFF,
    this.bold = false,
    this.italic = false,
    required this.created,
    this.updated,
  });

  final String id;
  final int page;
  final PdfNormRect rect;
  final String originalText;
  final String editedText;
  final double fontSizeRatio;
  final int colorArgb;
  final int coverColorArgb;
  final bool bold;
  final bool italic;
  final DateTime created;
  final DateTime? updated;

  PdfTextEditItem copyWith({
    PdfNormRect? rect,
    String? editedText,
    double? fontSizeRatio,
    int? colorArgb,
    int? coverColorArgb,
    bool? bold,
    bool? italic,
    DateTime? updated,
  }) => PdfTextEditItem(
    id: id,
    page: page,
    rect: rect ?? this.rect,
    originalText: originalText,
    editedText: editedText ?? this.editedText,
    fontSizeRatio: fontSizeRatio ?? this.fontSizeRatio,
    colorArgb: colorArgb ?? this.colorArgb,
    coverColorArgb: coverColorArgb ?? this.coverColorArgb,
    bold: bold ?? this.bold,
    italic: italic ?? this.italic,
    created: created,
    updated: updated ?? DateTime.now(),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'page': page,
    'rect': rect.toJson(),
    'originalText': originalText,
    'editedText': editedText,
    'fontSizeRatio': _r5(fontSizeRatio),
    'colorArgb': colorArgb,
    'coverColorArgb': coverColorArgb,
    if (bold) 'bold': true,
    if (italic) 'italic': true,
    'created': created.toIso8601String(),
    if (updated != null) 'updated': updated!.toIso8601String(),
  };

  static PdfTextEditItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final page = raw['page'];
    final rect = PdfNormRect.fromJson(raw['rect']);
    if (id is! String ||
        id.isEmpty ||
        page is! int ||
        page < 1 ||
        rect == null) {
      return null;
    }
    return PdfTextEditItem(
      id: id,
      page: page,
      rect: rect,
      originalText: raw['originalText'] is String
          ? raw['originalText'] as String
          : '',
      editedText: raw['editedText'] is String
          ? raw['editedText'] as String
          : '',
      fontSizeRatio: (_num(raw['fontSizeRatio']) ?? 0.019).clamp(0.008, 0.12),
      colorArgb: raw['colorArgb'] is int ? raw['colorArgb'] as int : 0xFF111111,
      coverColorArgb: raw['coverColorArgb'] is int
          ? raw['coverColorArgb'] as int
          : 0xFFFFFFFF,
      bold: raw['bold'] == true,
      italic: raw['italic'] == true,
      created:
          DateTime.tryParse('${raw['created']}') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      updated: DateTime.tryParse('${raw['updated']}'),
    );
  }
}

/// Complete non-destructive edit/annotation document stored beside a PDF.
@immutable
class PdfEditDocument {
  const PdfEditDocument({
    required this.entryId,
    this.markups = const [],
    this.strokes = const [],
    this.textBoxes = const [],
    this.textEdits = const [],
    this.extra = const {},
    this.updated,
  });

  final String entryId;
  final List<PdfMarkupAnnotation> markups;
  final List<PdfInkStroke> strokes;
  final List<PdfTextBoxItem> textBoxes;
  final List<PdfTextEditItem> textEdits;
  final Map<String, dynamic> extra;
  final DateTime? updated;
  String? get sourceSha256 => switch (extra['sourceSha256']) {
    final String value => value,
    _ => null,
  };

  bool get isEmpty =>
      markups.isEmpty &&
      strokes.isEmpty &&
      textBoxes.isEmpty &&
      textEdits.isEmpty;

  int get totalItemCount =>
      markups.length + strokes.length + textBoxes.length + textEdits.length;

  bool pageHasEdits(int page) =>
      markups.any((e) => e.page == page) ||
      strokes.any((e) => e.page == page) ||
      textBoxes.any((e) => e.page == page) ||
      textEdits.any((e) => e.page == page);

  List<PdfMarkupAnnotation> markupsOn(int page) => [
    for (final m in markups)
      if (m.page == page) m,
  ];

  List<PdfInkStroke> strokesOn(int page) => [
    for (final s in strokes)
      if (s.page == page) s,
  ];

  List<PdfTextBoxItem> textBoxesOn(int page) => [
    for (final t in textBoxes)
      if (t.page == page) t,
  ];

  List<PdfTextEditItem> textEditsOn(int page) => [
    for (final e in textEdits)
      if (e.page == page) e,
  ];

  PdfEditDocument copyWith({
    List<PdfMarkupAnnotation>? markups,
    List<PdfInkStroke>? strokes,
    List<PdfTextBoxItem>? textBoxes,
    List<PdfTextEditItem>? textEdits,
    Map<String, dynamic>? extra,
    DateTime? updated,
  }) => PdfEditDocument(
    entryId: entryId,
    markups: markups ?? this.markups,
    strokes: strokes ?? this.strokes,
    textBoxes: textBoxes ?? this.textBoxes,
    textEdits: textEdits ?? this.textEdits,
    extra: extra ?? this.extra,
    updated: updated ?? DateTime.now(),
  );

  Map<String, dynamic> toJson() => {
    ...extra,
    'schema': 1,
    'kind': 'pdfEdits',
    'entryId': entryId,
    'markups': [for (final m in markups) m.toJson()],
    'strokes': [for (final s in strokes) s.toJson()],
    'textBoxes': [for (final t in textBoxes) t.toJson()],
    'textEdits': [for (final e in textEdits) e.toJson()],
    'updated': (updated ?? DateTime.now()).toIso8601String(),
  };

  static PdfEditDocument fromJson(Object? raw, {required String entryId}) {
    if (raw is! Map) {
      throw const FormatException('Invalid PDF edit metadata format.');
    }
    final schema = raw['schema'];
    if (schema != null && schema != 1) {
      throw const FormatException(
        'Unknown future PDF edit schema. Original file is preserved.',
      );
    }
    return PdfEditDocument(
      entryId: entryId,
      markups: [
        if (raw['markups'] is List)
          for (final item in raw['markups'] as List)
            ?PdfMarkupAnnotation.fromJson(item),
      ],
      strokes: [
        if (raw['strokes'] is List)
          for (final item in raw['strokes'] as List)
            ?PdfInkStroke.fromJson(item),
      ],
      textBoxes: [
        if (raw['textBoxes'] is List)
          for (final item in raw['textBoxes'] as List)
            ?PdfTextBoxItem.fromJson(item),
      ],
      textEdits: [
        if (raw['textEdits'] is List)
          for (final item in raw['textEdits'] as List)
            ?PdfTextEditItem.fromJson(item),
      ],
      updated: DateTime.tryParse('${raw['updated']}'),
      extra: {
        for (final entry in raw.entries)
          if (!_knownKeys.contains(entry.key)) '${entry.key}': entry.value,
      },
    );
  }

  static const _knownKeys = {
    'schema',
    'kind',
    'entryId',
    'markups',
    'strokes',
    'textBoxes',
    'textEdits',
    'updated',
  };
}

/// Companion store for PDF edits under `.recording/pdf/<entryId>.edits.json`.
/// Refuses to overwrite unrecognized future schema versions.
class PdfEditStore {
  PdfEditStore(this.repo);

  final VaultRepository repo;
  static const root = '.recording/pdf';

  String pathFor(String entryId) => '$root/$entryId.edits.json';

  Future<({PdfEditDocument doc, bool protectedFuture})> read(
    String entryId,
  ) async {
    final path = pathFor(entryId);
    if (!await repo.fs.exists(path)) {
      return (doc: PdfEditDocument(entryId: entryId), protectedFuture: false);
    }
    try {
      final decoded = jsonDecode(await repo.fs.readString(path));
      return (
        doc: PdfEditDocument.fromJson(decoded, entryId: entryId),
        protectedFuture: false,
      );
    } on FormatException {
      return (doc: PdfEditDocument(entryId: entryId), protectedFuture: true);
    } catch (_) {
      return (doc: PdfEditDocument(entryId: entryId), protectedFuture: true);
    }
  }

  static final _writes = <(String, String), Future<void>>{};

  Future<PdfEditDocument> save(PdfEditDocument doc, {PdfEditDocument? base}) {
    final path = pathFor(doc.entryId);
    final key = (repo.fs.label, path);
    final previous = _writes[key] ?? Future<void>.value();
    final operation = previous.then((_) => _save(path, doc, base));
    final tail = operation.then<void>((_) {}, onError: (Object _) {});
    _writes[key] = tail;
    unawaited(
      tail.whenComplete(() {
        if (identical(_writes[key], tail)) _writes.remove(key);
      }),
    );
    return operation;
  }

  Future<PdfEditDocument> _save(
    String path,
    PdfEditDocument doc,
    PdfEditDocument? base,
  ) async {
    var result = doc;
    if (await repo.fs.exists(path)) {
      final current = PdfEditDocument.fromJson(
        jsonDecode(await repo.fs.readString(path)),
        entryId: doc.entryId,
      );
      if (doc.sourceSha256 != null &&
          current.sourceSha256 != null &&
          doc.sourceSha256 != current.sourceSha256) {
        throw StateError('The PDF source has changed.');
      }
      if (base != null) {
        final merged = _merge(base, doc, current);
        if (merged == null) {
          final payload = jsonEncode(doc.toJson());
          final version = sha256Text(payload).substring(0, 16);
          const directory = '$root/conflicts';
          final recovery = '$directory/${doc.entryId}-$version.edits.json';
          await repo.fs.ensureDir(directory);
          await repo.fs.writeStringAtomic(recovery, payload);
          VaultChanges.bump(repo.fs);
          throw StateError(
            'Concurrent PDF edits. Your version is saved at $recovery.',
          );
        }
        result = merged;
      }
    }
    await repo.fs.ensureDir(root);
    await repo.fs.writeStringAtomic(path, jsonEncode(result.toJson()));
    VaultChanges.bump(repo.fs);
    return result;
  }

  static PdfEditDocument? _merge(
    PdfEditDocument base,
    PdfEditDocument edited,
    PdfEditDocument current,
  ) {
    var conflict = false;
    List<T> mergeItems<T>(
      List<T> before,
      List<T> local,
      List<T> incoming,
      String Function(T) id,
      Map<String, dynamic> Function(T) encode,
    ) {
      final old = {for (final item in before) id(item): item};
      final ours = {for (final item in local) id(item): item};
      final theirs = {for (final item in incoming) id(item): item};
      String? json(T? item) => item == null ? null : jsonEncode(encode(item));
      final result = <T>[];
      for (final key in {...ours.keys, ...theirs.keys, ...old.keys}) {
        final was = json(old[key]);
        final proposed = json(ours[key]);
        final external = json(theirs[key]);
        if (proposed == was) {
          if (theirs[key] case final item?) result.add(item);
        } else if (external == was || external == proposed) {
          if (ours[key] case final item?) result.add(item);
        } else {
          conflict = true;
        }
      }
      return result;
    }

    final result = edited.copyWith(
      markups: mergeItems(
        base.markups,
        edited.markups,
        current.markups,
        (e) => e.id,
        (e) => e.toJson(),
      ),
      strokes: mergeItems(
        base.strokes,
        edited.strokes,
        current.strokes,
        (e) => e.id,
        (e) => e.toJson(),
      ),
      textBoxes: mergeItems(
        base.textBoxes,
        edited.textBoxes,
        current.textBoxes,
        (e) => e.id,
        (e) => e.toJson(),
      ),
      textEdits: mergeItems(
        base.textEdits,
        edited.textEdits,
        current.textEdits,
        (e) => e.id,
        (e) => e.toJson(),
      ),
      extra: {
        ...edited.extra,
        ...current.extra,
        if (edited.sourceSha256 != null) 'sourceSha256': edited.sourceSha256,
      },
    );
    return conflict ? null : result;
  }
}

/// Active editing tool mode in the PDF reader.
enum PdfEditorTool {
  read,
  highlight,
  underline,
  squiggly,
  strikeout,
  ink,
  inkHighlighter,
  textBox,
  editOriginal,
  eraser,
}

/// Stateful controller managing PDF edits, undo/redo history, eraser hit-testing,
/// and debounced atomic persistence.
class PdfEditController extends ChangeNotifier {
  PdfEditController({
    required this.store,
    required this.entryId,
    PdfEditDocument? initial,
    this.protectedFuture = false,
    this.sourceSha256,
  }) : _doc = initial ?? PdfEditDocument(entryId: entryId) {
    _savedLocal = _doc;
  }

  final PdfEditStore store;
  final String entryId;
  final bool protectedFuture;
  final String? sourceSha256;

  static const int maxHistoryDepth = 80;

  PdfEditDocument _doc;
  late PdfEditDocument _savedLocal;
  PdfEditDocument? _queuedDoc;
  Object? saveError;
  final List<PdfEditDocument> _undoStack = <PdfEditDocument>[];
  final List<PdfEditDocument> _redoStack = <PdfEditDocument>[];
  bool _dirty = false;
  int _pendingSaves = 0;
  bool _disposed = false;
  Timer? _saveTimer;
  Future<void> _saveQueue = Future.value();

  /// Active eraser batch snapshot so one continuous drag = one undo step.
  PdfEditDocument? _eraserBatchBefore;
  bool _eraserBatchChanged = false;

  PdfEditDocument get doc => _doc;
  bool get dirty => _dirty;
  bool get saving => _pendingSaves > 0;
  bool get canUndo => _undoStack.isNotEmpty;
  bool get canRedo => _redoStack.isNotEmpty;

  void _commit(PdfEditDocument next, {bool recordHistory = true}) {
    if (protectedFuture) return;
    if (recordHistory) {
      _undoStack.add(_doc);
      if (_undoStack.length > maxHistoryDepth) {
        _undoStack.removeAt(0);
      }
      _redoStack.clear();
    }
    _doc = next;
    _dirty = true;
    notifyListeners();
    _scheduleSave();
  }

  void undo() {
    if (_undoStack.isEmpty) return;
    _redoStack.add(_doc);
    _doc = _undoStack.removeLast();
    _dirty = true;
    notifyListeners();
    _scheduleSave();
  }

  void redo() {
    if (_redoStack.isEmpty) return;
    _undoStack.add(_doc);
    _doc = _redoStack.removeLast();
    _dirty = true;
    notifyListeners();
    _scheduleSave();
  }

  PdfMarkupAnnotation addMarkup({
    required int page,
    required PdfMarkupKind kind,
    required List<PdfNormRect> rects,
    String color = 'yellow',
    int? colorArgb,
    String quote = '',
    String comment = '',
  }) {
    final item = PdfMarkupAnnotation(
      id: newId(),
      page: page,
      kind: kind,
      rects: rects,
      color: color,
      colorArgb: colorArgb,
      quote: quote,
      comment: comment,
      created: DateTime.now(),
    );
    _commit(_doc.copyWith(markups: [..._doc.markups, item]));
    return item;
  }

  void updateMarkup(
    String id, {
    String? comment,
    String? color,
    int? colorArgb,
    PdfMarkupKind? kind,
  }) {
    final idx = _doc.markups.indexWhere((m) => m.id == id);
    if (idx < 0) return;
    final list = List<PdfMarkupAnnotation>.of(_doc.markups);
    list[idx] = list[idx].copyWith(
      comment: comment,
      color: color,
      colorArgb: colorArgb,
      kind: kind,
    );
    _commit(_doc.copyWith(markups: list));
  }

  void removeMarkup(String id) {
    final list = _doc.markups.where((m) => m.id != id).toList();
    if (list.length == _doc.markups.length) return;
    _commit(_doc.copyWith(markups: list));
  }

  PdfInkStroke addStroke({
    required int page,
    required List<PdfNormPoint> points,
    required int colorArgb,
    required double strokeWidth,
    double opacity = 1.0,
    bool isHighlighter = false,
  }) {
    final item = PdfInkStroke(
      id: newId(),
      page: page,
      points: points,
      colorArgb: colorArgb,
      strokeWidth: strokeWidth,
      opacity: opacity,
      isHighlighter: isHighlighter,
      created: DateTime.now(),
    );
    _commit(_doc.copyWith(strokes: [..._doc.strokes, item]));
    return item;
  }

  void removeStroke(String id) {
    final list = _doc.strokes.where((s) => s.id != id).toList();
    if (list.length == _doc.strokes.length) return;
    _commit(_doc.copyWith(strokes: list));
  }

  PdfTextBoxItem addTextBox({
    required int page,
    required PdfNormRect rect,
    required String text,
    double fontSizeRatio = 0.022,
    String fontFamily = 'sans',
    int colorArgb = 0xFF111827,
    int backgroundArgb = 0xFFFDF8E7,
    bool bold = false,
    bool italic = false,
  }) {
    final item = PdfTextBoxItem(
      id: newId(),
      page: page,
      rect: rect,
      text: text,
      fontSizeRatio: fontSizeRatio,
      fontFamily: fontFamily,
      colorArgb: colorArgb,
      backgroundArgb: backgroundArgb,
      bold: bold,
      italic: italic,
      created: DateTime.now(),
    );
    _commit(_doc.copyWith(textBoxes: [..._doc.textBoxes, item]));
    return item;
  }

  void updateTextBox(
    String id, {
    PdfNormRect? rect,
    String? text,
    double? fontSizeRatio,
    String? fontFamily,
    int? colorArgb,
    int? backgroundArgb,
    bool? bold,
    bool? italic,
    bool recordHistory = true,
  }) {
    final idx = _doc.textBoxes.indexWhere((t) => t.id == id);
    if (idx < 0) return;
    final list = List<PdfTextBoxItem>.of(_doc.textBoxes);
    list[idx] = list[idx].copyWith(
      rect: rect,
      text: text,
      fontSizeRatio: fontSizeRatio,
      fontFamily: fontFamily,
      colorArgb: colorArgb,
      backgroundArgb: backgroundArgb,
      bold: bold,
      italic: italic,
    );
    _commit(_doc.copyWith(textBoxes: list), recordHistory: recordHistory);
  }

  void removeTextBox(String id) {
    final list = _doc.textBoxes.where((t) => t.id != id).toList();
    if (list.length == _doc.textBoxes.length) return;
    _commit(_doc.copyWith(textBoxes: list));
  }

  PdfTextEditItem upsertTextEdit({
    String? id,
    required int page,
    required PdfNormRect rect,
    required String originalText,
    required String editedText,
    double fontSizeRatio = 0.019,
    int colorArgb = 0xFF111111,
    int coverColorArgb = 0xFFFFFFFF,
    bool bold = false,
    bool italic = false,
  }) {
    final list = List<PdfTextEditItem>.of(_doc.textEdits);
    final existingIdx = id == null ? -1 : list.indexWhere((e) => e.id == id);
    if (existingIdx >= 0) {
      final updated = list[existingIdx].copyWith(
        rect: rect,
        editedText: editedText,
        fontSizeRatio: fontSizeRatio,
        colorArgb: colorArgb,
        coverColorArgb: coverColorArgb,
        bold: bold,
        italic: italic,
      );
      list[existingIdx] = updated;
      _commit(_doc.copyWith(textEdits: list));
      return updated;
    }
    final created = PdfTextEditItem(
      id: newId(),
      page: page,
      rect: rect,
      originalText: originalText,
      editedText: editedText,
      fontSizeRatio: fontSizeRatio,
      colorArgb: colorArgb,
      coverColorArgb: coverColorArgb,
      bold: bold,
      italic: italic,
      created: DateTime.now(),
    );
    list.add(created);
    _commit(_doc.copyWith(textEdits: list));
    return created;
  }

  void removeTextEdit(String id) {
    final list = _doc.textEdits.where((e) => e.id != id).toList();
    if (list.length == _doc.textEdits.length) return;
    _commit(_doc.copyWith(textEdits: list));
  }

  void beginEraseGesture() {
    if (protectedFuture) return;
    _eraserBatchBefore = _doc;
    _eraserBatchChanged = false;
  }

  /// Erases any stroke, markup, text box, or text edit hit near [normPoint] on
  /// [page]. Returns true if at least one item was removed.
  bool eraseAt(int page, Offset normPoint, {double radius = 0.02}) {
    if (protectedFuture) return false;
    final strokes = _doc.strokes.where((s) {
      if (s.page != page) return true;
      return !_strokeHitsPoint(s, normPoint, radius + s.strokeWidth * 0.6);
    }).toList();

    final markups = _doc.markups.where((m) {
      if (m.page != page) return true;
      return !m.rects.any((r) => r.containsPoint(normPoint, pad: radius * 0.5));
    }).toList();

    final textBoxes = _doc.textBoxes.where((t) {
      if (t.page != page) return true;
      return !t.rect.containsPoint(normPoint, pad: radius * 0.35);
    }).toList();

    final textEdits = _doc.textEdits.where((e) {
      if (e.page != page) return true;
      return !e.rect.containsPoint(normPoint, pad: radius * 0.35);
    }).toList();

    final changed =
        strokes.length != _doc.strokes.length ||
        markups.length != _doc.markups.length ||
        textBoxes.length != _doc.textBoxes.length ||
        textEdits.length != _doc.textEdits.length;
    if (!changed) return false;

    final next = _doc.copyWith(
      strokes: strokes,
      markups: markups,
      textBoxes: textBoxes,
      textEdits: textEdits,
    );
    if (_eraserBatchBefore != null) {
      _eraserBatchChanged = true;
      _doc = next;
      _dirty = true;
      notifyListeners();
    } else {
      _commit(next);
    }
    return true;
  }

  void endEraseGesture() {
    final before = _eraserBatchBefore;
    final changed = _eraserBatchChanged;
    _eraserBatchBefore = null;
    _eraserBatchChanged = false;
    if (before != null && changed) {
      _undoStack.add(before);
      if (_undoStack.length > maxHistoryDepth) {
        _undoStack.removeAt(0);
      }
      _redoStack.clear();
      _scheduleSave();
      notifyListeners();
    }
  }

  static bool _strokeHitsPoint(PdfInkStroke stroke, Offset pt, double radius) {
    final pts = stroke.points;
    if (pts.isEmpty) return false;
    final r2 = radius * radius;
    if (pts.length == 1) {
      final dx = pts.first.x - pt.dx;
      final dy = pts.first.y - pt.dy;
      return dx * dx + dy * dy <= r2;
    }
    for (var i = 0; i < pts.length - 1; i++) {
      final a = Offset(pts[i].x, pts[i].y);
      final b = Offset(pts[i + 1].x, pts[i + 1].y);
      if (_distSqToSegment(pt, a, b) <= r2) return true;
    }
    return false;
  }

  static double _distSqToSegment(Offset p, Offset a, Offset b) {
    final abx = b.dx - a.dx;
    final aby = b.dy - a.dy;
    final lenSq = abx * abx + aby * aby;
    if (lenSq <= 1e-12) {
      final dx = p.dx - a.dx;
      final dy = p.dy - a.dy;
      return dx * dx + dy * dy;
    }
    final t = (((p.dx - a.dx) * abx + (p.dy - a.dy) * aby) / lenSq).clamp(
      0.0,
      1.0,
    );
    final projX = a.dx + t * abx;
    final projY = a.dy + t * aby;
    final dx = p.dx - projX;
    final dy = p.dy - projY;
    return dx * dx + dy * dy;
  }

  void _scheduleSave() {
    if (protectedFuture) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 140), saveInBackground);
  }

  void saveInBackground() {
    unawaited(saveNow().catchError((Object _) {}));
  }

  Future<void> saveNow() {
    if (protectedFuture || !_dirty) return _saveQueue;
    _saveTimer?.cancel();
    final snapshot = _doc;
    if (identical(snapshot, _queuedDoc)) return _saveQueue;
    _queuedDoc = snapshot;
    _pendingSaves++;
    final previous = _saveQueue;
    _saveQueue = () async {
      try {
        await previous;
      } catch (_) {}
      try {
        final content = sourceSha256 == null
            ? snapshot
            : snapshot.copyWith(
                extra: {...snapshot.extra, 'sourceSha256': sourceSha256},
              );
        final saved = await store.save(content, base: _savedLocal);
        final mergedExternal =
            jsonEncode(saved.toJson()..remove('updated')) !=
            jsonEncode(content.toJson()..remove('updated'));
        _savedLocal = snapshot;
        saveError = null;
        if (identical(_doc, snapshot)) {
          _doc = saved;
          _savedLocal = saved;
          _dirty = false;
          if (mergedExternal) {
            _undoStack.clear();
            _redoStack.clear();
          }
        }
      } catch (error) {
        saveError = error;
        rethrow;
      } finally {
        _pendingSaves--;
        if (identical(_queuedDoc, snapshot)) _queuedDoc = null;
        if (!_disposed) notifyListeners();
      }
    }();
    return _saveQueue;
  }

  @override
  void dispose() {
    endEraseGesture();
    _disposed = true;
    _saveTimer?.cancel();
    saveInBackground();
    super.dispose();
  }
}

double _r5(double v) => double.parse(v.toStringAsFixed(5));
double? _num(Object? v) => v is num ? v.toDouble() : double.tryParse('$v');
