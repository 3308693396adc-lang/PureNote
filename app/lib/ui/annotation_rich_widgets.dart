import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../annotations/annotation_rich_content.dart';
import '../theme/app_theme.dart';

Color annotationHighlightFill(String color) {
  return switch (normalizeAnnotationHighlightColor(color)) {
    'green' => const Color(0xFFBBF7D0),
    'blue' => const Color(0xFFBAE6FD),
    'pink' => const Color(0xFFFBCFE8),
    _ => const Color(0xFFFEF08A),
  };
}

Color annotationHighlightBorder(String color) {
  return switch (normalizeAnnotationHighlightColor(color)) {
    'green' => const Color(0xFF16A34A),
    'blue' => const Color(0xFF0284C7),
    'pink' => const Color(0xFFDB2777),
    _ => const Color(0xFFCA8A04),
  };
}

String annotationHighlightLabel(String color, {required bool chinese}) {
  return switch (normalizeAnnotationHighlightColor(color)) {
    'green' => chinese ? '绿色荧光' : 'Green highlight',
    'blue' => chinese ? '蓝色荧光' : 'Blue highlight',
    'pink' => chinese ? '粉色荧光' : 'Pink highlight',
    _ => chinese ? '黄色荧光' : 'Yellow highlight',
  };
}

/// Custom [TextEditingController] that renders fluorescent highlights live
/// inside the annotation input field while keeping 1:1 character offsets for
/// accurate caret placement and CJK IME composition.
class AnnotationRichTextController extends TextEditingController {
  AnnotationRichTextController({super.text});

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final source = value.text;
    // Keep native composing range styling intact while CJK IME is active.
    if (withComposing &&
        value.composing.isValid &&
        !value.composing.isCollapsed) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final segments = scanAnnotationHighlightSegments(source);
    if (segments.isEmpty) {
      return TextSpan(style: style, text: source);
    }

    final paper = PaperPalette.of(context);
    final baseStyle = style ?? const TextStyle();
    final syntaxStyle = baseStyle.copyWith(
      fontSize: math.max(9.5, (baseStyle.fontSize ?? 14) - 4),
      color: paper.inkSubtle.withValues(alpha: 0.45),
      letterSpacing: -0.4,
    );

    final children = <InlineSpan>[];
    var cursor = 0;
    for (final seg in segments) {
      if (seg.start > cursor) {
        children.add(TextSpan(text: source.substring(cursor, seg.start)));
      }
      children.add(
        TextSpan(
          text: source.substring(seg.start, seg.contentStart),
          style: syntaxStyle,
        ),
      );
      children.add(
        TextSpan(
          text: source.substring(seg.contentStart, seg.contentEnd),
          style: baseStyle.copyWith(
            backgroundColor: annotationHighlightFill(seg.color),
            color: const Color(0xFF0F172A),
          ),
        ),
      );
      children.add(
        TextSpan(
          text: source.substring(seg.contentEnd, seg.end),
          style: syntaxStyle,
        ),
      );
      cursor = seg.end;
    }
    if (cursor < source.length) {
      children.add(TextSpan(text: source.substring(cursor)));
    }
    return TextSpan(style: baseStyle, children: children);
  }
}

/// Renders an annotation body with fluorescent highlights, inline styles, and
/// recognized Markdown / TSV / HTML tables.
class AnnotationBodyView extends StatelessWidget {
  const AnnotationBodyView(
    this.body, {
    super.key,
    this.compact = false,
    this.selectable = true,
    this.baseStyle,
    this.chinese = true,
  });

  final String body;
  final bool compact;
  final bool selectable;
  final TextStyle? baseStyle;
  final bool chinese;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final style =
        baseStyle ??
        TextStyle(
          fontSize: compact ? 13.4 : 14.2,
          height: compact ? 1.5 : 1.62,
          color: paper.ink,
        );
    final blocks = parseAnnotationBlocks(body);
    if (blocks.isEmpty) {
      return Text(
        body.trim(),
        style: style,
        maxLines: compact ? 3 : null,
        overflow: compact ? TextOverflow.ellipsis : null,
      );
    }

    final displayBlocks = compact ? blocks.take(2).toList() : blocks;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < displayBlocks.length; i++) ...[
          if (i > 0) SizedBox(height: compact ? 6 : 10),
          switch (displayBlocks[i]) {
            AnnotationParagraphBlock(:final text) => _buildRichText(
              context,
              text,
              style,
              maxLines: compact ? 3 : null,
            ),
            AnnotationTableBlock(:final rows, :final hasHeader) => _buildTable(
              context,
              rows,
              hasHeader: hasHeader,
              style: style,
            ),
          },
        ],
      ],
    );
  }

  Widget _buildRichText(
    BuildContext context,
    String text,
    TextStyle style, {
    int? maxLines,
    bool forcePlainText = false,
  }) {
    final paper = PaperPalette.of(context);
    final spans = parseAnnotationInlines(text);
    final textSpan = TextSpan(
      style: style,
      children: [
        for (final span in spans)
          TextSpan(
            text: span.text,
            style: _inlineSpanStyle(span, style, paper),
          ),
      ],
    );

    if (compact || !selectable || forcePlainText || maxLines != null) {
      return Text.rich(
        textSpan,
        maxLines: maxLines,
        overflow: maxLines != null ? TextOverflow.ellipsis : null,
      );
    }
    return SelectableText.rich(textSpan);
  }

  TextStyle? _inlineSpanStyle(
    AnnotationInlineSpan span,
    TextStyle base,
    PaperPalette paper,
  ) {
    if (span.highlight == null &&
        !span.bold &&
        !span.italic &&
        !span.strike &&
        !span.code) {
      return null;
    }
    return base.copyWith(
      backgroundColor: span.highlight != null
          ? annotationHighlightFill(span.highlight!)
          : (span.code ? paper.subtleFill : null),
      color: span.highlight != null ? const Color(0xFF0F172A) : base.color,
      fontWeight: span.bold
          ? FontWeight.w700
          : (span.highlight != null ? FontWeight.w500 : base.fontWeight),
      fontStyle: span.italic ? FontStyle.italic : base.fontStyle,
      decoration: span.strike ? TextDecoration.lineThrough : base.decoration,
      fontFamily: span.code ? 'Consolas' : base.fontFamily,
      fontSize: span.code
          ? math.max(11.5, (base.fontSize ?? 14) - 1)
          : base.fontSize,
    );
  }

  Widget _buildTable(
    BuildContext context,
    List<List<String>> rows, {
    required bool hasHeader,
    required TextStyle style,
  }) {
    if (rows.isEmpty) return const SizedBox.shrink();
    final paper = PaperPalette.of(context);
    final maxRows = compact ? math.min(rows.length, 3) : rows.length;
    final visibleRows = rows.sublist(0, maxRows);
    final hiddenCount = rows.length - maxRows;
    final colCount = rows.first.length;
    final cellStyle = style.copyWith(
      fontSize: compact ? 12.2 : 13.2,
      height: 1.45,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final perColMin = compact ? 92.0 : 124.0;
        final minWidth = colCount * perColMin;
        final tableWidth = constraints.maxWidth.isFinite
            ? math.max(constraints.maxWidth, minWidth)
            : minWidth;
        final tableWidget = SizedBox(
          width: tableWidth,
          child: Table(
            border: TableBorder.symmetric(
              inside: BorderSide(color: paper.listDividerSoft),
            ),
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            children: [
              for (var r = 0; r < visibleRows.length; r++)
                TableRow(
                  decoration: (r == 0 && hasHeader)
                      ? BoxDecoration(
                          color: paper.subtleFill,
                          border: Border(
                            bottom: BorderSide(color: paper.listDividerSoft),
                          ),
                        )
                      : (r.isEven
                            ? BoxDecoration(
                                color: paper.subtleFill.withValues(alpha: 0.35),
                              )
                            : null),
                  children: [
                    for (final cell in visibleRows[r])
                      Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: compact ? 8 : 11,
                          vertical: compact ? 6 : 8,
                        ),
                        child: _buildRichText(
                          context,
                          cell,
                          (r == 0 && hasHeader)
                              ? cellStyle.copyWith(fontWeight: FontWeight.w700)
                              : cellStyle,
                          maxLines: compact ? 2 : null,
                        ),
                      ),
                  ],
                ),
            ],
          ),
        );

        return DecoratedBox(
          key: const ValueKey('annotation-rendered-table'),
          decoration: BoxDecoration(
            color: paper.sheet,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: paper.listDividerSoft),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(9),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: tableWidget,
                ),
                if (hiddenCount > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: paper.subtleFill,
                      border: Border(top: BorderSide(color: paper.listDividerSoft)),
                    ),
                    child: Text(
                      chinese
                          ? '还有 $hiddenCount 行（点击查看完整表格）'
                          : '+$hiddenCount more rows (tap to view full table)',
                      style: TextStyle(
                        fontSize: 11,
                        color: paper.inkSubtle,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Interactive rich annotation composer used inside Add / Edit Annotation dialog.
/// Supports:
/// - 4 fluorescent highlight colors + clear highlight (live rendered inside input)
/// - Automatic TSV / HTML table conversion on paste
/// - One-click heuristic table detection & Markdown table insertion
/// - Instant live preview toggle so users can verify rendered tables & highlights
class AnnotationRichComposer extends StatefulWidget {
  const AnnotationRichComposer({
    super.key,
    required this.controller,
    required this.chinese,
    required this.showCtrlEnterHint,
    this.autofocus = true,
  });

  final AnnotationRichTextController controller;
  final bool chinese;
  final bool showCtrlEnterHint;
  final bool autofocus;

  @override
  State<AnnotationRichComposer> createState() => _AnnotationRichComposerState();
}

class _AnnotationRichComposerState extends State<AnnotationRichComposer> {
  final FocusNode _inputFocus = FocusNode();
  bool _previewMode = false;
  String? _statusNotice;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _inputFocus.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  void _applyHighlight(String? color) {
    if (_previewMode) setState(() => _previewMode = false);
    final next = applyAnnotationHighlight(widget.controller.value, color);
    widget.controller.value = next;
    _inputFocus.requestFocus();
  }

  void _handleTableAction() {
    if (_previewMode) setState(() => _previewMode = false);
    final before = widget.controller.text;
    final next = insertOrConvertAnnotationTable(
      widget.controller.value,
      chinese: widget.chinese,
    );
    widget.controller.value = next;
    if (before.trim().isNotEmpty &&
        !before.contains('\n| ---') &&
        next.text.contains('\n| ---')) {
      setState(() {
        _statusNotice = widget.chinese
            ? '已识别并转换为表格'
            : 'Converted to Markdown table';
      });
    }
    _inputFocus.requestFocus();
  }

  Future<void> _handlePaste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final pasted = data?.text;
    if (pasted == null || pasted.isEmpty || !mounted) return;
    final converted = convertTabularTextToMarkdownTable(
      pasted,
      allowHeuristic: false,
    );
    final toInsert = converted ?? pasted;
    final val = widget.controller.value;
    final start = val.selection.isValid ? val.selection.start : val.text.length;
    final end = val.selection.isValid ? val.selection.end : val.text.length;
    final nextText =
        val.text.substring(0, start) + toInsert + val.text.substring(end);
    widget.controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: start + toInsert.length),
    );
    if (converted != null && mounted) {
      setState(() {
        _statusNotice = widget.chinese
            ? '已自动识别粘贴的表格'
            : 'Pasted table recognized automatically';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = widget.controller.text;
    final activeHl = activeAnnotationHighlight(widget.controller.value);
    final hasTable = annotationContainsTable(text);
    final hasHighlight = annotationContainsHighlight(text);
    final canHeuristicConvert =
        !hasTable &&
        text.trim().isNotEmpty &&
        convertTabularTextToMarkdownTable(text, allowHeuristic: true) != null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Compact formatting bar: fluorescent highlighters + table + preview
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: paper.subtleFill,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: paper.listDividerSoft),
          ),
          child: Wrap(
            spacing: 4,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 2, right: 2),
                child: Text(
                  widget.chinese ? '荧光' : 'Mark',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: paper.inkMuted,
                  ),
                ),
              ),
              for (final color in annotationHighlightColors)
                Tooltip(
                  message: annotationHighlightLabel(
                    color,
                    chinese: widget.chinese,
                  ),
                  child: InkWell(
                    key: ValueKey('annotation-hl-$color'),
                    canRequestFocus: false,
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => _applyHighlight(color),
                    child: Container(
                      width: 24,
                      height: 24,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: activeHl == color
                            ? annotationHighlightFill(color)
                            : Colors.transparent,
                        border: Border.all(
                          color: activeHl == color
                              ? annotationHighlightBorder(color)
                              : Colors.transparent,
                          width: 1.5,
                        ),
                      ),
                      child: Container(
                        width: 15,
                        height: 15,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: annotationHighlightFill(color),
                          border: Border.all(
                            color: annotationHighlightBorder(color)
                                .withValues(alpha: 0.72),
                            width: 1.1,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              Tooltip(
                message: widget.chinese ? '清除荧光标记' : 'Clear highlight',
                child: InkWell(
                  key: const ValueKey('annotation-hl-clear'),
                  canRequestFocus: false,
                  borderRadius: BorderRadius.circular(7),
                  onTap: () => _applyHighlight(null),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.format_clear_rounded,
                      size: 16,
                      color: paper.inkMuted,
                    ),
                  ),
                ),
              ),
              Container(
                width: 1,
                height: 16,
                margin: const EdgeInsets.symmetric(horizontal: 3),
                color: paper.listDividerSoft,
              ),
              Tooltip(
                message: canHeuristicConvert
                    ? (widget.chinese
                        ? '将当前多列文本智能转为表格'
                        : 'Convert tabular text to table')
                    : (widget.chinese
                        ? '插入表格（选中多行文本可自动转为表格）'
                        : 'Insert table or convert selected tabular text'),
                child: InkWell(
                  key: const ValueKey('annotation-table-btn'),
                  canRequestFocus: false,
                  borderRadius: BorderRadius.circular(8),
                  onTap: _handleTableAction,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: canHeuristicConvert
                          ? paper.amberSoft
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(8),
                      border: canHeuristicConvert
                          ? Border.all(
                              color: paper.amberGlow.withValues(alpha: 0.45),
                            )
                          : null,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.table_chart_outlined,
                          size: 15,
                          color: canHeuristicConvert
                              ? paper.amberGlow
                              : paper.inkMuted,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          canHeuristicConvert
                              ? (widget.chinese ? '识别表格' : 'To Table')
                              : (widget.chinese ? '表格' : 'Table'),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: canHeuristicConvert
                                ? paper.amberGlow
                                : paper.ink,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Container(
                width: 1,
                height: 16,
                margin: const EdgeInsets.symmetric(horizontal: 3),
                color: paper.listDividerSoft,
              ),
              InkWell(
                key: const ValueKey('annotation-preview-toggle'),
                canRequestFocus: false,
                borderRadius: BorderRadius.circular(8),
                onTap: () => setState(() => _previewMode = !_previewMode),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: _previewMode
                        ? scheme.primary.withValues(alpha: 0.14)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _previewMode
                            ? Icons.edit_outlined
                            : Icons.visibility_outlined,
                        size: 14.5,
                        color: _previewMode ? scheme.primary : paper.inkMuted,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _previewMode
                            ? (widget.chinese ? '继续编辑' : 'Edit')
                            : (widget.chinese ? '预览' : 'Preview'),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: _previewMode ? scheme.primary : paper.ink,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        if (_previewMode)
          Container(
            key: const ValueKey('annotation-preview-pane'),
            constraints: const BoxConstraints(minHeight: 112, maxHeight: 260),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: paper.sheet,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: paper.listDividerSoft),
            ),
            child: SingleChildScrollView(
              child: text.trim().isEmpty
                  ? Text(
                      widget.chinese ? '暂无预览内容' : 'Nothing to preview yet',
                      style: TextStyle(fontSize: 13.5, color: paper.inkSubtle),
                    )
                  : AnnotationBodyView(
                      text,
                      chinese: widget.chinese,
                      selectable: false,
                    ),
            ),
          )
        else
          Actions(
            actions: <Type, Action<Intent>>{
              PasteTextIntent: CallbackAction<PasteTextIntent>(
                onInvoke: (_) {
                  _handlePaste();
                  return null;
                },
              ),
            },
            child: TextField(
              key: const ValueKey('annotation-input-field'),
              controller: widget.controller,
              focusNode: _inputFocus,
              autofocus: widget.autofocus,
              minLines: 4,
              maxLines: 9,
              style: TextStyle(
                fontSize: 14,
                height: 1.55,
                color: paper.ink,
              ),
              decoration: InputDecoration(
                hintText: widget.chinese
                    ? '写下你的批注想法… 支持选中上荧光、直接粘贴表格或 Markdown 表格'
                    : 'Write your annotation... Highlight text or paste tables directly',
                helperText: _buildHelperText(
                  hasTable: hasTable,
                  hasHighlight: hasHighlight,
                ),
                helperStyle: TextStyle(
                  fontSize: 11.5,
                  color: paper.inkSubtle,
                ),
              ),
            ),
          ),
        if (!_previewMode && canHeuristicConvert) ...[
          const SizedBox(height: 6),
          InkWell(
            key: const ValueKey('annotation-detect-table-banner'),
            borderRadius: BorderRadius.circular(9),
            onTap: _handleTableAction,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: paper.amberSoft,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: paper.amberGlow.withValues(alpha: 0.36),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.auto_fix_high_rounded,
                    size: 14.5,
                    color: paper.amberGlow,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      widget.chinese
                          ? '检测到多列文本，点击一键识别为表格'
                          : 'Tabular text detected — tap to format as a table',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: paper.ink,
                      ),
                    ),
                  ),
                  Text(
                    widget.chinese ? '转为表格' : 'Convert',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: paper.amberGlow,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  String? _buildHelperText({
    required bool hasTable,
    required bool hasHighlight,
  }) {
    final hints = <String>[];
    if (_statusNotice != null) {
      hints.add(_statusNotice!);
    } else if (hasTable) {
      hints.add(
        widget.chinese ? '已识别表格，可点上方「预览」查看效果' : 'Table detected — tap Preview',
      );
    } else if (hasHighlight) {
      hints.add(
        widget.chinese ? '已添加荧光标记' : 'Highlight applied',
      );
    }
    if (widget.showCtrlEnterHint) {
      hints.add(
        widget.chinese ? '按 Ctrl + Enter 快速保存' : 'Press Ctrl + Enter to save',
      );
    }
    return hints.isEmpty ? null : hints.join(' · ');
  }
}
