import 'dart:math' as math;

import 'scan_service.dart';

/// Arranges OCR lines in reading order while retaining their original geometry.
List<OcrLineBox> orderPdfOcrLines(List<OcrLineBox> input) {
  final rows = [...input]..sort(_topToBottom);
  if (rows.length < 6) return rows;

  double? gutter;
  var bestScore = 0.0;
  var columnTop = 0.0;
  var columnBottom = 1.0;
  for (var bin = 26; bin <= 74; bin += 2) {
    final x = bin / 100;
    final left = <OcrLineBox>[];
    final right = <OcrLineBox>[];
    var spanning = 0;
    for (final row in rows) {
      if (row.right <= x - .012) {
        left.add(row);
      } else if (row.left >= x + .012) {
        right.add(row);
      } else if (_wordGap(row, x) > 0) {
        left.add(row);
        right.add(row);
      } else {
        spanning++;
      }
    }
    final paired = math.min(left.length, right.length);
    if (paired < 3 || spanning > paired) continue;
    final upper = math.max(left.first.top, right.first.top);
    final lower = math.min(left.last.bottom, right.last.bottom);
    if (lower - upper < .035) continue;
    final score = paired * 2 - spanning - (x - .5).abs();
    if (score > bestScore) {
      bestScore = score;
      gutter = x;
      columnTop = upper;
      columnBottom = lower;
    }
  }
  if (gutter == null) return rows;

  final result = <OcrLineBox>[];
  final left = <OcrLineBox>[];
  final right = <OcrLineBox>[];
  void flush() {
    result.addAll(left);
    result.addAll(right);
    left.clear();
    right.clear();
  }

  for (final row in rows) {
    final gap = _wordGap(row, gutter);
    if (row.bottom < columnTop - .035 || row.top > columnBottom + .065) {
      flush();
      result.add(row);
    } else if (row.right <= gutter) {
      left.add(row);
    } else if (row.left >= gutter) {
      right.add(row);
    } else if (gap > 0) {
      final words = [...row.words]..sort((a, b) => a.left.compareTo(b.left));
      left.add(_boxFromWords(words.take(gap).toList()));
      right.add(_boxFromWords(words.skip(gap).toList()));
    } else {
      flush();
      result.add(row);
    }
  }
  flush();
  return result;
}

int _topToBottom(OcrLineBox a, OcrLineBox b) {
  final y = a.top.compareTo(b.top);
  return y != 0 ? y : a.left.compareTo(b.left);
}

int _wordGap(OcrLineBox line, double gutter) {
  if (line.left >= gutter || line.right <= gutter || line.words.length < 2) {
    return 0;
  }
  final words = [...line.words]..sort((a, b) => a.left.compareTo(b.left));
  final minimumGap = math.max(.047, (line.bottom - line.top) * 2.5);
  for (var i = 1; i < words.length; i++) {
    final before = words[i - 1].right;
    final after = words[i].left;
    if (before <= gutter && after >= gutter && after - before >= minimumGap) {
      return i;
    }
  }
  return 0;
}

OcrLineBox _boxFromWords(List<OcrWordBox> words) => OcrLineBox(
  text: normalizeOcrText(words.map((word) => word.text).join(' ')),
  left: words.first.left,
  top: words.map((word) => word.top).reduce(math.min),
  right: words.map((word) => word.right).reduce(math.max),
  bottom: words.map((word) => word.bottom).reduce(math.max),
  words: words,
);
