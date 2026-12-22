import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'sse.dart';
import 'ai_preferences.dart';
import 'local_llm/llm_model_registry.dart';

/// Resolves an API endpoint path against [baseUrl], normalizing slashes and
/// avoiding a duplicate `/v1` segment when [baseUrl] already ends with `/v1`.
Uri resolveDeepSeekEndpoint(String baseUrl, String path) {
  final trimmedBase = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  var normalizedPath = path.trim();
  if (!normalizedPath.startsWith('/')) {
    normalizedPath = '/$normalizedPath';
  }
  if (trimmedBase.toLowerCase().endsWith('/v1') &&
      normalizedPath.toLowerCase().startsWith('/v1/')) {
    normalizedPath = normalizedPath.substring(3);
  }
  return Uri.parse('$trimmedBase$normalizedPath');
}

bool _validImageDataUrl(String value) {
  final comma = value.indexOf(',');
  if (comma < 0 ||
      !const {
        'data:image/jpeg;base64',
        'data:image/png;base64',
        'data:image/webp;base64',
      }.contains(value.substring(0, comma))) {
    return false;
  }
  final length = value.length - comma - 1;
  if (length == 0 || length % 4 != 0) return false;
  var padding = 0;
  for (var i = comma + 1; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    if (c == 61) {
      padding++;
      if (padding > 2 || i < value.length - 2) return false;
    } else if (padding != 0 ||
        !((c >= 65 && c <= 90) ||
            (c >= 97 && c <= 122) ||
            (c >= 48 && c <= 57) ||
            c == 43 ||
            c == 47)) {
      return false;
    }
  }
  return true;
}

Future<List<int>> _encodeRequest(
  String model,
  String? systemPrompt,
  List<AiMessage> messages, {
  List<Map<String, dynamic>>? tools,
  AiThinkingLevel? thinkingLevel,
}) => Isolate.run(
  () => utf8.encode(
    jsonEncode(
      buildChatBody(
        model: model,
        messages: [
          {'role': 'system', 'content': systemPrompt ?? buildSystemPrompt()},
          ...messages.map((message) => message.toJson()),
        ],
        tools: tools,
        thinkingLevel: thinkingLevel,
      ),
    ),
  ),
);

class AiMessage {
  const AiMessage({
    required this.role,
    required this.content,
    this.reasoning = '',
    this.imageDataUrl,
    this.imageDataUrls = const [],
    this.toolCalls,
    this.toolCallId,
    this.toolName,
    this.thoughtSignature,
  });

  final String role;
  final String content;
  final String reasoning;
  final String? imageDataUrl;
  final List<String> imageDataUrls;
  final List<AiToolCall>? toolCalls;
  final String? toolCallId;
  final String? toolName;
  final String? thoughtSignature;

  List<String> get allImageDataUrls {
    final result = <String>[];
    if (imageDataUrl != null && imageDataUrl!.isNotEmpty) {
      result.add(imageDataUrl!);
    }
    for (final url in imageDataUrls) {
      if (url.isNotEmpty && !result.contains(url)) {
        result.add(url);
      }
    }
    return result;
  }

  bool get hasImages => allImageDataUrls.isNotEmpty;

  Map<String, dynamic> toJson() {
    if (role == 'tool') {
      return {
        'role': 'tool',
        'tool_call_id': toolCallId ?? '',
        'content': content,
      };
    }
    if (role == 'assistant' && toolCalls != null && toolCalls!.isNotEmpty) {
      return {
        'role': 'assistant',
        'content': content,
        'tool_calls': [for (final call in toolCalls!) call.toJson()],
      };
    }
    final images = allImageDataUrls;
    if (images.isEmpty) return {'role': role, 'content': content};
    if (role != 'user') {
      throw ArgumentError("Image message is invalid or too large");
    }
    var totalLength = 0;
    for (final image in images) {
      totalLength += image.length;
      if (image.length > 12 * 1024 * 1024 || !_validImageDataUrl(image)) {
        throw ArgumentError("Image message is invalid or too large");
      }
    }
    if (totalLength > 60 * 1024 * 1024) {
      throw ArgumentError("Image message is invalid or too large");
    }
    return {
      'role': role,
      'content': [
        {'type': 'text', 'text': content},
        for (final image in images)
          {
            'type': 'image_url',
            'image_url': {'url': image},
          },
      ],
    };
  }
}

String publicAiFailure(Object error, {String? apiKey}) {
  if (error is TimeoutException) {
    return "Request timed out. Check your network and retry. Text already received is retained.";
  }
  if (error is HandshakeException) {
    return "Unable to establish a secure connection. Check the API URL, network, and system time.";
  }
  if (error is SocketException) {
    return "Unable to connect to the AI service. Check your network and API URL. Notes can still be edited offline.";
  }
  if (error is HttpException) {
    return "Response connection interrupted. Please retry. Text already received is retained.";
  }
  if (error is StateError) {
    return redactAiError(error.message, apiKey: apiKey);
  }
  return "Request did not finish. Please retry later. Text already received is retained.";
}

/// Thrown by [DeepSeekClient.stream] when that particular request was
/// cancelled through its [AiCancelToken] or [DeepSeekClient.stop]. It extends
/// [HttpException] so callers that already treat an aborted connection as an
/// interrupted response keep working.
class AiRequestCancelled extends HttpException {
  const AiRequestCancelled() : super('Request cancelled');
}

/// Request-scoped cancellation. Cancelling a token aborts only the request
/// that was started with it; other requests, even on the same
/// [DeepSeekClient] or the same underlying [HttpClient], continue.
class AiCancelToken {
  final _cancelled = Completer<void>();

  bool get isCancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;

  void cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete();
  }
}

/// One in-flight request: its token and, once connected, its socket.
class _InflightRequest {
  _InflightRequest(this.token) {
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
    } catch (_) {
      /* the connection may already be finished */
    }
  }
}

/// DeepSeek streaming client.
///
/// Lifetime rules (P0-5):
/// * Cancellation is request scoped. [stop] aborts only the requests started
///   through this instance; it never closes the underlying [HttpClient], so a
///   transport shared with other instances keeps serving their requests, and
///   this instance can start a new request afterwards.
/// * [close] releases the [HttpClient] only when this instance created it, and
///   does so gracefully so requests that are still running are not cut off.
class DeepSeekClient {
  DeepSeekClient({
    HttpClient? httpClient,
    this.inactivityTimeout = const Duration(seconds: 60),
    this.thinkingLevel,
  }) : _owned = httpClient == null,
       _client = httpClient ?? HttpClient();

  final HttpClient _client;
  final bool _owned;
  final Duration inactivityTimeout;
  final AiThinkingLevel? thinkingLevel;
  final _inflight = <_InflightRequest>{};
  bool _closed = false;

  /// Number of requests currently running on this instance (diagnostics/tests).
  int get activeRequests => _inflight.length;
  bool get isClosed => _closed;

  Future<void> stream({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiMessage> messages,
    required void Function(ChatDelta delta) onDelta,
    String? systemPrompt,
    AiCancelToken? cancelToken,
  }) => _streamInternal(
    baseUrl: baseUrl,
    apiKey: apiKey,
    model: model,
    messages: messages,
    onDelta: onDelta,
    systemPrompt: systemPrompt,
    cancelToken: cancelToken,
  );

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
    if (runtimeType != DeepSeekClient) {
      await stream(
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: model,
        messages: messages,
        onDelta: onDelta,
        systemPrompt: systemPrompt,
        cancelToken: cancelToken,
      );
      return;
    }
    final hasImage = messages.any((m) => m.hasImages);
    final activeTools =
        (!hasImage && tools != null && tools.isNotEmpty) ? tools : null;
    var emittedOutput = false;
    try {
      await _streamInternal(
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
    } on _ToolsUnsupportedError {
      if (activeTools == null || emittedOutput) rethrow;
      await _streamInternal(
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

  Future<void> _streamInternal({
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
    final inflight = _InflightRequest(token);
    _inflight.add(inflight);
    try {
      await _run(
        inflight,
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: model,
        messages: messages,
        tools: tools,
        onDelta: onDelta,
        systemPrompt: systemPrompt,
      );
    } catch (error) {
      if (token.isCancelled) throw const AiRequestCancelled();
      rethrow;
    } finally {
      _inflight.remove(inflight);
    }
  }

  Future<void> _run(
    _InflightRequest inflight, {
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiMessage> messages,
    required void Function(ChatDelta delta) onDelta,
    List<Map<String, dynamic>>? tools,
    String? systemPrompt,
  }) async {
    final token = inflight.token;
    final uri = Uri.parse(
      baseUrl.endsWith('/')
          ? '${baseUrl}chat/completions'
          : '$baseUrl/chat/completions',
    );
    final connecting = _client
        .postUrl(uri)
        .timeout(const Duration(seconds: 20));
    // A cancel must not wait for a slow connect. If the token wins, the
    // late connection is aborted as soon as it exists.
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
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $apiKey');
    request.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
    request.headers.contentType = ContentType.json;
    final encodeClock = Stopwatch()..start();
    final body = await _encodeRequest(
      model,
      systemPrompt,
      messages,
      tools: tools,
      thinkingLevel: thinkingLevel,
    );
    if (token.isCancelled) throw const AiRequestCancelled();
    request.add(body);
    final encodeMs = encodeClock.elapsedMilliseconds;
    final networkClock = Stopwatch()..start();
    final response = await request.close().timeout(const Duration(seconds: 30));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final errBody = await response
          .transform(utf8.decoder)
          .timeout(inactivityTimeout)
          .join();
      final msg = publicAiError(response.statusCode, errBody, apiKey: apiKey);
      if (tools != null &&
          tools.isNotEmpty &&
          (response.statusCode == 400 || response.statusCode == 422) &&
          RegExp(
            r'tool|function_call|functions',
            caseSensitive: false,
          ).hasMatch(errBody)) {
        throw _ToolsUnsupportedError(msg);
      }
      throw StateError(msg);
    }
    final parser = SseParser();
    var firstDelta = true;
    await for (final chunk
        in response.transform(utf8.decoder).timeout(inactivityTimeout)) {
      if (token.isCancelled) throw const AiRequestCancelled();
      for (final event in parser.add(chunk)) {
        final delta = parseDelta(event.data);
        if (delta.error != null) {
          throw StateError(redactAiError(delta.error!, apiKey: apiKey));
        }
        if (delta.content.isNotEmpty ||
            delta.reasoning.isNotEmpty ||
            delta.toolCalls.isNotEmpty ||
            delta.finishReason != null ||
            delta.usage != null ||
            delta.done) {
          onDelta(delta);
          if (firstDelta) {
            firstDelta = false;
            // Phase timings only; never log keys, paths, prompts or image data.
            // ignore: avoid_print
            print(
              'PureNoteAI requestEncodeMs=$encodeMs firstDeltaMs=${networkClock.elapsedMilliseconds}',
            );
          }
        }
        if (delta.done) return;
      }
    }
    if (token.isCancelled) throw const AiRequestCancelled();
    throw const HttpException(
      "Response connection ended early. Please retry. Text already received is retained.",
    );
  }

  /// Cancels the requests started through this instance only. The shared
  /// [HttpClient] stays open and this instance remains usable for new
  /// requests. Safe to call repeatedly.
  void stop() {
    for (final inflight in _inflight.toList()) {
      inflight.token.cancel();
    }
  }

  /// Ends this instance. An owned transport is closed gracefully (running
  /// requests may finish); an injected transport is left to its owner.
  void close() {
    if (_closed) return;
    _closed = true;
    if (_owned) _client.close();
  }
}

class _ToolsUnsupportedError extends StateError {
  _ToolsUnsupportedError(super.message);
}
