import 'dart:async';
import 'dart:collection';

import 'deepseek_client.dart';
import 'local_llm/llm_model_registry.dart';
import 'local_llm/llm_provider_router.dart';

/// Target language mode for selection translation.
enum TranslationTarget {
  /// Automatically translates English/foreign text into Simplified Chinese,
  /// and Chinese text into natural, idiomatic English.
  auto,
  zh,
  en,
}

/// Structured output parsed from the model's translation response.
///
/// [translation] is always the clean translated text suitable for copy and
/// in-place replacement; [contextNote] is an optional brief explanation of how
/// the surrounding context shapes the meaning (for example, why "organic" means
/// "有生命力的 / 自然浑成的" in context rather than its isolated dictionary sense).
class ParsedTranslationResult {
  const ParsedTranslationResult({
    required this.translation,
    this.contextNote = '',
  });

  final String translation;
  final String contextNote;

  bool get hasContextNote => contextNote.isNotEmpty;
}

final _cjkCharRe = RegExp(r'[\u4e00-\u9fff]');
final _latinCharRe = RegExp(r'[A-Za-z]');
final _wordJoinCharRe = RegExp(r"[A-Za-z0-9_']");
final _sentenceEndPunctRe = RegExp(r'[.!?。！？;；]');
final _edgePunctRe = RegExp(
  r'''^[\s,.:;!?，。！？；："'`“”‘’()（）\[\]【】<>《》—\-]+|[\s,.:;!?，。！？；："'`“”‘’()（）\[\]【】<>《》—\-]+$''',
);
final _contextNoteMarkerRe = RegExp(
  r'\n+[ \t]*(?:语境说明|语境|Context note|Context)\s*[:：]\s*',
  caseSensitive: false,
);
final _leadingTranslationLabelRe = RegExp(
  r'^(?:最终译文|译文|翻译|Translation)\s*[:：]\s*',
  caseSensitive: false,
);

const _streamingMarkerPrefixes = <String>[
  '语',
  '语境',
  '语境:',
  '语境：',
  '语境说',
  '语境说明',
  '语境说明:',
  '语境说明：',
  'c',
  'co',
  'con',
  'cont',
  'conte',
  'contex',
  'context',
  'context:',
  'context：',
  'context ',
  'context n',
  'context no',
  'context not',
  'context note',
  'context note:',
  'context note：',
];

/// Resolves [TranslationTarget.auto] into a concrete target (`zh` or `en`)
/// based on the character distribution of [source].
TranslationTarget resolveTranslationTarget(
  String source, {
  TranslationTarget requested = TranslationTarget.auto,
}) {
  if (requested != TranslationTarget.auto) return requested;
  final cjkCount = _cjkCharRe.allMatches(source).length;
  final latinCount = _latinCharRe.allMatches(source).length;
  // If text has clearly more Chinese characters than Latin letters (or only
  // Chinese), translate to English; otherwise translate to Simplified Chinese.
  if (cjkCount > 0 && cjkCount * 2 >= latinCount) {
    return TranslationTarget.en;
  }
  return TranslationTarget.zh;
}

/// Returns true when [source] is a single word or short phrase (as opposed to
/// a full sentence or multi-sentence passage).
bool isShortContextualSelection(String source) {
  final raw = source.trim();
  if (raw.isEmpty || raw.contains('\n')) return false;
  final core = raw.replaceAll(_edgePunctRe, '').trim();
  if (core.isEmpty) return false;
  if (_sentenceEndPunctRe.hasMatch(core)) return false;

  final cjkCount = _cjkCharRe.allMatches(core).length;
  final latinCount = _latinCharRe.allMatches(core).length;
  if (cjkCount > 0 && cjkCount >= latinCount) {
    final compact = core.replaceAll(RegExp(r'\s+'), '');
    return compact.length <= 8;
  }
  final words = core
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList();
  return words.length <= 4 && core.length <= 44;
}

String _normalizeMultiline(String raw) {
  return raw
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll(RegExp(r'[ \t\f\v]+'), ' ')
      .replaceAll(RegExp(r' *\n *'), '\n')
      .replaceAll(RegExp(r'\n{2,}'), '\n');
}

String _trimLeadingWindow(String raw, int maxLen) {
  final text = _normalizeMultiline(raw).trimLeft();
  if (text.length <= maxLen) return text;
  var cut = text.length - maxLen;
  if (cut > 0 &&
      _wordJoinCharRe.hasMatch(text[cut - 1]) &&
      _wordJoinCharRe.hasMatch(text[cut])) {
    while (cut < text.length && _wordJoinCharRe.hasMatch(text[cut])) {
      cut++;
    }
  }
  return text.substring(cut).trimLeft();
}

String _trimTrailingWindow(String raw, int maxLen) {
  final text = _normalizeMultiline(raw).trimRight();
  if (text.length <= maxLen) return text;
  var cut = maxLen;
  if (cut < text.length &&
      _wordJoinCharRe.hasMatch(text[cut - 1]) &&
      _wordJoinCharRe.hasMatch(text[cut])) {
    while (cut > 0 && _wordJoinCharRe.hasMatch(text[cut - 1])) {
      cut--;
    }
  }
  return text.substring(0, cut).trimRight();
}

({int start, int end})? _locateSelectionInContext(
  String context,
  String target,
) {
  if (target.isEmpty) return null;
  final isLatinToken =
      _latinCharRe.hasMatch(target) && !_cjkCharRe.hasMatch(target);
  if (isLatinToken) {
    final escaped = RegExp.escape(target);
    for (final caseSensitive in const [true, false]) {
      final re = RegExp(
        '(?<![A-Za-z0-9_])$escaped(?![A-Za-z0-9_])',
        caseSensitive: caseSensitive,
      );
      final match = re.firstMatch(context);
      if (match != null) {
        return (start: match.start, end: match.end);
      }
    }
  }
  final exact = context.indexOf(target);
  if (exact >= 0) {
    return (start: exact, end: exact + target.length);
  }
  final lowerIdx = context.toLowerCase().indexOf(target.toLowerCase());
  if (lowerIdx >= 0) {
    return (start: lowerIdx, end: lowerIdx + target.length);
  }
  return null;
}

/// Normalizes surrounding context so prompts stay compact, clean, and relevant,
/// while explicitly anchoring the selected span with `<<<...>>>`.
String? normalizeTranslationContext(String text, String? rawContext) {
  if (rawContext == null) return null;
  final cleanText = _normalizeMultiline(text).trim();
  final cleanCtx = _normalizeMultiline(rawContext).trim();
  if (cleanText.isEmpty || cleanCtx.isEmpty) return null;

  const windowEachSide = 260;

  // Preserve explicit <<<...>>> anchor provided by the editor or PDF reader.
  final openIdx = cleanCtx.indexOf('<<<');
  final closeIdx = openIdx >= 0 ? cleanCtx.indexOf('>>>', openIdx + 3) : -1;
  if (openIdx >= 0 && closeIdx > openIdx) {
    final rawBefore = cleanCtx.substring(0, openIdx);
    final inside = cleanCtx.substring(openIdx + 3, closeIdx).trim();
    final rawAfter = cleanCtx.substring(closeIdx + 3);
    if (rawBefore.trim().isEmpty && rawAfter.trim().isEmpty) return null;
    final before = _trimLeadingWindow(rawBefore, windowEachSide);
    final after = _trimTrailingWindow(rawAfter, windowEachSide);
    final anchored = inside.isEmpty ? cleanText : inside;
    return '$before<<<$anchored>>>$after'.trim();
  }

  final plainCtx = cleanCtx.replaceAll(RegExp(r'\s+'), ' ').trim();
  final plainSel = cleanText.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (plainCtx == plainSel) return null;

  final located = _locateSelectionInContext(cleanCtx, cleanText);
  if (located != null) {
    final rawBefore = cleanCtx.substring(0, located.start);
    final rawAfter = cleanCtx.substring(located.end);
    if (rawBefore.trim().isEmpty && rawAfter.trim().isEmpty) return null;
    final before = _trimLeadingWindow(rawBefore, windowEachSide);
    final after = _trimTrailingWindow(rawAfter, windowEachSide);
    final matched = cleanCtx.substring(located.start, located.end).trim();
    return '$before<<<$matched>>>$after'.trim();
  }

  // Fallback when surrounding text comes from a slightly differently formatted
  // source (e.g. hyphenated PDF lines): still pass compact context.
  if (cleanCtx.length <= 540) return cleanCtx;
  return _trimTrailingWindow(cleanCtx, 540);
}

/// Builds a context-aware translation prompt for DeepSeek.
///
/// When surrounding context is available, the selected span is explicitly
/// anchored with `<<<...>>>` and the model is instructed to translate strictly
/// according to the passage's meaning (never falling back to an isolated
/// dictionary gloss for single words/phrases) while optionally providing a
/// single concise `语境：` / `Context:` line explaining contextual nuance.
({String systemPrompt, String userPrompt}) buildTranslationPrompts({
  required String text,
  String? context,
  TranslationTarget target = TranslationTarget.auto,
}) {
  final effectiveTarget = resolveTranslationTarget(text, requested: target);
  final cleanText = text.trim();
  final cleanContext = normalizeTranslationContext(cleanText, context);
  final shortPhrase = isShortContextualSelection(cleanText);

  if (effectiveTarget == TranslationTarget.en) {
    if (cleanContext == null) {
      return (
        systemPrompt:
            'You are a professional translator. Translate the user-selected text into natural, idiomatic English. '
            'Stay faithful to the original meaning without adding unsupported qualifiers or omitting key actions. '
            'Output ONLY the final translation. Do not add explanations, notes, labels, quotes, or extra commentary.',
        userPrompt: cleanText,
      );
    }

    final systemPrompt = shortPhrase
        ? 'You are a bilingual reading and translation specialist. Translate ONLY the word or short phrase marked inside <<<...>>> into natural, idiomatic English that fits the exact surrounding context.\n'
              'Strict rules:\n'
              '1. Determine the meaning strictly from the surrounding context, tone, and metaphor—never give a generic isolated dictionary gloss that clashes with the sentence.\n'
              '2. Never translate the surrounding context itself.\n'
              '3. Line 1: output ONLY the exact contextual English translation of the marked span (concise, no quotes, no numbering, no extra commentary).\n'
              '4. Line 2: start with "Context: " followed by one concise sentence (under 24 words) explaining how this meaning fits the context (and how it relates to the literal meaning if extended).'
        : 'You are a bilingual reading and translation specialist. Translate ONLY the span marked inside <<<...>>> into natural, idiomatic English using the surrounding context for reference.\n'
              'Strict rules:\n'
              '1. Use the surrounding context to resolve pronouns, tone, and continuation across clauses, but NEVER translate the unmarked surrounding text.\n'
              '2. Stay faithful to key verbs and imagery—avoid over-paraphrasing or inventing qualifiers that are not in the source.\n'
              '3. Line 1: output ONLY the final English translation (no intro, no quotes, no <<< or >>>).\n'
              '4. Only if a key word has a non-literal contextual sense or the selection is a partial clause that relies on context, add a second line starting with "Context: " with one short sentence (under 28 words); otherwise output Line 1 only.';

    final userPrompt = shortPhrase
        ? 'Surrounding context (translate ONLY the text inside <<<...>>>; use the rest strictly for context):\n$cleanContext\n\nSelected word/phrase:\n$cleanText'
        : 'Surrounding context (translate ONLY the text inside <<<...>>>; use the rest strictly for context):\n$cleanContext\n\nSelected passage:\n$cleanText';

    return (systemPrompt: systemPrompt, userPrompt: userPrompt);
  }

  // Target: Simplified Chinese
  if (cleanContext == null) {
    return (
      systemPrompt:
          '你是专业翻译专家。请将用户选中的文本精准翻译为自然、准确、流畅的简体中文，忠实原意、地道自然、去除翻译腔。'
          '切勿凭空添减原文没有的限定词或随意偷换关键动词的语义。'
          '严格只输出最终译文，不要任何开场白、注释、解释、引号包裹或多余内容。',
      userPrompt: cleanText,
    );
  }

  final systemPrompt = shortPhrase
      ? '你是精通双语与语境精读的专业翻译专家。你的任务是把上下文中用 <<<...>>> 标出的【选中词/短语】精准翻译为贴合当前语境的简体中文。\n'
            '必须严格遵守：\n'
            '1. 深度结合前后文语义、语气与隐喻来确定词义，严禁脱离上下文机械照搬词典默认第一释义（例如形容事物自然演进、宛如生命体时的 organic 应译为“有生命力的”或“自然浑成的”，而非农业化学义的“有机的”；形容代码以 PR 形式陆续提交时的 arrive 应译为“陆续到来”或“陆续合入”，而非生硬的“到达”）。\n'
            '2. 绝对不要翻译上下文的其他部分。\n'
            '3. 第一行：只输出 <<<...>>> 该词/短语在当前语境下最贴切的中文译文（简洁精准，不要引号、不要序号、不要罗列多个无关词典释义）。\n'
            '4. 第二行：固定以“语境：”开头，用不超过36字的一句话点明它在此句中的具体含义，并顺带说明它与常见本义的联系，帮助读者看懂。'
      : '你是精通双语与语境精读的专业翻译专家。你的任务是结合前后文语境，把上下文中用 <<<...>>> 标出的【选中片段】精准翻译为自然、流畅、忠实原意的简体中文。\n'
            '必须严格遵守：\n'
            '1. 充分结合前后文理解指代对象、话题背景、语气以及未选中的后文承接，切勿脱离上下文孤立硬译，也切勿把上下文的其他部分一起翻译出来。\n'
            '2. 既要符合中文表达习惯、去除翻译腔，又要忠实原文核心动词与意象，切忌过度意译、偷换动作含义或凭空添加原文不存在的限定词（例如切勿无中生有添上“只有”或丢掉原动词的“到来/涌入”等含义）。\n'
            '3. 第一行：只输出最终中文译文（不要开场白、不要引号、不要包含 <<< 或 >>>）。\n'
            '4. 仅当片段中存在容易令读者困惑的关键词引申义、隐喻，或因只选中了半句而依赖前后文衔接的语义点时，另起一行固定以“语境：”开头，用不超过42字的一句话极简点明；若译文已直观明了，则只输出第一行译文，不要附加第二行。';

  final userPrompt = shortPhrase
      ? '上下文语境（<<<...>>> 标出的是唯一需要翻译的部分，其余仅用于判断语境，切勿翻译）：\n$cleanContext\n\n待翻译词/短语：\n$cleanText'
      : '上下文语境（<<<...>>> 标出的是唯一需要翻译的部分，其余仅用于判断语境，切勿翻译）：\n$cleanContext\n\n待翻译片段：\n$cleanText';

  return (systemPrompt: systemPrompt, userPrompt: userPrompt);
}

/// Strips accidental markdown code fences or stray anchor markers if a model adds them.
String cleanTranslationOutput(String raw) {
  var out = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
  if (out.startsWith('```') && out.endsWith('```')) {
    final lines = out.split('\n');
    if (lines.length >= 3) {
      out = lines.sublist(1, lines.length - 1).join('\n').trim();
    }
  }
  if (out.startsWith('<<<') && out.endsWith('>>>') && out.length > 6) {
    out = out.substring(3, out.length - 3).trim();
  }
  return out;
}

String _stripLeadingTranslationLabel(String text) {
  var out = text.trim();
  out = out.replaceFirst(_leadingTranslationLabelRe, '').trim();
  if (out.startsWith('<<<') && out.endsWith('>>>') && out.length > 6) {
    out = out.substring(3, out.length - 3).trim();
  }
  return out;
}

/// Splits a raw model response into the clean [ParsedTranslationResult.translation]
/// and optional [ParsedTranslationResult.contextNote].
///
/// When [streaming] is true, partial marker prefixes at the end of a new line
/// (such as `\n语` or `\nCon`) are withheld until completed so the UI never
/// flickers half-written labels in the main translation box.
ParsedTranslationResult parseTranslationResponse(
  String raw, {
  bool streaming = false,
}) {
  final cleaned = cleanTranslationOutput(raw);
  if (cleaned.isEmpty) {
    return const ParsedTranslationResult(translation: '');
  }

  final match = _contextNoteMarkerRe.firstMatch(cleaned);
  if (match != null) {
    final translation = _stripLeadingTranslationLabel(
      cleaned.substring(0, match.start),
    );
    final note = cleaned
        .substring(match.end)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return ParsedTranslationResult(
      translation: translation,
      contextNote: note,
    );
  }

  var body = cleaned;
  if (streaming) {
    final lastNl = body.lastIndexOf('\n');
    if (lastNl >= 0) {
      final tail = body.substring(lastNl + 1).trimLeft().toLowerCase();
      if (tail.isEmpty || _streamingMarkerPrefixes.contains(tail)) {
        body = body.substring(0, lastNl).trimRight();
      }
    }
  }

  return ParsedTranslationResult(
    translation: _stripLeadingTranslationLabel(body),
  );
}

/// DeepSeek selection translation service with lightweight session LRU cache.
class TranslationService {
  TranslationService({
    this.clientFactory,
    this.router,
  });

  static final TranslationService instance = TranslationService();

  static const int _maxCacheEntries = 120;
  static const String _promptVersion = 'v2';
  final DeepSeekClient Function()? clientFactory;
  final LlmProviderRouter? router;
  final LinkedHashMap<String, String> _cache = LinkedHashMap<String, String>();

  String _cacheKey({
    required String text,
    String? context,
    required TranslationTarget target,
    required String model,
    String? providerModelId,
    AiThinkingLevel? thinkingLevel,
  }) {
    final normCtx = normalizeTranslationContext(text, context) ?? '';
    final prov = (providerModelId ?? '').trim();
    final lvl = thinkingLevel?.wireValue ?? '';
    return '$_promptVersion|${target.name}|$prov|$model|$lvl|${text.trim()}|$normCtx';
  }

  String? lookupCache({
    required String text,
    String? context,
    required TranslationTarget target,
    required String model,
    String? providerModelId,
    AiThinkingLevel? thinkingLevel,
  }) {
    final key = _cacheKey(
      text: text,
      context: context,
      target: target,
      model: model,
      providerModelId: providerModelId,
      thinkingLevel: thinkingLevel,
    );
    final hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit;
    }
    return hit;
  }

  void _storeCache(String key, String value) {
    if (value.trim().isEmpty) return;
    _cache.remove(key);
    _cache[key] = value;
    while (_cache.length > _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  void clearCache() => _cache.clear();

  /// Streams a context-aware translation from the configured AI model
  /// (Gemini Helium/Neon/Carbon, DeepSeek, or local Qwen).
  /// Returns the final cleaned raw response (parse with [parseTranslationResponse]).
  Future<String> translateStream({
    required String text,
    String? context,
    TranslationTarget target = TranslationTarget.auto,
    required String baseUrl,
    required String apiKey,
    required String model,
    String? providerModelId,
    AiThinkingLevel? thinkingLevel,
    LlmProviderRouter? llmRouter,
    required void Function(String partialText) onProgress,
    AiCancelToken? cancelToken,
    bool bypassCache = false,
  }) async {
    final cleanText = text.trim();
    if (cleanText.isEmpty) return '';

    final effectiveTarget = resolveTranslationTarget(
      cleanText,
      requested: target,
    );
    final effectiveProviderId = (providerModelId ?? '').trim();
    final isLocal =
        effectiveProviderId.isNotEmpty &&
        LlmModelRegistry.isLocalId(effectiveProviderId);
    final isGemini =
        effectiveProviderId.isNotEmpty &&
        LlmModelRegistry.isGeminiId(effectiveProviderId);
    final effectiveLevel = effectiveProviderId.isNotEmpty
        ? LlmModelRegistry.clampThinkingLevel(
            effectiveProviderId,
            thinkingLevel,
          )
        : thinkingLevel;
    final key = _cacheKey(
      text: cleanText,
      context: context,
      target: effectiveTarget,
      model: model,
      providerModelId: effectiveProviderId,
      thinkingLevel: effectiveLevel,
    );

    if (!bypassCache) {
      final cached = _cache.remove(key);
      if (cached != null) {
        _cache[key] = cached;
        onProgress(cached);
        return cached;
      }
    }

    if (!isLocal && apiKey.trim().isEmpty) {
      throw StateError(
        isGemini ? 'MISSING_GEMINI_API_KEY' : 'MISSING_DEEPSEEK_API_KEY',
      );
    }

    final prompts = buildTranslationPrompts(
      text: cleanText,
      context: context,
      target: effectiveTarget,
    );
    final activeRouter = llmRouter ?? router;
    final buffer = StringBuffer();
    if (clientFactory != null) {
      final client = clientFactory!();
      try {
        await client.stream(
          baseUrl: baseUrl,
          apiKey: apiKey,
          model: model,
          systemPrompt: prompts.systemPrompt,
          messages: [AiMessage(role: 'user', content: prompts.userPrompt)],
          cancelToken: cancelToken,
          onDelta: (delta) {
            if (cancelToken?.isCancelled == true) return;
            if (delta.content.isNotEmpty) {
              buffer.write(delta.content);
              onProgress(cleanTranslationOutput(buffer.toString()));
            }
          },
        );
      } finally {
        client.close();
      }
    } else if (effectiveProviderId.isNotEmpty) {
      final targetRouter = activeRouter ?? LlmProviderRouter();
      await targetRouter.streamChat(
        providerModelId: effectiveProviderId,
        cloudBaseUrl: baseUrl,
        cloudApiKey: apiKey,
        cloudModelName: model,
        geminiBaseUrl: baseUrl.trim().isEmpty ? geminiOfficialBaseUrl : baseUrl,
        geminiApiKey: apiKey,
        thinkingLevel: effectiveLevel,
        systemPrompt: prompts.systemPrompt,
        messages: [AiMessage(role: 'user', content: prompts.userPrompt)],
        cancelToken: cancelToken,
        onDelta: (delta) {
          if (cancelToken?.isCancelled == true) return;
          if (delta.content.isNotEmpty) {
            buffer.write(delta.content);
            onProgress(cleanTranslationOutput(buffer.toString()));
          }
        },
      );
    } else {
      final client = DeepSeekClient(thinkingLevel: effectiveLevel);
      try {
        await client.stream(
          baseUrl: baseUrl,
          apiKey: apiKey,
          model: model,
          systemPrompt: prompts.systemPrompt,
          messages: [AiMessage(role: 'user', content: prompts.userPrompt)],
          cancelToken: cancelToken,
          onDelta: (delta) {
            if (cancelToken?.isCancelled == true) return;
            if (delta.content.isNotEmpty) {
              buffer.write(delta.content);
              onProgress(cleanTranslationOutput(buffer.toString()));
            }
          },
        );
      } finally {
        client.close();
      }
    }
    final finalResult = cleanTranslationOutput(buffer.toString());
    if (finalResult.isNotEmpty && cancelToken?.isCancelled != true) {
      _storeCache(key, finalResult);
    }
    return finalResult;
  }
}
