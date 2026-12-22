import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'dpapi.dart';

class SecretStore {
  static const keyName = 'deepseek_api_key';
  static const deepseekSlot = 'deepseek';
  static const geminiSlot = 'gemini';
  static const _channel = MethodChannel('app.recording/secrets');
  static const _testIsolation = bool.fromEnvironment(
    'RECORDING_TEST_ISOLATE_SECRETS',
  );

  Future<String?> read() => _readSlot(deepseekSlot);

  Future<void> write(String? value) => _writeSlot(deepseekSlot, value);

  Future<String?> readGeminiKey() {
    // Legacy test subclasses override only read()/write() for DeepSeek.
    // Never leak host DPAPI/KeyStore secrets into such isolated tests.
    if (runtimeType != SecretStore) return Future.value(null);
    return _readSlot(geminiSlot);
  }

  Future<void> writeGeminiKey(String? value) {
    if (runtimeType != SecretStore) return Future.value();
    return _writeSlot(geminiSlot, value);
  }

  Future<String?> _readSlot(String slot) async {
    if (!kReleaseMode && _testIsolation) return null;
    if (Platform.isAndroid) {
      final value = slot == deepseekSlot
          ? await _channel.invokeMethod<String>('read')
          : await _channel.invokeMethod<String>('read', {'slot': slot});
      if (value == null || value.isEmpty) return null;
      return value;
    }
    if (Platform.isWindows) {
      final file = await _windowsFile(slot);
      if (!await file.exists()) return null;
      final text = utf8.decode(unprotectData(await file.readAsBytes()));
      return text.isEmpty ? null : text;
    }
    throw UnsupportedError("Secure storage is unavailable on this system");
  }

  Future<void> _writeSlot(String slot, String? value) async {
    if (!kReleaseMode && _testIsolation) {
      throw UnsupportedError('Secure storage is isolated for this test run');
    }
    final trimmed = value?.trim() ?? '';
    if (Platform.isAndroid) {
      final args = <String, Object>{'value': trimmed};
      if (slot != deepseekSlot) {
        args['slot'] = slot;
      }
      await _channel.invokeMethod<void>('write', args);
      return;
    }
    if (Platform.isWindows) {
      final file = await _windowsFile(slot);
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

  Future<File> _windowsFile(String slot) async {
    final dir = await getApplicationSupportDirectory();
    final name = slot == geminiSlot ? 'gemini.key' : 'deepseek.key';
    return File(p.join(dir.path, name));
  }
}
