import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import '../model/document.dart';
import '../model/recording_marks.dart';

String blocksToHtml(List<Block> blocks) {
  final out = StringBuffer();
  var index = 0;
  while (index < blocks.length) {
    final block = blocks[index];
    if (block is ListItemBlock) {
      index = _writeList(blocks, index, block.indent, block.kind, out);
      continue;
    }
    _writeLeaf(block, out);
    index++;
  }
  if (out.isEmpty) return '<p></p>';
  return out.toString();
}

List<Block> htmlToBlocks(String html, {bool allowRichTable = false}) {
  final fragment = html_parser.parseFragment(html);
  return _readNodes(fragment.nodes, allowRichTable: allowRichTable);
}

/// Rewrites image & video `src` to a display URL while leaving `data-vault-src`
/// as the stored path.
String htmlForEditor(String html, String Function(String vaultSrc) urlFor) {
  return html.replaceAllMapped(
    RegExp(r'<(img|video)\b[^>]*>', caseSensitive: false),
    (match) {
      final tag = match.group(0)!;
      final tagName = match.group(1)!;
      final vault = RegExp(r'data-vault-src="([^"]*)"').firstMatch(tag)?.group(1);
      if (vault == null ||
          vault.isEmpty ||
          vault.startsWith('data:') ||
          vault.startsWith('http://') ||
          vault.startsWith('https://')) {
        return tag;
      }
      final url = _escape(urlFor(vault));
      if (RegExp(r'\bsrc="').hasMatch(tag)) {
        return tag.replaceFirst(RegExp(r'\bsrc="[^"]*"'), 'src="$url"');
      }
      return tag.replaceFirst(
        RegExp('<$tagName', caseSensitive: false),
        '<$tagName src="$url"',
      );
    },
  );
}

int _writeList(
  List<Block> blocks,
  int index,
  int indent,
  ListKind kind,
  StringBuffer out,
) {
  out.write(_openList(kind));
  while (index < blocks.length) {
    final block = blocks[index];
    if (block is! ListItemBlock) break;
    if (block.indent < indent) break;
    if (block.indent == indent && block.kind != kind) break;
    if (block.indent > indent) {
      index = _writeList(blocks, index, block.indent, block.kind, out);
      continue;
    }
    index++;
    if (kind == ListKind.task) {
      final checked = block.checked ? 'true' : 'false';
      final input = block.checked
          ? '<input type="checkbox" checked="checked">'
          : '<input type="checkbox">';
      out.write(
        '<li data-type="taskItem" data-checked="$checked"><label>$input<span></span></label><div><p>${_inlinesToHtml(block.inlines)}</p>',
      );
    } else {
      out.write('<li><p>${_inlinesToHtml(block.inlines)}</p>');
    }
    if (index < blocks.length &&
        blocks[index] is ListItemBlock &&
        (blocks[index] as ListItemBlock).indent > indent) {
      final child = blocks[index] as ListItemBlock;
      index = _writeList(blocks, index, child.indent, child.kind, out);
    }
    out.write(kind == ListKind.task ? '</div></li>' : '</li>');
  }
  out.write(_closeList(kind));
  return index;
}

String _openList(ListKind kind) {
  return switch (kind) {
    ListKind.bullet => '<ul>',
    ListKind.ordered => '<ol>',
    ListKind.task => '<ul data-type="taskList">',
  };
}

String _closeList(ListKind kind) {
  return switch (kind) {
    ListKind.bullet || ListKind.task => '</ul>',
    ListKind.ordered => '</ol>',
  };
}

String _paragraphOpenTag(ParagraphBlock block) {
  final tag = block.level <= 0 ? 'p' : 'h${block.level.clamp(1, 3)}';
  final attrs = <String>[];
  final styles = <String>[];
  final align = block.align;
  if (align != null && const {'left', 'center', 'right', 'justify'}.contains(align)) {
    attrs.add('data-align="$align"');
    styles.add('text-align:$align');
  }
  final bg = normalizeHexColor(block.backgroundColorHex);
  if (bg != null) {
    attrs.add('data-docx-pbg="$bg"');
    styles.add('background-color:$bg');
    styles.add('padding:8px 12px');
    styles.add('border-radius:8px');
  }
  final border = normalizeHexColor(block.borderColorHex);
  if (border != null) {
    attrs.add('data-docx-pborder="$border"');
    if (block.borderLeftOnly) {
      attrs.add('data-docx-pleft="true"');
      styles.add('border-left:3.5px solid $border');
      if (bg == null) styles.add('padding:4px 0 4px 12px');
    } else {
      styles.add('border:1px solid $border');
      if (bg == null) {
        styles.add('padding:8px 12px');
        styles.add('border-radius:8px');
      }
    }
  }
  if (block.spaceBeforePt != null && block.spaceBeforePt! > 0) {
    final pt = _fmtNum(block.spaceBeforePt!.clamp(0, 72));
    attrs.add('data-docx-sb="$pt"');
    styles.add('margin-top:${pt}pt');
  }
  if (block.spaceAfterPt != null && block.spaceAfterPt! >= 0) {
    final pt = _fmtNum(block.spaceAfterPt!.clamp(0, 72));
    attrs.add('data-docx-sa="$pt"');
    styles.add('margin-bottom:${pt}pt');
  }
  if (block.firstLineIndentEm != null && block.firstLineIndentEm! > 0) {
    final em = _fmtNum(block.firstLineIndentEm!.clamp(0, 8));
    attrs.add('data-docx-indent="$em"');
    styles.add('text-indent:${em}em');
  }
  if (block.styleId != null && block.styleId!.trim().isNotEmpty) {
    attrs.add('data-docx-style="${_escape(block.styleId!.trim())}"');
  }
  if (styles.isNotEmpty) {
    attrs.add('style="${_escape(styles.join(';'))}"');
  }
  if (attrs.isEmpty) return '<$tag>';
  return '<$tag ${attrs.join(' ')}>';
}

void _writeLeaf(Block block, StringBuffer out) {
  if (block is ParagraphBlock) {
    final tag = block.level <= 0 ? 'p' : 'h${block.level.clamp(1, 3)}';
    out.write('${_paragraphOpenTag(block)}${_inlinesToHtml(block.inlines)}</$tag>');
    return;
  }
  if (block is QuoteBlock) {
    out.write(
      '<blockquote><p>${_inlinesToHtml(block.inlines)}</p></blockquote>',
    );
    return;
  }
  if (block is CodeBlock) {
    final lang = block.language == null
        ? ''
        : ' class="language-${_escape(block.language!)}"';
    out.write('<pre><code$lang>${_escape(block.code)}</code></pre>');
    return;
  }
  if (block is DividerBlock) {
    out.write('<hr>');
    return;
  }
  if (block is ImageBlock) {
    final src = _escape(block.src);
    final widthAttr = block.widthPx != null && block.widthPx! > 24
        ? ' data-recording-width="${block.widthPx!.round()}"'
        : '';
    out.write(
      '<img src="$src" alt="${_escape(block.alt)}" data-vault-src="$src"$widthAttr>',
    );
    return;
  }
  if (block is VideoBlock) {
    final src = _escape(block.src);
    final titleAttr = block.title.isNotEmpty
        ? ' data-title="${_escape(block.title)}"'
        : '';
    final widthAttr = block.widthPx != null && block.widthPx! > 24
        ? ' data-recording-width="${block.widthPx!.round()}"'
        : '';
    out.write(
      '<video src="$src" data-vault-src="$src"$titleAttr$widthAttr controls playsinline preload="metadata"></video>',
    );
    return;
  }
  if (block is TableBlock) {
    final tblAttrs = <String>[];
    final tableStyle = normalizeRecordingTableStyle(block.tableStyle);
    if (tableStyle != null && tableStyle != 'modern') {
      tblAttrs.add('data-table-style="$tableStyle"');
    }
    if (block.borderless) tblAttrs.add('data-docx-borderless="true"');
    final tblBorder = normalizeHexColor(block.borderColorHex);
    if (tblBorder != null) tblAttrs.add('data-docx-tborder="$tblBorder"');
    if (block.columnWidths != null && block.columnWidths!.isNotEmpty) {
      final sum = block.columnWidths!.fold<double>(0, (a, b) => a + b);
      if (sum > 0) {
        final pct = block.columnWidths!
            .map((w) => _fmtNum((w / sum * 100).clamp(4, 100)))
            .join(',');
        tblAttrs.add('data-docx-colwidths="$pct"');
      }
    }
    final openTable = tblAttrs.isEmpty
        ? '<table>'
        : '<table ${tblAttrs.join(' ')}>';
    out.write('$openTable<tbody>');
    for (var r = 0; r < block.rows.length; r++) {
      out.write('<tr>');
      for (final cell in block.rows[r]) {
        final isHeader = cell.headerCell || (block.header && r == 0);
        final tag = isHeader ? 'th' : 'td';
        final cellAttrs = <String>[];
        final cellStyles = <String>[];
        if (cell.colspan > 1) cellAttrs.add('colspan="${cell.colspan}"');
        if (cell.rowspan > 1) cellAttrs.add('rowspan="${cell.rowspan}"');
        final bg = normalizeHexColor(cell.backgroundColorHex);
        if (bg != null) {
          cellAttrs.add('data-docx-bg="$bg"');
          cellStyles.add('background-color:$bg');
        }
        final border = normalizeHexColor(cell.borderColorHex) ?? tblBorder;
        if (border != null && !block.borderless) {
          cellAttrs.add('data-docx-border="$border"');
          cellStyles.add('border-color:$border');
        }
        if (cell.align != null &&
            const {'left', 'center', 'right', 'justify'}.contains(cell.align)) {
          cellAttrs.add('data-align="${cell.align}"');
          cellStyles.add('text-align:${cell.align}');
        }
        if (cellStyles.isNotEmpty) {
          cellAttrs.add('style="${_escape(cellStyles.join(';'))}"');
        }
        final openCell = cellAttrs.isEmpty
            ? '<$tag>'
            : '<$tag ${cellAttrs.join(' ')}>';
        out.write(openCell);
        final paragraphs = cell.effectiveParagraphs;
        for (final p in paragraphs) {
          final pTag = p.level <= 0 ? 'p' : 'h${p.level.clamp(1, 3)}';
          out.write('${_paragraphOpenTag(p)}${_inlinesToHtml(p.inlines)}</$pTag>');
        }
        out.write('</$tag>');
      }
      out.write('</tr>');
    }
    out.write('</tbody></table>');
  }
}

String _inlinesToHtml(List<Inline> inlines) {
  final out = StringBuffer();
  for (final inline in mergeRuns(inlines)) {
    if (inline is HardBreak) {
      out.write('<br>');
      continue;
    }
    final run = inline as TextRun;
    var text = _escape(run.text);
    if (run.marks.contains(Mark.code)) {
      text = '<code>$text</code>';
    } else {
      if (run.marks.contains(Mark.italic)) text = '<em>$text</em>';
      if (run.marks.contains(Mark.bold)) text = '<strong>$text</strong>';
      if (run.marks.contains(Mark.underline)) text = '<u>$text</u>';
      if (run.marks.contains(Mark.strike)) text = '<s>$text</s>';
    }
    if (run.link != null && run.link!.isNotEmpty) {
      text = '<a href="${_escape(run.link!)}">$text</a>';
    }
    // Rich text format span (font family, size, arbitrary RGB color/bg)
    final formatAttrs = <String>[];
    final formatStyles = <String>[];
    final font = run.fontFamily?.trim();
    if (font != null && font.isNotEmpty && isValidRecordingFont(font)) {
      formatAttrs.add('data-recording-font="${_escape(font)}"');
      formatStyles.add('font-family:${cssFontStackFor(font)}');
    }
    if (run.fontSize != null && run.fontSize! >= 6 && run.fontSize! <= 120) {
      final pt = _fmtNum(run.fontSize!);
      formatAttrs.add('data-recording-size="$pt"');
      formatAttrs.add('data-docx-size="$pt"');
      formatStyles.add('font-size:${pt}pt');
    }
    final hexColor = normalizeHexColor(run.textColorHex);
    if (hexColor != null && run.color == null) {
      formatAttrs.add('data-docx-color="$hexColor"');
      formatStyles.add('color:$hexColor');
    }
    final hexBg = normalizeHexColor(run.backgroundColorHex);
    if (hexBg != null && run.highlight == null) {
      formatAttrs.add('data-docx-bg="$hexBg"');
      formatStyles.add('background-color:$hexBg');
    }
    if (formatAttrs.isNotEmpty) {
      if (formatStyles.isNotEmpty) {
        formatAttrs.add('style="${_escape(formatStyles.join(';'))}"');
      }
      text = '<span ${formatAttrs.join(' ')}>$text</span>';
    }

    // Recording semantic marks (color, highlight, commentId)
    final attributes = <String, String>{
      if (run.color != null) 'data-recording-color': run.color!,
      if (run.highlight != null) 'data-recording-highlight': run.highlight!,
      if (run.commentId != null)
        'data-recording-comment':
            mergeRecordingCommentAttrs(run.commentId, null) ?? run.commentId!,
    };
    if (attributes.isNotEmpty) {
      if (!validRecordingAttributes(attributes)) {
        throw UnsupportedError("Text formatting cannot be safely saved");
      }
      final attrs = attributes.entries
          .map((e) => '${e.key}="${e.value}"')
          .join(' ');
      text = '<span $attrs>$text</span>';
    }
    out.write(text);
  }
  return out.toString();
}

String _fmtNum(double value) {
  final rounded = (value * 10).round() / 10;
  if (rounded == rounded.roundToDouble()) return '${rounded.round()}';
  return rounded.toStringAsFixed(1);
}

String _escape(String value) {
  return value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');
}

List<Block> _readNodes(List<Node> nodes, {bool allowRichTable = false}) {
  final blocks = <Block>[];
  for (final node in nodes) {
    if (node is! Element) continue;
    blocks.addAll(_readElement(node, allowRichTable: allowRichTable));
  }
  return blocks;
}

ParagraphBlock _readParagraphElement(Element element, {int level = 0}) {
  final align = _readAlign(element);
  final bg = normalizeHexColor(element.attributes['data-docx-pbg']);
  final border = normalizeHexColor(element.attributes['data-docx-pborder']);
  final borderLeftOnly = element.attributes['data-docx-pleft'] == 'true';
  final sb = double.tryParse(element.attributes['data-docx-sb'] ?? '');
  final sa = double.tryParse(element.attributes['data-docx-sa'] ?? '');
  final indent = double.tryParse(element.attributes['data-docx-indent'] ?? '');
  final styleId = element.attributes['data-docx-style'];
  return ParagraphBlock(
    level: level,
    inlines: _readInlineNodes(element.nodes),
    align: align,
    backgroundColorHex: bg,
    borderColorHex: border,
    borderLeftOnly: borderLeftOnly,
    spaceBeforePt: sb,
    spaceAfterPt: sa,
    firstLineIndentEm: indent,
    styleId: styleId != null && styleId.isNotEmpty ? styleId : null,
  );
}

String? _readAlign(Element element) {
  final attr = element.attributes['data-align']?.trim().toLowerCase();
  if (attr != null && const {'left', 'center', 'right', 'justify'}.contains(attr)) {
    return attr;
  }
  final style = element.attributes['style'] ?? '';
  final match = RegExp(r'text-align\s*:\s*(left|center|right|justify)', caseSensitive: false)
      .firstMatch(style);
  return match?.group(1)?.toLowerCase();
}

List<Block> _readElement(Element element, {bool allowRichTable = false}) {
  final name = element.localName?.toLowerCase() ?? '';
  switch (name) {
    case 'p':
      return [_readParagraphElement(element)];
    case 'h1':
    case 'h2':
    case 'h3':
      return [
        _readParagraphElement(element, level: int.parse(name.substring(1))),
      ];
    case 'blockquote':
      final inner = _readNodes(element.nodes, allowRichTable: allowRichTable);
      if (inner.isEmpty) return [const QuoteBlock()];
      return inner.map((block) {
        if (block is ParagraphBlock) return QuoteBlock(inlines: block.inlines);
        return block;
      }).toList();
    case 'pre':
      final code = element.querySelector('code');
      final text = (code ?? element).text;
      final cls = code?.attributes['class'] ?? '';
      final lang = RegExp(r'language-([^\s]+)').firstMatch(cls)?.group(1);
      return [CodeBlock(language: lang, code: text.replaceAll('\r\n', '\n'))];
    case 'hr':
      return [const DividerBlock()];
    case 'img':
      final src =
          element.attributes['data-vault-src'] ??
          element.attributes['src'] ??
          '';
      if (src.startsWith('data:')) return const [];
      final widthPx = double.tryParse(
        element.attributes['data-recording-width'] ?? '',
      );
      return [
        ImageBlock(
          src: src,
          alt: element.attributes['alt'] ?? '',
          widthPx: widthPx,
        ),
      ];
    case 'video':
      final src =
          element.attributes['data-vault-src'] ??
          element.attributes['src'] ??
          '';
      if (src.isEmpty || src.startsWith('data:')) return const [];
      final widthPx = double.tryParse(
        element.attributes['data-recording-width'] ?? '',
      );
      return [
        VideoBlock(
          src: src,
          title:
              element.attributes['data-title'] ??
              element.attributes['title'] ??
              '',
          widthPx: widthPx,
        ),
      ];
    case 'ul':
    case 'ol':
      final task = element.attributes['data-type'] == 'taskList';
      final kind = task
          ? ListKind.task
          : name == 'ol'
          ? ListKind.ordered
          : ListKind.bullet;
      return _readList(element, kind, 0);
    case 'table':
      return _readTableBlocks(element, allowRichTable: allowRichTable);
    case 'div':
    case 'section':
    case 'article':
      return _readNodes(element.nodes, allowRichTable: allowRichTable);
    default:
      if (element.text.trim().isEmpty) return const [];
      return [_readParagraphElement(element)];
  }
}

List<Block> _readList(Element list, ListKind kind, int indent) {
  if (list.querySelector('img, video') != null) {
    throw UnsupportedError("Images inside lists cannot be safely saved. Move them outside the list.");
  }
  final blocks = <Block>[];
  for (final child in list.children) {
    if (child.localName?.toLowerCase() != 'li') continue;
    final checked =
        child.attributes['data-checked'] == 'true' ||
        child.querySelector('input')?.attributes.containsKey('checked') == true;
    final inlines = <Inline>[];
    final nested = <Block>[];
    final scope = kind == ListKind.task
        ? (child.querySelector('div') ?? child)
        : child;
    for (final node in scope.nodes) {
      if (node is! Element) continue;
      final tag = node.localName?.toLowerCase();
      if (tag == 'p') {
        inlines.addAll(_readInlineNodes(node.nodes));
      } else if (tag == 'ul' || tag == 'ol') {
        final task = node.attributes['data-type'] == 'taskList';
        final childKind = task
            ? ListKind.task
            : tag == 'ol'
            ? ListKind.ordered
            : ListKind.bullet;
        nested.addAll(_readList(node, childKind, indent + 1));
      } else if (tag == 'label') {
        continue;
      }
    }
    blocks.add(
      ListItemBlock(
        kind: kind,
        indent: indent,
        checked: checked,
        inlines: mergeRuns(inlines),
      ),
    );
    blocks.addAll(nested);
  }
  return blocks;
}

List<Block> _readTableBlocks(Element table, {required bool allowRichTable}) {
  if (!allowRichTable &&
      table.querySelector('img, video, table, ul, ol, blockquote, pre') != null) {
    throw UnsupportedError("Images or nested content inside tables cannot be safely saved. Move them outside the table.");
  }
  final extractedImages = <ImageBlock>[];
  if (allowRichTable) {
    for (final img in table.querySelectorAll('img')) {
      final src = img.attributes['data-vault-src'] ?? img.attributes['src'] ?? '';
      if (src.isNotEmpty && !src.startsWith('data:')) {
        extractedImages.add(
          ImageBlock(
            src: src,
            alt: img.attributes['alt'] ?? '',
            widthPx: double.tryParse(img.attributes['data-recording-width'] ?? ''),
          ),
        );
      }
    }
  }

  final rows = <List<TableCell>>[];
  var header = false;
  for (final row in table.querySelectorAll('tr')) {
    // Only take rows belonging directly to this table (in case of nested tables).
    Element? parentTable = row.parent;
    while (parentTable != null && parentTable.localName?.toLowerCase() != 'table') {
      parentTable = parentTable.parent;
    }
    if (parentTable != table) continue;
    final cells = <TableCell>[];
    var rowHasHeader = false;
    for (final cell in row.children) {
      final tag = cell.localName?.toLowerCase();
      if (tag != 'td' && tag != 'th') continue;
      if (tag == 'th') rowHasHeader = true;
      final colspan = (int.tryParse(cell.attributes['colspan'] ?? '') ?? 1).clamp(1, 50);
      final rowspan = (int.tryParse(cell.attributes['rowspan'] ?? '') ?? 1).clamp(1, 200);
      final bg = normalizeHexColor(cell.attributes['data-docx-bg']);
      final border = normalizeHexColor(cell.attributes['data-docx-border']);
      final align = _readAlign(cell);
      final paragraphs = _cellParagraphs(cell);
      final flatInlines = _flattenParagraphs(paragraphs);
      cells.add(
        TableCell(
          inlines: flatInlines,
          colspan: colspan,
          rowspan: rowspan,
          backgroundColorHex: bg,
          borderColorHex: border,
          align: align,
          headerCell: tag == 'th',
          paragraphs: paragraphs.length > 1 ||
                  paragraphs.any(
                    (p) =>
                        p.level > 0 ||
                        p.align != null ||
                        p.backgroundColorHex != null ||
                        p.borderColorHex != null ||
                        p.spaceBeforePt != null ||
                        p.spaceAfterPt != null ||
                        p.firstLineIndentEm != null,
                  )
              ? paragraphs
              : null,
        ),
      );
    }
    if (cells.isEmpty) continue;
    if (rows.isEmpty && rowHasHeader) header = true;
    rows.add(cells);
  }
  final borderless = table.attributes['data-docx-borderless'] == 'true';
  final borderColor = normalizeHexColor(table.attributes['data-docx-tborder']);
  final rawTableStyle = normalizeRecordingTableStyle(
    table.attributes['data-table-style'],
  );
  final tableStyle = rawTableStyle == 'modern' ? null : rawTableStyle;
  List<double>? colWidths;
  final rawWidths = table.attributes['data-docx-colwidths'];
  if (rawWidths != null && rawWidths.trim().isNotEmpty) {
    final parsed = rawWidths
        .split(',')
        .map((s) => double.tryParse(s.trim()))
        .whereType<double>()
        .where((v) => v > 0)
        .toList();
    if (parsed.isNotEmpty) colWidths = parsed;
  }
  return [
    TableBlock(
      rows: rows,
      header: header,
      columnWidths: colWidths,
      borderColorHex: borderColor,
      borderless: borderless,
      tableStyle: tableStyle,
    ),
    ...extractedImages,
  ];
}

List<ParagraphBlock> _cellParagraphs(Element cell) {
  final out = <ParagraphBlock>[];
  for (final child in cell.children) {
    final tag = child.localName?.toLowerCase();
    if (tag == 'p') {
      out.add(_readParagraphElement(child));
    } else if (tag == 'h1' || tag == 'h2' || tag == 'h3') {
      out.add(_readParagraphElement(child, level: int.parse(tag!.substring(1))));
    } else if (tag == 'ul' || tag == 'ol') {
      for (final li in child.querySelectorAll('li')) {
        out.add(ParagraphBlock(inlines: [const TextRun('• '), ..._readInlineNodes(li.nodes)]));
      }
    } else if (tag == 'blockquote' || tag == 'div') {
      out.addAll(_cellParagraphs(child));
    } else if (tag == 'pre') {
      out.add(ParagraphBlock(inlines: [TextRun(child.text, marks: const {Mark.code})]));
    }
  }
  if (out.isEmpty) {
    out.add(ParagraphBlock(inlines: _readInlineNodes(cell.nodes)));
  }
  return out;
}

List<Inline> _flattenParagraphs(List<ParagraphBlock> paragraphs) {
  final inlines = <Inline>[];
  for (var i = 0; i < paragraphs.length; i++) {
    if (i > 0) inlines.add(const HardBreak());
    inlines.addAll(paragraphs[i].inlines);
  }
  return mergeRuns(inlines);
}

List<Inline> _readInlineNodes(List<Node> nodes) {
  final out = <Inline>[];
  for (final node in nodes) {
    if (node is Text) {
      if (node.text.isNotEmpty) out.add(TextRun(node.text));
      continue;
    }
    if (node is! Element) continue;
    final tag = node.localName?.toLowerCase() ?? '';
    if (tag == 'br') {
      out.add(const HardBreak());
      continue;
    }
    final marks = <Mark>{};
    String? link;
    if (tag == 'strong' || tag == 'b') marks.add(Mark.bold);
    if (tag == 'em' || tag == 'i') marks.add(Mark.italic);
    if (tag == 'u') marks.add(Mark.underline);
    if (tag == 's' || tag == 'strike' || tag == 'del') marks.add(Mark.strike);
    if (tag == 'code') marks.add(Mark.code);
    if (tag == 'a') link = node.attributes['href'];
    final recording = <String, String>{
      for (final entry in node.attributes.entries)
        if (entry.key.toString().startsWith('data-recording-'))
          entry.key.toString(): entry.value,
    };
    if (recording.isNotEmpty && !validRecordingAttributes(recording)) {
      throw UnsupportedError("Unknown text formatting. Original text is retained.");
    }
    final docxFont = recording['data-recording-font'];
    final rawSize =
        recording['data-recording-size'] ?? node.attributes['data-docx-size'];
    final docxSize = double.tryParse(rawSize ?? '');
    final docxColor = normalizeHexColor(node.attributes['data-docx-color']);
    final docxBg = normalizeHexColor(node.attributes['data-docx-bg']);

    if (tag == 'img') {
      continue;
    }
    final children = _readInlineNodes(node.nodes);
    if (children.isEmpty && (node.text.isNotEmpty)) {
      out.add(
        TextRun(
          node.text,
          marks: marks,
          link: link,
          color: recording['data-recording-color'],
          highlight: recording['data-recording-highlight'],
          commentId: recording['data-recording-comment'],
          fontFamily: docxFont,
          fontSize: docxSize,
          textColorHex: docxColor,
          backgroundColorHex: docxBg,
        ),
      );
      continue;
    }
    for (final child in children) {
      if (child is TextRun) {
        out.add(
          child.copyWith(
            marks: {...child.marks, ...marks},
            link: child.link ?? link,
            color: child.color ?? recording['data-recording-color'],
            highlight: child.highlight ?? recording['data-recording-highlight'],
            commentId: mergeRecordingCommentAttrs(
              child.commentId,
              recording['data-recording-comment'],
            ),
            fontFamily: child.fontFamily ?? docxFont,
            fontSize: child.fontSize ?? docxSize,
            textColorHex: child.textColorHex ?? docxColor,
            backgroundColorHex: child.backgroundColorHex ?? docxBg,
          ),
        );
      } else {
        out.add(child);
      }
    }
  }
  return mergeRuns(out);
}
