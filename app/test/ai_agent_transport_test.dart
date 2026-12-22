import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/ai/agent_tools.dart';
import 'package:recording/ai/deepseek_client.dart';

// No TestWidgetsFlutterBinding here: it would replace HttpClient with a stub.
void main() {
    test('server without tool support falls back to a plain request', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final bodies = <Map>[];
      server.listen((request) async {
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        bodies.add(body);
        if (body.containsKey('tools')) {
          request.response.statusCode = 400;
          request.response.write('{"error":{"message":"tools is not supported"}}');
        } else {
          request.response.headers.contentType = ContentType('text', 'event-stream');
          request.response.add(utf8.encode(
            'data: {"choices":[{"delta":{"content":"好的"}}]}\n\ndata: [DONE]\n\n',
          ));
        }
        await request.response.close();
      });
      final client = DeepSeekClient();
      var text = '';
      try {
        await client.streamWithTools(
          baseUrl: 'http://127.0.0.1:${server.port}',
          apiKey: 'fake-local-key',
          model: 'deepseek-flash',
          messages: const [AiMessage(role: 'user', content: 'hi')],
          tools: agentToolDefinitions(phone: false),
          onDelta: (d) => text += d.content,
        );
      } finally {
        client.close();
        await server.close(force: true);
      }
      expect(text, '好的');
      expect(bodies.length, 2);
      expect(bodies.last.containsKey('tools'), isFalse);
    });

}
