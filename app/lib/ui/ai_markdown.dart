import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';

import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../theme/app_theme.dart';
import 'ai_math.dart';

/// A conservative streaming-safe table parser. Other Markdown stays selectable
/// as written; a fenced code block is never interpreted as a table.
sealed class AiMarkdownPart {
  const AiMarkdownPart();
}

class AiMarkdownText extends AiMarkdownPart {
  const AiMarkdownText(this.text);
  final String text;
}

class AiMarkdownTable extends AiMarkdownPart {
  const AiMarkdownTable(this.rows);
  final List<List<String>> rows;
}

List<String> _cells(String line) {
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
      cells.add(
        out.toString().trim().replaceAll(
          RegExp(r'<br\s*/?>', caseSensitive: false),
          '\n',
        ),
      );
      out.clear();
    } else {
      out.write(c);
    }
  }
  cells.add(
    out.toString().trim().replaceAll(
      RegExp(r'<br\s*/?>', caseSensitive: false),
      '\n',
    ),
  );
  return cells;
}

List<AiMarkdownPart> parseAiMarkdown(String source) {
  final lines = source
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n');
  final parts = <AiMarkdownPart>[];
  final plain = <String>[];
  String? fence;
  void flush() {
    if (plain.isNotEmpty) {
      parts.add(AiMarkdownText(plain.join('\n')));
      plain.clear();
    }
  }

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final marker = RegExp(r'^\s*(`{3,}|~{3,})').firstMatch(line)?.group(1);
    if (marker != null &&
        (fence == null ||
            (marker[0] == fence[0] &&
                marker.length >= fence.length &&
                line.trim() == marker))) {
      fence = fence == null ? marker : null;
      plain.add(line);
      continue;
    }
    final isHeader =
        fence == null &&
        i + 1 < lines.length &&
        line.contains('|') &&
        RegExp(
          r'^\s*\|?\s*:?-{1,}:?\s*(\|\s*:?-{1,}:?\s*)+\|?\s*$',
        ).hasMatch(lines[i + 1]);
    if (!isHeader) {
      plain.add(line);
      continue;
    }
    final header = _cells(line);
    final separators = _cells(lines[i + 1]);
    if (header.length != separators.length) {
      plain.add(line);
      continue;
    }
    flush();
    final rows = <List<String>>[header];
    i++;
    while (i + 1 < lines.length &&
        lines[i + 1].contains('|') &&
        lines[i + 1].trim().isNotEmpty) {
      final next = _cells(lines[i + 1]);
      if (next.length > header.length) break;
      rows.add([...next, ...List.filled(header.length - next.length, '')]);
      i++;
    }
    parts.add(AiMarkdownTable(rows));
  }
  flush();
  return parts;
}

class AiMarkdown extends StatefulWidget {
  const AiMarkdown(this.source, {super.key});
  final String source;

  @override
  State<AiMarkdown> createState() => _AiMarkdownState();
}

class _AiMarkdownState extends State<AiMarkdown> {
  Widget? _cached;
  @override
  void didUpdateWidget(covariant AiMarkdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) _cached = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cached = null;
  }

  @override
  Widget build(BuildContext context) => _cached ??= _render(context);

  Widget _render(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final style = theme.textTheme.bodyMedium?.copyWith(
      height: 1.74,
      fontSize: 15,
      color: paper.ink,
    );
    final parts = parseAiMarkdown(widget.source);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final part in parts)
          if (part is AiMarkdownText)
            _prose(context, part.text, style)
          else if (part is AiMarkdownTable)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final minTableWidth = (part.rows.first.length * 160)
                      .toDouble();
                  final tableWidth = constraints.maxWidth.isFinite
                      ? math.max(constraints.maxWidth, minTableWidth)
                      : minTableWidth;
                  return DecoratedBox(
                    key: const ValueKey('ai-markdown-table'),
                    decoration: BoxDecoration(
                      color: paper.sheet,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: paper.listDividerSoft),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(11),
                      child: _HorizontalTableScroll(
                        child: SizedBox(
                          width: tableWidth,
                          child: Table(
                            border: TableBorder.symmetric(
                              inside: BorderSide(color: paper.listDividerSoft),
                            ),
                            defaultVerticalAlignment:
                                TableCellVerticalAlignment.middle,
                            children: [
                              for (var row = 0; row < part.rows.length; row++)
                                TableRow(
                                  decoration: row == 0
                                      ? BoxDecoration(
                                          color: paper.subtleFill,
                                          border: Border(
                                            bottom: BorderSide(
                                              color: paper.listDividerSoft,
                                            ),
                                          ),
                                        )
                                      : null,
                                  children: [
                                    for (final cell in part.rows[row])
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 10,
                                        ),
                                        child: _prose(
                                          context,
                                          cell,
                                          row == 0
                                              ? style?.copyWith(
                                                  fontWeight: FontWeight.w600,
                                                )
                                              : style,
                                          inTableCell: true,
                                        ),
                                      ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
      ],
    );
  }

  Widget _prose(
    BuildContext context,
    String text,
    TextStyle? style, {
    bool inTableCell = false,
  }) {
    if (!RegExp(
      r'(^|\n)\s{0,3}(#{1,6}\s|>\s|[-+*]\s|\d+\.\s|```|~~~)|[*_`~\[$]',
      multiLine: true,
    ).hasMatch(text)) {
      return SelectableText(text, style: style);
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    return MarkdownBody(
      data: text,
      fitContent: false,
      inlineSyntaxes: [AiInlineMath()],
      blockSyntaxes: const [AiBlockMath()],
      builders: {
        'math-inline': AiMathBuilder(block: false),
        'math-block': AiMathBuilder(block: true),
        'pre': _AiCodeBlockBuilder(),
      },
      selectable: true,
      imageBuilder: (_, _, alt) => Text(alt ?? uiLabel(context, 'Image')),
      onTapLink: (_, href, _) async {
        final uri = href == null ? null : Uri.tryParse(href);
        if (uri == null ||
            !{'http', 'https'}.contains(uri.scheme) ||
            uri.host.isEmpty) {
          return;
        }
        try {
          final opened = await launchUrl(
            uri,
            mode: LaunchMode.externalApplication,
          );
          if (opened || !context.mounted) return;
        } catch (_) {
          if (!context.mounted) return;
        }
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: UiText('Could not open link')));
        }
      },
      styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
        p: style,
        pPadding: inTableCell
            ? EdgeInsets.zero
            : const EdgeInsets.only(bottom: 10),
        h1: EditorialStyle.mastheadTitle(context, size: 21),
        h2: theme.textTheme.titleMedium?.copyWith(
          fontSize: 17.5,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.25,
          height: 1.35,
          color: paper.ink,
        ),
        h3: theme.textTheme.titleSmall?.copyWith(
          fontSize: 15.5,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.15,
          height: 1.4,
          color: paper.ink,
        ),
        listBullet: style?.copyWith(color: scheme.primary),
        code: theme.textTheme.bodySmall?.copyWith(
          fontFamily: 'Consolas',
          fontFamilyFallback: const ['Cascadia Mono', 'monospace'],
          fontSize: 13.2,
          backgroundColor: paper.subtleFill,
          color: paper.ink,
        ),
        codeblockPadding: EdgeInsets.zero,
        codeblockDecoration: const BoxDecoration(),
        blockquotePadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 10,
        ),
        blockquoteDecoration: BoxDecoration(
          color: paper.subtleFill,
          borderRadius: const BorderRadius.horizontal(
            right: Radius.circular(8),
          ),
          border: Border(
            left: BorderSide(
              color: scheme.primary.withValues(alpha: 0.72),
              width: 3,
            ),
          ),
        ),
        horizontalRuleDecoration: BoxDecoration(
          border: Border(top: BorderSide(color: paper.listDividerSoft)),
        ),
      ),
    );
  }
}

class _AiCodeBlockBuilder extends MarkdownElementBuilder {
  @override
  bool isBlockElement() => true;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    var language = '';
    final children = element.children;
    if (children != null && children.isNotEmpty) {
      final first = children.first;
      if (first is md.Element && first.tag == 'code') {
        final cls = first.attributes['class'] ?? '';
        final match = RegExp(r'language-([^\s]+)').firstMatch(cls);
        if (match != null) language = match.group(1)!.trim();
      }
    }
    var code = element.textContent;
    if (code.endsWith('\n')) {
      code = code.substring(0, code.length - 1);
    }
    return _AiCodeCard(language: language, code: code);
  }
}

class _HorizontalTableScroll extends StatefulWidget {
  const _HorizontalTableScroll({required this.child});

  final Widget child;

  @override
  State<_HorizontalTableScroll> createState() => _HorizontalTableScrollState();
}

class _HorizontalTableScrollState extends State<_HorizontalTableScroll> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scrollbar(
      controller: _scroll,
      child: SingleChildScrollView(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        child: widget.child,
      ),
    );
  }
}

class _AiCodeCard extends StatefulWidget {
  const _AiCodeCard({required this.language, required this.code});

  final String language;
  final String code;

  @override
  State<_AiCodeCard> createState() => _AiCodeCardState();
}

class _AiCodeCardState extends State<_AiCodeCard> {
  final _codeScroll = ScrollController();
  var _copied = false;
  Timer? _resetTimer;

  @override
  void dispose() {
    _resetTimer?.cancel();
    _codeScroll.dispose();
    super.dispose();
  }

  Future<void> _copyCode() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (!mounted) return;
    setState(() => _copied = true);
    _resetTimer?.cancel();
    _resetTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final langLabel = widget.language.isEmpty
        ? uiLabel(context, 'Code')
        : widget.language;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: DecoratedBox(
        key: const ValueKey('ai-code-card'),
        decoration: BoxDecoration(
          color: paper.sheet,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: paper.listDividerSoft),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(11),
          child: SizedBox(
            width: double.infinity,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: paper.subtleFill,
                    border: Border(
                      bottom: BorderSide(color: paper.listDividerSoft),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.terminal_rounded,
                        size: 13.5,
                        color: paper.inkSubtle,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          langLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: 'Consolas',
                            fontFamilyFallback: const [
                              'Cascadia Mono',
                              'monospace',
                            ],
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: paper.inkMuted,
                          ),
                        ),
                      ),
                      Material(
                        color: Colors.transparent,
                        child: InkWell(
                          key: const ValueKey('ai-code-copy'),
                          borderRadius: BorderRadius.circular(6),
                          onTap: _copyCode,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  _copied
                                      ? Icons.check_rounded
                                      : Icons.copy_rounded,
                                  size: 13.5,
                                  color: _copied
                                      ? paper.success
                                      : paper.inkMuted,
                                ),
                                const SizedBox(width: 4),
                                UiText(
                                  _copied ? 'Copied' : AppText.copy,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: _copied
                                        ? paper.success
                                        : paper.inkMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final minCodeWidth = constraints.maxWidth.isFinite
                        ? math.max(0.0, constraints.maxWidth - 32.0)
                        : 0.0;
                    return Scrollbar(
                      controller: _codeScroll,
                      child: SingleChildScrollView(
                        controller: _codeScroll,
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(minWidth: minCodeWidth),
                          child: SelectableText(
                            widget.code,
                            style: TextStyle(
                              fontFamily: 'Consolas',
                              fontFamilyFallback: const [
                                'Cascadia Mono',
                                'monospace',
                              ],
                              fontSize: 13.5,
                              height: 1.62,
                              color: paper.ink,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
