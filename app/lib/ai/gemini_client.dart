import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'ai_preferences.dart';
import 'deepseek_client.dart';
import 'local_llm/llm_model_registry.dart';
import 'sse.dart';

/// Resolves the official Gemini v1beta `:streamGenerateContent?alt=sse` URL.
/// Keeps the API key out of the URL (authenticated via `x-goog-api-key` header).
Uri resolveGeminiStreamEndpoint(String baseUrl, String model) {
  final rawBase = baseUrl.trim().isEmpty
      ? geminiOfficialBaseUrl
      : baseUrl.trim();
  final trimmedBase = rawBase.replaceAll(RegExp(r'/+$'), '');
  final cleanModel = model.trim().replaceFirst(RegExp(r'^models/'), '');
  final prefix = trimmedBase.toLowerCase().endsWith('/v1beta')
      ? trimmedBase
      : '$trimmedBase/v1beta';
  return Uri.parse('$prefix/models/$cleanModel:streamGenerateContent?alt=sse');
}

({String mimeType, String data})? _parseImageDataUrl(String url) {
  final comma = url.indexOf(',');
  if (comma < 0) return null;
  final header = url.substring(0, comma).trim().toLowerCase();
  if (!header.startsWith('data:image/') || !header.endsWith(';base64')) {
    return null;
  }
  final mime = header.substring(5, header.length - ';base64'.length);
  if (mime != 'image/jpeg' && mime != 'image/png' && mime != 'image/webp') {
    return null;
  }
  final b64 = url.substring(comma + 1).trim();
  if (b64.isEmpty) return null;
  return (mimeType: mime, data: b64);
}

Map<String, dynamic> _sanitizeGeminiSchema(Map<String, dynamic> schema) {
  final out = <String, dynamic>{};
  schema.forEach((key, value) {
    if (key == r'$schema' ||
        key == 'additionalProperties' ||
        key == 'default') {
      return;
    }
    if (value is Map) {
      out[key] = _sanitizeGeminiSchema(Map<String, dynamic>.from(value));
    } else if (value is List) {
      out[key] = [
        for (final item in value)
          item is Map
              ? _sanitizeGeminiSchema(Map<String, dynamic>.from(item))
              : item,
      ];
    } else {
      out[key] = value;
    }
  });
  return out;
}

List<Map<String, dynamic>>? _convertToolsForGemini(
  List<Map<String, dynamic>>? openAiTools,
) {
  if (openAiTools == null || openAiTools.isEmpty) return null;
  final declarations = <Map<String, dynamic>>[];
  for (final tool in openAiTools) {
    final fn = tool['function'];
    final fnMap = fn is Map ? Map<String, dynamic>.from(fn) : tool;
    final name = '${fnMap['name'] ?? ''}'.trim();
    if (name.isEmpty) continue;
    final desc = '${fnMap['description'] ?? ''}'.trim();
    final params = fnMap['parameters'];
    declarations.add({
      'name': name,
      if (desc.isNotEmpty) 'description': desc,
      if (params is Map)
        'parameters': _sanitizeGeminiSchema(Map<String, dynamic>.from(params)),
    });
  }
  if (declarations.isEmpty) return null;
  return [
    {'functionDeclarations': declarations},
  ];
}

Map<String, dynamic> _decodeJsonObject(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
  } catch (_) {}
  return const {};
}

/// Builds a Gemini REST API `generateContent` / `streamGenerateContent` body.
///
/// Uses official `generationConfig.thinkingConfig.thinkingLevel` (never the
/// deprecated `thinkingBudget`) clamped to the model's real supported levels,
/// and preserves `thoughtSignature` across multi-turn chats & tool loops.
Map<String, dynamic> buildGeminiGenerateBody({
  required String model,
  required List<AiMessage> messages,
  String? systemPrompt,
  List<Map<String, dynamic>>? tools,
  AiThinkingLevel? thinkingLevel,
}) {
  final effectiveSystem = (systemPrompt ?? buildSystemPrompt()).trim();
  final callNameById = <String, String>{};
  final contents = <Map<String, dynamic>>[];

  var i = 0;
  while (i < messages.length) {
    final message = messages[i];
    if (message.role == 'tool') {
      final parts = <Map<String, dynamic>>[];
      while (i < messages.length && messages[i].role == 'tool') {
        final toolMsg = messages[i];
        final resolvedName =
            (toolMsg.toolName != null && toolMsg.toolName!.trim().isNotEmpty)
            ? toolMsg.toolName!.trim()
            : (callNameById[toolMsg.toolCallId ?? ''] ?? 'tool');
        parts.add({
          'functionResponse': {
            'name': resolvedName,
            if (toolMsg.toolCallId != null && toolMsg.toolCallId!.isNotEmpty)
              'id': toolMsg.toolCallId,
            'response': {'result': toolMsg.content},
          },
        });
        i++;
      }
      contents.add({'role': 'user', 'parts': parts});
      continue;
    }

    if (message.role == 'assistant') {
      final parts = <Map<String, dynamic>>[];
      final calls = message.toolCalls ?? const <AiToolCall>[];
      if (message.content.isNotEmpty) {
        parts.add({
          'text': message.content,
          if (calls.isEmpty &&
              message.thoughtSignature != null &&
              message.thoughtSignature!.isNotEmpty)
            'thoughtSignature': message.thoughtSignature,
        });
      }
      for (var cIdx = 0; cIdx < calls.length; cIdx++) {
        final call = calls[cIdx];
        if (call.id.isNotEmpty) {
          callNameById[call.id] = call.name;
        }
        final sig = (call.thoughtSignature?.isNotEmpty == true)
            ? call.thoughtSignature
            : (cIdx == 0 && message.thoughtSignature?.isNotEmpty == true
                  ? message.thoughtSignature
                  : null);
        parts.add({
          'functionCall': {
            if (call.id.isNotEmpty) 'id': call.id,
            'name': call.name,
            'args': _decodeJsonObject(call.arguments),
          },
          'thoughtSignature': ?sig,
        });
      }
      if (parts.isEmpty) {
        parts.add({'text': ''});
      }
      contents.add({'role': 'model', 'parts': parts});
      i++;
      continue;
    }

    final parts = <Map<String, dynamic>>[];
    if (message.content.isNotEmpty || !message.hasImages) {
      parts.add({'text': message.content});
    }
    for (final imgUrl in message.allImageDataUrls) {
      final parsed = _parseImageDataUrl(imgUrl);
      if (parsed == null) {
        throw ArgumentError('Image message is invalid or too large');
      }
      parts.add({
        'inlineData': {
          'mimeType': parsed.mimeType,
          'data': parsed.data,
        },
      });
    }
    contents.add({'role': 'user', 'parts': parts});
    i++;
  }

  final clampedLevel = LlmModelRegistry.clampThinkingLevel(
    model,
    thinkingLevel,
  );
  final geminiLevelWire = clampedLevel?.geminiWireValue;
  final generationConfig = <String, dynamic>{
    if (geminiLevelWire != null)
      'thinkingConfig': {
        'thinkingLevel': geminiLevelWire,
        'includeThoughts': clampedLevel != AiThinkingLevel.minimal,
      },
  };

  final geminiTools = _convertToolsForGemini(tools);
  return {
    if (effectiveSystem.isNotEmpty)
      'systemInstruction': {
        'parts': [
          {'text': effectiveSystem},
        ],
      },
    'contents': contents,
    if (generationConfig.isNotEmpty) 'generationConfig': generationConfig,
    'tools': ?geminiTools,
  };
}

Map<String, dynamic>? parseGeminiUsageMetadata(Object? raw) {
  if (raw is! Map) return null;
  final prompt = raw['promptTokenCount'];
  if (prompt is! int || prompt < 0) return null;
  final candidates = raw['candidatesTokenCount'] is int
      ? raw['candidatesTokenCount'] as int
      : 0;
  final thoughts = raw['thoughtsTokenCount'] is int
      ? raw['thoughtsTokenCount'] as int
      : 0;
  final output = (candidates + thoughts).clamp(0, 1 << 30);
  final total = raw['totalTokenCount'] is int && (raw['totalTokenCount'] as int) >= 0
      ? raw['totalTokenCount'] as int
      : prompt + output;
  final cached = raw['cachedContentTokenCount'];
  return {
    'input': prompt,
    'output': output,
    'total': total,
    if (cached is int && cached >= 0 && cached <= prompt) 'cached': cached,
  };
}

/// Parses one SSE `data:` frame returned by Gemini `:streamGenerateContent?alt=sse`.
ChatDelta parseGeminiSseData(
  String data, {
  int nextToolIndex = 0,
}) {
  final trimmed = data.trim();
  if (trimmed.isEmpty) return const ChatDelta();
  if (trimmed == '[DONE]') return const ChatDelta(done: true);
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map) return const ChatDelta();
    final err = decoded['error'];
    if (err is Map && err['message'] != null) {
      return ChatDelta(error: '${err['message']}');
    }

    final usage = parseGeminiUsageMetadata(decoded['usageMetadata']);
    final candidates = decoded['candidates'];
    if (candidates is! List || candidates.isEmpty || candidates.first is! Map) {
      return ChatDelta(usage: usage);
    }

    final candidate = candidates.first as Map;
    final finishReason = candidate['finishReason'] is String
        ? candidate['finishReason'] as String
        : null;
    final content = candidate['content'];
    final parts = content is Map ? content['parts'] : null;

    final textBuf = StringBuffer();
    final reasoningBuf = StringBuffer();
    final toolCalls = <ToolCallDelta>[];
    String? thoughtSignature;
    var toolCursor = nextToolIndex;

    if (parts is List) {
      for (final rawPart in parts) {
        if (rawPart is! Map) continue;
        final partSig = rawPart['thoughtSignature'];
        if (partSig is String && partSig.isNotEmpty) {
          thoughtSignature = partSig;
        }
        final isThought = rawPart['thought'] == true;
        final text = rawPart['text'];
        if (text is String && text.isNotEmpty) {
          if (isThought) {
            reasoningBuf.write(text);
          } else {
            textBuf.write(text);
          }
        }
        final fnCall = rawPart['functionCall'];
        if (fnCall is Map) {
          final name = '${fnCall['name'] ?? ''}'.trim();
          if (name.isNotEmpty) {
            final callId = fnCall['id'] is String && (fnCall['id'] as String).isNotEmpty
                ? fnCall['id'] as String
                : 'gemini_call_$toolCursor';
            final args = fnCall['args'];
            final encodedArgs = args == null
                ? '{}'
                : (args is String ? args : jsonEncode(args));
            toolCalls.add(
              ToolCallDelta(
                index: toolCursor,
                id: callId,
                name: name,
                argumentsDelta: encodedArgs,
                thoughtSignature: partSig is String && partSig.isNotEmpty
                    ? partSig
                    : null,
              ),
            );
            toolCursor++;
          }
        }
      }
    }

    return ChatDelta(
      content: textBuf.toString(),
      reasoning: reasoningBuf.toString(),
      usage: usage,
      toolCalls: toolCalls,
      finishReason: finishReason,
      thoughtSignature: thoughtSignature,
    );
  } on Object {
    return const ChatDelta();
  }
}

/// Official Google Gemini REST streaming client implementing the same
/// [DeepSeekClient] streaming contract so all existing PureNote pipelines work
/// with zero coupling to provider wire formats.
class GeminiClient extends DeepSeekClient {
  GeminiClient({
    HttpClient? httpClient,
    super.inactivityTimeout,
    super.thinkingLevel,
  }) : _ownedClient = httpClient == null,
       _http = httpClient ?? HttpClient();

  final HttpClient _http;
  final bool _ownedClient;
  final Set<_GeminiInflight> _inflight = {};
  bool _closed = false;

  @override
  int get activeRequests => _inflight.length;

  @override
  bool get isClosed => _closed;

  @override
  Future<void> stream({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiMessage> messages,
    required void Function(ChatDelta delta) onDelta,
    String? systemPrompt,
    AiCancelToken? cancelToken,
  }) => _streamGemini(
    baseUrl: baseUrl,
    apiKey: apiKey,
    model: model,
    messages: messages,
    onDelta: onDelta,
    systemPrompt: systemPrompt,
    cancelToken: cancelToken,
  );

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
  }) async {
    final activeTools = (tools != null && tools.isNotEmpty) ? tools : null;
    var emittedOutput = false;
    try {
      await _streamGemini(
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: model,
        messages: messages,
        tools: activeTools,
        systemPrompt: systemPrompt,
        cancelToken: cancelToken,
        onDelta: (delta) {
          if (delta.content.isNotEmpty ||
              delta.reasoning.isNotEmpty ||
              delta.toolCalls.isNotEmpty) {
            emittedOutput = true;
          }
          onDelta(delta);
        },
      );
    } on _GeminiToolsUnsupportedError {
      if (activeTools == null || emittedOutput) rethrow;
      await _streamGemini(
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: model,
        messages: messages,
        systemPrompt: systemPrompt,
        cancelToken: cancelToken,
        onDelta: onDelta,
      );
    }
  }

  Future<void> _streamGemini({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiMessage> messages,
    required void Function(ChatDelta delta) onDelta,
    List<Map<String, dynamic>>? tools,
    String? systemPrompt,
    AiCancelToken? cancelToken,
  }) async {
    if (_closed) throw StateError('AI client is closed');
    final token = cancelToken ?? AiCancelToken();
    if (token.isCancelled) throw const AiRequestCancelled();
    final inflight = _GeminiInflight(token);
    _inflight.add(inflight);
    try {
      final uri = resolveGeminiStreamEndpoint(baseUrl, model);
      final connecting = _http
          .postUrl(uri)
          .timeout(const Duration(seconds: 20));
      final request = await Future.any<HttpClientRequest?>([
        connecting,
        token.whenCancelled.then((_) => null),
      ]);
      if (request == null) {
        unawaited(
          connecting.then(
            (late) => late.abort(const AiRequestCancelled()),
            onError: (Object _) {},
          ),
        );
        throw const AiRequestCancelled();
      }
      inflight.attach(request);
      if (token.isCancelled) throw const AiRequestCancelled();

      request.headers.set('x-goog-api-key', apiKey.trim());
      request.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
      request.headers.contentType = ContentType.json;

      final payload = buildGeminiGenerateBody(
        model: model,
        messages: messages,
        systemPrompt: systemPrompt,
        tools: tools,
        thinkingLevel: thinkingLevel,
      );
      final encoded = utf8.encode(jsonEncode(payload));
      if (token.isCancelled) throw const AiRequestCancelled();
      request.add(encoded);

      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final errBody = await response
            .transform(utf8.decoder)
            .timeout(inactivityTimeout)
            .join();
        final msg = _publicGeminiError(
          response.statusCode,
          errBody,
          apiKey: apiKey,
        );
        if (tools != null &&
            tools.isNotEmpty &&
            (response.statusCode == 400 || response.statusCode == 422) &&
            RegExp(
              r'function_declarations|functionDeclarations|tool',
              caseSensitive: false,
            ).hasMatch(errBody)) {
          throw _GeminiToolsUnsupportedError(msg);
        }
        throw StateError(msg);
      }

      final parser = SseParser();
      var sawAnyFrame = false;
      var toolIndex = 0;
      await for (final chunk
          in response.transform(utf8.decoder).timeout(inactivityTimeout)) {
        if (token.isCancelled) throw const AiRequestCancelled();
        for (final event in parser.add(chunk)) {
          final delta = parseGeminiSseData(
            event.data,
            nextToolIndex: toolIndex,
          );
          if (delta.error != null) {
            throw StateError(redactAiError(delta.error!, apiKey: apiKey));
          }
          if (delta.toolCalls.isNotEmpty) {
            toolIndex += delta.toolCalls.length;
          }
          if (delta.content.isNotEmpty ||
              delta.reasoning.isNotEmpty ||
              delta.toolCalls.isNotEmpty ||
              delta.finishReason != null ||
              delta.usage != null ||
              delta.thoughtSignature != null ||
              delta.done) {
            sawAnyFrame = true;
            onDelta(delta);
          }
          if (delta.done) return;
        }
      }
      if (token.isCancelled) throw const AiRequestCancelled();
      if (sawAnyFrame) {
        onDelta(const ChatDelta(done: true));
        return;
      }
      throw const HttpException(
        'Response connection ended early. Please retry. Text already received is retained.',
      );
    } catch (error) {
      if (token.isCancelled) throw const AiRequestCancelled();
      rethrow;
    } finally {
      _inflight.remove(inflight);
    }
  }

  @override
  void stop() {
    for (final item in _inflight.toList()) {
      item.token.cancel();
    }
    super.stop();
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    if (_ownedClient) _http.close();
    super.close();
  }
}

String _publicGeminiError(int status, String body, {String? apiKey}) {
  if (status == 401 || status == 403) {
    return 'Gemini API key is invalid or unauthorized';
  }
  if (status == 429) {
    return 'Too many requests. Please retry later.';
  }
  return publicAiError(status, body, apiKey: apiKey);
}

class _GeminiToolsUnsupportedError extends StateError {
  _GeminiToolsUnsupportedError(super.message);
}

class _GeminiInflight {
  _GeminiInflight(this.token) {
    token.whenCancelled.then((_) => _abort());
  }

  final AiCancelToken token;
  HttpClientRequest? _request;

  void attach(HttpClientRequest request) {
    _request = request;
    if (token.isCancelled) _abort();
  }

  void _abort() {
    try {
      _request?.abort(const AiRequestCancelled());
    } catch (_) {}
  }
}
