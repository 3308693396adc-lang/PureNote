import 'dart:math' as math;

import 'pdf_ocr_layout.dart';
import 'scan_service.dart';

/// Structured output of offline OCR layout & format reconstruction.
class OcrFormattedDocument {
  const OcrFormattedDocument({
    required this.markdown,
    required this.plainText,
    required this.headingCount,
    required this.listItemCount,
    required this.tableCount,
  });

  final String markdown;
  final String plainText;
  final int headingCount;
  final int listItemCount;
  final int tableCount;

  bool get hasRichStructure =>
      headingCount > 0 ||
      listItemCount > 0 ||
      tableCount > 0 ||
      markdown.contains('\n---\n') ||
      markdown.startsWith('---\n') ||
      markdown.contains('\n> ');
}

/// Reconstructs document structure & Markdown formatting (headings, sections,
/// ordered/bullet/task lists, hanging-indent continuation merging, multi-column
/// reading order, tables, horizontal dividers, and natural paragraphs) purely
/// from offline OCR line/word bounding boxes.
String formatOcrLinesToMarkdown(List<OcrLineBox> lines) =>
    analyzeOcrLayout(lines).markdown;

/// Full layout analysis returning both formatted Markdown and clean plain text.
OcrFormattedDocument analyzeOcrLayout(List<OcrLineBox> rawLines) {
  final cleaned = <OcrLineBox>[];
  for (final raw in rawLines) {
    final text = _cleanLineText(raw.text);
    if (text.isEmpty) continue;
    cleaned.add(
      OcrLineBox(
        text: text,
        left: raw.left,
        top: raw.top,
        right: raw.right,
        bottom: raw.bottom,
        words: raw.words,
      ),
    );
  }
  if (cleaned.isEmpty) {
    return const OcrFormattedDocument(
      markdown: '',
      plainText: '',
      headingCount: 0,
      listItemCount: 0,
      tableCount: 0,
    );
  }

  final plainText = orderPdfOcrLines(cleaned).map((l) => l.text).join('\n').trim();

  // 1. Group by visual row first to detect real multi-column tables before
  //    two-column reading-order reordering could linearize table columns.
  final visualRows = _clusterVisualRows(cleaned);
  final metrics = _computeLayoutMetrics(cleaned);
  final tableRanges = _detectTableRowRanges(visualRows, metrics);

  final blocks = <_DocBlock>[];
  var headingCount = 0;
  var listItemCount = 0;
  var tableCount = 0;

  var rowIdx = 0;
  while (rowIdx < visualRows.length) {
    final tableMatch = tableRanges[rowIdx];
    if (tableMatch != null) {
      final tableMd = _buildMarkdownTable(
        visualRows.sublist(rowIdx, tableMatch.endExclusive),
        tableMatch.columnEdges,
      );
      if (tableMd.isNotEmpty) {
        blocks.add(_DocBlock(kind: _BlockKind.table, text: tableMd));
        tableCount++;
        rowIdx = tableMatch.endExclusive;
        continue;
      }
    }

    // Collect contiguous non-table lines and run reading-order + layout formatting.
    final segmentLines = <OcrLineBox>[];
    while (rowIdx < visualRows.length && !tableRanges.containsKey(rowIdx)) {
      segmentLines.addAll(visualRows[rowIdx]);
      rowIdx++;
    }
    final ordered = _splitWideWatermarkFragments(orderPdfOcrLines(segmentLines));
    final parsed = _formatProseSegment(ordered, metrics);
    blocks.addAll(parsed.blocks);
    headingCount += parsed.headings;
    listItemCount += parsed.listItems;
  }

  final markdown = _renderBlocks(blocks);
  return OcrFormattedDocument(
    markdown: markdown,
    plainText: plainText,
    headingCount: headingCount,
    listItemCount: listItemCount,
    tableCount: tableCount,
  );
}

enum _BlockKind {
  heading,
  divider,
  listItem,
  quote,
  paragraph,
  table,
}

class _DocBlock {
  _DocBlock({
    required this.kind,
    required this.text,
    this.level = 0,
    this.indent = 0,
    this.listPrefix = '',
    this.lastLine,
    this.startLeft = 0.0,
    this.isListContinuationCandidate = false,
  });

  final _BlockKind kind;
  String text;
  final int level;
  final int indent;
  final String listPrefix;
  OcrLineBox? lastLine;
  final double startLeft;
  final bool isListContinuationCandidate;
}

class _LayoutMetrics {
  const _LayoutMetrics({
    required this.medianHeight,
    required this.typicalGap,
    required this.contentLeft,
    required this.contentRight,
    required this.contentWidth,
    required this.charWidth,
  });

  final double medianHeight;
  final double typicalGap;
  final double contentLeft;
  final double contentRight;
  final double contentWidth;
  final double charWidth;
}

class _TableSpan {
  const _TableSpan({required this.endExclusive, required this.columnEdges});

  final int endExclusive;
  final List<double> columnEdges;
}

class _Cell {
  const _Cell({
    required this.text,
    required this.left,
    required this.right,
  });

  final String text;
  final double left;
  final double right;
}

String _cleanLineText(String raw) {
  var text = normalizeOcrText(raw).replaceAll(RegExp(r'\s+'), ' ').trim();
  // Keep conventional spacing after list markers without splitting decimals like "11.30".
  text = text.replaceAllMapped(
    RegExp(r'^(\d{1,3})\s*([.．])\s*(?=[^\d\s])'),
    (m) => '${m.group(1)}${m.group(2)} ',
  );
  return text;
}

List<List<OcrLineBox>> _clusterVisualRows(List<OcrLineBox> lines) {
  final sorted = [...lines]
    ..sort((a, b) {
      final cyA = (a.top + a.bottom) * 0.5;
      final cyB = (b.top + b.bottom) * 0.5;
      final c = cyA.compareTo(cyB);
      return c != 0 ? c : a.left.compareTo(b.left);
    });

  final rows = <List<OcrLineBox>>[];
  for (final line in sorted) {
    if (rows.isEmpty) {
      rows.add([line]);
      continue;
    }
    final lastRow = rows.last;
    final rowTop = lastRow.map((e) => e.top).reduce(math.min);
    final rowBottom = lastRow.map((e) => e.bottom).reduce(math.max);
    final rowMid = (rowTop + rowBottom) * 0.5;
    final lineMid = (line.top + line.bottom) * 0.5;
    final rowH = math.max(0.006, rowBottom - rowTop);
    final lineH = math.max(0.006, line.bottom - line.top);
    final tol = math.max(0.006, math.min(rowH, lineH) * 0.55);
    if ((lineMid - rowMid).abs() <= tol) {
      lastRow.add(line);
      lastRow.sort((a, b) => a.left.compareTo(b.left));
    } else {
      rows.add([line]);
    }
  }
  return rows;
}

_LayoutMetrics _computeLayoutMetrics(List<OcrLineBox> lines) {
  final prose = lines.where((l) => !_isDividerText(l.text)).toList();
  final source = prose.isEmpty ? lines : prose;

  final heights = [
    for (final l in source) math.max(0.005, l.bottom - l.top),
  ]..sort();
  final medianH = _percentile(heights, 0.5).clamp(0.008, 0.25);

  final bodyLines = source.where((l) {
    final h = l.bottom - l.top;
    return h >= medianH * 0.65 && h <= medianH * 1.45;
  }).toList();
  final ref = bodyLines.length >= 2 ? bodyLines : source;

  final lefts = [for (final l in ref) l.left]..sort();
  final rights = [for (final l in ref) l.right]..sort();
  final contentLeft = _percentile(lefts, 0.15);
  final contentRight = _percentile(rights, 0.85);
  final contentWidth = math.max(0.25, contentRight - contentLeft);

  // Estimate vertical line gap among consecutive reading-order lines.
  final ySorted = [...ref]
    ..sort((a, b) {
      final tc = a.top.compareTo(b.top);
      return tc != 0 ? tc : a.left.compareTo(b.left);
    });
  final gaps = <double>[];
  for (var i = 1; i < ySorted.length; i++) {
    final prev = ySorted[i - 1];
    final cur = ySorted[i];
    final overlapX =
        math.min(prev.right, cur.right) - math.max(prev.left, cur.left);
    if (overlapX <= 0) continue;
    final gap = cur.top - prev.bottom;
    if (gap > -medianH * 0.15 && gap < medianH * 3.5) {
      gaps.add(math.max(0.0, gap));
    }
  }
  gaps.sort();
  final typicalGap = gaps.isEmpty
      ? medianH * 0.45
      : _percentile(gaps, 0.4).clamp(medianH * 0.15, medianH * 1.5);

  // Estimate average character width from line spans and glyph weights.
  final charWidths = <double>[];
  for (final l in ref) {
    final units = _visualCharUnits(l.text);
    if (units >= 3.0) {
      charWidths.add((l.right - l.left) / units);
    }
  }
  charWidths.sort();
  final charWidth = charWidths.isEmpty
      ? (medianH * 0.85).clamp(0.01, 0.06)
      : _percentile(charWidths, 0.5).clamp(0.008, 0.08);

  return _LayoutMetrics(
    medianHeight: medianH,
    typicalGap: typicalGap,
    contentLeft: contentLeft,
    contentRight: contentRight,
    contentWidth: contentWidth,
    charWidth: charWidth,
  );
}

/// Splits a centered short title from a far-right watermark/stamp fragment if
/// the platform OCR merged them into one line with a huge horizontal gap.
List<OcrLineBox> _splitWideWatermarkFragments(List<OcrLineBox> lines) {
  final out = <OcrLineBox>[];
  for (final line in lines) {
    if (line.words.length < 2) {
      out.add(line);
      continue;
    }
    final words = [...line.words]..sort((a, b) => a.left.compareTo(b.left));
    final h = math.max(0.01, line.bottom - line.top);
    var splitIdx = -1;
    var widestGap = 0.0;
    for (var i = 1; i < words.length; i++) {
      final gap = words[i].left - words[i - 1].right;
      if (gap > math.max(0.06, h * 3.2) && gap > widestGap) {
        widestGap = gap;
        splitIdx = i;
      }
    }
    if (splitIdx <= 0) {
      out.add(line);
      continue;
    }
    final leftWords = words.sublist(0, splitIdx);
    final rightWords = words.sublist(splitIdx);
    final leftText = _cleanLineText(leftWords.map((w) => w.text).join(' '));
    final rightText = _cleanLineText(rightWords.map((w) => w.text).join(' '));
    final leftBox = _boxFromWords(leftText, leftWords);
    final rightBox = _boxFromWords(rightText, rightWords);
    final leftCenter = (leftBox.left + leftBox.right) * 0.5;
    final looksLikeCenteredLeftAndSideNoise =
        (leftCenter - 0.5).abs() <= 0.11 &&
        _visualCharUnits(leftText) <= 18 &&
        (_isWatermarkLike(rightText) || rightBox.left >= 0.52);
    if (looksLikeCenteredLeftAndSideNoise) {
      out.add(leftBox);
      if (!_isWatermarkLike(rightText)) {
        out.add(rightBox);
      }
      continue;
    }
    out.add(line);
  }
  return out;
}

bool _isWatermarkLike(String text) {
  final t = text.trim();
  if (t.isEmpty) return false;
  return RegExp(
    r'(公众号|微信公众号|关注公众号|扫码关注|微信搜索|QQ群|仅供学习参考|版权所有)',
  ).hasMatch(t);
}

OcrLineBox _boxFromWords(String text, List<OcrWordBox> words) => OcrLineBox(
  text: text,
  left: words.map((w) => w.left).reduce(math.min),
  top: words.map((w) => w.top).reduce(math.min),
  right: words.map((w) => w.right).reduce(math.max),
  bottom: words.map((w) => w.bottom).reduce(math.max),
  words: words,
);

/// Extracts cells from a visual row for table detection.
List<_Cell> _extractRowCells(List<OcrLineBox> row, _LayoutMetrics metrics) {
  final cells = <_Cell>[];
  final minGap = math.max(0.032, metrics.charWidth * 2.1);

  for (final line in row) {
    if (line.words.length >= 2) {
      final words = [...line.words]..sort((a, b) => a.left.compareTo(b.left));
      final groups = <List<OcrWordBox>>[
        [words.first],
      ];
      for (var i = 1; i < words.length; i++) {
        final gap = words[i].left - groups.last.last.right;
        if (gap >= minGap) {
          groups.add([words[i]]);
        } else {
          groups.last.add(words[i]);
        }
      }
      for (final g in groups) {
        final t = _cleanLineText(g.map((w) => w.text).join(' '));
        if (t.isEmpty) continue;
        cells.add(
          _Cell(
            text: t,
            left: g.map((w) => w.left).reduce(math.min),
            right: g.map((w) => w.right).reduce(math.max),
          ),
        );
      }
    } else {
      final t = _cleanLineText(line.text);
      if (t.isNotEmpty) {
        cells.add(_Cell(text: t, left: line.left, right: line.right));
      }
    }
  }
  cells.sort((a, b) => a.left.compareTo(b.left));

  // Merge adjacent cells that are closer than minGap.
  final merged = <_Cell>[];
  for (final cell in cells) {
    if (merged.isEmpty) {
      merged.add(cell);
      continue;
    }
    final prev = merged.last;
    if (cell.left - prev.right < minGap * 0.65) {
      merged[merged.length - 1] = _Cell(
        text: _joinInlineFragments(prev.text, cell.text),
        left: prev.left,
        right: math.max(prev.right, cell.right),
      );
    } else {
      merged.add(cell);
    }
  }
  return merged;
}

Map<int, _TableSpan> _detectTableRowRanges(
  List<List<OcrLineBox>> rows,
  _LayoutMetrics metrics,
) {
  final ranges = <int, _TableSpan>{};
  if (rows.length < 2) return ranges;

  final rowCells = [for (final r in rows) _extractRowCells(r, metrics)];

  bool isChoiceOptionsRow(List<_Cell> cells) {
    if (cells.isEmpty) return false;
    var optionCount = 0;
    for (final c in cells) {
      if (RegExp(r'^[A-H]\s*[.、．)）]\s*\S').hasMatch(c.text)) {
        optionCount++;
      }
    }
    return optionCount >= 2;
  }

  bool looksLikeTwoColumnProse(List<List<_Cell>> candidateRows) {
    if (candidateRows.any((r) => r.length >= 3)) return false;
    var longCellCount = 0;
    var sentencePunctCount = 0;
    var totalCells = 0;
    for (final r in candidateRows) {
      for (final c in r) {
        totalCells++;
        final units = _visualCharUnits(c.text);
        if (units >= 16 || (c.right - c.left) >= 0.34) longCellCount++;
        if (RegExp(r'[，。；,.;]').hasMatch(c.text)) sentencePunctCount++;
      }
    }
    if (totalCells == 0) return false;
    // Two-column book/exam prose has wide sentences spanning ~40% of page width.
    return (longCellCount / totalCells) >= 0.55 &&
        (sentencePunctCount / totalCells) >= 0.35;
  }

  bool cellsAlignWithSeed(List<_Cell> candidate, List<double> seedLefts) {
    final tol = math.max(0.062, metrics.charWidth * 3.0);
    var hits = 0;
    for (final c in candidate) {
      if (seedLefts.any((x) => (c.left - x).abs() <= tol)) {
        hits++;
      }
    }
    return hits >= math.min(2, candidate.length);
  }

  bool isContinuationRowCandidate(
    int idx,
    List<double> seedLefts,
    double prevBottom,
  ) {
    final cells = rowCells[idx];
    if (cells.isEmpty || cells.length >= 2) return false;
    if (isChoiceOptionsRow(cells)) return false;
    final single = cells.first;
    if (_isDividerText(single.text)) return false;
    // Do not swallow a clear new section heading into the preceding table.
    if (RegExp(
      r'^(?:第[一二三四五六七八九十百千0-9]+[篇部章节讲回课单元]|[一二三四五六七八九十]+[、.．]\s*\S|Chapter\s+\d|Part\s+\d)',
      caseSensitive: false,
    ).hasMatch(single.text)) {
      return false;
    }
    final curTop = rows[idx].map((e) => e.top).reduce(math.min);
    final gap = curTop - prevBottom;
    final alignTol = math.max(0.062, metrics.charWidth * 3.0);
    final alignsColumn = seedLefts.any((x) => (single.left - x).abs() <= alignTol);
    if (!alignsColumn) return false;
    // Case 1: tightly wrapped line continuing a cell right below the previous row.
    if (gap <= metrics.medianHeight * 1.25 &&
        (single.right - single.left) < metrics.contentWidth * 0.72) {
      return true;
    }
    // Case 2: sparse row sandwiched between multi-column table rows.
    if (idx + 1 < rows.length &&
        rowCells[idx + 1].length >= 2 &&
        !isChoiceOptionsRow(rowCells[idx + 1]) &&
        gap <= metrics.medianHeight * 2.6) {
      final curBottom = rows[idx].map((e) => e.bottom).reduce(math.max);
      final nextTop = rows[idx + 1].map((e) => e.top).reduce(math.min);
      if (nextTop - curBottom <= metrics.medianHeight * 3.8 &&
          cellsAlignWithSeed(rowCells[idx + 1], seedLefts)) {
        return true;
      }
    }
    return false;
  }

  var i = 0;
  while (i < rows.length) {
    if (rowCells[i].length < 2 || isChoiceOptionsRow(rowCells[i])) {
      i++;
      continue;
    }
    final seedLefts = <double>[for (final c in rowCells[i]) c.left];
    var j = i + 1;
    var multiColCount = 1;
    var singleColCount = 0;
    while (j < rows.length) {
      final prevBottom = rows[j - 1].map((e) => e.bottom).reduce(math.max);
      final curTop = rows[j].map((e) => e.top).reduce(math.min);
      final gap = curTop - prevBottom;
      if (rowCells[j].length >= 2 && !isChoiceOptionsRow(rowCells[j])) {
        final aligned = cellsAlignWithSeed(rowCells[j], seedLefts);
        final maxGap = aligned
            ? metrics.medianHeight * 3.8
            : metrics.medianHeight * 2.6;
        if (gap > maxGap) break;
        for (final c in rowCells[j]) {
          if (!seedLefts.any((x) => (c.left - x).abs() <= 0.055)) {
            seedLefts.add(c.left);
          }
        }
        multiColCount++;
        j++;
        continue;
      }
      if (isContinuationRowCandidate(j, seedLefts, prevBottom)) {
        singleColCount++;
        j++;
        continue;
      }
      break;
    }
    final spanLen = j - i;
    if (multiColCount >= 2 &&
        spanLen >= 2 &&
        singleColCount <= (spanLen * 0.45).floor()) {
      final slice = rowCells.sublist(i, j);
      final multiColSlice = [for (final r in slice) if (r.length >= 2) r];
      if (!looksLikeTwoColumnProse(multiColSlice)) {
        final colEdges = _clusterTableColumns(multiColSlice, metrics);
        if (colEdges != null && colEdges.length >= 2) {
          // Verify most multi-column rows actually populate >= 2 distinct columns cleanly.
          var validRows = 0;
          for (final r in multiColSlice) {
            final assigned = <int>{};
            for (final c in r) {
              assigned.add(_assignColumn(c.left, colEdges));
            }
            if (assigned.length >= 2) validRows++;
          }
          if (validRows >= 2 && validRows >= (multiColSlice.length * 0.7).ceil()) {
            ranges[i] = _TableSpan(endExclusive: j, columnEdges: colEdges);
          }
        }
      }
    }
    i = j;
  }
  return ranges;
}

List<double>? _clusterTableColumns(
  List<List<_Cell>> tableRows,
  _LayoutMetrics metrics,
) {
  final allLefts = <double>[
    for (final r in tableRows)
      for (final c in r) c.left,
  ]..sort();
  if (allLefts.length < 4) return null;

  final clusterTol = math.max(0.055, metrics.charWidth * 2.8);
  final clusters = <List<double>>[];
  for (final x in allLefts) {
    if (clusters.isEmpty || x - clusters.last.last > clusterTol) {
      clusters.add([x]);
    } else {
      clusters.last.add(x);
    }
  }
  // Keep column anchors supported by at least 2 rows (or >= 50% of rows).
  final minSupport = math.max(2, (tableRows.length * 0.45).floor());
  final anchors = <double>[
    for (final cl in clusters)
      if (cl.length >= minSupport)
        cl.reduce((a, b) => a + b) / cl.length,
  ];
  if (anchors.length < 2 || anchors.length > 8) return null;
  anchors.sort();
  return anchors;
}

int _assignColumn(double left, List<double> anchors) {
  var bestIdx = 0;
  var bestDist = (left - anchors[0]).abs();
  for (var i = 1; i < anchors.length; i++) {
    final d = (left - anchors[i]).abs();
    if (d < bestDist) {
      bestDist = d;
      bestIdx = i;
    }
  }
  return bestIdx;
}

String _buildMarkdownTable(
  List<List<OcrLineBox>> rows,
  List<double> columnEdges,
) {
  final cols = columnEdges.length;
  final metrics = _computeLayoutMetrics([for (final r in rows) ...r]);

  // Estimate typical vertical gap between consecutive multi-column rows so
  // tightly wrapped cell continuation lines merge into the previous row cleanly.
  final multiRowGaps = <double>[];
  double? prevMultiBottom;
  for (final r in rows) {
    final cells = _extractRowCells(r, metrics);
    final top = r.map((e) => e.top).reduce(math.min);
    final bottom = r.map((e) => e.bottom).reduce(math.max);
    if (cells.length >= 2) {
      if (prevMultiBottom != null) {
        final gap = top - prevMultiBottom;
        if (gap > 0) multiRowGaps.add(gap);
      }
      prevMultiBottom = bottom;
    }
  }
  multiRowGaps.sort();
  final typicalRowGap = multiRowGaps.isEmpty
      ? metrics.medianHeight * 1.4
      : _percentile(multiRowGaps, 0.5);

  final grid = <List<String>>[];
  double? lastRowBottom;
  int lastPopulatedCols = 0;

  for (final r in rows) {
    final cells = _extractRowCells(r, metrics);
    final rowTop = r.map((e) => e.top).reduce(math.min);
    final rowBottom = r.map((e) => e.bottom).reduce(math.max);
    final lineCols = List<String>.filled(cols, '');
    final populated = <int>[];
    for (final c in cells) {
      final idx = _assignColumn(c.left, columnEdges);
      final escaped = c.text.replaceAll('|', r'\|').trim();
      if (escaped.isEmpty) continue;
      if (lineCols[idx].isEmpty) {
        lineCols[idx] = escaped;
        populated.add(idx);
      } else {
        lineCols[idx] = _joinInlineFragments(lineCols[idx], escaped);
      }
    }
    if (populated.isEmpty) continue;

    final gap = lastRowBottom == null ? 999.0 : (rowTop - lastRowBottom);
    final isWrappedContinuation =
        grid.length >= 2 &&
        populated.length == 1 &&
        lastPopulatedCols >= 2 &&
        gap <= math.max(metrics.medianHeight * 1.15, typicalRowGap * 0.52) &&
        grid.last[populated.first].isNotEmpty;

    if (isWrappedContinuation) {
      final colIdx = populated.first;
      grid.last[colIdx] = _joinWrappedLines(grid.last[colIdx], lineCols[colIdx]);
      lastRowBottom = math.max(lastRowBottom!, rowBottom);
      continue;
    }

    grid.add(lineCols);
    lastRowBottom = rowBottom;
    lastPopulatedCols = populated.length;
  }
  if (grid.length < 2) return '';
  final buf = StringBuffer();
  buf.writeln('| ${grid.first.join(' | ')} |');
  buf.writeln('| ${List.filled(cols, '---').join(' | ')} |');
  for (var i = 1; i < grid.length; i++) {
    buf.writeln('| ${grid[i].join(' | ')} |');
  }
  return buf.toString().trimRight();
}

({List<_DocBlock> blocks, int headings, int listItems}) _formatProseSegment(
  List<OcrLineBox> lines,
  _LayoutMetrics metrics,
) {
  final blocks = <_DocBlock>[];
  var headings = 0;
  var listItems = 0;
  var primaryH1Height = 0.0;

  final contentCenter = (metrics.contentLeft + metrics.contentRight) * 0.5;

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final text = line.text.trim();
    if (text.isEmpty) continue;

    // 1. Decorative horizontal divider
    if (_isDividerText(text)) {
      if (blocks.isEmpty || blocks.last.kind != _BlockKind.divider) {
        blocks.add(_DocBlock(kind: _BlockKind.divider, text: '---', lastLine: line));
      }
      continue;
    }

    // 2. Skip isolated side watermark lines only when clearly detached and pure watermark.
    if (_isWatermarkLike(text) && _visualCharUnits(text) <= 18) {
      continue;
    }

    final prevLine = i > 0 ? lines[i - 1] : null;
    final nextLine = i + 1 < lines.length ? lines[i + 1] : null;
    final gapBefore = prevLine == null ? 999.0 : (line.top - prevLine.bottom);
    final gapAfter = nextLine == null ? 999.0 : (nextLine.top - line.bottom);

    // 3. Multi-choice options packed on one line (e.g. "A. xxx  B. yyy  C. zzz")
    final splitChoices = _splitInlineChoiceOptions(text);
    if (splitChoices != null) {
      for (final opt in splitChoices) {
        blocks.add(
          _DocBlock(
            kind: _BlockKind.listItem,
            text: opt.body,
            listPrefix: '- **${opt.label}.** ',
            indent: _indentLevel(line.left, metrics),
            lastLine: line,
            startLeft: line.left,
            isListContinuationCandidate: true,
          ),
        );
        listItems++;
      }
      continue;
    }

    // 4. Explicit list markers (task / bullet / ordered / option)
    final listMatch = _matchListItem(text);
    if (listMatch != null) {
      blocks.add(
        _DocBlock(
          kind: _BlockKind.listItem,
          text: listMatch.body,
          listPrefix: listMatch.prefix,
          indent: _indentLevel(line.left, metrics),
          lastLine: line,
          startLeft: line.left,
          isListContinuationCandidate: true,
        ),
      );
      listItems++;
      continue;
    }

    // 5. Heading detection (geometry + semantic section headers)
    var headingLevel = _detectHeadingLevel(
      line: line,
      metrics: metrics,
      contentCenter: contentCenter,
      gapBefore: gapBefore,
      gapAfter: gapAfter,
      index: i,
    );
    if (headingLevel > 0) {
      final lineH = line.bottom - line.top;
      if (headingLevel == 1) {
        if (primaryH1Height > 0 && lineH < primaryH1Height * 0.92) {
          headingLevel = 2;
        } else {
          primaryH1Height = math.max(primaryH1Height, lineH);
        }
      }
      blocks.add(
        _DocBlock(
          kind: _BlockKind.heading,
          level: headingLevel,
          text: text,
          lastLine: line,
          startLeft: line.left,
        ),
      );
      headings++;
      continue;
    }

    // 6. Decide whether to merge this line as a wrapped continuation of the previous block
    if (blocks.isNotEmpty) {
      final prev = blocks.last;
      final prevBox = prev.lastLine;
      if (prevBox != null &&
          _shouldMergeWithPrevious(
            prevBlock: prev,
            prevBox: prevBox,
            curBox: line,
            metrics: metrics,
          )) {
        prev.text = _joinWrappedLines(prev.text, text);
        prev.lastLine = line;
        continue;
      }
    }

    // 7. Blockquote detection (indented narrower block)
    final looksQuoted =
        line.left >= metrics.contentLeft + metrics.charWidth * 2.4 &&
        line.right <= metrics.contentRight - metrics.charWidth * 1.4 &&
        !_isCentered(line, metrics, contentCenter) &&
        _visualCharUnits(text) >= 8;
    if (looksQuoted &&
        (blocks.isEmpty ||
            blocks.last.kind == _BlockKind.quote ||
            gapBefore >= metrics.typicalGap * 1.25)) {
      blocks.add(
        _DocBlock(
          kind: _BlockKind.quote,
          text: text,
          lastLine: line,
          startLeft: line.left,
        ),
      );
      continue;
    }

    // 8. Start a new paragraph
    blocks.add(
      _DocBlock(
        kind: _BlockKind.paragraph,
        text: text,
        lastLine: line,
        startLeft: line.left,
      ),
    );
  }

  return (blocks: blocks, headings: headings, listItems: listItems);
}

bool _isDividerText(String text) {
  final compact = text.replaceAll(RegExp(r'\s+'), '');
  if (compact.length < 5) return false;
  final symbols = RegExp(r'[☆★✦✧◇◆○●─━═—\-=_~·•*+]').allMatches(compact).length;
  return symbols / compact.length >= 0.85;
}

bool _isCentered(
  OcrLineBox line,
  _LayoutMetrics metrics,
  double contentCenter,
) {
  final width = line.right - line.left;
  if (width >= metrics.contentWidth * 0.68 || width >= 0.62) return false;
  final lineCenter = (line.left + line.right) * 0.5;
  final distContent = (lineCenter - contentCenter).abs();
  final distPage = (lineCenter - 0.5).abs();
  return math.min(distContent, distPage) <= 0.065;
}

int _detectHeadingLevel({
  required OcrLineBox line,
  required _LayoutMetrics metrics,
  required double contentCenter,
  required double gapBefore,
  required double gapAfter,
  required int index,
}) {
  final text = line.text.trim();
  final units = _visualCharUnits(text);
  if (units > 46) return 0;

  final h = line.bottom - line.top;
  final heightRatio = h / metrics.medianHeight;
  final centered = _isCentered(line, metrics, contentCenter);
  final endsSentence = RegExp(r'[。！？；.!?;]$').hasMatch(text);
  final spacious =
      index == 0 ||
      gapBefore >= math.max(metrics.typicalGap * 1.3, metrics.medianHeight * 0.55) ||
      gapAfter >= math.max(metrics.typicalGap * 1.3, metrics.medianHeight * 0.55);

  // Semantic Chinese major section titles: 一、二、三、 / 第一章 / 第1节
  if (RegExp(r'^第[一二三四五六七八九十百千0-9]+[篇部章]\b').hasMatch(text) &&
      units <= 34) {
    return heightRatio >= 1.3 ? 1 : 2;
  }
  if (RegExp(r'^[一二三四五六七八九十]+[、.．]\s*\S+').hasMatch(text) &&
      units <= 44 &&
      !RegExp(r'[。！？]$').hasMatch(text)) {
    return heightRatio >= 1.25 ? 2 : 3;
  }
  if (RegExp(r'^第[一二三四五六七八九十0-9]+[节讲回课单元]').hasMatch(text) &&
      units <= 36) {
    return 3;
  }
  // Semantic English section headers
  if (RegExp(
        r'^(Chapter|Part|Section|Unit|Module)\s+[0-9IVX]+(\b|[:.\s-])',
        caseSensitive: false,
      ).hasMatch(text) &&
      units <= 40 &&
      !endsSentence) {
    return RegExp(r'^(Chapter|Part)\b', caseSensitive: false).hasMatch(text)
        ? 2
        : 3;
  }
  // Numbered hierarchical heading like "1.2 Background" (no trailing period)
  if (RegExp(r'^\d+\.\d+(\.\d+)?\s+\S+').hasMatch(text) &&
      units <= 36 &&
      !endsSentence &&
      spacious) {
    return 3;
  }

  // Geometric H1: significantly larger font height
  if (heightRatio >= 1.42 && units <= 32 && !endsSentence) {
    return 1;
  }
  // Geometric centered title (e.g. "试题册", "敬告考生")
  if (centered &&
      units <= 26 &&
      !endsSentence &&
      !RegExp(r'[，,;:]').hasMatch(text) &&
      (heightRatio >= 1.10 || spacious)) {
    return heightRatio >= 1.28 || (index == 0 && heightRatio >= 1.12) ? 1 : 2;
  }
  // Geometric H2: clearly taller than body text and standalone
  if (heightRatio >= 1.22 && units <= 34 && !endsSentence && spacious) {
    return 2;
  }
  return 0;
}

({String prefix, String body})? _matchListItem(String text) {
  // Task list: [ ] / [x] / ☐ / ☑
  final taskMatch = RegExp(r'^(\[([ xX✓✔])\]|([☐□])|([☑☒■✓✔]))\s*(.+)$')
      .firstMatch(text);
  if (taskMatch != null) {
    final checked =
        (taskMatch.group(2) != null && taskMatch.group(2)!.trim().isNotEmpty) ||
        taskMatch.group(4) != null;
    final body = taskMatch.group(5)!.trim();
    if (body.isNotEmpty) {
      return (prefix: checked ? '- [x] ' : '- [ ] ', body: body);
    }
  }

  // Bullet list
  final bulletSym = RegExp(r'^[•▪▫●○◆◇➤➢▸▹]\s*(.+)$').firstMatch(text);
  if (bulletSym != null) {
    final body = bulletSym.group(1)!.trim();
    if (body.isNotEmpty) return (prefix: '- ', body: body);
  }
  final dashBullet = RegExp(r'^[-–—*·]\s+(.+)$').firstMatch(text);
  if (dashBullet != null) {
    final body = dashBullet.group(1)!.trim();
    if (body.isNotEmpty) return (prefix: '- ', body: body);
  }

  // Ordered numeric list: "1. xxx", "1、xxx", "1) xxx", "1）xxx"
  // Decimals like "11.30" have no space after "." so they are never misclassified.
  final numList = RegExp(r'^(\d{1,3})\s*(?:[.．]\s+|[、)）]\s*)(.+)$')
      .firstMatch(text);
  if (numList != null) {
    final num = numList.group(1)!;
    final body = numList.group(2)!.trim();
    if (body.isNotEmpty) return (prefix: '$num. ', body: body);
  }

  // Parenthesized numeric/Chinese sub-items: "(1) xxx" / "（1）xxx" / "① xxx"
  final parenNum = RegExp(r'^[（(](\d{1,3})[)）]\s*(.+)$').firstMatch(text);
  if (parenNum != null) {
    final body = parenNum.group(2)!.trim();
    if (body.isNotEmpty) return (prefix: '${parenNum.group(1)}. ', body: body);
  }
  final circled = RegExp(r'^([①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳])\s*(.+)$')
      .firstMatch(text);
  if (circled != null) {
    final body = circled.group(2)!.trim();
    if (body.isNotEmpty) return (prefix: '- ${circled.group(1)} ', body: body);
  }

  // Single choice option on its own line: "A. xxx" / "B、xxx"
  final choice = RegExp(r'^([A-H])\s*[.、．)）]\s+(.+)$').firstMatch(text);
  if (choice != null) {
    final body = choice.group(2)!.trim();
    if (body.isNotEmpty) {
      return (prefix: '- **${choice.group(1)}.** ', body: body);
    }
  }

  return null;
}

List<({String label, String body})>? _splitInlineChoiceOptions(String text) {
  if (!RegExp(r'^[A-H]\s*[.、．)）]\s*\S').hasMatch(text)) return null;
  final matches = RegExp(r'(?:^|\s+)([A-H])[.、．)）]\s*')
      .allMatches(text)
      .toList();
  if (matches.length < 2) return null;
  final out = <({String label, String body})>[];
  for (var i = 0; i < matches.length; i++) {
    final start = matches[i].end;
    final end = i + 1 < matches.length ? matches[i + 1].start : text.length;
    final body = text.substring(start, end).trim();
    if (body.isEmpty) return null;
    out.add((label: matches[i].group(1)!, body: body));
  }
  // Ensure labels are strictly ascending (A, B, C...) to prevent false positives.
  for (var i = 1; i < out.length; i++) {
    if (out[i].label.codeUnitAt(0) != out[i - 1].label.codeUnitAt(0) + 1) {
      return null;
    }
  }
  return out;
}

int _indentLevel(double left, _LayoutMetrics metrics) {
  final delta = left - metrics.contentLeft;
  if (delta <= metrics.charWidth * 1.4) return 0;
  return (delta / (metrics.charWidth * 2.2)).floor().clamp(0, 3);
}

bool _shouldMergeWithPrevious({
  required _DocBlock prevBlock,
  required OcrLineBox prevBox,
  required OcrLineBox curBox,
  required _LayoutMetrics metrics,
}) {
  if (prevBlock.kind != _BlockKind.paragraph &&
      prevBlock.kind != _BlockKind.listItem &&
      prevBlock.kind != _BlockKind.quote) {
    return false;
  }

  // Reject column jumps (next column starts far above the previous line).
  if (curBox.top < prevBox.top - metrics.medianHeight * 0.5) return false;

  final gap = curBox.top - prevBox.bottom;
  final maxContinueGap = math.max(
    metrics.typicalGap * 1.55,
    metrics.medianHeight * 0.85,
  );
  if (gap > maxContinueGap) return false;

  final prevText = prevBlock.text.trimRight();
  final prevEndsTerminal = RegExp(r'[。！？.!?]$').hasMatch(prevText);
  final prevEndsColon = RegExp(r'[：:]$').hasMatch(prevText);
  final prevNearRightEdge =
      prevBox.right >= metrics.contentRight - metrics.contentWidth * 0.18;

  if (prevEndsColon) return false;

  if (prevBlock.kind == _BlockKind.listItem) {
    // Hanging indent continuation for an ordered/bullet list item.
    final alignedWithItem =
        curBox.left >= prevBlock.startLeft - metrics.charWidth * 0.9 &&
        curBox.left <= prevBlock.startLeft + metrics.charWidth * 4.5;
    if (!alignedWithItem) return false;
    return !prevEndsTerminal || prevNearRightEdge;
  }

  // Standard paragraph: detect Chinese/English first-line paragraph indent.
  final hasFirstLineIndent =
      curBox.left - metrics.contentLeft >= metrics.charWidth * 1.45 &&
      curBox.left - prevBox.left >= metrics.charWidth * 0.95;
  if (hasFirstLineIndent) return false;

  // If previous line clearly stopped early with a sentence terminator, start a new paragraph.
  if (prevEndsTerminal && !prevNearRightEdge) return false;

  return true;
}

String _joinWrappedLines(String prev, String next) {
  final left = prev.trimRight();
  final right = next.trimLeft();
  if (left.isEmpty) return right;
  if (right.isEmpty) return left;

  // English hyphenated line break: "comprehen-" + "sive" -> "comprehensive"
  if (RegExp(r'[A-Za-z]-$').hasMatch(left) &&
      RegExp(r'^[A-Za-z]').hasMatch(right)) {
    return '${left.substring(0, left.length - 1)}$right';
  }
  return _joinInlineFragments(left, right);
}

String _joinInlineFragments(String left, String right) {
  if (left.isEmpty) return right;
  if (right.isEmpty) return left;
  final lastUnit = left.codeUnitAt(left.length - 1);
  final firstUnit = right.codeUnitAt(0);
  if (_isCjkOrFullWidth(lastUnit) || _isCjkOrFullWidth(firstUnit)) {
    return '$left$right';
  }
  return '$left $right';
}

bool _isCjkOrFullWidth(int cu) =>
    (cu >= 0x3000 && cu <= 0x303F) ||
    (cu >= 0x3400 && cu <= 0x4DBF) ||
    (cu >= 0x4E00 && cu <= 0x9FFF) ||
    (cu >= 0xF900 && cu <= 0xFAFF) ||
    (cu >= 0xFF00 && cu <= 0xFFEF);

double _visualCharUnits(String text) {
  var units = 0.0;
  for (var i = 0; i < text.length; i++) {
    final cu = text.codeUnitAt(i);
    if (cu == 0x20 || cu == 0x09) {
      units += 0.35;
    } else if (_isCjkOrFullWidth(cu)) {
      units += 1.0;
    } else {
      units += 0.56;
    }
  }
  return units;
}

double _percentile(List<double> sorted, double p) {
  if (sorted.isEmpty) return 0.0;
  if (sorted.length == 1) return sorted.first;
  final pos = (sorted.length - 1) * p.clamp(0.0, 1.0);
  final lo = pos.floor();
  final hi = pos.ceil();
  if (lo == hi) return sorted[lo];
  final frac = pos - lo;
  return sorted[lo] * (1.0 - frac) + sorted[hi] * frac;
}

String _renderBlocks(List<_DocBlock> blocks) {
  final out = <String>[];
  for (var i = 0; i < blocks.length; i++) {
    final block = blocks[i];
    final prev = i > 0 ? blocks[i - 1] : null;
    final formatted = switch (block.kind) {
      _BlockKind.heading => '${'#' * block.level.clamp(1, 3)} ${block.text}',
      _BlockKind.divider => '---',
      _BlockKind.listItem =>
        '${'  ' * block.indent}${block.listPrefix}${block.text}',
      _BlockKind.quote => '> ${block.text}',
      _BlockKind.paragraph => block.text,
      _BlockKind.table => block.text,
    };

    if (out.isEmpty) {
      out.add(formatted);
      continue;
    }
    // Consecutive list items stay tightly grouped with single newline;
    // distinct structural blocks separate cleanly with a blank line.
    final tightList =
        prev != null &&
        prev.kind == _BlockKind.listItem &&
        block.kind == _BlockKind.listItem;
    final tightQuote =
        prev != null &&
        prev.kind == _BlockKind.quote &&
        block.kind == _BlockKind.quote;
    if (tightList || tightQuote) {
      out.add('\n$formatted');
    } else {
      out.add('\n\n$formatted');
    }
  }
  return out.join().trim();
}
