import 'package:flutter/services.dart';

/// Supported fluorescent highlight colors in annotations (matches main editor).
const annotationHighlightColors = <String>['yellow', 'green', 'blue', 'pink'];

/// A single inline styled span inside an annotation paragraph or table cell.
class AnnotationInlineSpan {
  const AnnotationInlineSpan(
    this.text, {
    this.highlight,
    this.bold = false,
    this.italic = false,
    this.strike = false,
    this.code = false,
  });

  final String text;
  final String? highlight;
  final bool bold;
  final bool italic;
  final bool strike;
  final bool code;
}

/// Source token produced when scanning highlight markers for live editor styling.
class AnnotationHighlightSegment {
  const AnnotationHighlightSegment({
    required this.start,
    required this.contentStart,
    required this.contentEnd,
    required this.end,
    required this.color,
  });

  final int start;
  final int contentStart;
  final int contentEnd;
  final int end;
  final String color;
}

sealed class AnnotationBlock {
  const AnnotationBlock();
}

class AnnotationParagraphBlock extends AnnotationBlock {
  const AnnotationParagraphBlock(this.text);
  final String text;
}

class AnnotationTableBlock extends AnnotationBlock {
  const AnnotationTableBlock(this.rows, {this.hasHeader = true});
  final List<List<String>> rows;
  final bool hasHeader;
}

final _mdTableSepRe = RegExp(
  r'^\s*\|?\s*:?-{1,}:?\s*(\|\s*:?-{1,}:?\s*)+\|?\s*$',
);

final _highlightTokenRe = RegExp(
  r'==(?:\[(yellow|green|blue|pink)\])?([^\r\n]+?)==',
  caseSensitive: false,
);

final _htmlMarkRe = RegExp(
  r'<mark(?:\s+data-(?:recording-)?highlight="(yellow|green|blue|pink)")?\s*>(.*?)</mark>',
  caseSensitive: false,
  dotAll: true,
);

final _htmlRecordingHighlightRe = RegExp(
  r'<span\s+[^>]*data-recording-highlight="(yellow|green|blue|pink)"[^>]*>(.*?)</span>',
  caseSensitive: false,
  dotAll: true,
);

String normalizeAnnotationHighlightColor(String? raw) {
  final lower = (raw ?? '').trim().toLowerCase();
  if (annotationHighlightColors.contains(lower)) return lower;
  return 'yellow';
}

String _wrapHighlight(String text, String color) {
  final norm = normalizeAnnotationHighlightColor(color);
  if (norm == 'yellow') return '==$text==';
  return '==[$norm]$text==';
}

/// Scans all `==...==` and `==[color]...==` highlight segments in [source].
/// Guarantees strictly non-overlapping, in-bounds offsets so a custom
/// `TextEditingController.buildTextSpan` preserves 1:1 character indexing.
List<AnnotationHighlightSegment> scanAnnotationHighlightSegments(
  String source,
) {
  if (source.isEmpty || !source.contains('==')) return const [];
  final out = <AnnotationHighlightSegment>[];
  for (final match in _highlightTokenRe.allMatches(source)) {
    final full = match.group(0)!;
    final colorGroup = match.group(1);
    final inner = match.group(2)!;
    if (inner.trim().isEmpty) continue;
    // Skip accidental `====` or `===` dividers.
    if (RegExp(r'^=+$').hasMatch(inner.trim())) continue;
    final prefixLen = colorGroup == null ? 2 : 2 + 1 + colorGroup.length + 1;
    final contentStart = match.start + prefixLen;
    final contentEnd = match.end - 2;
    if (contentEnd <= contentStart || full.length < 5) continue;
    out.add(
      AnnotationHighlightSegment(
        start: match.start,
        contentStart: contentStart,
        contentEnd: contentEnd,
        end: match.end,
        color: normalizeAnnotationHighlightColor(colorGroup),
      ),
    );
  }
  return out;
}

/// Strips highlight markers from [text], returning the plain inner text.
String stripAnnotationHighlights(String text) {
  var out = text.replaceAllMapped(_highlightTokenRe, (m) => m.group(2) ?? '');
  out = out.replaceAllMapped(_htmlMarkRe, (m) => m.group(2) ?? '');
  out = out.replaceAllMapped(
    _htmlRecordingHighlightRe,
    (m) => m.group(2) ?? '',
  );
  return out;
}

/// Returns the active highlight color at the current selection/caret, if any.
String? activeAnnotationHighlight(TextEditingValue value) {
  final sel = value.selection;
  if (!sel.isValid) return null;
  final segments = scanAnnotationHighlightSegments(value.text);
  if (segments.isEmpty) return null;
  final start = sel.start;
  final end = sel.end;
  for (final seg in segments) {
    if (sel.isCollapsed) {
      if (start >= seg.start && start <= seg.end) return seg.color;
    } else {
      if (start >= seg.start && end <= seg.end) return seg.color;
    }
  }
  return null;
}

/// Applies, switches, toggles, or clears a fluorescent highlight mark on the
/// current [value] selection. Safe around table pipe (`|`) boundaries and
/// multi-line selections.
TextEditingValue applyAnnotationHighlight(
  TextEditingValue value,
  String? color,
) {
  final text = value.text;
  final sel = value.selection;
  final normalizedColor = color == null
      ? null
      : normalizeAnnotationHighlightColor(color);
  final segments = scanAnnotationHighlightSegments(text);

  if (!sel.isValid) {
    if (normalizedColor == null) return value;
    final inserted = _wrapHighlight('', normalizedColor);
    final nextText = '$text$inserted';
    final caret = nextText.length - 2;
    return TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: caret),
    );
  }

  final start = sel.start;
  final end = sel.end;

  // Case 1: Collapsed caret inside an existing highlight segment -> update or remove it.
  if (sel.isCollapsed) {
    for (final seg in segments) {
      if (start >= seg.start && start <= seg.end) {
        final inner = text.substring(seg.contentStart, seg.contentEnd);
        final replacement =
            (normalizedColor == null || seg.color == normalizedColor)
            ? inner
            : _wrapHighlight(inner, normalizedColor);
        final nextText =
            text.substring(0, seg.start) + replacement + text.substring(seg.end);
        final nextOffset =
            (normalizedColor == null || seg.color == normalizedColor)
            ? seg.start + inner.length
            : seg.start + replacement.length - 2;
        return TextEditingValue(
          text: nextText,
          selection: TextSelection.collapsed(offset: nextOffset),
        );
      }
    }
    if (normalizedColor == null) return value;
    final prefix = normalizedColor == 'yellow' ? '==' : '==[$normalizedColor]';
    const suffix = '==';
    final nextText =
        text.substring(0, start) + prefix + suffix + text.substring(end);
    return TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: start + prefix.length),
    );
  }

  // Case 2: Selection falls strictly inside a single existing highlight segment.
  for (final seg in segments) {
    if (start >= seg.start && end <= seg.end) {
      // Selection covers the whole highlight (either inner text or full token).
      final coversAll =
          (start <= seg.contentStart && end >= seg.contentEnd);
      if (coversAll) {
        final inner = text.substring(seg.contentStart, seg.contentEnd);
        if (normalizedColor == null || seg.color == normalizedColor) {
          final nextText =
              text.substring(0, seg.start) + inner + text.substring(seg.end);
          return TextEditingValue(
            text: nextText,
            selection: TextSelection(
              baseOffset: seg.start,
              extentOffset: seg.start + inner.length,
            ),
          );
        } else {
          final wrapped = _wrapHighlight(inner, normalizedColor);
          final prefixLen = wrapped.length - inner.length - 2;
          final nextText =
              text.substring(0, seg.start) + wrapped + text.substring(seg.end);
          return TextEditingValue(
            text: nextText,
            selection: TextSelection(
              baseOffset: seg.start + prefixLen,
              extentOffset: seg.start + prefixLen + inner.length,
            ),
          );
        }
      }
      // Selection is a strict sub-range inside an existing highlight -> split it cleanly.
      final leftPart = text.substring(seg.contentStart, start);
      final midPart = text.substring(start, end);
      final rightPart = text.substring(end, seg.contentEnd);
      final buf = StringBuffer();
      if (leftPart.isNotEmpty) buf.write(_wrapHighlight(leftPart, seg.color));
      final midStartOffset = seg.start + buf.length;
      if (normalizedColor == null || seg.color == normalizedColor) {
        buf.write(midPart);
        final midEndOffset = seg.start + buf.length;
        if (rightPart.isNotEmpty) {
          buf.write(_wrapHighlight(rightPart, seg.color));
        }
        final nextText =
            text.substring(0, seg.start) + buf.toString() + text.substring(seg.end);
        return TextEditingValue(
          text: nextText,
          selection: TextSelection(
            baseOffset: midStartOffset,
            extentOffset: midEndOffset,
          ),
        );
      } else {
        final wrappedMid = _wrapHighlight(midPart, normalizedColor);
        final prefixLen = wrappedMid.length - midPart.length - 2;
        buf.write(wrappedMid);
        if (rightPart.isNotEmpty) {
          buf.write(_wrapHighlight(rightPart, seg.color));
        }
        final nextText =
            text.substring(0, seg.start) + buf.toString() + text.substring(seg.end);
        return TextEditingValue(
          text: nextText,
          selection: TextSelection(
            baseOffset: midStartOffset + prefixLen,
            extentOffset: midStartOffset + prefixLen + midPart.length,
          ),
        );
      }
    }
  }

  // Case 3: General selection (may span plain text, multiple highlights, lines, or table cells).
  final selected = text.substring(start, end);
  if (normalizedColor == null) {
    final cleaned = stripAnnotationHighlights(selected);
    final nextText =
        text.substring(0, start) + cleaned + text.substring(end);
    return TextEditingValue(
      text: nextText,
      selection: TextSelection(
        baseOffset: start,
        extentOffset: start + cleaned.length,
      ),
    );
  }

  // If the selected slice contains newlines or table pipes, wrap each non-empty
  // segment individually so Markdown table borders stay valid.
  if (selected.contains('\n') || selected.contains('|')) {
    final lines = selected.split('\n');
    final transformed = lines.map((line) {
      if (_mdTableSepRe.hasMatch(line)) return line;
      if (!line.contains('|')) {
        final cleaned = stripAnnotationHighlights(line);
        final trimmed = cleaned.trim();
        if (trimmed.isEmpty) return line;
        final lead = cleaned.indexOf(trimmed);
        final trail = lead + trimmed.length;
        return cleaned.substring(0, lead) +
            _wrapHighlight(trimmed, normalizedColor) +
            cleaned.substring(trail);
      }
      final parts = line.split('|');
      for (var i = 0; i < parts.length; i++) {
        final cleaned = stripAnnotationHighlights(parts[i]);
        final trimmed = cleaned.trim();
        if (trimmed.isEmpty) continue;
        final lead = cleaned.indexOf(trimmed);
        final trail = lead + trimmed.length;
        parts[i] =
            cleaned.substring(0, lead) +
            _wrapHighlight(trimmed, normalizedColor) +
            cleaned.substring(trail);
      }
      return parts.join('|');
    }).join('\n');
    final nextText =
        text.substring(0, start) + transformed + text.substring(end);
    return TextEditingValue(
      text: nextText,
      selection: TextSelection(
        baseOffset: start,
        extentOffset: start + transformed.length,
      ),
    );
  }

  final cleaned = stripAnnotationHighlights(selected);
  if (cleaned.trim().isEmpty) return value;
  final wrapped = _wrapHighlight(cleaned, normalizedColor);
  final prefixLen = wrapped.length - cleaned.length - 2;
  final nextText = text.substring(0, start) + wrapped + text.substring(end);
  return TextEditingValue(
    text: nextText,
    selection: TextSelection(
      baseOffset: start + prefixLen,
      extentOffset: start + prefixLen + cleaned.length,
    ),
  );
}

/// Parses inline highlights and basic Markdown formatting (`**bold**`,
/// `*italic*`, `~~strike~~`, `` `code` ``, `<br>`) inside an annotation text.
List<AnnotationInlineSpan> parseAnnotationInlines(String source) {
  if (source.isEmpty) return const [];
  // Normalize HTML <mark> / <span data-recording-highlight> to canonical ==[c]...== first.
  var normalized = source.replaceAllMapped(_htmlMarkRe, (m) {
    final c = normalizeAnnotationHighlightColor(m.group(1));
    return _wrapHighlight(m.group(2) ?? '', c);
  });
  normalized = normalized.replaceAllMapped(_htmlRecordingHighlightRe, (m) {
    final c = normalizeAnnotationHighlightColor(m.group(1));
    return _wrapHighlight(m.group(2) ?? '', c);
  });
  normalized = normalized.replaceAll(
    RegExp(r'<br\s*/?>', caseSensitive: false),
    '\n',
  );

  final out = <AnnotationInlineSpan>[];
  _parseInlineRec(
    normalized,
    out,
    highlight: null,
    bold: false,
    italic: false,
    strike: false,
  );
  return out;
}

void _parseInlineRec(
  String text,
  List<AnnotationInlineSpan> out, {
  required String? highlight,
  required bool bold,
  required bool italic,
  required bool strike,
}) {
  if (text.isEmpty) return;
  final buffer = StringBuffer();
  void flush() {
    if (buffer.isEmpty) return;
    out.add(
      AnnotationInlineSpan(
        buffer.toString(),
        highlight: highlight,
        bold: bold,
        italic: italic,
        strike: strike,
      ),
    );
    buffer.clear();
  }

  var i = 0;
  while (i < text.length) {
    // Escaped character
    if (text[i] == r'\' && i + 1 < text.length) {
      final next = text[i + 1];
      if (r'\`*_=~|[]'.contains(next)) {
        buffer.write(next);
        i += 2;
        continue;
      }
    }

    // Inline code `...`
    if (text[i] == '`') {
      final close = text.indexOf('`', i + 1);
      if (close > i + 1) {
        flush();
        out.add(
          AnnotationInlineSpan(
            text.substring(i + 1, close),
            highlight: highlight,
            bold: bold,
            italic: italic,
            strike: strike,
            code: true,
          ),
        );
        i = close + 1;
        continue;
      }
    }

    // Fluorescent highlight ==[color]...== or ==...==
    if (text.startsWith('==', i)) {
      final match = _highlightTokenRe.matchAsPrefix(text, i);
      if (match != null) {
        final inner = match.group(2)!;
        if (inner.trim().isNotEmpty && !RegExp(r'^=+$').hasMatch(inner.trim())) {
          flush();
          final hlColor = normalizeAnnotationHighlightColor(match.group(1));
          _parseInlineRec(
            inner,
            out,
            highlight: hlColor,
            bold: bold,
            italic: italic,
            strike: strike,
          );
          i = match.end;
          continue;
        }
      }
    }

    // Bold **...**
    if (!bold && text.startsWith('**', i)) {
      final close = text.indexOf('**', i + 2);
      if (close > i + 2) {
        flush();
        _parseInlineRec(
          text.substring(i + 2, close),
          out,
          highlight: highlight,
          bold: true,
          italic: italic,
          strike: strike,
        );
        i = close + 2;
        continue;
      }
    }

    // Strikethrough ~~...~~
    if (!strike && text.startsWith('~~', i)) {
      final close = text.indexOf('~~', i + 2);
      if (close > i + 2) {
        flush();
        _parseInlineRec(
          text.substring(i + 2, close),
          out,
          highlight: highlight,
          bold: bold,
          italic: italic,
          strike: true,
        );
        i = close + 2;
        continue;
      }
    }

    // Italic *...*
    if (!italic &&
        text[i] == '*' &&
        !(i + 1 < text.length && text[i + 1] == '*')) {
      final close = text.indexOf('*', i + 1);
      if (close > i + 1 && !text.substring(i + 1, close).contains('\n')) {
        flush();
        _parseInlineRec(
          text.substring(i + 1, close),
          out,
          highlight: highlight,
          bold: bold,
          italic: true,
          strike: strike,
        );
        i = close + 1;
        continue;
      }
    }

    buffer.write(text[i]);
    i++;
  }
  flush();
}

List<String> _splitPipeRow(String line) {
  var value = line.trim();
  if (value.startsWith('|')) value = value.substring(1);
  if (value.endsWith('|')) {
    var backslashes = 0;
    for (var i = value.length - 2; i >= 0 && value[i] == r'\'; i--) {
      backslashes++;
    }
    if (backslashes.isEven) value = value.substring(0, value.length - 1);
  }
  final cells = <String>[];
  final out = StringBuffer();
  var codeTicks = 0;
  for (var i = 0; i < value.length; i++) {
    final c = value[i];
    if (c == r'\' &&
        i + 1 < value.length &&
        (value[i + 1] == '|' || value[i + 1] == r'\')) {
      out.write(value[++i]);
    } else if (c == '`') {
      var count = 1;
      while (i + 1 < value.length && value[i + 1] == '`') {
        count++;
        i++;
      }
      if (codeTicks == 0) {
        codeTicks = count;
      } else if (codeTicks == count) {
        codeTicks = 0;
      }
      out.write('`' * count);
    } else if (c == '|' && codeTicks == 0) {
      cells.add(out.toString().trim());
      out.clear();
    } else {
      out.write(c);
    }
  }
  cells.add(out.toString().trim());
  return cells;
}

List<List<String>> _normalizeTableRows(List<List<String>> rawRows) {
  var width = 0;
  for (final row in rawRows) {
    if (row.length > width) width = row.length;
  }
  if (width < 2) return const [];
  return [
    for (final row in rawRows)
      if (row.length >= width)
        row.sublist(0, width)
      else
        [...row, ...List.filled(width - row.length, '')],
  ];
}

List<List<String>>? _parseHtmlTableRows(String html) {
  if (!RegExp(r'<table\b', caseSensitive: false).hasMatch(html)) return null;
  final rows = <List<String>>[];
  final trRe = RegExp(r'<tr\b[^>]*>(.*?)</tr>', caseSensitive: false, dotAll: true);
  final cellRe = RegExp(
    r'<t[hd]\b[^>]*>(.*?)</t[hd]>',
    caseSensitive: false,
    dotAll: true,
  );
  for (final trMatch in trRe.allMatches(html)) {
    final trBody = trMatch.group(1) ?? '';
    final cells = <String>[];
    for (final cellMatch in cellRe.allMatches(trBody)) {
      var content = cellMatch.group(1) ?? '';
      content = content.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ');
      content = content.replaceAll(RegExp(r'</p>\s*<p[^>]*>', caseSensitive: false), ' ');
      // Preserve <mark> / data-recording-highlight before stripping other tags.
      content = content.replaceAllMapped(_htmlMarkRe, (m) {
        final c = normalizeAnnotationHighlightColor(m.group(1));
        return _wrapHighlight(m.group(2) ?? '', c);
      });
      content = content.replaceAllMapped(_htmlRecordingHighlightRe, (m) {
        final c = normalizeAnnotationHighlightColor(m.group(1));
        return _wrapHighlight(m.group(2) ?? '', c);
      });
      content = content.replaceAll(RegExp(r'<[^>]+>'), '');
      content = content
          .replaceAll('&nbsp;', ' ')
          .replaceAll('&amp;', '&')
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .replaceAll('&quot;', '"')
          .replaceAll('&#39;', "'")
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      cells.add(content);
    }
    if (cells.isNotEmpty) rows.add(cells);
  }
  if (rows.isEmpty) return null;
  final normalized = _normalizeTableRows(rows);
  return normalized.isNotEmpty && normalized.first.length >= 2
      ? normalized
      : null;
}

bool _isTsvLine(String line) {
  if (!line.contains('\t')) return false;
  final cells = line.split('\t').map((e) => e.trim()).toList();
  return cells.length >= 2 && cells.any((c) => c.isNotEmpty);
}

List<String> _splitTsvLine(String line) {
  // Collapse consecutive tabs used for visual alignment into a single delimiter
  // only when splitting on single tabs creates spurious empty columns while
  // adjacent rows match non-empty tab runs. Default to standard single-tab split.
  return line.split('\t').map((e) => e.trim()).toList();
}

/// Parses an annotation body into paragraphs and tables.
/// Automatically recognizes:
/// 1) Standard GFM Markdown tables (`| a | b |\n| --- | --- |\n| 1 | 2 |`)
/// 2) Headerless pipe tables (2+ consecutive lines with matching `|` columns)
/// 3) Tab-separated tables (TSV, 2+ consecutive lines with `\t` and 2+ columns)
/// 4) Raw HTML `<table>...</table>` blocks
List<AnnotationBlock> parseAnnotationBlocks(String source) {
  final normalized = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (normalized.trim().isEmpty) return const [];

  // Handle inline HTML <table> blocks if pasted directly.
  if (RegExp(r'<table\b', caseSensitive: false).hasMatch(normalized)) {
    final tableRe = RegExp(
      r'<table\b[^>]*>.*?</table>',
      caseSensitive: false,
      dotAll: true,
    );
    final blocks = <AnnotationBlock>[];
    var cursor = 0;
    for (final match in tableRe.allMatches(normalized)) {
      if (match.start > cursor) {
        blocks.addAll(
          parseAnnotationBlocks(normalized.substring(cursor, match.start)),
        );
      }
      final rows = _parseHtmlTableRows(match.group(0)!);
      if (rows != null) {
        blocks.add(AnnotationTableBlock(rows, hasHeader: true));
      } else {
        blocks.add(AnnotationParagraphBlock(match.group(0)!));
      }
      cursor = match.end;
    }
    if (cursor < normalized.length) {
      blocks.addAll(parseAnnotationBlocks(normalized.substring(cursor)));
    }
    return blocks;
  }

  final lines = normalized.split('\n');
  final blocks = <AnnotationBlock>[];
  final plain = <String>[];

  void flushPlain() {
    while (plain.isNotEmpty && plain.first.trim().isEmpty) {
      plain.removeAt(0);
    }
    while (plain.isNotEmpty && plain.last.trim().isEmpty) {
      plain.removeLast();
    }
    if (plain.isNotEmpty) {
      blocks.add(AnnotationParagraphBlock(plain.join('\n')));
      plain.clear();
    }
  }

  var i = 0;
  while (i < lines.length) {
    final line = lines[i];

    // 1) Standard Markdown table (header + separator row)
    if (i + 1 < lines.length &&
        line.contains('|') &&
        _mdTableSepRe.hasMatch(lines[i + 1])) {
      final header = _splitPipeRow(line);
      final sep = _splitPipeRow(lines[i + 1]);
      if (header.length >= 2 &&
          sep.length >= 2 &&
          (header.length - sep.length).abs() <= 1) {
        flushPlain();
        final rows = <List<String>>[header];
        i += 2;
        while (i < lines.length &&
            lines[i].trim().isNotEmpty &&
            lines[i].contains('|')) {
          final next = _splitPipeRow(lines[i]);
          if (next.length < 2) break;
          rows.add(next);
          i++;
        }
        final tableRows = _normalizeTableRows(rows);
        if (tableRows.isNotEmpty) {
          blocks.add(AnnotationTableBlock(tableRows, hasHeader: true));
          continue;
        }
      }
    }

    // 2) Shorthand pipe table (2+ consecutive lines containing `|` with consistent col count >= 2)
    if (line.contains('|') && !_mdTableSepRe.hasMatch(line)) {
      final firstCells = _splitPipeRow(line);
      if (firstCells.length >= 2) {
        var j = i + 1;
        final candidate = <List<String>>[firstCells];
        while (j < lines.length &&
            lines[j].trim().isNotEmpty &&
            lines[j].contains('|') &&
            !_mdTableSepRe.hasMatch(lines[j])) {
          final nextCells = _splitPipeRow(lines[j]);
          if (nextCells.length != firstCells.length) break;
          candidate.add(nextCells);
          j++;
        }
        if (candidate.length >= 2) {
          flushPlain();
          blocks.add(
            AnnotationTableBlock(
              _normalizeTableRows(candidate),
              hasHeader: true,
            ),
          );
          i = j;
          continue;
        }
      }
    }

    // 3) Tab-separated table (TSV): 2+ consecutive lines with `\t`
    if (_isTsvLine(line)) {
      final firstCells = _splitTsvLine(line);
      var j = i + 1;
      final candidate = <List<String>>[firstCells];
      while (j < lines.length && _isTsvLine(lines[j])) {
        final nextCells = _splitTsvLine(lines[j]);
        if ((nextCells.length - firstCells.length).abs() > 2) break;
        candidate.add(nextCells);
        j++;
      }
      if (candidate.length >= 2) {
        flushPlain();
        final normalizedRows = _normalizeTableRows(candidate);
        if (normalizedRows.isNotEmpty) {
          blocks.add(AnnotationTableBlock(normalizedRows, hasHeader: true));
          i = j;
          continue;
        }
      }
    }

    plain.add(line);
    i++;
  }

  flushPlain();
  return blocks;
}

/// Formats a 2D table row list into a clean standard Markdown table string.
String formatMarkdownTable(List<List<String>> rows) {
  final normalized = _normalizeTableRows(rows);
  if (normalized.isEmpty) return '';
  String escapeCell(String raw) =>
      raw.trim().replaceAll('\n', '<br>').replaceAll('|', r'\|');
  final cols = normalized.first.length;
  final out = StringBuffer();
  out.writeln(
    '| ${normalized.first.map(escapeCell).join(' | ')} |',
  );
  out.writeln('| ${List.filled(cols, '---').join(' | ')} |');
  for (var r = 1; r < normalized.length; r++) {
    out.writeln('| ${normalized[r].map(escapeCell).join(' | ')} |');
  }
  return out.toString().trimRight();
}

final _cjkCharRe = RegExp(r'[\u4e00-\u9fff]');
final _latinWordRe = RegExp(r'[A-Za-z]');

/// Heuristically splits space-separated bilingual / multi-column table lines
/// (e.g. copied from web/AI tables where tabs were flattened to single spaces).
List<List<String>>? _tryHeuristicSpaceTable(List<String> nonEmptyLines) {
  if (nonEmptyLines.length < 2) return null;

  // 1) Multi-space (2+ spaces or full-width ideographic space) alignment
  final multiSplit = nonEmptyLines
      .map(
        (l) => l
            .trim()
            .split(RegExp(r'(?: {2,}|\u3000+)'))
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList(),
      )
      .toList();
  final firstLen = multiSplit.first.length;
  if (firstLen >= 2 &&
      multiSplit.every((r) => r.length == firstLen)) {
    return multiSplit;
  }

  // 2) Exact single-space column match across all rows (e.g. `单词 词性 释义\napple n. 苹果`)
  final singleSplit = nonEmptyLines
      .map((l) => l.trim().split(RegExp(r'\s+')).toList())
      .toList();
  final headerCols = singleSplit.first.length;
  if (headerCols >= 2 &&
      headerCols <= 6 &&
      singleSplit.every((r) => r.length == headerCols)) {
    return singleSplit;
  }

  // 3) Bilingual 3-column or 2-column table where the header has `headerCols`
  //    short labels (2..4) and data rows end with a CJK translation column
  //    (like: `普通表达 六级推荐表达 中文` / `learn new things acquire new knowledge 获取新知识`).
  if (headerCols == 2 || headerCols == 3) {
    final headerHasCjk = singleSplit.first.any((t) => _cjkCharRe.hasMatch(t));
    if (headerHasCjk) {
      final parsed = <List<String>>[singleSplit.first];
      var validDataRows = 0;
      for (var r = 1; r < nonEmptyLines.length; r++) {
        final line = nonEmptyLines[r].trim();
        final cjkMatch = _cjkCharRe.firstMatch(line);
        if (headerCols == 2) {
          if (cjkMatch != null && cjkMatch.start > 0) {
            final left = line.substring(0, cjkMatch.start).trim();
            final right = line.substring(cjkMatch.start).trim();
            if (left.isNotEmpty && right.isNotEmpty) {
              parsed.add([left, right]);
              validDataRows++;
              continue;
            }
          }
          if (singleSplit[r].length == 2) {
            parsed.add(singleSplit[r]);
            validDataRows++;
            continue;
          }
          return null;
        }
        // headerCols == 3: try splitting trailing CJK column, then split English half in two.
        if (cjkMatch != null && cjkMatch.start > 0) {
          final prefix = line.substring(0, cjkMatch.start).trim();
          final cn = line.substring(cjkMatch.start).trim();
          final words = prefix.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
          if (words.length >= 2 &&
              _latinWordRe.hasMatch(prefix) &&
              cn.isNotEmpty) {
            final mid = words.length ~/ 2;
            parsed.add([
              words.sublist(0, mid).join(' '),
              words.sublist(mid).join(' '),
              cn,
            ]);
            validDataRows++;
            continue;
          }
        }
        if (singleSplit[r].length == 3) {
          parsed.add(singleSplit[r]);
          validDataRows++;
          continue;
        }
        return null;
      }
      if (validDataRows > 0) return parsed;
    }
  }
  return null;
}

/// Converts pasted or selected tabular text into a clean Markdown table.
/// Returns `null` when [raw] does not look like a table under the given mode.
///
/// - When [allowHeuristic] is `false` (automatic paste): only converts
///   unambiguous HTML `<table>` and TSV (`\t`-separated) tables.
/// - When [allowHeuristic] is `true` (explicit user "Convert to Table" action):
///   also normalizes pipe tables, multi-space aligned tables, and bilingual
///   space-separated column tables.
String? convertTabularTextToMarkdownTable(
  String raw, {
  bool allowHeuristic = false,
}) {
  final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
  if (normalized.isEmpty) return null;

  // 1) HTML table
  final htmlRows = _parseHtmlTableRows(normalized);
  if (htmlRows != null) return formatMarkdownTable(htmlRows);

  final lines = normalized
      .split('\n')
      .map((l) => l.trimRight())
      .where((l) => l.trim().isNotEmpty)
      .toList();
  if (lines.length < 2) return null;

  // 2) Already a standard Markdown table -> normalize if heuristic requested
  if (lines.first.contains('|') && _mdTableSepRe.hasMatch(lines[1])) {
    if (!allowHeuristic) return null;
    final rows = <List<String>>[_splitPipeRow(lines.first)];
    for (var i = 2; i < lines.length; i++) {
      if (lines[i].contains('|')) rows.add(_splitPipeRow(lines[i]));
    }
    final formatted = formatMarkdownTable(rows);
    return formatted.isNotEmpty ? formatted : null;
  }

  // 3) TSV table (every non-empty line has tabs and >= 2 columns)
  if (lines.every(_isTsvLine)) {
    final rows = lines.map(_splitTsvLine).toList();
    final formatted = formatMarkdownTable(rows);
    if (formatted.isNotEmpty) return formatted;
  }

  if (!allowHeuristic) return null;

  // 4) Shorthand pipe table (no separator row)
  if (lines.every((l) => l.contains('|'))) {
    final rows = lines.map(_splitPipeRow).toList();
    if (rows.first.length >= 2) {
      final formatted = formatMarkdownTable(rows);
      if (formatted.isNotEmpty) return formatted;
    }
  }

  // 5) Multi-space / heuristic bilingual space table
  final spaceRows = _tryHeuristicSpaceTable(lines);
  if (spaceRows != null) {
    final formatted = formatMarkdownTable(spaceRows);
    if (formatted.isNotEmpty) return formatted;
  }

  return null;
}

/// Returns true if [source] contains at least one recognized table block.
bool annotationContainsTable(String source) {
  return parseAnnotationBlocks(source).any((b) => b is AnnotationTableBlock);
}

/// Returns true if [source] contains fluorescent highlight syntax.
bool annotationContainsHighlight(String source) {
  return scanAnnotationHighlightSegments(source).isNotEmpty ||
      _htmlMarkRe.hasMatch(source) ||
      _htmlRecordingHighlightRe.hasMatch(source);
}

/// Inserts a Markdown table template at the current selection, OR converts
/// selected/full tabular text into a clean Markdown table when possible.
TextEditingValue insertOrConvertAnnotationTable(
  TextEditingValue value, {
  required bool chinese,
}) {
  final text = value.text;
  final sel = value.selection;

  // 1) If user selected text that looks like tabular data, convert the selection.
  if (sel.isValid && !sel.isCollapsed) {
    final selected = text.substring(sel.start, sel.end);
    final converted = convertTabularTextToMarkdownTable(
      selected,
      allowHeuristic: true,
    );
    if (converted != null) {
      final nextText =
          text.substring(0, sel.start) + converted + text.substring(sel.end);
      return TextEditingValue(
        text: nextText,
        selection: TextSelection(
          baseOffset: sel.start,
          extentOffset: sel.start + converted.length,
        ),
      );
    }
  }

  // 2) If the full body is unconverted tabular text (e.g. TSV or pasted space table),
  //    convert the whole body cleanly.
  if (text.trim().isNotEmpty && !text.contains('\n| ---')) {
    final converted = convertTabularTextToMarkdownTable(
      text,
      allowHeuristic: true,
    );
    if (converted != null && converted != text.trim()) {
      return TextEditingValue(
        text: converted,
        selection: TextSelection.collapsed(offset: converted.length),
      );
    }
  }

  // 3) Otherwise insert a clean 3-column Markdown table template at caret.
  final template = chinese
      ? '| 列1 | 列2 | 列3 |\n| --- | --- | --- |\n| 内容 | 内容 | 内容 |'
      : '| Column 1 | Column 2 | Column 3 |\n| --- | --- | --- |\n| Value | Value | Value |';
  final at = sel.isValid ? sel.start : text.length;
  final end = sel.isValid ? sel.end : text.length;
  final before = text.substring(0, at);
  final after = text.substring(end);
  final needLeadNewline = before.isNotEmpty && !before.endsWith('\n');
  final needTrailNewline = after.isNotEmpty && !after.startsWith('\n');
  final chunk =
      '${needLeadNewline ? '\n' : ''}$template${needTrailNewline ? '\n' : ''}';
  final nextText = before + chunk + after;
  // Select the first header placeholder so user can immediately type over it.
  final firstHeader = chinese ? '列1' : 'Column 1';
  final headerStart =
      before.length + (needLeadNewline ? 1 : 0) + 2; // after "| "
  return TextEditingValue(
    text: nextText,
    selection: TextSelection(
      baseOffset: headerStart,
      extentOffset: headerStart + firstHeader.length,
    ),
  );
}

/// Builds a clean plain-text preview for editor hover tooltips and single-line summaries.
String annotationPlainPreview(String body, {bool chinese = true}) {
  final blocks = parseAnnotationBlocks(body);
  if (blocks.isEmpty) return stripAnnotationHighlights(body).trim();
  final parts = <String>[];
  for (final block in blocks) {
    switch (block) {
      case AnnotationParagraphBlock(:final text):
        final clean = stripAnnotationHighlights(text)
            .replaceAll(RegExp(r'\*\*(.+?)\*\*'), r'$1')
            .replaceAll(RegExp(r'~~(.+?)~~'), r'$1')
            .replaceAll(RegExp(r'`([^`]+)`'), r'$1')
            .trim();
        if (clean.isNotEmpty) parts.add(clean);
      case AnnotationTableBlock(:final rows):
        final rowCount = rows.length;
        final colCount = rows.isEmpty ? 0 : rows.first.length;
        final headers = rows.isEmpty
            ? ''
            : rows.first
                .map((c) => stripAnnotationHighlights(c).trim())
                .where((c) => c.isNotEmpty)
                .take(4)
                .join(' · ');
        final tag = chinese
            ? '[表格 $rowCount×$colCount]'
            : '[Table $rowCount×$colCount]';
        parts.add(headers.isEmpty ? tag : '$tag $headers');
    }
  }
  return parts.join('\n');
}
