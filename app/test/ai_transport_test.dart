import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/ai/deepseek_client.dart';

void main() {
  test(
    'network failures explain recovery and never expose sensitive details',
    () {
      expect(
        publicAiFailure(const HandshakeException('internal TLS detail')),
        contains('secure connection'),
      );
      expect(
        publicAiFailure(const SocketException('private header')),
        contains('Check your network'),
      );
      expect(
        publicAiFailure(TimeoutException('private header')),
        contains('timed out'),
      );
      expect(
        publicAiFailure(
          StateError('rejected fake-private-value'),
          apiKey: 'fake-private-value',
        ),
        isNot(contains('fake-private-value')),
      );
    },
  );
  Future<void> withServer(
    Future<void> Function(HttpServer server, String base) run,
  ) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      await run(server, 'http://127.0.0.1:${server.port}');
    } finally {
      await server.close(force: true);
    }
  }

  test('vision transport sends real image and question together and streams the response', () async {
    await withServer((server, base) async {
      final handled = server.first.then((request) async {
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        final parts = (body['messages'] as List).last['content'] as List;
        expect(parts.first, {'type': 'text', 'text': '选择答案'});
        expect(
          parts.last['image_url']['url'],
          'data:image/png;base64,aW1hZ2U=',
        );
        request.response.headers.contentType = ContentType(
          'text',
          'event-stream',
        );
        request.response.write(
          'data: {"choices":[{"delta":{"content":"B"}}]}\n\ndata: [DONE]\n\n',
        );
        await request.response.close();
      });
      final client = DeepSeekClient();
      var answer = '';
      try {
        await client.stream(
          baseUrl: base,
          apiKey: 'fake-test-key',
          model: 'deepseek-flash',
          messages: const [
            AiMessage(
              role: 'user',
              content: '选择答案',
              imageDataUrl: 'data:image/png;base64,aW1hZ2U=',
            ),
          ],
          onDelta: (d) => answer += d.content,
        );
        await handled;
        expect(answer, 'B');
        expect(
          const AiMessage(role: 'user', content: 'OCR: 中文').toJson()['content'],
          'OCR: 中文',
        );
        expect(
          () => const AiMessage(
            role: 'assistant',
            content: 'x',
            imageDataUrl: 'data:image/png;base64,eA==',
          ).toJson(),
          throwsArgumentError,
        );
      } finally {
        client.close();
      }
    });
  });
  test(
    'real HTTP transport sends multi-turn context and parses split UTF8 SSE',
    () async {
      await withServer((server, base) async {
        final handled = server.first.then((request) async {
          expect(request.uri.path, '/chat/completions');
          final body = jsonDecode(
            await request.cast<List<int>>().transform(utf8.decoder).join(),
          ) as Map;
          expect((body['messages'] as List).length, 4);
          expect(body['stream'], isTrue);
          expect(
            (body['messages'] as List).first['content'],
            contains('使用指定的简洁风格'),
          );
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
          );
          final bytes = utf8.encode(
            'data: {"choices":[{"delta":{"content":"你好"}}]}\r\n\r\ndata: [DONE]\r\n\r\n',
          );
          for (final byte in bytes) {
            request.response.add([byte]);
            await request.response.flush();
          }
          await request.response.close();
        });
        final client = DeepSeekClient();
        final output = StringBuffer();
        try {
          await client.stream(
            baseUrl: base,
            apiKey: 'fake-for-local-test',
            systemPrompt: '使用指定的简洁风格',
            model: 'deepseek-flash',
            messages: const [
              AiMessage(role: 'user', content: 'first'),
              AiMessage(role: 'assistant', content: 'reply'),
              AiMessage(role: 'user', content: 'second'),
            ],
            onDelta: (delta) => output.write(delta.content),
          );
          expect(output.toString(), '你好');
          await handled;
        } finally {
          client.close();
        }
      });
    },
  );

  test('silent response body times out instead of waiting forever', () async {
    await withServer((server, base) async {
      final handler = server.first.then((request) async {
        await request.drain<void>();
        request.response.headers.contentType = ContentType(
          'text',
          'event-stream',
        );
        request.response.write(': connected\n\n');
        await request.response.flush();
      });
      final client = DeepSeekClient(
        inactivityTimeout: const Duration(milliseconds: 150),
      );
      try {
        await expectLater(
          client.stream(
            baseUrl: base,
            apiKey: 'fake',
            model: 'deepseek-flash',
            messages: const [],
            onDelta: (_) {},
          ),
          throwsA(isA<TimeoutException>()),
        );
        await handler;
      } finally {
        client.close();
      }
    });
  });

  test('stop aborts a pending response and a fresh client can retry', () async {
    await withServer((server, base) async {
      final arrived = Completer<void>();
      final handler = server.first.then((request) async {
        await request.drain<void>();
        arrived.complete();
      });
      final client = DeepSeekClient();
      final result = client.stream(
        baseUrl: base,
        apiKey: 'fake',
        model: 'deepseek-flash',
        messages: const [],
        onDelta: (_) {},
      );
      final checked = expectLater(result, throwsA(isA<HttpException>()));
      await arrived.future;
      client.stop();
      await checked;
      await handler;
    });
  });

  test('stream errors never expose the configured key', () async {
    await withServer((server, base) async {
      final handler = server.first.then((request) async {
        await request.drain<void>();
        request.response.write(
          'data: {"error":{"message":"rejected fake-private-value"}}\n\n',
        );
        await request.response.close();
      });
      final client = DeepSeekClient();
      try {
        await expectLater(
          client.stream(
            baseUrl: base,
            apiKey: 'fake-private-value',
            model: 'deepseek-flash',
            messages: const [],
            onDelta: (_) {},
          ),
          throwsA(
            predicate(
              (e) =>
                  '$e'.contains('***') && !'$e'.contains('fake-private-value'),
            ),
          ),
        );
        await handler;
      } finally {
        client.close();
      }
    });
  });
}
