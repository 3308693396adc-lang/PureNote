import 'recording_marks.dart';

enum Mark { bold, italic, underline, strike, code }

enum ListKind { bullet, ordered, task }

sealed class Inline {
  const Inline();
}

class TextRun extends Inline {
  const TextRun(
    this.text, {
    this.marks = const {},
    this.link,
    this.color,
    this.highlight,
    this.commentId,
    this.fontFamily,
    this.fontSize,
    this.textColorHex,
    this.backgroundColorHex,
  });

  final String text;
  final Set<Mark> marks;
  final String? link;
  final String? color;
  final String? highlight;
  final String? commentId;
  final String? fontFamily;
  final double? fontSize;
  final String? textColorHex;
  final String? backgroundColorHex;

  List<String> get commentIds => parseRecordingCommentIds(commentId);
  bool get isEmpty => text.isEmpty;

  TextRun copyWith({
    String? text,
    Set<Mark>? marks,
    String? link,
    String? color,
    String? highlight,
    String? commentId,
    String? fontFamily,
    double? fontSize,
    String? textColorHex,
    String? backgroundColorHex,
  }) {
    return TextRun(
      text ?? this.text,
      marks: marks ?? this.marks,
      link: link ?? this.link,
      color: color ?? this.color,
      highlight: highlight ?? this.highlight,
      commentId: commentId ?? this.commentId,
      fontFamily: fontFamily ?? this.fontFamily,
      fontSize: fontSize ?? this.fontSize,
      textColorHex: textColorHex ?? this.textColorHex,
      backgroundColorHex: backgroundColorHex ?? this.backgroundColorHex,
    );
  }
}

class HardBreak extends Inline {
  const HardBreak();
}

sealed class Block {
  const Block();
}

class ParagraphBlock extends Block {
  const ParagraphBlock({
    this.level = 0,
    this.inlines = const [],
    this.align,
    this.backgroundColorHex,
    this.borderColorHex,
    this.borderLeftOnly = false,
    this.spaceBeforePt,
    this.spaceAfterPt,
    this.firstLineIndentEm,
    this.styleId,
  });

  /// 0 is body text. 1–3 are headings.
  final int level;
  final List<Inline> inlines;
  final String? align;
  final String? backgroundColorHex;
  final String? borderColorHex;
  final bool borderLeftOnly;
  final double? spaceBeforePt;
  final double? spaceAfterPt;
  final double? firstLineIndentEm;
  final String? styleId;
}

class ListItemBlock extends Block {
  const ListItemBlock({
    required this.kind,
    this.indent = 0,
    this.checked = false,
    this.inlines = const [],
  });

  final ListKind kind;
  final int indent;
  final bool checked;
  final List<Inline> inlines;
}

class QuoteBlock extends Block {
  const QuoteBlock({this.inlines = const []});
  final List<Inline> inlines;
}

class CodeBlock extends Block {
  const CodeBlock({this.language, required this.code});
  final String? language;
  final String code;
}

class DividerBlock extends Block {
  const DividerBlock();
}

class ImageBlock extends Block {
  const ImageBlock({required this.src, this.alt = '', this.widthPx});

  /// Vault-relative path, such as `assets/photo.png`.
  final String src;
  final String alt;
  final double? widthPx;
}

class VideoBlock extends Block {
  const VideoBlock({required this.src, this.title = '', this.widthPx});

  /// Vault-relative path, such as `assets/clip.mp4`.
  final String src;
  final String title;
  final double? widthPx;
}

class TableCell {
  const TableCell({
    this.inlines = const [],
    this.colspan = 1,
    this.rowspan = 1,
    this.backgroundColorHex,
    this.borderColorHex,
    this.align,
    this.headerCell = false,
    this.paragraphs,
  });

  final List<Inline> inlines;
  final int colspan;
  final int rowspan;
  final String? backgroundColorHex;
  final String? borderColorHex;
  final String? align;
  final bool headerCell;
  final List<ParagraphBlock>? paragraphs;

  /// Effective paragraphs inside this cell; falls back to [inlines] when
  /// [paragraphs] is null or empty.
  List<ParagraphBlock> get effectiveParagraphs {
    if (paragraphs != null && paragraphs!.isNotEmpty) return paragraphs!;
    return [ParagraphBlock(inlines: inlines, align: align)];
  }
}

class TableBlock extends Block {
  const TableBlock({
    required this.rows,
    this.header = true,
    this.columnWidths,
    this.borderColorHex,
    this.borderless = false,
    this.tableStyle,
  });

  final List<List<TableCell>> rows;
  final bool header;
  final List<double>? columnWidths;
  final String? borderColorHex;
  final bool borderless;
  final String? tableStyle;
}

class NoteBody {
  const NoteBody({
    required this.blocks,
    required this.protected,
    this.reasons = const [],
  });

  final List<Block> blocks;
  final bool protected;
  final List<String> reasons;
}

String plainInlines(List<Inline> inlines) {
  final buffer = StringBuffer();
  for (final inline in inlines) {
    if (inline is TextRun) buffer.write(inline.text);
    if (inline is HardBreak) buffer.write('\n');
  }
  return buffer.toString();
}

List<Inline> mergeRuns(List<Inline> input) {
  final out = <Inline>[];
  for (final inline in input) {
    if (inline is HardBreak) {
      out.add(inline);
      continue;
    }
    final run = inline as TextRun;
    if (run.text.isEmpty) continue;
    if (out.isNotEmpty && out.last is TextRun) {
      final prev = out.last as TextRun;
      if (prev.link == run.link &&
          prev.color == run.color &&
          prev.highlight == run.highlight &&
          prev.commentId == run.commentId &&
          prev.fontFamily == run.fontFamily &&
          prev.fontSize == run.fontSize &&
          prev.textColorHex == run.textColorHex &&
          prev.backgroundColorHex == run.backgroundColorHex &&
          _sameMarks(prev.marks, run.marks)) {
        out[out.length - 1] = prev.copyWith(text: prev.text + run.text);
        continue;
      }
    }
    out.add(run);
  }
  return out;
}

bool _sameMarks(Set<Mark> a, Set<Mark> b) {
  if (a.length != b.length) return false;
  for (final mark in a) {
    if (!b.contains(mark)) return false;
  }
  return true;
}
