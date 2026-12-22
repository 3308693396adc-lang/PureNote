import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'dpapi.dart';

class SecretStore {
  static const keyName = 'deepseek_api_key';
  static const _channel = MethodChannel('app.recording/secrets');
  static const _testIsolation = bool.fromEnvironment(
    'RECORDING_TEST_ISOLATE_SECRETS',
  );

  Future<String?> read() async {
    if (!kReleaseMode && _testIsolation) return null;
    if (Platform.isAndroid) {
      final value = await _channel.invokeMethod<String>('read');
      if (value == null || value.isEmpty) return null;
      return value;
    }
    if (Platform.isWindows) {
      final file = await _windowsFile();
      if (!await file.exists()) return null;
      final text = utf8.decode(unprotectData(await file.readAsBytes()));
      return text.isEmpty ? null : text;
    }
    throw UnsupportedError("Secure storage is unavailable on this system");
  }

  Future<void> write(String? value) async {
    if (!kReleaseMode && _testIsolation) {
      throw UnsupportedError('Secure storage is isolated for this test run');
    }
    final trimmed = value?.trim() ?? '';
    if (Platform.isAndroid) {
      await _channel.invokeMethod<void>('write', {'value': trimmed});
      return;
    }
    if (Platform.isWindows) {
      final file = await _windowsFile();
      if (trimmed.isEmpty) {
        if (await file.exists()) await file.delete();
        return;
      }
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(protectData(utf8.encode(trimmed)), flush: true);
      await tmp.rename(file.path);
      return;
    }
    throw UnsupportedError("Secure storage is unavailable on this system");
  }

  Future<File> _windowsFile() async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'deepseek.key'));
  }
}
