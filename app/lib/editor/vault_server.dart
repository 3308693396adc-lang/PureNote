import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../util/ids.dart';
import '../vault/vault_fs.dart';

class VaultServer {
  VaultServer(this.fs);

  VaultFs fs;
  HttpServer? _server;
  final String token = newId().replaceAll('-', '');
  int port = 0;
  final _assets = <String, Future<ByteData>>{};
  Future<void> warmEditor() async {
    await Future.wait([
      for (final p in ['assets/editor/index.html', 'assets/editor/editor.js'])
        _assets.putIfAbsent(p, () => rootBundle.load(p)),
    ]);
  }

  String get origin => 'http://127.0.0.1:$port';

  Future<void> start() async {
    if (_server != null) return;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    port = _server!.port;
    _server!.listen(
      (request) {
        unawaited(_handle(request).catchError((Object _) {}));
      },
      onError: (_, _) {},
      onDone: () {
        _server = null;
      },
    );
  }

  Future<void> ensureRunning() async {
    if (_server != null) return;
    await start();
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  String assetUrl(String relative, {String theme = 'light'}) {
    final encoded = relative.split('/').map(Uri.encodeComponent).join('/');
    return '$origin/vault/$token/$encoded';
  }

  String editorUrl(String theme) => '$origin/editor/index.html?theme=$theme';

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      final path = request.uri.path;
      if (path == '/editor/index.html') {
        await _sendAsset(
          response,
          'assets/editor/index.html',
          ContentType.html,
        );
        return;
      }
      if (path == '/editor/editor.js') {
        await _sendAsset(
          response,
          'assets/editor/editor.js',
          ContentType('text', 'javascript', charset: 'utf-8'),
        );
        return;
      }
      final prefix = '/vault/$token/';
      if (!path.startsWith(prefix)) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      final relative = Uri.decodeFull(path.substring(prefix.length));
      final bytes = await fs.readBytes(relative);
      response.headers.contentType = _type(relative);
      response.add(bytes);
      await response.close();
    } catch (_) {
      // Never rethrow if headers were already sent or the WebView closed the
      // loopback socket mid-transfer (e.g. while backgrounding on Android).
      try {
        response.statusCode = HttpStatus.notFound;
      } catch (_) {}
      try {
        await response.close();
      } catch (_) {}
    }
  }

  Future<void> _sendAsset(
    HttpResponse response,
    String asset,
    ContentType type,
  ) async {
    final data = await _assets.putIfAbsent(asset, () => rootBundle.load(asset));
    response.headers.contentType = type;
    response.add(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
    await response.close();
  }

  ContentType _type(String relative) {
    final ext = relative.split('.').last.toLowerCase();
    return switch (ext) {
      'png' => ContentType('image', 'png'),
      'jpg' || 'jpeg' => ContentType('image', 'jpeg'),
      'gif' => ContentType('image', 'gif'),
      'webp' => ContentType('image', 'webp'),
      'bmp' => ContentType('image', 'bmp'),
      'pdf' => ContentType('application', 'pdf'),
      _ => ContentType.binary,
    };
  }
}
