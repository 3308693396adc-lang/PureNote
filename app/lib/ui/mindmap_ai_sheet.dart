import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ai/deepseek_client.dart';
import '../ai/local_llm/llm_model_registry.dart';
import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../mindmap/mindmap_ai_codec.dart';
import '../mindmap/mindmap_models.dart';
import '../state/app_host.dart';
import '../state/library_controller.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import '../util/ids.dart';
import 'components.dart';

enum MindMapWorkshopApplyMode { replaceCurrent, saveAsNew }

Future<void> showMindMapAiWorkshopSheet({
  required BuildContext context,
  required MindMapDocument document,
  required AppHost host,
  required LibraryController library,
  required Future<void> Function(
    MindMapImportResult result,
    MindMapWorkshopApplyMode mode,
  ) onApplyResult,
}) async {
  final isWide = MediaQuery.sizeOf(context).width >= 720;
  Widget buildBody(BuildContext dialogCtx) => _MindMapAiWorkshopContent(
    document: document,
    host: host,
    library: library,
    onApplyResult: (res, mode) async {
      Navigator.of(dialogCtx).pop();
      await onApplyResult(res, mode);
    },
    onClose: () => Navigator.of(dialogCtx).pop(),
  );

  if (isWide) {
    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 680,
            maxHeight: MediaQuery.sizeOf(dialogCtx).height * 0.86,
          ),
          child: GlassSurface(
            radius: 22,
            elevation: 1.4,
            crispSurface: true,
            child: buildBody(dialogCtx),
          ),
        ),
      ),
    );
  } else {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (sheetCtx) => Padding(
        padding: EdgeInsets.fromLTRB(
          8,
          0,
          8,
          MediaQuery.viewInsetsOf(sheetCtx).bottom + 8,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.90,
          ),
          child: GlassSurface(
            radius: 24,
            elevation: 1.4,
            crispSurface: true,
            child: buildBody(sheetCtx),
          ),
        ),
      ),
    );
  }
}

Future<MindMapDocument?> showCreateMindMapFromSourceSheet({
  required BuildContext context,
  required AppHost host,
  required LibraryController library,
  String? initialBookPath,
  String initialTab = 'import',
  String initialText = '',
}) async {
  final isWide = MediaQuery.sizeOf(context).width >= 720;
  if (isWide) {
    return showDialog<MindMapDocument>(
      context: context,
      builder: (dialogCtx) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 640,
            maxHeight: MediaQuery.sizeOf(dialogCtx).height * 0.86,
          ),
          child: GlassSurface(
            radius: 22,
            elevation: 1.4,
            crispSurface: true,
            child: _CreateMindMapSourceContent(
              host: host,
              library: library,
              initialBookPath: initialBookPath,
              initialTab: initialTab,
              initialText: initialText,
              onCreated: (doc) => Navigator.of(dialogCtx).pop(doc),
              onClose: () => Navigator.of(dialogCtx).pop(),
            ),
          ),
        ),
      ),
    );
  }
  return showModalBottomSheet<MindMapDocument>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    elevation: 0,
    builder: (sheetCtx) => Padding(
      padding: EdgeInsets.fromLTRB(
        8,
        0,
        8,
        MediaQuery.viewInsetsOf(sheetCtx).bottom + 8,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.90,
        ),
        child: GlassSurface(
          radius: 24,
          elevation: 1.4,
          crispSurface: true,
          child: _CreateMindMapSourceContent(
            host: host,
            library: library,
            initialBookPath: initialBookPath,
            initialTab: initialTab,
            initialText: initialText,
            onCreated: (doc) => Navigator.of(sheetCtx).pop(doc),
            onClose: () => Navigator.of(sheetCtx).pop(),
          ),
        ),
      ),
    ),
  );
}

class _MindMapAiWorkshopContent extends StatefulWidget {
  const _MindMapAiWorkshopContent({
    required this.document,
    required this.host,
    required this.library,
    required this.onApplyResult,
    required this.onClose,
  });

  final MindMapDocument document;
  final AppHost host;
  final LibraryController library;
  final Future<void> Function(
    MindMapImportResult result,
    MindMapWorkshopApplyMode mode,
  ) onApplyResult;
  final VoidCallback onClose;

  @override
  State<_MindMapAiWorkshopContent> createState() =>
      _MindMapAiWorkshopContentState();
}

class _MindMapAiWorkshopContentState extends State<_MindMapAiWorkshopContent> {
  String _tab = 'ai'; // 'ai' | 'export' | 'import'
  final _focusCtrl = TextEditingController();
  final _importCtrl = TextEditingController();

  DeepSeekClient? _client;
  AiCancelToken? _cancelToken;
  bool _runningAi = false;
  String _aiResponse = '';
  String? _aiError;
  MindMapImportResult? _aiParsed;
  MindMapImportResult? _importParsed;
  String? _importError;
  String? _statusHint;

  @override
  void dispose() {
    _cancelToken?.cancel();
    _client?.close();
    _focusCtrl.dispose();
    _importCtrl.dispose();
    super.dispose();
  }

  Future<void> _runAiReview() async {
    if (_runningAi) return;
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final quick = await widget.host.resolveQuickAiRequest();
    if (!mounted) return;
    if (!quick.target.ready) {
      final missingGemini =
          quick.target.missingKeyProvider == LlmProviderKind.cloudGemini;
      setState(() {
        _aiError = chinese
            ? (missingGemini
                  ? '尚未配置 Gemini API Key。请先前往「设置 → AI」填写，或点击上方「导出给外部 AI」。'
                  : '尚未配置 AI API Key。请先前往「设置 → AI」填写，或点击上方「导出给外部 AI」。')
            : (missingGemini
                  ? 'No Gemini API key configured yet. Configure it in Settings → AI or use "Export to AI".'
                  : 'No AI API key configured yet. Configure it in Settings → AI or use "Export to AI".');
      });
      return;
    }

    final resolvedModel = quick.target.model;
    final apiKey = quick.apiKey;
    final baseUrl = quick.baseUrl;
    final modelName = resolvedModel.effectiveApiModel.isNotEmpty
        ? resolvedModel.effectiveApiModel
        : widget.host.settings.aiModel;
    final prompt = buildExternalAiReviewPrompt(
      widget.document,
      customFocus: _focusCtrl.text,
      chinese: chinese,
    );

    _cancelToken?.cancel();
    _client?.close();
    final client = widget.host.llmRouter.createClientFor(
      resolvedModel.id,
      thinkingLevel: quick.target.thinkingLevel,
    );
    final token = AiCancelToken();

    setState(() {
      _client = client;
      _cancelToken = token;
      _runningAi = true;
      _aiResponse = '';
      _aiError = null;
      _aiParsed = null;
    });

    try {
      final buf = StringBuffer();
      await client.stream(
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: modelName,
        cancelToken: token,
        systemPrompt: chinese
            ? '你是精通 MarginNote 知识结构的学习导师。请保持回答精准、实用、可导回。'
            : 'You are an expert study architect for MarginNote-style mind maps.',
        messages: [AiMessage(role: 'user', content: prompt)],
        onDelta: (delta) {
          if (delta.content.isEmpty || !mounted) return;
          buf.write(delta.content);
          setState(() => _aiResponse = buf.toString());
        },
      );
      if (!mounted) return;
      final full = buf.toString();
      MindMapImportResult? parsed;
      if (full.trim().isNotEmpty) {
        parsed = parseMarkdownToMindMap(
          full,
          fallbackTitle: widget.document.title,
          baseDocument: widget.document,
        );
      }
      setState(() {
        _runningAi = false;
        _aiParsed = parsed;
      });
    } on AiRequestCancelled {
      if (!mounted) return;
      setState(() => _runningAi = false);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _runningAi = false;
        _aiError = publicAiFailure(error, apiKey: apiKey);
      });
    }
  }

  void _stopAiReview() {
    _cancelToken?.cancel();
    setState(() => _runningAi = false);
  }

  Future<void> _exportMarkdown() async {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    try {
      final md = exportMindMapForAiMarkdown(widget.document);
      final bytes = Uint8List.fromList(utf8.encode(md));
      final stem = sanitizeFileName(widget.document.title);
      final path = await FilePicker.platform.saveFile(
        fileName: '$stem-AI导图.md',
        type: FileType.custom,
        allowedExtensions: const ['md'],
        bytes: bytes,
      );
      if (path == null) return;
      if (!Platform.isAndroid) {
        await File(path).writeAsBytes(bytes, flush: true);
      }
      if (mounted) {
        setState(() {
          _statusHint = chinese ? '已导出 AI 友好 Markdown 文件' : 'Exported AI Markdown';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _statusHint = '$e');
    }
  }

  Future<void> _exportDocx() async {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    try {
      final bytes = exportMindMapToDocx(widget.document);
      final stem = sanitizeFileName(widget.document.title);
      final path = await FilePicker.platform.saveFile(
        fileName: '$stem-脑图大纲.docx',
        type: FileType.custom,
        allowedExtensions: const ['docx'],
        bytes: bytes,
      );
      if (path == null) return;
      if (!Platform.isAndroid) {
        await File(path).writeAsBytes(bytes, flush: true);
      }
      if (mounted) {
        setState(() {
          _statusHint = chinese ? '已导出 Word (.docx) 文件' : 'Exported Word (.docx)';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _statusHint = '$e');
    }
  }

  Future<void> _copyPrompt({required bool withInstruction}) async {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final text = withInstruction
        ? buildExternalAiReviewPrompt(
            widget.document,
            customFocus: _focusCtrl.text,
            chinese: chinese,
          )
        : exportMindMapForAiMarkdown(widget.document);
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      setState(() {
        _statusHint = withInstruction
            ? (chinese ? '已复制导图与 AI 评价提示词，可直接发给 DeepSeek/Claude' : 'Copied review prompt')
            : (chinese ? '已复制标准 Markdown 大纲' : 'Copied Markdown outline');
      });
    }
  }

  void _parseImportText(String text) {
    if (text.trim().isEmpty) {
      setState(() {
        _importParsed = null;
        _importError = null;
      });
      return;
    }
    try {
      final parsed = parseMarkdownToMindMap(
        text,
        fallbackTitle: widget.document.title,
        baseDocument: widget.document,
      );
      setState(() {
        _importParsed = parsed;
        _importError = null;
      });
    } catch (e) {
      setState(() {
        _importParsed = null;
        _importError = '$e';
      });
    }
  }

  Future<void> _pickImportFile() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['md', 'markdown', 'txt', 'docx', 'json'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty) return;
      final file = picked.files.single;
      final bytes =
          file.bytes ??
          (file.path == null ? null : await File(file.path!).readAsBytes());
      if (bytes == null) return;
      final parsed = parseFileToMindMap(
        fileName: file.name,
        bytes: Uint8List.fromList(bytes),
        fallbackTitle: widget.document.title,
        baseDocument: widget.document,
      );
      if (!mounted) return;
      setState(() {
        _importParsed = parsed;
        _importError = null;
        if (!file.name.toLowerCase().endsWith('.docx')) {
          _importCtrl.text = utf8.decode(bytes, allowMalformed: true);
        } else {
          _importCtrl.text = exportMindMapForAiMarkdown(
            widget.document.copyWith(
              title: parsed.title,
              root: parsed.root,
              crossLinks: parsed.crossLinks,
              summaries: parsed.summaries,
            ),
            includeNodeMeta: false,
          );
        }
      });
    } catch (e) {
      if (mounted) setState(() => _importError = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconBadge(Icons.auto_awesome_rounded, size: 34, color: scheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      chinese ? '脑图 · AI 双向工作台' : 'Mind Map AI Workshop',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      widget.document.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: paper.inkMuted),
                    ),
                  ],
                ),
              ),
              CloudGlassIconButton(
                icon: Icons.close_rounded,
                tooltip: uiLabel(context, AppText.close),
                onTap: widget.onClose,
              ),
            ],
          ),
          const SizedBox(height: 12),
          CloudGlassSegmentedBar<String>(
            selected: _tab,
            onChanged: (next) => setState(() => _tab = next),
            items: [
              SpringSegmentItem(
                value: 'ai',
                label: chinese ? 'AI 评价修订' : 'AI Review',
              ),
              SpringSegmentItem(
                value: 'export',
                label: chinese ? '导出给外部AI' : 'Export to AI',
              ),
              SpringSegmentItem(
                value: 'import',
                label: chinese ? '导回 / 合并' : 'Import / Merge',
              ),
            ],
          ),
          const SizedBox(height: 12),
          Flexible(
            child: SingleChildScrollView(
              child: switch (_tab) {
                'export' => _buildExportTab(context, chinese, paper, scheme),
                'import' => _buildImportTab(context, chinese, paper, scheme),
                _ => _buildAiTab(context, chinese, paper, scheme),
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAiTab(
    BuildContext context,
    bool chinese,
    PaperPalette paper,
    ColorScheme scheme,
  ) {
    final presets = chinese
        ? const ['查漏补缺与纠错', '提炼记忆口诀与考点', '精简重组层级']
        : const ['Find gaps & errors', 'Add exam takeaways', 'Reorganize hierarchy'];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final preset in presets)
              ActionChip(
                label: Text(preset, style: const TextStyle(fontSize: 12)),
                onPressed: _runningAi
                    ? null
                    : () {
                        _focusCtrl.text = preset;
                      },
              ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _focusCtrl,
          maxLines: 2,
          minLines: 1,
          decoration: InputDecoration(
            hintText: chinese
                ? '可选：告诉 AI 重点检查什么（例如：补充例子、指出薄弱环节）…'
                : 'Optional focus for AI critique & revision...',
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: _runningAi ? _stopAiReview : _runAiReview,
                icon: Icon(
                  _runningAi ? Icons.stop_rounded : Icons.auto_awesome_rounded,
                  size: 18,
                ),
                label: Text(
                  _runningAi
                      ? (chinese ? '停止生成' : 'Stop')
                      : (chinese ? '开始 AI 评价并生成修订稿' : 'Evaluate & Revise'),
                ),
              ),
            ),
          ],
        ),
        if (_aiError != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              _aiError!,
              style: TextStyle(
                fontSize: 12.8,
                color: Theme.of(context).colorScheme.onErrorContainer,
              ),
            ),
          ),
        ],
        if (_aiResponse.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: paper.subtleFill,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: paper.listDividerSoft),
            ),
            child: SelectableText(
              _aiResponse,
              style: TextStyle(
                fontSize: 13,
                height: 1.55,
                color: paper.ink,
              ),
            ),
          ),
        ],
        if (_aiParsed != null) ...[
          const SizedBox(height: 12),
          _buildParsedPreviewCard(_aiParsed!, chinese: chinese, paper: paper, scheme: scheme),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => widget.onApplyResult(
                    _aiParsed!,
                    MindMapWorkshopApplyMode.saveAsNew,
                  ),
                  child: Text(chinese ? '另存为新脑图' : 'Save as New'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  onPressed: () => widget.onApplyResult(
                    _aiParsed!,
                    MindMapWorkshopApplyMode.replaceCurrent,
                  ),
                  child: Text(chinese ? '应用到当前脑图' : 'Apply to Current'),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildExportTab(
    BuildContext context,
    bool chinese,
    PaperPalette paper,
    ColorScheme scheme,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          chinese
              ? '你可以将当前脑图导出给 DeepSeek、Claude 或其他外部 AI 评价修订；导回时会自动保留原节点的 PDF/笔记来源锚点。'
              : 'Export your mind map to external AIs (DeepSeek, Claude, etc.) and import revisions back with preserved source anchors.',
          style: TextStyle(fontSize: 13, height: 1.5, color: paper.inkMuted),
        ),
        const SizedBox(height: 12),
        _actionTile(
          icon: Icons.copy_all_rounded,
          color: scheme.primary,
          title: chinese ? '一键复制「脑图 + AI 评价提示词」' : 'Copy Mind Map + AI Prompt',
          subtitle: chinese
              ? '直接粘贴发给任意外部 AI，AI 会按可无损导回的格式输出修订稿'
              : 'Paste into any external AI for structured critique and revision',
          onTap: () => _copyPrompt(withInstruction: true),
          paper: paper,
        ),
        const SizedBox(height: 8),
        _actionTile(
          icon: Icons.description_outlined,
          color: paper.jade,
          title: chinese ? '导出为 Markdown (.md)' : 'Export as Markdown (.md)',
          subtitle: chinese
              ? '保留节点层级、背面批注、概要与跨分支连线结构'
              : 'Preserves tree hierarchy, card backside notes, summaries & links',
          onTap: _exportMarkdown,
          paper: paper,
        ),
        const SizedBox(height: 8),
        _actionTile(
          icon: Icons.article_outlined,
          color: const Color(0xFF0284C7),
          title: chinese ? '导出为 Word 文档 (.docx)' : 'Export as Word (.docx)',
          subtitle: chinese
              ? '适合传给 AI 阅读、在 Word 中批注修改，修改后可直接导回'
              : 'Standard Word headings & bullet list, directly re-importable',
          onTap: _exportDocx,
          paper: paper,
        ),
        const SizedBox(height: 8),
        _actionTile(
          icon: Icons.code_rounded,
          color: paper.amberGlow,
          title: chinese ? '仅复制纯 Markdown 大纲' : 'Copy Raw Markdown Outline',
          subtitle: chinese ? '不含提示词指令' : 'Without prompt instructions',
          onTap: () => _copyPrompt(withInstruction: false),
          paper: paper,
        ),
        if (_statusHint != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: paper.accentSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              _statusHint!,
              style: TextStyle(fontSize: 12.5, color: scheme.primary),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildImportTab(
    BuildContext context,
    bool chinese,
    PaperPalette paper,
    ColorScheme scheme,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton.icon(
          onPressed: _pickImportFile,
          icon: const Icon(Icons.upload_file_rounded, size: 18),
          label: Text(
            chinese
                ? '选择 Word (.docx) / Markdown (.md) / JSON 文件'
                : 'Pick Word (.docx) / Markdown (.md) / JSON',
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _importCtrl,
          maxLines: 7,
          minLines: 4,
          onChanged: _parseImportText,
          decoration: InputDecoration(
            hintText: chinese
                ? '或者直接把外部 AI 回复的整段内容 / Markdown 大纲粘贴到这里…'
                : 'Or paste external AI response / Markdown outline here...',
          ),
        ),
        if (_importError != null) ...[
          const SizedBox(height: 8),
          Text(
            _importError!,
            style: TextStyle(fontSize: 12.5, color: paper.cinnabar),
          ),
        ],
        if (_importParsed != null) ...[
          const SizedBox(height: 10),
          _buildParsedPreviewCard(
            _importParsed!,
            chinese: chinese,
            paper: paper,
            scheme: scheme,
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => widget.onApplyResult(
                    _importParsed!,
                    MindMapWorkshopApplyMode.saveAsNew,
                  ),
                  child: Text(chinese ? '另存为新脑图' : 'Save as New'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  onPressed: () => widget.onApplyResult(
                    _importParsed!,
                    MindMapWorkshopApplyMode.replaceCurrent,
                  ),
                  child: Text(chinese ? '更新当前脑图' : 'Update Current'),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildParsedPreviewCard(
    MindMapImportResult parsed, {
    required bool chinese,
    required PaperPalette paper,
    required ColorScheme scheme,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: paper.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.check_circle_rounded, size: 17, color: paper.jade),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  parsed.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: paper.ink,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            chinese
                ? '已识别 ${parsed.nodeCount} 个可编辑节点 · ${parsed.crossLinks.length} 条跨分支关联 · 保留 ${parsed.preservedAnchorCount} 个原来源锚点（应用后支持撤销）'
                : 'Parsed ${parsed.nodeCount} editable nodes · ${parsed.crossLinks.length} cross-links · ${parsed.preservedAnchorCount} source anchors kept',
            style: TextStyle(fontSize: 12.2, color: paper.inkMuted),
          ),
        ],
      ),
    );
  }

  Widget _actionTile({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    required PaperPalette paper,
  }) {
    return Material(
      color: paper.surfacePillWhiteTop.withValues(alpha: 0.85),
      shape: squircleShape(
        14,
        side: BorderSide(color: paper.specularTopColor.withValues(alpha: 0.65)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(
            children: [
              IconBadge(icon, size: 36, color: color),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13.8,
                        color: paper.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(fontSize: 12, color: paper.inkMuted),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: paper.inkSubtle),
            ],
          ),
        ),
      ),
    );
  }
}

class _CreateMindMapSourceContent extends StatefulWidget {
  const _CreateMindMapSourceContent({
    required this.host,
    required this.library,
    this.initialBookPath,
    this.initialTab = 'import',
    this.initialText = '',
    required this.onCreated,
    required this.onClose,
  });

  final AppHost host;
  final LibraryController library;
  final String? initialBookPath;
  final String initialTab;
  final String initialText;
  final ValueChanged<MindMapDocument> onCreated;
  final VoidCallback onClose;

  @override
  State<_CreateMindMapSourceContent> createState() =>
      _CreateMindMapSourceContentState();
}

class _CreateMindMapSourceContentState
    extends State<_CreateMindMapSourceContent> {
  late String _tab;
  final _titleCtrl = TextEditingController();
  final _textCtrl = TextEditingController();
  String _selectedBook = '';
  MindMapImportResult? _parsed;
  String? _error;
  bool _busy = false;
  bool _generating = false;
  DeepSeekClient? _client;
  AiCancelToken? _cancelToken;

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab;
    final books = widget.library.allBooks;
    if (widget.initialBookPath != null && widget.initialBookPath!.isNotEmpty) {
      _selectedBook = widget.initialBookPath!;
    } else if (books.isNotEmpty) {
      _selectedBook = books.first.name;
    }
    if (widget.initialText.trim().isNotEmpty) {
      _textCtrl.text = widget.initialText;
      _reparseText(widget.initialText);
    }
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    _client?.close();
    _titleCtrl.dispose();
    _textCtrl.dispose();
    super.dispose();
  }

  void _reparseText(String value) {
    if (value.trim().isEmpty) {
      setState(() {
        _parsed = null;
        _error = null;
      });
      return;
    }
    try {
      final parsed = parseMarkdownToMindMap(
        value,
        fallbackTitle: _titleCtrl.text.trim().isEmpty ? null : _titleCtrl.text,
      );
      setState(() {
        _parsed = parsed;
        _error = null;
        if (_titleCtrl.text.trim().isEmpty) {
          _titleCtrl.text = parsed.title;
        }
      });
    } catch (e) {
      setState(() {
        _parsed = null;
        _error = '$e';
      });
    }
  }

  Future<void> _pickFile() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['md', 'markdown', 'txt', 'docx', 'json'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty) return;
      final file = picked.files.single;
      final bytes =
          file.bytes ??
          (file.path == null ? null : await File(file.path!).readAsBytes());
      if (bytes == null) return;
      final parsed = parseFileToMindMap(
        fileName: file.name,
        bytes: Uint8List.fromList(bytes),
        fallbackTitle: _titleCtrl.text.trim().isEmpty ? null : _titleCtrl.text,
      );
      if (!mounted) return;
      setState(() {
        _parsed = parsed;
        _error = null;
        _titleCtrl.text = parsed.title;
        if (!file.name.toLowerCase().endsWith('.docx')) {
          _textCtrl.text = utf8.decode(bytes, allowMalformed: true);
        } else {
          _textCtrl.text = exportMindMapForAiMarkdown(
            MindMapDocument(
              id: newId(),
              bookPath: _selectedBook,
              title: parsed.title,
              root: parsed.root,
              crossLinks: parsed.crossLinks,
              summaries: parsed.summaries,
              createdAt: '',
              updatedAt: '',
            ),
            includeNodeMeta: false,
          );
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _generateFromMaterial() async {
    if (_generating) return;
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final material = _textCtrl.text.trim();
    if (material.isEmpty) {
      setState(() {
        _error = chinese ? '请先输入或粘贴材料文本' : 'Enter material text first.';
      });
      return;
    }

    String? apiKey;
    try {
      apiKey = await widget.host.secrets.read();
    } catch (_) {}
    if (!mounted) return;
    if (apiKey == null || apiKey.trim().isEmpty) {
      setState(() {
        _error = chinese
            ? '未检测到 API Key。你可以到设置中配置，或先让外部 AI 按大纲格式生成后直接切换「导入文件 / 粘贴大纲」生成可编辑脑图。'
            : 'No AI API key configured. Configure in Settings or paste an outline.';
      });
      return;
    }

    final profile = widget.host.settings.aiProfile('chat');
    final prompt = buildExternalAiGeneratePrompt(material, chinese: chinese);

    _cancelToken?.cancel();
    _client?.close();
    final client = DeepSeekClient();
    final token = AiCancelToken();

    setState(() {
      _client = client;
      _cancelToken = token;
      _generating = true;
      _error = null;
      _parsed = null;
    });

    try {
      final buf = StringBuffer();
      await client.stream(
        baseUrl: profile.baseUrl,
        apiKey: apiKey.trim(),
        model: profile.model,
        cancelToken: token,
        messages: [AiMessage(role: 'user', content: prompt)],
        onDelta: (delta) {
          if (delta.content.isEmpty || !mounted) return;
          buf.write(delta.content);
        },
      );
      if (!mounted) return;
      final parsed = parseMarkdownToMindMap(
        buf.toString(),
        fallbackTitle: _titleCtrl.text.trim().isEmpty ? null : _titleCtrl.text,
      );
      setState(() {
        _generating = false;
        _parsed = parsed;
        if (_titleCtrl.text.trim().isEmpty) _titleCtrl.text = parsed.title;
      });
    } on AiRequestCancelled {
      if (mounted) setState(() => _generating = false);
    } catch (e) {
      if (mounted) {
        setState(() {
          _generating = false;
          _error = publicAiFailure(e, apiKey: apiKey);
        });
      }
    }
  }

  Future<void> _createNow() async {
    final parsed = _parsed;
    if (parsed == null || _busy) return;
    setState(() => _busy = true);
    try {
      var book = _selectedBook;
      if (book.isEmpty) {
        final books = await widget.library.repo.notebooks();
        if (books.isEmpty) {
          final createdBook = await widget.library.repo.createNotebook('Notes');
          book = createdBook.name;
        } else {
          book = books.first.name;
        }
      }
      final title = _titleCtrl.text.trim().isEmpty
          ? parsed.title
          : _titleCtrl.text.trim();
      final root = parsed.root.title == parsed.title && title != parsed.title
          ? parsed.root.copyWith(title: title)
          : parsed.root;
      var created = await widget.library.createMindMap(
        title: title,
        bookPath: book,
        initialRoot: root,
        crossLinks: parsed.crossLinks,
        summaries: parsed.summaries,
      );
      if (parsed.layoutMode != null &&
          parsed.layoutMode != MindMapLayoutMode.right) {
        created = await widget.library.saveMindMap(
          created.copyWith(layoutMode: parsed.layoutMode),
        );
      }
      if (mounted) widget.onCreated(created);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final books = widget.library.allBooks;

    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconBadge(Icons.account_tree_rounded, size: 34, color: scheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  chinese ? '导入或 AI 生成可编辑脑图' : 'Import / AI Generate Mind Map',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              CloudGlassIconButton(
                icon: Icons.close_rounded,
                tooltip: uiLabel(context, AppText.close),
                onTap: widget.onClose,
              ),
            ],
          ),
          const SizedBox(height: 12),
          CloudGlassSegmentedBar<String>(
            selected: _tab,
            onChanged: (next) {
              setState(() {
                _tab = next;
                _error = null;
              });
              if (next == 'import') {
                _reparseText(_textCtrl.text);
              }
            },
            items: [
              SpringSegmentItem(
                value: 'import',
                label: chinese ? '文件 / 文本导入' : 'File / Paste',
              ),
              SpringSegmentItem(
                value: 'ai',
                label: chinese ? 'AI 一键整理材料' : 'AI From Material',
              ),
            ],
          ),
          const SizedBox(height: 12),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (books.isNotEmpty)
                    DropdownButtonFormField<String>(
                      initialValue: books.any((b) => b.name == _selectedBook)
                          ? _selectedBook
                          : books.first.name,
                      decoration: InputDecoration(
                        labelText: chinese ? '所属书本' : 'Book',
                      ),
                      items: [
                        for (final b in books)
                          DropdownMenuItem(
                            value: b.name,
                            child: Text(b.name.replaceAll('/', ' › ')),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _selectedBook = v);
                      },
                    ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _titleCtrl,
                    decoration: InputDecoration(
                      labelText: chinese ? '脑图标题（可选）' : 'Mind Map Title',
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (_tab == 'import') ...[
                    OutlinedButton.icon(
                      onPressed: _pickFile,
                      icon: const Icon(Icons.upload_file_rounded, size: 18),
                      label: Text(
                        chinese
                            ? '选择 Word (.docx) / Markdown (.md) 文件'
                            : 'Choose .docx / .md / .txt',
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  TextField(
                    controller: _textCtrl,
                    maxLines: 6,
                    minLines: 4,
                    onChanged: _tab == 'import' ? _reparseText : null,
                    decoration: InputDecoration(
                      hintText: _tab == 'import'
                          ? (chinese
                                ? '粘贴 AI 生成的 Markdown 大纲、层级文本，或点击上方导入 Word/Markdown 文件…'
                                : 'Paste AI Markdown outline or pick a .docx/.md file above...')
                          : (chinese
                                ? '粘贴一段课文、讲义或资料原文，由内置 AI 自动梳理成可编辑脑图…'
                                : 'Paste study material to generate an editable mind map...'),
                    ),
                  ),
                  if (_tab == 'ai') ...[
                    const SizedBox(height: 10),
                    FilledButton.tonalIcon(
                      onPressed: _generating
                          ? () {
                              _cancelToken?.cancel();
                              setState(() => _generating = false);
                            }
                          : _generateFromMaterial,
                      icon: Icon(
                        _generating
                            ? Icons.stop_rounded
                            : Icons.auto_awesome_rounded,
                        size: 18,
                      ),
                      label: Text(
                        _generating
                            ? (chinese ? '正在梳理材料…（点击停止）' : 'Generating...')
                            : (chinese ? '让 AI 梳理生成脑图结构' : 'Generate Mind Map Structure'),
                      ),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _error!,
                      style: TextStyle(fontSize: 12.5, color: paper.cinnabar),
                    ),
                  ],
                  if (_parsed != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: paper.accentSoft,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.check_circle_rounded,
                            size: 18,
                            color: paper.jade,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              chinese
                                  ? '就绪：共 ${_parsed!.nodeCount} 个节点，生成后可自由拖拽、批注、改色与连线'
                                  : 'Ready: ${_parsed!.nodeCount} editable nodes',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: paper.ink,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: (_parsed == null || _busy) ? null : _createNow,
            child: Text(
              _busy
                  ? (chinese ? '正在生成…' : 'Creating...')
                  : (chinese ? '生成并打开脑图' : 'Create & Open Mind Map'),
            ),
          ),
        ],
      ),
    );
  }
}
