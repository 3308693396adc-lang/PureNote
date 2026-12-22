import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ai/deepseek_client.dart';
import '../ai/local_llm/llm_model_registry.dart';
import '../ai/local_llm/llm_provider_router.dart';
import '../ai/translation_service.dart';
import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../theme/app_theme.dart';

/// Displays a minimal, context-aware DeepSeek translation dialog for selected
/// text in Note Editor or PDF Reader.
///
/// - When [onSaveAsAnnotation] is provided, renders a primary "存为批注" button
///   that saves the translation (along with its brief context note when
///   present) directly as an annotation on the current selection in one tap.
/// - When [onReplace] is provided, renders a "替换原文" button that replaces the
///   original selection with ONLY the clean translated text.
Future<void> showSelectionTranslationDialog({
  required BuildContext context,
  required String sourceText,
  String? surroundingContext,
  required String baseUrl,
  required String apiKey,
  required String model,
  String? providerModelId,
  AiThinkingLevel? thinkingLevel,
  LlmProviderRouter? llmRouter,
  TranslationService? service,
  Future<bool> Function(String translated)? onSaveAsAnnotation,
  Future<bool> Function(String translated)? onReplace,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogCtx) => _SelectionTranslationDialog(
      sourceText: sourceText,
      surroundingContext: surroundingContext,
      baseUrl: baseUrl,
      apiKey: apiKey,
      model: model,
      providerModelId: providerModelId,
      thinkingLevel: thinkingLevel,
      llmRouter: llmRouter,
      service: service ?? TranslationService.instance,
      onSaveAsAnnotation: onSaveAsAnnotation,
      onReplace: onReplace,
    ),
  );
}

class _SelectionTranslationDialog extends StatefulWidget {
  const _SelectionTranslationDialog({
    required this.sourceText,
    required this.surroundingContext,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.providerModelId,
    this.thinkingLevel,
    this.llmRouter,
    required this.service,
    this.onSaveAsAnnotation,
    this.onReplace,
  });

  final String sourceText;
  final String? surroundingContext;
  final String baseUrl;
  final String apiKey;
  final String model;
  final String? providerModelId;
  final AiThinkingLevel? thinkingLevel;
  final LlmProviderRouter? llmRouter;
  final TranslationService service;
  final Future<bool> Function(String translated)? onSaveAsAnnotation;
  final Future<bool> Function(String translated)? onReplace;

  @override
  State<_SelectionTranslationDialog> createState() =>
      _SelectionTranslationDialogState();
}

class _SelectionTranslationDialogState
    extends State<_SelectionTranslationDialog> {
  TranslationTarget _target = TranslationTarget.auto;
  AiCancelToken? _cancelToken;
  String _rawOutput = '';
  String? _error;
  bool _loading = true;
  bool _saving = false;
  bool _copied = false;
  int _requestId = 0;

  ParsedTranslationResult get _parsed =>
      parseTranslationResponse(_rawOutput, streaming: _loading);

  bool get _hasContext =>
      normalizeTranslationContext(
        widget.sourceText,
        widget.surroundingContext,
      ) !=
      null;

  @override
  void initState() {
    super.initState();
    unawaited(_runTranslate());
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  Future<void> _runTranslate({bool bypassCache = false}) async {
    _cancelToken?.cancel();
    final token = AiCancelToken();
    _cancelToken = token;
    final reqId = ++_requestId;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
        _copied = false;
        if (bypassCache) _rawOutput = '';
      });
    }
    try {
      final result = await widget.service.translateStream(
        text: widget.sourceText,
        context: widget.surroundingContext,
        target: _target,
        baseUrl: widget.baseUrl,
        apiKey: widget.apiKey,
        model: widget.model,
        providerModelId: widget.providerModelId,
        thinkingLevel: widget.thinkingLevel,
        llmRouter: widget.llmRouter,
        cancelToken: token,
        bypassCache: bypassCache,
        onProgress: (partial) {
          if (!mounted || reqId != _requestId) return;
          setState(() {
            _rawOutput = partial;
            _error = null;
          });
        },
      );
      if (!mounted || reqId != _requestId) return;
      setState(() {
        _rawOutput = result;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || reqId != _requestId || token.isCancelled) return;
      final chinese = Localizations.localeOf(context).languageCode == 'zh';
      final errText = '$error';
      final isMissingGeminiKey = errText.contains('MISSING_GEMINI_API_KEY');
      final isMissingDeepSeekKey = errText.contains('MISSING_DEEPSEEK_API_KEY');
      final msg = isMissingGeminiKey
          ? (chinese
                ? '尚未配置 Gemini API Key，请先在「设置 → AI」中填写后再使用翻译。'
                : 'Gemini API Key is not configured. Please add it in Settings → AI.')
          : isMissingDeepSeekKey
          ? (chinese
                ? '尚未配置 DeepSeek API Key，请先在「设置 → AI」中填写后再使用翻译。'
                : 'DeepSeek API Key is not configured. Please add it in Settings → AI.')
          : publicAiFailure(error, apiKey: widget.apiKey)
                .replaceFirst('Bad state: ', '')
                .replaceFirst('StateError: ', '');
      setState(() {
        _error = msg;
        _loading = false;
      });
    }
  }

  Future<void> _copyTranslation() async {
    final text = _parsed.translation.trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _copied = true);
    Future<void>.delayed(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  Future<void> _saveAsAnnotation() async {
    final parsed = _parsed;
    final text = parsed.translation.trim();
    if (text.isEmpty || _saving || widget.onSaveAsAnnotation == null) return;
    final effectiveTarget = resolveTranslationTarget(
      widget.sourceText,
      requested: _target,
    );
    final payload = parsed.hasContextNote
        ? (effectiveTarget == TranslationTarget.en
              ? '$text\nContext: ${parsed.contextNote}'
              : '$text\n语境：${parsed.contextNote}')
        : text;
    setState(() => _saving = true);
    try {
      final ok = await widget.onSaveAsAnnotation!(payload);
      if (ok && mounted) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _replaceSelection() async {
    final text = _parsed.translation.trim();
    if (text.isEmpty || _saving || widget.onReplace == null) return;
    setState(() => _saving = true);
    try {
      final ok = await widget.onReplace!(text);
      if (ok && mounted) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _targetPill(
    TranslationTarget value,
    String label,
    PaperPalette paper,
    ColorScheme scheme,
  ) {
    final selected = _target == value;
    return InkWell(
      key: ValueKey('translate-target-${value.name}'),
      borderRadius: BorderRadius.circular(999),
      onTap: () {
        if (_target == value) return;
        setState(() {
          _target = value;
          _rawOutput = '';
        });
        unawaited(_runTranslate());
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: selected
              ? scheme.primary.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? scheme.primary : paper.inkMuted,
          ),
        ),
      ),
    );
  }

  Widget _buildFooterActions({
    required BuildContext context,
    required PaperPalette paper,
    required ColorScheme scheme,
    required bool chinese,
    required bool hasResult,
  }) {
    final canCopy = hasResult;
    final canReplace = hasResult && !_loading && widget.onReplace != null;
    final hasAnnotate = widget.onSaveAsAnnotation != null;

    Widget buildCopyButton({required bool compact}) => TextButton.icon(
      key: const ValueKey('translate-copy-btn'),
      style: TextButton.styleFrom(
        minimumSize: Size(0, compact ? 34 : 36),
        padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 11),
        backgroundColor: compact ? paper.subtleFill : null,
        shape: const StadiumBorder(),
      ),
      onPressed: _copyTranslation,
      icon: Icon(
        _copied ? Icons.check_rounded : Icons.copy_rounded,
        size: 14.5,
      ),
      label: Text(
        _copied
            ? (chinese ? '已复制' : 'Copied')
            : (chinese ? '复制' : 'Copy'),
        style: TextStyle(
          fontSize: compact ? 12.5 : 13,
          fontWeight: FontWeight.w600,
        ),
      ),
    );

    Widget buildReplaceButton({required bool compact}) => TextButton.icon(
      key: const ValueKey('translate-replace-btn'),
      style: TextButton.styleFrom(
        minimumSize: Size(0, compact ? 34 : 36),
        padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 11),
        backgroundColor: compact ? paper.subtleFill : null,
        shape: const StadiumBorder(),
      ),
      onPressed: _saving ? null : _replaceSelection,
      icon: const Icon(Icons.swap_horiz_rounded, size: 15),
      label: Text(
        chinese ? '替换原文' : 'Replace',
        style: TextStyle(
          fontSize: compact ? 12.5 : 13,
          fontWeight: FontWeight.w600,
        ),
      ),
    );

    final closeBtn = hasAnnotate
        ? TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 38),
              padding: const EdgeInsets.symmetric(horizontal: 14),
            ),
            onPressed: () => Navigator.of(context).pop(),
            child: const UiText(AppText.close),
          )
        : FilledButton.tonal(
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 38),
              padding: const EdgeInsets.symmetric(horizontal: 16),
            ),
            onPressed: () => Navigator.of(context).pop(),
            child: const UiText(AppText.close),
          );

    final annotateBtn = hasAnnotate
        ? FilledButton.icon(
            key: const ValueKey('translate-save-annotation-btn'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 38),
              padding: const EdgeInsets.symmetric(horizontal: 14),
            ),
            onPressed: (!hasResult || _loading || _saving)
                ? null
                : _saveAsAnnotation,
            icon: const Icon(Icons.add_comment_outlined, size: 15.5),
            label: Text(chinese ? '存为批注' : 'Save Note'),
          )
        : null;

    return LayoutBuilder(
      builder: (ctx, constraints) {
        final wide = constraints.maxWidth >= 380;
        final hasSecondary = canCopy || canReplace;

        if (wide || !hasAnnotate) {
          return Row(
            children: [
              if (canCopy) buildCopyButton(compact: false),
              if (canCopy && canReplace) const SizedBox(width: 4),
              if (canReplace) buildReplaceButton(compact: false),
              const Spacer(),
              closeBtn,
              if (annotateBtn != null) ...[
                const SizedBox(width: 8),
                annotateBtn,
              ],
            ],
          );
        }

        // Compact phone layout: keep secondary actions horizontally aligned in
        // a subtle row above the primary row instead of stacking 4 buttons
        // vertically on the right edge.
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (hasSecondary) ...[
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (canCopy) buildCopyButton(compact: true),
                  if (canReplace) buildReplaceButton(compact: true),
                ],
              ),
              const SizedBox(height: 10),
            ],
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                closeBtn,
                const SizedBox(width: 8),
                annotateBtn!,
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _buildSelectionContextMenu(
    BuildContext context,
    EditableTextState editableTextState,
  ) {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final items = editableTextState.contextMenuButtonItems.map((item) {
      if (item.label != null) return item;
      final label = switch (item.type) {
        ContextMenuButtonType.copy => chinese ? '复制' : 'Copy',
        ContextMenuButtonType.cut => chinese ? '剪切' : 'Cut',
        ContextMenuButtonType.paste => chinese ? '粘贴' : 'Paste',
        ContextMenuButtonType.selectAll => chinese ? '全选' : 'Select all',
        _ => null,
      };
      return label == null ? item : item.copyWith(label: label);
    }).toList();
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: editableTextState.contextMenuAnchors,
      buttonItems: items,
    );
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final effectiveTarget = resolveTranslationTarget(
      widget.sourceText,
      requested: _target,
    );
    final parsed = _parsed;
    final hasResult = parsed.translation.trim().isNotEmpty;
    final maxW = math.min(480.0, MediaQuery.sizeOf(context).width - 40);
    final maxContentH = math.max(
      180.0,
      MediaQuery.sizeOf(context).height * 0.56,
    );

    return AlertDialog(
      key: const ValueKey('selection-translation-dialog'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
      contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
      title: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              Icons.translate_rounded,
              size: 16,
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: 9),
          Text(
            chinese ? '翻译' : 'Translate',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: paper.slotTrackFill,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _targetPill(
                  TranslationTarget.auto,
                  chinese ? '自动' : 'Auto',
                  paper,
                  scheme,
                ),
                _targetPill(
                  TranslationTarget.zh,
                  '中',
                  paper,
                  scheme,
                ),
                _targetPill(
                  TranslationTarget.en,
                  'EN',
                  paper,
                  scheme,
                ),
              ],
            ),
          ),
          const SizedBox(width: 2),
          IconButton(
            key: const ValueKey('translate-retry-btn'),
            tooltip: chinese ? '重新翻译' : 'Retranslate',
            visualDensity: VisualDensity.compact,
            iconSize: 17,
            onPressed: _loading
                ? null
                : () => unawaited(_runTranslate(bypassCache: true)),
            icon: Icon(Icons.refresh_rounded, color: paper.inkMuted),
          ),
        ],
      ),
      content: SizedBox(
        width: maxW,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxContentH),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Compact source preview with context-aware indicator
                    Container(
                      padding: const EdgeInsets.fromLTRB(11, 8, 11, 8),
                      decoration: BoxDecoration(
                        color: paper.subtleFill,
                        borderRadius: BorderRadius.circular(10),
                        border: Border(
                          left: BorderSide(
                            color: scheme.primary.withValues(alpha: 0.45),
                            width: 2.5,
                          ),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: SelectableText(
                              widget.sourceText.trim().replaceAll(
                                RegExp(r'\s+'),
                                ' ',
                              ),
                              key: const ValueKey('translate-source-text'),
                              contextMenuBuilder: _buildSelectionContextMenu,
                              style: TextStyle(
                                fontSize: 12.6,
                                height: 1.45,
                                color: paper.inkMuted,
                              ),
                            ),
                          ),
                          if (_hasContext) ...[
                            const SizedBox(width: 8),
                            Container(
                              key: const ValueKey('translate-context-badge'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.primary.withValues(alpha: 0.10),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                chinese ? '结合语境' : 'In context',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: scheme.primary,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    // Translation result + optional contextual nuance note
                    Container(
                      constraints: const BoxConstraints(minHeight: 76),
                      padding: const EdgeInsets.all(13),
                      decoration: BoxDecoration(
                        color: paper.sheet,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: paper.listDividerSoft),
                      ),
                      child: _error != null
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  Icons.error_outline_rounded,
                                  size: 17,
                                  color: scheme.error,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: SelectableText(
                                    _error!,
                                    key: const ValueKey('translate-error-text'),
                                    contextMenuBuilder:
                                        _buildSelectionContextMenu,
                                    style: TextStyle(
                                      fontSize: 13.2,
                                      height: 1.5,
                                      color: scheme.error,
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : (!hasResult && _loading)
                          ? Row(
                              children: [
                                SizedBox(
                                  width: 15,
                                  height: 15,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: scheme.primary,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  effectiveTarget == TranslationTarget.en
                                      ? (chinese
                                            ? (_hasContext
                                                  ? '正在结合语境译为英文…'
                                                  : '正在译为英文…')
                                            : (_hasContext
                                                  ? 'Translating in context...'
                                                  : 'Translating to English...'))
                                      : (chinese
                                            ? (_hasContext
                                                  ? '正在结合语境译为中文…'
                                                  : '正在译为中文…')
                                            : (_hasContext
                                                  ? 'Translating in context...'
                                                  : 'Translating to Chinese...')),
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    color: paper.inkMuted,
                                  ),
                                ),
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SelectableText(
                                  parsed.translation,
                                  key: const ValueKey('translate-result-text'),
                                  contextMenuBuilder:
                                      _buildSelectionContextMenu,
                                  style: TextStyle(
                                    fontSize: 15,
                                    height: 1.6,
                                    fontWeight: FontWeight.w500,
                                    color: paper.ink,
                                  ),
                                ),
                                if (parsed.hasContextNote) ...[
                                  const SizedBox(height: 10),
                                  Container(
                                    key: const ValueKey(
                                      'translate-context-note',
                                    ),
                                    padding: const EdgeInsets.fromLTRB(
                                      10,
                                      8,
                                      10,
                                      8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: paper.subtleFill,
                                      borderRadius: BorderRadius.circular(9),
                                      border: Border.all(
                                        color: paper.hairline,
                                      ),
                                    ),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            top: 2,
                                          ),
                                          child: Icon(
                                            Icons.auto_stories_outlined,
                                            size: 14,
                                            color: scheme.primary,
                                          ),
                                        ),
                                        const SizedBox(width: 7),
                                        Expanded(
                                          child: SelectableText(
                                            chinese
                                                ? '语境：${parsed.contextNote}'
                                                : 'Context: ${parsed.contextNote}',
                                            key: const ValueKey(
                                              'translate-context-note-text',
                                            ),
                                            contextMenuBuilder:
                                                _buildSelectionContextMenu,
                                            style: TextStyle(
                                              fontSize: 12.3,
                                              height: 1.48,
                                              color: paper.inkMuted,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                if (_loading) ...[
                                  const SizedBox(height: 8),
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: SizedBox(
                                      width: 13,
                                      height: 13,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 1.8,
                                        color: scheme.primary,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            _buildFooterActions(
              context: context,
              paper: paper,
              scheme: scheme,
              chinese: chinese,
              hasResult: hasResult,
            ),
          ],
        ),
      ),
    );
  }
}
