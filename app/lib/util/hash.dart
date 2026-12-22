import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const int _kBackgroundHashThresholdBytes = 1024 * 1024;

String sha256Text(String value) => sha256.convert(utf8.encode(value)).toString();

String sha256Bytes(List<int> bytes) => sha256.convert(bytes).toString();

/// Hashes [bytes] on a background isolate when larger than 1 MB to avoid
/// blocking the UI thread; smaller payloads are hashed synchronously.
Future<String> sha256BytesBackground(Uint8List bytes) async {
  if (bytes.length <= _kBackgroundHashThresholdBytes) {
    return sha256Bytes(bytes);
  }
  try {
    return await Isolate.run(() => sha256Bytes(bytes));
  } catch (_) {
    return sha256Bytes(bytes);
  }
}

Future<String> sha256File(String path) async =>
    (await sha256.bind(File(path).openRead()).first).toString();

/// Hashes large files on a pure-Dart background isolate (free of `dart:ui`
/// transitive imports) and falls back cleanly if isolate spawning is restricted.
Future<String> sha256FileBackground(String path) async {
  try {
    return await Isolate.run(() => sha256File(path));
  } catch (_) {
    return sha256File(path);
  }
}
