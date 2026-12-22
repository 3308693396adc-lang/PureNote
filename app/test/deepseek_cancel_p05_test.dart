// P0-5: DeepSeekClient cancellation must be request scoped. Cancelling one
// request (for example a knowledge extraction batch) must never close the
// HttpClient used by other AI requests. All tests run against a real local
// HTTP/SSE server; no network and no real API key are used.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/ai/deepseek_client.dart';

class _SseServer {
  _SseServer._(this.server);

  final HttpServer server;
  int requests = 0;
  final _arrivals = StreamController<String>.broadcast();

  /// Emits the user content of each request when its body has been read.
  Stream<String> get arrivals => _arrivals.stream;
  String get base => 'http://127.0.0.1:${server.port}';

  static Future<_SseServer> start({
    int chunks = 6,
    Duration gap = const Duration(milliseconds: 40),
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final wrapper = _SseServer._(server);
    server.listen((request) async {
      wrapper.requests++;
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      final messages = body['messages'] as List;
      final label = '${(messages.last as Map)['content']}';
      wrapper._arrivals.add(label);
      final response = request.response;
      // Real SSE servers push each event immediately; Dart's test server
      // only does so with output buffering disabled.
      response.bufferOutput = false;
      response.headers.contentType = ContentType('text', 'event-stream');
      try {
        for (var i = 0; i < chunks; i++) {
          response.write(
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': '$label-$i;'},
                },
              ],
            })}\n\n',
          );
          await response.flush();
          await Future<void>.delayed(gap);
        }
        response.write('data: [DONE]\n\n');
        await response.close();
      } catch (_) {
        // The client aborted this request. That is the point of the test.
      }
    });
    return wrapper;
  }

  Future<void> close() async {
    await _arrivals.close();
    await server.close(force: true);
  }
}

Future<String> _ask(
  DeepSeekClient client,
  String base,
  String label, {
  AiCancelToken? token,
  void Function(String text)? onText,
}) async {
  final out = StringBuffer();
  await client.stream(
    baseUrl: base,
    apiKey: 'fake-local-key',
    model: 'deepseek-flash',
    messages: [AiMessage(role: 'user', content: label)],
    cancelToken: token,
    onDelta: (delta) {
      out.write(delta.content);
      onText?.call(out.toString());
    },
  );
  return out.toString();
}

String _full(String label, int chunks) =>
    [for (var i = 0; i < chunks; i++) '$label-$i;'].join();

void main() {
  test(
    'two concurrent requests on one client: cancelling one token leaves the other intact',
    () async {
      final server = await _SseServer.start();
      final client = DeepSeekClient();
      try {
        final cancelA = AiCancelToken();
        final aStarted = Completer<void>();
        final a = _ask(
          client,
          server.base,
          'A',
          token: cancelA,
          onText: (_) {
            if (!aStarted.isCompleted) aStarted.complete();
          },
        );
        final b = _ask(client, server.base, 'B', token: AiCancelToken());
        final aChecked = expectLater(a, throwsA(isA<AiRequestCancelled>()));
        await aStarted.future;
        expect(client.activeRequests, 2);
        cancelA.cancel();
        await aChecked;
        expect(await b, _full('B', 6));
        expect(client.activeRequests, 0);
      } finally {
        client.close();
        await server.close();
      }
    },
  );

  test(
    'stop() on an extraction client never closes a shared HttpClient used by chat',
    () async {
      final server = await _SseServer.start();
      final shared = HttpClient();
      final extraction = DeepSeekClient(httpClient: shared);
      final chat = DeepSeekClient(httpClient: shared);
      try {
        final extractionStarted = Completer<void>();
        final extracting = _ask(
          extraction,
          server.base,
          'KB',
          onText: (_) {
            if (!extractionStarted.isCompleted) extractionStarted.complete();
          },
        );
        final chatting = _ask(chat, server.base, 'CHAT');
        final checked = expectLater(
          extracting,
          throwsA(isA<AiRequestCancelled>()),
        );
        await extractionStarted.future;
        extraction.stop();
        await checked;
        expect(await chatting, _full('CHAT', 6));
        // The shared transport is still open for a brand-new request.
        expect(await _ask(chat, server.base, 'AFTER'), _full('AFTER', 6));
        // Closing a client that does not own the transport leaves it usable.
        extraction.close();
        expect(await _ask(chat, server.base, 'STILL'), _full('STILL', 6));
      } finally {
        chat.close();
        shared.close(force: true);
        await server.close();
      }
    },
  );

  test('a client can start a new request after stop() and after a cancel', () async {
    final server = await _SseServer.start(chunks: 3);
    final client = DeepSeekClient();
    try {
      final started = Completer<void>();
      final first = _ask(
        client,
        server.base,
        'FIRST',
        onText: (_) {
          if (!started.isCompleted) started.complete();
        },
      );
      final checked = expectLater(first, throwsA(isA<AiRequestCancelled>()));
      await started.future;
      client.stop();
      await checked;
      expect(await _ask(client, server.base, 'RETRY'), _full('RETRY', 3));
      final token = AiCancelToken()..cancel();
      await expectLater(
        _ask(client, server.base, 'PRE', token: token),
        throwsA(isA<AiRequestCancelled>()),
      );
      expect(await _ask(client, server.base, 'AGAIN'), _full('AGAIN', 3));
    } finally {
      client.close();
      await server.close();
    }
  });

  test('rapid repeated cancels are idempotent and leave no stuck requests', () async {
    final server = await _SseServer.start(
      chunks: 20,
      gap: const Duration(milliseconds: 20),
    );
    final client = DeepSeekClient();
    try {
      for (var round = 0; round < 8; round++) {
        final token = AiCancelToken();
        final running = _ask(client, server.base, 'R$round', token: token);
        final checked = expectLater(
          running,
          throwsA(isA<AiRequestCancelled>()),
        );
        // Cancel at different moments: before connect, during the body.
        if (round.isOdd) await Future<void>.delayed(const Duration(milliseconds: 30));
        token.cancel();
        token.cancel();
        client.stop();
        client.stop();
        await checked;
      }
      expect(client.activeRequests, 0);
      final keep = _ask(client, server.base, 'KEEP');
      expect(await keep, _full('KEEP', 20));
    } finally {
      client.close();
      await server.close();
    }
  });

  test('cancel while still connecting does not wait for the connect timeout', () async {
    // Accept the TCP connection but never answer: the request hangs before
    // any response header arrives.
    final silent = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final sockets = <Socket>[];
    silent.listen(sockets.add);
    final client = DeepSeekClient();
    try {
      final token = AiCancelToken();
      final clock = Stopwatch()..start();
      final running = _ask(
        client,
        'http://127.0.0.1:${silent.port}',
        'HANG',
        token: token,
      );
      await Future<void>.delayed(const Duration(milliseconds: 150));
      token.cancel();
      await expectLater(running, throwsA(isA<AiRequestCancelled>()));
      expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
    } finally {
      client.close();
      for (final socket in sockets) {
        socket.destroy();
      }
      await silent.close();
    }
  });

  test('close() ends an owned client cleanly and rejects new requests', () async {
    final server = await _SseServer.start(chunks: 2);
    final client = DeepSeekClient();
    expect(await _ask(client, server.base, 'ONE'), _full('ONE', 2));
    client.close();
    client.close();
    expect(client.isClosed, isTrue);
    await expectLater(
      _ask(client, server.base, 'NO'),
      throwsA(isA<StateError>()),
    );
    // A fresh client keeps working; closing one never affects another.
    final next = DeepSeekClient();
    try {
      expect(await _ask(next, server.base, 'TWO'), _full('TWO', 2));
    } finally {
      next.close();
      await server.close();
    }
  });
}
