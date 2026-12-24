import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../util/ids.dart';
import '../vault/directory_vault_fs.dart';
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
      await _serveVaultFile(request, response, relative);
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

  Future<void> _serveVaultFile(
    HttpRequest request,
    HttpResponse response,
    String relative,
  ) async {
    final contentType = _type(relative);
    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    final isHead = request.method.toUpperCase() == 'HEAD';

    final localFs = fs;
    if (localFs is DirectoryVaultFs) {
      final file = File(localFs.resolve(relative));
      if (!await file.exists()) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      final total = await file.length();
      response.headers
        ..contentType = contentType
        ..set(HttpHeaders.acceptRangesHeader, 'bytes');
      if (rangeHeader != null && total > 0) {
        final range = _parseByteRange(rangeHeader, total);
        if (range == null) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
          await response.close();
          return;
        }
        final length = range.$2 - range.$1 + 1;
        response.statusCode = HttpStatus.partialContent;
        response.headers
          ..contentLength = length
          ..set(
            HttpHeaders.contentRangeHeader,
            'bytes ${range.$1}-${range.$2}/$total',
          );
        if (!isHead) {
          await response.addStream(file.openRead(range.$1, range.$2 + 1));
        }
        await response.close();
        return;
      }
      response.headers.contentLength = total;
      if (!isHead) {
        await response.addStream(file.openRead());
      }
      await response.close();
      return;
    }

    final bytes = await fs.readBytes(relative);
    final total = bytes.length;
    response.headers
      ..contentType = contentType
      ..set(HttpHeaders.acceptRangesHeader, 'bytes');
    if (rangeHeader != null && total > 0) {
      final range = _parseByteRange(rangeHeader, total);
      if (range == null) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
        await response.close();
        return;
      }
      final slice = bytes.sublist(range.$1, range.$2 + 1);
      response.statusCode = HttpStatus.partialContent;
      response.headers
        ..contentLength = slice.length
        ..set(
          HttpHeaders.contentRangeHeader,
          'bytes ${range.$1}-${range.$2}/$total',
        );
      if (!isHead) {
        response.add(slice);
      }
      await response.close();
      return;
    }
    response.headers.contentLength = total;
    if (!isHead) {
      response.add(bytes);
    }
    await response.close();
  }

  static (int, int)? _parseByteRange(String header, int total) {
    final trimmed = header.trim();
    if (!trimmed.toLowerCase().startsWith('bytes=')) return null;
    final firstRange = trimmed.substring(6).split(',').first.trim();
    final dash = firstRange.indexOf('-');
    if (dash < 0) return null;
    final startText = firstRange.substring(0, dash).trim();
    final endText = firstRange.substring(dash + 1).trim();
    int start;
    int end;
    if (startText.isEmpty) {
      final suffix = int.tryParse(endText);
      if (suffix == null || suffix <= 0) return null;
      start = suffix >= total ? 0 : total - suffix;
      end = total - 1;
    } else {
      final parsedStart = int.tryParse(startText);
      if (parsedStart == null || parsedStart < 0 || parsedStart >= total) {
        return null;
      }
      start = parsedStart;
      if (endText.isEmpty) {
        end = total - 1;
      } else {
        final parsedEnd = int.tryParse(endText);
        if (parsedEnd == null || parsedEnd < start) return null;
        end = parsedEnd >= total ? total - 1 : parsedEnd;
      }
    }
    return (start, end);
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
      'mp4' || 'm4v' => ContentType('video', 'mp4'),
      'webm' => ContentType('video', 'webm'),
      'mov' => ContentType('video', 'quicktime'),
      'mkv' => ContentType('video', 'x-matroska'),
      'avi' => ContentType('video', 'x-msvideo'),
      'ogv' => ContentType('video', 'ogg'),
      _ => ContentType.binary,
    };
  }
}
