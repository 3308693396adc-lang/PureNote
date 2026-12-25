import 'dart:convert';

import '../local_llm/llm_model_registry.dart';
import '../sse.dart';
import 'agent_models.dart';

/// Parsed output for one line of CLI JSON / JSONL stdout.
class CliParsedLineResult {
  const CliParsedLineResult({
    this.deltas = const [],
    this.errorMessage,
  });

  static const CliParsedLineResult empty = CliParsedLineResult();

  final List<ChatDelta> deltas;
  final String? errorMessage;
}

abstract class CliStreamLineParser {
  CliParsedLineResult parseLine(String rawLine);
  CliParsedLineResult finish();
}

/// Codex (`codex exec --json`) JSONL stream parser.
class CodexJsonlParser implements CliStreamLineParser {
  final Map<String, String> _emittedByItemId = {};
  final Set<String> _completedItemIds = {};
  bool _emittedAnyContent = false;
  bool _emittedDone = false;

  @override
  CliParsedLineResult parseLine(String rawLine) {
    final line = rawLine.trim();
    if (line.isEmpty || !line.startsWith('{')) return CliParsedLineResult.empty;

    final Map<String, dynamic> obj;
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map) return CliParsedLineResult.empty;
      obj = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return CliParsedLineResult.empty;
    }

    final type = '${obj['type'] ?? ''}'.trim();
    final deltas = <ChatDelta>[];

    if (type == 'error' || type == 'turn.failed') {
      final errObj = obj['error'];
      final msg = errObj is Map
          ? '${errObj['message'] ?? obj['message'] ?? 'Codex 执行失败'}'
          : '${obj['message'] ?? errObj ?? 'Codex 执行失败'}';
      return CliParsedLineResult(errorMessage: msg.trim());
    }

    if (type == 'item.delta' || type == 'response.output_text.delta') {
      final itemId = '${obj['item_id'] ?? obj['id'] ?? '_default'}';
      final deltaText = '${obj['delta'] ?? obj['text'] ?? ''}';
      final kind = '${obj['item_type'] ?? ''}'.toLowerCase();
      if (deltaText.isNotEmpty) {
        if (kind.contains('reason')) {
          deltas.add(ChatDelta(reasoning: deltaText));
        } else {
          _emittedByItemId[itemId] =
              '${_emittedByItemId[itemId] ?? ''}$deltaText';
          _emittedAnyContent = true;
          deltas.add(ChatDelta(content: deltaText));
        }
      }
      return CliParsedLineResult(deltas: deltas);
    }

    if (type == 'item.updated' ||
        type == 'item.completed' ||
        type == 'item.started') {
      final itemRaw = obj['item'];
      if (itemRaw is Map) {
        final item = Map<String, dynamic>.from(itemRaw);
        final itemId = '${item['id'] ?? '_item'}';
        final itemType = '${item['type'] ?? ''}'.toLowerCase();

        if (itemType == 'reasoning') {
          final text = _extractCodexItemText(item);
          if (text.isNotEmpty) {
            final prev = _emittedByItemId['r:$itemId'] ?? '';
            final diff = _computeDelta(prev, text);
            if (diff.isNotEmpty) {
              _emittedByItemId['r:$itemId'] = text;
              deltas.add(ChatDelta(reasoning: diff));
            }
          }
        } else if (itemType == 'agent_message' || itemType == 'message') {
          final text = _extractCodexItemText(item);
          if (text.isNotEmpty && !_completedItemIds.contains(itemId)) {
            final prev = _emittedByItemId[itemId] ?? '';
            final diff = _computeDelta(prev, text);
            if (diff.isNotEmpty) {
              _emittedByItemId[itemId] = prev.length + diff.length >= text.length
                  ? text
                  : '$prev$diff';
              _emittedAnyContent = true;
              deltas.add(ChatDelta(content: diff));
            }
          }
          if (type == 'item.completed') {
            _completedItemIds.add(itemId);
          }
        }
      }
      return CliParsedLineResult(deltas: deltas);
    }

    if (type == 'turn.completed') {
      final usageMap = obj['usage'];
      Map<String, dynamic>? usage;
      if (usageMap is Map) {
        final prompt = (usageMap['input_tokens'] as num?)?.toInt() ?? 0;
        final comp = (usageMap['output_tokens'] as num?)?.toInt() ?? 0;
        final cached =
            (usageMap['cached_input_tokens'] as num?)?.toInt() ??
            (usageMap['cache_read_tokens'] as num?)?.toInt() ??
            0;
        usage = {
          'input': prompt,
          'output': comp,
          'total': prompt + comp,
          'cached': cached,
          'contextTokens': prompt,
        };
      }
      _emittedDone = true;
      deltas.add(ChatDelta(done: true, finishReason: 'stop', usage: usage));
      return CliParsedLineResult(deltas: deltas);
    }

    return CliParsedLineResult.empty;
  }

  @override
  CliParsedLineResult finish() {
    if (_emittedDone || !_emittedAnyContent) return CliParsedLineResult.empty;
    _emittedDone = true;
    return const CliParsedLineResult(
      deltas: [ChatDelta(done: true, finishReason: 'stop')],
    );
  }

  static String _extractCodexItemText(Map<String, dynamic> item) {
    final direct = item['text'];
    if (direct is String && direct.isNotEmpty) return direct;
    final content = item['content'];
    if (content is String && content.isNotEmpty) return content;
    if (content is List) {
      final buf = StringBuffer();
      for (final block in content) {
        if (block is Map) {
          final t = block['text'] ?? block['output_text'];
          if (t is String) buf.write(t);
        } else if (block is String) {
          buf.write(block);
        }
      }
      return buf.toString();
    }
    return '';
  }

  static String _computeDelta(String previous, String latest) {
    if (latest.isEmpty) return '';
    if (previous.isEmpty) return latest;
    if (latest.startsWith(previous)) {
      return latest.substring(previous.length);
    }
    return latest == previous ? '' : '';
  }
}

/// AGY (`agy --output-format stream-json`) NDJSON stream parser.
class AgyStreamJsonParser implements CliStreamLineParser {
  bool _emittedAnyContent = false;
  bool _emittedDone = false;
  String? _conversationId;
  int _lastTurnContextTokens = 0;
  int _lastTurnCachedTokens = 0;

  /// Latest AGY conversation ID captured from `init` / `step_update` / `result`,
  /// enabling `--resume <conversationId>` prompt-cache hits on subsequent turns.
  String? get conversationId => _conversationId;

  static void _extractUsageFields(
    Map<dynamic, dynamic> u,
    void Function(int input, int output, int total, int cached) onParsed,
  ) {
    final prompt = (u['input_tokens'] as num?)?.toInt() ?? 0;
    final comp = (u['output_tokens'] as num?)?.toInt() ?? 0;
    final cached =
        (u['cache_read_tokens'] as num?)?.toInt() ??
        (u['cached_input_tokens'] as num?)?.toInt() ??
        (u['cache_read_input_tokens'] as num?)?.toInt() ??
        0;
    final total = (u['total_tokens'] as num?)?.toInt() ?? (prompt + comp);
    onParsed(prompt, comp, total, cached);
  }

  @override
  CliParsedLineResult parseLine(String rawLine) {
    final line = rawLine.trim();
    if (line.isEmpty || !line.startsWith('{')) return CliParsedLineResult.empty;

    final Map<String, dynamic> obj;
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map) return CliParsedLineResult.empty;
      obj = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return CliParsedLineResult.empty;
    }

    final topConvId = '${obj['conversation_id'] ?? ''}'.trim();
    if (topConvId.isNotEmpty) {
      _conversationId = topConvId;
    }

    final event = '${obj['event'] ?? ''}'.trim();
    if (event == 'step_update' && obj['step_update'] is Map) {
      final su = Map<String, dynamic>.from(obj['step_update'] as Map);
      final suConvId = '${su['conversation_id'] ?? ''}'.trim();
      if (suConvId.isNotEmpty) _conversationId = suConvId;

      if (su['usage'] is Map) {
        _extractUsageFields(su['usage'] as Map, (inp, out, tot, cached) {
          // On resumed turns, AGY reports uncached `input_tokens` + `cache_read_tokens`
          // for the active step; total active context equals their sum.
          final stepCtx = inp + cached;
          if (stepCtx > 0) _lastTurnContextTokens = stepCtx;
          if (cached > 0) _lastTurnCachedTokens = cached;
        });
      }

      final stepType = '${su['step_type'] ?? ''}'.trim().toLowerCase();
      final textDelta = '${su['text_delta'] ?? ''}';
      final thoughtDelta = '${su['thought_delta'] ?? su['thinking_delta'] ?? ''}';

      if (stepType == 'agent_response') {
        final deltas = <ChatDelta>[];
        if (thoughtDelta.isNotEmpty) {
          deltas.add(ChatDelta(reasoning: thoughtDelta));
        }
        if (textDelta.isNotEmpty) {
          _emittedAnyContent = true;
          deltas.add(ChatDelta(content: textDelta));
        }
        return CliParsedLineResult(deltas: deltas);
      }

      if (stepType.contains('thought') ||
          stepType.contains('think') ||
          stepType.contains('reason')) {
        final t = thoughtDelta.isNotEmpty ? thoughtDelta : textDelta;
        if (t.isNotEmpty) {
          return CliParsedLineResult(deltas: [ChatDelta(reasoning: t)]);
        }
      }
      return CliParsedLineResult.empty;
    }

    if (event == 'result' && obj['result'] is Map) {
      final res = Map<String, dynamic>.from(obj['result'] as Map);
      final resConvId = '${res['conversation_id'] ?? ''}'.trim();
      if (resConvId.isNotEmpty) _conversationId = resConvId;
      final status = '${res['status'] ?? ''}'.trim().toUpperCase();
      if (status == 'ERROR' || status == 'FAILED') {
        final err = '${res['error'] ?? 'AGY 执行失败'}'.trim();
        return CliParsedLineResult(
          errorMessage: err.isEmpty ? 'AGY 执行失败' : err,
        );
      }
      final deltas = <ChatDelta>[];
      final responseText = '${res['response'] ?? ''}';
      if (!_emittedAnyContent && responseText.isNotEmpty) {
        _emittedAnyContent = true;
        deltas.add(ChatDelta(content: responseText));
      }
      Map<String, dynamic>? usage;
      if (res['usage'] is Map) {
        _extractUsageFields(res['usage'] as Map, (inp, out, tot, cached) {
          final effectiveContext = _lastTurnContextTokens > 0
              ? _lastTurnContextTokens
              : (inp >= cached ? inp : inp + cached);
          final rawCached =
              _lastTurnCachedTokens > 0 ? _lastTurnCachedTokens : cached;
          final effectiveCached = effectiveContext > 0
              ? rawCached.clamp(0, effectiveContext)
              : rawCached;
          usage = {
            'input': effectiveContext > 0 ? effectiveContext : inp,
            'output': out,
            'total': (effectiveContext > 0 ? effectiveContext : inp) + out,
            'cached': effectiveCached,
            'contextTokens': effectiveContext > 0 ? effectiveContext : inp,
          };
        });
      }
      _emittedDone = true;
      deltas.add(ChatDelta(done: true, finishReason: 'stop', usage: usage));
      return CliParsedLineResult(deltas: deltas);
    }

    return CliParsedLineResult.empty;
  }

  @override
  CliParsedLineResult finish() {
    if (_emittedDone || !_emittedAnyContent) return CliParsedLineResult.empty;
    _emittedDone = true;
    return const CliParsedLineResult(
      deltas: [ChatDelta(done: true, finishReason: 'stop')],
    );
  }
}

/// Discovers model families and quotas from `agy models`, `agy usage`, and Codex `models_cache.json`.
abstract final class CliModelDiscoveryParser {
  static final RegExp _ansiEscapeRe = RegExp(r'\x1B\[[0-9;]*[a-zA-Z]');

  static String stripAnsi(String input) =>
      input.replaceAll('\uFEFF', '').replaceAll(_ansiEscapeRe, '');

  /// Parses `agy models` output into clean model families with thinking-level variant maps.
  /// Crucially, Claude models hosted inside AGY (e.g. `claude-opus-5-5`, `claude-sonnet-5-5`)
  /// are tagged with [AiBrand.claude], while Gemini / Orchestrator models use [AiBrand.gemini].
  static List<AgentModelOption> parseAgyModelsOutput(String stdout) {
    final effortSuffixRe = RegExp(
      r'^(.*?)[-_](low|medium|high|xhigh|max|ultra)$',
      caseSensitive: false,
    );
    final labelSuffixRe = RegExp(
      r'\s*\((Low|Medium|High|XHigh|Max|Ultra)\)\s*$',
      caseSensitive: false,
    );
    final spaceColumnsRe = RegExp(
      r'^([a-zA-Z0-9][a-zA-Z0-9._\-:]+)(?:\t+|\s{2,}|\s+(?=[A-Z]))(.+)$',
    );

    final familyOrder = <String>[];
    final familyLabels = <String, String>{};
    final familyVariants = <String, Map<AiThinkingLevel, String>>{};
    final standalone = <AgentModelOption>[];
    final seenStandalone = <String>{};

    for (final rawLine in const LineSplitter().convert(stripAnsi(stdout))) {
      final line = rawLine.trim();
      if (line.isEmpty ||
          line.startsWith('Fetching') ||
          line.startsWith('Loading') ||
          line.toLowerCase().startsWith('error') ||
          line.toLowerCase().startsWith('not ')) {
        continue;
      }
      var rawId = '';
      var rawLabel = '';
      if (line.contains('\t')) {
        final parts = line.split('\t');
        if (parts.length >= 2) {
          rawId = parts[0].trim();
          rawLabel = parts.sublist(1).join(' ').trim();
        }
      } else {
        final colMatch = spaceColumnsRe.firstMatch(line);
        if (colMatch != null && colMatch.group(1)!.contains('-')) {
          rawId = colMatch.group(1)!.trim();
          rawLabel = colMatch.group(2)!.trim();
        }
      }
      if (rawId.isEmpty || rawLabel.isEmpty) continue;

      final suffixMatch = effortSuffixRe.firstMatch(rawId);
      if (suffixMatch != null) {
        final baseSlug = suffixMatch.group(1)!.trim();
        final level = AiThinkingLevel.parse(suffixMatch.group(2));
        if (baseSlug.isNotEmpty && level != null) {
          if (!familyVariants.containsKey(baseSlug)) {
            familyOrder.add(baseSlug);
            familyVariants[baseSlug] = <AiThinkingLevel, String>{};
            familyLabels[baseSlug] =
                rawLabel.replaceFirst(labelSuffixRe, '').trim();
          }
          familyVariants[baseSlug]![level] = rawId;
          continue;
        }
      }

      if (seenStandalone.add(rawId)) {
        final lower = '$rawId $rawLabel'.toLowerCase();
        standalone.add(
          AgentModelOption(
            slug: rawId,
            displayName: rawLabel,
            shortName: AgentModelOption.deriveShortName(rawLabel),
            brandOverride:
                lower.contains('claude') ? AiBrand.claude : AiBrand.gemini,
            supportedThinkingLevels: const [],
            supportsVision:
                lower.contains('gemini') || lower.contains('claude'),
          ),
        );
      }
    }

    final result = <AgentModelOption>[];
    for (final baseSlug in familyOrder) {
      final variants = familyVariants[baseSlug]!;
      final orderedLevels = [
        for (final level in AiThinkingLevel.values)
          if (variants.containsKey(level)) level,
      ];
      final display = familyLabels[baseSlug] ?? baseSlug;
      final defaultLevel = orderedLevels.contains(AiThinkingLevel.high)
          ? AiThinkingLevel.high
          : (orderedLevels.contains(AiThinkingLevel.medium)
                ? AiThinkingLevel.medium
                : (orderedLevels.isNotEmpty ? orderedLevels.first : null));
      final lower = '$baseSlug $display'.toLowerCase();
      result.add(
        AgentModelOption(
          slug: baseSlug,
          displayName: display,
          shortName: AgentModelOption.deriveShortName(display),
          brandOverride:
              lower.contains('claude') ? AiBrand.claude : AiBrand.gemini,
          supportedThinkingLevels: orderedLevels,
          defaultThinkingLevel: defaultLevel,
          effortVariantMap: variants,
          supportsVision: lower.contains('gemini') || lower.contains('claude'),
        ),
      );
    }
    result.addAll(standalone);
    return result;
  }

  /// Parses `agy usage` TSV lines:
  /// `Gemini Models\tWeekly Limit Remaining\t69%\t2026-12-27T15:14:06Z`
  static List<AgentQuotaWindow> parseAgyUsageOutput(String stdout) {
    final windows = <AgentQuotaWindow>[];
    for (final rawLine in const LineSplitter().convert(stripAnsi(stdout))) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final parts = line.split('\t');
      if (parts.length < 3) continue;
      final group = parts[0].trim();
      final label = parts[1].trim();
      final pctMatch = RegExp(r'(\d{1,3})\s*%').firstMatch(parts[2]);
      if (pctMatch == null) continue;
      final pct = int.tryParse(pctMatch.group(1)!)?.clamp(0, 100) ?? 0;
      final resetsAt =
          parts.length >= 4 ? DateTime.tryParse(parts[3].trim()) : null;
      windows.add(
        AgentQuotaWindow(
          group: group,
          label: label,
          remainingPercent: pct,
          resetsAt: resetsAt,
        ),
      );
    }
    return windows;
  }

  /// Extracts account email from `agy login --status` output such as:
  /// `Signed in as user@gmail.com (Google OAuth).`
  static String parseAgyLoginEmail(String output) {
    final clean = stripAnsi(output);
    final match = RegExp(
      r'([A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,})',
    ).firstMatch(clean);
    return match?.group(1)?.trim() ?? '';
  }

  /// Parses Codex `<CODEX_HOME>/models_cache.json`.
  static List<AgentModelOption> parseCodexModelsCache(String jsonText) {
    try {
      final decoded = jsonDecode(jsonText);
      if (decoded is! Map || decoded['models'] is! List) return const [];
      final models = <AgentModelOption>[];
      final seen = <String>{};
      for (final raw in decoded['models'] as List) {
        if (raw is! Map) continue;
        final slug = '${raw['slug'] ?? ''}'.trim();
        if (slug.isEmpty || !seen.add(slug)) continue;
        if (slug.toLowerCase().contains('auto-review')) continue;
        final display = '${raw['display_name'] ?? slug}'.trim();
        final levels = <AiThinkingLevel>[];
        if (raw['supported_reasoning_levels'] is List) {
          for (final item in raw['supported_reasoning_levels'] as List) {
            final code = item is Map ? '${item['effort'] ?? ''}' : '$item';
            final parsed = AiThinkingLevel.parse(code);
            if (parsed != null && !levels.contains(parsed)) {
              levels.add(parsed);
            }
          }
        }
        final defaultLevel = AiThinkingLevel.parse(
          '${raw['default_reasoning_level'] ?? ''}',
        );
        models.add(
          AgentModelOption(
            slug: slug,
            displayName: display,
            shortName: display,
            brandOverride: AiBrand.openai,
            supportedThinkingLevels: levels.isEmpty
                ? const [
                    AiThinkingLevel.low,
                    AiThinkingLevel.medium,
                    AiThinkingLevel.high,
                    AiThinkingLevel.xhigh,
                    AiThinkingLevel.max,
                  ]
                : levels,
            defaultThinkingLevel: defaultLevel ?? AiThinkingLevel.medium,
            supportsVision: true,
          ),
        );
      }
      return models;
    } catch (_) {
      return const [];
    }
  }

  static const List<AgentModelOption> fallbackCodexModels = [
    AgentModelOption(
      slug: 'gpt-6.3-astra',
      displayName: 'GPT-6.3-Astra',
      shortName: 'GPT-6.3-Astra',
      brandOverride: AiBrand.openai,
      supportedThinkingLevels: [
        AiThinkingLevel.low,
        AiThinkingLevel.medium,
        AiThinkingLevel.high,
        AiThinkingLevel.xhigh,
        AiThinkingLevel.max,
        AiThinkingLevel.ultra,
      ],
      defaultThinkingLevel: AiThinkingLevel.medium,
    ),
    AgentModelOption(
      slug: 'gpt-6.2-sol',
      displayName: 'GPT-6.2-Sol',
      shortName: 'GPT-6.2-Sol',
      brandOverride: AiBrand.openai,
      supportedThinkingLevels: [
        AiThinkingLevel.low,
        AiThinkingLevel.medium,
        AiThinkingLevel.high,
        AiThinkingLevel.xhigh,
        AiThinkingLevel.max,
        AiThinkingLevel.ultra,
      ],
      defaultThinkingLevel: AiThinkingLevel.low,
    ),
    AgentModelOption(
      slug: 'gpt-5.4',
      displayName: 'GPT-5.4',
      shortName: 'GPT-5.4',
      brandOverride: AiBrand.openai,
      supportedThinkingLevels: [
        AiThinkingLevel.low,
        AiThinkingLevel.medium,
        AiThinkingLevel.high,
        AiThinkingLevel.xhigh,
        AiThinkingLevel.max,
      ],
      defaultThinkingLevel: AiThinkingLevel.medium,
    ),
  ];

  static const List<AgentModelOption> fallbackAgyModels = [
    AgentModelOption(
      slug: 'gemini-4-neon',
      displayName: 'Gemini Neon',
      shortName: 'Neon',
      brandOverride: AiBrand.gemini,
      supportedThinkingLevels: [
        AiThinkingLevel.low,
        AiThinkingLevel.medium,
        AiThinkingLevel.high,
        AiThinkingLevel.xhigh,
      ],
      defaultThinkingLevel: AiThinkingLevel.high,
      effortVariantMap: {
        AiThinkingLevel.low: 'gemini-4-neon-low',
        AiThinkingLevel.medium: 'gemini-4-neon-medium',
        AiThinkingLevel.high: 'gemini-4-neon-high',
        AiThinkingLevel.xhigh: 'gemini-4-neon-xhigh',
      },
    ),
    AgentModelOption(
      slug: 'gemini-4-carbon',
      displayName: 'Gemini Carbon',
      shortName: 'Carbon',
      brandOverride: AiBrand.gemini,
      supportedThinkingLevels: [
        AiThinkingLevel.low,
        AiThinkingLevel.medium,
        AiThinkingLevel.high,
      ],
      defaultThinkingLevel: AiThinkingLevel.medium,
      effortVariantMap: {
        AiThinkingLevel.low: 'gemini-4-carbon-low',
        AiThinkingLevel.medium: 'gemini-4-carbon-medium',
        AiThinkingLevel.high: 'gemini-4-carbon-high',
      },
    ),
    AgentModelOption(
      slug: 'gemini-helium',
      displayName: 'Gemini Helium',
      shortName: 'Helium',
      brandOverride: AiBrand.gemini,
      supportedThinkingLevels: [
        AiThinkingLevel.low,
        AiThinkingLevel.medium,
        AiThinkingLevel.high,
        AiThinkingLevel.xhigh,
      ],
      defaultThinkingLevel: AiThinkingLevel.high,
      effortVariantMap: {
        AiThinkingLevel.low: 'gemini-helium-low',
        AiThinkingLevel.medium: 'gemini-helium-medium',
        AiThinkingLevel.high: 'gemini-helium-high',
        AiThinkingLevel.xhigh: 'gemini-helium-xhigh',
      },
    ),
    AgentModelOption(
      slug: 'claude-opus-5-5',
      displayName: 'Claude Opus 5.5',
      shortName: 'Opus 5.5',
      brandOverride: AiBrand.claude,
      supportedThinkingLevels: [
        AiThinkingLevel.low,
        AiThinkingLevel.medium,
        AiThinkingLevel.high,
      ],
      defaultThinkingLevel: AiThinkingLevel.high,
      effortVariantMap: {
        AiThinkingLevel.low: 'claude-opus-5-5-low',
        AiThinkingLevel.medium: 'claude-opus-5-5-medium',
        AiThinkingLevel.high: 'claude-opus-5-5-high',
      },
    ),
    AgentModelOption(
      slug: 'claude-sonnet-5-5',
      displayName: 'Claude Sonnet 5.5',
      shortName: 'Sonnet 5.5',
      brandOverride: AiBrand.claude,
      supportedThinkingLevels: [
        AiThinkingLevel.low,
        AiThinkingLevel.medium,
        AiThinkingLevel.high,
      ],
      defaultThinkingLevel: AiThinkingLevel.medium,
      effortVariantMap: {
        AiThinkingLevel.low: 'claude-sonnet-5-5-low',
        AiThinkingLevel.medium: 'claude-sonnet-5-5-medium',
        AiThinkingLevel.high: 'claude-sonnet-5-5-high',
      },
    ),
  ];
}
