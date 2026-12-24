import 'dart:async';

import 'mini_map_sheet.dart';
import '../scan/note_image_recognizer.dart';
import '../scan/scan_service.dart';
import '../scan/windows_image_clipboard.dart';
import '../vault/note_images.dart';
import '../vault/note_videos.dart';
import '../vault/note_image_layout.dart';
import 'image_recognize_dialog.dart';
import 'note_image_viewer.dart';
import 'scan_page.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show AppExitResponse;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'compact_more_menu.dart';
import 'package:flutter/services.dart';

import '../docx/ooxml_codec.dart';
import '../ai/local_llm/llm_model_registry.dart';
import '../annotations/annotation_rich_content.dart';
import '../annotations/annotation_store.dart';
import '../editor/editor_view.dart';
import '../editor/save_queue.dart';
import '../markdown/html_codec.dart';
import '../markdown/markdown_codec.dart';
import '../model/document.dart';
import '../model/recording_marks.dart';
import '../state/app_host.dart';
import '../state/library_controller.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import '../util/hash.dart';
import '../util/ids.dart';
import '../util/open_external.dart';
import '../vault/vault_fs.dart';
import '../vault/library_tree.dart';
import '../vault/reading_position_store.dart';
import 'annotation_rich_widgets.dart';
import 'book_navigation.dart';
import 'desktop_motion.dart';
import 'desktop_window_controls.dart';
import 'pure_focus_sheet.dart';
import 'pure_sidebar_icons.dart';
import 'translation_dialog.dart';
import '../vault/vault_repository.dart';
import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';

/// Lightweight bridge allowing host surfaces (such as the PDF reader's right
/// note sidebar) to append excerpts or flush saves into an embedded
/// [NoteEditorPage] without duplicating any editor logic.
class NoteEditorEmbedController {
  Future<bool> Function(String markdown)? _insertMarkdown;
  Future<void> Function()? _saveNow;

  bool get isAttached => _insertMarkdown != null;

  Future<bool> insertMarkdown(String markdown) async {
    final fn = _insertMarkdown;
    if (fn == null) return false;
    return fn(markdown);
  }

  Future<void> saveNow() async {
    final fn = _saveNow;
    if (fn != null) await fn();
  }

  void _attach({
    required Future<bool> Function(String markdown) insertMarkdown,
    required Future<void> Function() saveNow,
  }) {
    _insertMarkdown = insertMarkdown;
    _saveNow = saveNow;
  }

  void _detach() {
    _insertMarkdown = null;
    _saveNow = null;
  }
}

class NoteEditorPage extends StatefulWidget {
  const NoteEditorPage({
    super.key,
    required this.library,
    required this.host,
    required this.relativePath,
    this.docx = false,
    this.autoFocus = false,
    this.embedded = false,
    this.embedController,
    this.embeddedHeaderLeading,
    this.onCloseEmbedded,
  });

  final LibraryController library;
  final AppHost host;
  final String relativePath;
  final bool docx;
  final bool autoFocus;
  final bool embedded;
  final NoteEditorEmbedController? embedController;
  final Widget? embeddedHeaderLeading;
  final VoidCallback? onCloseEmbedded;

  @override
  State<NoteEditorPage> createState() => _NoteEditorPageState();
}

class _NoteEditorPageState extends State<NoteEditorPage>
    with WidgetsBindingObserver {
  static const _systemChannel = MethodChannel('app.recording/system');
  static const _commonFonts = <(String, String, String)>[
    ('微软雅黑', '黑体 · 清晰无衬线', 'Microsoft YaHei'),
    ('宋体', '宋体 · 经典印刷衬线', 'SimSun'),
    ('楷体', '楷体 · 温润书卷手写', 'KaiTi'),
  ];
  static const _fontSizePresets = <(String, String)>[
    ('8', '七号'),
    ('9', '小五'),
    ('10', ''),
    ('10.5', '五号'),
    ('11', ''),
    ('12', '小四'),
    ('13', ''),
    ('14', '四号'),
    ('15', '小三'),
    ('16', '三号'),
    ('18', '小二'),
    ('20', ''),
    ('22', '二号'),
    ('24', '小一'),
    ('26', '一号'),
    ('28', ''),
    ('32', ''),
    ('36', '小初'),
    ('42', '初号'),
    ('48', '特大'),
  ];
  static const _tableStylePresets = <(String, String, String, String, String)>[
    ('modern', '现代流光', 'Modern Glass', '圆角微晶外框 · 柔和主题表头', 'Rounded frame with tinted header'),
    ('minimal', '极简横线', 'Minimal Lines', '去竖线杂志风 · 清爽易读', 'Borderless columns, clean dividers'),
    ('academic', '学术三线', 'Academic 3-Line', '论文教材经典三线表', 'Classic three-rule scholarly table'),
    ('striped', '斑马条纹', 'Zebra Striped', '交替柔和底纹 · 长表防串行', 'Alternating row tint for scanning'),
    ('tinted', '主题彩头', 'Theme Accent', '主题高亮表头 · 精致吸睛', 'Luminous theme-accented header'),
  ];

  final _handle = EditorHandle();
  final _title = TextEditingController();
  final _titleFocus = FocusNode();
  final _sourceFocus = FocusNode();
  Timer? _timer;
  Timer? _resumeImeTimer;
  Timer? _resumeImeRetryTimer;
  String _path = '';
  String _noteId = '';
  NoteImageLayout? _imageLayout;
  String _hash = '';
  String _html = '<p></p>';
  String _raw = '';
  var _starred = false;
  var _protected = false;
  var _sourceMode = false;
  var _tools = true;
  final _saves = SaveQueue();
  bool get _dirty => _saves.dirty;
  bool get _saving => _saves.saving;
  var _modifiedInSession = false;
  var _trashedInSession = false;
  var _mirrorExitNotified = false;
  Future<void>? _saveFuture;
  late final AppLifecycleListener _lifecycle;
  var _saveWaits = 0;
  var _pushed = false;
  var _ready = false;
  var _loading = true;
  var _imageBusy = false;
  var _routeReady = false;
  Animation<double>? _routeAnimation;
  var _keptOriginal = false;
  List<int>? _originalBytes;
  List<String> _docxHeaders = const [];
  List<String> _docxFooters = const [];
  List<String> _docxFonts = const [];
  String? _docxDefaultFont;
  late final ValueNotifier<String> _statusNotifier = ValueNotifier<String>(
    AppText.saved,
  );
  String? _error;
  List<String> _reasons = const [];
  Map<String, dynamic> _marks = const {};
  int _annotationCount = 0;
  List<Map<String, dynamic>> _annotationItems = const [];
  Map<String, String> _annotationPreviews = const {};
  var _annotationBusy = false;
  var _imeVisible = false;
  var _lastImeBottom = 0.0;
  DateTime? _lastImeVisibleAt;
  var _editorFocused = false;
  var _editorComposing = false;
  var _pendingExternalReload = false;
  var _appInBackground = false;
  String? _resumeImeTarget;
  var _resumeCaretRestored = false;
  var _resumeViewportRestorePending = false;
  var _resumeScrollOnlyPending = false;
  var _resumeViewportFrameScheduled = false;
  Timer? _resumeViewportSettleTimer;
  double? _lastSourceScrollOffset;
  double? _preCollapseSourceScrollOffset;
  double? _resumeSourceScrollOffset;
  var _disposed = false;
  var _scrolledPastTitle = false;
  var _startedUntitled = false;
  DateTime? _titleFoldChangedAt;
  NoteReadingPosition? _savedPosition;
  NoteReadingPosition? _latestPosition;
  var _positionDirty = false;
  var _initialPositionRestoring = false;
  var _hasUserNavigatedPosition = false;
  Timer? _positionSaveTimer;
  Timer? _initialRestoreGuardTimer;
  final _source = TextEditingController();
  final _sourceScroll = ScrollController();
  final _protectedScroll = ScrollController();
  final _toolbarScroll = ScrollController();

  VaultFs get fs => widget.library.repo.fs;
  bool get _isDocx => widget.docx;
  bool get _canAnnotate => !_protected && _noteId.isNotEmpty;
  // The Linux runner has no WebView plugin. Use the native editor for notes
  // and keep Word files read-only so a preview can never replace the DOCX.
  bool get _nativeEditor => defaultTargetPlatform == TargetPlatform.linux;
  ReadingPositionStore get _positionStore =>
      ReadingPositionStore.of(widget.library.repo);

  @override
  void initState() {
    super.initState();
    _sourceMode = _nativeEditor && !_isDocx;
    WidgetsBinding.instance.addObserver(this);
    _lifecycle = AppLifecycleListener(
      onInactive: _onAppBackgrounding,
      onHide: _onAppBackgrounding,
      onPause: _onAppBackgrounding,
      onResume: _onAppResumed,
      onExitRequested: () async {
        await _save();
        await _persistReadingPosition(
          captureFromEditor:
              !_sourceMode &&
              !_protected &&
              _handle.ready &&
              _pushed &&
              !_initialPositionRestoring,
        );
        return _dirty ? AppExitResponse.cancel : AppExitResponse.exit;
      },
    );
    _path = widget.relativePath;
    _titleFocus.addListener(_titleFocusChanged);
    _sourceFocus.addListener(_titleFocusChanged);
    _sourceScroll.addListener(() => _onNativeScroll(_sourceScroll));
    _protectedScroll.addListener(() => _onNativeScroll(_protectedScroll));
    widget.embedController?._attach(
      insertMarkdown: _insertMarkdownFromEmbed,
      saveNow: () => _save(force: true),
    );
    _load();
  }

  Future<bool> _insertMarkdownFromEmbed(String markdown) async {
    final text = markdown.trim();
    if (text.isEmpty || _protected) return false;
    if (_sourceMode) {
      final current = _source.text;
      final sep = current.isEmpty || current.endsWith('\n') ? '' : '\n\n';
      _source.text = '$current$sep$text\n';
      _markDirty();
      return true;
    }
    if (!_handle.ready) {
      // Wait briefly for the embedded editor WebView to finish hydrating.
      for (var i = 0; i < 20 && !_handle.ready && mounted; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (!_handle.ready || !mounted) return false;
    }
    final parsed = parseMarkdown(text);
    final html = parsed.blocks.isEmpty
        ? blocksToHtml([
            ParagraphBlock(inlines: [TextRun(text)]),
          ])
        : blocksToHtml(parsed.blocks);
    await _js('window.recordingEditor.appendHtml(${jsonEncode(html)})');
    _markDirty();
    return true;
  }

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final views = WidgetsBinding.instance.platformDispatcher.views;
    final bottom = views.isNotEmpty ? views.first.viewInsets.bottom : 0.0;
    final prevBottom = _lastImeBottom;
    _lastImeBottom = bottom;
    final visible = bottom > 0;
    if (prevBottom > 0 && bottom < prevBottom && _sourceMode) {
      if (_sourceScroll.hasClients) {
        final current = _sourceScroll.offset;
        final known = _lastSourceScrollOffset ?? current;
        _preCollapseSourceScrollOffset ??= math.max(current, known);
      }
    }
    if (visible) {
      _imeVisible = true;
      _lastImeVisibleAt = DateTime.now();
      if (!_appInBackground) {
        if (_resumeImeTarget != null) {
          final target = _resumeImeTarget;
          _resumeImeTimer?.cancel();
          _resumeImeRetryTimer?.cancel();
          _resumeImeTarget = null;
          if (Platform.isAndroid) {
            unawaited(
              _systemChannel
                  .invokeMethod<void>('cancelWebViewSoftInput')
                  .catchError((_) {}),
            );
          }
          if (target == 'editor' &&
              !_protected &&
              !_sourceMode &&
              !_resumeCaretRestored) {
            _resumeCaretRestored = true;
            unawaited(
              _js(
                'window.recordingEditor.restoreResumeCaret()',
                focusEditor: false,
              ),
            );
          }
        }
        if (_resumeViewportRestorePending &&
            !_protected &&
            !_sourceMode &&
            bottom != prevBottom) {
          _scheduleResumeViewportSync();
        }
        if (_resumeSourceScrollOffset != null &&
            _sourceMode &&
            bottom != prevBottom) {
          _scheduleResumeSourceScrollSync();
        }
      }
    } else {
      _imeVisible = false;
      if (!_editorFocused && !_editorComposing && _pendingExternalReload) {
        unawaited(_flushPendingExternalReloadIfSafe());
      }
      if (!_appInBackground &&
          _resumeViewportRestorePending &&
          !_protected &&
          !_sourceMode &&
          bottom != prevBottom) {
        _scheduleResumeViewportSync();
      }
    }
  }

  void _onAppBackgrounding() {
    _appInBackground = true;
    _captureImeBeforeBackground();
    unawaited(
      _persistReadingPosition(
        captureFromEditor:
            !_sourceMode &&
            !_protected &&
            _handle.ready &&
            _pushed &&
            !_initialPositionRestoring,
      ).catchError((Object _) {}),
    );
    unawaited(
      _save().then((_) {
        if (_modifiedInSession && !_trashedInSession && _path.isNotEmpty) {
          widget.host.cloudMirror.markNoteDirty(
            relativePath: _path,
            noteId: _noteId.isNotEmpty ? _noteId : null,
            triggerFlush: widget.host.settings.cloudMirrorAutoOnExit,
          );
        }
      }),
    );
  }

  void _notifyMirrorOnExit() {
    if (_mirrorExitNotified ||
        !_modifiedInSession ||
        _trashedInSession ||
        _path.isEmpty) {
      return;
    }
    _mirrorExitNotified = true;
    widget.host.cloudMirror.markNoteDirty(
      relativePath: _path,
      noteId: _noteId.isNotEmpty ? _noteId : null,
      triggerFlush: widget.host.settings.cloudMirrorAutoOnExit,
    );
  }

  void _onAppResumed() {
    _appInBackground = false;
    _restoreImeAfterResume();
  }

  void _clearResumeIme() {
    _resumeImeTimer?.cancel();
    _resumeImeRetryTimer?.cancel();
    _resumeViewportSettleTimer?.cancel();
    _resumeImeTarget = null;
    _resumeCaretRestored = false;
    _resumeViewportRestorePending = false;
    _resumeScrollOnlyPending = false;
    _resumeViewportFrameScheduled = false;
    _resumeSourceScrollOffset = null;
    _preCollapseSourceScrollOffset = null;
    if (Platform.isAndroid) {
      unawaited(
        _systemChannel
            .invokeMethod<void>('cancelWebViewSoftInput')
            .catchError((_) {}),
      );
    }
  }

  void _captureImeBeforeBackground() {
    if (!mounted || _protected || _resumeImeTarget != null) return;
    final isCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    if (!isCurrent) return;
    final now = DateTime.now();
    final recentIme =
        _imeVisible ||
        (_lastImeVisibleAt != null &&
            now.difference(_lastImeVisibleAt!) <=
                const Duration(milliseconds: 1200));
    if (!recentIme) {
      if (!_sourceMode && !_resumeScrollOnlyPending) {
        _resumeScrollOnlyPending = true;
        unawaited(
          _js(
            'window.recordingEditor.captureResumeScroll()',
            focusEditor: false,
          ),
        );
      }
      return;
    }
    if (_titleFocus.hasFocus) {
      _resumeImeTarget = 'title';
    } else if (_sourceMode && _sourceFocus.hasFocus) {
      _resumeImeTarget = 'source';
      if (_sourceScroll.hasClients) {
        _resumeSourceScrollOffset = math.max(
          _sourceScroll.offset,
          _preCollapseSourceScrollOffset ?? _lastSourceScrollOffset ?? 0.0,
        );
      }
    } else if (!_sourceMode) {
      _resumeImeTarget = 'editor';
      _resumeCaretRestored = false;
      _resumeViewportRestorePending = true;
      _resumeScrollOnlyPending = false;
      unawaited(
        _js(
          'window.recordingEditor.captureResumeCaret()',
          focusEditor: false,
        ),
      );
    }
  }

  void _armResumeViewportSettle(Duration delay) {
    _resumeViewportSettleTimer?.cancel();
    _resumeViewportSettleTimer = Timer(delay, () {
      if (!mounted) return;
      if (_resumeViewportRestorePending && !_protected && !_sourceMode) {
        unawaited(
          _js(
            'window.recordingEditor.syncResumeViewport()',
            focusEditor: false,
          ),
        );
      }
      if (_resumeSourceScrollOffset != null && _sourceMode) {
        _applyResumeSourceScrollNow();
      }
      _resumeViewportRestorePending = false;
      _resumeSourceScrollOffset = null;
      _preCollapseSourceScrollOffset = null;
      if (mounted) setState(() {});
    });
  }

  void _scheduleResumeViewportSync() {
    if (!mounted || _protected || _sourceMode) return;
    _armResumeViewportSettle(const Duration(milliseconds: 220));
    if (_resumeViewportFrameScheduled) return;
    _resumeViewportFrameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _resumeViewportFrameScheduled = false;
      if (!mounted ||
          _protected ||
          _sourceMode ||
          !_resumeViewportRestorePending) {
        return;
      }
      unawaited(
        _js(
          'window.recordingEditor.syncResumeViewport()',
          focusEditor: false,
        ),
      );
    });
  }

  void _applyResumeSourceScrollNow() {
    final saved = _resumeSourceScrollOffset;
    if (saved == null || !_sourceScroll.hasClients) return;
    final maxExtent = _sourceScroll.position.maxScrollExtent;
    final target = saved.clamp(0.0, maxExtent);
    if ((_sourceScroll.offset - target).abs() > 0.5) {
      _sourceScroll.jumpTo(target);
    }
  }

  void _scheduleResumeSourceScrollSync() {
    if (!mounted || !_sourceMode || _resumeSourceScrollOffset == null) return;
    _armResumeViewportSettle(const Duration(milliseconds: 220));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_sourceMode) return;
      _applyResumeSourceScrollNow();
    });
  }

  void _restoreImeAfterResume() {
    final target = _resumeImeTarget;
    if (!mounted || _protected) {
      _clearResumeIme();
      return;
    }
    final isCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    if (!isCurrent) {
      _clearResumeIme();
      return;
    }
    if (target == null) {
      if (_resumeScrollOnlyPending && !_sourceMode) {
        _resumeScrollOnlyPending = false;
        unawaited(
          _js(
            'window.recordingEditor.restoreResumeScroll()',
            focusEditor: false,
          ),
        );
      }
      return;
    }
    _resumeImeTimer?.cancel();
    _resumeImeRetryTimer?.cancel();
    if (target == 'editor') {
      _resumeViewportRestorePending = true;
      _armResumeViewportSettle(const Duration(milliseconds: 1600));
      unawaited(
        _js(
          'window.recordingEditor.prepareResumeViewport()',
          focusEditor: false,
        ),
      );
    } else if (target == 'source' && _resumeSourceScrollOffset != null) {
      _armResumeViewportSettle(const Duration(milliseconds: 1600));
    }
    _resumeImeTimer = Timer(const Duration(milliseconds: 80), () {
      if (!mounted || _protected) {
        _clearResumeIme();
        return;
      }
      if (!(ModalRoute.of(context)?.isCurrent ?? true)) {
        _clearResumeIme();
        return;
      }
      if (target == 'title') {
        _titleFocus.requestFocus();
        unawaited(SystemChannels.textInput.invokeMethod('TextInput.show'));
        _resumeImeTarget = null;
      } else if (target == 'source') {
        _sourceFocus.requestFocus();
        unawaited(SystemChannels.textInput.invokeMethod('TextInput.show'));
        _resumeImeTarget = null;
        _scheduleResumeSourceScrollSync();
      } else if (target == 'editor') {
        unawaited(_restoreWebViewEditorIme());
        _resumeImeRetryTimer = Timer(const Duration(milliseconds: 220), () {
          if (!mounted || _protected) {
            _resumeImeTarget = null;
            return;
          }
          if (!_imeVisible && (ModalRoute.of(context)?.isCurrent ?? true)) {
            unawaited(_restoreWebViewEditorIme());
          } else if (_resumeViewportRestorePending) {
            _scheduleResumeViewportSync();
          }
          _resumeImeTarget = null;
        });
      }
    });
  }

  Future<void> _restoreWebViewEditorIme() async {
    _resumeCaretRestored = true;
    await _js(
      'window.recordingEditor.restoreResumeCaret()',
      focusEditor: true,
    );
    if (Platform.isAndroid) {
      try {
        await _systemChannel.invokeMethod<void>('showWebViewSoftInput');
      } catch (_) {
        // Ignore on non-Android or test bindings.
      }
    }
    if (mounted && _resumeViewportRestorePending) {
      _scheduleResumeViewportSync();
    }
  }

  void _setScrolledPastTitle(bool next, {bool force = false}) {
    if (_scrolledPastTitle == next) return;
    final now = DateTime.now();
    if (!force &&
        _titleFoldChangedAt != null &&
        now.difference(_titleFoldChangedAt!) <
            const Duration(milliseconds: 280)) {
      return;
    }
    _scrolledPastTitle = next;
    _titleFoldChangedAt = now;
    if (mounted) setState(() {});
  }

  void _scheduleSaveReadingPosition() {
    if (_disposed || _trashedInSession) return;
    _positionSaveTimer?.cancel();
    _positionSaveTimer = Timer(const Duration(milliseconds: 450), () {
      if (_disposed || _trashedInSession) return;
      unawaited(_persistReadingPosition().catchError((Object _) {}));
    });
  }

  NoteReadingPosition _basePositionForUpdate() =>
      _latestPosition ?? _savedPosition ?? const NoteReadingPosition();

  void _recordVisualScrollPayload(
    Map<String, dynamic> data, {
    required bool fromAnchorEvent,
  }) {
    final rawY = fromAnchorEvent ? data['scrollY'] : data['y'];
    final rawMax = fromAnchorEvent ? data['maxScrollY'] : data['max'];
    final y = rawY is num && rawY.isFinite && rawY >= 0 ? rawY.toDouble() : 0.0;
    final maxY = rawMax is num && rawMax.isFinite && rawMax >= 0
        ? rawMax.toDouble()
        : 0.0;
    final rawRatio = data['ratio'];
    final ratio = rawRatio is num && rawRatio.isFinite
        ? rawRatio.toDouble().clamp(0.0, 1.0)
        : (maxY > 0 ? (y / maxY).clamp(0.0, 1.0) : 0.0);
    final atBottom = data['atBottom'] is bool
        ? data['atBottom'] == true
        : (maxY > 24 && (maxY - y) <= 32);
    final rawVw = fromAnchorEvent ? data['viewportWidth'] : data['vw'];
    final rawVh = fromAnchorEvent ? data['viewportHeight'] : data['vh'];
    final vw = rawVw is num && rawVw.isFinite && rawVw >= 0
        ? rawVw.toDouble()
        : null;
    final vh = rawVh is num && rawVh.isFinite && rawVh >= 0
        ? rawVh.toDouble()
        : null;

    var next = _basePositionForUpdate().copyWith(
      scrollY: y,
      maxScrollY: maxY,
      ratio: ratio,
      atBottom: atBottom,
      viewportWidth: vw,
      viewportHeight: vh,
      mode: 'visual',
      path: _path,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    if (fromAnchorEvent) {
      final rawIdx = data['anchorIndex'];
      final idx = rawIdx is num && rawIdx.isFinite && rawIdx >= 0
          ? rawIdx.toInt()
          : null;
      final rawOff = data['anchorOffsetRatio'];
      final off = rawOff is num && rawOff.isFinite
          ? rawOff.toDouble().clamp(0.0, 1.0)
          : 0.0;
      final rawText = data['anchorText'];
      final text = rawText is String ? rawText.trim() : '';
      next = idx == null
          ? next.copyWith(clearAnchor: true)
          : next.copyWith(
              anchorIndex: idx,
              anchorOffsetRatio: off,
              anchorText: text,
            );
    }
    _latestPosition = next;
    _hasUserNavigatedPosition = true;
    _positionDirty = true;
    _scheduleSaveReadingPosition();
  }

  Future<NoteReadingPosition?> _captureEditorPositionSnapshot() async {
    final read = _handle.read;
    if (read == null || !_handle.ready || !_pushed || _disposed) return null;
    try {
      final raw = await read(
        'JSON.stringify(window.recordingEditor.captureReadingPosition())',
      ).timeout(const Duration(milliseconds: 250));
      if (raw.trim().isEmpty) return null;
      dynamic decoded = jsonDecode(raw);
      if (decoded is String) decoded = jsonDecode(decoded);
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);
      final parsed = NoteReadingPosition.fromJson({
        ..._basePositionForUpdate().toJson(),
        ...map,
        'mode': 'visual',
        'path': _path,
        'updatedAtMs': DateTime.now().millisecondsSinceEpoch,
      });
      return parsed;
    } catch (_) {
      return null;
    }
  }

  Future<void> _persistReadingPosition({
    bool captureFromEditor = false,
    NoteReadingPosition? positionOverride,
    String? pathSnapshot,
    String? noteIdSnapshot,
  }) async {
    _positionSaveTimer?.cancel();
    if (_trashedInSession) return;
    final targetPath = pathSnapshot ?? _path;
    final targetId = noteIdSnapshot ?? _noteId;
    if (targetPath.isEmpty && targetId.isEmpty) return;

    NoteReadingPosition? candidate = positionOverride ?? _latestPosition;
    if (captureFromEditor &&
        !_disposed &&
        !_initialPositionRestoring &&
        _hasUserNavigatedPosition) {
      final fresh = await _captureEditorPositionSnapshot();
      if (fresh != null) {
        candidate = fresh;
        _latestPosition = fresh;
        _positionDirty = true;
      }
    }
    if (candidate == null) return;
    if (!_positionDirty && positionOverride == null) return;
    _positionDirty = false;
    _savedPosition = candidate;
    await _positionStore.saveNote(
      entryId: targetId,
      relativePath: targetPath,
      position: candidate,
    );
  }

  void _scheduleNativeInitialRestore(
    ScrollController controller, {
    required String mode,
    required NoteReadingPosition? position,
    int attemptsLeft = 4,
  }) {
    if (!mounted || _disposed || position == null) return;
    if (!position.hasPositionForMode(mode)) return;
    _initialPositionRestoring = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _disposed) {
        _initialPositionRestoring = false;
        return;
      }
      if (!controller.hasClients) {
        if (attemptsLeft > 1) {
          _scheduleNativeInitialRestore(
            controller,
            mode: mode,
            position: position,
            attemptsLeft: attemptsLeft - 1,
          );
        } else {
          _initialPositionRestoring = false;
        }
        return;
      }
      final maxExtent = controller.position.maxScrollExtent;
      if (maxExtent <= 0 && attemptsLeft > 1) {
        _scheduleNativeInitialRestore(
          controller,
          mode: mode,
          position: position,
          attemptsLeft: attemptsLeft - 1,
        );
        return;
      }
      final target = position.resolveNativeOffset(
        maxScrollExtent: maxExtent,
        targetMode: mode,
      );
      if (target != null && target > 0.5) {
        controller.jumpTo(target);
        if (target > 28 && maxExtent > 96) {
          _setScrolledPastTitle(true, force: true);
        }
      }
      _initialPositionRestoring = false;
    });
  }

  void _onNativeScroll(ScrollController controller) {
    if (!controller.hasClients) return;
    final pos = controller.position;
    if (controller == _sourceScroll && _resumeSourceScrollOffset == null) {
      _lastSourceScrollOffset = pos.pixels;
      if (_imeVisible) {
        _preCollapseSourceScrollOffset = null;
      }
      if (!_initialPositionRestoring) {
        final maxExtent = pos.maxScrollExtent;
        final offset = pos.pixels.clamp(0.0, maxExtent);
        final ratio = maxExtent > 0 ? (offset / maxExtent).clamp(0.0, 1.0) : 0.0;
        final atBottom = maxExtent > 24 && (maxExtent - offset) <= 32;
        _latestPosition = _basePositionForUpdate().copyWith(
          mode: 'source',
          sourceOffset: offset,
          sourceMaxExtent: maxExtent,
          sourceRatio: ratio,
          ratio: ratio,
          atBottom: atBottom,
          path: _path,
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        _hasUserNavigatedPosition = true;
        _positionDirty = true;
        _scheduleSaveReadingPosition();
      }
    } else if (controller == _protectedScroll && !_initialPositionRestoring) {
      final maxExtent = pos.maxScrollExtent;
      final offset = pos.pixels.clamp(0.0, maxExtent);
      final ratio = maxExtent > 0 ? (offset / maxExtent).clamp(0.0, 1.0) : 0.0;
      final atBottom = maxExtent > 24 && (maxExtent - offset) <= 32;
      _latestPosition = _basePositionForUpdate().copyWith(
        mode: 'protected',
        protectedOffset: offset,
        scrollY: offset,
        maxScrollY: maxExtent,
        ratio: ratio,
        atBottom: atBottom,
        path: _path,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      _hasUserNavigatedPosition = true;
      _positionDirty = true;
      _scheduleSaveReadingPosition();
    }
    if (pos.pixels > 28 && pos.maxScrollExtent > 96) {
      _setScrolledPastTitle(true);
    } else if (pos.pixels <= 6) {
      _setScrolledPastTitle(false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = ModalRoute.of(context)?.animation;
    if (animation == null || animation.status == AnimationStatus.completed) {
      _routeReady = true;
    } else if (_routeAnimation != animation) {
      _routeAnimation?.removeStatusListener(_routeStatus);
      _routeAnimation = animation;
      animation.addStatusListener(_routeStatus);
    }
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) {
      _clearResumeIme();
    }
  }

  void _routeStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) {
      setState(() => _routeReady = true);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    widget.embedController?._detach();
    final titleSnap = _title.text;
    final sourceSnap = _source.text;
    final positionSnap = _latestPosition;
    final shouldPersistPosition =
        _positionDirty && !_trashedInSession && positionSnap != null;
    final pathSnap = _path;
    final noteIdSnap = _noteId;
    if (widget.embedded && _dirty && !_trashedInSession) {
      unawaited(
        _save(
          titleSnapshot: titleSnap,
          sourceSnapshot: sourceSnap,
        ).catchError((Object _) {}),
      );
    }
    if (shouldPersistPosition) {
      _positionDirty = false;
      unawaited(
        _positionStore
            .saveNote(
              entryId: noteIdSnap,
              relativePath: pathSnap,
              position: positionSnap,
            )
            .catchError((Object _) {}),
      );
    }
    _notifyMirrorOnExit();
    WidgetsBinding.instance.removeObserver(this);
    _routeAnimation?.removeStatusListener(_routeStatus);
    _timer?.cancel();
    _positionSaveTimer?.cancel();
    _initialRestoreGuardTimer?.cancel();
    _resumeImeTimer?.cancel();
    _resumeImeRetryTimer?.cancel();
    _clearResumeIme();
    _lifecycle.dispose();
    if (!widget.embedded) {
      widget.host.session.clear();
    }
    _title.dispose();
    _titleFocus.dispose();
    _sourceFocus.dispose();
    _source.dispose();
    _sourceScroll.dispose();
    _protectedScroll.dispose();
    _toolbarScroll.dispose();
    _statusNotifier.dispose();
    super.dispose();
  }

  void _blurBodyEditorForNativeInput() {
    _editorFocused = false;
    if (_handle.ready && !_protected && !_sourceMode) {
      unawaited(_js('window.recordingEditor.blur()', focusEditor: false));
    }
    final release = _handle.releaseNativeFocus;
    if (release != null) {
      unawaited(release().catchError((_) {}));
    }
  }

  Future<void> _focusBodyFromTitle() async {
    if (_protected) return;
    _titleFocus.unfocus();
    if (_sourceMode) {
      _sourceFocus.requestFocus();
      return;
    }
    if (!_handle.ready) return;
    await _js('window.recordingEditor.focus("start")', focusEditor: true);
    if (Platform.isAndroid) {
      try {
        await _systemChannel.invokeMethod<void>('showWebViewSoftInput');
      } catch (_) {}
    }
  }

  void _titleFocusChanged() {
    if (_titleFocus.hasFocus || _sourceFocus.hasFocus) {
      _blurBodyEditorForNativeInput();
    }
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    _loading = true;
    _error = null;
    try {
      if (_isDocx) {
        final opened = await inspectDocx(widget.library.repo, _path);
        if (!mounted || _disposed) return;
        try {
          _noteId = widget.library.repo.tree.id(_path);
        } catch (_) {
          _noteId = '';
        }
        _originalBytes = opened.bytes;
        _hash = sha256Bytes(opened.bytes ?? const []);
        _reasons = opened.reasons;
        final docx = opened.docx;
        final corrupt = docx == null || docx.corrupt;
        _protected = corrupt || _nativeEditor;
        _docxHeaders = docx?.headers ?? const [];
        _docxFooters = docx?.footers ?? const [];
        _docxFonts = docx?.fonts ?? const [];
        _docxDefaultFont = docx?.defaultFont;
        final title = _path
            .split('/')
            .last
            .replaceFirst(RegExp(r'\.docx$', caseSensitive: false), '');
        _title.text = title;
        if (!corrupt && !_nativeEditor) {
          _html = blocksToHtml(await _materializeDocxImages(docx));
          if (!mounted || _disposed) return;
          _raw = opened.preview;
        } else {
          _raw = opened.preview;
        }
      } else {
        final note = await widget.library.repo.readNote(_path);
        if (!mounted || _disposed) return;
        _noteId = note.id.isNotEmpty
            ? note.id
            : widget.library.repo.tree.id(_path);
        _hash = note.hash;
        _html = note.html.isEmpty ? '<p></p>' : note.html;
        _raw = note.markdown;
        _starred = note.starred;
        _protected = note.protected;
        _reasons = note.reasons;
        _startedUntitled = note.generatedTitle;
        _title.text = note.editableTitle;
        _source.text = note.markdown;
      }
      if (!_isDocx && _noteId.isNotEmpty) {
        _imageLayout = NoteImageLayout(fs, _noteId);
        await _imageLayout!.load();
        if (!mounted || _disposed) return;
        if (!_imageLayout!.writable) {
          _protected = true;
          _reasons = [
            ..._reasons,
            'Image layout uses an unknown version. Original metadata is retained.',
          ];
        }
      }
      if (_canAnnotate) {
        await _refreshAnnotationMeta(syncToEditor: false);
        if (!mounted || _disposed) return;
      } else {
        _annotationCount = 0;
        _annotationItems = const [];
        _annotationPreviews = const {};
      }
      final savedPos = await _positionStore.readNote(
        entryId: _noteId,
        relativePath: _path,
      );
      if (!mounted || _disposed) return;
      _savedPosition = savedPos;
      if (!widget.autoFocus &&
          !_titleFocus.hasFocus &&
          savedPos != null &&
          savedPos.shouldFoldTitleOnOpen) {
        _scrolledPastTitle = true;
      }
      _bindSession();
    } catch (error) {
      _error = '$error';
    } finally {
      _loading = false;
      if (mounted) {
        setState(() {});
        if (_protected && _savedPosition != null) {
          _scheduleNativeInitialRestore(
            _protectedScroll,
            mode: 'protected',
            position: _savedPosition,
          );
        } else if (_sourceMode && _savedPosition != null) {
          _scheduleNativeInitialRestore(
            _sourceScroll,
            mode: 'source',
            position: _savedPosition,
          );
        }
      }
    }
  }

  Future<List<Block>> _materializeDocxImages(DocxFile docx) async {
    final book = notebookOf(_path);
    final blocks = <Block>[];
    for (final block in docx.blocks) {
      if (block is ImageBlock) {
        final bytes = docx.images[block.src];
        if (bytes == null) continue;
        final ext = _extOf(bytes);
        final relative = 'assets/${newId()}.$ext';
        await fs.writeBytesAtomic(libraryJoin(book, relative), bytes);
        blocks.add(
          ImageBlock(src: relative, alt: block.alt, widthPx: block.widthPx),
        );
      } else {
        blocks.add(block);
      }
    }
    return blocks;
  }

  void _setStatus(String next) {
    if (!_disposed && _statusNotifier.value != next) {
      _statusNotifier.value = next;
    }
  }

  static bool _marksEqual(Map<String, dynamic> a, Map<String, dynamic> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key)) return false;
      final va = entry.value;
      final vb = b[entry.key];
      if (va is List && vb is List) {
        if (va.length != vb.length) return false;
        for (var i = 0; i < va.length; i++) {
          if (va[i] != vb[i]) return false;
        }
      } else if (va != vb) {
        return false;
      }
    }
    return true;
  }

  Future<void> _flushPendingExternalReloadIfSafe() async {
    if (!_pendingExternalReload ||
        !mounted ||
        _disposed ||
        _dirty ||
        _saving ||
        _loading ||
        _isDocx ||
        _editorComposing ||
        _imeVisible ||
        _editorFocused) {
      return;
    }
    _pendingExternalReload = false;
    await _reloadFromDiskNow();
  }

  Future<void> _reloadFromDiskNow() async {
    if (!mounted ||
        _disposed ||
        _dirty ||
        _saving ||
        _loading ||
        _isDocx ||
        _editorComposing ||
        _imeVisible ||
        _editorFocused) {
      return;
    }
    try {
      if (!await widget.library.repo.fs.exists(_path)) {
        if (mounted && !_dirty && !_saving && Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
        return;
      }
      final refreshed = await widget.library.repo.readNote(_path);
      if (!mounted ||
          _disposed ||
          _dirty ||
          _saving ||
          _editorComposing ||
          _imeVisible ||
          _editorFocused ||
          refreshed.hash == _hash) {
        return;
      }
      _hash = refreshed.hash;
      _html = refreshed.html.isEmpty ? '<p></p>' : refreshed.html;
      _raw = refreshed.markdown;
      _starred = refreshed.starred;
      _protected = refreshed.protected;
      _reasons = refreshed.reasons;
      if (_title.text != refreshed.editableTitle) {
        _title.text = refreshed.editableTitle;
        widget.host.session.title = _title.text;
      }
      _source.text = refreshed.markdown;
      if (_ready && !_protected && !_sourceMode) {
        final keepPos = _latestPosition ?? _savedPosition;
        if (keepPos != null && keepPos.hasVisualPosition) {
          await _js(
            'window.recordingEditor.setHtml(${jsonEncode(_displayHtml(_html))}, ${jsonEncode(keepPos.toEditorPayload())})',
            focusEditor: false,
          );
        } else {
          await _js(
            'window.recordingEditor.setHtml(${jsonEncode(_displayHtml(_html))})',
            focusEditor: false,
          );
        }
      }
      if (mounted) setState(() {});
    } catch (_) {}
  }

  void _bindSession() {
    if (widget.embedded) return;
    final session = widget.host.session;
    session.title = _title.text;
    session.activeEditingPath = _path;
    session.hasUnsavedChanges = () =>
        _dirty || _saving || _editorComposing || (_editorFocused && _imeVisible);
    session.reloadFromDiskIfClean = (changedPaths) async {
      if (!mounted || _dirty || _saving || _loading || _isDocx) return;
      if (!changedPaths.contains(_path)) return;
      if (_editorComposing || _imeVisible || _editorFocused) {
        _pendingExternalReload = true;
        return;
      }
      await _reloadFromDiskNow();
    };
    session.markdown = () async {
      if (_protected) return _raw;
      if (_sourceMode) return _source.text;
      final html = await _handle.readHtml?.call();
      if (html == null) return _raw;
      return writeMarkdown(htmlToBlocks(html));
    };
    session.selection = () async {
      final read = _handle.read;
      if (read == null || !_handle.ready) return null;
      final text = await read('window.recordingEditor.selection()');
      return text.trim().isEmpty ? null : text;
    };
    session.noteImages = () async {
      final markdown = await session.markdown?.call() ?? '';
      final sources = RegExp(r'\]\((assets/[^)\s]+)\)')
          .allMatches(markdown)
          .map((match) => Uri.decodeFull(match.group(1)!))
          .take(3);
      final images = NoteImages(fs, notebookOf(_path));
      final bytes = <Uint8List>[];
      for (final source in sources) {
        try {
          bytes.add(await images.read(source));
        } catch (_) {}
      }
      return bytes;
    };
    session.insertMarkdown = (markdown) async {
      if (_protected || _sourceMode || !_handle.ready) {
        _toast(
          "Content cannot be inserted into this Note right now.",
          localize: true,
        );
        return;
      }
      final parsed = parseMarkdown(markdown);
      final html = parsed.blocks.isEmpty
          ? blocksToHtml([
              ParagraphBlock(inlines: [TextRun(markdown)]),
            ])
          : blocksToHtml(parsed.blocks);
      await _js('window.recordingEditor.appendHtml(${jsonEncode(html)})');
      _markDirty();
    };
  }

  void _scheduleDebouncedSave({
    Duration delay = const Duration(milliseconds: 1200),
  }) {
    _timer?.cancel();
    _timer = Timer(delay, () {
      if (_disposed || !mounted) return;
      if (_editorComposing) {
        _scheduleDebouncedSave(delay: const Duration(milliseconds: 400));
        return;
      }
      unawaited(
        _save(backgroundDebounce: true).catchError((Object _) {}),
      );
    });
  }

  void _markDirty() {
    final wasDirty = _dirty;
    _saves.markDirty();
    _saveWaits = 0;
    _setStatus(AppText.notSaved);
    _scheduleDebouncedSave();
    // Only trigger full widget rebuild when PopScope.canPop transitions
    // from clean -> dirty; subsequent keystrokes update only the status capsule.
    if (mounted && !wasDirty) {
      setState(() {});
    }
  }

  Future<void> _js(String source, {bool focusEditor = true}) async {
    final fn = focusEditor ? _handle.run : (_handle.eval ?? _handle.run);
    if (fn == null) return;
    try {
      await fn(source);
    } catch (_) {
      // Ignore transient platform view teardown or pre-navigation calls.
    }
  }

  void _jumpToEdge(String edge) {
    final isTop = edge == 'top';
    _initialRestoreGuardTimer?.cancel();
    _initialPositionRestoring = false;
    _hasUserNavigatedPosition = true;
    if (isTop) {
      if (_startedUntitled && _editorFocused && _title.text.trim().isNotEmpty) {
        _blurBodyEditorForNativeInput();
        setState(() {});
      }
      _setScrolledPastTitle(false, force: true);
    }
    if (_protected) {
      if (_protectedScroll.hasClients) {
        final maxExtent = _protectedScroll.position.maxScrollExtent;
        final target = isTop ? 0.0 : maxExtent;
        _protectedScroll.jumpTo(target);
        if (!isTop && target > 96) _setScrolledPastTitle(true, force: true);
        _latestPosition = _basePositionForUpdate().copyWith(
          mode: 'protected',
          protectedOffset: target,
          scrollY: target,
          maxScrollY: maxExtent,
          ratio: isTop ? 0.0 : (maxExtent > 0 ? 1.0 : 0.0),
          atBottom: !isTop && maxExtent > 24,
          clearAnchor: true,
          path: _path,
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        _positionDirty = true;
        unawaited(_persistReadingPosition().catchError((Object _) {}));
      }
      return;
    }
    if (_sourceMode) {
      if (_sourceScroll.hasClients) {
        final maxExtent = _sourceScroll.position.maxScrollExtent;
        final target = isTop ? 0.0 : maxExtent;
        _sourceScroll.jumpTo(target);
        if (!isTop && target > 96) _setScrolledPastTitle(true, force: true);
        _latestPosition = _basePositionForUpdate().copyWith(
          mode: 'source',
          sourceOffset: target,
          sourceMaxExtent: maxExtent,
          sourceRatio: isTop ? 0.0 : (maxExtent > 0 ? 1.0 : 0.0),
          ratio: isTop ? 0.0 : (maxExtent > 0 ? 1.0 : 0.0),
          atBottom: !isTop && maxExtent > 24,
          clearAnchor: true,
          path: _path,
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        _positionDirty = true;
        unawaited(_persistReadingPosition().catchError((Object _) {}));
      }
      return;
    }
    _latestPosition = _basePositionForUpdate().copyWith(
      mode: 'visual',
      scrollY: isTop ? 0.0 : _basePositionForUpdate().maxScrollY,
      ratio: isTop ? 0.0 : 1.0,
      atBottom: !isTop,
      clearAnchor: true,
      path: _path,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    _positionDirty = true;
    unawaited(_persistReadingPosition().catchError((Object _) {}));
    unawaited(
      _js(
        'window.recordingEditor.scrollToEdge(${jsonEncode(edge)})',
        focusEditor: false,
      ),
    );
  }

  String _displayHtml(String html) {
    final book = notebookOf(_path);
    return htmlForEditor(_imageLayout?.apply(html) ?? html, (src) {
      final full = src.startsWith('$book/') ? src : libraryJoin(book, src);
      return widget.host.server.assetUrl(full);
    });
  }

  Future<void> _pushHtml() async {
    if (_pushed || _protected) return;
    final dark = Theme.of(context).brightness == Brightness.dark;
    await _js(
      'window.recordingEditor.theme(${jsonEncode(dark ? 'dark' : 'light')})',
      focusEditor: false,
    );
    await _js(
      'window.recordingEditor.setDocxChrome(${jsonEncode({'enabled': _isDocx, 'headers': _docxHeaders, 'footers': _docxFooters, 'defaultFont': _docxDefaultFont})})',
      focusEditor: false,
    );
    await _js(
      'window.recordingEditor.imageResizeEnabled(${!_isDocx})',
      focusEditor: false,
    );
    await _js(
      'window.recordingEditor.setAnnotationsEnabled($_canAnnotate)',
      focusEditor: false,
    );
    await _js(
      'window.recordingEditor.setContextMenuEnabled(${Platform.isWindows || Platform.isLinux || Platform.isMacOS})',
      focusEditor: false,
    );
    await _js(
      'window.recordingEditor.setCommentPreviews(${jsonEncode(_annotationPreviews)})',
      focusEditor: false,
    );
    final restorePos =
        (!widget.autoFocus &&
            !_hasUserNavigatedPosition &&
            _savedPosition != null &&
            _savedPosition!.hasVisualPosition)
        ? _savedPosition
        : null;
    if (restorePos != null) {
      _initialPositionRestoring = true;
      _initialRestoreGuardTimer?.cancel();
      _initialRestoreGuardTimer = Timer(const Duration(milliseconds: 2000), () {
        if (!mounted || _disposed) return;
        _initialPositionRestoring = false;
      });
      await _js(
        'window.recordingEditor.setHtml(${jsonEncode(_displayHtml(_html))}, ${jsonEncode(restorePos.toEditorPayload())})',
        focusEditor: false,
      );
    } else {
      await _js(
        'window.recordingEditor.setHtml(${jsonEncode(_displayHtml(_html))})',
        focusEditor: false,
      );
    }
    if (_isDocx && _canAnnotate && _annotationItems.isNotEmpty) {
      await _js(
        'window.recordingEditor.hydrateComments(${jsonEncode(_docxHydrationPayload())})',
        focusEditor: false,
      );
    }
    if (_titleFocus.hasFocus || _sourceFocus.hasFocus) {
      await _js('window.recordingEditor.blur()', focusEditor: false);
    } else if (widget.autoFocus) {
      await _js('window.recordingEditor.focus()');
    }
    _pushed = true;
  }

  Future<void> _scan() async {
    if (_imageBusy) return;
    setState(() => _imageBusy = true);
    try {
      await _scanImage();
    } finally {
      if (mounted) setState(() => _imageBusy = false);
    }
  }

  Future<void> _scanImage() async {
    if (_protected || _sourceMode || !_handle.ready || !_pushed) {
      _toast(
        "Wait for the visual editor. Protected files cannot be edited directly.",
        localize: true,
      );
      return;
    }
    await _js(
      'window.recordingEditor.captureScanSelection()',
      focusEditor: false,
    );
    await _save();
    if (!mounted || _dirty) return;
    final camera = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (context) {
        final paper = PaperPalette.of(context);
        final scheme = Theme.of(context).colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 0, 6, 10),
                  child: UiText(
                    AppText.scan,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: paper.subtleFill,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: paper.listDividerSoft),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (Platform.isAndroid) ...[
                        ListTile(
                          shape: const RoundedRectangleBorder(
                            borderRadius: BorderRadius.vertical(
                              top: Radius.circular(14),
                            ),
                          ),
                          leading: Icon(
                            Icons.photo_camera_outlined,
                            color: scheme.primary,
                          ),
                          title: const UiText(AppText.scanWithCamera),
                          onTap: () => Navigator.pop(context, true),
                        ),
                        Divider(height: 1, indent: 52, color: paper.hairline),
                      ],
                      ListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius: Platform.isAndroid
                              ? const BorderRadius.vertical(
                                  bottom: Radius.circular(14),
                                )
                              : BorderRadius.circular(14),
                        ),
                        leading: Icon(
                          Icons.photo_library_outlined,
                          color: scheme.primary,
                        ),
                        title: UiText(
                          Platform.isWindows
                              ? "Choose Image"
                              : AppText.chooseFromGallery,
                        ),
                        onTap: () => Navigator.pop(context, false),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (camera == null || !mounted) return;
    final service = ScanService();
    ScanImage? image;
    try {
      image = await service.pick(camera: camera);
      if (image == null || !mounted) return;
      final result = await Navigator.push<ScanResult>(
        context,
        MaterialPageRoute(
          builder: (_) => ScanPage(
            image: image!,
            service: service,
            vision:
                LlmModelRegistry.isGeminiId(
                  widget.host.settings.activeChatModelId,
                ) ||
                scanSupportsVision(
                  widget.host.settings.aiBaseUrl,
                  widget.host.settings.aiModel,
                ),
          ),
        ),
      );
      if (!mounted || result == null) return;
      if (result.image != null) {
        await _insertImageBytes(
          result.image!,
          imageExtension(result.image!),
          original: result.original,
        );
        await _save();
      } else if (result.ai != null) {
        if (!widget.host.settings.aiEnabled) {
          _toast(
            "Enable and configure AI in Settings to use it. Text extraction still works offline.",
            localize: true,
          );
          return;
        }
        widget.host.scanDraft = ScanAiDraft(
          image: result.ai!.image,
          text: result.ai!.text,
          description: result.ai!.description,
          noteTitle: _title.text,
        );
        widget.host.openAi();
      } else {
        final read = _handle.read;
        if (read == null || !_handle.ready) {
          throw StateError("The editor is not ready. Please retry.");
        }
        String? inserted;
        if (result.formatted) {
          final parsed = parseMarkdown(result.text.trim());
          final hasRichBlocks =
              parsed.blocks.length > 1 ||
              parsed.blocks.any(
                (b) =>
                    b is ListItemBlock ||
                    b is TableBlock ||
                    b is QuoteBlock ||
                    b is DividerBlock ||
                    (b is ParagraphBlock && b.level > 0),
              );
          if (hasRichBlocks) {
            final html = blocksToHtml(parsed.blocks);
            if (result.append) {
              await _js(
                'window.recordingEditor.appendHtml(${jsonEncode(html)})',
              );
              inserted = 'true';
            } else {
              final marker = 'PURENOTE_SCAN_${newId()}';
              final placed = await read(
                'window.recordingEditor.insertScanText(${jsonEncode(marker)},false)',
              );
              if (placed == 'true') {
                final currentHtml = await _handle.readHtml?.call() ?? '';
                if (currentHtml.contains(marker)) {
                  final blockPattern = RegExp('<p>\\s*${RegExp.escape(marker)}\\s*</p>');
                  final replaced = blockPattern.hasMatch(currentHtml)
                      ? currentHtml.replaceFirst(blockPattern, html)
                      : currentHtml.replaceFirst(marker, '</p>$html<p>');
                  await _js(
                    'window.recordingEditor.setHtml(${jsonEncode(replaced)})',
                  );
                  inserted = 'true';
                }
              }
            }
          }
        }
        inserted ??= await read(
          'window.recordingEditor.insertScanText(${jsonEncode(result.text)},${result.append})',
        );
        if (inserted != 'true') {
          throw StateError(
            "Insertion failed. The original content is unchanged. Please retry.",
          );
        }
        _markDirty();
        await _save();
      }
    } catch (error) {
      if (mounted) {
        _toast(
          error is PlatformException
              ? error.message ?? "Scanning failed. Please retry."
              : '$error'.replaceFirst('Bad state: ', ''),
        );
      }
    } finally {
      if (image != null) {
        try {
          await service.release(image);
        } catch (_) {
          /* Only owned cache; expired scans are retried later. */
        }
      }
    }
  }

  Future<void> _editMiniMap(String outline) async {
    final edited = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => MiniMapSheet(outline: outline),
    );
    if (!mounted) return;
    await _js('window.recordingEditor.finishMiniMap(${jsonEncode(edited)})',
        focusEditor: edited != null);
  }

  Future<void> _confirmTableRemoval(int at) async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final remove = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(zh ? '删除整个表格？' : 'Delete the entire table?'),
        content: Text(zh ? '删除所选行或列会移除表格和全部单元格内容。' :
            'This removes the table and all its cells.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const UiText(AppText.cancel)),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const UiText(AppText.delete)),
        ],
      ),
    );
    if (mounted && remove == true) {
      await _js('window.recordingEditor.deleteTableAt($at)');
    }
  }

  void _onMessage(EditorMessage message) {
    if (message.type == 'renderer-recovered') {
      _ready = false;
      _pushed = false;
      if (_latestPosition != null) {
        _savedPosition = _latestPosition;
        _hasUserNavigatedPosition = false;
      }
      if (mounted) setState(() {});
      return;
    }
    if (message.type == 'ready') {
      _ready = true;
      _pushHtml().whenComplete(() {
        if (mounted && _dirty) unawaited(_save().catchError((Object _) {}));
      });
    } else if (message.type == 'update' || message.type == 'save') {
      _markDirty();
      if (message.type == 'save') unawaited(_save().catchError((Object _) {}));
    } else if (message.type == 'edit-mini-map' && !_isDocx) {
      unawaited(_editMiniMap(message.data['outline'] as String));
    } else if (message.type == 'confirm-delete-table') {
      final at = message.data['at'];
      if (at is int && at >= 0) unawaited(_confirmTableRemoval(at));
    } else if (message.type == 'paste-image') {
      unawaited(_pasteImage('${message.data['dataUrl'] ?? ''}'));
    } else if (message.type == 'paste-video') {
      unawaited(
        _pasteVideo(
          dataUrl: '${message.data['dataUrl'] ?? ''}',
          fileName: '${message.data['name'] ?? ''}',
          mimeType: '${message.data['mime'] ?? ''}',
        ),
      );
    } else if (message.type == 'paste-clipboard-files') {
      unawaited(
        _pasteFilesFromClipboard(
          preferVideo: message.data['preferVideo'] == true,
        ),
      );
    } else if (message.type == 'video-open') {
      final rawAt = message.data['at'];
      final at = rawAt is num ? rawAt.toInt() : null;
      if (at == null) return;
      unawaited(
        _videoAction(
          '${message.data['src'] ?? ''}',
          at,
          action: '${message.data['action'] ?? 'external'}',
        ),
      );
    } else if (message.type == 'image-open') {
      final rawAt = message.data['at'];
      final at = rawAt is num ? rawAt.toInt() : null;
      if (at == null) return;
      final rawAction = message.data['action'];
      final action = rawAction is String && rawAction.isNotEmpty
          ? rawAction
          : null;
      if (action == 'menu') {
        // Anchored in-place image action popover is handled inside the editor.
        return;
      }
      unawaited(
        _imageActions(
          '${message.data['src'] ?? ''}',
          at,
          initialAction: action,
        ),
      );
    } else if (message.type == 'comment-open') {
      final id = '${message.data['id'] ?? ''}';
      final rawIds = message.data['ids'];
      final ids = rawIds is List
          ? rawIds.map((e) => '$e').where((e) => e.isNotEmpty).toList()
          : (id.isNotEmpty ? [id] : <String>[]);
      if (ids.length > 1) {
        unawaited(_openAnnotationGroup(ids));
      } else if (id.isNotEmpty) {
        unawaited(_openAnnotation(id));
      }
    } else if (message.type == 'comment-add-request') {
      final text = '${message.data['text'] ?? ''}';
      unawaited(_addAnnotationFromSelection(preCapturedText: text));
    } else if (message.type == 'translate-request') {
      final text = '${message.data['text'] ?? ''}';
      final markedCtx = '${message.data['markedContext'] ?? ''}'.trim();
      final ctx = markedCtx.isNotEmpty
          ? markedCtx
          : '${message.data['context'] ?? ''}';
      final prefix = message.data['prefix'] is String
          ? message.data['prefix'] as String
          : null;
      final suffix = message.data['suffix'] is String
          ? message.data['suffix'] as String
          : null;
      unawaited(
        _translateSelection(
          preCapturedText: text,
          preCapturedContext: ctx,
          preCapturedPrefix: prefix,
          preCapturedSuffix: suffix,
        ),
      );
    } else if (message.type == 'clipboard-copy') {
      final text = '${message.data['text'] ?? ''}';
      if (text.isNotEmpty) {
        unawaited(Clipboard.setData(ClipboardData(text: text)));
      }
    } else if (message.type == 'clipboard-paste') {
      unawaited(_pasteFromClipboard());
    } else if (message.type == 'mark-color-request') {
      unawaited(_pickMarkColor(false));
    } else if (message.type == 'mark-highlight-request') {
      unawaited(_pickMarkColor(true));
    } else if (message.type == 'composing') {
      final active = message.data['active'] == true;
      final wasComposing = _editorComposing;
      _editorComposing = active;
      if (wasComposing && !active) {
        if (_dirty && !_saving && (_timer == null || !_timer!.isActive)) {
          _scheduleDebouncedSave(delay: const Duration(milliseconds: 800));
        } else if (!_dirty &&
            !_saving &&
            !_imeVisible &&
            !_editorFocused &&
            _pendingExternalReload) {
          unawaited(_flushPendingExternalReloadIfSafe());
        }
      }
    } else if (message.type == 'state') {
      if (!_marksEqual(_marks, message.data)) {
        if (message.data['inTable'] == true && _marks['inTable'] != true && _toolbarScroll.hasClients) {
          _toolbarScroll.jumpTo(0);
        }
        _marks = message.data;
        if (mounted) setState(() {});
      }
    } else if (message.type == 'reading-position-restored') {
      _initialRestoreGuardTimer?.cancel();
      _initialPositionRestoring = false;
      if (message.data['userCancelled'] == true) {
        _hasUserNavigatedPosition = true;
      }
      final rawY = message.data['y'];
      final rawMax = message.data['max'];
      final y = rawY is num ? rawY.toDouble() : 0.0;
      final max = rawMax is num ? rawMax.toDouble() : 0.0;
      if (!_titleFocus.hasFocus) {
        if (y > 32 && max > 100) {
          _setScrolledPastTitle(true, force: true);
        } else if (y <= 6) {
          _setScrolledPastTitle(false, force: true);
        }
      }
    } else if (message.type == 'reading-position') {
      if (!_initialPositionRestoring) {
        final rawPos = message.data['position'];
        if (rawPos is Map) {
          _recordVisualScrollPayload(
            Map<String, dynamic>.from(rawPos),
            fromAnchorEvent: true,
          );
        }
      }
    } else if (message.type == 'scroll') {
      final rawY = message.data['y'];
      final rawDelta = message.data['delta'];
      final rawMax = message.data['max'];
      final y = rawY is num ? rawY.toDouble() : 0.0;
      final delta = rawDelta is num ? rawDelta.toDouble() : 0.0;
      final max = rawMax is num ? rawMax.toDouble() : 0.0;
      if (!_initialPositionRestoring) {
        _recordVisualScrollPayload(message.data, fromAnchorEvent: false);
      }
      if (y > 32 && delta > 0 && max > 100) {
        _setScrolledPastTitle(true);
      } else if (y <= 6 && (delta < 0 || y <= 1)) {
        _setScrolledPastTitle(false);
      }
    } else if (message.type == 'focus-change') {
      final focused = message.data['focused'] == true;
      var changed = _editorFocused != focused;
      if (focused) {
        if (_titleFocus.hasFocus) {
          _titleFocus.unfocus();
          changed = true;
        }
        if (_sourceFocus.hasFocus) {
          _sourceFocus.unfocus();
          changed = true;
        }
      }
      _editorFocused = focused;
      if (!focused && !_imeVisible && !_editorComposing && _pendingExternalReload) {
        unawaited(_flushPendingExternalReloadIfSafe());
      }
      if (changed && mounted) setState(() {});
    }
  }

  Future<void> _pasteImage(String dataUrl) async {
    try {
      final comma = dataUrl.indexOf(',');
      if (comma < 0) return;
      final bytes = base64Decode(dataUrl.substring(comma + 1));
      await _insertImageBytes(bytes, _extOf(bytes));
    } catch (error) {
      if (mounted) _toast('$error', localize: true);
    }
  }

  Future<void> _pasteVideo({
    required String dataUrl,
    required String fileName,
    required String mimeType,
  }) async {
    if (_imageBusy || _protected || _sourceMode || !_handle.ready) return;
    setState(() => _imageBusy = true);
    try {
      final comma = dataUrl.indexOf(',');
      if (comma < 0) return;
      final bytes = base64Decode(dataUrl.substring(comma + 1));
      await _insertVideoBytes(
        bytes,
        fileName: fileName,
        mimeType: mimeType,
      );
    } catch (error) {
      if (mounted) _toast('$error', localize: true);
    } finally {
      if (mounted) setState(() => _imageBusy = false);
    }
  }

  Future<bool> _pasteFilesFromClipboard({bool preferVideo = false}) async {
    if (_imageBusy || _protected || _sourceMode || !_handle.ready) return false;
    if (!Platform.isWindows) {
      if (preferVideo && mounted) {
        final zh = Localizations.localeOf(context).languageCode == 'zh';
        _toast(
          zh ? '视频较大，请点击底部工具栏「视频」按钮导入' : 'Video is large; use the Video button to import.',
          localize: false,
        );
      }
      return false;
    }
    final paths = await readFilePathsFromWindowsClipboard();
    if (!mounted || paths.isEmpty) {
      if (preferVideo && mounted) {
        final zh = Localizations.localeOf(context).languageCode == 'zh';
        _toast(
          zh ? '视频超过剪贴板直贴限制，请点击底部「视频」按钮导入' : 'Use the Video button to import large videos.',
          localize: false,
        );
      }
      return false;
    }
    final videoPaths = <String>[];
    final imagePaths = <String>[];
    for (final rawPath in paths) {
      final lower = rawPath.toLowerCase();
      if (isVideoAssetPath(lower)) {
        videoPaths.add(rawPath);
      } else if (RegExp(r'\.(png|jpe?g|gif|webp|bmp)$').hasMatch(lower)) {
        imagePaths.add(rawPath);
      }
    }
    if (videoPaths.isEmpty && imagePaths.isEmpty) return false;
    setState(() => _imageBusy = true);
    try {
      var insertedAny = false;
      if (videoPaths.isNotEmpty) {
        await _insertVideoFiles(videoPaths);
        insertedAny = true;
      }
      if (imagePaths.isNotEmpty) {
        final store = NoteImages(fs, notebookOf(_path));
        final images = <Map<String, String>>[];
        for (final p in imagePaths) {
          final file = File(p);
          if (!await file.exists()) continue;
          final bytes = await file.readAsBytes();
          final relative = await store.add(bytes);
          images.add({
            'src': widget.host.server.assetUrl(store.resolve(relative)),
            'vaultSrc': relative,
            'alt': '',
          });
        }
        if (images.isNotEmpty && mounted) {
          final inserted = await _handle.read?.call(
            'window.recordingEditor.insertImages(${jsonEncode(images)})',
          );
          if (inserted == 'true') {
            _markDirty();
            insertedAny = true;
          }
        }
      }
      if (insertedAny && mounted) {
        await _save();
      }
      return insertedAny;
    } catch (error) {
      if (mounted) _toast('$error', localize: true);
      return false;
    } finally {
      if (mounted) setState(() => _imageBusy = false);
    }
  }

  Future<void> _pasteFromClipboard() async {
    if (!_ready || _protected || _sourceMode) return;
    final chinese = mounted
        ? Localizations.localeOf(context).languageCode == 'zh'
        : true;
    try {
      if (Platform.isWindows) {
        final pastedMediaFiles = await _pasteFilesFromClipboard();
        if (pastedMediaFiles || !mounted) return;
      }
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text;
      if (!mounted) return;
      if (text != null && text.isNotEmpty) {
        final ok = await _handle.read?.call(
          'window.recordingEditor.insertClipboardText(${jsonEncode(text)})',
        );
        if (ok == 'true') {
          _markDirty();
          return;
        }
      }
      if (Platform.isWindows) {
        final imgBytes = await readImageFromWindowsClipboard();
        if (!mounted) return;
        if (imgBytes != null && imgBytes.isNotEmpty) {
          await _insertImageBytes(imgBytes, _extOf(imgBytes));
          return;
        }
      }
      if (mounted) {
        _toast(chinese ? '剪贴板为空' : 'Clipboard is empty');
      }
    } catch (error) {
      if (mounted) _toast('$error', localize: true);
    }
  }

  Future<void> _pickImage() async {
    if (_imageBusy || _protected || _sourceMode || !_handle.ready) return;
    await _js(
      'window.recordingEditor.captureScanSelection()',
      focusEditor: false,
    );
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.image,
      allowCompression: false,
      allowMultiple: true,
      withData: false,
    );
    if (picked == null || picked.files.isEmpty) return;
    if (!mounted) return;
    setState(() => _imageBusy = true);
    try {
      final images = <Map<String, String>>[];
      final store = NoteImages(fs, notebookOf(_path));
      for (final file in picked.files) {
        if (file.size > 50 * 1024 * 1024) {
          throw StateError('Choose a valid image under 50 MB');
        }
        final path = file.path;
        final bytes =
            file.bytes ??
            (path != null ? await File(path).readAsBytes() : null);
        if (bytes == null) {
          throw StateError('Unable to read the selected image.');
        }
        final relative = await store.add(bytes);
        images.add({
          'src': widget.host.server.assetUrl(store.resolve(relative)),
          'vaultSrc': relative,
          'alt': '',
        });
      }
      if (!mounted) return;
      final inserted = await _handle.read?.call(
        'window.recordingEditor.insertImages(${jsonEncode(images)})',
      );
      if (inserted != 'true') {
        throw StateError(
          'Insertion failed. The original content is unchanged. Please retry.',
        );
      }
      _markDirty();
      await _save();
    } catch (error) {
      _toast('$error', localize: true);
    } finally {
      if (mounted) setState(() => _imageBusy = false);
    }
  }

  Future<void> _insertImageBytes(
    List<int> bytes,
    String ext, {
    List<int>? original,
  }) async {
    final store = NoteImages(fs, notebookOf(_path));
    final relative = await store.add(bytes, original: original);
    final url = widget.host.server.assetUrl(store.resolve(relative));
    final inserted = await _handle.read?.call(
      'window.recordingEditor.insertImages(${jsonEncode([
        {'src': url, 'vaultSrc': relative, 'alt': ''},
      ])})',
    );
    if (inserted != 'true') {
      throw StateError(
        'Insertion failed. The original content is unchanged. Please retry.',
      );
    }
    _markDirty();
  }

  Future<void> _pickVideo() async {
    if (_imageBusy || _protected || _sourceMode || !_handle.ready) return;
    await _js(
      'window.recordingEditor.captureScanSelection()',
      focusEditor: false,
    );
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: supportedVideoExtensions.toList(growable: false),
      allowCompression: false,
      allowMultiple: true,
      withData: false,
    );
    if (picked == null || picked.files.isEmpty) return;
    if (!mounted) return;
    setState(() => _imageBusy = true);
    try {
      final store = NoteVideos(fs, notebookOf(_path));
      final videos = <Map<String, String>>[];
      for (final file in picked.files) {
        if (file.size > maxNoteVideoBytes) {
          throw StateError('Choose a valid video under 200 MB.');
        }
        final path = file.path;
        final relative = path != null && path.isNotEmpty
            ? await store.addFromFile(path)
            : await store.addBytes(
                file.bytes ??
                    (throw StateError('Unable to read the selected video.')),
                fileName: file.name,
              );
        final title = file.name.trim();
        videos.add({
          'src': widget.host.server.assetUrl(store.resolve(relative)),
          'vaultSrc': relative,
          'title': title,
        });
      }
      if (!mounted) return;
      final inserted = await _handle.read?.call(
        'window.recordingEditor.insertVideos(${jsonEncode(videos)})',
      );
      if (inserted != 'true') {
        throw StateError(
          'Insertion failed. The original content is unchanged. Please retry.',
        );
      }
      _markDirty();
      await _save();
    } catch (error) {
      _toast('$error', localize: true);
    } finally {
      if (mounted) setState(() => _imageBusy = false);
    }
  }

  Future<void> _insertVideoFiles(List<String> filePaths) async {
    final store = NoteVideos(fs, notebookOf(_path));
    final videos = <Map<String, String>>[];
    for (final filePath in filePaths) {
      final relative = await store.addFromFile(filePath);
      final sep = filePath.contains('\\') ? '\\' : '/';
      final name = filePath.split(sep).last.trim();
      videos.add({
        'src': widget.host.server.assetUrl(store.resolve(relative)),
        'vaultSrc': relative,
        'title': name,
      });
    }
    if (videos.isEmpty || !mounted) return;
    final inserted = await _handle.read?.call(
      'window.recordingEditor.insertVideos(${jsonEncode(videos)})',
    );
    if (inserted != 'true') {
      throw StateError(
        'Insertion failed. The original content is unchanged. Please retry.',
      );
    }
    _markDirty();
  }

  Future<void> _insertVideoBytes(
    List<int> bytes, {
    String? fileName,
    String? mimeType,
  }) async {
    final store = NoteVideos(fs, notebookOf(_path));
    final relative = await store.addBytes(
      bytes,
      fileName: fileName,
      mimeType: mimeType,
    );
    final url = widget.host.server.assetUrl(store.resolve(relative));
    final inserted = await _handle.read?.call(
      'window.recordingEditor.insertVideos(${jsonEncode([
        {'src': url, 'vaultSrc': relative, 'title': (fileName ?? '').trim()},
      ])})',
    );
    if (inserted != 'true') {
      throw StateError(
        'Insertion failed. The original content is unchanged. Please retry.',
      );
    }
    _markDirty();
    await _save();
  }

  Future<void> _videoAction(
    String source,
    int at, {
    required String action,
  }) async {
    if (_imageBusy || _protected || _sourceMode) return;
    if (action == 'delete') {
      final removed = await _handle.read?.call(
        'window.recordingEditor.removeVideo($at, ${jsonEncode(source)})',
      );
      if (removed == 'true') {
        _markDirty();
        await _save();
      }
      return;
    }
    if (action == 'external' && source.isNotEmpty) {
      try {
        final full = NoteVideos(fs, notebookOf(_path)).resolve(source);
        await openVaultEntry(fs, full);
      } catch (error) {
        if (mounted) _toast('$error', localize: true);
      }
    }
  }

  Future<void> _imageActions(
    String source,
    int at, {
    String? initialAction,
  }) async {
    if (_imageBusy || _protected || _sourceMode) return;
    final action =
        initialAction ??
        await showDialog<String>(
          context: context,
          builder: (context) {
            final paper = PaperPalette.of(context);
            final scheme = Theme.of(context).colorScheme;
            final items = [
              (
                'recognize',
                'Recognize Text / Table',
                Icons.document_scanner_outlined,
                false,
                true,
              ),
              ('view', 'View Image', Icons.fullscreen_rounded, false, false),
              ('ai', 'Ask AI', Icons.auto_awesome_outlined, false, false),
              if (Platform.isAndroid || Platform.isWindows)
                ('copy', 'Copy Image', Icons.copy_rounded, false, false),
              (
                'delete',
                'Delete Image',
                Icons.delete_outline_rounded,
                true,
                false,
              ),
            ];
            return Dialog(
              backgroundColor: paper.sheet,
              surfaceTintColor: Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: BorderSide(color: paper.listDividerSoft),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < items.length; i++) ...[
                        if (items[i].$4 && i > 0)
                          Divider(height: 8, indent: 12, endIndent: 12, color: paper.hairline),
                        ListTile(
                          dense: true,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(11),
                          ),
                          leading: Icon(
                            items[i].$3,
                            size: 20,
                            color: items[i].$4
                                ? scheme.error
                                : items[i].$5
                                ? scheme.primary
                                : paper.ink,
                          ),
                          title: UiText(
                            items[i].$2,
                            style: TextStyle(
                              fontWeight: items[i].$5
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: items[i].$4
                                  ? scheme.error
                                  : items[i].$5
                                  ? scheme.primary
                                  : paper.ink,
                            ),
                          ),
                          onTap: () => Navigator.pop(context, items[i].$1),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        );
    if (!mounted || action == null) return;
    try {
      if (action == 'delete') {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const UiText('Delete Image'),
            content: const UiText(
              'Remove this image block? The attachment file is retained for shared references, undo and backups.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const UiText(AppText.cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const UiText(AppText.delete),
              ),
            ],
          ),
        );
        if (confirmed != true || !mounted) return;
        final removed = await _handle.read?.call(
          'window.recordingEditor.removeImage($at, ${jsonEncode(source)})',
        );
        if (removed != 'true') {
          throw StateError('The image changed. Please reopen its menu.');
        }
        _markDirty();
        await _save();
        return;
      }
      if (action == 'ai' &&
          (!widget.host.settings.aiEnabled ||
              (!LlmModelRegistry.isGeminiId(
                    widget.host.settings.activeChatModelId,
                  ) &&
                  !scanSupportsVision(
                    widget.host.settings.aiBaseUrl,
                    widget.host.settings.aiModel,
                  )))) {
        _toast(
          'This model does not declare image support. Return to Scan and use Extract Text.',
          localize: true,
        );
        return;
      }
      final bytes = await NoteImages(fs, notebookOf(_path)).read(source);
      if (!mounted) return;
      if (action == 'recognize') {
        await _recognizeAndApplyImage(source, at, bytes);
      } else if (action == 'view') {
        await Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) =>
                NoteImageViewer(bytes: bytes, title: source.split('/').last),
          ),
        );
      } else if (action == 'ai') {
        widget.host.scanDraft = ScanAiDraft(
          image: bytes,
          noteTitle: _title.text,
          description: 'Image mode: this image and your question are sent only after you confirm in the AI panel.',
        );
        widget.host.openAi();
      } else if (action == 'copy') {
        if (Platform.isWindows) {
          await copyImageToWindowsClipboard(bytes);
        } else if (Platform.isAndroid) {
          await ScanService.channel.invokeMethod<void>('copyImage', {
            'bytes': bytes,
            'extension': imageExtension(bytes),
          });
        } else {
          throw StateError('Unable to copy image. Please retry.');
        }
        _toast('Image copied.', localize: true);
      }
    } catch (error) {
      _toast('$error', localize: true);
    }
  }

  Future<void> _recognizeAndApplyImage(
    String source,
    int at,
    Uint8List bytes,
  ) async {
    final settings = widget.host.settings;
    final quick = settings.aiEnabled
        ? await widget.host.resolveQuickAiRequest()
        : null;
    if (!mounted) return;
    final quickModel = quick?.target.model;
    final quickReady = quick?.target.ready ?? false;
    final visionProfile = settings.aiProfile('vision');
    final useCustomVisionProfile = !visionProfile.inherited;
    final visionBaseUrl = useCustomVisionProfile
        ? visionProfile.baseUrl.trim()
        : (quick?.baseUrl ?? settings.aiBaseUrl.trim());
    final visionModel = useCustomVisionProfile
        ? visionProfile.model.trim()
        : (quickModel?.effectiveApiModel ?? settings.aiModel.trim());
    final visionApiKey = useCustomVisionProfile
        ? (quick?.deepSeekApiKey ?? '')
        : (quick?.apiKey ?? '');
    final visionProviderModelId = useCustomVisionProfile
        ? ''
        : (quickModel?.id ?? '');
    final canUseVisionAi =
        settings.aiEnabled &&
        visionApiKey.isNotEmpty &&
        (useCustomVisionProfile
            ? supportsVisionRecognitionModel(visionBaseUrl, visionModel)
            : (quickModel?.spec.supportsVision == true ||
                  supportsVisionRecognitionModel(visionBaseUrl, visionModel)));
    final canUseTextAiPolish =
        settings.aiEnabled && quickReady && quickModel != null;

    final result = await showDesktopSpringDialog<ImageRecognizeDialogResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ImageRecognizeDialog(
        imageBytes: bytes,
        imageTitle: source.split('/').last,
        recognizer: NoteImageRecognizer(llmRouter: widget.host.llmRouter),
        canUseVisionAi: canUseVisionAi,
        visionProviderModelId: visionProviderModelId,
        visionBaseUrl: visionBaseUrl,
        visionApiKey: visionApiKey,
        visionModel: visionModel,
        visionThinkingLevel: quick?.target.thinkingLevel,
        canUseTextAiPolish: canUseTextAiPolish,
        polishProviderModelId: quickModel?.id ?? '',
        polishCloudBaseUrl: settings.aiBaseUrl,
        polishCloudApiKey: quick?.deepSeekApiKey ?? '',
        polishCloudModelName: settings.aiModel,
        polishGeminiBaseUrl: geminiOfficialBaseUrl,
        polishGeminiApiKey: quick?.geminiApiKey ?? '',
        polishThinkingLevel: quick?.target.thinkingLevel,
      ),
    );
    if (!mounted || result == null) return;
    final html = recognizedMarkdownToEditorHtml(result.markdown);
    if (html.trim().isEmpty) {
      _toast(
        'No text found. Try another OCR language or a clearer, upright image.',
        localize: true,
      );
      return;
    }
    final method = result.mode == ImageRecognizeApplyMode.replaceImage
        ? 'replaceImageWithHtml'
        : 'insertHtmlAfterImage';
    final applied = await _handle.read?.call(
      'window.recordingEditor.$method($at, ${jsonEncode(source)}, ${jsonEncode(html)})',
    );
    if (applied != 'true') {
      throw StateError('The image changed. Please reopen its menu.');
    }
    _markDirty();
    await _save();
    if (!mounted) return;
    _toast(
      result.mode == ImageRecognizeApplyMode.replaceImage
          ? 'Replaced image with recognized content. Undo restores the image.'
          : 'Inserted recognized content below the image.',
      localize: true,
    );
  }

  Future<void> _save({
    bool force = false,
    bool backgroundDebounce = false,
    String? titleSnapshot,
    String? sourceSnapshot,
  }) {
    if (_protected || !_dirty) return Future<void>.value();
    final joining = _saving;
    if (!joining && !_sourceMode && (!_handle.ready || !_pushed)) {
      _setStatus(AppText.notSaved);
      if (!_disposed && _saveWaits < 25) {
        _saveWaits++;
        _scheduleDebouncedSave(delay: const Duration(milliseconds: 400));
      }
      return Future<void>.value();
    }
    final repo = widget.library.repo;
    final docx = _isDocx;
    ({String title, String html, bool starred})? written;

    Future<void> write() async {
      if (docx) return _saveDocx(force: force);
      if (_sourceMode) {
        return _saveSource(
          repo: repo,
          force: force,
          titleSnapshot: titleSnapshot,
          sourceSnapshot: sourceSnapshot,
        );
      }
      final title = titleSnapshot ?? (_disposed ? '' : _title.text);
      final starred = _starred;
      final html = await _handle.readHtml?.call();
      if (html == null || html.isEmpty) {
        throw StateError(
          "Unable to read the editor. Changes have not been saved.",
        );
      }
      // WebView can report the same transaction after the native edit.
      // Re-read every revision, but persist identical content only once
      // within this flush. A later save must still check for disk conflicts.
      final snapshot = (title: title, html: html, starred: starred);
      if (written == snapshot) return;
      final saved = await repo.saveNote(
        relativePath: _path,
        expectedHash: _hash,
        title: title,
        html: html,
        starred: starred,
        force: force,
      );
      final oldPath = _path;
      _path = saved.relativePath;
      if (mounted && !_disposed) {
        widget.host.session.activeEditingPath = _path;
      }
      _hash = saved.hash;
      _html = saved.html;
      _raw = saved.markdown;
      await _imageLayout?.save(html);
      written = snapshot;
      if (oldPath != _path) {
        final knownPos = _latestPosition ?? _savedPosition;
        if (knownPos != null) {
          unawaited(
            ReadingPositionStore.of(repo)
                .saveNote(
                  entryId: _noteId,
                  relativePath: _path,
                  position: knownPos,
                )
                .catchError((Object _) {}),
          );
        }
      }
    }

    final pending = _saves.flush(write, drainAll: !backgroundDebounce);
    // Let the queue see every save request, but resolve conflicts only once.
    if (joining) return _saveFuture!;
    return _saveFuture = _finishSave(pending, backgroundDebounce);
  }

  Future<void> _finishSave(Future<void> pending, bool backgroundDebounce) async {
    var conflict = false;
    _setStatus("Saving");
    try {
      await pending;
      _modifiedInSession = true;
      _setStatus(_dirty ? AppText.notSaved : AppText.saved);
      if (backgroundDebounce &&
          _dirty &&
          !_disposed &&
          mounted &&
          (_timer == null || !_timer!.isActive)) {
        _scheduleDebouncedSave();
      }
    } on SaveConflict {
      _setStatus("Save Conflict");
      conflict = true;
    } catch (error) {
      _setStatus("Save Failed");
      if (mounted) _toast('$error');
    } finally {
      if (mounted && !_dirty) {
        setState(() {});
      }
    }
    if (conflict && mounted) await _resolveConflict();
  }

  Future<void> _saveSource({
    required VaultRepository repo,
    required bool force,
    String? titleSnapshot,
    String? sourceSnapshot,
  }) async {
    final sourceText = sourceSnapshot ?? (_disposed ? _raw : _source.text);
    final titleText = titleSnapshot ?? (_disposed ? '' : _title.text);
    final parsed = parseMarkdown(sourceText);
    if (parsed.protected) {
      throw StateError(
        "This Markdown contains unsupported content. Saving stopped to protect the original.",
      );
    }
    final saved = await repo.saveNote(
      relativePath: _path,
      expectedHash: _hash,
      title: titleText,
      html: blocksToHtml(parsed.blocks),
      starred: _starred,
      force: force,
    );
    _path = saved.relativePath;
    _hash = saved.hash;
    _html = saved.html.isEmpty ? '<p></p>' : saved.html;
    _raw = saved.markdown;
  }

  Future<void> _toggleSourceMode() async {
    if (!_sourceMode) {
      await _persistReadingPosition(
        captureFromEditor:
            _handle.ready && _pushed && !_initialPositionRestoring,
      );
      if (_handle.ready) {
        try {
          final liveHtml = await _handle.readHtml?.call();
          if (liveHtml != null && liveHtml.isNotEmpty) {
            _html = liveHtml;
          }
        } catch (_) {}
      }
      _source.text = writeMarkdown(htmlToBlocks(_html)).trimRight();
      if (mounted) {
        setState(() => _sourceMode = true);
        _scheduleNativeInitialRestore(
          _sourceScroll,
          mode: 'source',
          position: _latestPosition ?? _savedPosition,
        );
      }
      return;
    }
    if (_sourceScroll.hasClients) {
      final maxExtent = _sourceScroll.position.maxScrollExtent;
      final offset = _sourceScroll.offset.clamp(0.0, maxExtent);
      final ratio = maxExtent > 0 ? (offset / maxExtent).clamp(0.0, 1.0) : 0.0;
      final atBottom = maxExtent > 24 && (maxExtent - offset) <= 32;
      _latestPosition = _basePositionForUpdate().copyWith(
        mode: 'source',
        sourceOffset: offset,
        sourceMaxExtent: maxExtent,
        sourceRatio: ratio,
        ratio: ratio,
        atBottom: atBottom,
        scrollY: 0,
        clearAnchor: true,
        path: _path,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      _savedPosition = _latestPosition;
      _positionDirty = true;
      _hasUserNavigatedPosition = false;
      unawaited(_persistReadingPosition().catchError((Object _) {}));
    }
    final parsed = parseMarkdown(_source.text);
    if (parsed.protected) {
      _toast(
        'This Markdown contains unsupported content. Saving stopped to protect the original.',
        localize: true,
      );
      return;
    }
    _html = parsed.blocks.isEmpty ? '<p></p>' : blocksToHtml(parsed.blocks);
    _pushed = false;
    if (!mounted) return;
    setState(() => _sourceMode = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_sourceMode && _handle.ready) {
        _pushHtml();
      }
    });
  }

  Future<void> _saveDocx({required bool force}) async {
    final title = _title.text;
    final current = await fs.readBytes(_path);
    if (!force && sha256Bytes(current) != _hash) {
      throw const SaveConflict("The file changed outside PureNote.");
    }
    final html = await _handle.readHtml?.call();
    if (html == null) {
      throw StateError(
        "Unable to read the editor. Changes have not been saved.",
      );
    }
    final blocks = htmlToBlocks(html, allowRichTable: true);
    final images = await _imageMap(blocks);
    if (!_keptOriginal && _originalBytes != null) {
      await widget.library.repo.keepOriginalDocx(_path, _originalBytes!);
      _keptOriginal = true;
    }
    final bytes = writeDocx(blocks, images, baseBytes: _originalBytes);
    final book = notebookOf(_path);
    final stem = sanitizeFileName(
      title.trim().isEmpty ? AppText.untitled : title.trim(),
    );
    var next = _path;
    if (!_path.endsWith('/$stem.docx')) {
      var index = 2;
      var candidate = libraryJoin(book, '$stem.docx');
      while (candidate != _path && await fs.exists(candidate)) {
        candidate = libraryJoin(book, '$stem-$index.docx');
        index++;
      }
      next = candidate;
    }
    await fs.writeBytesAtomic(next, bytes);
    if (next != _path) {
      await widget.library.repo.appearances.moveEntry(_path, next);
      await fs.delete(_path);
    }
    _path = next;
    _originalBytes = bytes;
    _hash = sha256Bytes(bytes);
  }

  Future<Map<String, Uint8List>> _imageMap(List<Block> blocks) async {
    final book = notebookOf(_path);
    final images = <String, Uint8List>{};
    for (final block in blocks) {
      if (block is! ImageBlock) continue;
      final full = block.src.startsWith('$book/')
          ? block.src
          : libraryJoin(book, block.src);
      if (await fs.exists(full)) {
        images[block.src] = Uint8List.fromList(await fs.readBytes(full));
      }
    }
    return images;
  }

  Future<void> _resolveConflict() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const UiText("This Note Changed Elsewhere"),
        content: const UiText(
          "Keep your edits, use the version on disk, or keep both.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, 'disk'),
            child: const UiText("Use Disk Version"),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'both'),
            child: const UiText("Keep Both"),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'mine'),
            child: const UiText("Keep My Edits"),
          ),
        ],
      ),
    );
    if (choice == 'mine') {
      _saves.markDirty();
      await _save(force: true);
    } else if (choice == 'both') {
      await _keepBoth();
    } else if (choice == 'disk') {
      _saves.discard();
      _pushed = false;
      _loading = true;
      if (mounted) setState(() {});
      await _load();
    }
  }

  Future<void> _keepBoth() async {
    final html = _sourceMode
        ? blocksToHtml(parseMarkdown(_source.text).blocks)
        : await _handle.readHtml?.call();
    if (html == null) return;
    final copy = await widget.library.createNote(title: "${_title.text} Copy");
    await widget.library.repo.saveNote(
      relativePath: copy.relativePath,
      expectedHash: (await widget.library.repo.readNote(copy.relativePath))
          .hash,
      title: "${_title.text} Copy",
      html: html,
      starred: false,
    );
    _saves.discard();
    _toast("Saved as a copy", localize: true);
    _pushed = false;
    await _load();
  }

  Future<void> _makeEditableCopy() async {
    final parsed = parseNoteSource(await fs.readString(_path));
    final blocks = <Block>[
      ...parsed.body.blocks,
      if (parsed.rawBody.trim().isNotEmpty)
        CodeBlock(language: 'markdown', code: parsed.rawBody),
    ];
    final copy = await widget.library.createNote(title: "${_title.text} Copy");
    await widget.library.repo.saveNote(
      relativePath: copy.relativePath,
      expectedHash: (await widget.library.repo.readNote(copy.relativePath))
          .hash,
      title: "${_title.text} Copy",
      html: blocksToHtml(blocks),
      starred: false,
    );
    if (!mounted) return;
    _toast("Editable copy created. The original is unchanged.", localize: true);
    await Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => NoteEditorPage(
          library: widget.library,
          host: widget.host,
          relativePath: copy.relativePath,
        ),
      ),
    );
  }

  Future<void> _export(String kind) async {
    final stem = sanitizeFileName(
      _title.text.trim().isEmpty ? AppText.untitled : _title.text.trim(),
    );
    if (_protected) {
      // Restricted documents must be copied, never rebuilt from their preview.
      final ext = _isDocx ? 'docx' : 'md';
      await _saveExport(stem, ext, await fs.readBytes(_path), original: true);
      return;
    }
    List<Block> blocks;
    if (_sourceMode) {
      blocks = parseMarkdown(_source.text).blocks;
    } else {
      final html = await _handle.readHtml?.call();
      blocks = html == null
          ? const []
          : htmlToBlocks(html, allowRichTable: _isDocx);
    }
    late final String ext;
    late final List<int> bytes;
    if (kind == 'docx') {
      ext = 'docx';
      bytes = writeDocx(
        blocks,
        await _imageMap(blocks),
        baseBytes: _isDocx ? _originalBytes : null,
      );
    } else if (kind == 'txt') {
      ext = 'txt';
      bytes = utf8.encode('${_plain(blocks)}\n');
    } else {
      ext = 'md';
      bytes = utf8.encode(
        writeNoteSource(
          fields: {
            'title': _title.text.trim(),
            'updated': DateTime.now().toIso8601String(),
          },
          blocks: blocks,
        ),
      );
    }
    await _saveExport(stem, ext, bytes);
  }

  Future<void> _saveExport(
    String stem,
    String ext,
    List<int> bytes, {
    bool original = false,
  }) async {
    final path = await FilePicker.platform.saveFile(
      fileName: '$stem.$ext',
      type: FileType.custom,
      allowedExtensions: [ext],
      bytes: Uint8List.fromList(bytes),
    );
    if (path == null) return;
    if (!Platform.isAndroid) await File(path).writeAsBytes(bytes, flush: true);
    _toast(
      original
          ? "Original file saved without rewriting its content."
          : AppText.exported,
    );
  }

  String _plain(List<Block> blocks) {
    final lines = <String>[];
    for (final block in blocks) {
      switch (block) {
        case ParagraphBlock():
          lines.add(plainInlines(block.inlines));
        case ListItemBlock():
          final mark = switch (block.kind) {
            ListKind.bullet => '- ',
            ListKind.ordered => '- ',
            ListKind.task => block.checked ? '[x] ' : '[ ] ',
          };
          lines.add(
            '${'  ' * block.indent}$mark${plainInlines(block.inlines)}',
          );
        case QuoteBlock():
          lines.add(plainInlines(block.inlines));
        case CodeBlock():
          lines.add(block.code);
        case DividerBlock():
          lines.add('---');
        case ImageBlock():
          lines.add(block.alt.isEmpty ? block.src : block.alt);
        case VideoBlock():
          lines.add(block.title.isEmpty ? block.src : block.title);
        case TableBlock():
          for (final row in block.rows) {
            lines.add(row.map((cell) => plainInlines(cell.inlines)).join('\t'));
          }
      }
    }
    return lines.join('\n');
  }

  List<Map<String, String>> _docxHydrationPayload() {
    return _annotationItems
        .map(
          (item) => <String, String>{
            'id': '${item['id'] ?? ''}',
            'quote': '${item['quote'] ?? ''}',
            'prefix': '${item['prefix'] ?? ''}',
            'suffix': '${item['suffix'] ?? ''}',
          },
        )
        .where((e) => e['id']!.isNotEmpty && e['quote']!.trim().isNotEmpty)
        .toList();
  }

  Future<({String prefix, String suffix})> _captureCommentAnchorOffsets() async {
    try {
      final raw = await _handle.read?.call(
        'JSON.stringify(window.recordingEditor.captureCommentAnchorContext())',
      );
      if (raw != null && raw.trim().isNotEmpty) {
        var decoded = jsonDecode(raw);
        if (decoded is String) decoded = jsonDecode(decoded);
        if (decoded is Map) {
          return (
            prefix: '${decoded['prefix'] ?? ''}',
            suffix: '${decoded['suffix'] ?? ''}',
          );
        }
      }
    } catch (_) {}
    return (prefix: '', suffix: '');
  }

  Future<void> _refreshAnnotationMeta({
    bool syncToEditor = true,
    bool hydrateDocx = false,
  }) async {
    if (_noteId.isEmpty || _protected) {
      _annotationCount = 0;
      _annotationItems = const [];
      _annotationPreviews = const {};
      return;
    }
    try {
      final chinese = mounted
          ? Localizations.localeOf(context).languageCode == 'zh'
          : true;
      final result = await AnnotationStore(fs).list(_noteId);
      final previews = <String, String>{};
      for (final item in result.items) {
        final id = '${item['id'] ?? ''}';
        final body = annotationPlainPreview(
          '${item['body'] ?? ''}',
          chinese: chinese,
        ).trim();
        if (id.isNotEmpty && body.isNotEmpty) {
          previews[id] = body;
        }
      }
      _annotationItems = result.items;
      _annotationCount = result.items.length;
      _annotationPreviews = previews;
      if (syncToEditor && _ready && !_protected && !_sourceMode) {
        await _js(
          'window.recordingEditor.setCommentPreviews(${jsonEncode(_annotationPreviews)})',
          focusEditor: false,
        );
        if (hydrateDocx && _isDocx && _annotationItems.isNotEmpty) {
          await _js(
            'window.recordingEditor.hydrateComments(${jsonEncode(_docxHydrationPayload())})',
            focusEditor: false,
          );
        }
      }
      if (mounted) setState(() {});
    } catch (_) {
      // Keep existing counts when sidecar metadata cannot be read.
    }
  }

  String _formatAnnotationStamp(String raw, {required bool chinese}) {
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return '';
    return formatWhen(parsed, chinese: chinese);
  }

  Widget _annotationQuoteBox(
    BuildContext context,
    String quote, {
    int maxLines = 3,
    String? label,
    bool selectable = false,
  }) {
    final paper = PaperPalette.of(context);
    final quoteStyle = TextStyle(
      fontSize: 13,
      height: 1.48,
      color: paper.inkMuted,
    );
    final cleanQuote = quote.trim().replaceAll(RegExp(r'\s+'), ' ');
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(11, 8, 12, 8),
      decoration: BoxDecoration(
        color: paper.amberSoft,
        borderRadius: BorderRadius.circular(10),
        border: Border(
          left: BorderSide(color: paper.amberGlow, width: 3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (label != null && label.isNotEmpty) ...[
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: paper.amberGlow,
              ),
            ),
            const SizedBox(height: 3),
          ],
          if (selectable)
            SelectableText(cleanQuote, style: quoteStyle)
          else
            Text(
              cleanQuote,
              maxLines: maxLines,
              overflow: TextOverflow.ellipsis,
              style: quoteStyle,
            ),
        ],
      ),
    );
  }

  Future<({String action, String text})?> _annotationDialog({
    required String quote,
    String initial = '',
    bool isEdit = false,
    int existingCount = 0,
    int overlapCount = 0,
  }) async {
    final input = AnnotationRichTextController(text: initial);
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    ModalRoute<dynamic>? dialogRoute;
    try {
      return await showDialog<({String action, String text})>(
        context: context,
        builder: (dialogCtx) {
          dialogRoute = ModalRoute.of(dialogCtx);
          final paper = PaperPalette.of(dialogCtx);
          final maxW = math.min(540.0, MediaQuery.sizeOf(dialogCtx).width - 48);
          void submit() {
            final clean = input.text.trim();
            if (clean.isEmpty) return;
            Navigator.pop(dialogCtx, (action: 'save', text: clean));
          }

          return CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.enter, control: true):
                  submit,
              const SingleActivator(LogicalKeyboardKey.enter, meta: true):
                  submit,
            },
            child: AlertDialog(
              titlePadding: const EdgeInsets.fromLTRB(22, 18, 16, 8),
              contentPadding: const EdgeInsets.fromLTRB(22, 6, 22, 12),
              actionsPadding: const EdgeInsets.fromLTRB(16, 4, 18, 14),
              title: Row(
                children: [
                  Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: paper.amberSoft,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Icon(
                      isEdit
                          ? Icons.edit_note_rounded
                          : Icons.add_comment_outlined,
                      size: 17,
                      color: paper.amberGlow,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      isEdit
                          ? (chinese ? '编辑批注' : 'Edit Annotation')
                          : (chinese ? '添加批注' : 'Add Annotation'),
                      style: Theme.of(dialogCtx).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (!isEdit && existingCount > 0)
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 30),
                        padding: const EdgeInsets.symmetric(horizontal: 9),
                        textStyle: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      onPressed: () => Navigator.pop(
                        dialogCtx,
                        (action: 'list', text: ''),
                      ),
                      child: Text(
                        chinese
                            ? '全部批注 ($existingCount)'
                            : 'All ($existingCount)',
                      ),
                    ),
                ],
              ),
              content: SizedBox(
                width: maxW,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (quote.trim().isNotEmpty) ...[
                        _annotationQuoteBox(
                          dialogCtx,
                          quote,
                          label: chinese ? '选中文字' : 'Selected Text',
                          selectable: true,
                        ),
                        if (!isEdit && overlapCount > 0) ...[
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Icon(
                                Icons.layers_outlined,
                                size: 13.5,
                                color: paper.amberGlow,
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  chinese
                                      ? '所选范围包含 $overlapCount 条已有批注，保存后将叠加显示'
                                      : 'Overlaps $overlapCount existing annotation(s) — will stack cleanly',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: paper.inkMuted,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 10),
                      ],
                      AnnotationRichComposer(
                        controller: input,
                        chinese: chinese,
                        showCtrlEnterHint: Platform.isWindows,
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogCtx),
                  child: const UiText(AppText.cancel),
                ),
                FilledButton(
                  key: const ValueKey('annotation-save-btn'),
                  onPressed: submit,
                  child: Text(
                    isEdit
                        ? (chinese ? '保存修改' : 'Save')
                        : (chinese ? '保存批注' : 'Save Annotation'),
                  ),
                ),
              ],
            ),
          );
        },
      );
    } finally {
      if (dialogRoute != null) {
        unawaited(dialogRoute!.completed.whenComplete(input.dispose));
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) => input.dispose());
      }
    }
  }

  Future<Map<String, String>> _annotationAnchors() async {
    final raw = await _handle.read?.call(
      'JSON.stringify(window.recordingEditor.commentAnchors())',
    );
    var decoded = jsonDecode(raw ?? '{}');
    if (decoded is String) decoded = jsonDecode(decoded);
    return decoded is Map
        ? decoded.map((key, value) => MapEntry('$key', '$value'))
        : {};
  }

  Future<void> _focusAnnotationInEditor(String id) async {
    if (!_ready || _protected || _sourceMode) return;
    await _js(
      'window.recordingEditor.focusComment(${jsonEncode(id)})',
      focusEditor: false,
    );
  }

  Future<void> _handleToolbarAnnotationsTap() async {
    if (!_ready || _sourceMode || !_canAnnotate) {
      return;
    }
    final selected =
        await _handle.read?.call(
          'window.recordingEditor.captureCommentSelection()',
        ) ??
        '';
    if (!mounted) return;
    if (selected.trim().isNotEmpty) {
      await _addAnnotationFromSelection(preCapturedText: selected);
      return;
    }
    await _showAnnotations();
  }

  Future<void> _dismissSelectionOverlayForDialog({
    bool hideKeyboard = true,
  }) async {
    _clearResumeIme();
    _editorFocused = false;
    if (hideKeyboard) {
      FocusManager.instance.primaryFocus?.unfocus();
      try {
        await SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
      } catch (_) {}
    }
    if (_handle.ready && !_protected && !_sourceMode) {
      await _js(
        'window.recordingEditor.dismissSelectionChrome()',
        focusEditor: false,
      );
    }
    final dismissNative = _handle.dismissNativeSelection;
    if (dismissNative != null) {
      try {
        await dismissNative(hideKeyboard: hideKeyboard);
      } catch (_) {}
    } else {
      final release = _handle.releaseNativeFocus;
      if (release != null) {
        try {
          await release();
        } catch (_) {}
      }
    }
    if (mounted && '${_marks['selection'] ?? ''}'.isNotEmpty) {
      setState(() {
        _marks = {..._marks, 'selection': ''};
      });
    }
    if (Platform.isAndroid) {
      // Allow Android's floating ActionMode & selection handles to tear down
      // before presenting the modal dialog on top of the PlatformView.
      await Future<void>.delayed(const Duration(milliseconds: 35));
    }
  }

  Future<void> _translateSelection({
    String? preCapturedText,
    String? preCapturedContext,
    String? preCapturedPrefix,
    String? preCapturedSuffix,
  }) async {
    if (!_ready || _sourceMode || _annotationBusy) return;
    _annotationBusy = true;
    try {
      final chinese = Localizations.localeOf(context).languageCode == 'zh';
      var selected = (preCapturedText ?? '').trim();
      var surrounding = (preCapturedContext ?? '').trim();
      var anchorPrefix = preCapturedPrefix ?? '';
      var anchorSuffix = preCapturedSuffix ?? '';
      if (selected.isEmpty) {
        final raw = await _handle.read?.call(
          'JSON.stringify(window.recordingEditor.captureTranslationSelection())',
        );
        if (raw != null && raw.trim().isNotEmpty) {
          try {
            var decoded = jsonDecode(raw);
            if (decoded is String) decoded = jsonDecode(decoded);
            if (decoded is Map) {
              selected = '${decoded['text'] ?? ''}'.trim();
              final marked = '${decoded['markedContext'] ?? ''}'.trim();
              surrounding = marked.isNotEmpty
                  ? marked
                  : '${decoded['context'] ?? ''}'.trim();
              anchorPrefix = '${decoded['prefix'] ?? ''}';
              anchorSuffix = '${decoded['suffix'] ?? ''}';
            }
          } catch (_) {}
        }
      }
      if (!mounted) return;
      if (selected.isEmpty) {
        _toast(
          chinese ? '请先选中需要翻译的文字' : 'Select text first to translate.',
        );
        return;
      }

      await _dismissSelectionOverlayForDialog(hideKeyboard: true);
      if (!mounted) return;

      final quick = await widget.host.resolveQuickAiRequest();
      if (!mounted) return;
      final canAnnotate = _canAnnotate;
      final canReplace = !_protected;

      await showSelectionTranslationDialog(
        context: context,
        sourceText: selected,
        surroundingContext: surrounding.isEmpty ? null : surrounding,
        baseUrl: quick.baseUrl,
        apiKey: quick.apiKey,
        model: quick.target.model.effectiveApiModel.isNotEmpty
            ? quick.target.model.effectiveApiModel
            : widget.host.settings.aiModel,
        providerModelId: quick.target.model.id,
        thinkingLevel: quick.target.thinkingLevel,
        llmRouter: widget.host.llmRouter,
        onSaveAsAnnotation: canAnnotate
            ? (translated) async {
                final clean = translated.trim();
                if (clean.isEmpty) return false;
                try {
                  await widget.library.repo.tree.save();
                  final item = await AnnotationStore(fs).create(
                    _noteId,
                    selected,
                    clean,
                    prefix: anchorPrefix.isEmpty ? null : anchorPrefix,
                    suffix: anchorSuffix.isEmpty ? null : anchorSuffix,
                  );
                  final applyExpr = _isDocx
                      ? 'window.recordingEditor.applyComment(${jsonEncode(item['id'])}, {emitUpdate: false})'
                      : 'window.recordingEditor.applyComment(${jsonEncode(item['id'])})';
                  final ok = await _handle.read?.call(applyExpr);
                  await _refreshAnnotationMeta();
                  if (ok != 'true') {
                    if (mounted) {
                      _toast(
                        "The text moved. Your annotation was saved for reattachment.",
                        localize: true,
                      );
                    }
                    return true;
                  }
                  if (_isDocx) {
                    if (mounted) {
                      _toast(chinese ? '已存为批注' : 'Saved as annotation');
                    }
                    return true;
                  }
                  _markDirty();
                  await _save();
                  if (mounted) {
                    if (_dirty) {
                      _toast(
                        "Annotation saved, but its text anchor has not been saved. Please retry.",
                        localize: true,
                      );
                    } else {
                      _toast(chinese ? '已存为批注' : 'Saved as annotation');
                    }
                  }
                  return true;
                } catch (_) {
                  if (mounted) {
                    _toast(
                      "Unable to read or save annotations. The original Note is retained.",
                      localize: true,
                    );
                  }
                  return false;
                }
              }
            : null,
        onReplace: canReplace
            ? (translated) async {
                final clean = translated.trim();
                if (clean.isEmpty) return false;
                final ok = await _handle.read?.call(
                  'window.recordingEditor.replaceCommentSelection(${jsonEncode(clean)})',
                );
                if (ok != 'true') {
                  if (mounted) {
                    _toast(
                      chinese
                          ? '原选区已变动，请重新选中后再替换'
                          : 'Selection changed. Select the text again to replace.',
                    );
                  }
                  return false;
                }
                _markDirty();
                if (mounted) {
                  _toast(chinese ? '已替换为译文' : 'Replaced with translation');
                }
                return true;
              }
            : null,
      );
    } finally {
      _annotationBusy = false;
    }
  }

  Future<void> _addAnnotationFromSelection({String? preCapturedText}) async {
    if (!_ready || _sourceMode || !_canAnnotate || _annotationBusy) {
      return;
    }
    _annotationBusy = true;
    try {
      final chinese = Localizations.localeOf(context).languageCode == 'zh';
      var selected = (preCapturedText ?? '').trim().isNotEmpty
          ? preCapturedText!
          : (await _handle.read?.call(
                'window.recordingEditor.captureCommentSelection()',
              ) ??
              '');
      if (selected.trim().isEmpty) {
        if (_annotationCount > 0) {
          _annotationBusy = false;
          await _showAnnotations();
          return;
        }
        _toast(
          chinese ? '请先选中文字，再添加批注' : 'Select text first to add an annotation.',
        );
        return;
      }
      final status =
          await _handle.read?.call('window.recordingEditor.canApplyComment()') ??
          'ok';
      if (!mounted) return;
      if (status == 'empty') {
        _toast(
          chinese ? '请先选中文字，再添加批注' : 'Select text first to add an annotation.',
        );
        return;
      }
      final anchorOffsets = await _captureCommentAnchorOffsets();
      if (!mounted) return;
      var overlapCount = 0;
      if (status.startsWith('overlap:')) {
        final rawIds = status.substring('overlap:'.length);
        overlapCount = rawIds
            .split(',')
            .where((e) => e.trim().isNotEmpty)
            .length;
      } else if (status.startsWith('existing:')) {
        overlapCount = 1;
      }

      await _dismissSelectionOverlayForDialog(hideKeyboard: false);
      if (!mounted) return;

      final result = await _annotationDialog(
        quote: selected,
        existingCount: _annotationCount,
        overlapCount: overlapCount,
      );
      if (result == null || !mounted) return;
      if (result.action == 'list') {
        _annotationBusy = false;
        await _showAnnotations(preCaptured: selected);
        return;
      }
      final text = result.text.trim();
      if (text.isEmpty) return;

      await widget.library.repo.tree.save();
      final item = await AnnotationStore(fs).create(
        _noteId,
        selected,
        text,
        prefix: anchorOffsets.prefix.isEmpty ? null : anchorOffsets.prefix,
        suffix: anchorOffsets.suffix.isEmpty ? null : anchorOffsets.suffix,
      );
      final applyExpr = _isDocx
          ? 'window.recordingEditor.applyComment(${jsonEncode(item['id'])}, {emitUpdate: false})'
          : 'window.recordingEditor.applyComment(${jsonEncode(item['id'])})';
      final ok = await _handle.read?.call(applyExpr);
      await _refreshAnnotationMeta();
      if (ok != 'true') {
        _toast(
          "The text moved. Your annotation was saved for reattachment.",
          localize: true,
        );
        return;
      }
      if (_isDocx) {
        if (mounted) {
          _toast(chinese ? '已保存批注' : 'Annotation saved');
        }
        return;
      }
      _markDirty();
      await _save();
      if (_dirty) {
        _toast(
          "Annotation saved, but its text anchor has not been saved. Please retry.",
          localize: true,
        );
      }
    } catch (_) {
      if (mounted) {
        _toast(
          "Unable to read or save annotations. The original Note is retained.",
          localize: true,
        );
      }
    } finally {
      _annotationBusy = false;
    }
  }

  Future<void> _showAnnotations({String? preCaptured}) async {
    if (!_ready || !_canAnnotate) return;
    try {
      final selected =
          preCaptured ??
          (await _handle.read?.call(
                'window.recordingEditor.captureCommentSelection()',
              ) ??
              '');
      final anchors = await _annotationAnchors();
      final result = await AnnotationStore(fs).list(_noteId);
      bool linked(Map<String, dynamic> item) =>
          anchors[item['id']] == item['quote'];
      if (!mounted) return;
      final chinese = Localizations.localeOf(context).languageCode == 'zh';
      final action = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (sheetCtx) {
          final paper = PaperPalette.of(sheetCtx);
          final scheme = Theme.of(sheetCtx).colorScheme;
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheetCtx).height * .76,
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                      child: Row(
                        children: [
                          Icon(
                            Icons.comment_outlined,
                            size: 19,
                            color: paper.amberGlow,
                          ),
                          const SizedBox(width: 8),
                          UiText(
                            AppText.annotations,
                            style: Theme.of(sheetCtx).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          if (result.items.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7.5,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: paper.amberSoft,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                '${result.items.length}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: paper.amberGlow,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (result.unreadable > 0)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                        child: UiText(
                          "Some annotations could not be read. Original files are retained.",
                          style: TextStyle(
                            fontSize: 12.5,
                            color: paper.inkMuted,
                          ),
                        ),
                      ),
                    if (selected.trim().isNotEmpty) ...[
                      Material(
                        color: paper.amberSoft,
                        clipBehavior: Clip.antiAlias,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: BorderSide(
                            color: paper.amberGlow.withValues(alpha: 0.36),
                          ),
                        ),
                        child: InkWell(
                          onTap: () => Navigator.pop(sheetCtx, 'new'),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.add_comment_outlined,
                                  size: 19,
                                  color: paper.amberGlow,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        chinese
                                            ? '为选中文字添加批注'
                                            : 'Annotate Selected Text',
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                          color: paper.ink,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        selected.trim().replaceAll(
                                          RegExp(r'\s+'),
                                          ' ',
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: paper.inkMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 18,
                                  color: paper.amberGlow,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    if (result.items.isEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 22,
                        ),
                        decoration: BoxDecoration(
                          color: paper.subtleFill,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: paper.listDividerSoft),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.add_comment_outlined,
                              size: 26,
                              color: paper.inkSubtle,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              chinese ? '暂无批注' : 'No annotations yet',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: paper.ink,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              chinese
                                  ? '选中正文中的任意文字即可点击气泡或工具栏添加批注'
                                  : 'Select any text in the note to add an annotation.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: paper.inkMuted,
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      Flexible(
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: result.items.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 8),
                          itemBuilder: (_, i) {
                            final item = result.items[i];
                            final id = '${item['id']}';
                            final isLinked = linked(item);
                            final stamp = _formatAnnotationStamp(
                              '${item['updated'] ?? item['created'] ?? ''}',
                              chinese: chinese,
                            );
                            return Material(
                              color: paper.surface,
                              clipBehavior: Clip.antiAlias,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                                side: BorderSide(color: paper.menuBorder),
                              ),
                              child: InkWell(
                                onTap: () => Navigator.pop(sheetCtx, 'open:$id'),
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    13,
                                    11,
                                    10,
                                    10,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      _annotationQuoteBox(
                                        sheetCtx,
                                        '${item['quote']}',
                                        maxLines: 2,
                                      ),
                                      const SizedBox(height: 8),
                                      AnnotationBodyView(
                                        '${item['body']}',
                                        compact: true,
                                        selectable: false,
                                        chinese: chinese,
                                      ),
                                      const SizedBox(height: 7),
                                      Row(
                                        children: [
                                          Icon(
                                            isLinked
                                                ? Icons.check_circle_outline_rounded
                                                : Icons.link_off_rounded,
                                            size: 13.5,
                                            color: isLinked
                                                ? paper.jade
                                                : paper.amberGlow,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            isLinked
                                                ? (stamp.isNotEmpty
                                                    ? stamp
                                                    : (chinese
                                                        ? '已关联原文'
                                                        : 'Linked'))
                                                : (chinese
                                                    ? '待重新关联'
                                                    : 'Needs reattachment'),
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: isLinked
                                                  ? paper.inkSubtle
                                                  : paper.amberGlow,
                                              fontWeight: isLinked
                                                  ? FontWeight.w500
                                                  : FontWeight.w600,
                                            ),
                                          ),
                                          const Spacer(),
                                          if (isLinked)
                                            TextButton.icon(
                                              style: TextButton.styleFrom(
                                                minimumSize: const Size(0, 28),
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                    ),
                                                foregroundColor: scheme.primary,
                                              ),
                                              onPressed: () => Navigator.pop(
                                                sheetCtx,
                                                'locate:$id',
                                              ),
                                              icon: const Icon(
                                                Icons.my_location_rounded,
                                                size: 14,
                                              ),
                                              label: Text(
                                                chinese ? '定位' : 'Locate',
                                                style: const TextStyle(
                                                  fontSize: 12,
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      );
      if (action == null || !mounted) return;
      if (action == 'new') {
        await _addAnnotationFromSelection(preCapturedText: selected);
      } else if (action.startsWith('locate:')) {
        await _focusAnnotationInEditor(action.substring('locate:'.length));
      } else if (action.startsWith('open:')) {
        final id = action.substring('open:'.length);
        await _openAnnotation(
          id,
          selected: selected,
          linked: result.items.any((item) => item['id'] == id && linked(item)),
        );
      }
    } catch (_) {
      if (mounted) {
        _toast(
          "Unable to read or save annotations. The original Note is retained.",
          localize: true,
        );
      }
    }
  }

  Future<void> _openAnnotationGroup(List<String> ids) async {
    try {
      final store = AnnotationStore(fs);
      final items = <Map<String, dynamic>>[];
      for (final rawId in ids) {
        final item = await store.read(rawId);
        if (item != null && item['noteId'] == _noteId) {
          items.add(item);
        }
      }
      if (!mounted) return;
      if (items.isEmpty) {
        _toast("No annotation data was found for this Note.", localize: true);
        return;
      }
      if (items.length == 1) {
        await _openAnnotation('${items.first['id']}');
        return;
      }
      // Show shorter (more specific inner) quote first, then outer sentence annotations.
      items.sort(
        (a, b) => '${a['quote']}'.length.compareTo('${b['quote']}'.length),
      );
      final anchors = await _annotationAnchors();
      if (!mounted) return;
      final chinese = Localizations.localeOf(context).languageCode == 'zh';
      var selectedIdx = 0;
      final action = await showDialog<({String op, String id})>(
        context: context,
        builder: (dialogCtx) {
          return StatefulBuilder(
            builder: (dialogCtx, setLocalState) {
              final paper = PaperPalette.of(dialogCtx);
              final scheme = Theme.of(dialogCtx).colorScheme;
              final item = items[selectedIdx];
              final id = '${item['id']}';
              final body = '${item['body']}';
              final attached = anchors[id] == item['quote'];
              final stamp = _formatAnnotationStamp(
                '${item['updated'] ?? item['created'] ?? ''}',
                chinese: chinese,
              );
              final hasTable = annotationContainsTable(body);
              final maxW = math.min(
                hasTable ? 600.0 : 500.0,
                MediaQuery.sizeOf(dialogCtx).width - 40,
              );
              return AlertDialog(
                titlePadding: const EdgeInsets.fromLTRB(22, 18, 18, 8),
                contentPadding: const EdgeInsets.fromLTRB(22, 6, 22, 12),
                actionsPadding: const EdgeInsets.fromLTRB(14, 4, 18, 14),
                title: Row(
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: paper.amberSoft,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Icon(
                        Icons.layers_outlined,
                        size: 16.5,
                        color: paper.amberGlow,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            chinese
                                ? '重叠批注 (${items.length})'
                                : 'Overlapping Annotations (${items.length})',
                            style: Theme.of(dialogCtx).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          if (stamp.isNotEmpty)
                            Text(
                              stamp,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: paper.inkSubtle,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                content: SizedBox(
                  width: maxW,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (var i = 0; i < items.length; i++) ...[
                                if (i > 0) const SizedBox(width: 6),
                                ChoiceChip(
                                  key: ValueKey('overlap-ann-tab-$i'),
                                  selected: i == selectedIdx,
                                  visualDensity: VisualDensity.compact,
                                  label: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 160,
                                    ),
                                    child: Text(
                                      '${items[i]['quote']}'
                                          .trim()
                                          .replaceAll(RegExp(r'\s+'), ' '),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ),
                                  onSelected: (_) =>
                                      setLocalState(() => selectedIdx = i),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                        _annotationQuoteBox(
                          dialogCtx,
                          '${item['quote']}',
                          maxLines: 4,
                          label: chinese ? '原文摘录' : 'Quoted Text',
                          selectable: true,
                        ),
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(13),
                          decoration: BoxDecoration(
                            color: paper.subtleFill,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: paper.listDividerSoft),
                          ),
                          child: AnnotationBodyView(
                            body,
                            chinese: chinese,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    style: TextButton.styleFrom(foregroundColor: scheme.error),
                    onPressed: () =>
                        Navigator.pop(dialogCtx, (op: 'delete', id: id)),
                    child: const UiText(AppText.delete),
                  ),
                  if (attached)
                    TextButton(
                      onPressed: () =>
                          Navigator.pop(dialogCtx, (op: 'locate', id: id)),
                      child: Text(chinese ? '定位' : 'Locate'),
                    ),
                  TextButton(
                    onPressed: () =>
                        Navigator.pop(dialogCtx, (op: 'edit', id: id)),
                    child: const UiText("Edit"),
                  ),
                  FilledButton.tonal(
                    onPressed: () => Navigator.pop(dialogCtx),
                    child: const UiText(AppText.close),
                  ),
                ],
              );
            },
          );
        },
      );
      if (action == null || !mounted) return;
      final target = items.firstWhere((e) => '${e['id']}' == action.id);
      if (action.op == 'locate') {
        await _focusAnnotationInEditor(action.id);
      } else if (action.op == 'edit') {
        final edited = await _annotationDialog(
          quote: '${target['quote']}',
          initial: '${target['body']}',
          isEdit: true,
        );
        if (edited != null &&
            edited.action == 'save' &&
            edited.text.isNotEmpty) {
          await store.update(action.id, body: edited.text);
          await _refreshAnnotationMeta();
        }
      } else if (action.op == 'delete') {
        await _confirmAndDeleteAnnotation(action.id, anchors: anchors);
      }
    } catch (_) {
      if (mounted) {
        _toast(
          "Annotation action failed. Original data is retained.",
          localize: true,
        );
      }
    }
  }

  Future<void> _confirmAndDeleteAnnotation(
    String id, {
    required Map<String, String> anchors,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const UiText("Delete This Annotation?"),
        content: const UiText(
          "The annotation will be moved to the vault's Trash.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const UiText(AppText.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (anchors.containsKey(id)) {
      if (_isDocx) {
        await _js(
          'window.recordingEditor.removeComment(${jsonEncode(id)}, {emitUpdate: false})',
          focusEditor: false,
        );
      } else {
        await _js('window.recordingEditor.removeComment(${jsonEncode(id)})');
        _markDirty();
        await _save();
        if (_dirty) {
          _toast(
            "The Note has not been saved. The annotation was not deleted.",
            localize: true,
          );
          return;
        }
      }
    }
    await AnnotationStore(fs).archive(id);
    await _refreshAnnotationMeta();
  }

  Future<void> _openAnnotation(
    String id, {
    String selected = '',
    bool? linked,
  }) async {
    try {
      final store = AnnotationStore(fs);
      final item = await store.read(id);
      if (item == null || item['noteId'] != _noteId) {
        if (mounted) {
          _toast("No annotation data was found for this Note.", localize: true);
        }
        return;
      }
      final anchors = await _annotationAnchors();
      final attached = linked ?? (anchors[id] == item['quote']);
      if (!mounted) return;
      final chinese = Localizations.localeOf(context).languageCode == 'zh';
      final body = '${item['body']}';
      final hasTable = annotationContainsTable(body);
      final stamp = _formatAnnotationStamp(
        '${item['updated'] ?? item['created'] ?? ''}',
        chinese: chinese,
      );
      final choice = await showDialog<String>(
        context: context,
        builder: (dialogCtx) {
          final paper = PaperPalette.of(dialogCtx);
          final scheme = Theme.of(dialogCtx).colorScheme;
          final maxW = math.min(
            hasTable ? 600.0 : 480.0,
            MediaQuery.sizeOf(dialogCtx).width - 40,
          );
          return AlertDialog(
            titlePadding: const EdgeInsets.fromLTRB(22, 18, 18, 8),
            contentPadding: const EdgeInsets.fromLTRB(22, 6, 22, 12),
            actionsPadding: const EdgeInsets.fromLTRB(14, 4, 18, 14),
            title: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: paper.amberSoft,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(
                    attached
                        ? Icons.comment_outlined
                        : Icons.link_off_rounded,
                    size: 16.5,
                    color: paper.amberGlow,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      UiText(
                        attached
                            ? AppText.annotations
                            : "Annotation - Needs Reattachment",
                        style: Theme.of(dialogCtx).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      if (stamp.isNotEmpty)
                        Text(
                          stamp,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: paper.inkSubtle,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: maxW,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _annotationQuoteBox(
                      dialogCtx,
                      '${item['quote']}',
                      maxLines: 4,
                      label: chinese ? '原文摘录' : 'Quoted Text',
                      selectable: true,
                    ),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(13),
                      decoration: BoxDecoration(
                        color: paper.subtleFill,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: paper.listDividerSoft),
                      ),
                      child: AnnotationBodyView(
                        body,
                        chinese: chinese,
                      ),
                    ),
                    if (!attached && selected.trim().isNotEmpty) ...[
                      const SizedBox(height: 12),
                      _annotationQuoteBox(
                        dialogCtx,
                        selected,
                        maxLines: 2,
                        label: chinese ? '待关联的新选文字' : 'New Selection',
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                style: TextButton.styleFrom(foregroundColor: scheme.error),
                onPressed: () => Navigator.pop(dialogCtx, 'delete'),
                child: const UiText(AppText.delete),
              ),
              if (attached)
                TextButton(
                  onPressed: () => Navigator.pop(dialogCtx, 'locate'),
                  child: Text(chinese ? '定位' : 'Locate'),
                ),
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx, 'edit'),
                child: const UiText("Edit"),
              ),
              if (!attached && selected.trim().isNotEmpty)
                FilledButton(
                  onPressed: () => Navigator.pop(dialogCtx, 'attach'),
                  child: const UiText("Attach to Selection"),
                )
              else
                FilledButton.tonal(
                  onPressed: () => Navigator.pop(dialogCtx),
                  child: const UiText(AppText.close),
                ),
            ],
          );
        },
      );
      if (choice == null || !mounted) return;
      if (choice == 'locate') {
        await _focusAnnotationInEditor(id);
      } else if (choice == 'edit') {
        final edited = await _annotationDialog(
          quote: '${item['quote']}',
          initial: body,
          isEdit: true,
        );
        if (edited != null &&
            edited.action == 'save' &&
            edited.text.isNotEmpty) {
          await store.update(id, body: edited.text);
          await _refreshAnnotationMeta();
        }
      } else if (choice == 'attach') {
        final anchorOffsets = await _captureCommentAnchorOffsets();
        final reassignExpr = _isDocx
            ? 'window.recordingEditor.reassignComment(${jsonEncode(id)}, {emitUpdate: false})'
            : 'window.recordingEditor.reassignComment(${jsonEncode(id)})';
        final ok = await _handle.read?.call(reassignExpr);
        if (ok != 'true') {
          _toast(
            "The selection changed. Select the text again.",
            localize: true,
          );
          return;
        }
        if (!_isDocx) {
          _markDirty();
          await _save();
          if (_dirty) {
            _toast(
              "The anchor has not been saved. Please retry.",
              localize: true,
            );
            return;
          }
        }
        await store.update(
          id,
          quote: selected,
          prefix: anchorOffsets.prefix,
          suffix: anchorOffsets.suffix,
        );
        await _refreshAnnotationMeta();
      } else if (choice == 'delete') {
        await _confirmAndDeleteAnnotation(id, anchors: anchors);
      }
    } catch (_) {
      if (mounted) {
        _toast(
          "Annotation action failed. Original data is retained.",
          localize: true,
        );
      }
    }
  }

  Future<void> _pickMarkColor(bool highlight) async {
    final captured = await _handle.read?.call(
      'window.recordingEditor.captureFormatSelection()',
    );
    if (captured != 'true') {
      _toast("Select text first.", localize: true);
      return;
    }
    final dismissNative = _handle.dismissNativeSelection;
    if (dismissNative != null) {
      try {
        await dismissNative(hideKeyboard: true);
      } catch (_) {}
    }
    if (!mounted) return;
    final choices = highlight
        ? <(String, String, Color)>[
            ('yellow', AppText.yellow, const Color(0xffffef91)),
            ('green', AppText.green, const Color(0xffaee6bc)),
            ('blue', AppText.blue, const Color(0xffacd3f8)),
            ('pink', AppText.pink, const Color(0xfff6bbd5)),
          ]
        : <(String, String, Color)>[
            ('red', AppText.red, const Color(0xffaa2836)),
            ('orange', AppText.orange, const Color(0xff955000)),
            ('green', AppText.green, const Color(0xff17613c)),
            ('blue', AppText.blue, const Color(0xff204f9d)),
            ('purple', AppText.purple, const Color(0xff6d3692)),
            ('gray', AppText.gray, const Color(0xff555d6b)),
          ];
    final value = await showDesktopSpringDialog<String>(
      context: context,
      builder: (dialogCtx) {
        final paper = PaperPalette.of(dialogCtx);
        final tokens = paper.tokens;
        final dark = tokens.isDark;
        return LiquidGlassDialog(
          maxWidth: 400,
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: UiText(
                      highlight ? AppText.highlight : AppText.textColor,
                      style: Theme.of(dialogCtx).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  LiquidGlassButton(
                    variant: LiquidGlassVariant.ghost,
                    height: 30,
                    fontSize: 12,
                    label: uiLabel(
                      dialogCtx,
                      highlight
                          ? AppText.removeHighlight
                          : AppText.defaultTextColor,
                    ),
                    onPressed: () => Navigator.pop(dialogCtx, 'clear'),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final (id, label, color) in choices)
                    Tooltip(
                      message: uiLabel(dialogCtx, label),
                      child: SpringPressScale(
                        pressedScale: 0.94,
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () => Navigator.pop(dialogCtx, id),
                            child: Semantics(
                              label: uiLabel(dialogCtx, label),
                              button: true,
                              child: Container(
                                width: 44,
                                height: 44,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [
                                      Color.lerp(color, Colors.white, 0.22)!,
                                      color,
                                    ],
                                  ),
                                  border: Border.all(
                                    color: dark
                                        ? Colors.white.withValues(alpha: 0.20)
                                        : Colors.white.withValues(alpha: 0.45),
                                    width: 1.5,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: color.withValues(alpha: 0.34),
                                      blurRadius: 10,
                                      spreadRadius: -2,
                                      offset: const Offset(0, 3),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
    if (value == null || !mounted) return;
    final applied = await _handle.read?.call(
      'window.recordingEditor.${highlight ? 'setHighlight' : 'setTextColor'}(${value == 'clear' ? 'null' : jsonEncode(value)})',
    );
    if (applied == 'true') {
      _markDirty();
      await _js('void 0');
    } else {
      _toast("The text selection changed. Select it again.", localize: true);
    }
  }

  String _shortFontLabel(String? raw) {
    final text = (raw ?? _docxDefaultFont ?? '').trim();
    if (text.isEmpty) return uiLabel(context, 'Font');
    final parts = text
        .split(',')
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return uiLabel(context, 'Font');
    final primary = parts.firstWhere(
      (p) => RegExp(r'[\u4e00-\u9fff]').hasMatch(p),
      orElse: () => parts.first,
    );
    if (primary.length <= 6) return primary;
    return '${primary.substring(0, 5)}…';
  }

  Future<void> _pickFontFamily() async {
    if (_handle.ready) {
      try {
        await _handle.read?.call(
          'window.recordingEditor.captureFormatSelection()',
        );
      } catch (_) {}
    }
    if (!mounted) return;
    final currentFont = ('${_marks['font'] ?? ''}').trim();
    final commonNames = _commonFonts.map((e) => e.$1.toLowerCase()).toSet();
    final docFonts = <String>[];
    void addDocFont(String? f) {
      final clean = (f ?? '').trim();
      if (clean.isEmpty) return;
      if (commonNames.contains(clean.toLowerCase())) return;
      if (docFonts.any((e) => e.toLowerCase() == clean.toLowerCase())) return;
      docFonts.add(clean);
    }

    addDocFont(currentFont);
    addDocFont(_docxDefaultFont);
    for (final f in _docxFonts) {
      addDocFont(f);
    }

    final chosen = await showDesktopSpringDialog<String>(
      context: context,
      builder: (dialogCtx) {
        final paper = PaperPalette.of(dialogCtx);
        final tokens = paper.tokens;
        return LiquidGlassDialog(
          maxWidth: 440,
          maxHeight: MediaQuery.sizeOf(dialogCtx).height * 0.72,
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: UiText(
                        'Font',
                        style: Theme.of(dialogCtx).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                    LiquidGlassButton(
                      variant: LiquidGlassVariant.ghost,
                      height: 30,
                      fontSize: 12,
                      label: uiLabel(dialogCtx, 'Default Font'),
                      onPressed: () => Navigator.pop(dialogCtx, '__clear__'),
                    ),
                    const SizedBox(width: 4),
                    LiquidGlassButton(
                      variant: LiquidGlassVariant.glass,
                      height: 30,
                      iconSize: 16,
                      icon: Icons.close_rounded,
                      onPressed: () => Navigator.pop(dialogCtx),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 6),
                  child: UiText(
                    'Common Fonts',
                    style: Theme.of(dialogCtx).textTheme.labelMedium?.copyWith(
                      color: paper.inkMuted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                for (var i = 0; i < _commonFonts.length; i++) ...[
                  if (i > 0) const SizedBox(height: 8),
                  LiquidCard(
                    radius: 14,
                    elevation: 0.45,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    onTap: () => Navigator.pop(dialogCtx, _commonFonts[i].$1),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _commonFonts[i].$1,
                                style: TextStyle(
                                  fontFamily: _commonFonts[i].$3,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: paper.ink,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                _commonFonts[i].$2,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: paper.inkMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (currentFont.toLowerCase() ==
                            _commonFonts[i].$1.toLowerCase())
                          Icon(
                            Icons.check_circle_rounded,
                            size: 19,
                            color: tokens.accentText,
                          ),
                      ],
                    ),
                  ),
                ],
                if (docFonts.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 6),
                    child: UiText(
                      'Document Fonts',
                      style: Theme.of(dialogCtx).textTheme.labelMedium
                          ?.copyWith(
                            color: paper.inkMuted,
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final f in docFonts)
                        LiquidGlassButton(
                          variant: currentFont.toLowerCase() == f.toLowerCase()
                              ? LiquidGlassVariant.primary
                              : LiquidGlassVariant.glass,
                          height: 34,
                          label: f,
                          onPressed: () => Navigator.pop(dialogCtx, f),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
    if (chosen == null || !mounted) return;
    final arg = chosen == '__clear__' ? 'null' : jsonEncode(chosen);
    String? applied;
    try {
      applied = await _handle.read?.call(
        'window.recordingEditor.setFontFamily($arg)',
      );
    } catch (_) {}
    if (applied == 'true') {
      _markDirty();
      await _js('void 0');
    }
  }

  Future<void> _pickFontSize() async {
    if (_handle.ready) {
      try {
        await _handle.read?.call(
          'window.recordingEditor.captureFormatSelection()',
        );
      } catch (_) {}
    }
    if (!mounted) return;
    final currentSize = '${_marks['fontSize'] ?? ''}'.trim();
    final parsedInitial = double.tryParse(currentSize) ?? 14.0;
    var customSize = parsedInitial.clamp(6.0, 72.0);
    final zh = Localizations.localeOf(context).languageCode == 'zh';

    final chosen = await showDesktopSpringDialog<String>(
      context: context,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (dialogCtx, setLocalState) {
            final paper = PaperPalette.of(dialogCtx);
            final tokens = paper.tokens;
            final dark = tokens.isDark;
            final customFormatted = formatRecordingFontSize(customSize);
            final previewPx = (customSize * 1.18).clamp(11.0, 34.0);
            final previewRadius = BorderRadius.circular(16);

            return LiquidGlassDialog(
              key: const ValueKey('font-size-picker-dialog'),
              maxWidth: 500,
              maxHeight: MediaQuery.sizeOf(dialogCtx).height * 0.80,
              padding: const EdgeInsets.fromLTRB(22, 18, 22, 20),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(10),
                            color: tokens.accent.withValues(
                              alpha: dark ? 0.24 : 0.14,
                            ),
                          ),
                          child: Icon(
                            Icons.format_size_rounded,
                            size: 17.5,
                            color: tokens.accentText,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: UiText(
                            'Font Size',
                            style: Theme.of(dialogCtx).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        LiquidGlassButton(
                          key: const ValueKey('font-size-default-btn'),
                          variant: LiquidGlassVariant.ghost,
                          height: 30,
                          fontSize: 12,
                          label: uiLabel(dialogCtx, 'Default Size'),
                          onPressed: () =>
                              Navigator.pop(dialogCtx, '__clear__'),
                        ),
                        const SizedBox(width: 4),
                        LiquidGlassButton(
                          variant: LiquidGlassVariant.glass,
                          height: 30,
                          iconSize: 16,
                          icon: Icons.close_rounded,
                          onPressed: () => Navigator.pop(dialogCtx),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    // Live typography preview + precision +/- stepper
                    DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: previewRadius,
                        color: tokens.wellBg,
                        border: Border.all(
                          color: dark
                              ? Colors.white.withValues(alpha: 0.08)
                              : tokens.border,
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
                        child: Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 42,
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    zh ? 'PureNote 精致排版 · Aa' : 'PureNote Typography · Aa',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: previewPx,
                                      fontWeight: FontWeight.w600,
                                      color: paper.ink,
                                      height: 1.15,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            LiquidGlassButton(
                              key: const ValueKey('font-size-step-down'),
                              variant: LiquidGlassVariant.glass,
                              height: 30,
                              iconSize: 15,
                              icon: Icons.remove_rounded,
                              tooltip: zh ? '减小 1pt' : 'Decrease 1pt',
                              onPressed: customSize <= 6
                                  ? null
                                  : () => setLocalState(() {
                                      customSize =
                                          (customSize - 1).clamp(6.0, 72.0);
                                    }),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                              child: Text(
                                '${customFormatted}pt',
                                key: const ValueKey('font-size-custom-value'),
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.accentText,
                                ),
                              ),
                            ),
                            LiquidGlassButton(
                              key: const ValueKey('font-size-step-up'),
                              variant: LiquidGlassVariant.glass,
                              height: 30,
                              iconSize: 15,
                              icon: Icons.add_rounded,
                              tooltip: zh ? '增大 1pt' : 'Increase 1pt',
                              onPressed: customSize >= 72
                                  ? null
                                  : () => setLocalState(() {
                                      customSize =
                                          (customSize + 1).clamp(6.0, 72.0);
                                    }),
                            ),
                            const SizedBox(width: 6),
                            LiquidGlassButton(
                              key: const ValueKey('font-size-apply-custom'),
                              variant: LiquidGlassVariant.primary,
                              height: 30,
                              fontSize: 12,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                              ),
                              label: zh ? '应用' : 'Apply',
                              onPressed: () =>
                                  Navigator.pop(dialogCtx, customFormatted),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final (sizeVal, zhAlias) in _fontSizePresets)
                          LiquidGlassButton(
                            key: ValueKey('font-size-option-$sizeVal'),
                            variant: currentSize == sizeVal
                                ? LiquidGlassVariant.primary
                                : LiquidGlassVariant.glass,
                            selected: currentSize == sizeVal,
                            height: 44,
                            minWidth: 82,
                            radius: 14,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            onPressed: () => Navigator.pop(dialogCtx, sizeVal),
                            labelWidget: Column(
                              mainAxisSize: MainAxisSize.min,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  '${sizeVal}pt',
                                  style: const TextStyle(
                                    fontSize: 12.8,
                                    fontWeight: FontWeight.w700,
                                    height: 1.1,
                                  ),
                                ),
                                if (zh && zhAlias.isNotEmpty)
                                  Text(
                                    zhAlias,
                                    style: TextStyle(
                                      fontSize: 10.2,
                                      fontWeight: FontWeight.w500,
                                      height: 1.15,
                                      color: currentSize == sizeVal
                                          ? tokens.onAccent.withValues(
                                              alpha: 0.88,
                                            )
                                          : paper.inkMuted,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    if (chosen == null || !mounted) return;
    final arg = chosen == '__clear__' ? 'null' : jsonEncode(chosen);
    String? applied;
    try {
      applied = await _handle.read?.call(
        'window.recordingEditor.setFontSize($arg)',
      );
    } catch (_) {}
    if (applied == 'true') {
      _markDirty();
      await _js('void 0');
    }
  }

  String _tableStyleLabel(String? raw, {required bool zh}) {
    final normalized = normalizeRecordingTableStyle(raw) ?? 'modern';
    for (final item in _tableStylePresets) {
      if (item.$1 == normalized) return zh ? item.$2 : item.$3;
    }
    return zh ? '现代流光' : 'Modern Glass';
  }

  Future<void> _pickTableStyle() async {
    if (!mounted) return;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final current =
        normalizeRecordingTableStyle('${_marks['tableStyle'] ?? ''}') ??
        'modern';

    final chosen = await showDesktopSpringDialog<String>(
      context: context,
      builder: (dialogCtx) {
        final paper = PaperPalette.of(dialogCtx);
        final tokens = paper.tokens;
        final dark = tokens.isDark;
        return LiquidGlassDialog(
          key: const ValueKey('table-style-picker-dialog'),
          maxWidth: 560,
          maxHeight: MediaQuery.sizeOf(dialogCtx).height * 0.82,
          padding: const EdgeInsets.fromLTRB(22, 18, 22, 20),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(11),
                        color: tokens.accent.withValues(
                          alpha: dark ? 0.24 : 0.14,
                        ),
                      ),
                      child: Icon(
                        Icons.table_chart_outlined,
                        size: 18,
                        color: tokens.accentText,
                      ),
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          UiText(
                            'Choose Table Style',
                            style: Theme.of(dialogCtx).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          Text(
                            zh
                                ? '5 款高颜值排版风格，即时生效并随笔记自动保存'
                                : '5 crafted table themes saved directly with your note',
                            style: Theme.of(dialogCtx).textTheme.bodySmall
                                ?.copyWith(color: paper.inkMuted),
                          ),
                        ],
                      ),
                    ),
                    LiquidGlassButton(
                      variant: LiquidGlassVariant.glass,
                      height: 32,
                      iconSize: 16.5,
                      icon: Icons.close_rounded,
                      onPressed: () => Navigator.pop(dialogCtx),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final (id, zhTitle, enTitle, zhDesc, enDesc)
                        in _tableStylePresets)
                      SizedBox(
                        width: 248,
                        child: LiquidCard(
                          key: ValueKey('table-style-option-$id'),
                          radius: 16,
                          elevation: current == id ? 0.85 : 0.45,
                          tintColor: current == id ? tokens.accent : null,
                          padding: const EdgeInsets.all(12),
                          onTap: () => Navigator.pop(dialogCtx, id),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _TableStyleMiniPreview(styleId: id),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      zh ? zhTitle : enTitle,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                        color: current == id
                                            ? tokens.accentText
                                            : paper.ink,
                                      ),
                                    ),
                                  ),
                                  if (current == id)
                                    Icon(
                                      Icons.check_circle_rounded,
                                      size: 17,
                                      color: tokens.accentText,
                                    ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                zh ? zhDesc : enDesc,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: paper.inkMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
    if (chosen == null || !mounted) return;
    String? applied;
    try {
      applied = await _handle.read?.call(
        'window.recordingEditor.setTableStyle(${jsonEncode(chosen)})',
      );
    } catch (_) {}
    if (applied == 'true') {
      _markDirty();
      await _js('void 0');
    }
  }

  void _cycleAlign() {
    const order = ['left', 'center', 'right', 'justify'];
    final cur = '${_marks['align'] ?? 'left'}';
    final idx = order.indexOf(cur);
    final next = order[(idx + 1) % order.length];
    unawaited(_js('window.recordingEditor.setAlign(${jsonEncode(next)})'));
  }

  Future<void> _link() async {
    await _handle.read?.call('window.recordingEditor.captureFormatSelection()');
    if (!mounted) return;
    final href = await _ask(context, AppText.link, "URL");
    if (href == null) return;
    await _js('window.recordingEditor.link(${jsonEncode(href.trim())})');
  }

  Future<void> _trash() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const UiText(AppText.confirm),
        content: const UiText("Move This Note to Trash?"),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const UiText(AppText.moveToTrash),
          ),
        ],
      ),
    );
    if (ok != true) return;
    _trashedInSession = true;
    _positionSaveTimer?.cancel();
    _initialRestoreGuardTimer?.cancel();
    _saves.discard();
    await widget.library.repo.trashEntry(_path);
    unawaited(
      _positionStore
          .removeNote(entryId: _noteId, relativePath: _path)
          .catchError((Object _) {}),
    );
    if (mounted) Navigator.of(context).pop();
  }

  void _toast(String text, {bool localize = false}) {
    if (!mounted) return;
    final clean = text
        .replaceFirst('StateError: ', '')
        .replaceFirst('Bad state: ', '');
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: UiText(clean)));
  }

  @override
  Widget build(BuildContext context) {
    if (widget.embedded) {
      return LayoutBuilder(
        builder: (context, constraints) =>
            _buildEditorShell(context, constraints.maxWidth),
      );
    }
    return _buildEditorShell(context, MediaQuery.sizeOf(context).width);
  }

  Widget _buildEditorShell(BuildContext context, double width) {
    final phone = width < 720;
    final wideSheet = width >= 760;
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    // Keep the top app bar steady (title, saved badge, jump/scan/AI/menu) even
    // while text is selected; selection actions live in the unified vertical
    // context menu (desktop right-click / mobile selection settle).
    final imeVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    final typingBody =
        !_titleFocus.hasFocus &&
        !_protected &&
        (imeVisible ||
            _resumeImeTarget == 'editor' ||
            _resumeViewportRestorePending ||
            ((phone || _startedUntitled) && _editorFocused));
    // A quick note opens straight into the body. Neither the keyboard, a
    // restored scroll position nor autosave should consume its naming field.
    final awaitingTitle = !_isDocx && !_protected && _title.text.trim().isEmpty;
    final hideTitle =
        !awaitingTitle && !_titleFocus.hasFocus && (typingBody || _scrolledPastTitle);

    final scaffold = Scaffold(
        backgroundColor: paper.canvas,
        appBar: AppBar(
          automaticallyImplyLeading: !widget.embedded,
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          flexibleSpace: widget.embedded
              ? null
              : const DesktopTitleBarDragRegion(),
          systemOverlayStyle: recordingSystemOverlayStyle(
            Theme.of(context).brightness,
          ),
          toolbarHeight: widget.embedded
              ? 46
              : (MediaQuery.textScalerOf(context).scale(14) > 20 ? 62 : 52),
          titleSpacing: widget.embedded ? 8 : 4,
          title: Row(
                  children: [
                    if (widget.embedded && widget.embeddedHeaderLeading != null)
                      Flexible(child: widget.embeddedHeaderLeading!)
                    else
                      Flexible(
                        child: SizedBox(
                          height: 34,
                          child: BookPathTitle(
                            path: notebookOf(_path),
                            onNavigate: (p) async {
                              await _persistReadingPosition(
                                captureFromEditor:
                                    !_sourceMode &&
                                    !_protected &&
                                    _handle.ready &&
                                    _pushed &&
                                    !_initialPositionRestoring,
                              );
                              await _save();
                              if (!mounted || _dirty) return;
                              await widget.library.openBook(p);
                              if (!widget.embedded && context.mounted) {
                                Navigator.pop(context);
                              }
                            },
                          ),
                        ),
                      ),
                    const SizedBox(width: 8),
                    // Precision liquid-crystal save-state capsule (isolated via
                    // ValueListenableBuilder so auto-save never rebuilds WebView)
                    ValueListenableBuilder<String>(
                      valueListenable: _statusNotifier,
                      builder: (context, statusText, _) {
                        final tokens = paper.tokens;
                        final dotColor = statusText == AppText.saved
                            ? paper.success
                            : (statusText == 'Save Failed' ||
                                  statusText == 'Save Conflict')
                            ? scheme.error
                            : scheme.primary;
                        final pillRadius = BorderRadius.circular(999);
                        return DecoratedBox(
                          key: const ValueKey('editor-save-capsule'),
                          decoration: BoxDecoration(
                            borderRadius: pillRadius,
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                paper.surfacePillWhiteTop,
                                paper.surfacePillWhiteBottom,
                              ],
                            ),
                            boxShadow: paper.waterDropPillShadows,
                          ),
                          child: CustomPaint(
                            foregroundPainter: WaterDropRimPainter(
                              shape: RoundedRectangleBorder(
                                borderRadius: pillRadius,
                              ),
                              dark: dark,
                              refractColor: tokens.refractRgb,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10.5,
                                vertical: 5,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 6.5,
                                    height: 6.5,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: dotColor,
                                      boxShadow: [
                                        BoxShadow(
                                          color: dotColor.withValues(
                                            alpha: 0.45,
                                          ),
                                          blurRadius: 5,
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  UiText(
                                    statusText,
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelSmall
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
                        );
                      },
                    ),
                    if (_sourceMode && !_nativeEditor && width >= 620) ...[
                      const SizedBox(width: 6),
                      LiquidGlassButton(
                        variant: LiquidGlassVariant.tinted,
                        height: 28,
                        iconSize: 13.5,
                        fontSize: 11.2,
                        padding: const EdgeInsets.symmetric(horizontal: 9),
                        icon: Icons.code_rounded,
                        label: 'MD',
                        onPressed: _toggleSourceMode,
                      ),
                    ],
                  ],
                ),
          actions: [
            // Persistent Top/Bottom crystalline water-drop segmented capsule
              Padding(
                padding: EdgeInsets.symmetric(
                  vertical: 9,
                  horizontal: width >= 560 ? 4 : 2,
                ),
                child: LiquidGlassSegmentPill(
                  height: 32,
                  children: [
                    _topJumpButton(
                      key: const ValueKey('editor-jump-top'),
                      icon: Icons.vertical_align_top_rounded,
                      shortLabel: 'Top',
                      tooltip: AppText.jumpToTop,
                      showText: width >= 920,
                      compact: width < 420,
                      onTap: () => _jumpToEdge('top'),
                    ),
                    Container(
                      width: 1,
                      height: 15,
                      color: paper.tokens.border,
                    ),
                    _topJumpButton(
                      key: const ValueKey('editor-jump-bottom'),
                      icon: Icons.vertical_align_bottom_rounded,
                      shortLabel: 'Bottom',
                      tooltip: AppText.jumpToBottom,
                      showText: width >= 920,
                      compact: width < 420,
                      onTap: () => _jumpToEdge('bottom'),
                    ),
                  ],
                ),
              ),
            Padding(
              padding: EdgeInsets.symmetric(
                vertical: 9,
                horizontal: width >= 560 ? 4 : 2,
              ),
              child: LiquidGlassButton(
                key: const ValueKey('editor-scan-btn'),
                variant: LiquidGlassVariant.glass,
                height: 32,
                iconSize: 15.5,
                fontSize: 12.5,
                padding: width >= 560
                    ? const EdgeInsets.symmetric(horizontal: 12)
                    : EdgeInsets.zero,
                icon: Icons.document_scanner_outlined,
                label: width >= 560 ? uiLabel(context, AppText.scan) : null,
                tooltip: uiLabel(context, AppText.scan),
                onPressed: _protected || _sourceMode ? null : _scan,
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(
                vertical: 9,
                horizontal: width >= 560 ? 4 : 2,
              ),
              child: LiquidGlassButton(
                key: const ValueKey('editor-ai-btn'),
                variant: LiquidGlassVariant.tinted,
                height: 32,
                iconSize: 15.5,
                fontSize: 12.5,
                padding: width >= 560
                    ? const EdgeInsets.symmetric(horizontal: 12.5)
                    : EdgeInsets.zero,
                icon: Icons.auto_awesome_rounded,
                label: width >= 560
                    ? uiLabel(context, AppText.aiAssistant)
                    : null,
                tooltip: uiLabel(context, AppText.aiAssistant),
                onPressed: () {
                  widget.host.session.pinNote = true;
                  widget.host.openAi();
                },
              ),
            ),
            CompactMoreMenu<String>(
              key: const ValueKey('note-more-menu'),
              tooltip: uiLabel(context, AppText.moreActions),
              onSelected: (value) {
                if (value == 'focus') {
                  unawaited(
                    showPureFocusSheet(
                      context,
                      host: widget.host,
                      book: notebookOf(_path),
                      note: _path,
                      initialActivity: _title.text.trim(),
                    ),
                  );
                } else if (value == 'move') {
                  _moveNote();
                } else if (value == 'star') {
                  _starred = !_starred;
                  _markDirty();
                } else if (value == 'trash') {
                  unawaited(_trash().catchError((Object _) {}));
                } else if (value == 'source') {
                  unawaited(_toggleSourceMode().catchError((Object _) {}));
                } else if (value == 'open_external') {
                  unawaited(() async {
                    try {
                      await _save();
                      await openVaultEntry(fs, _path);
                    } catch (_) {
                      if (mounted) {
                        _toast(
                          "Unable to open a system app. Open the original file in your file manager.",
                          localize: true,
                        );
                      }
                    }
                  }());
                } else {
                  unawaited(_export(value).catchError((Object _) {}));
                }
              },
              itemBuilder: (context) => [
                PopupMenuItem(
                  value: 'focus',
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      PureSidebarIcon(
                        PureSidebarIconKind.focus,
                        size: 18.0,
                        color: PaperPalette.of(context).inkMuted,
                        tintColor: PaperPalette.of(context).tokens.accent,
                      ),
                      const SizedBox(width: 11),
                      Text(
                        Localizations.localeOf(context).languageCode == 'zh'
                            ? '专注计时'
                            : 'Focus Timer',
                      ),
                    ],
                  ),
                ),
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
                if (!_isDocx && !_protected)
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
                if (_protected)
                  PopupMenuItem(
                    value: _isDocx ? 'docx' : 'md',
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.download_outlined, size: 19),
                        const SizedBox(width: 11),
                        UiText(
                          _isDocx
                              ? 'Save Original Word File'
                              : 'Save Original Markdown',
                        ),
                      ],
                    ),
                  )
                else ...[
                  const PopupMenuItem(
                    value: 'md',
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.description_outlined, size: 19),
                        SizedBox(width: 11),
                        UiText('Export Markdown'),
                      ],
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'txt',
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.notes_rounded, size: 19),
                        SizedBox(width: 11),
                        UiText('Export TXT'),
                      ],
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'docx',
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.article_outlined, size: 19),
                        SizedBox(width: 11),
                        UiText(AppText.exportWord),
                      ],
                    ),
                  ),
                  if (_isDocx)
                    const PopupMenuItem(
                      value: 'open_external',
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.open_in_new_rounded, size: 19),
                          SizedBox(width: 11),
                          UiText("Open in System App"),
                        ],
                      ),
                    ),
                ],
                if (!_nativeEditor && !_isDocx && !_protected)
                  PopupMenuItem(
                    key: const ValueKey('menu-toggle-source'),
                    value: 'source',
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _sourceMode
                              ? Icons.visibility_outlined
                              : Icons.code_rounded,
                          size: 19,
                        ),
                        const SizedBox(width: 11),
                        UiText(
                          _sourceMode ? 'Visual Editor' : 'Markdown Source',
                        ),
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
            if (widget.embedded && widget.onCloseEmbedded != null)
              IconButton(
                key: const ValueKey('embedded-note-close-btn'),
                visualDensity: VisualDensity.compact,
                tooltip: Localizations.localeOf(context).languageCode == 'zh'
                    ? '收起笔记栏'
                    : 'Collapse notes panel',
                onPressed: () {
                  unawaited(_save());
                  widget.onCloseEmbedded?.call();
                },
                icon: const Icon(Icons.chevron_right_rounded, size: 20),
              ),
            const SizedBox(width: 4),
            if (!widget.embedded) const DesktopWindowControls(inAppBar: true),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
            : _error != null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.description_outlined,
                          size: 36,
                          color: paper.inkMuted,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _error!,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(color: paper.ink),
                        ),
                        const SizedBox(height: 18),
                        Wrap(
                          spacing: 10,
                          runSpacing: 8,
                          alignment: WrapAlignment.center,
                          children: [
                            FilledButton.tonalIcon(
                              key: const ValueKey('note-error-retry-btn'),
                              onPressed: () {
                                setState(() {
                                  _loading = true;
                                  _error = null;
                                });
                                unawaited(_load());
                              },
                              icon: const Icon(Icons.refresh_rounded, size: 17),
                              label: Text(
                                Localizations.localeOf(context).languageCode ==
                                        'zh'
                                    ? '重试'
                                    : 'Retry',
                              ),
                            ),
                            OutlinedButton.icon(
                              key: const ValueKey('note-error-external-btn'),
                              onPressed: () {
                                unawaited(() async {
                                  try {
                                    await openVaultEntry(fs, _path);
                                  } catch (_) {
                                    if (mounted) {
                                      _toast(
                                        "Unable to open a system app. Open the original file in your file manager.",
                                        localize: true,
                                      );
                                    }
                                  }
                                }());
                              },
                              icon: const Icon(
                                Icons.open_in_new_rounded,
                                size: 17,
                              ),
                              label: const UiText('Open in System App'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              )
            : SafeArea(
                top: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Precision Studio Document Sheet Canvas (strictly non-overlapping with bottom dock; >= 1360px at 1440px)
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          wideSheet ? 16 : 0,
                          wideSheet ? 10 : 0,
                          wideSheet ? 16 : 0,
                          wideSheet && (_protected || _sourceMode) ? 12 : 0,
                        ),
                        child: SizedBox.expand(
                          child: DecoratedBox(
                            key: const ValueKey('xuan-paper-sheet'),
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
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  ClipRect(
                                    key: const ValueKey('note-title-header'),
                                    child: AnimatedAlign(
                                      alignment: Alignment.bottomCenter,
                                      heightFactor: hideTitle ? 0.0 : 1.0,
                                      duration: const Duration(
                                        milliseconds: 200,
                                      ),
                                      curve: Curves.easeOutCubic,
                                      child: AnimatedOpacity(
                                        opacity: hideTitle ? 0.0 : 1.0,
                                        duration: const Duration(
                                          milliseconds: 160,
                                        ),
                                        // ClipRect already limits hit testing to the
                                        // visible part. Let a tap reverse an in-flight fold.
                                        child: ExcludeSemantics(
                                          excluding: hideTitle,
                                          child: Padding(
                                            padding: EdgeInsets.fromLTRB(
                                              wideSheet ? 38 : 18,
                                              wideSheet ? 22 : 12,
                                              wideSheet ? 32 : 12,
                                              6,
                                            ),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Row(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.center,
                                                  children: [
                                                    Expanded(
                                                      child: TextField(
                                                        controller: _title,
                                                        focusNode: _titleFocus,
                                                        onChanged: (value) {
                                                          widget.host.session.title = value;
                                                          _markDirty();
                                                        },
                                                        textInputAction:
                                                            TextInputAction
                                                                .next,
                                                        onTap:
                                                            _blurBodyEditorForNativeInput,
                                                        onSubmitted: (_) =>
                                                            unawaited(
                                                              _focusBodyFromTitle(),
                                                            ),
                                                        style:
                                                            EditorialStyle.mastheadTitle(
                                                              context,
                                                              size: phone
                                                                  ? 22
                                                                  : 27,
                                                            ),
                                                        readOnly: _protected,
                                                        decoration: InputDecoration(
                                                          hintText: uiLabel(
                                                            context,
                                                            AppText.title,
                                                          ),
                                                          hintStyle: TextStyle(
                                                            color:
                                                                paper.inkSubtle,
                                                            fontWeight:
                                                                FontWeight.w600,
                                                          ),
                                                          border:
                                                              InputBorder.none,
                                                          enabledBorder:
                                                              InputBorder.none,
                                                          focusedBorder:
                                                              InputBorder.none,
                                                          contentPadding:
                                                              const EdgeInsets.symmetric(
                                                                vertical: 4,
                                                              ),
                                                          filled: false,
                                                        ),
                                                      ),
                                                    ),
                                                    if (!_isDocx && !_protected)
                                                      IconButton(
                                                        visualDensity:
                                                            VisualDensity
                                                                .compact,
                                                        tooltip: uiLabel(
                                                          context,
                                                          _starred
                                                              ? AppText
                                                                    .removeFromFavorites
                                                              : AppText
                                                                    .addToFavorites,
                                                        ),
                                                        onPressed: () {
                                                          setState(
                                                            () => _starred =
                                                                !_starred,
                                                          );
                                                          _markDirty();
                                                        },
                                                        icon: Icon(
                                                          _starred
                                                              ? Icons
                                                                    .star_rounded
                                                              : Icons
                                                                    .star_border_rounded,
                                                          size: 21,
                                                          color: _starred
                                                              ? paper.amberGlow
                                                              : paper.inkSubtle,
                                                        ),
                                                      ),
                                                  ],
                                                ),
                                                const SizedBox(height: 6),
                                                Divider(
                                                  height: 1,
                                                  color: paper.hairline,
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (_protected) _protectedBanner(),
                                  Expanded(
                                    // Keep the native editor alive across
                                    // responsive layout or keyboard changes.
                                    key: const ValueKey('note-editor-body'),
                                    child: _body(),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    // Dedicated Non-Overlapping Bottom Formatting Dock (outside native WebView2 HWND bounds!)
                    if (!_protected && !_sourceMode)
                      Focus(
                        canRequestFocus: false,
                        descendantsAreFocusable: false,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            wideSheet ? 16 : 8,
                            6,
                            wideSheet ? 16 : 8,
                            8,
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _tools
                                  ? _toolbar()
                                  : Align(
                                      alignment: Alignment.centerRight,
                                      child: LiquidGlassButton(
                                        variant: LiquidGlassVariant.glass,
                                        height: 36,
                                        iconSize: 17,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                        ),
                                        icon: Icons.text_fields_rounded,
                                        label: uiLabel(
                                          context,
                                          AppText.format,
                                        ),
                                        onPressed: () =>
                                            setState(() => _tools = true),
                                      ),
                                    ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
    );
    if (widget.embedded) return scaffold;
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        await _persistReadingPosition(
          captureFromEditor:
              !_sourceMode &&
              !_protected &&
              _handle.ready &&
              _pushed &&
              !_initialPositionRestoring,
        );
        if (!_dirty) return;
        await _save();
        if (context.mounted && !_dirty) Navigator.pop(context);
      },
      child: scaffold,
    );
  }

  Future<void> _moveNote() async {
    await _save();
    if (!mounted || _dirty) return;
    final target = await pickBook(
      context,
      repo: widget.library.repo,
      initial: notebookOf(_path),
    );
    if (target == null) return;
    try {
      await _persistReadingPosition(
        captureFromEditor:
            !_sourceMode &&
            !_protected &&
            _handle.ready &&
            _pushed &&
            !_initialPositionRestoring,
      );
      final movedPos = _latestPosition ?? _savedPosition;
      _path = await widget.library.repo.moveEntry(_path, target);
      if (movedPos != null) {
        await _positionStore.saveNote(
          entryId: _noteId,
          relativePath: _path,
          position: movedPos,
        );
      }
      _modifiedInSession = true;
      _pushed = false;
      _hasUserNavigatedPosition = false;
      await _load();
      if (mounted) {
        await _pushHtml();
        await widget.library.refresh();
      }
    } catch (e) {
      _toast("Move failed: $e. The original is retained.");
    }
  }

  Widget _protectedBanner() {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: paper.subtleFill,
        border: Border(bottom: BorderSide(color: paper.listDividerSoft)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
      child: Row(
        children: [
          Icon(Icons.lock_outline_rounded, size: 17, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: UiText(
              "This Note contains unsupported content and is open read-only. The original file will not be overwritten.",
              style: TextStyle(fontSize: 13, color: paper.inkMuted),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: scheme.primary,
              backgroundColor: paper.accentSoft,
              shape: const StadiumBorder(),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            ),
            onPressed: _isDocx
                ? () async {
                    try {
                      await openVaultEntry(fs, _path);
                    } catch (_) {
                      _toast(
                        "Unable to open a system app. Open the original file in your file manager.",
                        localize: true,
                      );
                    }
                  }
                : _makeEditableCopy,
            child: UiText(
              _isDocx ? "Open in System App" : "Create Editable Copy",
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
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
    return LiquidGlassSegmentItem(
      key: key,
      tooltip: uiLabel(context, tooltip),
      onTap: onTap,
      padding: EdgeInsets.symmetric(
        horizontal: showText ? 10 : (compact ? 6.5 : 8.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15),
          if (showText) ...[
            const SizedBox(width: 3.5),
            UiText(
              shortLabel,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _body() {
    final paper = PaperPalette.of(context);
    if (!_routeReady) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_protected) {
      return SingleChildScrollView(
        controller: _protectedScroll,
        padding: const EdgeInsets.all(26),
        child: SelectableText(
          _reasons.join('\n') + (_raw.isEmpty ? '' : '\n\n$_raw'),
          style: TextStyle(height: 1.75, fontSize: 15, color: paper.ink),
        ),
      );
    }
    if (_sourceMode) {
      final wide = MediaQuery.sizeOf(context).width >= 760;
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: wide ? 38 : 18, vertical: 10),
        child: TextField(
          key: _nativeEditor ? const ValueKey('linux-markdown-editor') : null,
          controller: _source,
          focusNode: _sourceFocus,
          scrollController: _sourceScroll,
          maxLines: null,
          expands: true,
          onChanged: (_) => _markDirty(),
          style: TextStyle(
            fontFamily: 'Consolas',
            fontFamilyFallback: const ['Cascadia Mono', 'monospace'],
            fontSize: 14,
            height: 1.7,
            color: paper.ink,
          ),
          decoration: InputDecoration(
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            filled: false,
            hintText: uiLabel(context, 'Markdown'),
            hintStyle: TextStyle(color: paper.inkSubtle),
          ),
        ),
      );
    }
    final theme = Theme.of(context).brightness == Brightness.dark
        ? 'dark'
        : 'light';
    final accentHex = Theme.of(context).colorScheme.primary
        .toARGB32()
        .toRadixString(16)
        .padLeft(8, '0')
        .substring(2);
    return Stack(
      children: [
        RepaintBoundary(
          child: EditorView(
            url: '${widget.host.server.editorUrl(theme)}&accent=$accentHex',
            handle: _handle,
            onMessage: _onMessage,
          ),
        ),
        if (!_ready)
          Positioned(
            left: 18,
            bottom: 14,
            child: UiText(
              AppText.openingEditor,
              style: TextStyle(fontSize: 12.5, color: paper.inkSubtle),
            ),
          ),
      ],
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
    required VoidCallback onTap,
  }) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Tooltip(
        message: uiLabel(context, tooltip),
        child: SpringPressScale(
          enabled: available,
          pressedScale: 0.94,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: available
                    ? [paper.surfacePillWhiteTop, paper.surfacePillWhiteBottom]
                    : [
                        paper.surfacePillWhiteTop.withValues(
                          alpha: dark ? 0.40 : 0.60,
                        ),
                        paper.surfacePillWhiteBottom.withValues(
                          alpha: dark ? 0.34 : 0.50,
                        ),
                      ],
              ),
              border: Border.all(
                color: available
                    ? (dark
                          ? Colors.white.withValues(alpha: 0.12)
                          : tokens.borderRgb.withValues(alpha: 0.16))
                    : paper.hairline.withValues(alpha: 0.55),
                width: 0.85,
              ),
              boxShadow: available ? paper.waterDropPillShadows : null,
            ),
            child: Material(
              type: MaterialType.transparency,
              shape: const CircleBorder(),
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
                          ? paper.ink
                          : paper.inkSubtle.withValues(alpha: 0.65),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _annotationToolbarButton() {
    final paper = PaperPalette.of(context);
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final hasSelection = '${_marks['selection'] ?? ''}'.trim().isNotEmpty;
    final active = hasSelection;
    final tooltip = hasSelection
        ? (chinese ? '为选中文字添加批注' : 'Annotate Selected Text')
        : (_annotationCount > 0
              ? (chinese
                    ? '批注 ($_annotationCount)'
                    : 'Annotations ($_annotationCount)')
              : uiLabel(context, AppText.annotations));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1.5),
      child: _LiquidToolChip(
        key: const ValueKey('toolbar-annotations-btn'),
        tooltip: tooltip,
        active: active,
        tintColor: paper.amberGlow,
        padding: EdgeInsets.symmetric(horizontal: _annotationCount > 0 ? 7.5 : 8),
        onPressed: _handleToolbarAnnotationsTap,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.add_comment_outlined,
              size: 18,
              color: active ? paper.amberGlow : paper.inkMuted,
              semanticLabel: uiLabel(context, AppText.annotations),
            ),
            if (_annotationCount > 0) ...[
              const SizedBox(width: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: active ? paper.amberGlow : paper.amberSoft,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '$_annotationCount',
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
    );
  }

  Widget _toolbar() {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    bool on(String key) => _marks[key] == true;
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final canUndo = _marks['canUndo'] != false;
    final canRedo = _marks['canRedo'] != false;
    final activeTableStyle = _marks['tableStyle'] as String?;
    return GlassSurface(
      key: const ValueKey('floating-format-toolbar'),
      radius: 16,
      elevation: 1.15,
      crispSurface: true,
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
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
                    final target = (_toolbarScroll.offset + event.scrollDelta.dy)
                        .clamp(0.0, _toolbarScroll.position.maxScrollExtent);
                    _toolbarScroll.jumpTo(target);
                  }
                },
                child: SingleChildScrollView(
                  key: const ValueKey('toolbar-format-scroll'),
                  controller: _toolbarScroll,
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Row(
                    children: [
                      if (on('inTable')) ...[
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: LiquidGlassButton(
                            key: const ValueKey('toolbar-table-style-picker'),
                            variant: LiquidGlassVariant.tinted,
                            height: 30,
                            iconSize: 14.5,
                            fontSize: 12,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            icon: Icons.palette_outlined,
                            label: _tableStyleLabel(activeTableStyle, zh: zh),
                            tooltip: uiLabel(context, 'Choose Table Style'),
                            onPressed: _pickTableStyle,
                          ),
                        ),
                        _tool(
                          "Add Row",
                          () => _js('window.recordingEditor.addRow()'),
                        ),
                        _tool(
                          "Add Column",
                          () => _js('window.recordingEditor.addColumn()'),
                        ),
                        _tool(
                          "Delete Row",
                          () => _js('window.recordingEditor.deleteRow()'),
                        ),
                        _tool(
                          "Delete Column",
                          () => _js('window.recordingEditor.deleteColumn()'),
                        ),
                        _tool(zh ? '表前光标' : 'Before table',
                            () => _js('window.recordingEditor.beforeTable()')),
                        _toolSep(),
                      ],
                      _compactHistoryButton(
                        key: const ValueKey('toolbar-undo-btn'),
                        tooltip: AppText.undo,
                        icon: Icons.undo_rounded,
                        available: canUndo,
                        onTap: () => _js('window.recordingEditor.undo()'),
                      ),
                      _compactHistoryButton(
                        key: const ValueKey('toolbar-redo-btn'),
                        tooltip: AppText.redo,
                        icon: Icons.redo_rounded,
                        available: canRedo,
                        onTap: () => _js('window.recordingEditor.redo()'),
                      ),
                      _toolSep(),
                      _tool(
                        AppText.body,
                        () => _js('window.recordingEditor.paragraph()'),
                        active: _marks['heading'] == 0,
                      ),
                      _tool(
                        'H1',
                        () => _js('window.recordingEditor.heading(1)'),
                        active: _marks['heading'] == 1,
                      ),
                      _tool(
                        'H2',
                        () => _js('window.recordingEditor.heading(2)'),
                        active: _marks['heading'] == 2,
                      ),
                      _tool(
                        'H3',
                        () => _js('window.recordingEditor.heading(3)'),
                        active: _marks['heading'] == 3,
                      ),
                      _toolSep(),
                      _tool(
                        'B',
                        () => _js('window.recordingEditor.bold()'),
                        active: on('bold'),
                      ),
                      _tool(
                        'I',
                        () => _js('window.recordingEditor.italic()'),
                        active: on('italic'),
                      ),
                      _tool(
                        'U',
                        () => _js('window.recordingEditor.underline()'),
                        active: on('underline'),
                      ),
                      _tool(
                        'S',
                        () => _js('window.recordingEditor.strike()'),
                        active: on('strike'),
                      ),
                      _toolSep(),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 1.5),
                        child: _LiquidToolChip(
                          key: const ValueKey('toolbar-font-picker'),
                          tooltip: uiLabel(context, 'Font'),
                          active: _marks['font'] != null,
                          padding: const EdgeInsets.symmetric(horizontal: 8.5),
                          onPressed: _pickFontFamily,
                          child: Text(
                            _shortFontLabel(_marks['font'] as String?),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: _marks['font'] != null
                                  ? FontWeight.w700
                                  : FontWeight.w600,
                              color: _marks['font'] != null
                                  ? tokens.accentText
                                  : paper.inkMuted,
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 1.5),
                        child: _LiquidToolChip(
                          key: const ValueKey('toolbar-size-picker'),
                          tooltip: uiLabel(context, 'Font Size'),
                          active: _marks['fontSize'] != null,
                          padding: const EdgeInsets.symmetric(horizontal: 8.5),
                          onPressed: _pickFontSize,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _marks['fontSize'] != null
                                    ? '${_marks['fontSize']}pt'
                                    : uiLabel(context, 'Font Size'),
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: _marks['fontSize'] != null
                                      ? FontWeight.w700
                                      : FontWeight.w600,
                                  color: _marks['fontSize'] != null
                                      ? tokens.accentText
                                      : paper.inkMuted,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                Icons.keyboard_arrow_down_rounded,
                                size: 14,
                                color: _marks['fontSize'] != null
                                    ? tokens.accentText
                                    : paper.inkSubtle,
                              ),
                            ],
                          ),
                        ),
                      ),
                      _tool(
                        AppText.textColor,
                        () => _pickMarkColor(false),
                        active: _marks['color'] != null,
                      ),
                      _tool(
                        AppText.highlight,
                        () => _pickMarkColor(true),
                        active: _marks['highlight'] != null,
                      ),
                      if (_canAnnotate) _annotationToolbarButton(),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 1.5),
                        child: _LiquidToolChip(
                          key: const ValueKey('toolbar-align-cycle'),
                          tooltip: uiLabel(context, 'Align'),
                          active: _marks['align'] != null,
                          onPressed: _cycleAlign,
                          child: Icon(
                            switch (_marks['align']) {
                              'center' => Icons.format_align_center_rounded,
                              'right' => Icons.format_align_right_rounded,
                              'justify' => Icons.format_align_justify_rounded,
                              _ => Icons.format_align_left_rounded,
                            },
                            size: 18,
                            color: _marks['align'] != null
                                ? tokens.accentText
                                : paper.inkMuted,
                          ),
                        ),
                      ),
                      _toolSep(),
                      _tool(
                        AppText.bulletedList,
                        () => _js('window.recordingEditor.bullet()'),
                        active: on('bullet'),
                      ),
                      _tool(
                        AppText.numberedList,
                        () => _js('window.recordingEditor.ordered()'),
                        active: on('ordered'),
                      ),
                      _tool(
                        AppText.checklist,
                        () => _js('window.recordingEditor.task()'),
                        active: on('task'),
                      ),
                      _tool(
                        AppText.quote,
                        () => _js('window.recordingEditor.quote()'),
                        active: on('quote'),
                      ),
                      _tool(
                        AppText.divider,
                        () => _js('window.recordingEditor.rule()'),
                      ),
                      _tool("Indent", () => _js('window.recordingEditor.sink()')),
                      _tool(
                        "Outdent",
                        () => _js('window.recordingEditor.lift()'),
                      ),
                      _toolSep(),
                      _tool(
                        AppText.table,
                        () => _js('window.recordingEditor.table()'),
                        active: on('inTable'),
                      ),
                      if (!_isDocx)
                        _tool(zh ? '小脑图' : 'Mini map',
                            () => _js('window.recordingEditor.miniMap()', focusEditor: false)),
                      _tool("Image", _pickImage),
                      if (!_isDocx) _tool(zh ? '视频' : 'Video', _pickVideo),
                      _tool(AppText.link, _link),
                    ],
                  ),
                ),
              ),
            ),
            _toolSep(),
            _LiquidToolChip(
              tooltip: uiLabel(context, "Collapse"),
              onPressed: () => setState(() => _tools = false),
              child: Icon(
                Icons.keyboard_hide_outlined,
                size: 18,
                color: paper.inkMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tool(String label, VoidCallback onPressed, {bool active = false}) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final icon = switch (label) {
      'B' => Icons.format_bold_rounded,
      'I' => Icons.format_italic_rounded,
      'U' => Icons.format_underlined_rounded,
      'S' => Icons.strikethrough_s_rounded,
      AppText.bulletedList => Icons.format_list_bulleted_rounded,
      AppText.numberedList => Icons.format_list_numbered_rounded,
      AppText.checklist => Icons.checklist_rounded,
      AppText.quote => Icons.format_quote_rounded,
      AppText.divider => Icons.horizontal_rule_rounded,
      "Indent" => Icons.format_indent_increase_rounded,
      "Outdent" => Icons.format_indent_decrease_rounded,
      AppText.table => Icons.table_chart_outlined,
      '小脑图' || 'Mini map' => Icons.account_tree_outlined,
      "Image" => Icons.image_outlined,
      '视频' || 'Video' => Icons.video_library_outlined,
      AppText.link => Icons.link_rounded,
      AppText.textColor => Icons.format_color_text_rounded,
      AppText.highlight => Icons.border_color_rounded,
      AppText.annotations => Icons.add_comment_outlined,
      _ => null,
    };
    final tooltip = switch (label) {
      'B' => AppText.bold,
      'I' => AppText.italic,
      'U' => AppText.underline,
      'S' => AppText.strikethrough,
      _ => label,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1.5),
      child: _LiquidToolChip(
        tooltip: uiLabel(context, tooltip),
        active: active,
        onPressed: onPressed,
        child: icon == null
            ? UiText(
                label,
                style: TextStyle(
                  fontSize: 12.2,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                  color: active ? tokens.accentText : paper.inkMuted,
                ),
              )
            : Icon(
                icon,
                size: 18,
                color: active ? tokens.accentText : paper.inkMuted,
                semanticLabel: uiLabel(context, tooltip),
              ),
      ),
    );
  }
}

/// Compact kinetic liquid-crystal chip for editor toolbar actions: hover sheen,
/// active optical rim glow, and spring press rebound with zero BackdropFilter.
class _LiquidToolChip extends StatefulWidget {
  const _LiquidToolChip({
    super.key,
    required this.onPressed,
    required this.child,
    this.tooltip,
    this.active = false,
    this.tintColor,
    this.padding = const EdgeInsets.symmetric(horizontal: 8),
  });

  final VoidCallback? onPressed;
  final Widget child;
  final String? tooltip;
  final bool active;
  final Color? tintColor;
  final EdgeInsetsGeometry padding;

  @override
  State<_LiquidToolChip> createState() => _LiquidToolChipState();
}

class _LiquidToolChipState extends State<_LiquidToolChip> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final accent = widget.tintColor ?? tokens.accent;
    final enabled = widget.onPressed != null;
    final radius = BorderRadius.circular(10);
    final shape = RoundedRectangleBorder(borderRadius: radius);

    final showSurface = widget.active || (_hovered && enabled);
    final Gradient? gradient = widget.active
        ? LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.alphaBlend(
                accent.withValues(alpha: dark ? 0.26 : 0.16),
                paper.surfacePillWhiteTop,
              ),
              Color.alphaBlend(
                accent.withValues(alpha: dark ? 0.14 : 0.08),
                paper.surfacePillWhiteBottom,
              ),
            ],
          )
        : (_hovered && enabled)
        ? LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              paper.surfacePillWhiteTop.withValues(alpha: dark ? 0.90 : 0.96),
              paper.surfacePillWhiteBottom.withValues(
                alpha: dark ? 0.74 : 0.86,
              ),
            ],
          )
        : null;

    Widget visual = AnimatedContainer(
      duration: const Duration(milliseconds: 130),
      curve: Curves.easeOutCubic,
      constraints: const BoxConstraints(minWidth: 34, minHeight: 32, maxHeight: 32),
      padding: widget.padding,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: gradient,
        boxShadow: widget.active
            ? [
                BoxShadow(
                  color: accent.withValues(alpha: dark ? 0.20 : 0.12),
                  blurRadius: 8,
                  spreadRadius: -2,
                  offset: const Offset(0, 2),
                ),
              ]
            : (_hovered && enabled ? paper.waterDropPillShadows : null),
      ),
      child: widget.child,
    );

    if (showSurface) {
      visual = CustomPaint(
        foregroundPainter: WaterDropRimPainter(
          shape: shape,
          dark: dark,
          hovered: _hovered && enabled,
          accent: accent,
          refractColor: widget.active
              ? accent.withValues(alpha: dark ? 0.45 : 0.36)
              : tokens.refractRgb,
        ),
        child: visual,
      );
    }

    Widget button = SpringPressScale(
      enabled: enabled,
      pressedScale: 0.95,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) {
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: visual,
        ),
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      return Tooltip(
        message: widget.tooltip!,
        excludeFromSemantics: true,
        child: button,
      );
    }
    return button;
  }
}

/// Miniature visual thumbnail preview for the 5 PureNote table styles.
class _TableStyleMiniPreview extends StatelessWidget {
  const _TableStyleMiniPreview({required this.styleId});

  final String styleId;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final accent = tokens.accent;
    final line = paper.hairlineStrong;
    final barMuted = paper.inkMuted.withValues(alpha: dark ? 0.42 : 0.32);
    final barHeader = styleId == 'tinted'
        ? (dark ? paper.ink : Color.lerp(accent, paper.ink, 0.28)!)
        : paper.ink.withValues(alpha: dark ? 0.85 : 0.78);

    final isBordered =
        styleId == 'modern' || styleId == 'striped' || styleId == 'tinted';
    final isAcademic = styleId == 'academic';
    final isMinimal = styleId == 'minimal';
    final showVertLines = styleId == 'modern' || styleId == 'tinted';

    final headerBg = switch (styleId) {
      'modern' => accent.withValues(alpha: dark ? 0.16 : 0.11),
      'striped' => accent.withValues(alpha: dark ? 0.18 : 0.13),
      'tinted' => accent.withValues(alpha: dark ? 0.28 : 0.22),
      _ => Colors.transparent,
    };

    final outerBorderColor = switch (styleId) {
      'tinted' => accent.withValues(alpha: dark ? 0.44 : 0.38),
      'modern' || 'striped' => accent.withValues(alpha: dark ? 0.24 : 0.20),
      _ => Colors.transparent,
    };

    final headerBottomColor = switch (styleId) {
      'academic' => paper.ink.withValues(alpha: 0.65),
      'minimal' => accent.withValues(alpha: 0.46),
      'tinted' => accent.withValues(alpha: 0.50),
      _ => accent.withValues(alpha: 0.28),
    };

    Widget bar(double width, Color color, {double height = 4.5}) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(999),
      ),
    );

    Widget rowWidget(int rowIndex) {
      final isHead = rowIndex == 0;
      final isStripeRow = styleId == 'striped' && rowIndex == 2;
      final rowBg = isHead
          ? headerBg
          : isStripeRow
          ? accent.withValues(alpha: dark ? 0.10 : 0.065)
          : Colors.transparent;
      final bottomBorder = isHead
          ? BorderSide(
              color: headerBottomColor,
              width: styleId == 'tinted' ? 1.5 : 1.2,
            )
          : (rowIndex < 2 && !isAcademic)
          ? BorderSide(
              color: line.withValues(alpha: isMinimal ? 0.55 : 0.65),
              width: 0.8,
            )
          : BorderSide.none;

      return Container(
        decoration: BoxDecoration(
          color: rowBg,
          border: Border(bottom: bottomBorder),
        ),
        child: Row(
          children: [
            for (var c = 0; c < 3; c++)
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7),
                  alignment: Alignment.centerLeft,
                  decoration: BoxDecoration(
                    border: showVertLines && c < 2
                        ? Border(
                            right: BorderSide(
                              color: line.withValues(alpha: 0.55),
                              width: 0.8,
                            ),
                          )
                        : null,
                  ),
                  child: bar(
                    isHead
                        ? (c == 0 ? 28 : 34)
                        : (c == 0 ? 24 : (c == 1 ? 36 : 28)),
                    isHead ? barHeader : barMuted,
                    height: isHead ? 5 : 4,
                  ),
                ),
              ),
          ],
        ),
      );
    }

    return Container(
      height: 68,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: paper.sheet,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: paper.hairline),
      ),
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          borderRadius: isBordered ? BorderRadius.circular(8) : BorderRadius.zero,
          border: isAcademic
              ? Border.symmetric(
                  horizontal: BorderSide(
                    color: paper.ink.withValues(alpha: 0.80),
                    width: 1.8,
                  ),
                )
              : isBordered
              ? Border.all(color: outerBorderColor, width: 1)
              : null,
        ),
        child: Column(
          children: [
            Expanded(flex: 11, child: rowWidget(0)),
            Expanded(flex: 10, child: rowWidget(1)),
            Expanded(flex: 10, child: rowWidget(2)),
          ],
        ),
      ),
    );
  }
}

String _extOf(List<int> bytes) {
  if (bytes.length >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50) return 'png';
  if (bytes.length >= 3 && bytes[0] == 0x47 && bytes[1] == 0x49) return 'gif';
  if (bytes.length >= 12 && bytes[8] == 0x57 && bytes[9] == 0x45) return 'webp';
  return 'jpg';
}

Future<String?> _ask(BuildContext context, String title, String label) {
  final controller = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: UiText(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: InputDecoration(labelText: uiLabel(context, label)),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const UiText(AppText.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, controller.text),
          child: const UiText(AppText.ok),
        ),
      ],
    ),
  );
}
