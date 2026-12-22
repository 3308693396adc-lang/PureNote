import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../markdown/html_codec.dart';
import '../ai/local_llm/llm_model_registry.dart';
import '../markdown/markdown_codec.dart';
import '../model/document.dart';
import '../scan/local_ocr_engine.dart';
import '../scan/scan_service.dart' show OcrLineBox, ScanAiDraft;
import '../secrets/secret_store.dart';
import '../settings/app_settings.dart';
import '../state/app_host.dart';
import '../state/library_controller.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import '../ui/annotation_rich_widgets.dart';
import '../ui/book_navigation.dart';
import '../ui/compact_more_menu.dart';
import '../ui/desktop_window_controls.dart';
import '../ui/note_editor_page.dart';
import '../ui/translation_dialog.dart';
import '../util/hash.dart';
import '../util/ids.dart';
import '../vault/library_tree.dart';
import '../vault/vault_repository.dart';
import 'pdf_annotations.dart';
import 'pdf_ephemeral_highlight.dart';
import 'pdf_export_service.dart';
import 'pdf_preserved_export.dart';
import 'pdf_file_access.dart';
import 'pdf_fit.dart';
import 'pdf_jump.dart';
import 'pdf_ocr_service.dart';
import 'pdf_overlay_painter.dart';
import 'pdf_reader_location.dart';
import 'pdf_reader_outline.dart';
import 'pdf_reading_state.dart';
import 'pdf_sidebars.dart';

class PdfReaderPage extends StatefulWidget {
  const PdfReaderPage({
    super.key,
    required this.library,
    required this.relativePath,
    required this.title,
    this.host,
    this.openAtPage,
    this.highlight,
    this.fallbackHighlight,
  });

  final LibraryController library;
  final String relativePath;
  final String title;
  final AppHost? host;
  final int? openAtPage;
  final String? highlight;
  final String? fallbackHighlight;

  @override
  State<PdfReaderPage> createState() => _PdfReaderPageState();
}

class _PdfReaderPageState extends State<PdfReaderPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _controller = PdfViewerController();
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _inlineTextCtrl = TextEditingController();
  late final _inlineTextFocus = FocusNode(
    debugLabel: 'pdf-inline-answer-input',
    onKeyEvent: _handleInlineTextKeyEvent,
  );
  final _rightSidebarFocus = FocusNode(debugLabel: 'pdf-right-note-sidebar');
  final _viewportTick = ValueNotifier<int>(0);
  final _paintCallbacks = <PdfViewerPagePaintCallback>[];
  final _noteEmbed = NoteEditorEmbedController();
  final _toolbarScroll = ScrollController();

  late String _path = widget.relativePath;
  late String _title = widget.title;
  bool _starred = false;
  bool _dockExpanded = true;
  bool _trashedInSession = false;

  LocalPdfFile? _localFile;
  String? _error;
  String _entryId = '';
  PdfReadingState? _state;
  PdfDocument? _document;
  PdfTextSearcher? _searcher;
  PdfEditController? _editController;
  PdfOcrController? _ocrController;
  Timer? _saveTimer;
  var _page = 1;
  var _totalPages = 0;
  var _searchOpen = false;
  var _restored = false;
  final _displayPage = ValueNotifier<int>(1);
  final _displayZoom = ValueNotifier<int>(100);
  final _selectedText = ValueNotifier<String>('');
  String _selectedContext = '';
  List<({int page, List<PdfNormRect> rects})> _nativeSelectedRects = const [];
  PdfOcrSelection? _ocrSelection;
  int _selectionSeq = 0;
  Widget? _canvas;
  bool _toolsVisible = true;
  bool _selectText = !Platform.isAndroid;
  bool _ocrSelectMode = false;
  bool _generatingContents = false;
  bool _cancelContents = false;
  bool _embeddedContents = false;
  List<ReaderOutlineEntry> _outline = const [];
  Future<void> _saveQueue = Future.value();
  bool _zoomUpdatePending = false;
  var _restoreAttempts = 0;
  bool _restoringLocation = false;
  PdfJumpCoordinator _jump = PdfJumpCoordinator(savedPage: 1);
  bool _highlightPending = false;
  EphemeralPageHighlight? _ephemeralHighlight;
  bool _ephemeralLocating = false;
  int _ephemeralToken = 0;
  AnimationController? _pulseController;

  // Editing tool & attribute state
  PdfZoomMode _zoomMode = PdfZoomMode.fitWidth;
  bool _applyingProgrammaticZoom = false;
  PdfEditorTool _tool = PdfEditorTool.read;
  String _markupColor = 'yellow';
  PdfMarkupKind _lineMarkupKind = PdfMarkupKind.underline;
  int _inkColorArgb = 0xFF1D4ED8;
  double _inkWidth = 0.0034;
  int _textColorArgb = 0xFF111827;
  int _textBgArgb = 0;
  double _textSizeRatio = 0.021;
  String _textFontFamily = 'sans';
  bool _textBold = false;
  bool _textItalic = false;
  double _eraserRadius = 0.022;
  String? _selectedEditItemId;
  bool _editSourceChanged = false;
  String? _sourceSha256;
  Object? _lastReportedEditSaveError;

  // Inline on-canvas text-box answer editing state (no blocking modal popup)
  int? _inlineTextPage;
  PdfNormRect? _inlineTextRect;
  String? _inlineEditingBoxId;
  String? _lastTappedBoxId;
  DateTime? _lastBoxTapAt;

  // Live gesture state for drawing, drag-highlighting, OCR drag-select, and
  // text-box dragging.
  int? _gesturePage;
  Offset? _gestureStartNorm;
  Offset? _gestureCurrentNorm;
  List<PdfNormPoint> _activeStrokePoints = const [];
  String? _draggingTextBoxId;
  Offset? _draggingTextBoxOffset;
  PdfNormRect? _textBoxDragRect;
  bool _resizingTextBox = false;

  // OCR search state (merged seamlessly with native PdfTextSearcher)
  List<PdfOcrSearchMatch> _ocrSearchMatches = const [];
  int? _activeOcrSearchIndex;

  // Independent collapsible & resizable left/right sidebars
  bool _leftOpen = false;
  PdfLeftTab _leftTab = PdfLeftTab.outline;
  double _leftWidth = 264;
  bool _rightOpen = false;
  double _rightWidth = 390;
  String? _linkedNotePath;

  static const _inkPalette = <int>[
    0xFF111827,
    0xFF1D4ED8,
    0xFFDC2626,
    0xFF15803D,
    0xFF7C3AED,
    0xFFD97706,
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pulseController =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 900),
          value: 0.0,
        )..addListener(() {
          if (mounted && _controller.isReady) {
            _controller.invalidate();
          }
        });
    _controller.addListener(_onViewportChanged);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant PdfReaderPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final page = widget.openAtPage;
    final highlightChanged =
        widget.highlight != oldWidget.highlight ||
        widget.fallbackHighlight != oldWidget.fallbackHighlight;
    if (widget.relativePath == oldWidget.relativePath &&
        page != null &&
        page > 0 &&
        (page != oldWidget.openAtPage || highlightChanged)) {
      unawaited(_jumpAndHighlightExternal(page));
    }
  }

  Future<void> _jumpAndHighlightExternal(int page) async {
    _clearEphemeralHighlight();
    await jumpToPage(page);
    final quote = widget.highlight?.trim() ?? '';
    if (mounted && quote.isNotEmpty) {
      await _resolveEphemeralHighlight(
        targetPage: page,
        quote: quote,
        fallback: widget.fallbackHighlight,
      );
    }
  }

  Future<void> jumpToPage(int page) async {
    _highlightPending = false;
    _clearEphemeralHighlight();
    _jump.userNavigated();
    final applied = await _jump.jumpTo(
      page,
      totalPages: _totalPages,
      goTo: _goToPageNow,
    );
    if (applied && mounted) {
      _page = _jump.currentPage;
      _displayPage.value = _page;
      _scheduleSave();
      unawaited(_ocrController?.onPageVisible(_page));
    }
  }

  Future<void> _goToPageNow(int page) async {
    if (!mounted || !_controller.isReady) return;
    await _controller.goToPage(pageNumber: page, duration: Duration.zero);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _commitInlineTextBox(notify: false);
    _ephemeralToken++;
    _pulseController?.dispose();
    _saveTimer?.cancel();
    _cancelContents = true;
    try {
      _captureLocation();
    } catch (_) {}
    _controller.removeListener(_onViewportChanged);
    if (!_trashedInSession) {
      unawaited(_persist().catchError((Object _) {}));
    }
    unawaited(_noteEmbed.saveNow().catchError((Object _) {}));
    if (widget.host?.session.activeEditingPath == _path) {
      widget.host?.session.clear();
    }
    _editController?.removeListener(_onEditsChanged);
    _editController?.dispose();
    _ocrController?.removeListener(_onOcrChanged);
    _ocrController?.dispose();
    _searcher?.dispose();
    final local = _localFile;
    if (local != null) {
      unawaited(_releaseLocal(local).catchError((Object _) {}));
    }
    _toolbarScroll.dispose();
    _search.dispose();
    _searchFocus.dispose();
    _inlineTextCtrl.dispose();
    _inlineTextFocus.dispose();
    _rightSidebarFocus.dispose();
    _viewportTick.dispose();
    _displayPage.dispose();
    _displayZoom.dispose();
    _selectedText.dispose();
    super.dispose();
  }

  Future<void> _releaseLocal(LocalPdfFile local) async {
    for (var attempt = 0; attempt < 10; attempt++) {
      try {
        await local.dispose();
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      } catch (_) {
        return;
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _commitInlineTextBox(notify: false);
      _editController?.saveInBackground();
      if (_restored && !_trashedInSession) {
        _saveTimer?.cancel();
        unawaited(_persist().catchError((Object _) {}));
      }
      unawaited(_noteEmbed.saveNow());
    }
  }

  Future<void> _load() async {
    LocalPdfFile? pendingLocal;
    try {
      final repo = widget.library.repo;
      final store = PdfReadingStore(repo);
      final entryId = await store.entryIdFor(_path);
      await pdfrxFlutterInitialize();
      final bookPath = libraryParent(_path);
      var starred = false;
      try {
        final siblings = await repo.entriesIn(bookPath);
        starred =
            siblings.where((e) => e.relativePath == _path).firstOrNull?.starred ??
            false;
      } catch (_) {}
      String bookId = '';
      if (bookPath.isNotEmpty) {
        try {
          bookId = repo.tree.id(bookPath);
        } catch (_) {
          bookId = '';
        }
      }
      final state =
          await store.read(entryId) ??
          PdfReadingState(
            entryId: entryId,
            file: _path,
            bookPath: bookPath,
            bookId: bookId,
          );
      final local = await localPdfFromVault(repo.fs, _path);
      pendingLocal = local;
      final digest = await sha256FileBackground(local.file.path);
      final editStore = PdfEditStore(repo);
      final editLoaded = await editStore.read(entryId);
      final savedDigest = editLoaded.doc.sourceSha256;
      final sourceChanged = savedDigest != null && savedDigest != digest;
      final editCtrl = PdfEditController(
        store: editStore,
        entryId: entryId,
        initial: sourceChanged ? null : editLoaded.doc,
        protectedFuture: editLoaded.protectedFuture || sourceChanged,
        sourceSha256: digest,
      )..addListener(_onEditsChanged);

      final ocrCtrl = PdfOcrController(repo: repo, pdfPath: _path)
        ..addListener(_onOcrChanged);

      if (!mounted) {
        editCtrl.dispose();
        ocrCtrl.dispose();
        await local.dispose();
        return;
      }

      final savedLeftW = state.extra['leftSidebarWidth'];
      final savedRightW = state.extra['rightSidebarWidth'];
      final savedNote = state.extra['linkedNotePath'];

      pendingLocal = null;
      setState(() {
        _starred = starred;
        _editSourceChanged = sourceChanged;
        _sourceSha256 = digest;
        _entryId = entryId;
        _localFile = local;
        _editController = editCtrl;
        _ocrController = ocrCtrl;
        _state = state.copyWith(
          file: _path,
          bookPath: bookPath,
          bookId: bookId,
        );
        if (savedLeftW is num) {
          _leftWidth = savedLeftW.toDouble().clamp(210.0, 460.0);
        }
        if (savedRightW is num) {
          _rightWidth = savedRightW.toDouble().clamp(280.0, 680.0);
        }
        if (savedNote is String && savedNote.trim().isNotEmpty) {
          _linkedNotePath = savedNote.trim();
        }
        _page = widget.openAtPage != null && widget.openAtPage! > 0
            ? widget.openAtPage!
            : state.page;
        _jump = PdfJumpCoordinator(
          explicitPage: widget.openAtPage,
          savedPage: state.page,
        );
        _displayPage.value = _page;
        final savedView = PdfReaderLocation.fromJson(state.extra['readerView']);
        if (savedView != null) {
          _zoomMode = savedView.zoomMode ?? PdfZoomMode.fitWidth;
          if (savedView.zoomMode == PdfZoomMode.free &&
              savedView.absoluteZoom != null) {
            _displayZoom.value = pdfZoomToPercent(savedView.absoluteZoom!);
          } else if (savedView.zoomMode == PdfZoomMode.actualSize) {
            _displayZoom.value = 100;
          }
        }
      });
      _bindSession();
    } catch (error) {
      if (mounted) setState(() => _error = "Unable to open this PDF: $error");
    } finally {
      await pendingLocal?.dispose();
    }
  }

  void _bindSession() {
    final host = widget.host;
    if (host == null) return;
    final session = host.session;
    session.title = _title;
    session.activeEditingPath = _path;
    session.hasUnsavedChanges = () => _editController?.dirty == true;
    session.reloadFromDiskIfClean = null;
    session.noteImages = null;
    session.selection = () async {
      final sel = _selectedText.value.trim();
      return sel.isEmpty ? null : sel;
    };
    session.markdown = _buildAiContextMarkdown;
    session.insertMarkdown = (markdown) async {
      await _sendMarkdownToRightNote(markdown);
    };
  }

  Future<String?> _buildAiContextMarkdown() async {
    final buf = StringBuffer();
    buf.writeln('# $_title (第 $_page / ${math.max(1, _totalPages)} 页)');
    buf.writeln();
    var pageContent = '';
    final doc = _document;
    if (doc != null && _page >= 1 && _page <= doc.pages.length) {
      try {
        final native = await doc.pages[_page - 1].loadText();
        pageContent = native?.fullText.trim() ?? '';
      } catch (_) {}
    }
    if (pageContent.isEmpty) {
      pageContent = _ocrController?.pageFormattedMarkdown(_page).trim() ?? '';
    }
    if (pageContent.isNotEmpty) {
      buf.writeln(pageContent);
    }
    final editDoc = _editController?.doc;
    if (editDoc != null) {
      final pageMarkups = editDoc.markupsOn(_page);
      final pageBoxes = editDoc.textBoxesOn(_page);
      if (pageMarkups.isNotEmpty || pageBoxes.isNotEmpty) {
        buf.writeln();
        buf.writeln('## 当前页批注与答案');
        for (final m in pageMarkups) {
          if (m.quote.trim().isNotEmpty) {
            buf.writeln('- 摘录：${m.quote.trim()}');
          }
          if (m.comment.trim().isNotEmpty) {
            buf.writeln('  - 批注：${m.comment.trim()}');
          }
        }
        for (final tb in pageBoxes) {
          if (tb.text.trim().isNotEmpty) {
            buf.writeln('- 答案/文本框：${tb.text.trim()}');
          }
        }
      }
    }
    final out = buf.toString().trim();
    return out.isEmpty ? null : out;
  }

  void _openAiAssistant({String? selectedQuote}) {
    final host = widget.host;
    if (host == null) return;
    _bindSession();
    if (selectedQuote != null && selectedQuote.trim().isNotEmpty) {
      host.scanDraft = ScanAiDraft(
        text: selectedQuote.trim(),
        noteTitle: _title,
        description:
            'PDF selection (P.$_page): only your selected text is sent after you confirm in the AI panel.',
      );
    }
    host.session.pinNote = true;
    host.openAi();
  }

  void _jumpToEdge(String edge) {
    if (_totalPages < 1) return;
    final target = edge == 'top' ? 1 : _totalPages;
    unawaited(jumpToPage(target));
  }

  Future<void> _toggleStar() async {
    final repo = widget.library.repo;
    try {
      final siblings = await repo.entriesIn(libraryParent(_path));
      final entry =
          siblings.where((e) => e.relativePath == _path).firstOrNull ??
          EntryInfo(
            notebook: libraryParent(_path),
            relativePath: _path,
            fileName: libraryName(_path),
            kind: EntryKind.pdf,
            title: _title,
            modified: DateTime.now(),
            created: DateTime.now(),
            starred: _starred,
          );
      await repo.toggleStar(entry);
      if (!mounted) return;
      setState(() => _starred = !_starred);
      unawaited(widget.library.refresh());
    } catch (error) {
      _toast('$error');
    }
  }

  Future<void> _movePdf() async {
    await _saveEditsNow(silent: true);
    if (!mounted) return;
    final currentBook = libraryParent(_path);
    final target = await pickBook(
      context,
      repo: widget.library.repo,
      initial: currentBook,
    );
    if (target == null || target == currentBook || !mounted) return;
    try {
      final store = PdfReadingStore(widget.library.repo);
      final moved = await widget.library.repo.moveEntry(_path, target);
      if (_entryId.isNotEmpty && moved != _path) {
        try {
          await store.relocate(_entryId, moved, target);
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        _path = moved;
        _state = _state?.copyWith(file: moved, bookPath: target);
      });
      _bindSession();
      await widget.library.refresh();
      if (!mounted) return;
      final zh = Localizations.localeOf(context).languageCode == 'zh';
      final destLabel = target.isEmpty
          ? (zh ? '书本（根目录）' : 'Books (Root)')
          : target.replaceAll('/', ' › ');
      _toast(zh ? '已移动到「$destLabel」' : 'Moved to "$destLabel"');
    } catch (error) {
      _toast('$error');
    }
  }

  Future<void> _renamePdf() async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final initialTitle = _title
        .replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '')
        .trim();
    final ctrl = TextEditingController(text: initialTitle);
    ctrl.selection = TextSelection(
      baseOffset: 0,
      extentOffset: initialTitle.length,
    );
    final next = await _showPdfInputDialog<String>(
      builder: (dialogCtx) => AlertDialog(
        title: Text(zh ? '重命名 PDF' : 'Rename PDF'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            labelText: zh ? '标题' : 'Title',
          ),
          onSubmitted: (v) => Navigator.pop(dialogCtx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogCtx, ctrl.text),
            child: const UiText(AppText.save),
          ),
        ],
      ),
    );
    ctrl.dispose();
    final trimmed = next?.trim() ?? '';
    if (trimmed.isEmpty || trimmed == initialTitle || !mounted) return;
    try {
      await _saveEditsNow(silent: true);
      final siblings = await widget.library.repo.entriesIn(
        libraryParent(_path),
      );
      final current =
          siblings.where((e) => e.relativePath == _path).firstOrNull ??
          EntryInfo(
            notebook: libraryParent(_path),
            relativePath: _path,
            fileName: libraryName(_path),
            kind: EntryKind.pdf,
            title: _title,
            modified: DateTime.now(),
            created: DateTime.now(),
            starred: _starred,
          );
      final updated = await widget.library.renameEntry(current, trimmed);
      if (!mounted) return;
      setState(() {
        _path = updated.relativePath;
        _title = updated.title;
        _state = _state?.copyWith(file: updated.relativePath);
      });
      _bindSession();
    } catch (error) {
      _toast('$error');
    }
  }

  Future<void> _trashPdf() async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const UiText(AppText.confirm),
        content: Text(
          zh
              ? '将「$_title」移至回收站？\n\n阅读进度、书签与批注会随文件一同归档，可随时在设置 → 回收站恢复。'
              : 'Move "$_title" to Trash?\n\nReading progress, bookmarks and annotations will be archived with it.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const UiText(AppText.moveToTrash),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      _trashedInSession = true;
      if (_entryId.isNotEmpty) {
        try {
          await PdfReadingStore(widget.library.repo).archive(_entryId);
        } catch (_) {}
      }
      await widget.library.repo.trashEntry(_path);
      await widget.library.refresh();
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      _trashedInSession = false;
      _toast('$error');
    }
  }

  Future<void> _createNoteFromOcr(
    String markdown, {
    required bool allPages,
  }) async {
    final clean = markdown.trim();
    if (clean.isEmpty) return;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    try {
      final parent = libraryParent(_path);
      final stem = _title
          .replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '')
          .trim();
      final noteTitle = allPages
          ? '${stem.isEmpty ? 'PDF' : stem} · OCR全文'
          : '${stem.isEmpty ? 'PDF' : stem} · 第$_page页OCR';
      final created = await widget.library.createNote(
        title: noteTitle,
        parent: parent,
      );
      final snap = await widget.library.repo.readNote(created.relativePath);
      final parsed = parseMarkdown(clean);
      final html = parsed.blocks.isEmpty
          ? blocksToHtml([
              ParagraphBlock(inlines: [TextRun(clean)]),
            ])
          : blocksToHtml(parsed.blocks);
      await widget.library.repo.saveNote(
        relativePath: created.relativePath,
        expectedHash: snap.hash,
        title: noteTitle,
        html: html,
        starred: false,
        force: true,
      );
      await widget.library.refresh();
      if (!mounted) return;
      if (widget.host != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              zh
                  ? '已按排版格式生成笔记「$noteTitle」'
                  : 'Saved formatted note "$noteTitle"',
            ),
            action: SnackBarAction(
              label: zh ? '打开笔记' : 'Open Note',
              onPressed: () {
                if (!mounted) return;
                Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => NoteEditorPage(
                      library: widget.library,
                      host: widget.host!,
                      relativePath: created.relativePath,
                    ),
                  ),
                );
              },
            ),
          ),
        );
      } else {
        _toast(
          zh
              ? '已按排版格式生成笔记「$noteTitle」'
              : 'Saved formatted note "$noteTitle"',
        );
      }
    } catch (error) {
      _toast('$error');
    }
  }

  void _onEditsChanged() {
    if (!mounted) return;
    final error = _editController?.saveError;
    if (error != null &&
        error.toString() != _lastReportedEditSaveError?.toString()) {
      _lastReportedEditSaveError = error;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _toast('$error');
      });
    } else if (error == null) {
      _lastReportedEditSaveError = null;
    }
    if (_controller.isReady) _controller.invalidate();
    setState(() {});
  }

  void _onOcrChanged() {
    if (!mounted) return;
    if (_searchOpen && _search.text.trim().isNotEmpty) {
      _refreshOcrSearch(_search.text.trim(), keepIndex: true);
    }
    if (_controller.isReady) _controller.invalidate();
    setState(() {});
  }

  Future<void> _persist() async {
    final state = _state;
    if (state == null || _entryId.isEmpty) return;
    try {
      _captureLocation();
      final current = _state ?? state;
      final nextExtra = <String, dynamic>{
        ...current.extra,
        'leftSidebarWidth': _leftWidth.round(),
        'rightSidebarWidth': _rightWidth.round(),
        if (_linkedNotePath != null && _linkedNotePath!.isNotEmpty)
          'linkedNotePath': _linkedNotePath,
      };
      final next = current.copyWith(
        page: _page,
        totalPages: _totalPages > 0 ? _totalPages : state.totalPages,
        extra: nextExtra,
      );
      _state = next;
      final previous = _saveQueue;
      _saveQueue = () async {
        try {
          await previous;
        } catch (_) {}
        await PdfReadingStore(widget.library.repo).save(next);
      }();
      await _saveQueue;
    } catch (_) {}
  }

  void _scheduleSave() {
    if (!_restored) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(_persist());
    });
  }

  void _paintPageOverlays(ui.Canvas canvas, Rect pageRect, PdfPage page) {
    final editCtrl = _editController;
    if (editCtrl != null) {
      PdfInkStroke? liveStroke;
      if ((_tool == PdfEditorTool.ink ||
              _tool == PdfEditorTool.inkHighlighter) &&
          _gesturePage == page.pageNumber &&
          _activeStrokePoints.isNotEmpty) {
        liveStroke = PdfInkStroke(
          id: 'live',
          page: page.pageNumber,
          points: _activeStrokePoints,
          colorArgb: _tool == PdfEditorTool.inkHighlighter
              ? annotationHighlightFill(_markupColor).toARGB32()
              : _inkColorArgb,
          strokeWidth: _inkWidth,
          isHighlighter: _tool == PdfEditorTool.inkHighlighter,
          created: DateTime.now(),
        );
      }
      paintPdfEditLayerOnPage(
        canvas: canvas,
        pageRect: pageRect,
        pageNumber: page.pageNumber,
        editDoc: editCtrl.doc,
        activeStroke: liveStroke,
        ocrSelection: _ocrSelection,
        ocrSearchMatches: _ocrSearchMatches,
        activeOcrSearchIndex: _activeOcrSearchIndex,
        selectedItemId: _selectedEditItemId,
        hiddenTextBoxId: _inlineEditingBoxId,
        textBoxDragRect: _textBoxDragRect,
        showOriginalEditFrames: _tool == PdfEditorTool.editOriginal,
      );
    }

    // Preview box while dragging a highlight/line markup or OCR selection.
    if (_gesturePage == page.pageNumber &&
        _gestureStartNorm != null &&
        _gestureCurrentNorm != null &&
        (_isMarkupDragTool || _tool == PdfEditorTool.editOriginal)) {
      final normRect = Rect.fromPoints(
        _gestureStartNorm!,
        _gestureCurrentNorm!,
      );
      final canvasRect = Rect.fromLTRB(
        pageRect.left + normRect.left * pageRect.width,
        pageRect.top + normRect.top * pageRect.height,
        pageRect.left + normRect.right * pageRect.width,
        pageRect.top + normRect.bottom * pageRect.height,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(canvasRect, const Radius.circular(3)),
        Paint()
          ..color = _tool == PdfEditorTool.editOriginal
              ? const Color(0x222563EB)
              : annotationHighlightFill(_markupColor).withValues(alpha: 0.35),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(canvasRect, const Radius.circular(3)),
        Paint()
          ..color = _tool == PdfEditorTool.editOriginal
              ? const Color(0xAA2563EB)
              : annotationHighlightBorder(_markupColor)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
    }

    paintEphemeralHighlightOnPage(
      canvas: canvas,
      pageRect: pageRect,
      page: page,
      highlight: _ephemeralHighlight,
      pulse: _pulseController?.value ?? 0.0,
    );
  }

  bool get _isMarkupDragTool =>
      _tool == PdfEditorTool.highlight ||
      _tool == PdfEditorTool.underline ||
      _tool == PdfEditorTool.squiggly ||
      _tool == PdfEditorTool.strikeout;

  bool get _isInteractiveEditTool => _tool != PdfEditorTool.read;

  void _clearEphemeralHighlight() {
    _ephemeralToken++;
    final hadAny = _ephemeralHighlight != null || _ephemeralLocating;
    _ephemeralHighlight = null;
    _ephemeralLocating = false;
    _pulseController?.stop();
    _pulseController?.value = 0.0;
    if (hadAny && mounted) {
      if (_controller.isReady) _controller.invalidate();
      setState(() {});
    }
  }

  Future<void> _resolveEphemeralHighlight({
    required int targetPage,
    required String quote,
    String? fallback,
  }) async {
    final trimmed = quote.trim();
    if (trimmed.isEmpty || !mounted) return;
    final doc = _document;
    if (doc == null || targetPage < 1 || targetPage > doc.pages.length) return;

    final token = ++_ephemeralToken;
    final pdfPage = doc.pages[targetPage - 1];
    EphemeralPageHighlight? matched;

    try {
      if (!pdfPage.isLoaded) await pdfPage.ensureLoaded();
      if (!mounted || token != _ephemeralToken) return;

      final pageText = await pdfPage.loadStructuredText();
      if (!mounted || token != _ephemeralToken) return;

      if (pageText.fullText.trim().isNotEmpty) {
        matched = matchPdfPageTextHighlight(
          pageText: pageText,
          primaryQuote: trimmed,
          fallbackText: fallback,
        );
      } else {
        final ocr = LocalPdfOcrEngine(widget.library.repo);
        try {
          var boxes = await ocr.loadCachedPageBoxes(
            _path,
            targetPage,
          );
          if (boxes.isEmpty && mounted && token == _ephemeralToken) {
            setState(() => _ephemeralLocating = true);
            boxes = await ocr.loadOrRecognizePageBoxes(
              pdfPath: _path,
              page: targetPage,
              document: doc,
            );
          }
          if (!mounted || token != _ephemeralToken) return;
          if (boxes.isNotEmpty) {
            matched = matchScannedOcrBoxesHighlight(
              pageNumber: targetPage,
              boxes: boxes,
              primaryQuote: trimmed,
              fallbackText: fallback,
            );
          }
        } finally {
          await ocr.dispose();
        }
      }
    } catch (_) {}

    if (!mounted || token != _ephemeralToken) return;
    setState(() {
      _ephemeralLocating = false;
      _ephemeralHighlight = (matched != null && matched.isNotEmpty)
          ? matched
          : null;
    });

    if (matched != null && matched.isNotEmpty) {
      if (_controller.isReady) {
        _controller.invalidate();
        await _scrollHighlightIntoView(matched, pdfPage, token);
      }
      if (mounted &&
          token == _ephemeralToken &&
          !MediaQuery.disableAnimationsOf(context)) {
        unawaited(_pulseController?.reverse(from: 1.0));
      }
    }
  }

  Future<void> _scrollHighlightIntoView(
    EphemeralPageHighlight matched,
    PdfPage pdfPage,
    int token,
  ) async {
    if (!mounted ||
        token != _ephemeralToken ||
        !_controller.isReady ||
        _page != matched.pageNumber) {
      return;
    }
    final bounds = matched.boundsOnPage(pdfPage);
    if (bounds == null || bounds.isEmpty) return;
    try {
      final rectInDoc = _controller.calcRectForRectInsidePage(
        pageNumber: matched.pageNumber,
        rect: bounds,
      );
      await _controller.ensureVisible(rectInDoc, margin: 48);
    } catch (_) {}
  }

  void _onViewerReady(PdfDocument document, PdfViewerController controller) {
    if (!mounted) return;
    final changed = !identical(_document, document);
    _document = document;
    _totalPages = document.pages.length;
    if (_searcher == null || changed) {
      _searcher?.dispose();
      final searcher = PdfTextSearcher(controller)
        ..addListener(_onSearchChanged);
      _searcher = searcher;
      _paintCallbacks
        ..clear()
        ..add(_paintPageOverlays)
        ..add(searcher.pageTextMatchPaintCallback);
    }
    unawaited(_restoreAfterPageSizesLoaded());
    unawaited(_loadContents(document));
    final ocr = _ocrController;
    if (ocr != null) {
      unawaited(
        ocr.attachDocument(document).then((_) => ocr.onPageVisible(_page)),
      );
    }
    if (mounted) {
      _displayPage.value = _page;
      if (_controller.isReady) {
        _displayZoom.value = pdfZoomToPercent(_controller.currentZoom);
      }
    }
    _scheduleSave();
  }

  void _onViewportChanged() {
    if (!mounted || !_controller.isReady) return;
    if (_inlineTextPage != null) {
      _viewportTick.value++;
    }
    if (!_restored) return;
    final zoom = _controller.currentZoom;
    final percent = pdfZoomToPercent(zoom);
    if (!_applyingProgrammaticZoom && _zoomMode != PdfZoomMode.free) {
      final expected = _expectedZoomForMode(_zoomMode);
      if (expected != null && (zoom - expected).abs() / expected > 0.025) {
        _zoomMode = PdfZoomMode.free;
      }
    }
    if (_displayZoom.value != percent && !_zoomUpdatePending) {
      _zoomUpdatePending = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _zoomUpdatePending = false;
        if (mounted && _controller.isReady) {
          _displayZoom.value = pdfZoomToPercent(_controller.currentZoom);
        }
      });
    }
    _scheduleSave();
  }

  double? _expectedZoomForMode(PdfZoomMode mode) {
    if (!_controller.isReady) return null;
    switch (mode) {
      case PdfZoomMode.fitWidth:
        return _fitWidthZoom;
      case PdfZoomMode.fitPage:
        final layouts = _controller.layout.pageLayouts;
        if (_page < 1 || _page > layouts.length) return null;
        return documentFitPageZoom(_controller.viewSize, layouts[_page - 1]);
      case PdfZoomMode.actualSize:
        return kPdfActualSizeZoom;
      case PdfZoomMode.free:
        return null;
    }
  }

  void _captureLocation() {
    final state = _state;
    if (state == null ||
        !_restored ||
        !_controller.isReady ||
        _totalPages < 1) {
      return;
    }
    final existing = state.extra['readerView'];
    if (existing is Map && existing['schema'] != 1) return;
    final layouts = _controller.layout.pageLayouts;
    if (layouts.isEmpty) return;
    final maxPage = math.min(_totalPages, layouts.length);
    final page = _page.clamp(1, maxPage).toInt();
    final location = PdfReaderLocation.capture(
      page: page,
      pageRect: layouts[page - 1],
      viewport: _controller.visibleRect,
      zoom: _controller.currentZoom,
      fitWidth: documentFitWidthZoom(
        _controller.viewSize,
        _controller.documentSize,
      ),
      zoomMode: _zoomMode,
    );
    _state = state.copyWith(
      extra: {...state.extra, 'readerView': location.toJson()},
    );
  }

  Future<void> _restoreLocation() async {
    try {
      await _jump.restore(
        totalPages: _totalPages,
        goTo: _goToPageNow,
        restoreSaved: () async {
          final location = PdfReaderLocation.fromJson(
            _state?.extra['readerView'],
          );
          if (location != null && location.page <= _totalPages) {
            final restoredMode = location.zoomMode ?? PdfZoomMode.fitWidth;
            final target = location.restore(
              _controller.layout.pageLayouts[location.page - 1],
              documentFitWidthZoom(
                _controller.viewSize,
                _controller.documentSize,
              ),
              viewSize: _controller.viewSize,
            );
            _zoomMode = restoredMode;
            _applyingProgrammaticZoom = true;
            try {
              final next = stabilizeFreeZoomMatrix(
                readingMatrix(
                  zoom: target.zoom,
                  viewSize: _controller.viewSize,
                  centerX:
                      target.offset.dx + _controller.viewSize.width / (2 * target.zoom),
                  centerY:
                      target.offset.dy + _controller.viewSize.height / (2 * target.zoom),
                ),
                _controller.viewSize,
                _controller.layout,
              );
              await _controller.goTo(next, duration: Duration.zero);
            } finally {
              _applyingProgrammaticZoom = false;
            }
          } else if (_page > 1) {
            await _controller.goToPage(
              pageNumber: _page,
              duration: Duration.zero,
            );
          }
        },
      );
    } catch (error) {
      if (mounted) {
        _toast('Unable to restore the saved reading position: $error');
      }
      return;
    }
    if (mounted) {
      _restored = true;
      _page = _jump.currentPage;
      _displayPage.value = _page;
      if (_controller.isReady) {
        _displayZoom.value = pdfZoomToPercent(_controller.currentZoom);
      }
      _onViewportChanged();
      _applyHighlight();
      unawaited(_ocrController?.onPageVisible(_page));
      final quote = widget.highlight?.trim() ?? '';
      if (quote.isNotEmpty) {
        unawaited(
          _resolveEphemeralHighlight(
            targetPage: _page,
            quote: quote,
            fallback: widget.fallbackHighlight,
          ),
        );
      }
    }
  }

  Future<void> _restoreAfterPageSizesLoaded() async {
    if (!mounted ||
        _restored ||
        _restoringLocation ||
        _restoreAttempts >= 2 ||
        _state == null ||
        !_controller.isReady ||
        _document == null) {
      return;
    }
    final target = _jump.initialTarget(_totalPages);
    final index = target - 1;
    if (index < 0 || index >= _document!.pages.length) return;
    final page = _document!.pages[index];
    if (!page.isLoaded) {
      try {
        await page.ensureLoaded();
      } catch (_) {
        return;
      }
    }
    if (!mounted || !_controller.isReady || _restored) return;
    _restoreAttempts++;
    _restoringLocation = true;
    try {
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
      await Future<void>.delayed(Duration.zero);
      if (!mounted || !_controller.isReady || _restored) return;
      _page = _jump.initialTarget(_totalPages);
      _displayPage.value = _page;
      await _restoreLocation();
    } finally {
      _restoringLocation = false;
    }
  }

  Future<void> _loadContents(PdfDocument document) async {
    try {
      final entries = embeddedReaderOutline(
        await document.loadOutline(),
        document.pages.length,
      );
      if (!mounted) return;
      final stored = _state?.extra['generatedContents'];
      setState(() {
        _embeddedContents = entries.isNotEmpty;
        _outline = entries.isNotEmpty
            ? entries
            : [
                for (final value in stored is List ? stored : const [])
                  ?ReaderOutlineEntry.fromJson(value, _totalPages),
              ];
      });
    } catch (error) {
      _toast('Unable to read the embedded contents: $error');
    }
  }

  void _onPageChanged(int? pageNumber) {
    if (pageNumber == null || pageNumber == _page) return;
    if (!_jump.acceptViewerPage(pageNumber)) return;
    if (_ephemeralHighlight != null &&
        pageNumber != _ephemeralHighlight!.pageNumber) {
      _clearEphemeralHighlight();
    }
    _page = pageNumber;
    if (mounted) {
      _displayPage.value = _page;
      if (_controller.isReady) {
        _displayZoom.value = pdfZoomToPercent(_controller.currentZoom);
      }
    }
    _scheduleSave();
    unawaited(_ocrController?.onPageVisible(_page));
  }

  void _onSearchChanged() {
    _applyHighlight();
    if (mounted) setState(() {});
  }

  void _applyHighlight() {
    final searcher = _searcher;
    if (!_highlightPending || searcher == null || !_restored) return;
    final pages = [for (final match in searcher.matches) match.pageNumber];
    final index = _jump.highlightMatchIndex(
      pages,
      searchComplete: !searcher.isSearching,
    );
    if (index != null) {
      _highlightPending = false;
      unawaited(searcher.goToMatchOfIndex(index));
    } else if (!searcher.isSearching) {
      _highlightPending = false;
    }
  }

  void _refreshOcrSearch(String query, {bool keepIndex = false}) {
    final ocr = _ocrController;
    if (ocr == null || query.trim().isEmpty) {
      _ocrSearchMatches = const [];
      _activeOcrSearchIndex = null;
      if (_controller.isReady) _controller.invalidate();
      return;
    }
    final found = ocr.search(query);
    _ocrSearchMatches = found;
    if (found.isEmpty) {
      _activeOcrSearchIndex = null;
    } else if (!keepIndex ||
        _activeOcrSearchIndex == null ||
        _activeOcrSearchIndex! >= found.length) {
      _activeOcrSearchIndex = 0;
    }
    if (_controller.isReady) _controller.invalidate();
  }

  Future<void> _jumpToOcrSearchIndex(int index) async {
    if (_ocrSearchMatches.isEmpty) return;
    final safe = index % _ocrSearchMatches.length;
    setState(() => _activeOcrSearchIndex = safe);
    final match = _ocrSearchMatches[safe];
    await jumpToPage(match.pageNumber);
    if (_controller.isReady) _controller.invalidate();
  }

  void _toggleSearch() {
    _clearEphemeralHighlight();
    setState(() => _searchOpen = !_searchOpen);
    if (_searchOpen) {
      _searchFocus.requestFocus();
    } else {
      _search.clear();
      _searcher?.resetTextSearch();
      _ocrSearchMatches = const [];
      _activeOcrSearchIndex = null;
      if (_controller.isReady) _controller.invalidate();
    }
  }

  void _nextMatch() {
    final searcher = _searcher;
    final hasNative = searcher != null && searcher.matches.isNotEmpty;
    if (hasNative) {
      _stopAutoNavigation();
      final index =
          ((searcher.currentIndex ?? -1) + 1) % searcher.matches.length;
      unawaited(searcher.goToMatchOfIndex(index));
      return;
    }
    if (_ocrSearchMatches.isNotEmpty) {
      final next =
          ((_activeOcrSearchIndex ?? -1) + 1) % _ocrSearchMatches.length;
      unawaited(_jumpToOcrSearchIndex(next));
    }
  }

  void _previousMatch() {
    final searcher = _searcher;
    final hasNative = searcher != null && searcher.matches.isNotEmpty;
    if (hasNative) {
      _stopAutoNavigation();
      final index = (searcher.currentIndex ?? 0) - 1;
      unawaited(
        searcher.goToMatchOfIndex(
          index < 0 ? searcher.matches.length - 1 : index,
        ),
      );
      return;
    }
    if (_ocrSearchMatches.isNotEmpty) {
      final prev = (_activeOcrSearchIndex ?? 0) - 1;
      unawaited(
        _jumpToOcrSearchIndex(prev < 0 ? _ocrSearchMatches.length - 1 : prev),
      );
    }
  }

  void _stopAutoNavigation() {
    _highlightPending = false;
    _jump.userNavigated();
  }

  Future<void> _jumpToPage() async {
    if (_totalPages < 1) return;
    final input = TextEditingController(text: '$_page');
    final target = await _showPdfInputDialog<int>(
      builder: (dialogContext) => AlertDialog(
        title: Text(
          Localizations.localeOf(dialogContext).languageCode == 'zh'
              ? '跳转页码（共 $_totalPages 页）'
              : 'Go to Page ($_totalPages ${_totalPages == 1 ? 'page' : 'pages'})',
        ),
        content: TextField(
          controller: input,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            hintText: uiLabel(dialogContext, "Page number"),
          ),
          onSubmitted: (value) =>
              Navigator.pop(dialogContext, int.tryParse(value)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, int.tryParse(input.text)),
            child: const UiText("Go"),
          ),
        ],
      ),
    );
    input.dispose();
    final page = target?.clamp(1, _totalPages);
    if (page == null || !mounted) return;
    await jumpToPage(page);
  }

  Future<void> _copyPageText() async {
    final document = _document;
    if (document == null) return;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    try {
      final text = await document.pages[_page - 1].loadText();
      var content = text?.fullText.trim() ?? '';
      if (content.isEmpty) {
        content = _ocrController?.pageFormattedMarkdown(_page).trim() ?? '';
      }
      if (content.isEmpty) {
        unawaited(_ocrController?.recognizePageNow(_page));
        if (!mounted) return;
        _toast(
          zh
              ? '本页为扫描页，已启动后台本地 OCR 识别，完成后即可复制。'
              : 'Scanned page detected; local OCR started in background.',
        );
        return;
      }
      await Clipboard.setData(ClipboardData(text: content));
      if (!mounted) return;
      _toast(zh ? '已复制第 $_page 页文字' : 'Copied text from page $_page');
    } catch (error) {
      _toast("Copy failed: $error");
    }
  }

  Future<void> _toggleBookmark() async {
    final state = _state;
    if (state == null) return;
    final existing = state.bookmarks
        .where((item) => item.page == _page)
        .toList();
    if (existing.isNotEmpty) {
      _updateState(
        state.copyWith(
          bookmarks: state.bookmarks
              .where((item) => item.page != _page)
              .toList(),
        ),
      );
      _toast("Removed bookmark from page $_page");
      return;
    }
    final label = await _askText(
      "Bookmark This Page",
      hint: "Bookmark name (optional)",
    );
    if (label == null || !mounted) return;
    _updateState(
      state.copyWith(
        bookmarks: [
          ...state.bookmarks,
          PdfBookmark(
            id: newId(),
            page: _page,
            label: label.trim().isEmpty ? "Page $_page" : label.trim(),
            created: DateTime.now(),
          ),
        ],
      ),
    );
    _toast("Bookmark added", localize: true);
  }

  void _removeBookmark(PdfBookmark bookmark) {
    final state = _state;
    if (state == null) return;
    _updateState(
      state.copyWith(
        bookmarks: state.bookmarks.where((b) => b.id != bookmark.id).toList(),
      ),
    );
  }

  void _removeMark(PdfMark mark) {
    final state = _state;
    if (state == null) return;
    _updateState(
      state.copyWith(marks: state.marks.where((m) => m.id != mark.id).toList()),
    );
  }

  void _updateState(PdfReadingState next) {
    setState(() => _state = next);
    unawaited(_persist());
  }

  Future<String?> _askText(String title, {String? hint}) async {
    final input = TextEditingController();
    final result = await _showPdfInputDialog<String>(
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: input,
          autofocus: true,
          minLines: 1,
          maxLines: 4,
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, input.text),
            child: const UiText(AppText.save),
          ),
        ],
      ),
    );
    input.dispose();
    return result;
  }

  void _toast(String message, {bool localize = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: localize ? UiText(message) : Text(message)),
    );
  }

  void _onPdfTextSelectionChanged(PdfTextSelection selection) {
    final seq = ++_selectionSeq;
    if (!selection.hasSelectedText) {
      _selectedContext = '';
      _nativeSelectedRects = const [];
      if (_ocrSelection == null && _selectedText.value.isNotEmpty) {
        _selectedText.value = '';
      }
      return;
    }
    unawaited(() async {
      try {
        final text = (await selection.getSelectedText()).trim();
        if (!mounted || seq != _selectionSeq) return;
        var ctx = '';
        final pageRectGroups = <({int page, List<PdfNormRect> rects})>[];
        if (text.isNotEmpty) {
          try {
            final ranges = await selection.getSelectedTextRanges();
            if (ranges.isNotEmpty) {
              final first = ranges.first;
              final last = ranges.last;
              final full = first.pageText.fullText;
              final selStart = first.start.clamp(0, full.length);
              final selEnd =
                  (last.pageNumber == first.pageNumber ? last.end : first.end)
                      .clamp(selStart, full.length);
              final beforeStart = (selStart - 240).clamp(0, selStart);
              final afterEnd = (selEnd + 240).clamp(selEnd, full.length);
              final before = full.substring(beforeStart, selStart);
              final core = full.substring(selStart, selEnd).trim();
              final after = full.substring(selEnd, afterEnd);
              if (core.isNotEmpty &&
                  (before.trim().isNotEmpty || after.trim().isNotEmpty)) {
                ctx = '$before<<<$core>>>$after'.trim();
              }

              final doc = _document;
              for (final range in ranges) {
                if (doc == null ||
                    range.pageNumber < 1 ||
                    range.pageNumber > doc.pages.length) {
                  continue;
                }
                final page = doc.pages[range.pageNumber - 1];
                final rawRects = <PdfRect>[];
                for (final frag in range.enumerateFragmentBoundingRects()) {
                  if (frag.bounds.isNotEmpty) rawRects.add(frag.bounds);
                }
                final merged = mergeSameLinePdfRects(rawRects);
                final normRects = <PdfNormRect>[
                  for (final r in merged)
                    PdfNormRect(
                      left: (r.left / page.width).clamp(0.0, 1.0),
                      top: ((page.height - r.top) / page.height).clamp(
                        0.0,
                        1.0,
                      ),
                      right: (r.right / page.width).clamp(0.0, 1.0),
                      bottom: ((page.height - r.bottom) / page.height).clamp(
                        0.0,
                        1.0,
                      ),
                    ),
                ].where((r) => r.isValid).toList();
                if (normRects.isNotEmpty) {
                  pageRectGroups.add((
                    page: range.pageNumber,
                    rects: normRects,
                  ));
                }
              }
            }
          } catch (_) {}
        }
        if (!mounted || seq != _selectionSeq) return;
        _ocrSelection = null;
        _selectedContext = ctx;
        _nativeSelectedRects = pageRectGroups;
        if (_selectedText.value != text) _selectedText.value = text;
      } catch (_) {
        if (!mounted || seq != _selectionSeq) return;
        _selectedContext = '';
        _nativeSelectedRects = const [];
        if (_ocrSelection == null && _selectedText.value.isNotEmpty) {
          _selectedText.value = '';
        }
      }
    }());
  }

  void _clearSelections() {
    _ocrSelection = null;
    _nativeSelectedRects = const [];
    _selectedContext = '';
    _selectedText.value = '';
    if (_controller.isReady) _controller.invalidate();
    if (mounted) setState(() {});
  }

  /// Applies a highlight or line markup to the current native or OCR selection.
  void _applyMarkupToCurrentSelection(PdfMarkupKind kind, {String? comment}) {
    final edit = _editController;
    if (edit == null) return;
    final quote = _selectedText.value.trim();

    if (_ocrSelection != null && _ocrSelection!.isNotEmpty) {
      final sel = _ocrSelection!;
      edit.addMarkup(
        page: sel.pageNumber,
        kind: kind,
        rects: [for (final r in sel.normalizedRects) PdfNormRect.fromRect(r)],
        color: _markupColor,
        quote: sel.text,
        comment: comment ?? '',
      );
      _clearSelections();
      return;
    }

    if (_nativeSelectedRects.isNotEmpty) {
      for (final group in _nativeSelectedRects) {
        edit.addMarkup(
          page: group.page,
          kind: kind,
          rects: group.rects,
          color: _markupColor,
          quote: quote,
          comment: comment ?? '',
        );
      }
      _clearSelections();
    }
  }

  /// Opens PureNote's existing [AnnotationRichComposer] dialog to add or edit a
  /// rich annotation body (fluorescent highlights + tables) on a PDF markup.
  Future<void> _openRichAnnotationDialog({
    PdfMarkupAnnotation? existing,
    String? quote,
  }) async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final ctrl = AnnotationRichTextController(text: existing?.comment ?? '');
    final saved = await _showPdfInputDialog<String>(
      builder: (dialogContext) => AlertDialog(
        title: Text(
          existing != null
              ? (zh ? '编辑 PDF 批注' : 'Edit PDF Annotation')
              : (zh ? '添加富文本批注' : 'Add Rich Annotation'),
        ),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if ((existing?.quote ?? quote ?? '').trim().isNotEmpty) ...[
                  Container(
                    padding: const EdgeInsets.all(10),
                    margin: const EdgeInsets.only(bottom: 10),
                    decoration: BoxDecoration(
                      color: PaperPalette.of(dialogContext).subtleFill,
                      borderRadius: BorderRadius.circular(10),
                      border: Border(
                        left: BorderSide(
                          color: annotationHighlightBorder(
                            existing?.color ?? _markupColor,
                          ),
                          width: 3,
                        ),
                      ),
                    ),
                    child: Text(
                      (existing?.quote ?? quote ?? '').trim(),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: PaperPalette.of(dialogContext).inkMuted,
                      ),
                    ),
                  ),
                ],
                AnnotationRichComposer(
                  controller: ctrl,
                  chinese: zh,
                  showCtrlEnterHint: !Platform.isAndroid,
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, ctrl.text),
            child: const UiText(AppText.save),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (saved == null || !mounted) return;
    if (existing != null) {
      _editController?.updateMarkup(existing.id, comment: saved.trim());
    } else {
      _applyMarkupToCurrentSelection(
        PdfMarkupKind.highlight,
        comment: saved.trim(),
      );
    }
  }

  /// Sends Markdown excerpt directly into the reused right-hand NoteEditorPage.
  Future<void> _sendMarkdownToRightNote(String markdown) async {
    final clean = markdown.trim();
    if (clean.isEmpty) return;
    if (!_rightOpen) {
      setState(() => _rightOpen = true);
      // Allow the embedded NoteEditorPage to mount and attach its bridge.
      for (var i = 0; i < 20 && !_noteEmbed.isAttached && mounted; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    final ok = await _noteEmbed.insertMarkdown(clean);
    if (!mounted) return;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    _toast(
      ok
          ? (zh ? '已摘录到右侧笔记编辑器' : 'Inserted into right note editor')
          : (zh ? '请先展开右侧笔记栏等待编辑器就绪' : 'Open right note editor first'),
    );
  }

  Future<void> _translateSelectedPdfText() async {
    final text = _selectedText.value.trim();
    if (text.isEmpty || !mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final host = widget.host;
    String baseUrl;
    String apiKey;
    String model;
    String providerModelId;
    AiThinkingLevel? thinkingLevel;
    if (host != null) {
      final quick = await host.resolveQuickAiRequest();
      baseUrl = quick.baseUrl;
      apiKey = quick.apiKey;
      model = quick.target.model.effectiveApiModel.isNotEmpty
          ? quick.target.model.effectiveApiModel
          : host.settings.aiModel;
      providerModelId = quick.target.model.id;
      thinkingLevel = quick.target.thinkingLevel;
    } else {
      final settings = await AppSettings.load();
      final secrets = SecretStore();
      var deepSeekKey = '';
      var geminiKey = '';
      try {
        deepSeekKey = (await secrets.read() ?? '').trim();
      } catch (_) {}
      try {
        geminiKey = (await secrets.readGeminiKey() ?? '').trim();
      } catch (_) {}
      final target = LlmModelRegistry.resolveQuickActionTarget(
        defaultModelId: settings.defaultAiModelId,
        defaultThinkingLevel: settings.defaultAiThinkingLevel,
        explicitlyConfigured: settings.defaultAiModelExplicit,
        hasGeminiApiKey: geminiKey.isNotEmpty,
        hasDeepSeekApiKey: deepSeekKey.isNotEmpty,
        downloadedLocalIds: const {},
        deepSeekModelName: settings.aiModel,
      );
      baseUrl = target.model.isGemini
          ? geminiOfficialBaseUrl
          : settings.aiBaseUrl;
      apiKey = target.model.isLocal
          ? ''
          : (target.model.isGemini ? geminiKey : deepSeekKey);
      model = target.model.effectiveApiModel.isNotEmpty
          ? target.model.effectiveApiModel
          : settings.aiModel;
      providerModelId = target.model.id;
      thinkingLevel = target.thinkingLevel;
    }
    if (!mounted) return;
    await showSelectionTranslationDialog(
      context: context,
      sourceText: text,
      surroundingContext: _selectedContext.isEmpty ? null : _selectedContext,
      baseUrl: baseUrl,
      apiKey: apiKey,
      model: model,
      providerModelId: providerModelId,
      thinkingLevel: thinkingLevel,
      llmRouter: host?.llmRouter,
    );
  }

  // ---------------------------------------------------------------------------
  // Interactive canvas gestures for Ink, Eraser, Drag-Highlight, TextBox,
  // Original PDF Text Editing, and Scanned-PDF OCR Selection.
  // ---------------------------------------------------------------------------

  void _setTool(PdfEditorTool next) {
    if (_inlineTextPage != null && next != PdfEditorTool.textBox) {
      _commitInlineTextBox();
    }
    if (next == PdfEditorTool.highlight && _selectedText.value.isNotEmpty) {
      _applyMarkupToCurrentSelection(PdfMarkupKind.highlight);
      return;
    }
    if ((next == PdfEditorTool.underline ||
            next == PdfEditorTool.squiggly ||
            next == PdfEditorTool.strikeout) &&
        _selectedText.value.isNotEmpty) {
      final kind = switch (next) {
        PdfEditorTool.squiggly => PdfMarkupKind.squiggly,
        PdfEditorTool.strikeout => PdfMarkupKind.strikeout,
        _ => PdfMarkupKind.underline,
      };
      _applyMarkupToCurrentSelection(kind);
      return;
    }
    setState(() {
      _tool = next;
      if (next != PdfEditorTool.textBox) {
        _selectedEditItemId = null;
      }
      if (next == PdfEditorTool.underline ||
          next == PdfEditorTool.squiggly ||
          next == PdfEditorTool.strikeout) {
        _lineMarkupKind = switch (next) {
          PdfEditorTool.squiggly => PdfMarkupKind.squiggly,
          PdfEditorTool.strikeout => PdfMarkupKind.strikeout,
          _ => PdfMarkupKind.underline,
        };
      }
      if (next != PdfEditorTool.read) {
        _ocrSelectMode = false;
      }
    });
    if (_controller.isReady) _controller.invalidate();
  }

  void _beginInlineTextBox({
    required int page,
    PdfTextBoxItem? existing,
    PdfNormRect? initialRect,
  }) {
    if (_inlineTextPage != null) {
      _commitInlineTextBox(notify: false);
    }
    final rect = existing?.rect ?? initialRect;
    if (rect == null) return;
    if (existing != null) {
      _textColorArgb = existing.colorArgb;
      _textBgArgb = existing.backgroundArgb;
      _textSizeRatio = existing.fontSizeRatio;
      _textFontFamily = existing.fontFamily;
      _textBold = existing.bold;
      _textItalic = existing.italic;
    }
    _inlineTextCtrl.text = existing?.text ?? '';
    _inlineTextCtrl.selection = TextSelection.collapsed(
      offset: _inlineTextCtrl.text.length,
    );
    setState(() {
      _inlineTextPage = page;
      _inlineTextRect = rect;
      _inlineEditingBoxId = existing?.id;
      _selectedEditItemId = existing?.id;
    });
    _viewportTick.value++;
    if (_controller.isReady) _controller.invalidate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _inlineTextPage != null) {
        _inlineTextFocus.requestFocus();
      }
    });
  }

  void _commitInlineTextBox({bool notify = true}) {
    final page = _inlineTextPage;
    final rect = _inlineTextRect;
    if (page == null || rect == null) return;
    final editingId = _inlineEditingBoxId;
    final rawText = _inlineTextCtrl.text.trimRight();
    final hasText = rawText.trim().isNotEmpty;

    _inlineTextPage = null;
    _inlineTextRect = null;
    _inlineEditingBoxId = null;
    _inlineTextCtrl.clear();

    final edit = _editController;
    if (edit != null && !edit.protectedFuture) {
      if (editingId != null) {
        if (hasText) {
          edit.updateTextBox(
            editingId,
            text: rawText,
            colorArgb: _textColorArgb,
            backgroundArgb: _textBgArgb,
            fontSizeRatio: _textSizeRatio,
            fontFamily: _textFontFamily,
            bold: _textBold,
            italic: _textItalic,
          );
          _selectedEditItemId = editingId;
        } else {
          edit.removeTextBox(editingId);
          if (_selectedEditItemId == editingId) {
            _selectedEditItemId = null;
          }
        }
      } else if (hasText) {
        final lineCount = '\n'.allMatches(rawText).length + 1;
        final estHeight = math
            .max(rect.height, (_textSizeRatio * 1.65 * lineCount) + 0.03)
            .clamp(0.05, 1.0 - rect.top);
        final fittedRect = PdfNormRect(
          left: rect.left,
          top: rect.top,
          right: rect.right,
          bottom: math.min(1.0, rect.top + estHeight),
        );
        final added = edit.addTextBox(
          page: page,
          rect: fittedRect,
          text: rawText,
          colorArgb: _textColorArgb,
          backgroundArgb: _textBgArgb,
          fontSizeRatio: _textSizeRatio,
          fontFamily: _textFontFamily,
          bold: _textBold,
          italic: _textItalic,
        );
        _selectedEditItemId = added.id;
      }
    }
    if (notify && mounted) {
      setState(() {});
      if (_controller.isReady) _controller.invalidate();
    }
  }

  void _cancelInlineTextBox() {
    if (_inlineTextPage == null) return;
    _inlineTextPage = null;
    _inlineTextRect = null;
    _inlineEditingBoxId = null;
    _inlineTextCtrl.clear();
    if (mounted) {
      setState(() {});
      if (_controller.isReady) _controller.invalidate();
    }
  }

  PdfTextBoxItem? _selectedTextBox() {
    final id = _selectedEditItemId;
    if (id == null) return null;
    return _editController?.doc.textBoxes
        .where((item) => item.id == id)
        .firstOrNull;
  }

  void _applyTextBoxStyleChange({
    int? colorArgb,
    int? backgroundArgb,
    double? fontSizeRatio,
    bool? bold,
    bool? italic,
  }) {
    setState(() {
      if (colorArgb != null) _textColorArgb = colorArgb;
      if (backgroundArgb != null) _textBgArgb = backgroundArgb;
      if (fontSizeRatio != null) {
        _textSizeRatio = fontSizeRatio.clamp(0.012, 0.045);
      }
      if (bold != null) _textBold = bold;
      if (italic != null) _textItalic = italic;
    });
    if (_inlineTextPage == null && _selectedEditItemId != null) {
      final selected = _selectedTextBox();
      if (selected != null) {
        _editController?.updateTextBox(
          selected.id,
          colorArgb: _textColorArgb,
          backgroundArgb: _textBgArgb,
          fontSizeRatio: _textSizeRatio,
          bold: _textBold,
          italic: _textItalic,
        );
      }
    }
  }

  Future<void> _openInlineTextBoxStyleDialog() async {
    final page = _inlineTextPage;
    final rect = _inlineTextRect;
    if (page == null || rect == null) return;
    final editingId = _inlineEditingBoxId;
    final draftText = _inlineTextCtrl.text;
    _cancelInlineTextBox();
    final existing = editingId == null
        ? null
        : _editController?.doc.textBoxes
              .where((item) => item.id == editingId)
              .firstOrNull;
    if (existing != null) {
      await _showTextBoxDialog(
        page: page,
        existing: existing.copyWith(
          text: draftText,
          colorArgb: _textColorArgb,
          backgroundArgb: _textBgArgb,
          fontSizeRatio: _textSizeRatio,
          fontFamily: _textFontFamily,
          bold: _textBold,
          italic: _textItalic,
        ),
      );
    } else {
      await _showTextBoxDialog(
        page: page,
        initialRect: rect,
        initialText: draftText,
      );
    }
  }

  Future<void> _handleCanvasTap(Offset localPosition) async {
    final hit = hitTestPdfPageAtLocal(
      controller: _controller,
      localPosition: localPosition,
    );
    if (hit == null) {
      if (_inlineTextPage != null) _commitInlineTextBox();
      return;
    }
    final edit = _editController;
    if (edit == null) return;
    if (edit.protectedFuture && _isInteractiveEditTool) {
      final zh = Localizations.localeOf(context).languageCode == 'zh';
      _toast(_editProtectionMessage(zh));
      return;
    }

    if (_tool == PdfEditorTool.eraser) {
      edit.eraseAt(hit.pageNumber, hit.normPoint, radius: _eraserRadius);
      return;
    }

    if (_tool == PdfEditorTool.textBox) {
      if (_inlineTextPage != null) {
        _commitInlineTextBox();
        return;
      }
      for (final box in edit.doc.textBoxesOn(hit.pageNumber).reversed) {
        if (box.rect.containsPoint(hit.normPoint, pad: 0.01)) {
          final now = DateTime.now();
          final isRepeatTap =
              _selectedEditItemId == box.id ||
              (_lastTappedBoxId == box.id &&
                  _lastBoxTapAt != null &&
                  now.difference(_lastBoxTapAt!) <
                      const Duration(milliseconds: 450));
          _lastTappedBoxId = box.id;
          _lastBoxTapAt = now;
          if (isRepeatTap) {
            _beginInlineTextBox(page: hit.pageNumber, existing: box);
          } else {
            setState(() {
              _selectedEditItemId = box.id;
              _textColorArgb = box.colorArgb;
              _textBgArgb = box.backgroundArgb;
              _textSizeRatio = box.fontSizeRatio;
              _textFontFamily = box.fontFamily;
              _textBold = box.bold;
              _textItalic = box.italic;
            });
            if (_controller.isReady) _controller.invalidate();
          }
          return;
        }
      }
      final left = hit.normPoint.dx.clamp(0.02, 0.72);
      final top = (hit.normPoint.dy - 0.014).clamp(0.01, 0.90);
      final rect = PdfNormRect(
        left: left,
        top: top,
        right: math.min(0.98, left + 0.32),
        bottom: math.min(0.98, top + 0.095),
      );
      _beginInlineTextBox(page: hit.pageNumber, initialRect: rect);
      return;
    }

    if (_tool == PdfEditorTool.editOriginal) {
      // 1. Tap an existing text edit overlay to re-edit it.
      for (final existing in edit.doc.textEditsOn(hit.pageNumber).reversed) {
        if (existing.rect.containsPoint(hit.normPoint, pad: 0.008)) {
          await _showOriginalTextEditDialog(
            page: hit.pageNumber,
            existing: existing,
          );
          return;
        }
      }
      // 2. Hit-test native PDF text line or scanned OCR text line at tap point.
      final target = await _resolveOriginalTextAtPoint(
        hit.pageNumber,
        hit.normPoint,
      );
      if (!mounted) return;
      if (target != null) {
        await _showOriginalTextEditDialog(
          page: hit.pageNumber,
          initialRect: target.rect,
          originalText: target.text,
          suggestedFontRatio: target.fontSizeRatio,
        );
      } else {
        // Fallback: allow creating an original-text replacement region here.
        final rect = PdfNormRect(
          left: (hit.normPoint.dx - 0.12).clamp(0.02, 0.72),
          top: (hit.normPoint.dy - 0.018).clamp(0.02, 0.92),
          right: (hit.normPoint.dx + 0.22).clamp(0.22, 0.98),
          bottom: (hit.normPoint.dy + 0.024).clamp(0.06, 0.98),
        );
        await _showOriginalTextEditDialog(
          page: hit.pageNumber,
          initialRect: rect,
          originalText: '',
          suggestedFontRatio: _textSizeRatio,
        );
      }
      return;
    }

    if (_tool == PdfEditorTool.read && _ocrSelectMode) {
      final sel = _ocrController?.selectWordAt(hit.pageNumber, hit.normPoint);
      if (sel != null && sel.isNotEmpty) {
        setState(() {
          _ocrSelection = sel;
          _selectedText.value = sel.text;
        });
        if (_controller.isReady) _controller.invalidate();
      } else {
        _clearSelections();
      }
    }
  }

  Future<({PdfNormRect rect, String text, double fontSizeRatio})?>
  _resolveOriginalTextAtPoint(int pageNumber, Offset normPoint) async {
    final doc = _document;
    if (doc != null && pageNumber >= 1 && pageNumber <= doc.pages.length) {
      try {
        final pdfPage = doc.pages[pageNumber - 1];
        if (!pdfPage.isLoaded) await pdfPage.ensureLoaded();
        final pageText = await pdfPage.loadStructuredText();
        if (pageText.fragments.isNotEmpty) {
          final px = normPoint.dx * pdfPage.width;
          final pyPdf = pdfPage.height * (1.0 - normPoint.dy);
          // Collect fragments on the visual line matching the tapped point.
          PdfPageTextFragment? hitFrag;
          for (final frag in pageText.fragments) {
            final b = frag.bounds;
            if (b.isEmpty) continue;
            final padY = math.max(3.0, b.height * 0.45);
            if (px >= b.left - 8 &&
                px <= b.right + 8 &&
                pyPdf >= b.bottom - padY &&
                pyPdf <= b.top + padY) {
              hitFrag = frag;
              break;
            }
          }
          if (hitFrag != null) {
            final targetMidY =
                (hitFrag.bounds.top + hitFrag.bounds.bottom) * 0.5;
            final lineH = math.max(8.0, hitFrag.bounds.height);
            final sameLine = <PdfPageTextFragment>[
              for (final f in pageText.fragments)
                if (f.bounds.isNotEmpty &&
                    (((f.bounds.top + f.bounds.bottom) * 0.5) - targetMidY)
                            .abs() <=
                        lineH * 0.6)
                  f,
            ]..sort((a, b) => a.bounds.left.compareTo(b.bounds.left));
            if (sameLine.isNotEmpty) {
              final minL = sameLine.map((f) => f.bounds.left).reduce(math.min);
              final maxR = sameLine.map((f) => f.bounds.right).reduce(math.max);
              final maxT = sameLine.map((f) => f.bounds.top).reduce(math.max);
              final minB = sameLine
                  .map((f) => f.bounds.bottom)
                  .reduce(math.min);
              final lineText = sameLine.map((f) => f.text).join('').trim();
              final rect = PdfNormRect(
                left: (minL / pdfPage.width).clamp(0.0, 1.0),
                top: ((pdfPage.height - maxT) / pdfPage.height).clamp(0.0, 1.0),
                right: (maxR / pdfPage.width).clamp(0.0, 1.0),
                bottom: ((pdfPage.height - minB) / pdfPage.height).clamp(
                  0.0,
                  1.0,
                ),
              );
              if (rect.isValid && lineText.isNotEmpty) {
                final fontRatio = ((maxT - minB) / pdfPage.width * 0.88).clamp(
                  0.011,
                  0.06,
                );
                return (rect: rect, text: lineText, fontSizeRatio: fontRatio);
              }
            }
          }
        }
      } catch (_) {}
    }

    // Fallback to OCR line box (scanned PDF).
    final ocrLine = _ocrController?.hitTestLine(pageNumber, normPoint);
    if (ocrLine != null) {
      final rect = PdfNormRect(
        left: ocrLine.left,
        top: ocrLine.top,
        right: ocrLine.right,
        bottom: ocrLine.bottom,
      );
      final aspect = (doc != null && pageNumber <= doc.pages.length)
          ? (doc.pages[pageNumber - 1].height /
                math.max(1.0, doc.pages[pageNumber - 1].width))
          : 1.414;
      final fontRatio = ((ocrLine.bottom - ocrLine.top) * aspect * 0.82).clamp(
        0.012,
        0.06,
      );
      return (rect: rect, text: ocrLine.text, fontSizeRatio: fontRatio);
    }
    return null;
  }

  void _handlePanStart(DragStartDetails details) {
    if (_inlineTextPage != null) {
      _commitInlineTextBox();
    }
    final hit = hitTestPdfPageAtLocal(
      controller: _controller,
      localPosition: details.localPosition,
    );
    if (hit == null) return;
    final edit = _editController;
    if (edit == null || (edit.protectedFuture && _isInteractiveEditTool)) {
      return;
    }

    _gesturePage = hit.pageNumber;
    _gestureStartNorm = hit.normPoint;
    _gestureCurrentNorm = hit.normPoint;

    if (_tool == PdfEditorTool.ink || _tool == PdfEditorTool.inkHighlighter) {
      _activeStrokePoints = [PdfNormPoint(hit.normPoint.dx, hit.normPoint.dy)];
      if (_controller.isReady) _controller.invalidate();
      return;
    }

    if (_tool == PdfEditorTool.eraser) {
      edit.beginEraseGesture();
      edit.eraseAt(hit.pageNumber, hit.normPoint, radius: _eraserRadius);
      return;
    }

    if (_tool == PdfEditorTool.textBox) {
      for (final box in edit.doc.textBoxesOn(hit.pageNumber).reversed) {
        final rect = box.rect;
        final zoom = _controller.currentZoom;
        final dx =
            (hit.normPoint.dx - rect.right) * hit.pageRectInDoc.width * zoom;
        final dy =
            (hit.normPoint.dy - rect.bottom) * hit.pageRectInDoc.height * zoom;
        final resize =
            box.id == _selectedEditItemId && dx * dx + dy * dy <= 144;
        if (!resize && !rect.containsPoint(hit.normPoint, pad: .006)) continue;
        _draggingTextBoxId = box.id;
        _resizingTextBox = resize;
        _textBoxDragRect = rect;
        _draggingTextBoxOffset =
            hit.normPoint -
            (resize ? rect.toRect().bottomRight : rect.toRect().topLeft);
        setState(() => _selectedEditItemId = box.id);
        _controller.invalidate();
        return;
      }
      return;
    }

    if (_tool == PdfEditorTool.read && _ocrSelectMode) {
      final sel = _ocrController?.selectByDrag(
        hit.pageNumber,
        hit.normPoint,
        hit.normPoint,
      );
      if (sel != null) {
        _ocrSelection = sel;
        _selectedText.value = sel.text;
        if (_controller.isReady) _controller.invalidate();
      }
    }
  }

  void _handlePanUpdate(DragUpdateDetails details) {
    final page = _gesturePage;
    if (page == null) return;
    final norm = localToNormOnPage(
      controller: _controller,
      pageNumber: page,
      localPosition: details.localPosition,
    );
    if (norm == null) return;
    _gestureCurrentNorm = norm;

    if (_tool == PdfEditorTool.ink || _tool == PdfEditorTool.inkHighlighter) {
      if (_activeStrokePoints.isNotEmpty) {
        final last = _activeStrokePoints.last;
        final dx = norm.dx - last.x;
        final dy = norm.dy - last.y;
        if (dx * dx + dy * dy < 0.000004) return;
      }
      _activeStrokePoints = [
        ..._activeStrokePoints,
        PdfNormPoint(norm.dx, norm.dy),
      ];
      if (_controller.isReady) _controller.invalidate();
      return;
    }

    if (_tool == PdfEditorTool.eraser) {
      _editController?.eraseAt(page, norm, radius: _eraserRadius);
      return;
    }

    if (_tool == PdfEditorTool.textBox && _draggingTextBoxId != null) {
      final box = _editController?.doc.textBoxes
          .where((item) => item.id == _draggingTextBoxId)
          .firstOrNull;
      if (box == null) return;
      final rect = box.rect;
      final position = norm - (_draggingTextBoxOffset ?? Offset.zero);
      if (_resizingTextBox) {
        _textBoxDragRect = PdfNormRect(
          left: rect.left,
          top: rect.top,
          right: position.dx.clamp(math.min(1, rect.left + .055), 1.0),
          bottom: position.dy.clamp(math.min(1, rect.top + .035), 1.0),
        );
      } else {
        final left = position.dx.clamp(0.0, 1.0 - rect.width);
        final top = position.dy.clamp(0.0, 1.0 - rect.height);
        _textBoxDragRect = PdfNormRect(
          left: left,
          top: top,
          right: left + rect.width,
          bottom: top + rect.height,
        );
      }
      _controller.invalidate();
      return;
    }

    if (_tool == PdfEditorTool.read &&
        _ocrSelectMode &&
        _gestureStartNorm != null) {
      final sel = _ocrController?.selectByDrag(page, _gestureStartNorm!, norm);
      _ocrSelection = sel;
      _selectedText.value = sel?.text ?? '';
      if (_controller.isReady) _controller.invalidate();
      return;
    }

    if (_isMarkupDragTool || _tool == PdfEditorTool.editOriginal) {
      if (_controller.isReady) _controller.invalidate();
    }
  }

  Future<void> _handlePanEnd(DragEndDetails details) async {
    final page = _gesturePage;
    final start = _gestureStartNorm;
    final end = _gestureCurrentNorm;

    if (_tool == PdfEditorTool.ink || _tool == PdfEditorTool.inkHighlighter) {
      if (page != null && _activeStrokePoints.isNotEmpty) {
        _editController?.addStroke(
          page: page,
          points: _activeStrokePoints,
          colorArgb: _tool == PdfEditorTool.inkHighlighter
              ? annotationHighlightFill(_markupColor).toARGB32()
              : _inkColorArgb,
          strokeWidth: _inkWidth,
          isHighlighter: _tool == PdfEditorTool.inkHighlighter,
        );
      }
      _activeStrokePoints = const [];
    } else if (_tool == PdfEditorTool.eraser) {
      _editController?.endEraseGesture();
    } else if (_tool == PdfEditorTool.textBox && _draggingTextBoxId != null) {
      final id = _draggingTextBoxId!;
      final rect = _textBoxDragRect;
      final box = _editController?.doc.textBoxes
          .where((item) => item.id == id)
          .firstOrNull;
      if (rect != null && box != null && rect.toRect() != box.rect.toRect()) {
        _editController?.updateTextBox(id, rect: rect);
      }
    } else if (_isMarkupDragTool &&
        page != null &&
        start != null &&
        end != null) {
      await _commitDragMarkup(page, start, end);
    } else if (_tool == PdfEditorTool.editOriginal &&
        page != null &&
        start != null &&
        end != null) {
      final dragRect = Rect.fromPoints(start, end);
      if (dragRect.width >= 0.02 && dragRect.height >= 0.01) {
        final normRect = PdfNormRect.fromRect(dragRect);
        final ocrSel = _ocrController?.selectByDrag(page, start, end);
        await _showOriginalTextEditDialog(
          page: page,
          initialRect: normRect,
          originalText: ocrSel?.text ?? '',
          suggestedFontRatio: _textSizeRatio,
        );
      }
    }

    _resetEditGesture();
  }

  void _resetEditGesture() {
    _activeStrokePoints = const [];
    _draggingTextBoxId = null;
    _draggingTextBoxOffset = null;
    _textBoxDragRect = null;
    _resizingTextBox = false;
    _gesturePage = null;
    _gestureStartNorm = null;
    _gestureCurrentNorm = null;
    _editController?.endEraseGesture();
    if (_controller.isReady) _controller.invalidate();
  }

  Future<void> _commitDragMarkup(
    int page,
    Offset normStart,
    Offset normEnd,
  ) async {
    final edit = _editController;
    if (edit == null) return;
    final kind = switch (_tool) {
      PdfEditorTool.underline => PdfMarkupKind.underline,
      PdfEditorTool.squiggly => PdfMarkupKind.squiggly,
      PdfEditorTool.strikeout => PdfMarkupKind.strikeout,
      _ => PdfMarkupKind.highlight,
    };

    // 1. Try snapping to native PDF text fragments intersecting the drag box.
    final dragRect = Rect.fromPoints(normStart, normEnd);
    final doc = _document;
    if (doc != null && page >= 1 && page <= doc.pages.length) {
      try {
        final pdfPage = doc.pages[page - 1];
        if (!pdfPage.isLoaded) await pdfPage.ensureLoaded();
        final pageText = await pdfPage.loadStructuredText();
        if (pageText.fragments.isNotEmpty) {
          final hitRects = <PdfRect>[];
          final quoteBuf = StringBuffer();
          final dragPdfLeft = dragRect.left * pdfPage.width;
          final dragPdfRight = dragRect.right * pdfPage.width;
          final dragPdfTop = pdfPage.height * (1.0 - dragRect.top);
          final dragPdfBottom = pdfPage.height * (1.0 - dragRect.bottom);
          for (final frag in pageText.fragments) {
            final b = frag.bounds;
            if (b.isEmpty) continue;
            final overlapsX = b.right >= dragPdfLeft && b.left <= dragPdfRight;
            final overlapsY = b.top >= dragPdfBottom && b.bottom <= dragPdfTop;
            if (overlapsX && overlapsY) {
              hitRects.add(b);
              quoteBuf.write(frag.text);
            }
          }
          if (hitRects.isNotEmpty) {
            final merged = mergeSameLinePdfRects(hitRects);
            final normRects = [
              for (final r in merged)
                PdfNormRect(
                  left: (r.left / pdfPage.width).clamp(0.0, 1.0),
                  top: ((pdfPage.height - r.top) / pdfPage.height).clamp(
                    0.0,
                    1.0,
                  ),
                  right: (r.right / pdfPage.width).clamp(0.0, 1.0),
                  bottom: ((pdfPage.height - r.bottom) / pdfPage.height).clamp(
                    0.0,
                    1.0,
                  ),
                ),
            ].where((r) => r.isValid).toList();
            if (normRects.isNotEmpty) {
              edit.addMarkup(
                page: page,
                kind: kind,
                rects: normRects,
                color: _markupColor,
                quote: quoteBuf.toString().trim(),
              );
              return;
            }
          }
        }
      } catch (_) {}
    }

    // 2. Try snapping to scanned OCR words.
    final ocrSel = _ocrController?.selectByDrag(page, normStart, normEnd);
    if (ocrSel != null && ocrSel.isNotEmpty) {
      edit.addMarkup(
        page: page,
        kind: kind,
        rects: [
          for (final r in ocrSel.normalizedRects) PdfNormRect.fromRect(r),
        ],
        color: _markupColor,
        quote: ocrSel.text,
      );
      return;
    }

    // 3. Freeform highlight/line strip on image/diagram/scanned regions
    // (works immediately without waiting for background OCR).
    const minH = 0.018;
    final rect = PdfNormRect(
      left: dragRect.left.clamp(0.0, 0.99),
      top: dragRect.top.clamp(0.0, 0.99),
      right: math.max(dragRect.right, dragRect.left + 0.025).clamp(0.01, 1.0),
      bottom: math.max(dragRect.bottom, dragRect.top + minH).clamp(0.01, 1.0),
    );
    if (rect.isValid) {
      edit.addMarkup(
        page: page,
        kind: kind,
        rects: [rect],
        color: _markupColor,
      );
    }
  }

  Future<T?> _showPdfInputDialog<T>({required WidgetBuilder builder}) async {
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<T>(
      context: context,
      builder: builder,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
    );
    final result = await navigator.push(route);
    // Keep the text controller alive while the reverse transition unmounts the dialog.
    await route.completed;
    return result;
  }

  Future<void> _showTextBoxDialog({
    required int page,
    PdfTextBoxItem? existing,
    PdfNormRect? initialRect,
    String? initialText,
  }) async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final textCtrl = TextEditingController(
      text: initialText ?? existing?.text ?? '',
    );
    var colorArgb = existing?.colorArgb ?? _textColorArgb;
    var bgArgb = existing?.backgroundArgb ?? _textBgArgb;
    var fontRatio = existing?.fontSizeRatio ?? _textSizeRatio;
    var fontFamily = existing?.fontFamily ?? _textFontFamily;
    var bold = existing?.bold ?? _textBold;
    var italic = existing?.italic ?? _textItalic;

    final result = await _showPdfInputDialog<String>(
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(
            existing == null
                ? (zh ? '输入答案' : 'Enter Answer')
                : (zh ? '编辑答案' : 'Edit Answer'),
          ),
          scrollable: true,
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                CallbackShortcuts(
                  bindings: {
                    const SingleActivator(
                      LogicalKeyboardKey.enter,
                      control: true,
                    ): () =>
                        Navigator.pop(dialogContext, '__SAVE__'),
                  },
                  child: TextField(
                    key: const ValueKey('pdf-answer-input'),
                    controller: textCtrl,
                    autofocus: true,
                    minLines: 3,
                    maxLines: 6,
                    decoration: InputDecoration(
                      hintText: zh ? '输入答案…' : 'Enter your answer...',
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final c in _inkPalette)
                      _colorDot(
                        color: Color(c),
                        selected: colorArgb == c,
                        onTap: () => setDialogState(() => colorArgb = c),
                      ),
                    const SizedBox(width: 4),
                    ChoiceChip(
                      label: const Text('B'),
                      selected: bold,
                      onSelected: (v) => setDialogState(() => bold = v),
                    ),
                    ChoiceChip(
                      label: const Text('I'),
                      selected: italic,
                      onSelected: (v) => setDialogState(() => italic = v),
                    ),
                    ChoiceChip(
                      label: Text(zh ? '透明底' : 'No Fill'),
                      selected: bgArgb == 0,
                      onSelected: (v) =>
                          setDialogState(() => bgArgb = v ? 0 : 0xFFFDF8E7),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  initialValue: fontFamily,
                  decoration: InputDecoration(labelText: zh ? '字体' : 'Font'),
                  items: [
                    DropdownMenuItem(
                      value: 'sans',
                      child: Text(zh ? '无衬线' : 'Sans serif'),
                    ),
                    DropdownMenuItem(
                      value: 'serif',
                      child: Text(zh ? '衬线' : 'Serif'),
                    ),
                    DropdownMenuItem(
                      value: 'monospace',
                      child: Text(zh ? '等宽' : 'Monospace'),
                    ),
                  ],
                  onChanged: (value) =>
                      setDialogState(() => fontFamily = value ?? 'sans'),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text(
                      zh ? '字号' : 'Size',
                      style: const TextStyle(fontSize: 12),
                    ),
                    Expanded(
                      child: Slider(
                        value: fontRatio.clamp(0.012, 0.045),
                        min: 0.012,
                        max: 0.045,
                        onChanged: (v) => setDialogState(() => fontRatio = v),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            if (existing != null)
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, '__DELETE__'),
                child: Text(
                  uiLabel(context, AppText.delete),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const UiText(AppText.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, '__SAVE__'),
              child: const UiText(AppText.save),
            ),
          ],
        ),
      ),
    );
    final text = textCtrl.text;
    textCtrl.dispose();
    if (result == null || !mounted) return;
    if (result == '__DELETE__' && existing != null) {
      _editController?.removeTextBox(existing.id);
      return;
    }
    if (text.trim().isEmpty) return;
    _textColorArgb = colorArgb;
    _textBgArgb = bgArgb;
    _textSizeRatio = fontRatio;
    _textFontFamily = fontFamily;
    _textBold = bold;
    _textItalic = italic;
    if (existing != null) {
      setState(() => _selectedEditItemId = existing.id);
      _editController?.updateTextBox(
        existing.id,
        text: text.trim(),
        colorArgb: colorArgb,
        backgroundArgb: bgArgb,
        fontSizeRatio: fontRatio,
        fontFamily: fontFamily,
        bold: bold,
        italic: italic,
      );
    } else if (initialRect != null) {
      final added = _editController?.addTextBox(
        page: page,
        rect: initialRect,
        text: text.trim(),
        colorArgb: colorArgb,
        backgroundArgb: bgArgb,
        fontSizeRatio: fontRatio,
        fontFamily: fontFamily,
        bold: bold,
        italic: italic,
      );
      if (added != null) setState(() => _selectedEditItemId = added.id);
    }
  }

  Future<void> _showOriginalTextEditDialog({
    required int page,
    PdfTextEditItem? existing,
    PdfNormRect? initialRect,
    String originalText = '',
    double? suggestedFontRatio,
  }) async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final srcText = existing?.originalText ?? originalText;
    final editCtrl = TextEditingController(
      text: existing?.editedText ?? originalText,
    );
    var colorArgb = existing?.colorArgb ?? 0xFF111111;
    var coverArgb = existing?.coverColorArgb ?? 0xFFFFFFFF;
    var fontRatio =
        existing?.fontSizeRatio ?? suggestedFontRatio ?? _textSizeRatio;
    var bold = existing?.bold ?? false;
    var italic = existing?.italic ?? false;

    final action = await _showPdfInputDialog<String>(
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(zh ? '覆盖式修订' : 'Cover and Replace Text'),
          scrollable: true,
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  zh ? '遮盖选区并显示替换内容。原文仍可搜索和复制。' : 'Covers the selected area with replacement text. Source text remains searchable and copyable.',
                ),
                const SizedBox(height: 12),
                if (srcText.trim().isNotEmpty) ...[
                  Text(
                    zh ? '原文：' : 'Original:',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: PaperPalette.of(context).inkSubtle,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: PaperPalette.of(context).subtleFill,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      srcText,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.2,
                        color: PaperPalette.of(context).inkMuted,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                TextField(
                  controller: editCtrl,
                  autofocus: true,
                  minLines: 2,
                  maxLines: 5,
                  decoration: InputDecoration(
                    labelText: zh ? '修改后的文本' : 'Replacement text',
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      zh ? '字色' : 'Ink',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    for (final c in const [
                      0xFF111111,
                      0xFF1D4ED8,
                      0xFFDC2626,
                      0xFF15803D,
                    ])
                      _colorDot(
                        color: Color(c),
                        selected: colorArgb == c,
                        onTap: () => setDialogState(() => colorArgb = c),
                      ),
                    const SizedBox(width: 6),
                    Text(
                      zh ? '底色' : 'Paper',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    for (final bg in const [0xFFFFFFFF, 0xFFFBF8F1, 0xFFF3F4F6])
                      _colorDot(
                        color: Color(bg),
                        selected: coverArgb == bg,
                        onTap: () => setDialogState(() => coverArgb = bg),
                      ),
                    ChoiceChip(
                      label: const Text('B'),
                      selected: bold,
                      onSelected: (v) => setDialogState(() => bold = v),
                    ),
                    ChoiceChip(
                      label: const Text('I'),
                      selected: italic,
                      onSelected: (v) => setDialogState(() => italic = v),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Text(
                      zh ? '字号' : 'Size',
                      style: const TextStyle(fontSize: 12),
                    ),
                    Expanded(
                      child: Slider(
                        value: fontRatio.clamp(0.010, 0.048),
                        min: 0.010,
                        max: 0.048,
                        onChanged: (v) => setDialogState(() => fontRatio = v),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            if (existing != null)
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, '__RESTORE__'),
                child: Text(
                  zh ? '恢复原文' : 'Restore Original',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const UiText(AppText.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, '__SAVE__'),
              child: const UiText(AppText.save),
            ),
          ],
        ),
      ),
    );
    final editedText = editCtrl.text;
    editCtrl.dispose();
    if (action == null || !mounted) return;
    if (action == '__RESTORE__' && existing != null) {
      _editController?.removeTextEdit(existing.id);
      return;
    }
    final rect = existing?.rect ?? initialRect;
    if (rect == null) return;
    _editController?.upsertTextEdit(
      id: existing?.id,
      page: page,
      rect: rect,
      originalText: srcText,
      editedText: editedText,
      fontSizeRatio: fontRatio,
      colorArgb: colorArgb,
      coverColorArgb: coverArgb,
      bold: bold,
      italic: italic,
    );
  }

  // ---------------------------------------------------------------------------
  // Save & Export Actions
  // ---------------------------------------------------------------------------

  String _editProtectionMessage(bool zh) => _editSourceChanged
      ? (zh
            ? 'PDF 原件已变化，先前的编辑层已保留。'
            : 'The source PDF changed. Earlier edits have been preserved.')
      : (zh
            ? '编辑层需要修复或更新版本，原数据已保留。'
            : 'The edit layer needs repair or a newer version. Existing data has been preserved.');

  Future<void> _saveEditsNow({bool silent = false}) async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    if (_inlineTextPage != null) {
      _commitInlineTextBox();
    }
    final edit = _editController;
    if (edit == null) return;
    if (edit.protectedFuture) {
      if (!silent) _toast(_editProtectionMessage(zh));
      return;
    }
    try {
      await Future.wait([
        edit.saveNow(),
        _persist(),
        _noteEmbed.saveNow(),
      ]);
      if (!silent && mounted) {
        _toast(
          zh
              ? '已保存 PDF 答案、批注与右侧笔记'
              : 'Saved PDF answers, annotations & notes',
        );
      }
    } catch (error) {
      if (!silent && mounted) {
        _toast(zh ? '保存失败：$error' : 'Save failed: $error');
      }
    }
  }

  Future<void> _exportPdf({required String mode}) async {
    if (_inlineTextPage != null) {
      _commitInlineTextBox();
    }
    final doc = _document;
    final editDoc = _editController?.doc;
    if (doc == null || editDoc == null) return;
    final zh = Localizations.localeOf(context).languageCode == 'zh';

    if (mode == 'markdown_note') {
      final md = buildPdfAnnotationsMarkdown(
        title: _title,
        editDoc: editDoc,
        readingState: _state,
      );
      await _sendMarkdownToRightNote(md);
      return;
    }

    final source = _localFile?.file;
    if (source == null) return;
    if (_editController?.protectedFuture == true) {
      _toast(_editProtectionMessage(zh));
      return;
    }
    final raster = mode == 'export_raster';
    final vault = mode == 'export_vault_copy';
    final addOcr = mode == 'export_ocr';
    final mobilePicker = Platform.isAndroid || Platform.isIOS;
    final baseName = _title
        .replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '')
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .trim();
    final suffix = raster ? '_兼容' : (addOcr ? '_可搜索' : '_已编辑');
    final fileName = '${baseName.isEmpty ? 'document' : baseName}$suffix.pdf';

    Future<String?> pickDestination({Uint8List? bytes}) =>
        FilePicker.platform.saveFile(
          dialogTitle: zh ? '另存 PDF 副本' : 'Save a PDF Copy',
          fileName: fileName,
          type: FileType.custom,
          allowedExtensions: ['pdf'],
          bytes: bytes,
        );

    File? externalTarget;
    try {
      if (!vault && !mobilePicker) {
        var path = await pickDestination();
        if (path == null || path.trim().isEmpty || !mounted) return;
        if (!path.toLowerCase().endsWith('.pdf')) path = '$path.pdf';
        externalTarget = File(path);
        if (await externalTarget.exists() &&
            await FileSystemEntity.identical(
              source.path,
              externalTarget.path,
            )) {
          throw StateError(
            zh
                ? '请选择其他文件名，保留原件。'
                : 'Choose another filename to preserve the original.',
          );
        }
      }
      if (await sha256FileBackground(source.path) != _sourceSha256) {
        throw StateError(
          zh
              ? 'PDF 原件已变化，请重新打开。'
              : 'The source PDF changed. Reopen it to continue.',
        );
      }
      await _editController?.saveNow();
    } catch (error) {
      if (mounted) _toast(zh ? '无法导出：$error' : 'Unable to export: $error');
      return;
    }
    if (!mounted) return;
    var cancelled = false;
    final progress = ValueNotifier<String>(zh ? '正在准备导出…' : 'Preparing...');
    BuildContext? dialogCtx;
    ModalRoute<dynamic>? dialogRoute;
    final progressFuture = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (d) {
        dialogCtx = d;
        dialogRoute = ModalRoute.of(d);
        return AlertDialog(
          title: Text(zh ? '正在导出 PDF' : 'Exporting PDF'),
          content: ValueListenableBuilder<String>(
            valueListenable: progress,
            builder: (_, msg, _) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const LinearProgressIndicator(),
                const SizedBox(height: 12),
                Text(msg),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => cancelled = true,
              child: const UiText(AppText.cancel),
            ),
          ],
        );
      },
    );

    final exportingEdits = _editController?.doc ?? editDoc;
    File? mobileTemp;
    String? resultPath;
    try {
      await WidgetsBinding.instance.endOfFrame;
      final ocr = <int, List<OcrLineBox>>{};
      if (addOcr) {
        final controller = _ocrController;
        if (controller != null) {
          for (var page = 1; page <= doc.pages.length; page++) {
            checkPdfExportCancelled(() => cancelled || !mounted);
            final boxes = controller.boxesForPage(page);
            if (boxes.isNotEmpty && await controller.canExportOcr(page)) {
              ocr[page] = boxes;
            }
          }
        }
        if (ocr.isEmpty) {
          throw StateError(
            zh ? '请先完成扫描页的本地 OCR。' : 'Recognize scanned pages locally before exporting their text.',
          );
        }
      }
      bool aborted() => cancelled || !mounted;
      void report(int page, int total) {
        progress.value = zh
            ? '正在导出第 $page / $total 页…'
            : 'Exporting page $page / $total';
      }

      Future<void> export(File target) {
        if (raster) {
          return exportFlattenedPdf(
            document: doc,
            editDoc: exportingEdits,
            target: target,
            onProgress: report,
            isCancelled: aborted,
          );
        }
        return exportPreservedPdf(
          source: source,
          editDoc: exportingEdits,
          target: target,
          searchableOcr: ocr,
          onProgress: report,
          isCancelled: aborted,
        );
      }

      if (vault) {
        resultPath = await exportPdfToVault(
          repo: widget.library.repo,
          sourceRelativePath: _path,
          export: export,
          isCancelled: aborted,
        );
        await widget.library.refresh();
      } else if (mobilePicker) {
        final dir = await pdfTemporaryDirectory();
        mobileTemp = File(p.join(dir.path, 'export-${newId()}.pdf'));
        await export(mobileTemp);
      } else {
        await export(externalTarget!);
        resultPath = externalTarget.path;
      }
    } on PdfExportCancelled {
      cancelled = true;
    } catch (error) {
      if (!cancelled && mounted) {
        _toast(zh ? '导出失败：$error' : 'Export failed: $error');
      }
    } finally {
      if (dialogCtx == null) {
        await WidgetsBinding.instance.endOfFrame;
      }
      if (dialogCtx?.mounted == true) Navigator.pop(dialogCtx!);
      await progressFuture;
      if (dialogRoute != null) {
        unawaited(dialogRoute!.completed.whenComplete(progress.dispose));
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) => progress.dispose());
      }
    }

    if (mobileTemp != null) {
      try {
        if (!cancelled && mounted && await mobileTemp.exists()) {
          resultPath = await pickDestination(
            bytes: await mobileTemp.readAsBytes(),
          );
        }
      } catch (error) {
        if (mounted) _toast(zh ? '导出失败：$error' : 'Export failed: $error');
      } finally {
        if (await mobileTemp.exists()) await mobileTemp.delete();
      }
    }
    if (mounted && !cancelled && resultPath != null) {
      _toast(zh ? '已导出 PDF 副本：$resultPath' : 'Exported PDF copy: $resultPath');
    }
  }

  Future<void> _applyZoomScale(
    double targetScale, {
    required PdfZoomMode mode,
    Offset? focalLocalPosition,
  }) async {
    if (!_controller.isReady) return;
    final viewSize = _controller.viewSize;
    final layout = _controller.layout;
    if (viewSize.width <= 1 || viewSize.height <= 1) return;

    final clampedScale = targetScale.clamp(kPdfMinZoomScale, kPdfMaxZoomScale);
    final oldZoom = _controller.currentZoom;
    final Matrix4 candidate;
    if (focalLocalPosition != null && oldZoom > 0) {
      final docPt = _controller.localToDocument(focalLocalPosition);
      candidate = Matrix4.identity()
        ..setEntry(0, 0, clampedScale)
        ..setEntry(1, 1, clampedScale)
        ..setEntry(2, 2, clampedScale)
        ..setEntry(0, 3, focalLocalPosition.dx - docPt.dx * clampedScale)
        ..setEntry(1, 3, focalLocalPosition.dy - docPt.dy * clampedScale);
    } else {
      final center = _controller.visibleRect.center;
      candidate = readingMatrix(
        zoom: clampedScale,
        viewSize: viewSize,
        centerX: center.dx,
        centerY: center.dy,
      );
    }
    final next = stabilizeFreeZoomMatrix(candidate, viewSize, layout);
    _zoomMode = mode;
    _displayZoom.value = pdfZoomToPercent(next.zoom);
    _applyingProgrammaticZoom = true;
    try {
      await _controller.goTo(next, duration: Duration.zero);
    } finally {
      _applyingProgrammaticZoom = false;
    }
    if (mounted) {
      setState(() {});
      _scheduleSave();
    }
  }

  Future<void> _setZoomPercent(
    double percent, {
    PdfZoomMode mode = PdfZoomMode.free,
  }) => _applyZoomScale(pdfPercentToZoom(percent), mode: mode);

  Future<void> _zoomIn() {
    final current = _displayZoom.value;
    final next = (((current ~/ 10) + 1) * 10).clamp(
      kPdfMinZoomPercent.round(),
      kPdfMaxZoomPercent.round(),
    );
    return _setZoomPercent(next.toDouble(), mode: PdfZoomMode.free);
  }

  Future<void> _zoomOut() {
    final current = _displayZoom.value;
    final next = ((((current - 1) ~/ 10)) * 10).clamp(
      kPdfMinZoomPercent.round(),
      kPdfMaxZoomPercent.round(),
    );
    return _setZoomPercent(next.toDouble(), mode: PdfZoomMode.free);
  }

  Future<void> _actualSize() =>
      _setZoomPercent(100, mode: PdfZoomMode.actualSize);

  Future<void> _fitPage() async {
    if (!_controller.isReady) return;
    final layouts = _controller.layout.pageLayouts;
    if (layouts.isEmpty) return;
    final pageIdx = (_page - 1).clamp(0, layouts.length - 1);
    final pageRect = layouts[pageIdx];
    final viewSize = _controller.viewSize;
    final targetScale = documentFitPageZoom(viewSize, pageRect);
    final next = stabilizeFreeZoomMatrix(
      readingMatrix(
        zoom: targetScale,
        viewSize: viewSize,
        centerX: pageRect.center.dx,
        centerY: pageRect.center.dy,
      ),
      viewSize,
      _controller.layout,
    );
    _zoomMode = PdfZoomMode.fitPage;
    _displayZoom.value = pdfZoomToPercent(next.zoom);
    _applyingProgrammaticZoom = true;
    try {
      await _controller.goTo(next, duration: Duration.zero);
    } finally {
      _applyingProgrammaticZoom = false;
    }
    if (mounted) {
      setState(() {});
      _scheduleSave();
    }
  }

  Future<void> _fitWidth() async {
    if (!_controller.isReady) return;
    await _applyZoomScale(_fitWidthZoom, mode: PdfZoomMode.fitWidth);
  }

  Future<void> _promptCustomZoomPercent() async {
    if (!_controller.isReady) return;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final input = TextEditingController(text: '${_displayZoom.value}');
    final picked = await _showPdfInputDialog<String>(
      builder: (dialogContext) => AlertDialog(
        title: Text(zh ? '自定义页面缩放比例' : 'Custom Page Zoom'),
        content: SizedBox(
          width: 340,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('pdf-custom-zoom-input'),
                controller: input,
                autofocus: true,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: zh ? '缩放百分比 (25 - 400)' : 'Zoom percent (25 - 400)',
                  suffixText: '%',
                ),
                onSubmitted: (v) => Navigator.pop(dialogContext, v.trim()),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final preset in kPdfZoomPresets)
                    ActionChip(
                      label: Text('$preset%'),
                      onPressed: () =>
                          Navigator.pop(dialogContext, '$preset'),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  OutlinedButton(
                    onPressed: () => Navigator.pop(dialogContext, '__FIT_W__'),
                    child: Text(zh ? '适应宽度' : 'Fit Width'),
                  ),
                  OutlinedButton(
                    onPressed: () => Navigator.pop(dialogContext, '__FIT_P__'),
                    child: Text(zh ? '适应页面' : 'Fit Page'),
                  ),
                  OutlinedButton(
                    onPressed: () => Navigator.pop(dialogContext, '__ACTUAL__'),
                    child: Text(zh ? '实际大小' : 'Actual Size'),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            key: const ValueKey('pdf-custom-zoom-confirm'),
            onPressed: () => Navigator.pop(dialogContext, input.text.trim()),
            child: const UiText(AppText.save),
          ),
        ],
      ),
    );
    input.dispose();
    if (picked == null || picked.isEmpty || !mounted) return;
    if (picked == '__FIT_W__') {
      await _fitWidth();
    } else if (picked == '__FIT_P__') {
      await _fitPage();
    } else if (picked == '__ACTUAL__') {
      await _actualSize();
    } else {
      final parsed = double.tryParse(picked.replaceAll('%', '').trim());
      if (parsed != null && parsed.isFinite) {
        await _setZoomPercent(parsed, mode: PdfZoomMode.free);
      }
    }
  }

  double get _fitWidthZoom =>
      documentFitWidthZoom(_controller.viewSize, _controller.documentSize);

  Future<void> _generateContents() async {
    if (_generatingContents || !_controller.isReady) return;
    final useOcr = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const UiText('Generate Contents'),
        content: const UiText(
          'Read the first 16 pages to find real chapter titles and page references. For a scanned PDF, optional on-device OCR will read only this sample. Nothing is uploaded. Uncertain chapters will not be invented.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const UiText('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const UiText('Text Layer Only'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const UiText('Use Local OCR'),
          ),
        ],
      ),
    );
    if (useOcr == null || !mounted) return;
    _generatingContents = true;
    _cancelContents = false;
    final progress = ValueNotifier<String>('Preparing sample');
    BuildContext? progressContext;
    ModalRoute<dynamic>? progressRoute;
    final dialog = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialog) {
        progressContext = dialog;
        progressRoute = ModalRoute.of(dialog);
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _cancelContents = true;
          },
          child: AlertDialog(
            title: const UiText('Reading Contents Sample'),
            content: ValueListenableBuilder<String>(
              valueListenable: progress,
              builder: (_, value, _) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const LinearProgressIndicator(),
                  const SizedBox(height: 12),
                  Text(value),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => _cancelContents = true,
                child: const UiText('Cancel'),
              ),
            ],
          ),
        );
      },
    );
    final ocr = LocalPdfOcrEngine(widget.library.repo);
    ReaderOutlineResult? result;
    try {
      result = await _controller.useDocument(
        (document) => generateReaderOutline(
          document,
          ocr: !useOcr
              ? null
              : (page) async =>
                    (await ocr.readPage(
                      document: document,
                      pdfPath: _path,
                      page: page,
                      totalPages: _totalPages,
                    ))?.text ??
                    '',
          isCancelled: () => _cancelContents || !mounted,
          onProgress: (page, total) => progress.value = 'Page $page / $total',
        ),
      );
    } catch (error) {
      if (!_cancelContents) _toast('Contents generation failed: $error');
    } finally {
      await ocr.dispose();
      if (progressContext == null) {
        await WidgetsBinding.instance.endOfFrame;
      }
      if (progressContext?.mounted == true) Navigator.pop(progressContext!);
      await dialog;
      if (progressRoute != null) {
        unawaited(progressRoute!.completed.whenComplete(progress.dispose));
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) => progress.dispose());
      }
      _generatingContents = false;
    }
    if (!mounted || _cancelContents || result == null) return;
    final found = result;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: UiText(
          found.entries.isEmpty
              ? 'No Reliable Contents Found'
              : 'Review Generated Contents',
        ),
        content: SizedBox(
          width: 440,
          height: found.entries.isEmpty ? 140 : 340,
          child: ListView(
            children: [
              Text(found.message),
              const SizedBox(height: 12),
              for (final entry in found.entries)
                ListTile(
                  title: Text(entry.title),
                  trailing: Text('${entry.page}'),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const UiText('Close'),
          ),
          if (found.entries.isNotEmpty)
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const UiText('Use Contents'),
            ),
        ],
      ),
    );
    if (accepted != true || !mounted || _state == null) return;
    setState(() {
      _outline = found.entries;
      _leftOpen = true;
      _leftTab = PdfLeftTab.outline;
    });
    _updateState(
      _state!.copyWith(
        extra: {
          ..._state!.extra,
          'generatedContents': [for (final entry in _outline) entry.toJson()],
          'contentsGeneratedAt': DateTime.now().toIso8601String(),
        },
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // UI Building — Pure Design Language
  // ---------------------------------------------------------------------------

  Widget _readingCanvas() => _canvas ??= Semantics(
    label: 'PDF reading canvas',
    child: PdfViewer.file(
      _localFile!.file.path,
      initialPageNumber: _page,
      key: ValueKey('pdf-$_path'),
      controller: _controller,
      params: PdfViewerParams(
        margin: 12,
        pageDropShadow: const BoxShadow(
          color: Color(0x1E000000),
          blurRadius: 2,
          spreadRadius: 0,
          offset: Offset(0, 1),
        ),
        backgroundColor: PaperPalette.of(context).sidebar,
        scrollPhysics: const PurePdfScrollPhysics(),
        scrollPhysicsScale: const ClampingScrollPhysics(),
        interactionEndFrictionCoefficient: 0.00015,
        scrollByMouseWheel: 0.55,
        scaleInertiaMaxExcursion: 0.25,
        sizeDelegateProvider: PdfViewerSizeDelegateProviderLegacy(
          maxScale: kPdfMaxZoomScale,
          minScale: kPdfMinZoomScale,
          useAlternativeFitScaleAsMinScale: false,
          onePassRenderingScaleThreshold: 2,
          calculateInitialZoom: (document, controller, fitScale, coverScale) {
            final fitW = controller.isReady
                ? documentFitWidthZoom(
                    controller.viewSize,
                    controller.documentSize,
                  ).clamp(kPdfMinZoomScale, kPdfMaxZoomScale)
                : coverScale.clamp(kPdfMinZoomScale, kPdfMaxZoomScale);
            final saved = PdfReaderLocation.fromJson(
              _state?.extra['readerView'],
            );
            if (saved != null) {
              _zoomMode = saved.zoomMode ?? PdfZoomMode.fitWidth;
              switch (saved.zoomMode) {
                case PdfZoomMode.free:
                  if (saved.absoluteZoom != null) {
                    return saved.absoluteZoom!.clamp(
                      kPdfMinZoomScale,
                      kPdfMaxZoomScale,
                    );
                  }
                case PdfZoomMode.actualSize:
                  return kPdfActualSizeZoom;
                case PdfZoomMode.fitPage:
                  return fitScale.clamp(kPdfMinZoomScale, kPdfMaxZoomScale);
                case PdfZoomMode.fitWidth:
                  return fitW;
                case null:
                  return (saved.zoomRatio * fitW).clamp(
                    kPdfMinZoomScale,
                    kPdfMaxZoomScale,
                  );
              }
            }
            return fitW;
          },
        ),
        normalizeMatrix: (matrix, viewSize, layout, controller) =>
            stabilizeFreeZoomMatrix(matrix, viewSize, layout),
        interactionDelegateProvider:
            const PdfViewerScrollInteractionDelegateProviderPhysics(
              panFriction: 14.0,
              zoomFriction: 14.0,
            ),
        maxImageBytesCachedOnMemory: 160 * 1024 * 1024,
        horizontalCacheExtent: 0,
        verticalCacheExtent: 3.0,
        limitRenderingCache: true,
        getPageRenderingScale: (context, page, controller, estimated) =>
            math.min(estimated, 3000 / math.max(page.width, page.height)),
        textSelectionParams: PdfTextSelectionParams(
          enabled: _selectText,
          onTextSelectionChange: _onPdfTextSelectionChanged,
        ),
        onInteractionStart: (_) {
          _stopAutoNavigation();
          if (Platform.isAndroid &&
              _toolsVisible &&
              !_searchOpen &&
              _tool == PdfEditorTool.read) {
            setState(() => _toolsVisible = false);
          }
        },
        onGeneralTap: (context, controller, details) {
          if (details.type == PdfViewerGeneralTapType.doubleTap) {
            final current = controller.currentZoom;
            final fit = _fitWidthZoom;
            final target = current > fit * 1.45
                ? fit
                : math.min(kPdfMaxZoomScale, current * 1.6);
            unawaited(
              _applyZoomScale(
                target,
                mode: current > fit * 1.45
                    ? PdfZoomMode.fitWidth
                    : PdfZoomMode.free,
              ),
            );
            return true;
          }
          if (details.type == PdfViewerGeneralTapType.tap &&
              details.tapOn == PdfViewerPart.background &&
              _tool == PdfEditorTool.read) {
            setState(() => _toolsVisible = !_toolsVisible);
            return true;
          }
          return false;
        },
        pagePaintCallbacks: _paintCallbacks,
        errorBannerBuilder: (context, error, stack, ref) => const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: UiText(
              'Unable to read this PDF. It may be incomplete, damaged or password protected.',
            ),
          ),
        ),
        onViewerReady: _onViewerReady,
        onDocumentLoadFinished: (_, succeeded) {
          if (succeeded) unawaited(_restoreAfterPageSizesLoaded());
        },
        onPageChanged: _onPageChanged,
      ),
    ),
  );

  Widget _buildNoteStyleAppBar(BuildContext context, double width) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final edit = _editController;
    final ocr = _ocrController;
    final ocrBusy = ocr?.isProcessing ?? false;
    final hasOcrCurrent = ocr?.hasOcrBoxes(_page) ?? false;

    final isProtected = edit?.protectedFuture == true;
    final isSaving = edit?.saving == true;
    final isDirty = edit?.dirty == true;
    final statusLabel = isProtected
        ? (zh ? '只读保护' : 'Protected')
        : isSaving
        ? (zh ? '保存中…' : 'Saving...')
        : isDirty
        ? AppText.notSaved
        : AppText.saved;
    final statusDotColor = isProtected
        ? scheme.error
        : (isSaving || isDirty)
        ? scheme.primary
        : paper.success;

    final toolbarHeight = MediaQuery.textScalerOf(context).scale(14) > 20
        ? 62.0
        : 52.0;

    return SizedBox(
      height: toolbarHeight,
      child: AppBar(
        primary: false,
        automaticallyImplyLeading: false,
        backgroundColor: paper.canvas,
        surfaceTintColor: Colors.transparent,
        flexibleSpace: const DesktopTitleBarDragRegion(),
        elevation: 0,
        scrolledUnderElevation: 0,
        shape: Border(bottom: BorderSide(color: paper.hairline, width: 1)),
        systemOverlayStyle: recordingSystemOverlayStyle(
          Theme.of(context).brightness,
        ),
        toolbarHeight: toolbarHeight,
        titleSpacing: 4,
        leading: IconButton(
          tooltip: uiLabel(context, AppText.back),
          onPressed: () => Navigator.maybePop(context),
          icon: const Icon(Icons.arrow_back_rounded, size: 21),
        ),
        title: Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: SizedBox(
                  height: 34,
                  child: BookPathTitle(
                    path: libraryParent(_path),
                    onNavigate: (targetBook) async {
                      await _saveEditsNow(silent: true);
                      if (!mounted) return;
                      await widget.library.openBook(targetBook);
                      if (context.mounted) {
                        Navigator.pop(context);
                      }
                    },
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            // Note-style precision save-state capsule (clickable for immediate Ctrl+S save)
            Tooltip(
              message: zh
                  ? '立即保存答案、批注与右侧笔记 (Ctrl+S)'
                  : 'Save answers, annotations & notes (Ctrl+S)',
              child: Material(
                color: paper.subtleFill,
                shape: StadiumBorder(
                  side: BorderSide(color: paper.hairline, width: 1),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const ValueKey('pdf-action-save'),
                  onTap: _document == null
                      ? null
                      : () => unawaited(_saveEditsNow()),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: statusDotColor,
                          ),
                        ),
                        const SizedBox(width: 5.5),
                        UiText(
                          statusLabel,
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: paper.inkMuted,
                              ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        actions: [
          // Note-style Top / Bottom quick-jump segmented capsule (First / Last page)
          Padding(
            padding: EdgeInsets.symmetric(
              vertical: 9,
              horizontal: width >= 560 ? 3 : 1,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: paper.subtleFill,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: paper.hairline, width: 1),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: Material(
                  color: Colors.transparent,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _topJumpButton(
                        key: const ValueKey('pdf-jump-top'),
                        icon: Icons.vertical_align_top_rounded,
                        shortLabel: 'Top',
                        tooltip: zh ? '跳转到首页' : AppText.jumpToTop,
                        showText: width >= 920,
                        compact: width < 420,
                        onTap: () => _jumpToEdge('top'),
                      ),
                      Container(width: 1, height: 15, color: paper.hairline),
                      _topJumpButton(
                        key: const ValueKey('pdf-jump-bottom'),
                        icon: Icons.vertical_align_bottom_rounded,
                        shortLabel: 'Bottom',
                        tooltip: zh ? '跳转到末页' : AppText.jumpToBottom,
                        showText: width >= 920,
                        compact: width < 420,
                        onTap: () => _jumpToEdge('bottom'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          // Note-style Scan / OCR capsule button
          if (width >= 560)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 3),
              child: Tooltip(
                message: ocrBusy
                    ? (zh
                          ? '后台正在识别第 ${ocr?.activePage} 页（点击查看排版）'
                          : 'Recognizing page ${ocr?.activePage}')
                    : (zh ? '本地 OCR 扫描与排版识别' : 'Local OCR & Layout'),
                child: OutlinedButton.icon(
                  key: const ValueKey('pdf-action-ocr'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    shape: const StadiumBorder(),
                    side: BorderSide(
                      color: hasOcrCurrent
                          ? paper.success.withValues(alpha: 0.55)
                          : paper.hairlineStrong,
                    ),
                  ),
                  onPressed: () => setState(() {
                    _leftOpen = true;
                    _leftTab = PdfLeftTab.ocr;
                  }),
                  icon: ocrBusy
                      ? SizedBox(
                          width: 13.5,
                          height: 13.5,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: scheme.primary,
                          ),
                        )
                      : Icon(
                          Icons.document_scanner_outlined,
                          size: 15.5,
                          color: hasOcrCurrent ? paper.success : null,
                        ),
                  label: UiText(
                    AppText.scan,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            )
          else
            IconButton(
              key: const ValueKey('pdf-action-ocr'),
              visualDensity: width < 420
                  ? VisualDensity.compact
                  : VisualDensity.standard,
              tooltip: ocrBusy
                  ? (zh
                        ? '后台正在识别第 ${ocr?.activePage} 页'
                        : 'OCR page ${ocr?.activePage}')
                  : (zh ? '本地 OCR 扫描识别' : 'Local OCR'),
              onPressed: () => setState(() {
                _leftOpen = true;
                _leftTab = PdfLeftTab.ocr;
              }),
              icon: Stack(
                alignment: Alignment.center,
                children: [
                  Icon(
                    Icons.document_scanner_outlined,
                    size: 19.5,
                    color: hasOcrCurrent ? paper.success : paper.inkMuted,
                  ),
                  if (ocrBusy)
                    SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.6,
                        color: scheme.primary,
                      ),
                    ),
                ],
              ),
            ),
          // Note-style AI Assistant capsule
          if (widget.host != null)
            Padding(
              padding: EdgeInsets.symmetric(
                vertical: 9,
                horizontal: width >= 560 ? 4 : 2,
              ),
              child: InkWell(
                key: const ValueKey('pdf-action-ai'),
                borderRadius: BorderRadius.circular(999),
                onTap: _openAiAssistant,
                child: Tooltip(
                  message: uiLabel(context, AppText.aiAssistant),
                  child: Container(
                    height: 32,
                    padding: EdgeInsets.symmetric(
                      horizontal: width >= 560 ? 11.5 : 8,
                    ),
                    decoration: BoxDecoration(
                      color: paper.accentSoft,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: scheme.primary.withValues(alpha: 0.18),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.auto_awesome_rounded,
                          size: 15,
                          color: scheme.primary,
                        ),
                        if (width >= 560) ...[
                          const SizedBox(width: 5),
                          UiText(
                            AppText.aiAssistant,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: scheme.primary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          // Note-style CompactMoreMenu consolidating file management, export & reading tools
          CompactMoreMenu<String>(
            key: const ValueKey('pdf-more-menu'),
            tooltip: uiLabel(context, AppText.moreActions),
            onSelected: (value) {
              if (value == 'move') {
                unawaited(_movePdf());
              } else if (value == 'rename') {
                unawaited(_renamePdf());
              } else if (value == 'star') {
                unawaited(_toggleStar());
              } else if (value == 'save_edits') {
                unawaited(_saveEditsNow());
              } else if (value == 'export_file' ||
                  value == 'export_vault_copy' ||
                  value == 'export_ocr' ||
                  value == 'export_raster' ||
                  value == 'markdown_note') {
                unawaited(_exportPdf(mode: value));
              } else if (value == 'jump') {
                unawaited(_jumpToPage());
              } else if (value == 'copy') {
                unawaited(_copyPageText());
              } else if (value == 'generate') {
                unawaited(_generateContents());
              } else if (value == 'select') {
                setState(() {
                  _selectText = !_selectText;
                  _canvas = null;
                });
              } else if (value == 'trash') {
                unawaited(_trashPdf());
              }
            },
            itemBuilder: (context) => [
              const PopupMenuItem(
                value: 'move',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.drive_file_move_outlined, size: 19),
                    SizedBox(width: 11),
                    UiText(AppText.moveTo),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'rename',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.edit_outlined, size: 19),
                    const SizedBox(width: 11),
                    Text(zh ? '重命名 PDF' : 'Rename PDF'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'star',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _starred
                          ? Icons.star_rounded
                          : Icons.star_border_rounded,
                      size: 19,
                    ),
                    const SizedBox(width: 11),
                    UiText(
                      _starred
                          ? AppText.removeFromFavorites
                          : AppText.addToFavorites,
                    ),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              PopupMenuItem(
                value: 'save_edits',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.save_outlined, size: 19),
                    const SizedBox(width: 11),
                    Text(zh ? '立即保存编辑层 (Ctrl+S)' : 'Save Edits'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'export_file',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.picture_as_pdf_outlined, size: 19),
                    const SizedBox(width: 11),
                    Text(
                      zh
                          ? '另存保真 PDF 副本…'
                          : 'Save PDF Copy (Preserve Content)...',
                    ),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'export_vault_copy',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.file_copy_outlined, size: 19),
                    const SizedBox(width: 11),
                    Text(
                      zh
                          ? '另存为书库副本（_已编辑.pdf）'
                          : 'Save Edited Copy to Vault',
                    ),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'export_ocr',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.text_snippet_outlined, size: 19),
                    const SizedBox(width: 11),
                    Text(
                      zh
                          ? '另存可搜索扫描版（已识别页）…'
                          : 'Save Searchable Scan Copy...',
                    ),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'export_raster',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.image_outlined, size: 19),
                    const SizedBox(width: 11),
                    Text(
                      zh
                          ? '另存栅格兼容版…'
                          : 'Save Raster Compatibility Copy...',
                    ),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'markdown_note',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.notes_rounded, size: 19),
                    const SizedBox(width: 11),
                    Text(
                      zh
                          ? '汇总全部批注到右侧笔记'
                          : 'Export All Notes to Right Editor',
                    ),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'jump',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.shortcut_rounded, size: 19),
                    SizedBox(width: 11),
                    UiText('Go to Page'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'copy',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.copy_rounded, size: 19),
                    const SizedBox(width: 11),
                    Text(
                      zh ? '复制本页文字（保留格式）' : 'Copy Page Text',
                    ),
                  ],
                ),
              ),
              CheckedPopupMenuItem(
                value: 'select',
                checked: _selectText,
                child: const UiText('Select Text'),
              ),
              if (!_embeddedContents)
                const PopupMenuItem(
                  value: 'generate',
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.toc_rounded, size: 19),
                      SizedBox(width: 11),
                      UiText('Generate Contents'),
                    ],
                  ),
                ),
              const PopupMenuDivider(),
              PopupMenuItem(
                value: 'trash',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.delete_outline_rounded,
                      size: 19,
                      color: scheme.error,
                    ),
                    const SizedBox(width: 11),
                    UiText(
                      AppText.moveToTrash,
                      style: TextStyle(color: scheme.error),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(width: 4),
          const DesktopWindowControls(inAppBar: true),
        ],
      ),
    );
  }

  Widget _topJumpButton({
    required Key key,
    required IconData icon,
    required String shortLabel,
    required String tooltip,
    required bool showText,
    required bool compact,
    required VoidCallback onTap,
  }) {
    final paper = PaperPalette.of(context);
    return Tooltip(
      message: uiLabel(context, tooltip),
      child: InkWell(
        key: key,
        onTap: onTap,
        child: SizedBox(
          height: 30,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: showText ? 9 : (compact ? 6 : 8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 15, color: paper.inkMuted),
                if (showText) ...[
                  const SizedBox(width: 3),
                  UiText(
                    shortLabel,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: paper.inkMuted,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Note-style document sheet header inside the elevated paper card:
  /// sidebar toggle + clickable title + quick actions (search, bookmark, star, right note).
  Widget _buildPaperHeader(BuildContext context, bool wideSheet, bool phone) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final bookmarked =
        _state?.bookmarks.any((item) => item.page == _page) ?? false;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            wideSheet ? 16 : 8,
            wideSheet ? 9 : 5,
            wideSheet ? 16 : 8,
            wideSheet ? 8 : 5,
          ),
          child: Row(
            children: [
              _toolbarIcon(
                key: const ValueKey('pdf-toggle-left-sidebar'),
                icon: Icons.dock_rounded,
                tooltip: zh ? '左侧栏（目录 / 缩略图 / 批注 / OCR）' : 'Left sidebar',
                active: _leftOpen,
                onPressed: () => setState(() => _leftOpen = !_leftOpen),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Tooltip(
                  message: zh ? '点击重命名 PDF' : 'Tap to rename PDF',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: _renamePdf,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              _title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: EditorialStyle.mastheadTitle(
                                context,
                                size: phone ? 17 : 21,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: paper.subtleFill,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: paper.hairline),
                            ),
                            child: Text(
                              'PDF',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.4,
                                color: paper.inkSubtle,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _toolbarIcon(
                key: const ValueKey('pdf-action-search'),
                icon: Icons.search_rounded,
                tooltip: zh ? '搜索（含 OCR 文本）' : 'Search PDF',
                active: _searchOpen,
                onPressed: _document == null ? null : _toggleSearch,
              ),
              _toolbarIcon(
                key: const ValueKey('pdf-action-bookmark'),
                icon: bookmarked
                    ? Icons.bookmark_rounded
                    : Icons.bookmark_border_rounded,
                tooltip: uiLabel(context, 'Bookmark This Page'),
                active: bookmarked,
                onPressed: _document == null ? null : _toggleBookmark,
              ),
              IconButton(
                key: const ValueKey('pdf-star-btn'),
                visualDensity: VisualDensity.compact,
                tooltip: uiLabel(
                  context,
                  _starred
                      ? AppText.removeFromFavorites
                      : AppText.addToFavorites,
                ),
                onPressed: _toggleStar,
                icon: Icon(
                  _starred ? Icons.star_rounded : Icons.star_border_rounded,
                  size: 20.5,
                  color: _starred ? paper.amberGlow : paper.inkSubtle,
                ),
              ),
              const SizedBox(width: 2),
              Tooltip(
                message: zh ? '右侧关联笔记（Note 编辑器）' : 'Right Linked Note Editor',
                child: InkWell(
                  key: const ValueKey('pdf-toggle-right-sidebar'),
                  borderRadius: BorderRadius.circular(999),
                  onTap: () => setState(() => _rightOpen = !_rightOpen),
                  child: Container(
                    height: 30,
                    padding: EdgeInsets.symmetric(
                      horizontal: wideSheet ? 10 : 7,
                    ),
                    decoration: BoxDecoration(
                      color: _rightOpen ? paper.accentSoft : paper.subtleFill,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: _rightOpen
                            ? scheme.primary.withValues(alpha: 0.28)
                            : paper.hairline,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.edit_document,
                          size: 15.5,
                          color: _rightOpen ? scheme.primary : paper.inkMuted,
                        ),
                        if (wideSheet) ...[
                          const SizedBox(width: 5),
                          Text(
                            zh ? '笔记' : 'Notes',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color:
                                  _rightOpen ? scheme.primary : paper.inkMuted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Divider(height: 1, color: paper.hairline),
        if (_searchOpen) _searchBar(_searcher),
      ],
    );
  }

  Widget _toolbarIcon({
    Key? key,
    required IconData icon,
    required String tooltip,
    bool active = false,
    required VoidCallback? onPressed,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final paper = PaperPalette.of(context);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(999),
        onTap: onPressed,
        child: Container(
          width: 32,
          height: 32,
          margin: const EdgeInsets.symmetric(horizontal: 1),
          decoration: BoxDecoration(
            color: active
                ? scheme.primary.withValues(alpha: 0.14)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Icon(
            icon,
            size: 18.5,
            color: onPressed == null
                ? paper.inkSubtle.withValues(alpha: 0.45)
                : (active ? scheme.primary : paper.inkMuted),
          ),
        ),
      ),
    );
  }

  Widget _colorDot({
    required Color color,
    required bool selected,
    required VoidCallback onTap,
    Color? borderColor,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        width: 22,
        height: 22,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: selected ? scheme.primary : Colors.transparent,
            width: 1.6,
          ),
        ),
        child: Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color,
            border: Border.all(
              color: borderColor ?? Colors.black.withValues(alpha: 0.22),
              width: 1,
            ),
          ),
        ),
      ),
    );
  }

  /// Compact sub-toolbar docked above the bottom bar only when an editing
  /// tool is active (colors, line styles, pen thickness, hints), never blocking
  /// the PDF page content.
  Widget _floatingToolOptionsBar() {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;

    return GlassSurface(
      key: const ValueKey('pdf-tool-options-bar'),
      radius: 14,
      elevation: 1.05,
      crispSurface: true,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      child: Material(
        color: Colors.transparent,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
          if (_isMarkupDragTool || _tool == PdfEditorTool.inkHighlighter) ...[
            for (final c in const ['yellow', 'green', 'blue', 'pink'])
              _colorDot(
                color: annotationHighlightFill(c),
                borderColor: annotationHighlightBorder(c),
                selected: _markupColor == c,
                onTap: () => setState(() => _markupColor = c),
              ),
            if (_tool == PdfEditorTool.underline ||
                _tool == PdfEditorTool.squiggly ||
                _tool == PdfEditorTool.strikeout) ...[
              Container(
                width: 1,
                height: 14,
                margin: const EdgeInsets.symmetric(horizontal: 6),
                color: paper.hairlineStrong,
              ),
              _toolbarIcon(
                icon: Icons.format_underlined_rounded,
                tooltip: zh ? '下划线' : 'Underline',
                active: _tool == PdfEditorTool.underline,
                onPressed: () => _setTool(PdfEditorTool.underline),
              ),
              _toolbarIcon(
                icon: Icons.waves_rounded,
                tooltip: zh ? '波浪线' : 'Squiggly',
                active: _tool == PdfEditorTool.squiggly,
                onPressed: () => _setTool(PdfEditorTool.squiggly),
              ),
              _toolbarIcon(
                icon: Icons.format_strikethrough_rounded,
                tooltip: zh ? '删除线' : 'Strikeout',
                active: _tool == PdfEditorTool.strikeout,
                onPressed: () => _setTool(PdfEditorTool.strikeout),
              ),
            ],
          ],
          if (_tool == PdfEditorTool.ink ||
              _tool == PdfEditorTool.inkHighlighter) ...[
            if (_tool == PdfEditorTool.ink)
              for (final c in _inkPalette)
                _colorDot(
                  color: Color(c),
                  selected: _inkColorArgb == c,
                  onTap: () => setState(() => _inkColorArgb = c),
                ),
            Container(
              width: 1,
              height: 14,
              margin: const EdgeInsets.symmetric(horizontal: 6),
              color: paper.hairlineStrong,
            ),
            _toolbarIcon(
              icon: Icons.edit_rounded,
              tooltip: zh ? '钢笔' : 'Pen',
              active: _tool == PdfEditorTool.ink,
              onPressed: () => setState(() => _tool = PdfEditorTool.ink),
            ),
            _toolbarIcon(
              icon: Icons.brush_rounded,
              tooltip: zh ? '手写荧光笔' : 'Marker',
              active: _tool == PdfEditorTool.inkHighlighter,
              onPressed: () =>
                  setState(() => _tool = PdfEditorTool.inkHighlighter),
            ),
            for (final w in const [0.0022, 0.0038, 0.0068])
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => setState(() => _inkWidth = w),
                child: Container(
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: (_inkWidth - w).abs() < 0.0005
                        ? scheme.primary.withValues(alpha: 0.14)
                        : Colors.transparent,
                  ),
                  child: Container(
                    width: 4 + w * 1200,
                    height: 4 + w * 1200,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: paper.ink,
                    ),
                  ),
                ),
              ),
          ],
          if (_tool == PdfEditorTool.textBox) ...[
            for (final c in _inkPalette)
              _colorDot(
                color: Color(c),
                selected: _textColorArgb == c,
                onTap: () => _applyTextBoxStyleChange(colorArgb: c),
              ),
            Container(
              width: 1,
              height: 14,
              margin: const EdgeInsets.symmetric(horizontal: 6),
              color: paper.hairlineStrong,
            ),
            _toolbarIcon(
              key: const ValueKey('pdf-textbox-size-down'),
              icon: Icons.text_decrease_rounded,
              tooltip: zh ? '减小字号' : 'Smaller font',
              onPressed: () => _applyTextBoxStyleChange(
                fontSizeRatio: _textSizeRatio - 0.0025,
              ),
            ),
            _toolbarIcon(
              key: const ValueKey('pdf-textbox-size-up'),
              icon: Icons.text_increase_rounded,
              tooltip: zh ? '增大字号' : 'Larger font',
              onPressed: () => _applyTextBoxStyleChange(
                fontSizeRatio: _textSizeRatio + 0.0025,
              ),
            ),
            _toolbarIcon(
              key: const ValueKey('pdf-textbox-bold'),
              icon: Icons.format_bold_rounded,
              tooltip: zh ? '加粗' : 'Bold',
              active: _textBold,
              onPressed: () => _applyTextBoxStyleChange(bold: !_textBold),
            ),
            _toolbarIcon(
              key: const ValueKey('pdf-textbox-italic'),
              icon: Icons.format_italic_rounded,
              tooltip: zh ? '斜体' : 'Italic',
              active: _textItalic,
              onPressed: () => _applyTextBoxStyleChange(italic: !_textItalic),
            ),
            _toolbarIcon(
              key: const ValueKey('pdf-textbox-bg-toggle'),
              icon: _textBgArgb == 0
                  ? Icons.format_color_reset_outlined
                  : Icons.sticky_note_2_outlined,
              tooltip: _textBgArgb == 0
                  ? (zh ? '当前透明底（点击切换便签底）' : 'Transparent bg (switch to note fill)')
                  : (zh ? '当前便签底（点击切换透明底）' : 'Note fill (switch to transparent)'),
              active: _textBgArgb != 0,
              onPressed: () => _applyTextBoxStyleChange(
                backgroundArgb: _textBgArgb == 0 ? 0xFFFDF8E7 : 0,
              ),
            ),
            if (_selectedTextBox() != null && _inlineTextPage == null) ...[
              Container(
                width: 1,
                height: 14,
                margin: const EdgeInsets.symmetric(horizontal: 5),
                color: paper.hairlineStrong,
              ),
              _toolbarIcon(
                key: const ValueKey('pdf-textbox-edit-selected'),
                icon: Icons.edit_outlined,
                tooltip: zh ? '原位编辑选中答案' : 'Edit selected answer',
                onPressed: () {
                  final box = _selectedTextBox();
                  if (box != null) {
                    _beginInlineTextBox(page: box.page, existing: box);
                  }
                },
              ),
              _toolbarIcon(
                key: const ValueKey('pdf-textbox-delete-selected'),
                icon: Icons.delete_outline_rounded,
                tooltip: zh ? '删除选中答案 (Delete)' : 'Delete selected answer',
                onPressed: () {
                  final id = _selectedEditItemId;
                  if (id != null) {
                    _editController?.removeTextBox(id);
                    setState(() => _selectedEditItemId = null);
                  }
                },
              ),
            ],
          ],
          if (_tool == PdfEditorTool.editOriginal)
            Text(
              zh
                  ? '点击原文行或框选区域即可原地编辑'
                  : 'Tap text line or drag box to edit original',
              style: TextStyle(fontSize: 11.5, color: paper.inkMuted),
            ),
          if (_tool == PdfEditorTool.eraser) ...[
            Text(
              zh ? '拖动擦除批注与手写' : 'Drag to erase',
              style: TextStyle(fontSize: 11.5, color: paper.inkMuted),
            ),
            const SizedBox(width: 8),
            for (final r in const [0.015, 0.025, 0.04])
              InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => setState(() => _eraserRadius = r),
                child: Container(
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: (_eraserRadius - r).abs() < 0.002
                        ? scheme.primary.withValues(alpha: 0.14)
                        : Colors.transparent,
                  ),
                  child: Container(
                    width: 6 + r * 200,
                    height: 6 + r * 200,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: paper.inkMuted, width: 1.3),
                    ),
                  ),
                ),
              ),
          ],
          const SizedBox(width: 4),
          _toolbarIcon(
            icon: Icons.close_rounded,
            tooltip: zh ? '退出编辑模式 (Esc)' : 'Back to Read',
            onPressed: () => _setTool(PdfEditorTool.read),
          ),
        ],
      ),
    ),
  ),
    );
  }

  void _onEditWheel(PointerSignalEvent signal) {
    if (signal is! PointerScrollEvent || !_controller.isReady) return;
    GestureBinding.instance.pointerSignalResolver.register(signal, (event) {
      final scroll = event as PointerScrollEvent;
      final keyboard = HardwareKeyboard.instance;
      if (keyboard.isControlPressed) {
        if (scroll.scrollDelta.dy == 0) return;
        final factor = scroll.scrollDelta.dy < 0 ? 1.12 : (1.0 / 1.12);
        unawaited(
          _applyZoomScale(
            _controller.currentZoom * factor,
            mode: PdfZoomMode.free,
            focalLocalPosition: scroll.localPosition,
          ),
        );
        return;
      }
      final delta = scroll.scrollDelta;
      final x = keyboard.isShiftPressed ? delta.dy : delta.dx;
      final y = keyboard.isShiftPressed ? 0.0 : delta.dy;
      final matrix = _controller.value.clone();
      matrix.storage[12] -= x;
      matrix.storage[13] -= y;
      unawaited(_controller.goTo(matrix, duration: Duration.zero));
    });
  }

  Widget _buildCenterCanvas() {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final captureOverlayGestures =
        _isInteractiveEditTool ||
        (_tool == PdfEditorTool.read && _ocrSelectMode);

    return Stack(
      children: [
        Positioned.fill(
          child: _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(_error!),
                  ),
                )
              : _localFile == null
              ? const Center(child: CircularProgressIndicator())
              : _readingCanvas(),
        ),
        // Non-blocking transparent interaction layer active only in edit or
        // scanned-PDF OCR selection mode; completely absent in normal reading!
        if (_localFile != null && captureOverlayGestures)
          Positioned.fill(
            child: MouseRegion(
              cursor: switch (_tool) {
                PdfEditorTool.ink ||
                PdfEditorTool.inkHighlighter ||
                PdfEditorTool.eraser => SystemMouseCursors.precise,
                PdfEditorTool.textBox ||
                PdfEditorTool.editOriginal => SystemMouseCursors.text,
                _ => SystemMouseCursors.text,
              },
              child: Listener(
                onPointerSignal: _onEditWheel,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) => unawaited(_handleCanvasTap(d.localPosition)),
                  dragStartBehavior: DragStartBehavior.down,
                  onPanStart: _handlePanStart,
                  onPanUpdate: _handlePanUpdate,
                  onPanEnd: (d) => unawaited(_handlePanEnd(d)),
                  onPanCancel: _resetEditGesture,
                ),
              ),
            ),
          ),
        // Inline on-canvas answer input overlay (zero modal popup obstruction)
        if (_localFile != null &&
            _inlineTextPage != null &&
            _inlineTextRect != null)
          _buildInlineTextBoxOverlay(),
        if (!_toolsVisible)
          Positioned(
            top: 12,
            left: 12,
            child: GlassSurface(
              radius: 999,
              elevation: 1.15,
              crispSurface: true,
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: uiLabel(context, AppText.back),
                    onPressed: () => Navigator.maybePop(context),
                    icon: const Icon(Icons.arrow_back_rounded, size: 19),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: uiLabel(context, 'Reading tools'),
                    onPressed: () => setState(() => _toolsVisible = true),
                    icon: const Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 19,
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (_localFile != null &&
            (_ephemeralLocating ||
                (_ephemeralHighlight != null &&
                    _ephemeralHighlight!.isNotEmpty)))
          Positioned(bottom: 14, left: 12, child: _ephemeralPill()),
        // Unified selection action bar for both native PDF text and OCR text
        if (_localFile != null)
          Positioned(
            bottom: 12,
            left: 16,
            right: 16,
            child: Center(
              child: ValueListenableBuilder<String>(
                valueListenable: _selectedText,
                builder: (context, selected, _) {
                  if (selected.isEmpty) return const SizedBox.shrink();
                  final scheme = Theme.of(context).colorScheme;
                  final paper = PaperPalette.of(context);
                  return GlassSurface(
                    radius: 999,
                    elevation: 1.25,
                    crispSurface: true,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 3,
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _toolbarIcon(
                              key: const ValueKey(
                                'pdf-selection-highlight-btn',
                              ),
                              icon: Icons.border_color_rounded,
                              tooltip: zh ? '高亮' : 'Highlight',
                              onPressed: () => _applyMarkupToCurrentSelection(
                                PdfMarkupKind.highlight,
                              ),
                            ),
                            _toolbarIcon(
                              key: const ValueKey(
                                'pdf-selection-underline-btn',
                              ),
                              icon: Icons.format_underlined_rounded,
                              tooltip: zh ? '下划线' : 'Underline',
                              onPressed: () => _applyMarkupToCurrentSelection(
                                PdfMarkupKind.underline,
                              ),
                            ),
                            _toolbarIcon(
                              key: const ValueKey('pdf-selection-strike-btn'),
                              icon: Icons.format_strikethrough_rounded,
                              tooltip: zh ? '删除线' : 'Strikeout',
                              onPressed: () => _applyMarkupToCurrentSelection(
                                PdfMarkupKind.strikeout,
                              ),
                            ),
                            _toolbarIcon(
                              key: const ValueKey('pdf-selection-annotate-btn'),
                              icon: Icons.comment_outlined,
                              tooltip: zh ? '写富文本批注' : 'Add Rich Note',
                              onPressed: () => unawaited(
                                _openRichAnnotationDialog(quote: selected),
                              ),
                            ),
                            _toolbarIcon(
                              key: const ValueKey('pdf-selection-tonote-btn'),
                              icon: Icons.note_add_outlined,
                              tooltip: zh ? '摘录到右侧笔记' : 'Send to Right Note',
                              onPressed: () => unawaited(
                                _sendMarkdownToRightNote(
                                  '> $selected *(P.$_page)*',
                                ),
                              ),
                            ),
                            Container(
                              width: 1,
                              height: 15,
                              margin: const EdgeInsets.symmetric(horizontal: 2),
                              color: paper.hairlineStrong,
                            ),
                            if (widget.host != null)
                              TextButton.icon(
                                key: const ValueKey('pdf-selection-ai-btn'),
                                style: TextButton.styleFrom(
                                  minimumSize: const Size(0, 32),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                  foregroundColor: scheme.primary,
                                  shape: const StadiumBorder(),
                                ),
                                onPressed: () =>
                                    _openAiAssistant(selectedQuote: selected),
                                icon: const Icon(
                                  Icons.auto_awesome_rounded,
                                  size: 14.5,
                                ),
                                label: Text(
                                  zh ? '问 AI' : 'Ask AI',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            TextButton.icon(
                              key: const ValueKey(
                                'pdf-selection-translate-btn',
                              ),
                              style: TextButton.styleFrom(
                                minimumSize: const Size(0, 32),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
                                foregroundColor: scheme.primary,
                                shape: const StadiumBorder(),
                              ),
                              onPressed: _translateSelectedPdfText,
                              icon: const Icon(
                                Icons.translate_rounded,
                                size: 15,
                              ),
                              label: Text(
                                zh ? '翻译' : 'Translate',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            IconButton(
                              key: const ValueKey('pdf-selection-copy-btn'),
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints(
                                minWidth: 30,
                                minHeight: 30,
                              ),
                              padding: EdgeInsets.zero,
                              tooltip: zh ? '复制' : 'Copy',
                              onPressed: () {
                                Clipboard.setData(
                                  ClipboardData(text: selected),
                                );
                                _toast(zh ? '已复制' : 'Copied');
                              },
                              icon: Icon(
                                Icons.copy_rounded,
                                size: 15.5,
                                color: paper.inkMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }

  KeyEventResult _handleInlineTextKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _cancelInlineTextBox();
      return KeyEventResult.handled;
    }
    final isEnter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (isEnter) {
      final composing = _inlineTextCtrl.value.composing;
      final imeComposing = composing.isValid && !composing.isCollapsed;
      if (imeComposing) return KeyEventResult.ignored;
      final shift = HardwareKeyboard.instance.isShiftPressed;
      final ctrl = HardwareKeyboard.instance.isControlPressed;
      if (ctrl || !shift) {
        _commitInlineTextBox();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  Widget _buildInlineTextBoxOverlay() {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<int>(
      valueListenable: _viewportTick,
      builder: (context, _, _) {
        final page = _inlineTextPage;
        final rect = _inlineTextRect;
        if (page == null || rect == null || !_controller.isReady) {
          return const SizedBox.shrink();
        }
        final layouts = _controller.layout.pageLayouts;
        if (page < 1 || page > layouts.length) return const SizedBox.shrink();
        final pageRectDoc = layouts[page - 1];
        final zoom = _controller.currentZoom;
        final topLeftDoc = Offset(
          pageRectDoc.left + rect.left * pageRectDoc.width,
          pageRectDoc.top + rect.top * pageRectDoc.height,
        );
        final topLeftLocal = _controller.documentToLocal(topLeftDoc);
        if (!topLeftLocal.dx.isFinite || !topLeftLocal.dy.isFinite) {
          return const SizedBox.shrink();
        }
        final viewSize = _controller.viewSize;
        final double boxWidth = math
            .max(188.0, rect.width * pageRectDoc.width * zoom)
            .clamp(188.0, math.max(200.0, viewSize.width - 32.0))
            .toDouble();
        final double fontSize = math
            .max(12.0, _textSizeRatio * pageRectDoc.width * zoom)
            .clamp(12.0, 34.0)
            .toDouble();
        final double clampedLeft = topLeftLocal.dx
            .clamp(12.0, math.max(12.0, viewSize.width - boxWidth - 12.0))
            .toDouble();
        final double clampedTop = topLeftLocal.dy
            .clamp(12.0, math.max(12.0, viewSize.height - 136.0))
            .toDouble();

        return Positioned(
          left: clampedLeft,
          top: clampedTop,
          width: boxWidth,
          child: Material(
            color: Colors.transparent,
            child: Container(
              decoration: BoxDecoration(
                color: _textBgArgb != 0
                    ? Color(_textBgArgb)
                    : paper.canvas.withValues(alpha: 0.94),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: scheme.primary, width: 1.6),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.14),
                    blurRadius: 10,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
                    child: TextField(
                      key: const ValueKey('pdf-inline-answer-input'),
                      controller: _inlineTextCtrl,
                      focusNode: _inlineTextFocus,
                      autofocus: true,
                      minLines: 1,
                      maxLines: 6,
                      keyboardType: TextInputType.multiline,
                      style: TextStyle(
                        color: Color(_textColorArgb),
                        fontSize: fontSize,
                        fontWeight: _textBold
                            ? FontWeight.w700
                            : FontWeight.w400,
                        fontStyle: _textItalic
                            ? FontStyle.italic
                            : FontStyle.normal,
                        height: 1.32,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.zero,
                        hintText: zh
                            ? '直接输入答案（Enter 确认 · Shift+Enter 换行）'
                            : 'Type answer (Enter to place · Shift+Enter newline)',
                        hintStyle: TextStyle(
                          fontSize: 12,
                          color: paper.inkSubtle,
                        ),
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: paper.subtleFill.withValues(alpha: 0.85),
                      borderRadius: const BorderRadius.vertical(
                        bottom: Radius.circular(6.5),
                      ),
                    ),
                    child: Row(
                      children: [
                        InkWell(
                          key: const ValueKey('pdf-inline-answer-style'),
                          borderRadius: BorderRadius.circular(6),
                          onTap: () =>
                              unawaited(_openInlineTextBoxStyleDialog()),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 3,
                            ),
                            child: Text(
                              zh ? '样式' : 'Style',
                              style: TextStyle(
                                fontSize: 11,
                                color: paper.inkMuted,
                              ),
                            ),
                          ),
                        ),
                        const Spacer(),
                        InkWell(
                          key: const ValueKey('pdf-inline-answer-cancel'),
                          borderRadius: BorderRadius.circular(6),
                          onTap: _cancelInlineTextBox,
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Icon(
                              Icons.close_rounded,
                              size: 15,
                              color: paper.inkMuted,
                            ),
                          ),
                        ),
                        const SizedBox(width: 2),
                        InkWell(
                          key: const ValueKey('pdf-inline-answer-confirm'),
                          borderRadius: BorderRadius.circular(6),
                          onTap: _commitInlineTextBox,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.primary,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              zh ? '确定' : 'Done',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: scheme.onPrimary,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _toolSep() {
    return Container(
      width: 1,
      height: 16,
      margin: const EdgeInsets.symmetric(horizontal: 4),
      color: PaperPalette.of(context).hairline,
    );
  }

  Widget _compactHistoryButton({
    required Key key,
    required String tooltip,
    required IconData icon,
    required bool available,
    required VoidCallback? onTap,
  }) {
    final paper = PaperPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: available
              ? paper.subtleFill
              : paper.subtleFill.withValues(alpha: dark ? 0.45 : 0.65),
          shape: CircleBorder(
            side: BorderSide(
              color: available
                  ? paper.hairline
                  : paper.hairline.withValues(alpha: 0.65),
              width: 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: key,
            onTap: onTap,
            customBorder: const CircleBorder(),
            child: SizedBox(
              width: 28,
              height: 28,
              child: Center(
                child: Icon(
                  icon,
                  size: 15,
                  color: available
                      ? paper.inkMuted
                      : paper.inkSubtle.withValues(alpha: 0.72),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _dockToolButton({
    required Key key,
    required IconData icon,
    required String tooltip,
    bool active = false,
    required VoidCallback? onPressed,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final paper = PaperPalette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1),
      child: Tooltip(
        message: tooltip,
        excludeFromSemantics: true,
        child: TextButton(
          key: key,
          style: TextButton.styleFrom(
            minimumSize: const Size(36, 34),
            padding: const EdgeInsets.symmetric(horizontal: 7),
            foregroundColor: active ? scheme.primary : paper.inkMuted,
            backgroundColor: active ? paper.accentSoft : null,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          onPressed: onPressed,
          child: Icon(
            icon,
            size: 18,
            semanticLabel: tooltip,
          ),
        ),
      ),
    );
  }

  Widget _dockAnnotationsButton() {
    final paper = PaperPalette.of(context);
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final count =
        (_editController?.doc.markups.length ?? 0) +
        (_state?.bookmarks.length ?? 0);
    return ValueListenableBuilder<String>(
      valueListenable: _selectedText,
      builder: (context, selected, _) {
        final hasSelection = selected.trim().isNotEmpty;
        final active = hasSelection || (_leftOpen && _leftTab == PdfLeftTab.annotations);
        final tooltip = hasSelection
            ? (zh ? '为选中文字添加富文本批注' : 'Annotate Selected Text')
            : (count > 0
                  ? (zh ? '批注与书签 ($count)' : 'Annotations ($count)')
                  : uiLabel(context, AppText.annotations));
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 1),
          child: Tooltip(
            message: tooltip,
            excludeFromSemantics: true,
            child: TextButton(
              key: const ValueKey('pdf-toolbar-annotations-btn'),
              style: TextButton.styleFrom(
                minimumSize: const Size(36, 34),
                padding: EdgeInsets.symmetric(horizontal: count > 0 ? 7 : 8),
                foregroundColor: active ? paper.amberGlow : paper.inkMuted,
                backgroundColor: active ? paper.amberSoft : null,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              onPressed: () {
                if (hasSelection) {
                  unawaited(_openRichAnnotationDialog(quote: selected));
                } else {
                  setState(() {
                    _leftOpen = true;
                    _leftTab = PdfLeftTab.annotations;
                  });
                }
              },
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.add_comment_outlined,
                    size: 18,
                    semanticLabel: tooltip,
                  ),
                  if (count > 0) ...[
                    const SizedBox(width: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: active ? paper.amberGlow : paper.amberSoft,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '$count',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          height: 1.15,
                          color: active ? Colors.white : paper.amberGlow,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Unified non-overlapping Note-style bottom dock housing editing tools,
  /// history, rich annotations, pagination and free-zoom controls.
  Widget _buildBottomDock() {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final edit = _editController;
    final ocr = _ocrController;
    final isScannedCurrent = ocr?.isScannedPage(_page) ?? false;
    final hasOcrCurrent = ocr?.hasOcrBoxes(_page) ?? false;
    final ready = _localFile != null;

    Widget modeChip({
      required Key key,
      required String label,
      required String tooltip,
      required bool active,
      required VoidCallback? onTap,
    }) {
      return Tooltip(
        message: tooltip,
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
            decoration: BoxDecoration(
              color: active ? paper.accentSoft : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                color: active ? scheme.primary : paper.inkMuted,
              ),
            ),
          ),
        ),
      );
    }

    return ValueListenableBuilder<int>(
      valueListenable: _displayPage,
      builder: (_, page, _) => ValueListenableBuilder<int>(
        valueListenable: _displayZoom,
        builder: (_, zoom, _) {
          final sliderVal = zoom.toDouble().clamp(
            kPdfMinZoomPercent,
            kPdfMaxZoomPercent,
          );
          return GlassSurface(
            key: const ValueKey('pdf-bottom-dock'),
            radius: 14,
            elevation: 1.15,
            crispSurface: true,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            child: Material(
              color: Colors.transparent,
              child: Row(
                children: [
                  Expanded(
                    child: Listener(
                      onPointerSignal: (event) {
                        if (event is PointerScrollEvent &&
                            _toolbarScroll.hasClients &&
                            event.scrollDelta.dy != 0 &&
                            event.scrollDelta.dx == 0) {
                          final target =
                              (_toolbarScroll.offset + event.scrollDelta.dy)
                                  .clamp(
                                    0.0,
                                    _toolbarScroll.position.maxScrollExtent,
                                  );
                          _toolbarScroll.jumpTo(target);
                        }
                      },
                      child: SingleChildScrollView(
                        key: const ValueKey('pdf-toolbar-scroll'),
                        controller: _toolbarScroll,
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _compactHistoryButton(
                              key: const ValueKey('pdf-action-undo'),
                              tooltip: zh ? '撤销 (Ctrl+Z)' : 'Undo',
                              icon: Icons.undo_rounded,
                              available: edit?.canUndo ?? false,
                              onTap: (edit?.canUndo ?? false)
                                  ? edit!.undo
                                  : null,
                            ),
                            _compactHistoryButton(
                              key: const ValueKey('pdf-action-redo'),
                              tooltip: zh ? '重做 (Ctrl+Y)' : 'Redo',
                              icon: Icons.redo_rounded,
                              available: edit?.canRedo ?? false,
                              onTap: (edit?.canRedo ?? false)
                                  ? edit!.redo
                                  : null,
                            ),
                            _toolSep(),
                            _dockToolButton(
                              key: const ValueKey('pdf-tool-read'),
                              icon: Icons.near_me_outlined,
                              tooltip: zh ? '阅读与选择' : 'Read & Select',
                              active:
                                  _tool == PdfEditorTool.read &&
                                  !_ocrSelectMode,
                              onPressed: ready
                                  ? () {
                                      setState(() => _ocrSelectMode = false);
                                      _setTool(PdfEditorTool.read);
                                    }
                                  : null,
                            ),
                            if (isScannedCurrent || hasOcrCurrent)
                              _dockToolButton(
                                key: const ValueKey('pdf-tool-ocr-select'),
                                icon: Icons.select_all_rounded,
                                tooltip: zh
                                    ? '扫描页文字框选（OCR）'
                                    : 'Select OCR text',
                                active:
                                    _tool == PdfEditorTool.read &&
                                    _ocrSelectMode,
                                onPressed: ready
                                    ? () {
                                        setState(() {
                                          _tool = PdfEditorTool.read;
                                          _ocrSelectMode = !_ocrSelectMode;
                                        });
                                      }
                                    : null,
                              ),
                            _dockToolButton(
                              key: const ValueKey('pdf-tool-highlight'),
                              icon: Icons.border_color_rounded,
                              tooltip: zh ? '荧光高亮' : 'Highlight',
                              active: _tool == PdfEditorTool.highlight,
                              onPressed: ready
                                  ? () => _setTool(PdfEditorTool.highlight)
                                  : null,
                            ),
                            _dockToolButton(
                              key: const ValueKey('pdf-tool-line'),
                              icon: switch (_lineMarkupKind) {
                                PdfMarkupKind.strikeout =>
                                  Icons.format_strikethrough_rounded,
                                PdfMarkupKind.squiggly => Icons.waves_rounded,
                                _ => Icons.format_underlined_rounded,
                              },
                              tooltip: zh
                                  ? '划线（下划线 / 波浪线 / 删除线）'
                                  : 'Line Markup',
                              active:
                                  _tool == PdfEditorTool.underline ||
                                  _tool == PdfEditorTool.squiggly ||
                                  _tool == PdfEditorTool.strikeout,
                              onPressed: ready
                                  ? () => _setTool(switch (_lineMarkupKind) {
                                        PdfMarkupKind.squiggly =>
                                          PdfEditorTool.squiggly,
                                        PdfMarkupKind.strikeout =>
                                          PdfEditorTool.strikeout,
                                        _ => PdfEditorTool.underline,
                                      })
                                  : null,
                            ),
                            _dockToolButton(
                              key: const ValueKey('pdf-tool-ink'),
                              icon: Icons.draw_rounded,
                              tooltip: zh ? '手写笔 / 荧光画笔' : 'Freehand Ink',
                              active:
                                  _tool == PdfEditorTool.ink ||
                                  _tool == PdfEditorTool.inkHighlighter,
                              onPressed: ready
                                  ? () => _setTool(PdfEditorTool.ink)
                                  : null,
                            ),
                            _dockToolButton(
                              key: const ValueKey('pdf-tool-textbox'),
                              icon: Icons.text_fields_rounded,
                              tooltip: zh ? '添加答案文本框' : 'Text Box',
                              active: _tool == PdfEditorTool.textBox,
                              onPressed: ready
                                  ? () => _setTool(PdfEditorTool.textBox)
                                  : null,
                            ),
                            _dockToolButton(
                              key: const ValueKey('pdf-tool-edit-orig'),
                              icon: Icons.find_replace_rounded,
                              tooltip: zh
                                  ? '覆盖式修订原文'
                                  : 'Cover and Replace Text',
                              active: _tool == PdfEditorTool.editOriginal,
                              onPressed: ready
                                  ? () => _setTool(PdfEditorTool.editOriginal)
                                  : null,
                            ),
                            _dockToolButton(
                              key: const ValueKey('pdf-tool-eraser'),
                              icon: Icons.cleaning_services_outlined,
                              tooltip: zh ? '橡皮擦' : 'Eraser',
                              active: _tool == PdfEditorTool.eraser,
                              onPressed: ready
                                  ? () => _setTool(PdfEditorTool.eraser)
                                  : null,
                            ),
                            _toolSep(),
                            _dockAnnotationsButton(),
                            _toolSep(),
                            IconButton(
                              key: const ValueKey('pdf-page-prev'),
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints(
                                minWidth: 28,
                                minHeight: 28,
                              ),
                              padding: EdgeInsets.zero,
                              tooltip: uiLabel(context, AppText.previous),
                              onPressed: ready && page > 1
                                  ? () => jumpToPage(page - 1)
                                  : null,
                              icon: const Icon(
                                Icons.chevron_left_rounded,
                                size: 18,
                              ),
                            ),
                            InkWell(
                              key: const ValueKey('pdf-page-indicator'),
                              borderRadius: BorderRadius.circular(8),
                              onTap: ready ? _jumpToPage : null,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 5,
                                ),
                                child: Text(
                                  '$page / $_totalPages',
                                  style: Theme.of(context).textTheme.labelMedium
                                      ?.copyWith(
                                        fontWeight: FontWeight.w600,
                                        fontFeatures: const [
                                          ui.FontFeature.tabularFigures(),
                                        ],
                                      ),
                                ),
                              ),
                            ),
                            IconButton(
                              key: const ValueKey('pdf-page-next'),
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints(
                                minWidth: 28,
                                minHeight: 28,
                              ),
                              padding: EdgeInsets.zero,
                              tooltip: uiLabel(context, AppText.next),
                              onPressed: ready && page < _totalPages
                                  ? () => jumpToPage(page + 1)
                                  : null,
                              icon: const Icon(
                                Icons.chevron_right_rounded,
                                size: 18,
                              ),
                            ),
                            _toolSep(),
                            IconButton(
                              key: const ValueKey('pdf-zoom-out'),
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints(
                                minWidth: 28,
                                minHeight: 28,
                              ),
                              padding: EdgeInsets.zero,
                              tooltip: zh ? '缩小 (Ctrl+-)' : 'Zoom Out (Ctrl+-)',
                              onPressed:
                                  ready && zoom > kPdfMinZoomPercent.round()
                                  ? () => unawaited(_zoomOut())
                                  : null,
                              icon: const Icon(Icons.remove_rounded, size: 16),
                            ),
                            SizedBox(
                              width: 96,
                              height: 28,
                              child: SliderTheme(
                                data: SliderTheme.of(context).copyWith(
                                  trackHeight: 2.4,
                                  thumbShape: const RoundSliderThumbShape(
                                    enabledThumbRadius: 5.5,
                                  ),
                                  overlayShape: const RoundSliderOverlayShape(
                                    overlayRadius: 11,
                                  ),
                                ),
                                child: Slider(
                                  key: const ValueKey('pdf-zoom-slider'),
                                  value: sliderVal,
                                  min: kPdfMinZoomPercent,
                                  max: kPdfMaxZoomPercent,
                                  onChanged: ready
                                      ? (v) => unawaited(
                                          _setZoomPercent(
                                            v,
                                            mode: PdfZoomMode.free,
                                          ),
                                        )
                                      : null,
                                ),
                              ),
                            ),
                            IconButton(
                              key: const ValueKey('pdf-zoom-in'),
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints(
                                minWidth: 28,
                                minHeight: 28,
                              ),
                              padding: EdgeInsets.zero,
                              tooltip: zh ? '放大 (Ctrl+=)' : 'Zoom In (Ctrl+=)',
                              onPressed:
                                  ready && zoom < kPdfMaxZoomPercent.round()
                                  ? () => unawaited(_zoomIn())
                                  : null,
                              icon: const Icon(Icons.add_rounded, size: 16),
                            ),
                            Tooltip(
                              message: zh
                                  ? '点击输入自定义缩放百分比'
                                  : 'Enter custom zoom percent',
                              child: InkWell(
                                key: const ValueKey('pdf-zoom-percent-btn'),
                                borderRadius: BorderRadius.circular(8),
                                onTap: ready
                                    ? () =>
                                          unawaited(_promptCustomZoomPercent())
                                    : null,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: paper.subtleFill.withValues(
                                      alpha: 0.75,
                                    ),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    '$zoom%',
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelMedium
                                        ?.copyWith(
                                          fontWeight: FontWeight.w700,
                                          fontFeatures: const [
                                            ui.FontFeature.tabularFigures(),
                                          ],
                                        ),
                                  ),
                                ),
                              ),
                            ),
                            _toolSep(),
                            modeChip(
                              key: const ValueKey('pdf-zoom-fit-width'),
                              label: zh ? '适宽' : 'Width',
                              tooltip: zh
                                  ? '适应宽度 (Ctrl+1)'
                                  : 'Fit Width (Ctrl+1)',
                              active: _zoomMode == PdfZoomMode.fitWidth,
                              onTap: ready ? () => unawaited(_fitWidth()) : null,
                            ),
                            modeChip(
                              key: const ValueKey('pdf-zoom-fit-page'),
                              label: zh ? '适页' : 'Page',
                              tooltip: zh
                                  ? '适应页面 (Ctrl+2)'
                                  : 'Fit Page (Ctrl+2)',
                              active: _zoomMode == PdfZoomMode.fitPage,
                              onTap: ready ? () => unawaited(_fitPage()) : null,
                            ),
                            modeChip(
                              key: const ValueKey('pdf-zoom-actual-size'),
                              label: zh ? '实际' : '1:1',
                              tooltip: zh
                                  ? '实际大小 100% (Ctrl+0)'
                                  : 'Actual Size 100% (Ctrl+0)',
                              active: _zoomMode == PdfZoomMode.actualSize,
                              onTap: ready
                                  ? () => unawaited(_actualSize())
                                  : null,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  _toolSep(),
                  IconButton(
                    key: const ValueKey('pdf-dock-collapse-btn'),
                    tooltip: uiLabel(context, 'Collapse'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() => _dockExpanded = false),
                    icon: Icon(
                      Icons.keyboard_hide_outlined,
                      size: 18,
                      color: paper.inkMuted,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildCollapsedDockPill() {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return Align(
      alignment: Alignment.centerRight,
      child: ValueListenableBuilder<int>(
        valueListenable: _displayPage,
        builder: (_, page, _) => GlassSurface(
          radius: 999,
          elevation: 1.25,
          crispSurface: true,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          child: Material(
            color: Colors.transparent,
            child: TextButton.icon(
              key: const ValueKey('pdf-dock-expand-btn'),
              onPressed: () => setState(() => _dockExpanded = true),
              icon: const Icon(Icons.tune_rounded, size: 16.5),
              label: Text(
                zh
                    ? '工具 · $page/$_totalPages'
                    : 'Tools · $page/$_totalPages',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _ephemeralPill() {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final pillBg = dark ? const Color(0xEB1A1A1A) : const Color(0xF5FFFFFF);
    final pillFg = dark ? const Color(0xFFF5F5F5) : const Color(0xFF111111);
    return Material(
      key: const ValueKey('pdf-ephemeral-highlight-pill'),
      color: pillBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: (dark ? Colors.white : const Color(0xFF111111)).withValues(
            alpha: dark ? 0.25 : 0.22,
          ),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: _clearEphemeralHighlight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_ephemeralLocating) ...[
                SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.8,
                    color: pillFg,
                  ),
                ),
                const SizedBox(width: 6),
                UiText(
                  '正在定位引用行…',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: pillFg,
                  ),
                ),
              ] else ...[
                Icon(Icons.auto_fix_high_rounded, size: 14, color: pillFg),
                const SizedBox(width: 5),
                UiText(
                  '荧光定位',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: pillFg,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(Icons.close_rounded, size: 14, color: pillFg),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLeftSidebarWidget() => PdfLeftSidebar(
    key: ValueKey('pdf-left-sidebar-${_leftTab.name}'),
    initialTab: _leftTab,
    document: _document,
    currentPage: _page,
    totalPages: _totalPages,
    outline: _outline,
    embeddedContents: _embeddedContents,
    generatingContents: _generatingContents,
    readingState: _state,
    editController: _editController,
    ocrController: _ocrController,
    onJumpToPage: jumpToPage,
    onGoToDest: (dest) async {
      _stopAutoNavigation();
      await _controller.goToDest(dest);
    },
    onGenerateContents: _generateContents,
    onEditMarkupComment: (m) => _openRichAnnotationDialog(existing: m),
    onSendToNote: _sendMarkdownToRightNote,
    onCreateNoteFromOcr: _createNoteFromOcr,
    onRemoveBookmark: _removeBookmark,
    onRemoveMark: _removeMark,
    onClose: () => setState(() => _leftOpen = false),
  );

  Widget _buildRightSidebarWidget() => Focus(
    focusNode: _rightSidebarFocus,
    skipTraversal: true,
    child: PdfRightNoteSidebar(
      library: widget.library,
      host: widget.host,
      pdfRelativePath: _path,
      pdfTitle: _title,
      initialLinkedNotePath: _linkedNotePath,
      embedController: _noteEmbed,
      onLinkedNoteChanged: (path) {
        _linkedNotePath = path;
        _scheduleSave();
      },
      onClose: () => setState(() => _rightOpen = false),
    ),
  );

  bool _isTextInputFocused() {
    if (_inlineTextFocus.hasFocus ||
        _searchFocus.hasFocus ||
        _rightSidebarFocus.hasFocus) {
      return true;
    }
    final focusCtx = FocusManager.instance.primaryFocus?.context;
    if (focusCtx == null) return false;
    if (focusCtx.widget is EditableText) return true;
    return focusCtx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  Widget _buildWorkspaceBody(double totalWidth) {
    final wide = totalWidth >= 860;
    final leftW = _leftWidth
        .clamp(210.0, math.max(220.0, totalWidth * 0.42))
        .toDouble();
    final rightW = _rightWidth
        .clamp(280.0, math.max(290.0, totalWidth * 0.55))
        .toDouble();

    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_leftOpen) ...[
            SizedBox(width: leftW, child: _buildLeftSidebarWidget()),
            PdfResizableDivider(
              onDragDelta: (dx) {
                setState(() {
                  _leftWidth = (_leftWidth + dx).clamp(210.0, 460.0);
                });
              },
              onDragEnd: _scheduleSave,
            ),
          ],
          Expanded(child: _buildCenterCanvas()),
          if (_rightOpen) ...[
            PdfResizableDivider(
              onDragDelta: (dx) {
                setState(() {
                  _rightWidth = (_rightWidth - dx).clamp(280.0, 680.0);
                });
              },
              onDragEnd: _scheduleSave,
            ),
            SizedBox(width: rightW, child: _buildRightSidebarWidget()),
          ],
        ],
      );
    }

    // Compact / mobile layout: sidebars open independently as clean overlays
    // without crushing the PDF canvas.
    return Stack(
      children: [
        Positioned.fill(child: _buildCenterCanvas()),
        if (_leftOpen)
          Positioned(
            top: 0,
            bottom: 0,
            left: 0,
            width: math.min(totalWidth * 0.84, 320.0),
            child: Material(elevation: 8, child: _buildLeftSidebarWidget()),
          ),
        if (_rightOpen)
          Positioned(
            top: 0,
            bottom: 0,
            right: 0,
            width: math.min(totalWidth * 0.90, 420.0),
            child: Material(elevation: 8, child: _buildRightSidebarWidget()),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: <ShortcutActivator, Intent>{
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true):
            const _PdfUndoIntent(),
        const SingleActivator(LogicalKeyboardKey.keyY, control: true):
            const _PdfRedoIntent(),
        const SingleActivator(
          LogicalKeyboardKey.keyZ,
          control: true,
          shift: true,
        ): const _PdfRedoIntent(),
        const SingleActivator(LogicalKeyboardKey.keyS, control: true):
            const _PdfSaveIntent(),
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            const _PdfSearchIntent(),
        const SingleActivator(
          LogicalKeyboardKey.keyT,
          control: true,
          shift: true,
        ): const _PdfAnswerIntent(),
        const SingleActivator(LogicalKeyboardKey.equal, control: true):
            const _PdfZoomInIntent(),
        const SingleActivator(LogicalKeyboardKey.numpadAdd, control: true):
            const _PdfZoomInIntent(),
        const SingleActivator(LogicalKeyboardKey.minus, control: true):
            const _PdfZoomOutIntent(),
        const SingleActivator(LogicalKeyboardKey.numpadSubtract, control: true):
            const _PdfZoomOutIntent(),
        const SingleActivator(LogicalKeyboardKey.digit0, control: true):
            const _PdfActualSizeIntent(),
        const SingleActivator(LogicalKeyboardKey.numpad0, control: true):
            const _PdfActualSizeIntent(),
        const SingleActivator(LogicalKeyboardKey.digit1, control: true):
            const _PdfFitWidthIntent(),
        const SingleActivator(LogicalKeyboardKey.digit2, control: true):
            const _PdfFitPageIntent(),
        const SingleActivator(LogicalKeyboardKey.delete):
            const _PdfDeleteAnswerIntent(),
        const SingleActivator(LogicalKeyboardKey.escape):
            const _PdfEscapeIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _PdfUndoIntent: _GuardedCallbackAction<_PdfUndoIntent>(
            isEnabledCheck: () => !_isTextInputFocused(),
            onInvoke: (_) {
              _editController?.undo();
              return null;
            },
          ),
          _PdfRedoIntent: _GuardedCallbackAction<_PdfRedoIntent>(
            isEnabledCheck: () => !_isTextInputFocused(),
            onInvoke: (_) {
              _editController?.redo();
              return null;
            },
          ),
          _PdfSaveIntent: CallbackAction<_PdfSaveIntent>(
            onInvoke: (_) {
              unawaited(_saveEditsNow());
              return null;
            },
          ),
          _PdfSearchIntent: CallbackAction<_PdfSearchIntent>(
            onInvoke: (_) {
              if (!_searchOpen) _toggleSearch();
              return null;
            },
          ),
          _PdfAnswerIntent: CallbackAction<_PdfAnswerIntent>(
            onInvoke: (_) => _setTool(PdfEditorTool.textBox),
          ),
          _PdfZoomInIntent: CallbackAction<_PdfZoomInIntent>(
            onInvoke: (_) {
              unawaited(_zoomIn());
              return null;
            },
          ),
          _PdfZoomOutIntent: CallbackAction<_PdfZoomOutIntent>(
            onInvoke: (_) {
              unawaited(_zoomOut());
              return null;
            },
          ),
          _PdfActualSizeIntent: CallbackAction<_PdfActualSizeIntent>(
            onInvoke: (_) {
              unawaited(_actualSize());
              return null;
            },
          ),
          _PdfFitWidthIntent: CallbackAction<_PdfFitWidthIntent>(
            onInvoke: (_) {
              unawaited(_fitWidth());
              return null;
            },
          ),
          _PdfFitPageIntent: CallbackAction<_PdfFitPageIntent>(
            onInvoke: (_) {
              unawaited(_fitPage());
              return null;
            },
          ),
          _PdfDeleteAnswerIntent: _GuardedCallbackAction<_PdfDeleteAnswerIntent>(
            isEnabledCheck: () =>
                !_isTextInputFocused() &&
                _tool == PdfEditorTool.textBox &&
                _selectedEditItemId != null,
            onInvoke: (_) {
              final id = _selectedEditItemId;
              if (_tool == PdfEditorTool.textBox && id != null) {
                _editController?.removeTextBox(id);
                setState(() => _selectedEditItemId = null);
              }
              return null;
            },
          ),
          _PdfEscapeIntent: _GuardedCallbackAction<_PdfEscapeIntent>(
            isEnabledCheck: () => !_rightSidebarFocus.hasFocus,
            onInvoke: (_) {
              if (_inlineTextPage != null) {
                _cancelInlineTextBox();
                return null;
              }
              if (_tool != PdfEditorTool.read || _ocrSelectMode) {
                setState(() {
                  _tool = PdfEditorTool.read;
                  _ocrSelectMode = false;
                });
              }
              _clearSelections();
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: AnnotatedRegion<SystemUiOverlayStyle>(
            value: Theme.of(context).brightness == Brightness.dark
                ? SystemUiOverlayStyle.light
                : SystemUiOverlayStyle.dark,
            child: PopScope(
              onPopInvokedWithResult: (didPop, _) {
                if (didPop) {
                  _commitInlineTextBox(notify: false);
                  unawaited(_persist());
                  _editController?.saveInBackground();
                  unawaited(_noteEmbed.saveNow());
                }
              },
              child: Builder(
                builder: (context) {
                  final width = MediaQuery.sizeOf(context).width;
                  final phone = width < 720;
                  final wideSheet = width >= 760;
                  final paper = PaperPalette.of(context);
                  final dark = Theme.of(context).brightness == Brightness.dark;
                  return Scaffold(
                    backgroundColor: paper.canvas,
                    body: SafeArea(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          AnimatedSize(
                            duration: MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 150),
                            alignment: Alignment.topCenter,
                            child: _toolsVisible
                                ? _buildNoteStyleAppBar(context, width)
                                : const SizedBox(width: double.infinity),
                          ),
                          // Note-style elevated paper document sheet
                          Expanded(
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(
                                wideSheet ? 16 : 0,
                                wideSheet ? 10 : 0,
                                wideSheet ? 16 : 0,
                                0,
                              ),
                              child: DecoratedBox(
                                key: const ValueKey('pdf-paper-sheet'),
                                decoration: BoxDecoration(
                                  color: paper.sheet,
                                  borderRadius: wideSheet
                                      ? BorderRadius.circular(16)
                                      : BorderRadius.zero,
                                  border: wideSheet
                                      ? Border.all(color: paper.menuBorder)
                                      : Border.symmetric(
                                          horizontal: BorderSide(
                                            color: paper.hairline,
                                          ),
                                        ),
                                  boxShadow: wideSheet
                                      ? [
                                          BoxShadow(
                                            color: Colors.black.withValues(
                                              alpha: dark ? 0.26 : 0.035,
                                            ),
                                            blurRadius: 18,
                                            offset: const Offset(0, 4),
                                          ),
                                        ]
                                      : null,
                                ),
                                child: ClipRRect(
                                  borderRadius: wideSheet
                                      ? BorderRadius.circular(16)
                                      : BorderRadius.zero,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      if (_toolsVisible)
                                        _buildPaperHeader(
                                          context,
                                          wideSheet,
                                          phone,
                                        ),
                                      Expanded(
                                        child: LayoutBuilder(
                                          builder: (_, constraints) =>
                                              _buildWorkspaceBody(
                                                constraints.maxWidth,
                                              ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          // Dedicated non-overlapping Note-style bottom dock
                          if (_error == null && _toolsVisible)
                            Padding(
                              padding: EdgeInsets.fromLTRB(
                                wideSheet ? 16 : 8,
                                6,
                                wideSheet ? 16 : 8,
                                8,
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (_localFile != null &&
                                      _isInteractiveEditTool &&
                                      _dockExpanded)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 6),
                                      child: Center(
                                        child: _floatingToolOptionsBar(),
                                      ),
                                    ),
                                  _dockExpanded
                                      ? _buildBottomDock()
                                      : _buildCollapsedDockPill(),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _searchBar(PdfTextSearcher? searcher) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final nativeCount = searcher?.matches.length ?? 0;
    final ocrCount = _ocrSearchMatches.length;
    final totalCount = nativeCount > 0 ? nativeCount : ocrCount;
    final curIdx = nativeCount > 0
        ? (searcher?.currentIndex ?? 0) + 1
        : (_activeOcrSearchIndex != null ? _activeOcrSearchIndex! + 1 : 0);

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 5, 4, 5),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _search,
              focusNode: _searchFocus,
              decoration: InputDecoration(
                hintText: zh
                    ? '搜索原文及扫描 OCR 文本…'
                    : uiLabel(context, "Search text in this textbook"),
                isDense: true,
              ),
              onChanged: (value) {
                final trimmed = value.trim();
                final s = _searcher;
                if (trimmed.isEmpty) {
                  s?.resetTextSearch();
                  _refreshOcrSearch('');
                } else {
                  s?.startTextSearch(trimmed, searchImmediately: true);
                  _refreshOcrSearch(trimmed);
                }
                setState(() {});
              },
            ),
          ),
          if (_search.text.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                totalCount > 0
                    ? '$curIdx/$totalCount${nativeCount == 0 && ocrCount > 0 ? ' (OCR)' : ''}'
                    : '0',
                style: TextStyle(
                  fontSize: 11.5,
                  color: PaperPalette.of(context).inkMuted,
                ),
              ),
            ),
          IconButton(
            tooltip: uiLabel(context, AppText.previous),
            onPressed: _previousMatch,
            icon: const Icon(Icons.keyboard_arrow_up_rounded),
          ),
          IconButton(
            tooltip: uiLabel(context, AppText.next),
            onPressed: _nextMatch,
            icon: const Icon(Icons.keyboard_arrow_down_rounded),
          ),
          IconButton(
            tooltip: uiLabel(context, "Close Search"),
            onPressed: _toggleSearch,
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
  }
}

class _PdfUndoIntent extends Intent {
  const _PdfUndoIntent();
}

class _PdfRedoIntent extends Intent {
  const _PdfRedoIntent();
}

class _PdfSaveIntent extends Intent {
  const _PdfSaveIntent();
}

class _PdfSearchIntent extends Intent {
  const _PdfSearchIntent();
}

class _PdfEscapeIntent extends Intent {
  const _PdfEscapeIntent();
}

class _PdfAnswerIntent extends Intent {
  const _PdfAnswerIntent();
}

class _PdfDeleteAnswerIntent extends Intent {
  const _PdfDeleteAnswerIntent();
}

class _PdfZoomInIntent extends Intent {
  const _PdfZoomInIntent();
}

class _PdfZoomOutIntent extends Intent {
  const _PdfZoomOutIntent();
}

class _PdfActualSizeIntent extends Intent {
  const _PdfActualSizeIntent();
}

class _PdfFitWidthIntent extends Intent {
  const _PdfFitWidthIntent();
}

class _PdfFitPageIntent extends Intent {
  const _PdfFitPageIntent();
}

class _GuardedCallbackAction<T extends Intent> extends CallbackAction<T> {
  _GuardedCallbackAction({
    required this.isEnabledCheck,
    required super.onInvoke,
  });

  final bool Function() isEnabledCheck;

  @override
  bool isEnabled(T intent) => isEnabledCheck();
}
