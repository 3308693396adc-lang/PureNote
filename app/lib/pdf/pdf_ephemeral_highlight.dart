import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import '../scan/scan_service.dart';

/// Ephemeral (in-memory, one-shot) fluorescent highlight geometry for a single
/// target PDF page. Supports both embedded-text PDFs ([pdfRects] in PDF page
/// coordinates) and image-only scanned PDFs ([normalizedRects] in `0..1` page
/// fractions). Never persisted to disk and never mutates the source PDF.
class EphemeralPageHighlight {
  const EphemeralPageHighlight({
    required this.pageNumber,
    this.pdfRects = const [],
    this.normalizedRects = const [],
  });

  final int pageNumber;
  final List<PdfRect> pdfRects;
  final List<Rect> normalizedRects;

  bool get isEmpty => pdfRects.isEmpty && normalizedRects.isEmpty;
  bool get isNotEmpty => !isEmpty;

  /// Bounding box in PDF page coordinates (`bottom < top`), if available, or
  /// synthesized from [normalizedRects] using [page].
  PdfRect? boundsOnPage(PdfPage page) {
    if (pdfRects.isNotEmpty) {
      var left = pdfRects.first.left;
      var top = pdfRects.first.top;
      var right = pdfRects.first.right;
      var bottom = pdfRects.first.bottom;
      for (final r in pdfRects.skip(1)) {
        if (r.left < left) left = r.left;
        if (r.top > top) top = r.top;
        if (r.right > right) right = r.right;
        if (r.bottom < bottom) bottom = r.bottom;
      }
      return PdfRect(left, top, right, bottom);
    }
    if (normalizedRects.isNotEmpty) {
      var minL = normalizedRects.first.left;
      var minT = normalizedRects.first.top;
      var maxR = normalizedRects.first.right;
      var maxB = normalizedRects.first.bottom;
      for (final r in normalizedRects.skip(1)) {
        if (r.left < minL) minL = r.left;
        if (r.top < minT) minT = r.top;
        if (r.right > maxR) maxR = r.right;
        if (r.bottom > maxB) maxB = r.bottom;
      }
      return PdfRect(
        minL * page.width,
        page.height * (1.0 - minT),
        maxR * page.width,
        page.height * (1.0 - maxB),
      );
    }
    return null;
  }
}

class _NormalizedIndex {
  const _NormalizedIndex(this.norm, this.rawIndices);

  final String norm;
  final List<int> rawIndices;
}

bool _isSignificantCodeUnit(int unit) {
  // ASCII digits and letters
  if ((unit >= 0x30 && unit <= 0x39) ||
      (unit >= 0x41 && unit <= 0x5A) ||
      (unit >= 0x61 && unit <= 0x7A)) {
    return true;
  }
  // Greek letters (e.g., α, β, μm)
  if (unit >= 0x0370 && unit <= 0x03FF) return true;
  // CJK Unified Ideographs + Extensions A & Compatibility
  if ((unit >= 0x3400 && unit <= 0x4DBF) ||
      (unit >= 0x4E00 && unit <= 0x9FFF) ||
      (unit >= 0xF900 && unit <= 0xFAFF)) {
    return true;
  }
  return false;
}

int _foldFullWidthAndCase(int unit) {
  // Full-width ASCII `!`..`~` -> half-width
  if (unit >= 0xFF01 && unit <= 0xFF5E) {
    unit = unit - 0xFEE0;
  }
  // Uppercase ASCII -> lowercase
  if (unit >= 0x41 && unit <= 0x5A) {
    unit = unit + 0x20;
  }
  return unit;
}

_NormalizedIndex _buildNormalizedIndex(String raw) {
  final codes = <int>[];
  final indices = <int>[];
  for (var i = 0; i < raw.length; i++) {
    final folded = _foldFullWidthAndCase(raw.codeUnitAt(i));
    if (_isSignificantCodeUnit(folded)) {
      codes.add(folded);
      indices.add(i);
    }
  }
  return _NormalizedIndex(String.fromCharCodes(codes), indices);
}

String _cleanQuoteCandidate(String input) {
  return input
      .replaceAll('【本段因上下文预算已截断】', '')
      .replaceAll(RegExp(r'^\[PDF[^\]]*\]\s*'), '')
      .trim();
}

/// Finds half-open `[start, end)` character ranges in [rawPageText] matching
/// [primaryQuote] (or [fallbackText] if [primaryQuote] does not match), while
/// ignoring line wraps, spaces, hyphenation, and punctuation variance.
List<({int start, int end})> findHighlightCharRanges(
  String rawPageText,
  String primaryQuote, {
  String? fallbackText,
}) {
  if (rawPageText.trim().isEmpty) return const [];
  final pageIdx = _buildNormalizedIndex(rawPageText);
  if (pageIdx.norm.isEmpty) return const [];

  final primary = _matchAgainstIndex(pageIdx, _cleanQuoteCandidate(primaryQuote));
  if (primary.isNotEmpty) return primary;

  if (fallbackText != null && fallbackText.trim().isNotEmpty) {
    final fallback = _matchAgainstIndex(
      pageIdx,
      _cleanQuoteCandidate(fallbackText),
    );
    if (fallback.isNotEmpty) return fallback;
  }
  return const [];
}

List<({int start, int end})> _matchAgainstIndex(
  _NormalizedIndex pageIdx,
  String quote,
) {
  if (quote.isEmpty) return const [];
  final pageNorm = pageIdx.norm;
  const maxFocusedNormChars = 140;

  ({int start, int end}) toRawSpan(int normStart, int normEndExclusive) {
    final clampedStart = normStart.clamp(0, pageIdx.rawIndices.length - 1);
    final clampedLast =
        (normEndExclusive - 1).clamp(clampedStart, pageIdx.rawIndices.length - 1);
    return (
      start: pageIdx.rawIndices[clampedStart],
      end: pageIdx.rawIndices[clampedLast] + 1,
    );
  }

  // Tier 1: Direct normalized substring match (caps overly long whole-chunk
  // quotes to the opening core sentences so the fluorescent marker pinpoints
  // the relevant passage rather than painting the entire page).
  final fullQuoteNorm = _buildNormalizedIndex(quote).norm;
  if (fullQuoteNorm.length >= 3) {
    final targetNorm = fullQuoteNorm.length > maxFocusedNormChars
        ? fullQuoteNorm.substring(0, maxFocusedNormChars)
        : fullQuoteNorm;
    final directPos = pageNorm.indexOf(targetNorm);
    if (directPos >= 0) {
      return [toRawSpan(directPos, directPos + targetNorm.length)];
    }
  }

  // Tier 2: Clause / ellipsis segment matching (handles `A...B` excerpts,
  // table rows, or quotes with minor OCR differences in one clause).
  final rawClauses = quote
      .split(RegExp(r'(?:\.{2,}|…+|\n+|[。！？；;!?])'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();

  final normSpans = <({int start, int end})>[];
  var searchFrom = 0;
  for (final clause in rawClauses) {
    final cNorm = _buildNormalizedIndex(clause).norm;
    if (cNorm.length < 4) continue;
    final probe = cNorm.length > maxFocusedNormChars
        ? cNorm.substring(0, maxFocusedNormChars)
        : cNorm;
    var pos = pageNorm.indexOf(probe, searchFrom);
    if (pos < 0 && searchFrom > 0) {
      pos = pageNorm.indexOf(probe);
    }
    if (pos >= 0) {
      normSpans.add((start: pos, end: pos + probe.length));
      searchFrom = pos + probe.length;
      if (normSpans.length >= 4) break;
    }
  }
  if (normSpans.isNotEmpty) {
    return _coalesceNormSpans(normSpans, pageIdx);
  }

  // Tier 3: Sub-clause / comma split for shorter phrases or minor word edits.
  final subClauses = quote
      .split(RegExp(r'[，,、：:\(\)（）\[\]【】—–\-]'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  for (final sub in subClauses) {
    final sNorm = _buildNormalizedIndex(sub).norm;
    if (sNorm.length < 5) continue;
    final pos = pageNorm.indexOf(sNorm);
    if (pos >= 0) {
      normSpans.add((start: pos, end: pos + sNorm.length));
      if (normSpans.length >= 3) break;
    }
  }
  if (normSpans.isNotEmpty) {
    return _coalesceNormSpans(normSpans, pageIdx);
  }

  // Tier 4: Sliding anchor window for OCR pages with 1-2 misread characters.
  if (fullQuoteNorm.length >= 8) {
    final probe = fullQuoteNorm.length > 96
        ? fullQuoteNorm.substring(0, 96)
        : fullQuoteNorm;
    final win = probe.length >= 20 ? 8 : 5;
    final step = math.max(2, win ~/ 2);
    final anchorHits = <int>[];
    for (var i = 0; i + win <= probe.length; i += step) {
      final slice = probe.substring(i, i + win);
      final pos = pageNorm.indexOf(slice);
      if (pos >= 0) anchorHits.add(pos);
    }
    if (anchorHits.isNotEmpty) {
      anchorHits.sort();
      // Pick the densest cluster within a 160-char window.
      var bestStart = anchorHits.first;
      var bestEnd = bestStart + win;
      var bestCount = 1;
      for (var i = 0; i < anchorHits.length; i++) {
        var j = i;
        while (j + 1 < anchorHits.length &&
            anchorHits[j + 1] - anchorHits[i] <= 150) {
          j++;
        }
        final count = j - i + 1;
        if (count > bestCount) {
          bestCount = count;
          bestStart = anchorHits[i];
          bestEnd = math.min(pageNorm.length, anchorHits[j] + win);
        }
      }
      return [toRawSpan(bestStart, bestEnd)];
    }
  }

  return const [];
}

List<({int start, int end})> _coalesceNormSpans(
  List<({int start, int end})> spans,
  _NormalizedIndex pageIdx,
) {
  final sorted = List<({int start, int end})>.of(spans)
    ..sort((a, b) => a.start.compareTo(b.start));
  final merged = <({int start, int end})>[sorted.first];
  for (final next in sorted.skip(1)) {
    final prev = merged.last;
    // Merge nearby clauses within the same sentence/paragraph.
    if (next.start <= prev.end + 18) {
      merged[merged.length - 1] = (
        start: prev.start,
        end: math.max(prev.end, next.end),
      );
    } else {
      merged.add(next);
    }
  }
  return [
    for (final s in merged)
      (
        start: pageIdx.rawIndices[s.start.clamp(0, pageIdx.rawIndices.length - 1)],
        end: pageIdx.rawIndices[(s.end - 1).clamp(0, pageIdx.rawIndices.length - 1)] +
            1,
      ),
  ];
}

/// Computes line-level [PdfRect] highlights on an embedded-text [PdfPageText].
/// Keeps multi-column guidelines separated by column and merges adjacent
/// glyphs on the same visual line into smooth horizontal marker bands.
EphemeralPageHighlight matchPdfPageTextHighlight({
  required PdfPageText pageText,
  required String primaryQuote,
  String? fallbackText,
}) {
  final ranges = findHighlightCharRanges(
    pageText.fullText,
    primaryQuote,
    fallbackText: fallbackText,
  );
  if (ranges.isEmpty) {
    return EphemeralPageHighlight(pageNumber: pageText.pageNumber);
  }

  final rawRects = <PdfRect>[];
  for (final r in ranges) {
    final safeStart = r.start.clamp(0, pageText.fullText.length - 1);
    final safeEnd = r.end.clamp(safeStart + 1, pageText.fullText.length);
    if (pageText.fragments.isNotEmpty) {
      try {
        final textRange = pageText.getRangeFromAB(safeStart, safeEnd - 1);
        for (final frag in textRange.enumerateFragmentBoundingRects()) {
          final b = frag.bounds;
          if (b.isNotEmpty) rawRects.add(b);
        }
        continue;
      } catch (_) {
        // Fall through to direct charRects aggregation if fragment indices vary.
      }
    }
    final charLimit = math.min(safeEnd, pageText.charRects.length);
    for (var i = safeStart; i < charLimit; i++) {
      final b = pageText.charRects[i];
      if (b.isNotEmpty) rawRects.add(b);
    }
  }

  final merged = mergeSameLinePdfRects(rawRects);
  return EphemeralPageHighlight(
    pageNumber: pageText.pageNumber,
    pdfRects: merged,
  );
}

/// Merges adjacent [PdfRect] fragments that sit on the same visual text row
/// within the same column (`bottom < top` in PDF page coordinates).
List<PdfRect> mergeSameLinePdfRects(List<PdfRect> rects) {
  final valid = [
    for (final r in rects)
      if (r.isNotEmpty && r.right > r.left && r.top > r.bottom) r,
  ];
  if (valid.length <= 1) return valid;

  // Sort top-to-bottom (descending `top` in PDF space), then left-to-right.
  final sorted = List<PdfRect>.of(valid)
    ..sort((a, b) {
      final dy = (b.top - a.top);
      if (dy.abs() > math.min(a.height, b.height) * 0.45) {
        return dy > 0 ? 1 : -1;
      }
      return a.left.compareTo(b.left);
    });

  final merged = <PdfRect>[sorted.first];
  for (final next in sorted.skip(1)) {
    final prev = merged.last;
    final overlapTop = math.min(prev.top, next.top);
    final overlapBottom = math.max(prev.bottom, next.bottom);
    final verticalOverlap = overlapTop - overlapBottom;
    final minH = math.max(1.0, math.min(prev.height, next.height));
    final maxH = math.max(prev.height, next.height);
    final horizontalGap = next.left - prev.right;

    // Same visual line and not jumping across a two-column gutter.
    if (verticalOverlap >= minH * 0.45 &&
        horizontalGap >= -maxH &&
        horizontalGap <= maxH * 2.6) {
      merged[merged.length - 1] = PdfRect(
        math.min(prev.left, next.left),
        math.max(prev.top, next.top),
        math.max(prev.right, next.right),
        math.min(prev.bottom, next.bottom),
      );
    } else {
      merged.add(next);
    }
  }
  return merged;
}

/// Computes normalized (`0..1`) highlight rectangles on a scanned image page
/// using cached or on-demand OCR line bounding boxes.
EphemeralPageHighlight matchScannedOcrBoxesHighlight({
  required int pageNumber,
  required List<OcrLineBox> boxes,
  required String primaryQuote,
  String? fallbackText,
}) {
  if (boxes.isEmpty) {
    return EphemeralPageHighlight(pageNumber: pageNumber);
  }
  final buffer = StringBuffer();
  final lineSpans = <({int start, int end, OcrLineBox box})>[];
  for (var i = 0; i < boxes.length; i++) {
    final box = boxes[i];
    if (box.text.trim().isEmpty) continue;
    if (buffer.isNotEmpty) buffer.write('\n');
    final start = buffer.length;
    buffer.write(box.text);
    final end = buffer.length;
    lineSpans.add((start: start, end: end, box: box));
  }

  final fullText = buffer.toString();
  final ranges = findHighlightCharRanges(
    fullText,
    primaryQuote,
    fallbackText: fallbackText,
  );
  if (ranges.isEmpty) {
    return EphemeralPageHighlight(pageNumber: pageNumber);
  }

  final rects = <Rect>[];
  for (final ls in lineSpans) {
    var minHit = ls.end;
    var maxHit = ls.start;
    for (final r in ranges) {
      final ovStart = math.max(ls.start, r.start);
      final ovEnd = math.min(ls.end, r.end);
      if (ovEnd > ovStart) {
        if (ovStart < minHit) minHit = ovStart;
        if (ovEnd > maxHit) maxHit = ovEnd;
      }
    }
    if (maxHit <= minHit) continue;

    final lineLen = math.max(1, ls.end - ls.start);
    final box = ls.box;
    var left = box.left;
    var right = box.right;
    // Proportionally narrow horizontal bounds if only a short phrase inside a
    // long line was matched, with a comfortable visual pad on both sides.
    final coveredRatio = (maxHit - minHit) / lineLen;
    if (lineLen >= 14 && coveredRatio < 0.72) {
      final width = box.right - box.left;
      final relStart = ((minHit - ls.start) / lineLen - 0.04).clamp(0.0, 1.0);
      final relEnd = ((maxHit - ls.start) / lineLen + 0.04).clamp(0.0, 1.0);
      if (relEnd > relStart) {
        left = (box.left + width * relStart).clamp(0.0, 1.0);
        right = (box.left + width * relEnd).clamp(0.0, 1.0);
      }
    }
    rects.add(Rect.fromLTRB(left, box.top, right, box.bottom));
  }

  return EphemeralPageHighlight(
    pageNumber: pageNumber,
    normalizedRects: rects,
  );
}

/// Paints a realistic, non-destructive fluorescent marker overlay onto [canvas]
/// for [page]. [pulse] (`0..1`) optionally adds a gentle arrival glow during
/// the first moment after jumping to the cited page.
void paintEphemeralHighlightOnPage({
  required ui.Canvas canvas,
  required Rect pageRect,
  required PdfPage page,
  required EphemeralPageHighlight? highlight,
  double pulse = 0.0,
}) {
  if (highlight == null ||
      highlight.isEmpty ||
      highlight.pageNumber != page.pageNumber) {
    return;
  }

  final deviceRects = <Rect>[
    for (final pdfRect in highlight.pdfRects)
      pdfRect.toRectInDocument(page: page, pageRect: pageRect),
    for (final norm in highlight.normalizedRects)
      Rect.fromLTRB(
        pageRect.left + norm.left * pageRect.width,
        pageRect.top + norm.top * pageRect.height,
        pageRect.left + norm.right * pageRect.width,
        pageRect.top + norm.bottom * pageRect.height,
      ),
  ];
  if (deviceRects.isEmpty) return;

  final extraPad = pulse.clamp(0.0, 1.0) * 2.5;
  final fillPaint = Paint()
    ..color = Color.fromRGBO(
      17,
      17,
      17,
      (0.14 + 0.08 * pulse.clamp(0.0, 1.0)).clamp(0.0, 0.30),
    )
    ..style = PaintingStyle.fill;

  final accentPaint = Paint()
    ..color = const Color(0xFF111111).withValues(
      alpha: (0.78 + 0.20 * pulse.clamp(0.0, 1.0)).clamp(0.0, 1.0),
    )
    ..style = PaintingStyle.fill;

  final haloPaint = pulse > 0.01
      ? (Paint()
          ..color = const Color(0xFF525252).withValues(
            alpha: (0.35 * pulse.clamp(0.0, 1.0)).clamp(0.0, 0.48),
          )
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6 + pulse * 1.4)
      : null;

  for (final raw in deviceRects) {
    if (raw.width <= 0 || raw.height <= 0) continue;
    final vPad = math.max(1.2, raw.height * 0.08) + extraPad * 0.5;
    final hPad = math.max(2.0, raw.height * 0.14) + extraPad;
    final padded = Rect.fromLTRB(
      raw.left - hPad,
      raw.top - vPad,
      raw.right + hPad,
      raw.bottom + vPad,
    );
    final radius = Radius.circular(math.min(5.0, padded.height * 0.24));
    final rrect = RRect.fromRectAndRadius(padded, radius);
    canvas.drawRRect(rrect, fillPaint);
    if (haloPaint != null) {
      canvas.drawRRect(rrect, haloPaint);
    }
  }

  // Draw a crisp left-margin indicator bar spanning the highlighted block so
  // even small font lines on high-DPI mobile screens are spotted instantly.
  var minLeft = deviceRects.first.left;
  var minTop = deviceRects.first.top;
  var maxBottom = deviceRects.first.bottom;
  for (final r in deviceRects.skip(1)) {
    if (r.left < minLeft) minLeft = r.left;
    if (r.top < minTop) minTop = r.top;
    if (r.bottom > maxBottom) maxBottom = r.bottom;
  }
  final barLeft = math.max(pageRect.left + 2.0, minLeft - 6.5);
  final barRect = RRect.fromRectAndRadius(
    Rect.fromLTRB(barLeft, minTop - 1.5, barLeft + 3.0, maxBottom + 1.5),
    const Radius.circular(1.5),
  );
  canvas.drawRRect(barRect, accentPaint);
}
