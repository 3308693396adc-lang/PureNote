import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../scan/scan_service.dart';
import '../scan/image_edit.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import 'desktop_window_controls.dart';
import 'page_backdrop.dart';
import 'scan_image_editor.dart';
import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';

class ScanResult {
  const ScanResult.text(this.text, this.append, {this.formatted = false})
    : ai = null,
      image = null,
      original = null;
  const ScanResult.ai(this.ai)
    : text = '',
      append = false,
      formatted = false,
      image = null,
      original = null;
  const ScanResult.image(this.image, this.original)
    : text = '',
      append = false,
      formatted = false,
      ai = null;
  final String text;
  final bool append;
  final bool formatted;
  final ScanAiDraft? ai;
  final Uint8List? image, original;
}

class ScanPage extends StatefulWidget {
  const ScanPage({
    super.key,
    required this.image,
    required this.service,
    required this.vision,
  });
  final ScanImage image;
  final ScanService service;
  final bool vision;
  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  bool _leaving = false;
  bool get _active => mounted && !_leaving;
  ImageProvider? _previewProvider;
  late ScanImage _image;
  ImageEditState _editState = const ImageEditState();
  @override
  void initState() {
    super.initState();
    _image = widget.image;
    final data = widget.image.previewBytes;
    if (data != null) {
      _previewProvider = ResizeImage.resizeIfNeeded(
        900,
        null,
        MemoryImage(data),
      );
    } else {
      unawaited(_loadPreview());
    }
  }

  Future<void> _loadPreview() async {
    try {
      final image = _image;
      final data = await image.bytes();
      if (_active && identical(image, _image)) {
        setState(() {
          _previewProvider = ResizeImage.resizeIfNeeded(
            900,
            null,
            MemoryImage(data),
          );
        });
      }
    } catch (_) {
      if (_active) {
        setState(() => _error = "Unable to read this image. Choose it again.");
      }
    }
  }

  final _text = TextEditingController();
  bool _busy = false, _recognized = false, _latin = false;
  bool _preserveFormat = true;
  String _rawOcrText = '';
  String _formattedOcrText = '';
  String _error = '', _engine = '', _notice = '';
  @override
  void dispose() {
    _previewProvider?.evict();
    if (!identical(_image, widget.image)) {
      unawaited(widget.service.release(_image).catchError((_) {}));
    }
    _text.dispose();
    super.dispose();
  }

  void _setPreserveFormat(bool preserve) {
    if (_preserveFormat == preserve) return;
    setState(() {
      _preserveFormat = preserve;
      final next = preserve ? _formattedOcrText : _rawOcrText;
      if (next.isNotEmpty) {
        _text.text = next;
      }
    });
  }

  Future<bool> _recognize() async {
    setState(() {
      _busy = true;
      _error = '';
      _text.clear();
      _rawOcrText = '';
      _formattedOcrText = '';
      _recognized = false;
      _engine = '';
      _notice = '';
    });
    try {
      final result = await widget.service.recognize(_image, latin: _latin);
      if (!_active) return false;
      final formatted = result.bestFormattedText;
      final displayed = _preserveFormat ? formatted : result.text;
      setState(() {
        _recognized = true;
        _rawOcrText = result.text;
        _formattedOcrText = formatted;
        _text.text = displayed;
        _engine = result.engine;
        _notice = result.notice;
        if (displayed.trim().isEmpty) {
          _error = "No text found. Try another OCR language or a clearer, upright image.";
        }
      });
      return displayed.trim().isNotEmpty;
    } catch (error) {
      if (_active) {
        setState(
          () => _error = error is PlatformException
              ? error.message ?? "Local OCR failed. Please retry."
              : '$error'.replaceFirst('Bad state: ', ''),
        );
      }
      return false;
    } finally {
      if (_active) setState(() => _busy = false);
    }
  }

  Future<void> _ask() async {
    if (!widget.vision) {
      if (!_recognized && !await _recognize()) return;
      if (!mounted || _leaving || _text.text.trim().isEmpty) return;
      Navigator.pop(
        context,
        ScanResult.ai(
          ScanAiDraft(
            text: _text.text,
            description: "Text mode: only your confirmed OCR text is sent. The current model does not declare image support.",
          ),
        ),
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final bytes = await _image.bytes();
      if (mounted && !_leaving) {
        Navigator.pop(
          context,
          ScanResult.ai(
            ScanAiDraft(
              image: bytes,
              description: "Image mode: this image and your question are sent only after you confirm in the AI panel.",
            ),
          ),
        );
      }
    } catch (_) {
      if (_active) {
        setState(() {
          _busy = false;
          _error = "Unable to read this image. Choose it again.";
        });
      }
    }
  }

  Future<void> _insertImage() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final original = await widget.image.originalBytes();
      final edited = !identical(_image, widget.image);
      final visible = edited ? await _image.bytes() : original;
      if (!mounted || _leaving) return;
      Navigator.pop(
        context,
        ScanResult.image(visible, edited ? original : null),
      );
    } catch (_) {
      if (_active) {
        setState(() {
          _busy = false;
          _error = 'Unable to read this image. Choose it again.';
        });
      }
    }
  }

  Future<void> _editImage() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      // Reuse the original AND the previous edit state, so reopening never
      // silently restores previously removed or redacted content.
      final original = await widget.image.bytes();
      if (!mounted || _leaving) return;
      final result = await Navigator.push<ScanImageEditResult>(
        context,
        MaterialPageRoute(
          builder: (_) =>
              ScanImageEditor(bytes: original, initialState: _editState),
        ),
      );
      if (result == null || !mounted || _leaving) return;
      final bytes = result.bytes;
      setState(() {
        _busy = true;
        _error = '';
      });
      final saved = await widget.service.saveEdited(bytes);
      if (!mounted || _leaving) {
        await widget.service.release(saved);
        return;
      }
      final old = _image;
      _previewProvider?.evict();
      setState(() {
        _image = saved;
        _editState = result.state;
        _previewProvider = ResizeImage.resizeIfNeeded(
          900,
          null,
          MemoryImage(bytes),
        );
        _recognized = false;
        _text.clear();
        _engine = '';
        _notice = '';
      });
      if (!identical(old, widget.image)) await widget.service.release(old);
    } catch (_) {
      if (_active) {
        setState(
          () => _error = "Image processing failed. The original is retained. Please retry.",
        );
      }
    } finally {
      if (_active) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _leaving = true;
      },
      child: PageBackdrop(
        slot: 'records',
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            flexibleSpace: const DesktopTitleBarDragRegion(),
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  uiLabel(context, 'Optical Light Table'),
                  style: EditorialStyle.eyebrow(context),
                ),
                const UiText(AppText.scan),
              ],
            ),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: paper.accentSoft,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: scheme.primary.withValues(alpha: 0.18),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.shield_outlined,
                          size: 14,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 5),
                        UiText(
                          'Local OCR Only',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: scheme.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (_busy)
                const Padding(
                  padding: EdgeInsets.only(right: 16),
                  child: Center(
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                ),
              const DesktopWindowControls(inAppBar: true),
            ],
          ),
          body: SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 820;
                final previewCard = LiquidCard(
                  padding: const EdgeInsets.all(16),
                  radius: 16,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.photo_filter_outlined,
                            size: 16,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              uiLabel(context, 'Light Table'),
                              style: Theme.of(context).textTheme.labelLarge
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: paper.subtleFill,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '${_image.width} × ${_image.height}',
                              style: EditorialStyle.tabular(
                                TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: paper.inkMuted,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          decoration: BoxDecoration(
                            color: const Color(0xFF0E121B),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: paper.specularTopColor.withValues(
                                alpha: 0.45,
                              ),
                            ),
                          ),
                          height: wide
                              ? (constraints.maxHeight * .56).clamp(
                                  220.0,
                                  460.0,
                                )
                              : _recognized
                              ? 164
                              : (constraints.maxHeight * .40).clamp(
                                  130.0,
                                  320.0,
                                ),
                          child: _previewProvider == null
                              ? Center(
                                  child: Icon(
                                    Icons.image_outlined,
                                    color: paper.inkMuted,
                                  ),
                                )
                              : Padding(
                                  padding: const EdgeInsets.all(10),
                                  child: Image(
                                    image: _previewProvider!,
                                    fit: BoxFit.contain,
                                    errorBuilder: (_, _, _) => const Center(
                                      child: UiText(
                                        "Image preview unavailable. Choose it again.",
                                      ),
                                    ),
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _busy ? null : _editImage,
                            icon: const Icon(
                              Icons.crop_rotate_rounded,
                              size: 18,
                            ),
                            label: const UiText("Crop and Redact"),
                          ),
                          if (Platform.isAndroid)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: paper.subtleFill,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: paper.listDividerSoft,
                                ),
                              ),
                              child: DropdownButtonHideUnderline(
                                child: DropdownButton<bool>(
                                  value: _latin,
                                  isDense: true,
                                  items: const [
                                    DropdownMenuItem(
                                      value: false,
                                      child: UiText(AppText.chineseMixedText),
                                    ),
                                    DropdownMenuItem(
                                      value: true,
                                      child: UiText('English'),
                                    ),
                                  ],
                                  onChanged: _busy
                                      ? null
                                      : (v) => setState(() => _latin = v!),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                );

                final workbenchColumn = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LiquidCard(
                      padding: const EdgeInsets.all(16),
                      radius: 16,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              FilledButton.icon(
                                onPressed: _busy ? null : _recognize,
                                icon: const Icon(Icons.text_snippet_outlined),
                                label: const UiText('Extract Text'),
                              ),
                              FilledButton.tonalIcon(
                                onPressed: _busy ? null : _insertImage,
                                icon: const Icon(
                                  Icons.add_photo_alternate_outlined,
                                ),
                                label: const UiText('Insert Image'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _busy ? null : _ask,
                                icon: const Icon(Icons.auto_awesome_outlined),
                                label: const UiText('Ask AI'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          UiText(
                            widget.vision
                                ? "OCR works offline without uploading images. Confirm before sending an image to AI."
                                : "OCR works offline without uploading images. Ask AI sends recognized text, not the image.",
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: paper.inkMuted, height: 1.45),
                          ),
                          if (Platform.isAndroid)
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                onPressed: () => showDialog<void>(
                                  context: context,
                                  builder: (context) => AlertDialog(
                                    title: const UiText(
                                      "Local OCR and Privacy",
                                    ),
                                    content: const SingleChildScrollView(
                                      child: UiText(
                                        "Extract Text processes images locally without sending images or recognized text to Google or AI. Android uses bundled Google ML Kit models and works offline. The SDK may contact Google for compatibility information, updates and performance or usage statistics.\n\nAsk AI sends an image or text to the current AI service only after you confirm.\n\nML Kit terms and privacy:\nhttps://developers.google.com/ml-kit/terms",
                                      ),
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () => Navigator.pop(context),
                                        child: const UiText(AppText.ok),
                                      ),
                                    ],
                                  ),
                                ),
                                icon: const Icon(Icons.info_outline, size: 16),
                                label: const UiText(AppText.ocrEngineAndPrivacy),
                              ),
                            ),
                          if (_error.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: scheme.errorContainer.withValues(
                                    alpha: 0.45,
                                  ),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: UiText(
                                  _error,
                                  style: TextStyle(color: scheme.error),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (_recognized) ...[
                      const SizedBox(height: 14),
                      LiquidCard(
                        padding: const EdgeInsets.all(16),
                        radius: 16,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.article_outlined,
                                  size: 17,
                                  color: scheme.primary,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: UiText(
                                    AppText.extractedTextEditable,
                                    style: Theme.of(
                                      context,
                                    ).textTheme.titleSmall,
                                  ),
                                ),
                                Text(
                                  _engine,
                                  style: Theme.of(context).textTheme.labelSmall
                                      ?.copyWith(color: paper.inkMuted),
                                ),
                              ],
                            ),
                            if (_notice.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              UiText(
                                _notice,
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(color: paper.inkMuted),
                              ),
                            ],
                            if (_formattedOcrText.isNotEmpty &&
                                _formattedOcrText != _rawOcrText) ...[
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                children: [
                                  ChoiceChip(
                                    key: const ValueKey('scan-format-markdown'),
                                    selected: _preserveFormat,
                                    visualDensity: VisualDensity.compact,
                                    label: Text(
                                      Localizations.localeOf(
                                                context,
                                              ).languageCode ==
                                              'zh'
                                          ? '保留格式（标题/列表/表格）'
                                          : 'Preserve Format',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                    onSelected: _busy
                                        ? null
                                        : (_) => _setPreserveFormat(true),
                                  ),
                                  ChoiceChip(
                                    key: const ValueKey('scan-format-plain'),
                                    selected: !_preserveFormat,
                                    visualDensity: VisualDensity.compact,
                                    label: Text(
                                      Localizations.localeOf(
                                                context,
                                              ).languageCode ==
                                              'zh'
                                          ? '纯文本'
                                          : 'Plain Text',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                    onSelected: _busy
                                        ? null
                                        : (_) => _setPreserveFormat(false),
                                  ),
                                ],
                              ),
                            ],
                            const SizedBox(height: 12),
                            Container(
                              decoration: BoxDecoration(
                                color: paper.subtleFill.withValues(alpha: 0.55),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: paper.listDividerSoft,
                                ),
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 6,
                              ),
                              child: TextField(
                                key: const ValueKey('ocr-result-text'),
                                controller: _text,
                                onChanged: (_) => setState(() {}),
                                minLines: 6,
                                maxLines: 14,
                                enabled: !_busy,
                                style: const TextStyle(height: 1.65),
                                decoration: InputDecoration(
                                  border: InputBorder.none,
                                  enabledBorder: InputBorder.none,
                                  focusedBorder: InputBorder.none,
                                  filled: false,
                                  hintText: uiLabel(
                                    context,
                                    "No text found. Try again or cancel.",
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 14),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                TextButton.icon(
                                  onPressed: _busy
                                      ? null
                                      : () async {
                                          await Clipboard.setData(
                                            ClipboardData(text: _text.text),
                                          );
                                          if (context.mounted) {
                                            ScaffoldMessenger.of(
                                              context,
                                            ).showSnackBar(
                                              const SnackBar(
                                                content: UiText("Text copied"),
                                              ),
                                            );
                                          }
                                        },
                                  icon: const Icon(Icons.copy_outlined),
                                  label: const UiText(AppText.copyAll),
                                ),
                                FilledButton(
                                  onPressed:
                                      _busy || _text.text.trim().isEmpty
                                      ? null
                                      : () => Navigator.pop(
                                          context,
                                          ScanResult.text(
                                            _text.text,
                                            false,
                                            formatted: _preserveFormat,
                                          ),
                                        ),
                                  child: const UiText(AppText.insertAtCursor),
                                ),
                                OutlinedButton(
                                  onPressed:
                                      _busy || _text.text.trim().isEmpty
                                      ? null
                                      : () => Navigator.pop(
                                          context,
                                          ScanResult.text(
                                            _text.text,
                                            true,
                                            formatted: _preserveFormat,
                                          ),
                                        ),
                                  child: const UiText(AppText.appendToNote),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                );

                return SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                    wide ? 24 : 16,
                    8,
                    wide ? 24 : 16,
                    24 + MediaQuery.viewInsetsOf(context).bottom,
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: wide ? 1120 : 760),
                      child: wide
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(flex: 11, child: previewCard),
                                const SizedBox(width: 18),
                                Expanded(flex: 10, child: workbenchColumn),
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                previewCard,
                                const SizedBox(height: 14),
                                workbenchColumn,
                              ],
                            ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
