import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../state/app_host.dart';
import '../state/library_controller.dart';
import '../theme/app_theme.dart';
import '../ui/ai_markdown.dart';
import '../ui/annotation_rich_widgets.dart';
import '../ui/note_editor_page.dart';
import '../vault/library_tree.dart';
import '../vault/vault_repository.dart';
import 'pdf_annotations.dart';
import 'pdf_ocr_service.dart';
import 'pdf_reader_outline.dart';
import 'pdf_reading_state.dart';

enum PdfLeftTab { outline, pages, annotations, ocr }

/// Slim hairline drag handle for resizing sidebars smoothly.
class PdfResizableDivider extends StatefulWidget {
  const PdfResizableDivider({
    super.key,
    required this.onDragDelta,
    this.onDragEnd,
  });

  final ValueChanged<double> onDragDelta;
  final VoidCallback? onDragEnd;

  @override
  State<PdfResizableDivider> createState() => _PdfResizableDividerState();
}

class _PdfResizableDividerState extends State<PdfResizableDivider> {
  var _hovered = false;
  var _dragging = false;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final active = _hovered || _dragging;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: (_) => setState(() => _dragging = true),
        onHorizontalDragUpdate: (d) => widget.onDragDelta(d.delta.dx),
        onHorizontalDragEnd: (_) {
          setState(() => _dragging = false);
          widget.onDragEnd?.call();
        },
        onHorizontalDragCancel: () {
          setState(() => _dragging = false);
          widget.onDragEnd?.call();
        },
        child: SizedBox(
          width: 7,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: active ? 3 : 1,
              height: active ? 48 : double.infinity,
              decoration: BoxDecoration(
                color: active
                    ? scheme.primary.withValues(alpha: 0.55)
                    : paper.hairline,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Independent, collapsible and resizable left sidebar following Pure design:
/// icon-driven tabs for Outline, Page Thumbnails, Annotations/Bookmarks, and
/// Background Local OCR status/inspector.
class PdfLeftSidebar extends StatefulWidget {
  const PdfLeftSidebar({
    super.key,
    required this.document,
    required this.currentPage,
    required this.totalPages,
    required this.outline,
    required this.embeddedContents,
    required this.generatingContents,
    required this.readingState,
    required this.editController,
    required this.ocrController,
    required this.onJumpToPage,
    required this.onGoToDest,
    required this.onGenerateContents,
    required this.onEditMarkupComment,
    required this.onSendToNote,
    required this.onRemoveBookmark,
    required this.onRemoveMark,
    required this.onClose,
    this.onCreateNoteFromOcr,
    this.initialTab = PdfLeftTab.outline,
  });

  final PdfDocument? document;
  final int currentPage;
  final int totalPages;
  final List<ReaderOutlineEntry> outline;
  final bool embeddedContents;
  final bool generatingContents;
  final PdfReadingState? readingState;
  final PdfEditController? editController;
  final PdfOcrController? ocrController;
  final Future<void> Function(int page) onJumpToPage;
  final Future<void> Function(PdfDest dest) onGoToDest;
  final VoidCallback onGenerateContents;
  final Future<void> Function(PdfMarkupAnnotation markup) onEditMarkupComment;
  final Future<void> Function(String markdown) onSendToNote;
  final void Function(PdfBookmark bookmark) onRemoveBookmark;
  final void Function(PdfMark mark) onRemoveMark;
  final VoidCallback onClose;
  final Future<void> Function(String markdown, {required bool allPages})?
  onCreateNoteFromOcr;
  final PdfLeftTab initialTab;

  @override
  State<PdfLeftSidebar> createState() => _PdfLeftSidebarState();
}

class _PdfLeftSidebarState extends State<PdfLeftSidebar> {
  late PdfLeftTab _tab = widget.initialTab;
  bool _ocrPreserveFormat = true;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final zh = Localizations.localeOf(context).languageCode == 'zh';

    return Container(
      color: paper.sidebar,
      child: Column(
        children: [
          // Compact Pure icon tab bar + collapse button
          Container(
            height: 46,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: paper.canvas.withValues(alpha: 0.92),
              border: Border(bottom: BorderSide(color: paper.hairline)),
            ),
            child: Row(
              children: [
                _tabIcon(
                  tab: PdfLeftTab.outline,
                  icon: Icons.format_list_bulleted_rounded,
                  tooltip: zh ? '目录' : 'Contents',
                  scheme: scheme,
                  paper: paper,
                ),
                _tabIcon(
                  tab: PdfLeftTab.pages,
                  icon: Icons.grid_view_rounded,
                  tooltip: zh ? '页面缩略图' : 'Pages',
                  scheme: scheme,
                  paper: paper,
                ),
                _tabIcon(
                  tab: PdfLeftTab.annotations,
                  icon: Icons.bookmarks_outlined,
                  tooltip: zh ? '批注与书签' : 'Annotations & Bookmarks',
                  scheme: scheme,
                  paper: paper,
                ),
                _tabIcon(
                  tab: PdfLeftTab.ocr,
                  icon: Icons.document_scanner_outlined,
                  tooltip: zh ? '本地 OCR' : 'Local OCR',
                  scheme: scheme,
                  paper: paper,
                ),
                const Spacer(),
                IconButton(
                  key: const ValueKey('pdf-left-sidebar-close'),
                  visualDensity: VisualDensity.compact,
                  tooltip: zh ? '收起左侧栏' : 'Collapse left sidebar',
                  onPressed: widget.onClose,
                  icon: Icon(
                    Icons.chevron_left_rounded,
                    size: 20,
                    color: paper.inkMuted,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: switch (_tab) {
              PdfLeftTab.outline => _buildOutline(context, paper, zh),
              PdfLeftTab.pages => _buildPages(context, paper, scheme, zh),
              PdfLeftTab.annotations => _buildAnnotations(
                context,
                paper,
                scheme,
                zh,
              ),
              PdfLeftTab.ocr => _buildOcrPanel(context, paper, scheme, zh),
            },
          ),
        ],
      ),
    );
  }

  Widget _tabIcon({
    required PdfLeftTab tab,
    required IconData icon,
    required String tooltip,
    required ColorScheme scheme,
    required PaperPalette paper,
  }) {
    final active = _tab == tab;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        key: ValueKey('pdf-left-tab-${tab.name}'),
        borderRadius: BorderRadius.circular(8),
        onTap: () => setState(() => _tab = tab),
        child: Container(
          width: 34,
          height: 32,
          margin: const EdgeInsets.symmetric(horizontal: 1.5),
          decoration: BoxDecoration(
            color: active
                ? scheme.primary.withValues(alpha: 0.12)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            icon,
            size: 18,
            color: active ? scheme.primary : paper.inkMuted,
          ),
        ),
      ),
    );
  }

  Widget _buildOutline(BuildContext context, PaperPalette paper, bool zh) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.outline.isEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              zh
                  ? '此 PDF 暂无内置目录，可智能采样生成目录或添加书签。'
                  : 'No embedded outline. Generate a draft or add bookmarks.',
              style: TextStyle(fontSize: 12.5, color: paper.inkMuted),
            ),
          ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 6),
            children: [
              for (final entry in widget.outline) _outlineTile(entry, paper),
            ],
          ),
        ),
        if (!widget.embeddedContents)
          Padding(
            padding: const EdgeInsets.all(10),
            child: OutlinedButton.icon(
              onPressed: widget.generatingContents
                  ? null
                  : widget.onGenerateContents,
              icon: const Icon(Icons.auto_awesome_outlined, size: 16),
              label: Text(zh ? '生成目录' : 'Generate Contents'),
            ),
          ),
      ],
    );
  }

  Widget _outlineTile(
    ReaderOutlineEntry entry,
    PaperPalette paper, {
    int depth = 0,
  }) {
    final active = entry.page != null && entry.page == widget.currentPage;
    final tile = InkWell(
      onTap: entry.page == null
          ? null
          : () {
              if (entry.destination != null) {
                unawaited(widget.onGoToDest(entry.destination!));
              } else {
                unawaited(widget.onJumpToPage(entry.page!));
              }
            },
      child: Container(
        padding: EdgeInsets.fromLTRB(12 + depth * 12.0, 7, 12, 7),
        color: active ? paper.accentSoft : Colors.transparent,
        child: Row(
          children: [
            Expanded(
              child: Text(
                entry.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.8,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: paper.ink,
                ),
              ),
            ),
            if (entry.page != null)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(
                  '${entry.page}',
                  style: TextStyle(fontSize: 11.5, color: paper.inkSubtle),
                ),
              ),
          ],
        ),
      ),
    );
    if (entry.children.isEmpty) return tile;
    return ExpansionTile(
      key: PageStorageKey('sidebar-outline-$depth-${entry.title}-${entry.page}'),
      tilePadding: EdgeInsets.zero,
      childrenPadding: EdgeInsets.zero,
      title: tile,
      children: [
        for (final child in entry.children)
          _outlineTile(child, paper, depth: depth + 1),
      ],
    );
  }

  Widget _buildPages(
    BuildContext context,
    PaperPalette paper,
    ColorScheme scheme,
    bool zh,
  ) {
    final doc = widget.document;
    if (doc == null || widget.totalPages < 1) {
      return const Center(child: CircularProgressIndicator());
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      itemCount: widget.totalPages,
      itemBuilder: (context, index) {
        final pageNumber = index + 1;
        final active = pageNumber == widget.currentPage;
        final hasEdits =
            widget.editController?.doc.pageHasEdits(pageNumber) ?? false;
        final hasOcr = widget.ocrController?.hasOcrBoxes(pageNumber) ?? false;
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => unawaited(widget.onJumpToPage(pageNumber)),
            child: Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: active
                    ? scheme.primary.withValues(alpha: 0.08)
                    : paper.elevated,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: active ? scheme.primary : paper.hairline,
                  width: active ? 1.5 : 1,
                ),
              ),
              child: Column(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: SizedBox(
                      height: 128,
                      child: PdfPageView(
                        document: doc,
                        pageNumber: pageNumber,
                        alignment: Alignment.center,
                        maximumDpi: 60,
                      ),
                    ),
                  ),
                  const SizedBox(height: 5),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        zh ? '第 $pageNumber 页' : 'Page $pageNumber',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                          color: active ? scheme.primary : paper.inkMuted,
                        ),
                      ),
                      if (hasEdits) ...[
                        const SizedBox(width: 5),
                        Icon(
                          Icons.edit_rounded,
                          size: 11,
                          color: scheme.primary,
                        ),
                      ],
                      if (hasOcr) ...[
                        const SizedBox(width: 4),
                        Icon(
                          Icons.text_snippet_outlined,
                          size: 11,
                          color: paper.success,
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildAnnotations(
    BuildContext context,
    PaperPalette paper,
    ColorScheme scheme,
    bool zh,
  ) {
    final edit = widget.editController;
    final state = widget.readingState;
    final list = edit?.doc;

    return ListenableBuilder(
      listenable: edit ?? ValueNotifier<int>(0),
      builder: (context, _) {
        final doc = edit?.doc ?? list;
        final markups = doc?.markups ?? const <PdfMarkupAnnotation>[];
        final textBoxes = doc?.textBoxes ?? const <PdfTextBoxItem>[];
        final textEdits = doc?.textEdits ?? const <PdfTextEditItem>[];
        final bookmarks = state?.bookmarks ?? const <PdfBookmark>[];
        final marks = state?.marks ?? const <PdfMark>[];
        final empty =
            markups.isEmpty &&
            textBoxes.isEmpty &&
            textEdits.isEmpty &&
            bookmarks.isEmpty &&
            marks.isEmpty;

        if (empty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                zh
                    ? '暂无高亮、批注、文本框或书签。\n选中文本或使用顶部工具栏即可开始批注。'
                    : 'No highlights, notes, or bookmarks yet.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: paper.inkSubtle),
              ),
            ),
          );
        }

        return ListView(
          padding: const EdgeInsets.all(10),
          children: [
            if (bookmarks.isNotEmpty) ...[
              _sectionHeader(zh ? '书签' : 'Bookmarks', bookmarks.length, paper),
              for (final b in bookmarks)
                _cardTile(
                  paper: paper,
                  leading: Icon(
                    Icons.bookmark_rounded,
                    size: 16,
                    color: scheme.primary,
                  ),
                  title: b.label,
                  page: b.page,
                  zh: zh,
                  onTap: () => unawaited(widget.onJumpToPage(b.page)),
                  onDelete: () => widget.onRemoveBookmark(b),
                ),
              const SizedBox(height: 8),
            ],
            if (markups.isNotEmpty) ...[
              _sectionHeader(zh ? '高亮与划线' : 'Highlights & Markups', markups.length, paper),
              for (final m in markups)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: paper.elevated,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: paper.hairline),
                  ),
                  child: InkWell(
                    onTap: () => unawaited(widget.onJumpToPage(m.page)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: m.colorArgb != null
                                    ? Color(m.colorArgb!)
                                    : annotationHighlightFill(m.color),
                                border: Border.all(
                                  color: m.colorArgb != null
                                      ? Color(m.colorArgb!)
                                      : annotationHighlightBorder(m.color),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              zh ? '第 ${m.page} 页' : 'Page ${m.page}',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: paper.inkMuted,
                              ),
                            ),
                            const Spacer(),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints(
                                minWidth: 26,
                                minHeight: 26,
                              ),
                              padding: EdgeInsets.zero,
                              tooltip: zh ? '编辑富文本批注' : 'Edit rich note',
                              onPressed: () =>
                                  unawaited(widget.onEditMarkupComment(m)),
                              icon: Icon(
                                Icons.edit_outlined,
                                size: 15,
                                color: paper.inkMuted,
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints(
                                minWidth: 26,
                                minHeight: 26,
                              ),
                              padding: EdgeInsets.zero,
                              tooltip: zh ? '摘录到右侧笔记' : 'Send to note',
                              onPressed: () {
                                final md = StringBuffer();
                                if (m.quote.trim().isNotEmpty) {
                                  md.writeln(
                                    '> ${m.quote.trim()} *(P.${m.page})*',
                                  );
                                }
                                if (m.comment.trim().isNotEmpty) {
                                  md.writeln('\n${m.comment.trim()}');
                                }
                                unawaited(
                                  widget.onSendToNote(md.toString().trim()),
                                );
                              },
                              icon: Icon(
                                Icons.note_add_outlined,
                                size: 15,
                                color: paper.inkMuted,
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints(
                                minWidth: 26,
                                minHeight: 26,
                              ),
                              padding: EdgeInsets.zero,
                              tooltip: uiLabel(context, AppText.delete),
                              onPressed: () => edit?.removeMarkup(m.id),
                              icon: Icon(
                                Icons.delete_outline_rounded,
                                size: 15,
                                color: paper.inkSubtle,
                              ),
                            ),
                          ],
                        ),
                        if (m.quote.trim().isNotEmpty) ...[
                          const SizedBox(height: 5),
                          Text(
                            m.quote.trim(),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.2,
                              color: paper.inkMuted,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ],
                        if (m.comment.trim().isNotEmpty) ...[
                          const SizedBox(height: 6),
                          AnnotationBodyView(
                            m.comment,
                            compact: true,
                            selectable: false,
                            chinese: zh,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 6),
            ],
            if (textEdits.isNotEmpty) ...[
              _sectionHeader(zh ? '原文修订' : 'Original Text Edits', textEdits.length, paper),
              for (final e in textEdits)
                _cardTile(
                  paper: paper,
                  leading: Icon(
                    Icons.find_replace_rounded,
                    size: 16,
                    color: scheme.primary,
                  ),
                  title: '${e.originalText} → ${e.editedText}',
                  page: e.page,
                  zh: zh,
                  onTap: () => unawaited(widget.onJumpToPage(e.page)),
                  onDelete: () => edit?.removeTextEdit(e.id),
                ),
              const SizedBox(height: 6),
            ],
            if (textBoxes.isNotEmpty) ...[
              _sectionHeader(zh ? '文本框' : 'Text Boxes', textBoxes.length, paper),
              for (final t in textBoxes)
                _cardTile(
                  paper: paper,
                  leading: Icon(
                    Icons.text_fields_rounded,
                    size: 16,
                    color: paper.inkMuted,
                  ),
                  title: t.text.trim().isEmpty ? '(空白文本框)' : t.text.trim(),
                  page: t.page,
                  zh: zh,
                  onTap: () => unawaited(widget.onJumpToPage(t.page)),
                  onDelete: () => edit?.removeTextBox(t.id),
                ),
              const SizedBox(height: 6),
            ],
            if (marks.isNotEmpty) ...[
              _sectionHeader(zh ? '页内标记' : 'Page Notes', marks.length, paper),
              for (final mk in marks)
                _cardTile(
                  paper: paper,
                  leading: Icon(
                    Icons.edit_note_rounded,
                    size: 16,
                    color: paper.inkMuted,
                  ),
                  title: mk.note.isEmpty
                      ? (zh ? '第 ${mk.page} 页标记' : 'Page ${mk.page} mark')
                      : mk.note,
                  page: mk.page,
                  zh: zh,
                  onTap: () => unawaited(widget.onJumpToPage(mk.page)),
                  onDelete: () => widget.onRemoveMark(mk),
                ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildOcrPanel(
    BuildContext context,
    PaperPalette paper,
    ColorScheme scheme,
    bool zh,
  ) {
    final ocr = widget.ocrController;
    if (ocr == null) {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: ocr,
      builder: (context, _) {
        final formattedText = ocr.pageFormattedMarkdown(widget.currentPage);
        final rawText = ocr.pageRawText(widget.currentPage);
        final curText = _ocrPreserveFormat ? formattedText : rawText;
        final curBoxes = ocr.boxesForPage(widget.currentPage);
        final busy = ocr.isProcessing;
        return Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: paper.elevated,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: paper.hairline),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.document_scanner_outlined,
                          size: 16,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            zh ? '本地离线 OCR（识别文字与版面格式）' : 'Local Offline OCR (Text & Layout)',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: paper.ink,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      busy
                          ? (zh
                                ? '正在后台识别第 ${ocr.activePage} 页 · 已缓存 ${ocr.recognizedPageCount}/${math.max(1, ocr.totalPages)} 页'
                                : 'Recognizing page ${ocr.activePage}... (${ocr.recognizedPageCount}/${ocr.totalPages})')
                          : (zh
                                ? '已缓存 ${ocr.recognizedPageCount} 页 OCR（自动还原标题、段落、列表与表格）'
                                : '${ocr.recognizedPageCount} pages cached locally with layout formatting'),
                      style: TextStyle(fontSize: 11.8, color: paper.inkMuted),
                    ),
                    if (busy) ...[
                      const SizedBox(height: 6),
                      const LinearProgressIndicator(minHeight: 2.5),
                    ],
                    if (ocr.lastError != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        ocr.lastError!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: scheme.error),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                          ),
                          onPressed: () => unawaited(
                            ocr.recognizePageNow(
                              widget.currentPage,
                              force: true,
                            ),
                          ),
                          icon: const Icon(Icons.refresh_rounded, size: 15),
                          label: Text(
                            zh ? '识别本页' : 'OCR Page',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                        if (ocr.isFullScanRunning || busy)
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                            ),
                            onPressed: ocr.pauseOrStop,
                            icon: const Icon(Icons.pause_rounded, size: 15),
                            label: Text(
                              zh ? '暂停' : 'Pause',
                              style: const TextStyle(fontSize: 12),
                            ),
                          )
                        else
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                            ),
                            onPressed: () => unawaited(
                              ocr.startFullDocumentOcr(
                                startFromPage: widget.currentPage,
                              ),
                            ),
                            icon: const Icon(Icons.layers_outlined, size: 15),
                            label: Text(
                              zh ? '全文后台 OCR' : 'Full OCR',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        if (widget.onCreateNoteFromOcr != null &&
                            ocr.recognizedPageCount > 0)
                          OutlinedButton.icon(
                            key: const ValueKey('pdf-ocr-export-note'),
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                            ),
                            onPressed: () {
                              final allPages = ocr.recognizedPageCount > 1;
                              final md = allPages
                                  ? ocr.allRecognizedMarkdown()
                                  : formattedText;
                              if (md.trim().isNotEmpty) {
                                unawaited(
                                  widget.onCreateNoteFromOcr!(
                                    md,
                                    allPages: allPages,
                                  ),
                                );
                              }
                            },
                            icon: const Icon(
                              Icons.article_outlined,
                              size: 15,
                            ),
                            label: Text(
                              ocr.recognizedPageCount > 1
                                  ? (zh ? '转存为笔记' : 'Save as Note')
                                  : (zh ? '本页转笔记' : 'Page to Note'),
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      zh
                          ? '第 ${widget.currentPage} 页 (${curBoxes.length} 行)'
                          : 'Page ${widget.currentPage} (${curBoxes.length} lines)',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: paper.inkMuted,
                      ),
                    ),
                  ),
                  if (curText.isNotEmpty) ...[
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: zh
                          ? (_ocrPreserveFormat
                                ? '复制保留格式文本 (Markdown)'
                                : '复制纯文本')
                          : (_ocrPreserveFormat
                                ? 'Copy formatted Markdown'
                                : 'Copy plain text'),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: curText));
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              zh
                                  ? (_ocrPreserveFormat
                                        ? '已复制保留格式 OCR 内容'
                                        : '已复制纯文本 OCR 内容')
                                  : 'Copied OCR content',
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded, size: 16),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: zh ? '按格式发送到右侧笔记' : 'Send formatted to note',
                      onPressed: () => unawaited(
                        widget.onSendToNote(
                          '### 第 ${widget.currentPage} 页 OCR 摘录\n\n$curText',
                        ),
                      ),
                      icon: const Icon(Icons.note_add_outlined, size: 16),
                    ),
                  ],
                ],
              ),
              if (curText.isNotEmpty) ...[
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    ChoiceChip(
                      key: const ValueKey('pdf-ocr-mode-formatted'),
                      selected: _ocrPreserveFormat,
                      visualDensity: VisualDensity.compact,
                      label: Text(
                        zh ? '排版格式' : 'Formatted',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      onSelected: (_) =>
                          setState(() => _ocrPreserveFormat = true),
                    ),
                    ChoiceChip(
                      key: const ValueKey('pdf-ocr-mode-plain'),
                      selected: !_ocrPreserveFormat,
                      visualDensity: VisualDensity.compact,
                      label: Text(
                        zh ? '纯文本' : 'Plain Text',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      onSelected: (_) =>
                          setState(() => _ocrPreserveFormat = false),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 6),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: paper.canvas,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: paper.hairline),
                  ),
                  child: curText.isEmpty
                      ? Center(
                          child: Text(
                            zh
                                ? '本页若为扫描件将自动后台识别，识别后保留标题、列表、表格和段落格式，并可直接在画布上框选、搜索和复制。'
                                : 'Scanned pages are recognized automatically with layout preservation.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12,
                              color: paper.inkSubtle,
                            ),
                          ),
                        )
                      : SingleChildScrollView(
                          child: _ocrPreserveFormat
                              ? AiMarkdown(curText)
                              : SelectableText(
                                  curText,
                                  style: TextStyle(
                                    fontSize: 12.6,
                                    height: 1.55,
                                    color: paper.ink,
                                  ),
                                ),
                        ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _sectionHeader(String title, int count, PaperPalette paper) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 2, 4, 6),
    child: Text(
      '$title ($count)',
      style: TextStyle(
        fontSize: 11.5,
        fontWeight: FontWeight.w700,
        color: paper.inkSubtle,
      ),
    ),
  );

  Widget _cardTile({
    required PaperPalette paper,
    required Widget leading,
    required String title,
    required int page,
    required bool zh,
    required VoidCallback onTap,
    required VoidCallback onDelete,
  }) => Container(
    margin: const EdgeInsets.only(bottom: 6),
    decoration: BoxDecoration(
      color: paper.elevated,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: paper.hairline),
    ),
    child: ListTile(
      dense: true,
      visualDensity: VisualDensity.compact,
      leading: leading,
      title: Text(
        title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12.5, color: paper.ink),
      ),
      subtitle: Text(
        zh ? '第 $page 页' : 'Page $page',
        style: TextStyle(fontSize: 11, color: paper.inkSubtle),
      ),
      onTap: onTap,
      trailing: IconButton(
        visualDensity: VisualDensity.compact,
        icon: Icon(Icons.delete_outline_rounded, size: 16, color: paper.inkSubtle),
        onPressed: onDelete,
      ),
    ),
  );
}

/// Independent, collapsible and resizable right sidebar that directly reuses
/// PureNote's existing [NoteEditorPage] in embedded mode — zero re-invented
/// editor code! Automatically links or creates a companion Markdown note beside
/// the PDF and allows switching to any existing note in the vault.
class PdfRightNoteSidebar extends StatefulWidget {
  const PdfRightNoteSidebar({
    super.key,
    required this.library,
    required this.host,
    required this.pdfRelativePath,
    required this.pdfTitle,
    required this.initialLinkedNotePath,
    required this.embedController,
    required this.onLinkedNoteChanged,
    required this.onClose,
  });

  final LibraryController library;
  final AppHost? host;
  final String pdfRelativePath;
  final String pdfTitle;
  final String? initialLinkedNotePath;
  final NoteEditorEmbedController embedController;
  final ValueChanged<String> onLinkedNoteChanged;
  final VoidCallback onClose;

  @override
  State<PdfRightNoteSidebar> createState() => _PdfRightNoteSidebarState();
}

class _PdfRightNoteSidebarState extends State<PdfRightNoteSidebar> {
  String? _notePath;
  bool _resolving = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_resolveInitialNote());
  }

  Future<void> _resolveInitialNote() async {
    try {
      final repo = widget.library.repo;
      final fs = repo.fs;
      final candidate = widget.initialLinkedNotePath?.trim() ?? '';
      if (candidate.isNotEmpty && await fs.exists(candidate)) {
        if (mounted) {
          setState(() {
            _notePath = candidate;
            _resolving = false;
          });
        }
        return;
      }

      // Create or reuse a companion reading note in the same Book folder.
      final bookPath = libraryParent(widget.pdfRelativePath);
      final cleanTitle = widget.pdfTitle
          .replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '')
          .trim();
      final desiredName = '${cleanTitle.isEmpty ? 'PDF' : cleanTitle} · 阅读笔记.md';
      final companionPath =
          bookPath.isEmpty ? desiredName : '$bookPath/$desiredName';
      if (!await fs.exists(companionPath)) {
        if (bookPath.isNotEmpty) {
          await fs.ensureDir(bookPath);
        }
        final header = '# ${cleanTitle.isEmpty ? 'PDF' : cleanTitle} · 阅读笔记\n\n';
        await fs.writeStringAtomic(companionPath, header);
        await widget.library.refresh();
      }
      widget.onLinkedNoteChanged(companionPath);
      if (mounted) {
        setState(() {
          _notePath = companionPath;
          _resolving = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = '$error';
          _resolving = false;
        });
      }
    }
  }

  Future<void> _switchOrCreateNote() async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final bookPath = libraryParent(widget.pdfRelativePath);
    final entries = <EntryInfo>[
      ...await widget.library.repo.entriesIn(bookPath),
      ...await widget.library.repo.recent(),
    ];
    final seen = <String>{};
    final notes = <EntryInfo>[];
    for (final e in entries) {
      if (e.kind == EntryKind.markdown && seen.add(e.relativePath)) {
        notes.add(e);
      }
    }
    notes.sort((a, b) {
      final aSame = libraryParent(a.relativePath) == bookPath ? 0 : 1;
      final bSame = libraryParent(b.relativePath) == bookPath ? 0 : 1;
      if (aSame != bSame) return aSame.compareTo(bSame);
      return b.modified.compareTo(a.modified);
    });
    if (!mounted) return;

    final picked = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(zh ? '切换关联笔记' : 'Switch Linked Note'),
        content: SizedBox(
          width: 380,
          height: 360,
          child: Column(
            children: [
              ListTile(
                dense: true,
                leading: const Icon(Icons.add_circle_outline_rounded),
                title: Text(zh ? '在当前笔记本新建笔记' : 'New note in this Book'),
                onTap: () => Navigator.pop(dialogContext, '__NEW__'),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  itemCount: notes.length,
                  itemBuilder: (_, i) {
                    final item = notes[i];
                    final selected = item.relativePath == _notePath;
                    return ListTile(
                      dense: true,
                      selected: selected,
                      leading: Icon(
                        selected
                            ? Icons.check_circle_rounded
                            : Icons.description_outlined,
                        size: 18,
                      ),
                      title: Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        libraryParent(item.relativePath).isEmpty
                            ? (zh ? '根目录' : 'Root')
                            : libraryParent(item.relativePath),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () =>
                          Navigator.pop(dialogContext, item.relativePath),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const UiText(AppText.cancel),
          ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    await widget.embedController.saveNow();

    String nextPath = picked;
    if (picked == '__NEW__') {
      final created = await widget.library.createNote(parent: bookPath);
      if (!mounted) return;
      nextPath = created.relativePath;
    }
    widget.onLinkedNoteChanged(nextPath);
    if (mounted) {
      setState(() => _notePath = nextPath);
    }
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final host = widget.host;

    if (host == null) {
      return Container(
        color: paper.canvas,
        alignment: Alignment.center,
        padding: const EdgeInsets.all(20),
        child: Text(
          zh ? '当前预览上下文未关联笔记宿主。' : 'Note host is unavailable in this view.',
          style: TextStyle(fontSize: 12.5, color: paper.inkMuted),
        ),
      );
    }
    if (_resolving) {
      return Container(
        color: paper.canvas,
        alignment: Alignment.center,
        child: const CircularProgressIndicator(),
      );
    }
    if (_error != null || _notePath == null) {
      return Container(
        color: paper.canvas,
        alignment: Alignment.center,
        padding: const EdgeInsets.all(20),
        child: Text(
          _error ?? (zh ? '无法打开关联笔记' : 'Unable to open linked note'),
          style: TextStyle(fontSize: 12.5, color: paper.inkMuted),
        ),
      );
    }

    final noteTitle = libraryName(_notePath!)
        .replaceAll(RegExp(r'\.md$', caseSensitive: false), '');
    return NoteEditorPage(
      key: ValueKey('pdf-embedded-note-$_notePath'),
      library: widget.library,
      host: host,
      relativePath: _notePath!,
      embedded: true,
      embedController: widget.embedController,
      onCloseEmbedded: widget.onClose,
      embeddedHeaderLeading: InkWell(
        key: const ValueKey('pdf-switch-linked-note'),
        borderRadius: BorderRadius.circular(8),
        onTap: () => unawaited(_switchOrCreateNote()),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.description_outlined, size: 15, color: paper.inkMuted),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  noteTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.8,
                    fontWeight: FontWeight.w600,
                    color: paper.ink,
                  ),
                ),
              ),
              Icon(
                Icons.arrow_drop_down_rounded,
                size: 18,
                color: paper.inkMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
