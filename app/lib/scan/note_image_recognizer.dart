import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../ai/deepseek_client.dart';
import '../ai/gemini_client.dart';
import '../ai/local_llm/llm_model_registry.dart';
import '../ai/local_llm/llm_provider_router.dart';
import '../markdown/html_codec.dart';
import '../markdown/markdown_codec.dart';
import '../model/document.dart';
import 'ai_image.dart';
import 'local_ocr_engine.dart';
import 'ocr_layout_formatter.dart';
import 'scan_service.dart';

/// Structured output from recognizing a note image into editable Markdown text
/// and/or Markdown tables.
class NoteImageRecognitionResult {
  const NoteImageRecognitionResult({
    required this.markdown,
    required this.plainText,
    required this.engineLabel,
    this.notice = '',
    this.tableCount = 0,
    this.headingCount = 0,
    this.listItemCount = 0,
    this.usedAi = false,
  });

  final String markdown;
  final String plainText;
  final String engineLabel;
  final String notice;
  final int tableCount;
  final int headingCount;
  final int listItemCount;
  final bool usedAi;

  bool get isEmpty => markdown.trim().isEmpty && plainText.trim().isEmpty;

  bool get hasRichStructure =>
      tableCount > 0 ||
      headingCount > 0 ||
      listItemCount > 0 ||
      markdown.trim() != plainText.trim();
}

/// Checks whether a configured cloud endpoint + model is known to accept
/// multimodal image inputs for direct image-to-Markdown recognition.
bool supportsVisionRecognitionModel(String baseUrl, String model) {
  if (scanSupportsVision(baseUrl, model)) return true;
  final uri = Uri.tryParse(baseUrl.trim());
  if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
    return false;
  }
  final lower = model.trim().toLowerCase();
  if (lower.isEmpty) return false;
  return RegExp(
    r'(vision|-vl\b|_vl\b|vl-|gpt-4o|gpt-4\.1|gpt-5|gemini|claude-3|claude-sonnet-4|claude-opus-4|claude-haiku-4|glm-4v|glm-4\.5v|qvq|pixtral|llava|minicpm-v|internvl|kimi-vl|step-1v)',
  ).hasMatch(lower);
}

/// Cleans AI/OCR Markdown so it is directly editable inside PureNote's visual
/// editor without triggering protected-mode fallbacks (such as H4+ headings or
/// outer markdown code fences).
String sanitizeRecognizedMarkdown(String raw) {
  var text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
  if (text.isEmpty) return '';

  // Strip a single wrapping ```markdown ... ``` fence if an LLM emitted one.
  final fenceMatch = RegExp(
    r'^```(?:markdown|md)?\s*\n([\s\S]*?)\n```$',
    caseSensitive: false,
  ).firstMatch(text);
  if (fenceMatch != null) {
    text = fenceMatch.group(1)!.trim();
  }

  final outLines = <String>[];
  var inCodeBlock = false;
  for (final line in text.split('\n')) {
    if (line.trimLeft().startsWith('```')) {
      inCodeBlock = !inCodeBlock;
      outLines.add(line);
      continue;
    }
    if (inCodeBlock) {
      outLines.add(line);
      continue;
    }
    // PureNote's visual editor supports H1..H3; H4..H6 triggers protected mode.
    final deepHeading = RegExp(r'^#{4,6}(\s+.+)$').firstMatch(line);
    if (deepHeading != null) {
      outLines.add('###${deepHeading.group(1)}');
      continue;
    }
    outLines.add(line.trimRight());
  }

  return outLines
      .join('\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}

/// Converts recognized Markdown (tables, headings, lists, paragraphs) into
/// TipTap-compatible HTML ready for atomic insertion/replacement in the editor.
String recognizedMarkdownToEditorHtml(String markdown) {
  final cleaned = sanitizeRecognizedMarkdown(markdown);
  if (cleaned.isEmpty) return '';
  final parsed = parseMarkdown(cleaned);
  if (parsed.blocks.isEmpty) {
    return blocksToHtml([
      ParagraphBlock(inlines: [TextRun(cleaned)]),
    ]);
  }
  return blocksToHtml(parsed.blocks);
}

/// Counts structural blocks (tables, headings, list items) in a Markdown string
/// for user-facing summary badges.
({int tables, int headings, int listItems}) inspectRecognizedMarkdownStructure(
  String markdown,
) {
  final cleaned = sanitizeRecognizedMarkdown(markdown);
  if (cleaned.isEmpty) return (tables: 0, headings: 0, listItems: 0);
  final parsed = parseMarkdown(cleaned);
  var tables = 0;
  var headings = 0;
  var listItems = 0;
  for (final block in parsed.blocks) {
    if (block is TableBlock) {
      tables++;
    } else if (block is ParagraphBlock && block.level > 0) {
      headings++;
    } else if (block is ListItemBlock) {
      listItems++;
    }
  }
  return (tables: tables, headings: headings, listItems: listItems);
}

List<OcrEncodedRegion> _decodeAndPrepareNoteImageRegionsSync(
  Uint8List sourceBytes,
) {
  if (sourceBytes.isEmpty || sourceBytes.length > 50 * 1024 * 1024) {
    throw StateError('Choose a valid image under 50 MB');
  }
  final decoded = img.decodeImage(sourceBytes);
  if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
    throw StateError('Unable to read this image. Choose it again.');
  }
  if (decoded.width * decoded.height > 50000000) {
    throw StateError('Image is unreadable or too large.');
  }
  final oriented = img.bakeOrientation(decoded);
  final gray = enhanceOcrGrayscale(ensureGrayscaleOcrImage(oriented));
  return prepareOcrPngRegionsSync(
    gray,
    maxPngBytes: maxOcrPngBytes,
    maxTileDimension: maxOcrTileDimension,
    pageNumber: 1,
  );
}

List<OcrLineBox> _dedupeMappedLines(List<OcrLineBox> lines) {
  if (lines.length <= 1) return lines;
  String norm(String s) => s.replaceAll(RegExp(r'\s+'), '').toLowerCase();
  final kept = <OcrLineBox>[];
  for (final line in lines) {
    final n = norm(line.text);
    if (n.isEmpty) continue;
    final duplicate = kept.any((existing) {
      if (norm(existing.text) != n) return false;
      final cyA = (existing.top + existing.bottom) * 0.5;
      final cyB = (line.top + line.bottom) * 0.5;
      final h = math.max(
        0.008,
        math.max(existing.bottom - existing.top, line.bottom - line.top),
      );
      return (cyA - cyB).abs() <= h * 0.7 &&
          (existing.left - line.left).abs() <= 0.08;
    });
    if (!duplicate) kept.add(line);
  }
  return kept;
}

/// Recognizes note images into structured Markdown (tables, headings, lists,
/// and paragraphs) using local offline OCR by default, with optional Vision AI
/// direct extraction or Text AI OCR-cleanup enhancement.
class NoteImageRecognizer {
  NoteImageRecognizer({
    ScanService? scanService,
    this.llmRouter,
    this.visionClientFactory,
  }) : _scan = scanService ?? ScanService();

  final ScanService _scan;
  final LlmProviderRouter? llmRouter;
  final DeepSeekClient Function()? visionClientFactory;

  static const String _visionSystemPrompt =
      '你是高精度的学习笔记图片转写引擎。请严格忠实提取图片中的全部内容为干净的 Markdown：\n'
      '1. 如果图片包含表格（包括无竖线表格、三线表、对比表），必须完整还原为标准 Markdown 表格（| 列1 | 列2 |），保留表头与所有行列，不要遗漏单元格；\n'
      '2. 如果图片包含标题、段落、编号/项目符号列表或待办项，请保留清晰的 Markdown 层级（仅使用 #、##、### 三级以内标题）；\n'
      '3. 不要编造、扩写或总结图片中不存在的内容，忽略装饰性水印；\n'
      '4. 只输出最终 Markdown 正文，不要加任何开场白、解释说明或最外层 ```markdown 代码围栏。';

  static const String _polishSystemPrompt =
      '你是学习笔记 OCR 校对与排版助手。用户会提供本地离线 OCR 从一张图片中提取的初稿（包含结构化 Markdown 和原始文本）。\n'
      '请执行严格校对：\n'
      '1. 修正明显的 OCR 错别字、标点错误与装饰图标/Emoji 造成的乱码字符；\n'
      '2. 如果内容包含对比表格或行列结构，确保整理为规范对齐的标准 Markdown 表格；如果主要是纯文字/列表/标题，保留清晰段落与列表层级（标题不超过 ###）；\n'
      '3. 严禁删减关键信息，严禁编造或扩写原文没有的内容；\n'
      '4. 只输出整理后的 Markdown 正文，不要添加解释或外层 ```markdown 代码围栏。';

  /// Offline recognition using platform native OCR (Windows WinRT OCR / Android
  /// ML Kit) + PureNote's geometry-aware table and layout reconstruction.
  Future<NoteImageRecognitionResult> recognizeOffline(
    Uint8List imageBytes, {
    bool latin = false,
  }) async {
    final regions = await Isolate.run(
      () => _decodeAndPrepareNoteImageRegionsSync(imageBytes),
    );
    final allLines = <OcrLineBox>[];
    final fallbackChunks = <String>[];
    var engine = '';
    var notice = '';

    for (final region in regions) {
      final scanImage = await _scan.saveEdited(region.bytes);
      try {
        final ocr = await _scan.recognize(scanImage, latin: latin);
        if (engine.isEmpty && ocr.engine.isNotEmpty) {
          engine = ocr.engine;
        }
        if (notice.isEmpty && ocr.notice.isNotEmpty) {
          notice = ocr.notice;
        }
        final trimmed = ocr.text.trim();
        if (trimmed.isNotEmpty) {
          fallbackChunks.add(trimmed);
        }
        for (final ln in ocr.lines) {
          final l = (region.normLeft + ln.left * region.normWidth).clamp(0.0, 1.0);
          final t = (region.normTop + ln.top * region.normHeight).clamp(0.0, 1.0);
          final r = (region.normLeft + ln.right * region.normWidth).clamp(0.0, 1.0);
          final b = (region.normTop + ln.bottom * region.normHeight).clamp(0.0, 1.0);
          if (r <= l || b <= t || ln.text.trim().isEmpty) continue;
          final mappedWords = <OcrWordBox>[
            for (final wd in ln.words)
              if (wd.right > wd.left && wd.bottom > wd.top && wd.text.trim().isNotEmpty)
                OcrWordBox(
                  text: wd.text.trim(),
                  left: (region.normLeft + wd.left * region.normWidth).clamp(0.0, 1.0),
                  top: (region.normTop + wd.top * region.normHeight).clamp(0.0, 1.0),
                  right: (region.normLeft + wd.right * region.normWidth).clamp(0.0, 1.0),
                  bottom: (region.normTop + wd.bottom * region.normHeight).clamp(0.0, 1.0),
                ),
          ];
          allLines.add(
            OcrLineBox(
              text: ln.text,
              left: l,
              top: t,
              right: r,
              bottom: b,
              words: mappedWords,
            ),
          );
        }
      } finally {
        try {
          await _scan.release(scanImage);
        } catch (_) {
          // Best-effort cleanup of owned temp scan image.
        }
      }
    }

    if (allLines.isNotEmpty) {
      final deduped = _dedupeMappedLines(allLines);
      final formatted = analyzeOcrLayout(deduped);
      final cleanedMd = sanitizeRecognizedMarkdown(formatted.markdown);
      final plain = formatted.plainText.trim().isNotEmpty
          ? formatted.plainText.trim()
          : mergeOcrTileTexts(fallbackChunks);
      return NoteImageRecognitionResult(
        markdown: cleanedMd.isNotEmpty ? cleanedMd : plain,
        plainText: plain,
        engineLabel: engine.isNotEmpty ? engine : 'Local OCR',
        notice: notice,
        tableCount: formatted.tableCount,
        headingCount: formatted.headingCount,
        listItemCount: formatted.listItemCount,
        usedAi: false,
      );
    }

    final mergedPlain = mergeOcrTileTexts(fallbackChunks);
    final cleaned = sanitizeRecognizedMarkdown(mergedPlain);
    final structure = inspectRecognizedMarkdownStructure(cleaned);
    return NoteImageRecognitionResult(
      markdown: cleaned,
      plainText: mergedPlain,
      engineLabel: engine.isNotEmpty ? engine : 'Local OCR',
      notice: notice,
      tableCount: structure.tables,
      headingCount: structure.headings,
      listItemCount: structure.listItems,
      usedAi: false,
    );
  }

  /// Direct multimodal Vision AI recognition for highest accuracy on complex
  /// tables, icons/emojis, formulas, and handwritten notes.
  Future<NoteImageRecognitionResult> recognizeWithVisionAi({
    required Uint8List imageBytes,
    required String baseUrl,
    required String apiKey,
    required String model,
    String? providerModelId,
    AiThinkingLevel? thinkingLevel,
    AiCancelToken? cancelToken,
    void Function(String partial)? onProgress,
  }) async {
    final prepared = await prepareAiImage(imageBytes);
    final isGemini =
        LlmModelRegistry.isGeminiId(providerModelId) ||
        LlmModelRegistry.isGeminiId(model);
    final effectiveModel =
        LlmModelRegistry.byId(providerModelId)?.apiModelId.isNotEmpty == true
        ? LlmModelRegistry.byId(providerModelId)!.apiModelId
        : model;
    final effectiveBase = isGemini && baseUrl.trim().isEmpty
        ? geminiOfficialBaseUrl
        : baseUrl;
    final client = visionClientFactory?.call() ??
        (isGemini
            ? GeminiClient(thinkingLevel: thinkingLevel)
            : DeepSeekClient(thinkingLevel: thinkingLevel));
    final buffer = StringBuffer();
    try {
      await client.stream(
        baseUrl: effectiveBase,
        apiKey: apiKey,
        model: effectiveModel,
        systemPrompt: _visionSystemPrompt,
        cancelToken: cancelToken,
        messages: [
          AiMessage(
            role: 'user',
            content:
                '请将这张图片完整识别为可编辑的 Markdown 笔记。如果有表格就用标准 Markdown 表格还原，如果是文字就保留原有标题、列表与段落结构。',
            imageDataUrl: prepared.dataUrl,
          ),
        ],
        onDelta: (delta) {
          if (delta.content.isNotEmpty) {
            buffer.write(delta.content);
            onProgress?.call(buffer.toString());
          }
        },
      );
    } finally {
      client.close();
    }
    final cleaned = sanitizeRecognizedMarkdown(buffer.toString());
    final structure = inspectRecognizedMarkdownStructure(cleaned);
    return NoteImageRecognitionResult(
      markdown: cleaned,
      plainText: cleaned,
      engineLabel: 'AI Vision · $effectiveModel',
      tableCount: structure.tables,
      headingCount: structure.headings,
      listItemCount: structure.listItems,
      usedAi: true,
    );
  }

  /// Uses the user's configured cloud or local LLM to proofread OCR typos and
  /// refine table alignment without fabricating content.
  Future<NoteImageRecognitionResult> polishOcrWithAi({
    required String ocrMarkdown,
    required String plainText,
    required String providerModelId,
    required String cloudBaseUrl,
    required String cloudApiKey,
    required String cloudModelName,
    String geminiBaseUrl = geminiOfficialBaseUrl,
    String? geminiApiKey,
    AiThinkingLevel? thinkingLevel,
    AiCancelToken? cancelToken,
    void Function(String partial)? onProgress,
  }) async {
    final router = llmRouter ?? LlmProviderRouter();
    final buffer = StringBuffer();
    final prompt = StringBuffer()
      ..writeln('以下是离线 OCR 识别出的结构化 Markdown 初稿：')
      ..writeln(ocrMarkdown.trim())
      ..writeln()
      ..writeln('请仅修正明显的 OCR 识别错别字与乱码并确保表格/排版规范，直接返回最终 Markdown。');
    await router.streamChat(
      providerModelId: providerModelId,
      cloudBaseUrl: cloudBaseUrl,
      cloudApiKey: cloudApiKey,
      cloudModelName: cloudModelName,
      geminiBaseUrl: geminiBaseUrl,
      geminiApiKey: geminiApiKey,
      thinkingLevel: thinkingLevel,
      systemPrompt: _polishSystemPrompt,
      cancelToken: cancelToken,
      messages: [AiMessage(role: 'user', content: prompt.toString())],
      onDelta: (delta) {
        if (delta.content.isNotEmpty) {
          buffer.write(delta.content);
          onProgress?.call(buffer.toString());
        }
      },
    );
    final cleaned = sanitizeRecognizedMarkdown(buffer.toString());
    final finalMd = cleaned.isNotEmpty ? cleaned : sanitizeRecognizedMarkdown(ocrMarkdown);
    final structure = inspectRecognizedMarkdownStructure(finalMd);
    final labelModel =
        LlmModelRegistry.byId(providerModelId)?.displayName ?? cloudModelName;
    return NoteImageRecognitionResult(
      markdown: finalMd,
      plainText: plainText.trim().isNotEmpty ? plainText.trim() : finalMd,
      engineLabel: 'AI Polish · $labelModel',
      tableCount: structure.tables,
      headingCount: structure.headings,
      listItemCount: structure.listItems,
      usedAi: true,
    );
  }
}
