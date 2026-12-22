// Internal acceptance entry only. Public releases use lib/main.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:path_provider/path_provider.dart';

import 'package:recording/main.dart' as production;
import 'package:recording/scan/scan_service.dart';

Future<void> main() async {
  await production.main();
  final frames = <Map<String, int>>[];
  SchedulerBinding.instance.addTimingsCallback((values) {
    for (final f in values) {
      frames.add({
        'ui_us': f.buildDuration.inMicroseconds,
        'raster_us': f.rasterDuration.inMicroseconds,
        'total_us': f.totalSpan.inMicroseconds,
      });
    }
    if (frames.length > 8000) frames.removeRange(0, frames.length - 8000);
  });
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 39731);
  await for (final request in server) {
    request.response.headers.contentType = ContentType.json;
    try {
      if (request.uri.path == '/ocr') {
        final name = request.uri.queryParameters['name'] ?? '';
        if (!RegExp(r'^scan-qa-[a-z]+\.jpg$').hasMatch(name)) {
          throw ArgumentError('Fixture only');
        }
        final path =
            '${(await getTemporaryDirectory()).path}/recording-scans/$name';
        final watch = Stopwatch()..start();
        final result = await ScanService().recognize(
          ScanImage(path, 1500, 1000),
          latin: request.uri.queryParameters['latin'] == 'true',
        );
        request.response.write(
          jsonEncode({
            'text': result.text,
            'engine': result.engine,
            'latency_ms': watch.elapsedMilliseconds,
          }),
        );
      } else if (request.uri.path == '/reset') {
        frames.clear();
        request.response.write('{"reset":true}');
      } else if (request.uri.path == '/frames') {
        request.response.write(jsonEncode({'frames': frames}));
      } else {
        throw ArgumentError('Unknown route');
      }
    } catch (_) {
      request.response.statusCode = 500;
      request.response.write('{"error":"acceptance request failed"}');
    }
    await request.response.close();
  }
}
