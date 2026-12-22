import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:markdown/markdown.dart' as md;

/// Math is parsed as Markdown syntax, so code spans/fences remain literal.
class AiInlineMath extends md.InlineSyntax {
  AiInlineMath() : super(r'\$(?!\$)(?:\\.|[^$\n])+?\$(?!\d)');
  @override
  bool onMatch(md.InlineParser parser, Match match) {
    // Never consume the second dollar of an unfinished display equation.
    if (match.start > 0 && parser.source[match.start - 1] == r'$') return false;
    final raw = match[0]!;
    final element = md.Element.text(
      'math-inline',
      raw.substring(1, raw.length - 1),
    );
    element.attributes['raw'] = raw;
    parser.addNode(element);
    return true;
  }
}

class AiBlockMath extends md.BlockSyntax {
  const AiBlockMath();
  @override
  RegExp get pattern => RegExp(r'^\s{0,3}\$\$');
  @override
  md.Node parse(md.BlockParser parser) {
    final lines = <String>[];
    var first = true;
    while (!parser.isDone) {
      var line = parser.current.content;
      parser.advance();
      if (first) {
        line = line.substring(line.indexOf(r'$$') + 2);
        first = false;
      }
      final end = line.indexOf(r'$$');
      if (end >= 0) {
        // Preserve trailing prose as Markdown outside the math element.
        lines.add(line.substring(0, end));
        final element = md.Element.text('math-block', lines.join('\n').trim());
        element.attributes['raw'] = '\$\$${lines.join('\n')}\$\$';
        final tail = line.substring(end + 2).trim();
        return tail.isEmpty
            ? element
            : md.Element('div', [
                element,
                md.Element('p', [md.UnparsedContent(tail)]),
              ]);
      }
      lines.add(line);
      // An incomplete stream must not swallow following paragraphs/code.
      if (line.trim().isEmpty && lines.length > 1) break;
    }
    return md.Element.text('p', '\$\$${lines.join('\n')}');
  }
}

class AiMathBuilder extends MarkdownElementBuilder {
  AiMathBuilder({required this.block});
  final bool block;
  @override
  bool isBlockElement() => block;
  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final math = Math.tex(
      element.textContent,
      mathStyle: block ? MathStyle.display : MathStyle.text,
      textStyle:
          parentStyle ??
          preferredStyle ??
          Theme.of(context).textTheme.bodyMedium,
      onErrorFallback: (_) =>
          Text(element.attributes['raw'] ?? element.textContent),
    );
    return block
        ? Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: math,
            ),
          )
        : math;
  }
}
