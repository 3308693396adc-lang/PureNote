import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ai/deepseek_client.dart';
import '../ai/local_llm/llm_model_registry.dart';
import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../scan/note_image_recognizer.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import 'ai_markdown.dart';
import 'note_image_viewer.dart';

enum ImageRecognizeApplyMode { replaceImage, insertBelow }

class ImageRecognizeDialogResult {
  const ImageRecognizeDialogResult({
    required this.markdown,
    required this.mode,
  });

  final String markdown;
  final ImageRecognizeApplyMode mode;
}

class ImageRecognizeDialog extends StatefulWidget {
  const ImageRecognizeDialog({
    super.key,
    required this.imageBytes,
    this.imageTitle = '',
    this.recognizer,
    this.canUseVisionAi = false,
    this.visionProviderModelId = '',
    this.visionBaseUrl = '',
    this.visionApiKey = '',
    this.visionModel = '',
    this.visionThinkingLevel,
    this.canUseTextAiPolish = false,
    this.polishProviderModelId = '',
    this.polishCloudBaseUrl = '',
    this.polishCloudApiKey = '',
    this.polishCloudModelName = '',
    this.polishGeminiBaseUrl = geminiOfficialBaseUrl,
    this.polishGeminiApiKey = '',
    this.polishThinkingLevel,
    this.autoStart = true,
  });

  final Uint8List imageBytes;
  final String imageTitle;
  final NoteImageRecognizer? recognizer;
  final bool canUseVisionAi;
  final String visionProviderModelId;
  final String visionBaseUrl;
  final String visionApiKey;
  final String visionModel;
  final AiThinkingLevel? visionThinkingLevel;
  final bool canUseTextAiPolish;
  final String polishProviderModelId;
  final String polishCloudBaseUrl;
  final String polishCloudApiKey;
  final String polishCloudModelName;
  final String polishGeminiBaseUrl;
  final String polishGeminiApiKey;
  final AiThinkingLevel? polishThinkingLevel;
  final bool autoStart;

  @override
  State<ImageRecognizeDialog> createState() => _ImageRecognizeDialogState();
}

class _ImageRecognizeDialogState extends State<ImageRecognizeDialog> {
  late final NoteImageRecognizer _recognizer;
  final _controller = TextEditingController();
  late final ImageProvider _previewProvider;
  AiCancelToken? _cancelToken;

  bool _busy = false;
  bool _editMode = false;
  bool _preserveFormat = true;
  bool _latin = false;
  String _rawPlainText = '';
  String _structuredMarkdown = '';
  String _engineLabel = '';
  String _notice = '';
  String _error = '';

  @override
  void initState() {
    super.initState();
    _recognizer = widget.recognizer ?? NoteImageRecognizer();
    _previewProvider = ResizeImage.resizeIfNeeded(
      1024,
      null,
      MemoryImage(widget.imageBytes),
    );
    if (widget.autoStart) {
      unawaited(_runOfflineRecognition());
    }
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    _cancelToken = null;
    _previewProvider.evict();
    _controller.dispose();
    super.dispose();
  }

  bool get _isZh => Localizations.localeOf(context).languageCode == 'zh';

  void _cancelRunning() {
    _cancelToken?.cancel();
    _cancelToken = null;
    if (mounted) {
      setState(() => _busy = false);
    }
  }

  Future<void> _runOfflineRecognition() async {
    _cancelToken?.cancel();
    _cancelToken = null;
    if (!mounted) return;
    setState(() {
      _busy = true;
      _error = '';
      _notice = '';
    });
    try {
      final res = await _recognizer.recognizeOffline(
        widget.imageBytes,
        latin: _latin,
      );
      if (!mounted) return;
      final structured = res.markdown.trim();
      final plain = res.plainText.trim();
      final displayed = _preserveFormat && structured.isNotEmpty
          ? structured
          : (plain.isNotEmpty ? plain : structured);
      setState(() {
        _structuredMarkdown = structured;
        _rawPlainText = plain;
        _engineLabel = res.engineLabel;
        _notice = res.notice;
        _controller.text = displayed;
        if (displayed.isEmpty) {
          _error =
              'No text found. Try another OCR language or a clearer, upright image.';
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is PlatformException
            ? error.message ?? 'Local OCR failed. Please retry.'
            : '$error'.replaceFirst('Bad state: ', '');
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runVisionAiRecognition() async {
    if (!widget.canUseVisionAi || _busy) return;
    final token = AiCancelToken();
    _cancelToken = token;
    setState(() {
      _busy = true;
      _error = '';
      _notice = '';
    });
    try {
      final res = await _recognizer.recognizeWithVisionAi(
        imageBytes: widget.imageBytes,
        baseUrl: widget.visionBaseUrl,
        apiKey: widget.visionApiKey,
        model: widget.visionModel,
        providerModelId: widget.visionProviderModelId.isEmpty
            ? null
            : widget.visionProviderModelId,
        thinkingLevel: widget.visionThinkingLevel,
        cancelToken: token,
        onProgress: (partial) {
          if (!mounted || token.isCancelled) return;
          setState(() {
            _controller.text = sanitizeRecognizedMarkdown(partial);
          });
        },
      );
      if (!mounted || token.isCancelled) return;
      setState(() {
        _preserveFormat = true;
        _structuredMarkdown = res.markdown;
        if (_rawPlainText.isEmpty) _rawPlainText = res.plainText;
        _engineLabel = res.engineLabel;
        _controller.text = res.markdown;
        if (res.isEmpty) {
          _error =
              'No text found. Try another OCR language or a clearer, upright image.';
        }
      });
    } on AiRequestCancelled {
      // User cancelled; keep any already-received content.
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = publicAiFailure(error, apiKey: widget.visionApiKey);
      });
    } finally {
      if (identical(_cancelToken, token)) _cancelToken = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runAiPolish() async {
    if (!widget.canUseTextAiPolish || _busy) return;
    final draft = _controller.text.trim();
    if (draft.isEmpty) return;
    final token = AiCancelToken();
    _cancelToken = token;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final res = await _recognizer.polishOcrWithAi(
        ocrMarkdown: draft,
        plainText: _rawPlainText,
        providerModelId: widget.polishProviderModelId,
        cloudBaseUrl: widget.polishCloudBaseUrl,
        cloudApiKey: widget.polishCloudApiKey,
        cloudModelName: widget.polishCloudModelName,
        geminiBaseUrl: widget.polishGeminiBaseUrl,
        geminiApiKey: widget.polishGeminiApiKey.isEmpty
            ? null
            : widget.polishGeminiApiKey,
        thinkingLevel: widget.polishThinkingLevel,
        cancelToken: token,
        onProgress: (partial) {
          if (!mounted || token.isCancelled) return;
          setState(() {
            _controller.text = sanitizeRecognizedMarkdown(partial);
          });
        },
      );
      if (!mounted || token.isCancelled) return;
      setState(() {
        _preserveFormat = true;
        _structuredMarkdown = res.markdown;
        _engineLabel = res.engineLabel;
        _controller.text = res.markdown;
      });
    } on AiRequestCancelled {
      // User cancelled; keep current draft.
    } catch (error) {
      if (!mounted) return;
      final activeKey = widget.polishGeminiApiKey.isNotEmpty
          ? widget.polishGeminiApiKey
          : widget.polishCloudApiKey;
      setState(() {
        _error = publicAiFailure(error, apiKey: activeKey);
      });
    } finally {
      if (identical(_cancelToken, token)) _cancelToken = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  void _switchFormatMode(bool preserveFormat) {
    if (_preserveFormat == preserveFormat) return;
    setState(() {
      _preserveFormat = preserveFormat;
      final next = preserveFormat ? _structuredMarkdown : _rawPlainText;
      if (next.isNotEmpty) {
        _controller.text = next;
      }
    });
  }

  Future<void> _copyText() async {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: UiText('Text copied'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  void _apply(ImageRecognizeApplyMode mode) {
    final cleaned = sanitizeRecognizedMarkdown(_controller.text);
    if (cleaned.isEmpty) return;
    Navigator.pop(
      context,
      ImageRecognizeDialogResult(markdown: cleaned, mode: mode),
    );
  }

  void _openFullImage() {
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => NoteImageViewer(
          bytes: widget.imageBytes,
          title: widget.imageTitle,
        ),
      ),
    );
  }

  Widget _badge(
    BuildContext context, {
    required IconData icon,
    required String label,
    bool accent = false,
  }) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final fg = accent ? tokens.accentText : paper.inkMuted;
    final radius = BorderRadius.circular(999);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: accent
              ? [
                  Color.alphaBlend(
                    tokens.accent.withValues(alpha: dark ? 0.24 : 0.14),
                    paper.surfacePillWhiteTop,
                  ),
                  Color.alphaBlend(
                    tokens.accent.withValues(alpha: dark ? 0.14 : 0.07),
                    paper.surfacePillWhiteBottom,
                  ),
                ]
              : [
                  paper.surfacePillWhiteTop.withValues(alpha: dark ? 0.72 : 0.88),
                  paper.surfacePillWhiteBottom.withValues(alpha: dark ? 0.62 : 0.76),
                ],
        ),
        border: Border.all(
          color: accent
              ? tokens.accent.withValues(alpha: dark ? 0.34 : 0.26)
              : (dark
                    ? Colors.white.withValues(alpha: 0.10)
                    : tokens.border),
          width: 0.9,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9.5, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13.5, color: fg),
            const SizedBox(width: 4.5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: accent ? FontWeight.w600 : FontWeight.w500,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildImagePreview(BuildContext context, {required bool wide}) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final zh = _isZh;
    final radius = BorderRadius.circular(18);
    final shape = RoundedRectangleBorder(borderRadius: radius);

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            tokens.wellBg.withValues(alpha: dark ? 0.75 : 0.85),
            tokens.surfacePanelBottomSolid.withValues(alpha: dark ? 0.55 : 0.62),
          ],
        ),
      ),
      child: CustomPaint(
        foregroundPainter: WaterDropRimPainter(
          shape: shape,
          dark: dark,
          refractColor: tokens.refractRgb,
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: Stack(
            fit: wide ? StackFit.expand : StackFit.loose,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _openFullImage,
                child: MouseRegion(
                  cursor: SystemMouseCursors.zoomIn,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Center(
                      child: Image(
                        image: _previewProvider,
                        fit: BoxFit.contain,
                        height: wide ? null : 148,
                        errorBuilder: (_, _, _) => Center(
                          child: Icon(
                            Icons.broken_image_outlined,
                            color: paper.inkMuted,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                right: 10,
                bottom: 10,
                child: LiquidGlassButton(
                  variant: LiquidGlassVariant.glass,
                  height: 29,
                  iconSize: 14.5,
                  fontSize: 11.8,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  icon: Icons.zoom_in_rounded,
                  label: zh ? '原图对照' : 'Original',
                  onPressed: _openFullImage,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildResultWorkbench(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final scheme = Theme.of(context).colorScheme;
    final zh = _isZh;
    final text = _controller.text.trim();
    final structure = inspectRecognizedMarkdownStructure(text);
    final canSwitchFormat =
        _structuredMarkdown.isNotEmpty &&
        _rawPlainText.isNotEmpty &&
        _structuredMarkdown != _rawPlainText;
    final cardRadius = BorderRadius.circular(18);
    final cardShape = RoundedRectangleBorder(borderRadius: cardRadius);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Dynamic liquid-glass control bar (zero Material ChoiceChip/ActionChip)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            LiquidSegmentedControl<bool>(
              height: 33,
              compact: true,
              value: _editMode,
              onChanged: (edit) => setState(() => _editMode = edit),
              options: [
                LiquidSegmentOption<bool>(
                  key: const ValueKey('image-recognize-preview-tab'),
                  value: false,
                  icon: Icons.visibility_outlined,
                  label: zh ? '预览效果' : 'Preview',
                ),
                LiquidSegmentOption<bool>(
                  key: const ValueKey('image-recognize-edit-tab'),
                  value: true,
                  icon: Icons.edit_outlined,
                  label: zh ? '编辑内容' : 'Edit',
                ),
              ],
            ),
            if (canSwitchFormat)
              LiquidSegmentedControl<bool>(
                height: 33,
                compact: true,
                value: _preserveFormat,
                onChanged: _busy ? null : _switchFormatMode,
                options: [
                  LiquidSegmentOption<bool>(
                    key: const ValueKey('image-recognize-structured-chip'),
                    value: true,
                    icon: Icons.table_chart_outlined,
                    label: zh ? '表格与排版' : 'Structured',
                  ),
                  LiquidSegmentOption<bool>(
                    key: const ValueKey('image-recognize-plain-chip'),
                    value: false,
                    icon: Icons.notes_rounded,
                    label: zh ? '纯文字' : 'Plain Text',
                  ),
                ],
              ),
            if (Platform.isAndroid)
              LiquidGlassButton(
                variant: LiquidGlassVariant.glass,
                height: 33,
                iconSize: 15,
                fontSize: 12.2,
                padding: const EdgeInsets.symmetric(horizontal: 11),
                icon: Icons.translate_rounded,
                label: _latin ? 'English' : (zh ? '中英混合' : 'Chinese + EN'),
                onPressed: _busy
                    ? null
                    : () {
                        setState(() => _latin = !_latin);
                        unawaited(_runOfflineRecognition());
                      },
              ),
            if (widget.canUseVisionAi)
              LiquidGlassButton(
                key: const ValueKey('image-recognize-vision-ai-btn'),
                variant: LiquidGlassVariant.tinted,
                height: 33,
                iconSize: 15,
                fontSize: 12.2,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                icon: Icons.auto_awesome_rounded,
                label: zh ? 'AI 视觉识别' : 'AI Vision',
                onPressed: _busy ? null : _runVisionAiRecognition,
              ),
            if (widget.canUseTextAiPolish && text.isNotEmpty)
              LiquidGlassButton(
                key: const ValueKey('image-recognize-ai-polish-btn'),
                variant: LiquidGlassVariant.tinted,
                height: 33,
                iconSize: 15,
                fontSize: 12.2,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                icon: Icons.auto_fix_high_rounded,
                label: zh ? 'AI 校对排版' : 'AI Polish',
                onPressed: _busy ? null : _runAiPolish,
              ),
            LiquidGlassButton(
              variant: LiquidGlassVariant.glass,
              height: 33,
              iconSize: 16.5,
              tooltip: zh ? '重新本地识别' : 'Re-run Local OCR',
              icon: Icons.refresh_rounded,
              onPressed: _busy ? null : _runOfflineRecognition,
            ),
          ],
        ),
        const SizedBox(height: 10),
        // Detected structure summary badges
        if (text.isNotEmpty || _engineLabel.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 9),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (structure.tables > 0)
                  _badge(
                    context,
                    icon: Icons.table_chart_outlined,
                    label: zh
                        ? '表格 ×${structure.tables}'
                        : 'Table ×${structure.tables}',
                    accent: true,
                  ),
                if (structure.headings > 0)
                  _badge(
                    context,
                    icon: Icons.title_rounded,
                    label: zh
                        ? '标题 ×${structure.headings}'
                        : 'Heading ×${structure.headings}',
                  ),
                if (structure.listItems > 0)
                  _badge(
                    context,
                    icon: Icons.format_list_bulleted_rounded,
                    label: zh
                        ? '列表 ×${structure.listItems}'
                        : 'List ×${structure.listItems}',
                  ),
                if (text.isNotEmpty &&
                    structure.tables == 0 &&
                    structure.headings == 0 &&
                    structure.listItems == 0)
                  _badge(
                    context,
                    icon: Icons.notes_rounded,
                    label: zh ? '纯文字段落' : 'Plain Text',
                  ),
                if (_engineLabel.isNotEmpty)
                  _badge(
                    context,
                    icon: Icons.memory_rounded,
                    label: _engineLabel,
                  ),
              ],
            ),
          ),
        if (_notice.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: UiText(
              _notice,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: paper.inkMuted),
            ),
          ),
        if (_error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: scheme.errorContainer.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: scheme.error.withValues(alpha: 0.25),
                ),
              ),
              child: UiText(
                _error,
                style: TextStyle(fontSize: 12.5, color: scheme.error),
              ),
            ),
          ),
        // Main preview / editor crystalline surface
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: cardRadius,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  tokens.surfaceCardTopSolid.withValues(alpha: dark ? 0.72 : 0.88),
                  tokens.surfaceCardBottomSolid.withValues(
                    alpha: dark ? 0.64 : 0.78,
                  ),
                ],
              ),
            ),
            child: CustomPaint(
              foregroundPainter: WaterDropRimPainter(
                shape: cardShape,
                dark: dark,
                refractColor: tokens.refractRgb,
              ),
              child: ClipRRect(
                borderRadius: cardRadius,
                child: _busy && text.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.4,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              zh
                                  ? '正在识别图片中的文字与表格…'
                                  : 'Recognizing text and tables…',
                              style: TextStyle(
                                fontSize: 13.5,
                                color: paper.inkMuted,
                              ),
                            ),
                            if (_cancelToken != null) ...[
                              const SizedBox(height: 10),
                              LiquidGlassButton(
                                variant: LiquidGlassVariant.ghost,
                                height: 32,
                                label: zh ? '停止' : 'Stop',
                                onPressed: _cancelRunning,
                              ),
                            ],
                          ],
                        ),
                      )
                    : _editMode
                    ? TextField(
                        key: const ValueKey('image-recognize-editor-field'),
                        controller: _controller,
                        onChanged: (_) => setState(() {}),
                        expands: true,
                        minLines: null,
                        maxLines: null,
                        textAlignVertical: TextAlignVertical.top,
                        style: const TextStyle(height: 1.65, fontSize: 14),
                        decoration: InputDecoration(
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          filled: false,
                          contentPadding: const EdgeInsets.all(15),
                          hintText: zh
                              ? '在此微调识别结果（支持 Markdown 表格与标题）'
                              : 'Edit recognized text or Markdown table here',
                        ),
                      )
                    : text.isEmpty
                    ? Center(
                        child: Text(
                          zh
                              ? '未识别到文字内容，请重试或切换识别方式'
                              : 'No text detected.',
                          style: TextStyle(
                            color: paper.inkMuted,
                            fontSize: 13.5,
                          ),
                        ),
                      )
                    : Stack(
                        children: [
                          SingleChildScrollView(
                            key: const ValueKey(
                              'image-recognize-preview-scroll',
                            ),
                            padding: const EdgeInsets.all(15),
                            child: AiMarkdown(text),
                          ),
                          if (_busy)
                            Positioned(
                              left: 0,
                              right: 0,
                              top: 0,
                              child: LinearProgressIndicator(
                                minHeight: 2.5,
                                color: tokens.accent,
                              ),
                            ),
                        ],
                      ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final zh = _isZh;
    final hasContent = _controller.text.trim().isNotEmpty;
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 780;
    final maxW = wide ? 940.0 : 560.0;
    final maxH = (size.height * 0.85).clamp(450.0, 690.0);

    return LiquidGlassDialog(
      key: const ValueKey('image-recognize-dialog'),
      maxWidth: maxW,
      maxHeight: maxH,
      radius: 24,
      padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header
          Row(
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      tokens.accent.withValues(alpha: dark ? 0.30 : 0.18),
                      tokens.accent.withValues(alpha: dark ? 0.14 : 0.08),
                    ],
                  ),
                  border: Border.all(
                    color: tokens.accent.withValues(alpha: dark ? 0.36 : 0.25),
                  ),
                ),
                child: SizedBox(
                  width: 36,
                  height: 36,
                  child: Icon(
                    Icons.document_scanner_outlined,
                    size: 19,
                    color: tokens.accentText,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      zh ? '识别为文字 / 表格' : 'Recognize as Text / Table',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      zh
                          ? '有表格自动转为可编辑表格，文字转为笔记正文；替换后可随时撤销恢复原图'
                          : 'Tables become editable tables and text becomes note content. Undo restores the image.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: paper.inkMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              LiquidGlassButton(
                variant: LiquidGlassVariant.glass,
                height: 32,
                iconSize: 17,
                tooltip: uiLabel(context, AppText.cancel),
                icon: Icons.close_rounded,
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // Body: side-by-side on desktop, stacked on mobile
          Expanded(
            child: wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        flex: 4,
                        child: _buildImagePreview(context, wide: true),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        flex: 6,
                        child: _buildResultWorkbench(context),
                      ),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildImagePreview(context, wide: false),
                      const SizedBox(height: 12),
                      Expanded(child: _buildResultWorkbench(context)),
                    ],
                  ),
          ),
          const SizedBox(height: 16),
          // Footer: all Pure liquid-crystal kinetic buttons
          Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              LiquidGlassButton(
                variant: LiquidGlassVariant.ghost,
                height: 36,
                iconSize: 16,
                icon: Icons.copy_outlined,
                label: uiLabel(context, zh ? '复制文本' : 'Copy Text'),
                onPressed: hasContent && !_busy ? _copyText : null,
              ),
              Wrap(
                spacing: 9,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_busy && _cancelToken != null)
                    LiquidGlassButton(
                      variant: LiquidGlassVariant.ghost,
                      height: 36,
                      label: zh ? '停止' : 'Stop',
                      onPressed: _cancelRunning,
                    )
                  else
                    LiquidGlassButton(
                      variant: LiquidGlassVariant.ghost,
                      height: 36,
                      label: uiLabel(context, AppText.cancel),
                      onPressed: () => Navigator.pop(context),
                    ),
                  LiquidGlassButton(
                    key: const ValueKey('image-recognize-insert-below-btn'),
                    variant: LiquidGlassVariant.glass,
                    height: 38,
                    iconSize: 16.5,
                    padding: const EdgeInsets.symmetric(horizontal: 15),
                    icon: Icons.playlist_add_rounded,
                    label: zh ? '插在图片下方' : 'Insert Below',
                    onPressed: hasContent && !_busy
                        ? () => _apply(ImageRecognizeApplyMode.insertBelow)
                        : null,
                  ),
                  LiquidGlassButton(
                    key: const ValueKey('image-recognize-replace-btn'),
                    variant: LiquidGlassVariant.primary,
                    height: 38,
                    iconSize: 16.5,
                    padding: const EdgeInsets.symmetric(horizontal: 17),
                    icon: Icons.swap_horiz_rounded,
                    label: zh ? '替换图片' : 'Replace Image',
                    onPressed: hasContent && !_busy
                        ? () => _apply(ImageRecognizeApplyMode.replaceImage)
                        : null,
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}
