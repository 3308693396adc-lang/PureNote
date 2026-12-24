import '../model/document.dart';
import '../model/recording_marks.dart';
import '../vault/note_videos.dart';

class ParsedNote {
  const ParsedNote({
    required this.fields,
    required this.body,
    required this.rawBody,
    required this.complexFrontMatter,
  });

  final Map<String, String> fields;
  final NoteBody body;
  final String rawBody;
  final bool complexFrontMatter;

  bool get protected => body.protected || complexFrontMatter;
}

ParsedNote parseNoteSource(String source) {
  final normalized = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final stripped = normalized.startsWith('\uFEFF')
      ? normalized.substring(1)
      : normalized;
  final split = _splitFrontMatter(stripped);
  final body = parseMarkdown(split.body);
  return ParsedNote(
    fields: split.fields,
    body: body,
    rawBody: split.body,
    complexFrontMatter: split.complex,
  );
}

/// Metadata-only listing path; no Markdown blocks are parsed.
({Map<String, String> fields, String body}) readNoteSummary(String source) {
  final normalized = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final split = _splitFrontMatter(
    normalized.startsWith('\uFEFF') ? normalized.substring(1) : normalized,
  );
  return (fields: split.fields, body: split.body);
}

String writeNoteSource({
  required Map<String, String> fields,
  required List<Block> blocks,
}) {
  final matter = _writeFrontMatter(fields);
  final body = writeMarkdown(blocks).trimRight();
  if (matter.isEmpty) return body.isEmpty ? '' : '$body\n';
  if (body.isEmpty) return '$matter\n';
  return '$matter\n$body\n';
}

NoteBody parseMarkdown(String source) {
  final text = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final lines = text.split('\n');
  final blocks = <Block>[];
  final reasons = <String>[];
  var index = 0;

  while (index < lines.length) {
    final line = lines[index];
    if (line.trim().isEmpty) {
      index++;
      continue;
    }
    if (line.contains('[[') ||
        RegExp(r'\[\^').hasMatch(line) ||
        RegExp(r'^=+$').hasMatch(line.trim())) {
      reasons.add("Extended Markdown syntax is preserved");
    }

    if (line.startsWith('```')) {
      final lang = line.substring(3).trim();
      final code = <String>[];
      index++;
      var closed = false;
      while (index < lines.length) {
        if (lines[index].startsWith('```')) {
          closed = true;
          index++;
          break;
        }
        code.add(lines[index]);
        index++;
      }
      if (!closed) reasons.add("Unclosed code block");
      blocks.add(
        CodeBlock(language: lang.isEmpty ? null : lang, code: code.join('\n')),
      );
      continue;
    }

    if (_invalidRecordingSpan(line)) reasons.add("Unknown or unclosed text formatting is preserved");

    if (_isHeading(line)) {
      final level = _headingLevel(line);
      final content = line.replaceFirst(RegExp(r'^#{1,6}\s+'), '');
      if (level > 3) reasons.add("Heading levels 4 and deeper are preserved outside visual editing");
      blocks.add(
        ParagraphBlock(
          level: level.clamp(1, 3),
          inlines: parseInlines(content),
        ),
      );
      index++;
      continue;
    }

    if (_isDivider(line)) {
      blocks.add(const DividerBlock());
      index++;
      continue;
    }

    final pendingTableStyle = _parseTableStyleComment(line);
    if (pendingTableStyle != null) {
      var probe = index + 1;
      if (probe < lines.length && lines[probe].trim().isEmpty) probe++;
      if (probe < lines.length && _isTableStart(lines, probe)) {
        final parsed = _readTable(
          lines,
          probe,
          tableStyle: pendingTableStyle,
        );
        blocks.add(parsed.block);
        reasons.addAll(parsed.reasons);
        index = parsed.next;
        continue;
      }
    }

    if (_isTableStart(lines, index)) {
      final parsed = _readTable(lines, index);
      blocks.add(parsed.block);
      reasons.addAll(parsed.reasons);
      index = parsed.next;
      continue;
    }

    if (_isListLine(line)) {
      final item = _parseListLine(line);
      if (item.unsupported) reasons.add(item.reason!);
      blocks.add(item.block);
      index++;
      continue;
    }

    if (line.startsWith('>')) {
      final content = line.replaceFirst(RegExp(r'^>\s?'), '');
      blocks.add(QuoteBlock(inlines: parseInlines(content)));
      index++;
      continue;
    }

    if (_isImageLine(line)) {
      final image = _parseImage(line.trim());
      if (image != null) {
        blocks.add(image);
        index++;
        continue;
      }
    }

    if (_unsupportedBlock(line, reasons)) {
      index++;
      continue;
    }

    final paragraph = <String>[line];
    index++;
    while (index < lines.length) {
      final next = lines[index];
      if (next.trim().isEmpty ||
          _isHeading(next) ||
          _isDivider(next) ||
          _isListLine(next) ||
          next.startsWith('>') ||
          next.startsWith('```') ||
          _parseTableStyleComment(next) != null ||
          _isTableStart(lines, index) ||
          _isImageLine(next)) {
        break;
      }
      if (_unsupportedBlock(next, reasons)) break;
      paragraph.add(next);
      index++;
    }
    blocks.add(ParagraphBlock(inlines: _joinParagraphLines(paragraph)));
  }

  return NoteBody(
    blocks: blocks,
    protected: reasons.isNotEmpty,
    reasons: reasons,
  );
}

String writeMarkdown(List<Block> blocks) {
  final out = StringBuffer();
  for (var i = 0; i < blocks.length; i++) {
    final block = blocks[i];
    if (block is ListItemBlock) {
      final group = <ListItemBlock>[block];
      while (i + 1 < blocks.length && blocks[i + 1] is ListItemBlock) {
        i++;
        group.add(blocks[i] as ListItemBlock);
      }
      out.write(_writeList(group));
      if (i != blocks.length - 1) out.write('\n\n');
      continue;
    }
    out.write(_writeBlock(block));
    if (i != blocks.length - 1) out.write('\n\n');
  }
  return out.toString();
}

List<Inline> parseInlines(String input) {
  final parser = _InlineParser(input);
  return mergeRuns(parser.parse());
}

class _FrontSplit {
  const _FrontSplit(this.fields, this.body, this.complex);
  final Map<String, String> fields;
  final String body;
  final bool complex;
}

_FrontSplit _splitFrontMatter(String source) {
  if (!source.startsWith('---\n')) {
    return _FrontSplit(const {}, source, false);
  }
  final end = source.indexOf('\n---\n', 4);
  if (end < 0) return _FrontSplit(const {}, source, false);
  final raw = source.substring(4, end);
  final body = source.substring(end + 5);
  final fields = <String, String>{};
  var complex = false;
  for (final line in raw.split('\n')) {
    if (line.trim().isEmpty) continue;
    final match = RegExp(r'^([A-Za-z0-9_-]+):\s*(.*)$').firstMatch(line);
    if (match == null) {
      complex = true;
      continue;
    }
    fields[match.group(1)!] = _unquote(match.group(2)!.trim());
  }
  return _FrontSplit(fields, body, complex);
}

String _writeFrontMatter(Map<String, String> fields) {
  if (fields.isEmpty) return '';
  final keys = ['id', 'title', 'created', 'updated', 'starred'];
  final ordered = <String>[
    ...keys.where(fields.containsKey),
    ...fields.keys.where((key) => !keys.contains(key)),
  ];
  final lines = ordered.map((key) => '$key: ${_yamlValue(fields[key] ?? '')}');
  return '---\n${lines.join('\n')}\n---';
}

String _yamlValue(String value) {
  if (value.isEmpty) return '""';
  if (RegExp(r'[:#\[\]\{\},&*!|>%@`]|^\s|\s$').hasMatch(value) ||
      value.contains('"')) {
    return '"${value.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
  }
  return value;
}

String _unquote(String value) {
  if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
    return value
        .substring(1, value.length - 1)
        .replaceAll(r'\"', '"')
        .replaceAll(r'\\', r'\');
  }
  if (value.length >= 2 && value.startsWith("'") && value.endsWith("'")) {
    return value.substring(1, value.length - 1);
  }
  return value;
}

bool _isHeading(String line) => RegExp(r'^#{1,6}\s+\S').hasMatch(line);

int _headingLevel(String line) =>
    RegExp(r'^#+').firstMatch(line)!.group(0)!.length;

bool _isDivider(String line) {
  final trimmed = line.trim();
  return trimmed == '---' || trimmed == '***' || trimmed == '___';
}

bool _isListLine(String line) =>
    RegExp(r'^\s*(?:[-*+]|\d+[.)])\s+').hasMatch(line);

bool _isImageLine(String line) =>
    RegExp(r'^\s*!\[[^\]]*\]\([^)]+\)\s*$').hasMatch(line);

String? _parseTableStyleComment(String line) {
  final match = RegExp(
    r'^\s*<!--\s*pure-table:\s*([a-zA-Z]+)\s*-->\s*$',
  ).firstMatch(line);
  if (match == null) return null;
  return normalizeRecordingTableStyle(match.group(1));
}

bool _isTableStart(List<String> lines, int index) {
  if (index + 1 >= lines.length) return false;
  if (!lines[index].contains('|')) return false;
  // A single column has no internal delimiter. Require both outer pipes
  // so a horizontal rule under ordinary prose is never parsed as a table.
  if (RegExp(r'^\s*\|\s*:?-+:?\s*\|\s*$').hasMatch(lines[index + 1])) {
    return _splitRow(lines[index]).length == 1;
  }
  return RegExp(r'^\s*\|?\s*:?-{1,}:?\s*(\|\s*:?-{1,}:?\s*)+\|?\s*$')
      .hasMatch(lines[index + 1]);
}

bool _unsupportedBlock(String line, List<String> reasons) {
  final trimmed = line.trimLeft();
  if (trimmed.startsWith('<span ') &&
      parseRecordingSpan(trimmed.substring(0, trimmed.indexOf('>') + 1)) !=
          null) {
    return false;
  }
  if (trimmed.startsWith(r'$$')) {
    reasons.add("Math blocks are preserved outside visual editing");
    return true;
  }
  if (RegExp(r'^\[\^[^\]]+\]:').hasMatch(trimmed)) {
    reasons.add("Footnotes are preserved outside visual editing");
    return true;
  }
  if (RegExp(r'^\[[^\]]+\]:\s+\S').hasMatch(trimmed)) {
    reasons.add("Reference link definitions are preserved");
    return true;
  }
  if (trimmed.startsWith('<') &&
      !trimmed.startsWith('<u>') &&
      !trimmed.startsWith('<u ')) {
    reasons.add("Block HTML is preserved");
    return true;
  }
  if (line.startsWith('    ') || line.startsWith('\t')) {
    reasons.add("Indented code blocks are preserved");
    return true;
  }
  return false;
}

bool _invalidRecordingSpan(String line) {
  var depth = 0;
  final tags = RegExp(
    r'<span\b[^>]*>|</span\s*>',
    caseSensitive: false,
  ).allMatches(line);
  for (final tag in tags) {
    if (tag.start > 0 && line[tag.start - 1] == r'\') continue;
    var insideCode = false;
    for (var i = 0; i < tag.start; i++) {
      if (line[i] == '`' && (i == 0 || line[i - 1] != r'\')) {
        insideCode = !insideCode;
      }
    }
    if (insideCode) continue;
    final text = tag.group(0)!;
    if (text.startsWith('</')) {
      if (--depth < 0) return true;
    } else {
      if (parseRecordingSpan(text) == null) return true;
      depth++;
    }
  }
  return depth != 0;
}

class _ListParse {
  const _ListParse(this.block, {this.unsupported = false, this.reason});
  final ListItemBlock block;
  final bool unsupported;
  final String? reason;
}

_ListParse _parseListLine(String line) {
  final match = RegExp(r'^(\s*)([-*+]|\d+[.)])\s+(?:\[([ xX])\]\s+)?(.*)$')
      .firstMatch(line);
  if (match == null) {
    return _ListParse(
      const ListItemBlock(kind: ListKind.bullet, inlines: []),
      unsupported: true,
      reason: "Unrecognized list",
    );
  }
  final indent = match.group(1)!.replaceAll('\t', '  ').length ~/ 2;
  final marker = match.group(2)!;
  final check = match.group(3);
  final content = match.group(4)!;
  if (content.contains('[[')) {
    return _ListParse(
      ListItemBlock(
        kind: ListKind.bullet,
        indent: indent,
        inlines: parseInlines(content),
      ),
      unsupported: true,
      reason: "Wiki links are preserved",
    );
  }
  final kind = check != null
      ? ListKind.task
      : RegExp(r'\d').hasMatch(marker)
      ? ListKind.ordered
      : ListKind.bullet;
  return _ListParse(
    ListItemBlock(
      kind: kind,
      indent: indent.clamp(0, 8),
      checked: check == 'x' || check == 'X',
      inlines: parseInlines(content),
    ),
  );
}

class _TableParse {
  const _TableParse(this.block, this.next, this.reasons);
  final TableBlock block;
  final int next;
  final List<String> reasons;
}

_TableParse _readTable(List<String> lines, int index, {String? tableStyle}) {
  final rows = <List<TableCell>>[];
  final reasons = <String>[];
  rows.add(_splitRow(lines[index]));
  index += 2;
  while (index < lines.length &&
      lines[index].contains('|') &&
      lines[index].trim().isNotEmpty) {
    if (_invalidRecordingSpan(lines[index])) reasons.add("Unknown or unclosed table formatting is preserved");
    if (_isDivider(lines[index]) ||
        _isHeading(lines[index]) ||
        _isListLine(lines[index])) {
      break;
    }
    rows.add(_splitRow(lines[index]));
    index++;
  }
  final width = rows.fold<int>(
    0,
    (max, row) => row.length > max ? row.length : max,
  );
  if (rows.any((row) => row.length != width)) {
    reasons.add("Irregular tables are preserved");
  }
  final padded = rows
      .map(
        (row) => [
          ...row,
          ...List.generate(width - row.length, (_) => const TableCell()),
        ],
      )
      .toList();
  final normalizedStyle = normalizeRecordingTableStyle(tableStyle);
  return _TableParse(
    TableBlock(
      rows: padded,
      tableStyle: normalizedStyle == 'modern' ? null : normalizedStyle,
    ),
    index,
    reasons,
  );
}

List<TableCell> _splitRow(String line) {
  var row = line.trim();
  if (row.startsWith('|')) row = row.substring(1);
  if (row.endsWith('|')) row = row.substring(0, row.length - 1);
  final cells = <String>[];
  final current = StringBuffer();
  for (var i = 0; i < row.length; i++) {
    if (row[i] == r'\' && i + 1 < row.length) {
      current.write(row[i + 1]);
      i++;
      continue;
    }
    if (row[i] == '|') {
      cells.add(current.toString().trim());
      current.clear();
      continue;
    }
    current.write(row[i]);
  }
  cells.add(current.toString().trim());
  return cells
      .map(
        (cell) => TableCell(
          inlines: parseInlines(
            cell.replaceAll('<br>', '\n').replaceAll('<br/>', '\n'),
          ),
        ),
      )
      .toList();
}

Block? _parseImage(String line) {
  final match = RegExp(r'^!\[([^\]]*)\]\(([^)]+)\)$').firstMatch(line.trim());
  if (match == null) return null;
  final alt = match.group(1)!;
  final src = Uri.decodeFull(match.group(2)!.trim());
  if (isVideoAssetPath(src)) {
    return VideoBlock(src: src, title: alt);
  }
  return ImageBlock(alt: alt, src: src);
}

String _writeBlock(Block block) {
  if (block is ParagraphBlock) {
    final text = _writeInlines(block.inlines);
    if (block.level <= 0) return _escapeBlockStart(text);
    return '${'#' * block.level} $text';
  }
  if (block is QuoteBlock) return '> ${_writeInlines(block.inlines)}';
  if (block is CodeBlock) {
    final lang = block.language ?? '';
    return '```$lang\n${block.code}\n```';
  }
  if (block is DividerBlock) return '---';
  if (block is ImageBlock) {
    final alt = block.alt.replaceAll('[', r'\[').replaceAll(']', r'\]');
    return '![$alt](${Uri.encodeFull(block.src)})';
  }
  if (block is VideoBlock) {
    final title = block.title.replaceAll('[', r'\[').replaceAll(']', r'\]');
    return '![$title](${Uri.encodeFull(block.src)})';
  }
  if (block is TableBlock) return _writeTable(block);
  return '';
}

String _writeList(List<ListItemBlock> items) {
  final lines = <String>[];
  final counters = <int, int>{};
  for (final item in items) {
    var ordered = 0;
    if (item.kind == ListKind.ordered) {
      ordered = (counters[item.indent] ?? 0) + 1;
      counters[item.indent] = ordered;
      counters.removeWhere((level, _) => level > item.indent);
    } else {
      counters.removeWhere((level, _) => level >= item.indent);
    }
    final pad = '  ' * item.indent;
    final marker = switch (item.kind) {
      ListKind.bullet => '-',
      ListKind.ordered => '$ordered.',
      ListKind.task => item.checked ? '- [x]' : '- [ ]',
    };
    lines.add('$pad$marker ${_writeInlines(item.inlines)}');
  }
  return lines.join('\n');
}

String _writeTable(TableBlock table) {
  if (table.rows.isEmpty) return '';
  String cell(TableCell value) {
    return _writeInlines(value.inlines)
        .replaceAll('\n', '<br>')
        .replaceAll('|', r'\|');
  }

  final lines = <String>[];
  final style = normalizeRecordingTableStyle(table.tableStyle);
  if (style != null && style != 'modern') {
    lines.add('<!-- pure-table: $style -->');
  }
  final header = table.rows.first.map(cell).join(' | ');
  lines.add('| $header |');
  lines.add('| ${List.filled(table.rows.first.length, '---').join(' | ')} |');
  for (final row in table.rows.skip(1)) {
    lines.add('| ${row.map(cell).join(' | ')} |');
  }
  return lines.join('\n');
}

String _escapeBlockStart(String text) {
  if (text.startsWith('#') || text.startsWith('>')) return '\\$text';
  if (RegExp(r'^(\d+)\.\s').hasMatch(text)) return '\\$text';
  if (RegExp(r'^[-*+]\s').hasMatch(text)) return '\\$text';
  return text;
}

String _writeInlines(List<Inline> inlines) {
  final buffer = StringBuffer();
  for (final inline in mergeRuns(inlines)) {
    if (inline is HardBreak) {
      buffer.write('  \n');
      continue;
    }
    final run = inline as TextRun;
    var text = _escapeInline(run.text);
    if (run.marks.contains(Mark.code)) {
      final fence = run.text.contains('`') ? '``' : '`';
      text = '$fence${run.text}$fence';
    } else {
      if (run.marks.contains(Mark.italic)) text = '*$text*';
      if (run.marks.contains(Mark.bold)) text = '**$text**';
      if (run.marks.contains(Mark.underline)) text = '<u>$text</u>';
      if (run.marks.contains(Mark.strike)) text = '~~$text~~';
    }
    if (run.link != null && run.link!.isNotEmpty) text = '[$text](${run.link})';
    final attributes = <String, String>{
      if (run.color != null) 'data-recording-color': run.color!,
      if (run.highlight != null) 'data-recording-highlight': run.highlight!,
      if (run.commentId != null) 'data-recording-comment': run.commentId!,
      if (run.fontFamily != null && isValidRecordingFont(run.fontFamily!))
        'data-recording-font': run.fontFamily!.trim(),
      if (run.fontSize != null && run.fontSize! >= 6 && run.fontSize! <= 120)
        'data-recording-size': formatRecordingFontSize(run.fontSize!),
    };
    if (attributes.isNotEmpty) {
      if (!validRecordingAttributes(attributes)) {
        throw UnsupportedError("Unknown text formatting. Original text is retained.");
      }
      text =
          '<span ${attributes.entries.map((e) => '${e.key}="${e.value}"').join(' ')}>$text</span>';
    }
    buffer.write(text);
  }
  return buffer.toString();
}

String _escapeInline(String text) {
  return text.replaceAllMapped(
    RegExp(r'([\\`*~\[\]_<])'),
    (match) => '\\${match[1]}',
  );
}

List<Inline> _joinParagraphLines(List<String> lines) {
  final inlines = <Inline>[];
  for (var i = 0; i < lines.length; i++) {
    var piece = lines[i];
    final hard = piece.endsWith('  ');
    if (hard) piece = piece.substring(0, piece.length - 2);
    inlines.addAll(parseInlines(piece));
    if (i == lines.length - 1) break;
    if (hard) {
      inlines.add(const HardBreak());
    } else if (inlines.isNotEmpty && inlines.last is TextRun) {
      final last = inlines.last as TextRun;
      inlines[inlines.length - 1] = last.copyWith(text: '${last.text} ');
    } else {
      inlines.add(const TextRun(' '));
    }
  }
  return mergeRuns(inlines);
}

class _InlineParser {
  _InlineParser(this.source);
  final String source;
  int index = 0;

  List<Inline> parse() => _parseUntil(const {});

  List<Inline> _parseUntil(Set<String> stop) {
    final out = <Inline>[];
    final buffer = StringBuffer();
    void flush() {
      if (buffer.isEmpty) return;
      out.add(TextRun(buffer.toString()));
      buffer.clear();
    }

    while (index < source.length) {
      if (stop.isNotEmpty && _startsWithAny(stop)) break;
      if (source.startsWith(r'\', index) && index + 1 < source.length) {
        buffer.write(source[index + 1]);
        index += 2;
        continue;
      }
      if (source.startsWith('`', index)) {
        flush();
        out.add(_readCode());
        continue;
      }
      if (source.startsWith('<span ', index)) {
        final end = source.indexOf('>', index);
        final attributes = end < 0
            ? null
            : parseRecordingSpan(source.substring(index, end + 1));
        if (attributes != null) {
          flush();
          index = end + 1;
          final inner = _parseUntil(const {'</span>'});
          if (source.startsWith('</span>', index)) index += 7;
          final parsedFontSize = attributes['data-recording-size'] != null
              ? double.tryParse(attributes['data-recording-size']!)
              : null;
          out.addAll(
            inner.map(
              (item) => item is TextRun
                  ? item.copyWith(
                      color: item.color ?? attributes['data-recording-color'],
                      highlight:
                          item.highlight ??
                          attributes['data-recording-highlight'],
                      commentId: mergeRecordingCommentAttrs(
                        item.commentId,
                        attributes['data-recording-comment'],
                      ),
                      fontFamily:
                          item.fontFamily ??
                          attributes['data-recording-font'],
                      fontSize: item.fontSize ?? parsedFontSize,
                    )
                  : item,
            ),
          );
          continue;
        }
      }
      if (source.startsWith('<u>', index)) {
        flush();
        index += 3;
        final inner = _parseMarked(const {'</u>'}, {Mark.underline});
        out.addAll(inner);
        continue;
      }
      if (source.startsWith('~~', index)) {
        flush();
        index += 2;
        out.addAll(_parseMarked(const {'~~'}, {Mark.strike}));
        continue;
      }
      if (source.startsWith('**', index) || source.startsWith('__', index)) {
        flush();
        final token = source.substring(index, index + 2);
        index += 2;
        out.addAll(_parseMarked({token}, {Mark.bold}));
        continue;
      }
      if (source.startsWith('*', index) ||
          (source.startsWith('_', index) && _underscoreIsMark(index))) {
        flush();
        final token = source[index];
        index++;
        out.addAll(_parseMarked({token}, {Mark.italic}));
        continue;
      }
      if (source.startsWith('[', index)) {
        final link = _tryLink();
        if (link != null) {
          flush();
          out.addAll(link);
          continue;
        }
      }
      if (source.startsWith('  \n', index)) {
        flush();
        out.add(const HardBreak());
        index += 3;
        continue;
      }
      buffer.write(source[index]);
      index++;
    }
    flush();
    return out;
  }

  List<Inline> _parseMarked(Set<String> stop, Set<Mark> marks) {
    final inner = _parseUntil(stop);
    if (_startsWithAny(stop)) {
      index += stop.first.length;
    }
    return inner.map((inline) {
      if (inline is! TextRun) return inline;
      return inline.copyWith(marks: {...inline.marks, ...marks});
    }).toList();
  }

  TextRun _readCode() {
    final start = index;
    index++;
    final buffer = StringBuffer();
    while (index < source.length && source[index] != '`') {
      buffer.write(source[index]);
      index++;
    }
    if (index < source.length && source[index] == '`') index++;
    if (buffer.isEmpty && index == start + 1) return const TextRun('`');
    return TextRun(buffer.toString(), marks: const {Mark.code});
  }

  List<Inline>? _tryLink() {
    final saved = index;
    index++;
    final label = StringBuffer();
    while (index < source.length && source[index] != ']') {
      if (source.startsWith(r'\', index) && index + 1 < source.length) {
        label.write(source[index]);
        label.write(source[index + 1]);
        index += 2;
        continue;
      }
      if (source[index] == '[') {
        index = saved;
        return null;
      }
      label.write(source[index]);
      index++;
    }
    if (index + 1 >= source.length ||
        source[index] != ']' ||
        source[index + 1] != '(') {
      index = saved;
      return null;
    }
    index += 2;
    final url = StringBuffer();
    while (index < source.length && source[index] != ')') {
      url.write(source[index]);
      index++;
    }
    if (index >= source.length || source[index] != ')') {
      index = saved;
      return null;
    }
    index++;
    final href = url.toString().trim();
    if (href.isEmpty || label.isEmpty) {
      index = saved;
      return null;
    }
    final inner = _InlineParser(label.toString()).parse();
    return inner
        .map(
          (inline) => inline is TextRun ? inline.copyWith(link: href) : inline,
        )
        .toList();
  }

  bool _startsWithAny(Set<String> tokens) {
    for (final token in tokens) {
      if (source.startsWith(token, index)) return true;
    }
    return false;
  }

  bool _underscoreIsMark(int at) {
    final prev = at > 0 ? source[at - 1] : ' ';
    final next = at + 1 < source.length ? source[at + 1] : ' ';
    final prevWord = RegExp(r'[A-Za-z0-9]').hasMatch(prev);
    final nextWord = RegExp(r'[A-Za-z0-9]').hasMatch(next);
    return !(prevWord && nextWord);
  }
}

/// Strips recording mark spans, HTML tags, code fences, table dividers,
/// headings (`#`), emphasis (`***`/`**`/`*`/`__`/`_`), strikethrough (`~~`),
/// task/list markers, blockquotes (`>`), inline code, links and images into
/// clean single-line plain text for list subtitles.
String stripMarkdownForPreview(String input) {
  if (input.isEmpty) return '';
  var text = stripRecordingMarks(input)
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n');

  // Remove Markdown images ![alt](url)
  text = text.replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), ' ');
  // Unwrap Markdown links [label](url) -> label
  text = text.replaceAllMapped(
    RegExp(r'\[([^\]]+)\]\([^)]*\)'),
    (m) => m.group(1) ?? '',
  );
  // Remove HTML tags and decode common entities
  text = text
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'");

  final cleanedLines = <String>[];
  for (final rawLine in text.split('\n')) {
    var line = rawLine.trim();
    if (line.isEmpty) continue;
    // Skip code fence lines
    if (line.startsWith('```') || line.startsWith('~~~')) continue;
    // Skip horizontal rules and markdown table separator rows
    if (RegExp(r'^[-*_]{3,}$').hasMatch(line)) continue;
    if (RegExp(r'^\|?[\s:|-]+\|[\s:|-]*$').hasMatch(line)) continue;

    // Strip leading blockquote markers
    line = line.replaceFirst(RegExp(r'^(?:>\s*)+'), '');
    // Strip leading ATX headings (# .. ######) and trailing #
    line = line.replaceFirst(RegExp(r'^#{1,6}(?:\s+|$)'), '');
    line = line.replaceFirst(RegExp(r'\s+#+\s*$'), '');
    // Strip task list checkboxes and unordered/ordered list prefixes
    line = line.replaceFirst(
      RegExp(r'^(?:[-*+]\s+\[[ xX]\]\s*|[-*+]\s+|\d+[.)]\s+)'),
      '',
    );
    // Clean table pipes if present
    if (line.contains('|')) {
      line = line.replaceAll('|', ' ');
    }

    // Inline code `code` -> code
    line = line.replaceAllMapped(
      RegExp(r'`+([^`]+)`+'),
      (m) => m.group(1) ?? '',
    );
    line = line.replaceAll('`', '');

    // Strikethrough ~~text~~ -> text
    line = line.replaceAllMapped(
      RegExp(r'~~([^~]+)~~'),
      (m) => m.group(1) ?? '',
    );
    line = line.replaceAll('~~', '');

    // Bold / Italic ***text***, **text**, *text*, ___text___, __text__, _text_
    line = line.replaceAllMapped(
      RegExp(r'\*{1,3}([^*\n]+)\*{1,3}'),
      (m) => m.group(1) ?? '',
    );
    line = line.replaceAllMapped(
      RegExp(r'_{2,3}([^_\n]+)_{2,3}'),
      (m) => m.group(1) ?? '',
    );
    line = line.replaceAllMapped(
      RegExp(r'(?<![A-Za-z0-9])_([^_\n]+)_(?![A-Za-z0-9])'),
      (m) => m.group(1) ?? '',
    );
    // Remove leftover standalone emphasis/rule runs like "***" or "**"
    line = line.replaceAll(RegExp(r'(?:^|\s)[*_]{1,6}(?=\s|$)'), ' ');
    line = line.trim();
    if (line.isNotEmpty) {
      cleanedLines.add(line);
    }
  }

  return cleanedLines.join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
}
