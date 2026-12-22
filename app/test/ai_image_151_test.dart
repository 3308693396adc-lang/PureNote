import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:recording/ai/deepseek_client.dart';
import 'package:recording/scan/ai_image.dart';
import 'package:recording/scan/scan_service.dart';

void main() {
  test('request copy preserves original and background processing permits UI ticks', () async {
    final source = img.Image(width: 3300, height: 2200);
    img.fill(source, color: img.ColorRgb8(255, 255, 255));
    img.drawString(
      source,
      'Textbook small print 12345 + x^2',
      font: img.arial48,
      x: 40,
      y: 40,
      color: img.ColorRgb8(0, 0, 0),
    );
    final bytes = Uint8List.fromList(img.encodePng(source));
    final original = Uint8List.fromList(bytes);
    var ticks = 0;
    final timer = Timer.periodic(
      const Duration(milliseconds: 5),
      (_) => ticks++,
    );
    final prepared = await prepareAiImage(bytes);
    timer.cancel();
    expect(ticks, greaterThan(0));
    expect(bytes, original);
    final resized = img.decodeImage(prepared.bytes)!;
    expect(resized.width, 3072);
    expect(resized.height, 2048);
    expect(prepared.dataUrl, startsWith('data:image/jpeg;base64,'));
    expect(base64Decode(prepared.dataUrl.split(',').last), prepared.bytes);
    final small = Uint8List.fromList(
      img.encodePng(img.Image(width: 40, height: 40)),
    );
    expect((await prepareAiImage(small)).bytes, small);
    // Measure the old main-isolate validation/JSON/UTF8 path separately.
    final largeUrl =
        'data:image/jpeg;base64,${base64Encode(Uint8List(4 * 1024 * 1024))}';
    final message = AiMessage(
      role: 'user',
      content: 'image + question',
      imageDataUrl: largeUrl,
    );
    final clock = Stopwatch()..start();
    var oldValidationStackOverflow = false;
    try {
      RegExp(r'^data:image/(jpeg|png|webp);base64,[A-Za-z0-9+/=]+$')
          .hasMatch(largeUrl);
    } on StackOverflowError {
      oldValidationStackOverflow = true;
    }
    final oldBody = utf8.encode(
      jsonEncode({
        'messages': [message.toJson()],
      }),
    );
    final report = {
      ...prepared.timings,
      'backgroundTicks': ticks,
      'oldValidationStackOverflow': oldValidationStackOverflow,
      'requestEncodeMainMs': clock.elapsedMilliseconds,
      'oldBodyBytes': oldBody.length,
    };
    // ignore: avoid_print
    print('PERF_151 ${jsonEncode(report)}');
    final path = Platform.environment['RECORDING_PERF_REPORT'];
    if (path != null) await File(path).writeAsString(jsonEncode(report));
  });
  test(
    'actual local HTTP request includes pixels, question and chat history',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final image = Uint8List.fromList(
        img.encodePng(img.Image(width: 12, height: 9)),
      );
      final prepared = await prepareAiImage(image);
      final received = Completer<Map<String, dynamic>>();
      server.listen((request) async {
        final body = jsonDecode(
          await utf8.decoder.bind(request).join(),
        ) as Map<String, dynamic>;
        received.complete(body);
        request.response.headers.contentType = ContentType(
          'text',
          'event-stream',
        );
        request.response.write(
          'data: {"choices":[{"delta":{"content":"received"}}]}\n\ndata: [DONE]\n\n',
        );
        await request.response.close();
      });
      final client = DeepSeekClient();
      addTearDown(client.close);
      var response = '';
      await client.stream(
        baseUrl: 'http://127.0.0.1:${server.port}',
        apiKey: 'local-test-only',
        model: 'deepseek-flash',
        messages: [
          const AiMessage(role: 'user', content: 'Previous question'),
          const AiMessage(role: 'assistant', content: 'Previous answer'),
          AiMessage(
            role: 'user',
            content: 'Note: Algebra\nSolve this problem',
            imageDataUrl: prepared.dataUrl,
          ),
        ],
        onDelta: (delta) => response += delta.content,
      );
      final body = await received.future;
      final turns = body['messages'] as List;
      expect(turns.length, 4);
      final content = turns.last['content'] as List;
      expect(content[0]['text'], contains('Algebra'));
      expect(content[1]['type'], 'image_url');
      expect(
        base64Decode(
          (content[1]['image_url']['url'] as String).split(',').last,
        ),
        image,
      );
      expect(response, 'received');
    },
  );
  test(
    'capability map refuses unsupported providers and malformed images',
    () async {
      expect(
        scanSupportsVision('https://api.deepseek.com/v1', 'deepseek-flash'),
        true,
      );
      expect(
        scanSupportsVision('https://api.deepseek.com', 'deepseek-chat'),
        false,
      );
      expect(
        scanSupportsVision('https://other.example', 'deepseek-flash'),
        false,
      );
      await expectLater(
        prepareAiImage(Uint8List.fromList([1, 2, 3])),
        throwsStateError,
      );
    },
  );
}
