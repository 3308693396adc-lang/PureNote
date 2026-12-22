import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import '../scan/local_ocr_engine.dart';
import '../scan/ocr_layout_formatter.dart';
import '../scan/scan_service.dart';
import '../vault/vault_repository.dart';

/// A text selection resolved from OCR line/word boxes on a scanned PDF page.
class PdfOcrSelection {
  const PdfOcrSelection({
    required this.pageNumber,
    required this.text,
    required this.normalizedRects,
  });

  final int pageNumber;
  final String text;
  final List<Rect> normalizedRects;

  bool get isEmpty => text.trim().isEmpty || normalizedRects.isEmpty;
  bool get isNotEmpty => !isEmpty;
}

/// A search hit inside an OCR-recognized scanned PDF page.
class PdfOcrSearchMatch {
  const PdfOcrSearchMatch({
    required this.pageNumber,
    required this.snippet,
    required this.normalizedRects,
  });

  final int pageNumber;
  final String snippet;
  final List<Rect> normalizedRects;
}

/// Background, non-blocking PDF OCR manager reusing [LocalPdfOcrEngine] and its
/// `.recording/cache/ocr-boxes/<hash>/p_<page>.json` disk cache.
///
/// - Never blocks reading, editing, or vault sync.
/// - Automatically detects scanned (no-text-layer) pages and schedules current
///   + adjacent page OCR with priority.
/// - Supports full-document background OCR with pause/resume/cancel.
/// - Provides word-level text selection, copying, and search across scanned pages.
class PdfOcrController extends ChangeNotifier {
  PdfOcrController({
    required this.repo,
    required this.pdfPath,
    LocalPdfOcrEngine? engine,
  }) : _engine = engine ?? LocalPdfOcrEngine(repo);

  final VaultRepository repo;
  final String pdfPath;
  final LocalPdfOcrEngine _engine;

  PdfDocument? _document;
  bool _disposed = false;
  bool _paused = false;
  bool _runningQueue = false;
  bool _fullScanRunning = false;
  int _fullScanNext = 1;
  int _fullScanRemaining = 0;
  int? _activePage;
  String? _lastError;

  /// Cached OCR line boxes per 1-based page number.
  final Map<int, List<OcrLineBox>> _pageBoxes = <int, List<OcrLineBox>>{};

  /// Pages confirmed to have an embedded native text layer (no OCR needed).
  final Set<int> _nativeTextPages = <int>{};

  /// Pages confirmed to be scanned/image-only (little or no native text).
  final Set<int> _scannedPages = <int>{};

  /// Pages where OCR ran and yielded no text (e.g. blank or purely illustrative).
  final Set<int> _emptyOcrPages = <int>{};

  final List<int> _priorityQueue = <int>[];
  final List<int> _backgroundQueue = <int>[];

  int get totalPages => _document?.pages.length ?? 0;
  int get recognizedPageCount => _pageBoxes.length;
  int? get activePage => _activePage;
  bool get isProcessing => _activePage != null;
  bool get isFullScanRunning => _fullScanRunning;
  bool get isPaused => _paused;
  String? get lastError => _lastError;

  bool isScannedPage(int page) => _scannedPages.contains(page);
  bool hasOcrBoxes(int page) => (_pageBoxes[page]?.isNotEmpty ?? false);
  List<OcrLineBox> boxesForPage(int page) => _pageBoxes[page] ?? const [];

  /// Returns the layout-reconstructed Markdown text for [page] (headings,
  /// lists, tables, merged wrapped lines, dividers).
  String pageFormattedMarkdown(int page) {
    final boxes = _pageBoxes[page];
    if (boxes == null || boxes.isEmpty) return '';
    final formatted = formatOcrLinesToMarkdown(boxes).trim();
    return formatted.isNotEmpty ? formatted : pageRawText(page);
  }

  /// Returns the raw line-by-line OCR text for [page] without Markdown markup.
  String pageRawText(int page) {
    final boxes = _pageBoxes[page];
    if (boxes == null || boxes.isEmpty) return '';
    return boxes.map((b) => b.text).join('\n').trim();
  }

  String pageText(int page, {bool preserveFormatting = true}) {
    if (preserveFormatting) return pageFormattedMarkdown(page);
    return pageRawText(page);
  }

  /// Builds a combined formatted Markdown export for all currently recognized
  /// pages, ordered by page number.
  String allRecognizedMarkdown() {
    final pages = _pageBoxes.keys.toList()..sort();
    final parts = <String>[];
    for (final page in pages) {
      final md = pageFormattedMarkdown(page);
      if (md.isEmpty) continue;
      parts.add('<!-- Page $page -->\n$md');
    }
    return parts.join('\n\n---\n\n').trim();
  }

  /// Attaches the reader's [PdfDocument] and warms the in-memory map from any
  /// existing `.recording/cache/ocr-boxes/` files without running OCR yet.
  Future<void> attachDocument(PdfDocument document) async {
    _document = document;
    final cached = await _engine.loadAllCachedPageBoxes(pdfPath);
    if (_disposed) return;
    if (cached.isNotEmpty) {
      _pageBoxes.addAll(cached);
      _scannedPages.addAll(cached.keys);
      notifyListeners();
    }
  }

  /// Non-blocking check for [page]. If the page has no native text layer, loads
  /// cached OCR boxes or schedules background recognition for [page] (high
  /// priority) and `page + 1` (low priority prefetch).
  Future<void> onPageVisible(int page) async {
    final doc = _document;
    if (_disposed || doc == null || page < 1 || page > doc.pages.length) return;

    if (_pageBoxes.containsKey(page)) {
      _schedulePrefetch(page + 1);
      return;
    }

    // Load disk cache first (fast, zero OCR cost).
    final cached = await _engine.loadCachedPageBoxes(pdfPath, page);
    if (_disposed) return;
    if (cached.isNotEmpty) {
      _pageBoxes[page] = cached;
      _scannedPages.add(page);
      notifyListeners();
      _schedulePrefetch(page + 1);
      return;
    }

    final hasNative = await _pageHasNativeText(doc, page);
    if (_disposed) return;
    if (hasNative) {
      _nativeTextPages.add(page);
      return;
    }
    _scannedPages.add(page);
    notifyListeners();
    if (!_paused) {
      _enqueue(page, highPriority: true);
      _schedulePrefetch(page + 1);
    }
  }

  /// Explicitly triggers OCR on [page], bypassing pause and overwriting empty
  /// status if the user taps "Recognize This Page".
  Future<void> recognizePageNow(int page, {bool force = false}) async {
    final doc = _document;
    if (_disposed || doc == null || page < 1 || page > doc.pages.length) return;
    _paused = false;
    _lastError = null;
    if (force) {
      _pageBoxes.remove(page);
      _emptyOcrPages.remove(page);
    }
    _scannedPages.add(page);
    _enqueue(page, highPriority: true);
    notifyListeners();
  }

  /// Starts background OCR across all pages in the document that lack a native
  /// text layer, yielding between pages so scrolling and editing stay smooth.
  Future<void> startFullDocumentOcr({int startFromPage = 1}) async {
    final doc = _document;
    if (_disposed || doc == null || doc.pages.isEmpty) return;
    if (_fullScanRunning) return;
    _paused = false;
    _fullScanRunning = true;
    _fullScanNext = startFromPage.clamp(1, doc.pages.length);
    _fullScanRemaining = doc.pages.length;
    _lastError = null;
    notifyListeners();
    await _drainQueue();
  }

  void pauseOrStop() {
    _paused = true;
    _fullScanRunning = false;
    _fullScanRemaining = 0;
    _priorityQueue.clear();
    _backgroundQueue.clear();
    notifyListeners();
  }

  void _schedulePrefetch(int nextPage) {
    final doc = _document;
    if (_disposed ||
        _paused ||
        doc == null ||
        nextPage < 1 ||
        nextPage > doc.pages.length) {
      return;
    }
    if (_pageBoxes.containsKey(nextPage) ||
        _nativeTextPages.contains(nextPage) ||
        _emptyOcrPages.contains(nextPage)) {
      return;
    }
    unawaited(() async {
      final cached = await _engine.loadCachedPageBoxes(pdfPath, nextPage);
      if (_disposed) return;
      if (cached.isNotEmpty) {
        _pageBoxes[nextPage] = cached;
        _scannedPages.add(nextPage);
        notifyListeners();
        return;
      }
      final hasNative = await _pageHasNativeText(doc, nextPage);
      if (_disposed) return;
      if (hasNative) {
        _nativeTextPages.add(nextPage);
        return;
      }
      _scannedPages.add(nextPage);
      _enqueue(nextPage, highPriority: false);
    }());
  }

  Future<bool> canExportOcr(int page) async {
    final doc = _document;
    if (doc == null || page < 1 || page > doc.pages.length) return false;
    final pdfPage = doc.pages[page - 1];
    if (!pdfPage.isLoaded) await pdfPage.ensureLoaded();
    final text = await pdfPage.loadText();
    return (text?.fullText ?? '').trim().isEmpty;
  }

  Future<bool> _pageHasNativeText(PdfDocument doc, int page) async {
    if (_nativeTextPages.contains(page)) return true;
    try {
      final pdfPage = doc.pages[page - 1];
      if (!pdfPage.isLoaded) await pdfPage.ensureLoaded();
      final text = await pdfPage.loadText();
      final stripped = (text?.fullText ?? '')
          .replaceAll(RegExp(r'\s+'), '')
          .trim();
      return stripped.length >= 12;
    } catch (_) {
      return false;
    }
  }

  void _enqueue(int page, {required bool highPriority}) {
    if (_pageBoxes.containsKey(page) || _activePage == page) return;
    if (highPriority) {
      _backgroundQueue.remove(page);
      _priorityQueue.remove(page);
      _priorityQueue.insert(0, page);
    } else {
      if (!_priorityQueue.contains(page) && !_backgroundQueue.contains(page)) {
        _backgroundQueue.add(page);
      }
    }
    if (!_runningQueue) {
      unawaited(_drainQueue().catchError((Object _) {}));
    }
  }

  Future<void> _drainQueue() async {
    if (_runningQueue) return;
    _runningQueue = true;
    try {
      while (!_disposed && !_paused) {
        final doc = _document;
        if (doc == null) break;
        final int next;
        final bool fullScan;
        if (_priorityQueue.isNotEmpty) {
          next = _priorityQueue.removeAt(0);
          fullScan = false;
        } else if (_backgroundQueue.isNotEmpty) {
          next = _backgroundQueue.removeAt(0);
          fullScan = false;
        } else if (_fullScanRemaining > 0) {
          next = _fullScanNext;
          _fullScanNext = next % doc.pages.length + 1;
          _fullScanRemaining--;
          fullScan = true;
        } else {
          break;
        }
        if (next < 1 ||
            next > doc.pages.length ||
            _pageBoxes.containsKey(next)) {
          continue;
        }
        if (fullScan) {
          if (_nativeTextPages.contains(next) ||
              _emptyOcrPages.contains(next)) {
            continue;
          }
          final cached = await _engine.loadCachedPageBoxes(pdfPath, next);
          if (_disposed || _paused) break;
          if (cached.isNotEmpty) {
            _pageBoxes[next] = cached;
            _scannedPages.add(next);
            notifyListeners();
            continue;
          }
          if (await _pageHasNativeText(doc, next)) {
            _nativeTextPages.add(next);
            continue;
          }
          if (_disposed || _paused) break;
          if (_priorityQueue.isNotEmpty) {
            _enqueue(next, highPriority: false);
            continue;
          }
          _scannedPages.add(next);
        }

        _activePage = next;
        notifyListeners();
        try {
          final result = await _engine.readPage(
            pdfPath: pdfPath,
            page: next,
            totalPages: doc.pages.length,
            document: doc,
          );
          if (_disposed) break;
          final boxes = await _engine.loadCachedPageBoxes(pdfPath, next);
          if (_disposed) break;
          if (boxes.isNotEmpty) {
            _pageBoxes[next] = boxes;
            _scannedPages.add(next);
          } else if (result == null || result.text.trim().isEmpty) {
            _emptyOcrPages.add(next);
          }
          _lastError = null;
        } catch (error) {
          if (_disposed) break;
          _lastError = '$error';
        } finally {
          _activePage = null;
          if (!_disposed) notifyListeners();
        }
        // Small breather between pages keeps UI frame budget & sync untouched.
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
    } finally {
      _runningQueue = false;
      _activePage = null;
      if (_fullScanRemaining == 0) {
        _fullScanRunning = false;
      }
      if (!_disposed) notifyListeners();
    }
  }

  /// Searches all currently OCR-recognized pages for [query] (case-insensitive,
  /// ignoring extra CJK spaces) and returns word-accurate normalized highlight
  /// rectangles per match.
  List<PdfOcrSearchMatch> search(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final needle = _foldSearchString(trimmed);
    if (needle.isEmpty) return const [];

    final matches = <PdfOcrSearchMatch>[];
    final pages = _pageBoxes.keys.toList()..sort();
    for (final page in pages) {
      final boxes = _pageBoxes[page];
      if (boxes == null || boxes.isEmpty) continue;
      for (final line in boxes) {
        final lineFold = _foldWithMap(line.text);
        var from = 0;
        while (true) {
          final pos = lineFold.folded.indexOf(needle, from);
          if (pos < 0) break;
          final rawStart = lineFold.indices[pos];
          final rawEnd = lineFold.indices[pos + needle.length - 1] + 1;
          final rect = _rectForCharSlice(line, rawStart, rawEnd);
          if (rect != null) {
            matches.add(
              PdfOcrSearchMatch(
                pageNumber: page,
                snippet: line.text,
                normalizedRects: [rect],
              ),
            );
          }
          from = pos + needle.length;
        }
      }
    }
    return matches;
  }

  /// Resolves a text selection from a drag gesture (`normStart` -> `normEnd` in
  /// `0..1` page fractions) using exact word-level OCR coordinates.
  PdfOcrSelection? selectByDrag(int page, Offset normStart, Offset normEnd) {
    final boxes = _pageBoxes[page];
    if (boxes == null || boxes.isEmpty) return null;
    if ((normStart - normEnd).distance < .008) {
      return selectWordAt(page, normStart);
    }
    final first = _nearestLine(boxes, normStart);
    final last = _nearestLine(boxes, normEnd);
    if (first == null || last == null) return null;
    final swap = first > last || (first == last && normStart.dx > normEnd.dx);
    final startIndex = swap ? last : first;
    final endIndex = swap ? first : last;
    final start = swap ? normEnd : normStart;
    final end = swap ? normStart : normEnd;
    final text = <String>[];
    final rects = <Rect>[];
    final selectedLineBoxes = <OcrLineBox>[];
    for (var i = startIndex; i <= endIndex; i++) {
      final line = boxes[i];
      final words = line
          .effectiveWords()
          .where(
            (word) =>
                (i != startIndex || word.right >= start.dx) &&
                (i != endIndex || word.left <= end.dx),
          )
          .toList();
      if (words.isEmpty) continue;
      final lineText = normalizeOcrText(
        words.map((word) => word.text).join(' '),
      );
      final lineRect = Rect.fromLTRB(
        words.map((word) => word.left).reduce(math.min),
        words.map((word) => word.top).reduce(math.min),
        words.map((word) => word.right).reduce(math.max),
        words.map((word) => word.bottom).reduce(math.max),
      );
      text.add(lineText);
      rects.add(lineRect);
      selectedLineBoxes.add(
        OcrLineBox(
          text: lineText,
          left: lineRect.left,
          top: lineRect.top,
          right: lineRect.right,
          bottom: lineRect.bottom,
          words: words,
        ),
      );
    }
    if (text.isEmpty) return null;
    final resolvedText = selectedLineBoxes.length >= 2
        ? formatOcrLinesToMarkdown(selectedLineBoxes)
        : text.join('\n');
    return PdfOcrSelection(
      pageNumber: page,
      text: resolvedText.trim().isEmpty ? text.join('\n') : resolvedText,
      normalizedRects: rects,
    );
  }

  int? _nearestLine(List<OcrLineBox> lines, Offset point) {
    double nearest = .045 * .045;
    int? index;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final dx = point.dx - point.dx.clamp(line.left, line.right);
      final dy = point.dy - point.dy.clamp(line.top, line.bottom);
      final dist = dx * dx + dy * dy * 2;
      if (dist < nearest) {
        nearest = dist;
        index = i;
      }
    }
    return index;
  }

  PdfOcrSelection? selectWordAt(int page, Offset point) {
    final lines = _pageBoxes[page];
    if (lines == null) return null;
    final index = _nearestLine(lines, point);
    if (index == null) return null;
    for (final word in lines[index].effectiveWords()) {
      final rect = Rect.fromLTRB(word.left, word.top, word.right, word.bottom);
      if (rect.inflate(.003).contains(point)) {
        return PdfOcrSelection(
          pageNumber: page,
          text: word.text,
          normalizedRects: [rect],
        );
      }
    }
    return null;
  }

  /// Finds the OCR line under normalized point [normPoint] (used for tap-to-edit
  /// original scanned text or quick single-line selection).
  OcrLineBox? hitTestLine(int page, Offset normPoint) {
    final boxes = _pageBoxes[page];
    if (boxes == null || boxes.isEmpty) return null;
    for (final line in boxes) {
      final padY = math.max(0.005, (line.bottom - line.top) * 0.25);
      final padX = 0.01;
      if (normPoint.dx >= line.left - padX &&
          normPoint.dx <= line.right + padX &&
          normPoint.dy >= line.top - padY &&
          normPoint.dy <= line.bottom + padY) {
        return line;
      }
    }
    return null;
  }

  PdfOcrSelection? selectLineAt(int page, Offset normPoint) {
    final hit = hitTestLine(page, normPoint);
    if (hit == null) return null;
    return PdfOcrSelection(
      pageNumber: page,
      text: hit.text,
      normalizedRects: [
        Rect.fromLTRB(hit.left, hit.top, hit.right, hit.bottom),
      ],
    );
  }

  static String _foldSearchString(String input) =>
      input.replaceAll(RegExp(r'\s+'), '').toLowerCase();

  static ({String folded, List<int> indices}) _foldWithMap(String input) {
    final codes = <int>[];
    final indices = <int>[];
    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      if (ch.trim().isEmpty) continue;
      final lower = ch.toLowerCase();
      for (var j = 0; j < lower.length; j++) {
        codes.add(lower.codeUnitAt(j));
        indices.add(i);
      }
    }
    return (folded: String.fromCharCodes(codes), indices: indices);
  }

  static Rect? _rectForCharSlice(OcrLineBox line, int rawStart, int rawEnd) {
    final words = line.effectiveWords();
    if (words.isNotEmpty) {
      // Map raw character slice to overlapping word boxes.
      final text = line.text;
      var cursor = 0;
      double? minL, minT, maxR, maxB;
      for (final w in words) {
        final idx = text.indexOf(w.text, cursor);
        final wStart = idx >= 0 ? idx : cursor;
        final wEnd = wStart + w.text.length;
        cursor = math.min(text.length, wEnd);
        if (wEnd > rawStart && wStart < rawEnd) {
          minL = minL == null ? w.left : math.min(minL, w.left);
          minT = minT == null ? w.top : math.min(minT, w.top);
          maxR = maxR == null ? w.right : math.max(maxR, w.right);
          maxB = maxB == null ? w.bottom : math.max(maxB, w.bottom);
        }
      }
      if (minL != null && maxR != null && minT != null && maxB != null) {
        return Rect.fromLTRB(minL, minT, maxR, maxB);
      }
    }
    final len = math.max(1, line.text.length);
    final f0 = (rawStart / len).clamp(0.0, 1.0);
    final f1 = (rawEnd / len).clamp(f0, 1.0);
    final w = line.right - line.left;
    final l = line.left + w * f0;
    final r = line.left + w * f1;
    if (r <= l) {
      return Rect.fromLTRB(line.left, line.top, line.right, line.bottom);
    }
    return Rect.fromLTRB(l, line.top, r, line.bottom);
  }

  @override
  void dispose() {
    _disposed = true;
    _paused = true;
    _document = null;
    _fullScanRunning = false;
    _fullScanRemaining = 0;
    _priorityQueue.clear();
    _backgroundQueue.clear();
    unawaited(_engine.dispose().catchError((Object _) {}));
    super.dispose();
  }
}
