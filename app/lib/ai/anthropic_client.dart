import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'ai_preferences.dart';
import 'deepseek_client.dart';
import 'local_llm/llm_model_registry.dart';
import 'sse.dart';

/// Official Anthropic Claude Messages API SSE streaming client.
/// Uses `x-api-key` and `anthropic-version: 2023-06-01`, supports extended thinking
/// deltas (`thinking_delta`), text deltas (`text_delta`), cancellation, and
/// redacted error messages.
class AnthropicClient extends DeepSeekClient {
  AnthropicClient({
    super.httpClient,
    this.connectTimeout = const Duration(seconds: 20),
    super.inactivityTimeout,
    super.thinkingLevel,
  });

  final Duration connectTimeout;

  static const String defaultBaseUrl = 'https://api.anthropic.com';
  static const String anthropicVersion = '2023-06-01';

  static Uri resolveMessagesEndpoint(String baseUrl) {
    final raw = baseUrl.trim().isEmpty ? defaultBaseUrl : baseUrl.trim();
    final trimmed = raw.replaceAll(RegExp(r'/+$'), '');
    if (trimmed.toLowerCase().endsWith('/v1')) {
      return Uri.parse('$trimmed/messages');
    }
    if (trimmed.toLowerCase().endsWith('/messages')) {
      return Uri.parse(trimmed);
    }
    return Uri.parse('$trimmed/v1/messages');
  }

  static Map<String, dynamic> buildRequestBody({
    required String model,
    required List<AiMessage> messages,
    String? systemPrompt,
    AiThinkingLevel? thinkingLevel,
  }) {
    final effectiveSystem = (systemPrompt ?? buildSystemPrompt()).trim();
    final apiMessages = <Map<String, dynamic>>[];

    for (final m in messages) {
      if (m.role == 'system') continue;
      final role = m.role == 'assistant' ? 'assistant' : 'user';
      final images = m.allImageDataUrls;
      if (images.isEmpty) {
        apiMessages.add({'role': role, 'content': m.content});
      } else {
        final blocks = <Map<String, dynamic>>[];
        if (m.content.isNotEmpty) {
          blocks.add({'type': 'text', 'text': m.content});
        }
        for (final url in images) {
          final parsed = _parseDataUrl(url);
          if (parsed != null) {
            blocks.add({
              'type': 'image',
              'source': {
                'type': 'base64',
                'media_type': parsed.mimeType,
                'data': parsed.data,
              },
            });
          }
        }
        apiMessages.add({'role': role, 'content': blocks});
      }
    }

    final budgetTokens = switch (thinkingLevel) {
      AiThinkingLevel.low => 2048,
      AiThinkingLevel.medium => 6144,
      AiThinkingLevel.high => 12288,
      AiThinkingLevel.xhigh ||
      AiThinkingLevel.max ||
      AiThinkingLevel.ultra => 20480,
      _ => 0,
    };

    final maxTokens = budgetTokens > 0 ? budgetTokens + 8192 : 8192;
    return {
      'model': model,
      'max_tokens': maxTokens,
      'stream': true,
      if (effectiveSystem.isNotEmpty) 'system': effectiveSystem,
      if (budgetTokens > 0)
        'thinking': {'type': 'enabled', 'budget_tokens': budgetTokens},
      'messages': apiMessages,
    };
  }

  static ({String mimeType, String data})? _parseDataUrl(String url) {
    final comma = url.indexOf(',');
    if (comma < 0) return null;
    final header = url.substring(0, comma).trim().toLowerCase();
    if (!header.startsWith('data:image/') || !header.endsWith(';base64')) {
      return null;
    }
    final mime = header.substring(5, header.length - ';base64'.length);
    final b64 = url.substring(comma + 1).trim();
    if (b64.isEmpty) return null;
    return (mimeType: mime, data: b64);
  }

  @override
  Future<void> stream({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiMessage> messages,
    required void Function(ChatDelta delta) onDelta,
    String? systemPrompt,
    AiCancelToken? cancelToken,
  }) async {
    final token = cancelToken ?? AiCancelToken();
    if (token.isCancelled) throw const AiRequestCancelled();

    final uri = resolveMessagesEndpoint(baseUrl);
    final client = HttpClient()..connectionTimeout = connectTimeout;
    HttpClientRequest? activeReq;
    var cancelled = false;

    unawaited(
      token.whenCancelled.then((_) {
        cancelled = true;
        try {
          activeReq?.abort(const AiRequestCancelled());
        } catch (_) {}
        try {
          client.close(force: true);
        } catch (_) {}
      }),
    );

    try {
      final req = await client.postUrl(uri).timeout(connectTimeout);
      activeReq = req;
      req.headers.set('x-api-key', apiKey.trim());
      req.headers.set('anthropic-version', anthropicVersion);
      req.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
      req.headers.contentType = ContentType.json;

      final payload = buildRequestBody(
        model: model,
        messages: messages,
        systemPrompt: systemPrompt,
        thinkingLevel: thinkingLevel,
      );
      req.add(utf8.encode(jsonEncode(payload)));

      final resp = await req.close().timeout(inactivityTimeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final errBody = await resp
            .transform(const Utf8Decoder(allowMalformed: true))
            .timeout(const Duration(seconds: 10))
            .join();
        var msg = 'Claude API 请求失败 (HTTP ${resp.statusCode})';
        try {
          final parsed = jsonDecode(errBody);
          if (parsed is Map &&
              parsed['error'] is Map &&
              parsed['error']['message'] != null) {
            msg = '${parsed['error']['message']}';
          }
        } catch (_) {}
        throw StateError(redactAiError(msg, apiKey: apiKey));
      }

      var sawDone = false;
      var inputTokens = 0;
      var outputTokens = 0;

      await for (final line
          in resp
              .transform(const Utf8Decoder(allowMalformed: true))
              .transform(const LineSplitter())
              .timeout(inactivityTimeout)) {
        if (token.isCancelled || cancelled) throw const AiRequestCancelled();
        if (!line.startsWith('data:')) continue;
        final raw = line.substring(5).trim();
        if (raw.isEmpty || raw == '[DONE]') continue;
        Map<String, dynamic> obj;
        try {
          final decoded = jsonDecode(raw);
          if (decoded is! Map) continue;
          obj = Map<String, dynamic>.from(decoded);
        } catch (_) {
          continue;
        }

        final type = '${obj['type'] ?? ''}';
        if (type == 'error') {
          final err = obj['error'];
          final msg = err is Map ? '${err['message'] ?? err}' : '$err';
          throw StateError(redactAiError(msg, apiKey: apiKey));
        }
        if (type == 'message_start' && obj['message'] is Map) {
          final usage = (obj['message'] as Map)['usage'];
          if (usage is Map) {
            inputTokens = (usage['input_tokens'] as num?)?.toInt() ?? 0;
          }
        } else if (type == 'content_block_delta' && obj['delta'] is Map) {
          final delta = obj['delta'] as Map;
          final dType = '${delta['type'] ?? ''}';
          if (dType == 'text_delta') {
            final text = '${delta['text'] ?? ''}';
            if (text.isNotEmpty) onDelta(ChatDelta(content: text));
          } else if (dType == 'thinking_delta') {
            final thought = '${delta['thinking'] ?? ''}';
            if (thought.isNotEmpty) onDelta(ChatDelta(reasoning: thought));
          }
        } else if (type == 'message_delta' && obj['usage'] is Map) {
          final usage = obj['usage'] as Map;
          outputTokens = (usage['output_tokens'] as num?)?.toInt() ?? outputTokens;
        } else if (type == 'message_stop') {
          sawDone = true;
          onDelta(
            ChatDelta(
              done: true,
              finishReason: 'stop',
              usage: (inputTokens > 0 || outputTokens > 0)
                  ? {
                      'input': inputTokens,
                      'output': outputTokens,
                      'total': inputTokens + outputTokens,
                    }
                  : null,
            ),
          );
        }
      }
      if (!sawDone) {
        onDelta(const ChatDelta(done: true, finishReason: 'stop'));
      }
    } catch (err) {
      if (token.isCancelled || cancelled || err is AiRequestCancelled) {
        throw const AiRequestCancelled();
      }
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<void> streamWithTools({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiMessage> messages,
    required void Function(ChatDelta delta) onDelta,
    List<Map<String, dynamic>>? tools,
    String? systemPrompt,
    AiCancelToken? cancelToken,
  }) => stream(
    baseUrl: baseUrl,
    apiKey: apiKey,
    model: model,
    messages: messages,
    onDelta: onDelta,
    systemPrompt: systemPrompt,
    cancelToken: cancelToken,
  );
}
