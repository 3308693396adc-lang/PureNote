import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'vault_fs.dart';

class SafLocation {
  const SafLocation({required this.uri, required this.label});

  final String uri;
  final String label;
}

class SafBridge {
  const SafBridge({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel;

  static const _defaultChannel = MethodChannel('app.recording/saf');

  final MethodChannel _channel;

  Future<SafLocation?> pick() async {
    final raw = await _invoke<dynamic>('pick');
    if (raw == null) return null;
    final map = Map<String, dynamic>.from(raw as Map);
    final uri = map['uri'] as String? ?? '';
    if (uri.isEmpty) return null;
    return SafLocation(
      uri: uri,
      label: (map['label'] as String?)?.trim().isNotEmpty == true
          ? map['label'] as String
          : "Selected folder",
    );
  }

  Future<String> status(String uri) async {
    final value = await _invoke<String>('status', {'uri': uri});
    return value ?? 'missing';
  }

  /// Drops the persisted grant only. Does not delete files in the folder.
  Future<void> release(String uri) => _invoke<void>('release', {'uri': uri});

  Future<T?> _invokeRaw<T>(String method, [Map<String, Object?>? args]) =>
      _channel.invokeMethod<T>(method, args);

  Future<T?> _invoke<T>(String method, [Map<String, Object?>? args]) async {
    try {
      return await _invokeRaw<T>(method, args);
    } on PlatformException catch (error) {
      throw VaultAccessException(
        error.message ?? "Unable to access the selected folder",
      );
    }
  }
}

class SafVaultFs implements VaultFs {
  SafVaultFs({
    required this.uri,
    required this.labelText,
    SafBridge? bridge,
    this.inlineTransferThresholdBytes = defaultInlineTransferThresholdBytes,
  }) : _bridge = bridge ?? const SafBridge();

  /// Payloads above 2 MB stream through an isolated app-cache transfer file
  /// with a fixed 64 KB buffer on Android, eliminating JVM heap spikes and
  /// `StandardMethodCodec` `OutOfMemoryError` (`saf_oom`).
  static const int defaultInlineTransferThresholdBytes = 2 * 1024 * 1024;

  final String uri;
  final String labelText;
  final SafBridge _bridge;
  final int inlineTransferThresholdBytes;

  @override
  String get label => labelText.isEmpty ? "Selected folder" : labelText;

  Map<String, Object?> _args(
    String relative, {
    Uint8List? bytes,
    String? target,
  }) {
    final normalizedTarget = target == null
        ? null
        : normalizeVaultRelative(target);
    return {
      'uri': uri,
      'relative': normalizeVaultRelative(relative),
      'bytes': ?bytes,
      'target': ?normalizedTarget,
    };
  }

  Future<T?> _call<T>(
    String method,
    String relative, {
    Uint8List? bytes,
    String? target,
  }) {
    return _bridge._invoke<T>(
      method,
      _args(relative, bytes: bytes, target: target),
    );
  }

  @override
  Future<bool> exists(String relative) async =>
      await _call<bool>('exists', relative) ?? false;

  @override
  Future<List<VaultNode>> list(String relative) async {
    final raw = await _call<List<dynamic>>('list', relative) ?? const [];
    return raw
        .map((item) {
          final map = Map<String, dynamic>.from(item as Map);
          final isDir = map['isDirectory'] == true;
          return VaultNode(
            name: map['name'] as String? ?? '',
            isDirectory: isDir,
            modified: DateTime.fromMillisecondsSinceEpoch(
              (map['modified'] as num?)?.toInt() ?? 0,
            ),
            size: isDir ? null : (map['size'] as num?)?.toInt(),
          );
        })
        .where((node) => node.name.isNotEmpty)
        .toList();
  }

  Uint8List _coerceBytes(dynamic raw) {
    if (raw is Uint8List) return raw;
    if (raw is List) return Uint8List.fromList(raw.cast<int>());
    throw VaultAccessException("Unable to read file");
  }

  Future<Uint8List> _readAndDeleteTempFile(String path) async {
    if (path.isEmpty) {
      throw VaultAccessException("Unable to read file");
    }
    final file = File(path);
    try {
      return await file.readAsBytes();
    } finally {
      try {
        if (await file.exists()) {
          await file.delete();
        }
      } catch (_) {
        // Stale files are also swept on the Android side.
      }
    }
  }

  Future<Uint8List> _readViaTemp(String relative) async {
    final path = await _call<String>('readToTemp', relative);
    return _readAndDeleteTempFile(path ?? '');
  }

  Future<void> _writeViaTemp(String relative, Uint8List payload) async {
    final tempPath = await _bridge._invoke<String>('prepareWriteTemp');
    if (tempPath == null || tempPath.isEmpty) {
      throw VaultAccessException("Unable to prepare temporary transfer file");
    }
    final file = File(tempPath);
    try {
      await file.writeAsBytes(payload, flush: true);
      await _bridge._invoke<void>('writeFromTemp', {
        ..._args(relative),
        'path': tempPath,
      });
    } finally {
      try {
        if (await file.exists()) {
          await file.delete();
        }
      } catch (_) {
        // Android side also removes the staging file in finally.
      }
    }
  }

  @override
  Future<List<int>> readBytes(String relative) async {
    try {
      final smart = await _bridge._invokeRaw<dynamic>('readSmart', {
        ..._args(relative),
        'inlineLimitBytes': inlineTransferThresholdBytes,
      });
      if (smart is Map) {
        final mode = smart['mode'];
        if (mode == 'file') {
          final path = smart['path'] as String? ?? '';
          return await _readAndDeleteTempFile(path);
        }
        if (mode == 'bytes') {
          return _coerceBytes(smart['bytes']);
        }
      }
      if (smart != null) {
        return _coerceBytes(smart);
      }
    } on MissingPluginException {
      // Fall through to legacy `read` handler (e.g. unit mocks).
    } on PlatformException catch (error) {
      if (error.code == 'saf_oom') {
        try {
          return await _readViaTemp(relative);
        } on MissingPluginException {
          throw VaultAccessException(
            error.message ?? "Unable to access the selected folder",
          );
        }
      }
      throw VaultAccessException(
        error.message ?? "Unable to access the selected folder",
      );
    }

    try {
      final raw = await _bridge._invokeRaw<dynamic>('read', _args(relative));
      return _coerceBytes(raw);
    } on PlatformException catch (error) {
      if (error.code == 'saf_oom') {
        try {
          return await _readViaTemp(relative);
        } on MissingPluginException {
          throw VaultAccessException(
            error.message ?? "Unable to access the selected folder",
          );
        }
      }
      throw VaultAccessException(
        error.message ?? "Unable to access the selected folder",
      );
    }
  }

  @override
  Future<String> readString(String relative) async =>
      utf8.decode(await readBytes(relative));

  @override
  Future<void> writeBytesAtomic(String relative, List<int> data) async {
    final payload = data is Uint8List ? data : Uint8List.fromList(data);
    if (payload.length > inlineTransferThresholdBytes) {
      try {
        await _writeViaTemp(relative, payload);
        return;
      } on MissingPluginException {
        // Fall back to direct `write` when running against legacy mocks.
      }
    }
    try {
      await _bridge._invokeRaw<void>(
        'write',
        _args(relative, bytes: payload),
      );
    } on PlatformException catch (error) {
      if (error.code == 'saf_oom') {
        try {
          await _writeViaTemp(relative, payload);
          return;
        } on MissingPluginException {
          throw VaultAccessException(
            error.message ?? "Unable to access the selected folder",
          );
        }
      }
      throw VaultAccessException(
        error.message ?? "Unable to access the selected folder",
      );
    }
  }

  @override
  Future<void> writeStringAtomic(String relative, String data) =>
      writeBytesAtomic(relative, utf8.encode(data));

  @override
  Future<void> delete(String relative) => _call<void>('delete', relative);

  @override
  Future<void> move(String from, String to) =>
      _call<void>('move', from, target: to);

  @override
  Future<void> ensureDir(String relative) => _call<void>('ensureDir', relative);

  @override
  Future<void> recoverInterruptedWrites() => _call<void>('recover', '');

  Future<void> copyPdfFromLocal(String relative, String path) => _bridge
      ._invoke<void>('copyPdfFromLocal', {..._args(relative), 'path': path});

  Future<void> copyPdfToLocal(String relative, String path) => _bridge
      ._invoke<void>('copyPdfToLocal', {..._args(relative), 'path': path});

  Future<void> openExternal(String relative) => _call<void>('open', relative);

  /// Fast-path batch creation inside a newly created staging directory so
  /// publishing multi-hundred-chapter knowledge bases does not incur thousands
  /// of per-file SAF queries.
  Future<void> writeStagingBatch(
    String stagingRoot,
    Map<String, String> files,
  ) async {
    if (files.isEmpty) return;
    final normalizedRoot = normalizeVaultRelative(stagingRoot);
    final payload = <Map<String, Object>>[
      for (final entry in files.entries)
        {
          'path': normalizeVaultRelative(entry.key),
          'bytes': Uint8List.fromList(utf8.encode(entry.value)),
        },
    ];
    await _bridge._invoke<void>('writeNewBatch', {
      'uri': uri,
      'relative': normalizedRoot,
      'files': payload,
    });
  }
}

/// Used when a previously chosen folder can no longer be opened.
/// Reads and writes fail so notes are not silently created somewhere else.
class UnavailableVaultFs implements VaultFs {
  UnavailableVaultFs(this.reason, {this.labelText = ''});

  final String reason;
  final String labelText;

  @override
  String get label => labelText;

  VaultAccessException get _error => VaultAccessException(reason);

  @override
  Future<bool> exists(String relative) async => throw _error;

  @override
  Future<List<VaultNode>> list(String relative) async => throw _error;

  @override
  Future<String> readString(String relative) async => throw _error;

  @override
  Future<List<int>> readBytes(String relative) async => throw _error;

  @override
  Future<void> writeStringAtomic(String relative, String data) async =>
      throw _error;

  @override
  Future<void> writeBytesAtomic(String relative, List<int> data) async =>
      throw _error;

  @override
  Future<void> delete(String relative) async => throw _error;

  @override
  Future<void> move(String from, String to) async => throw _error;

  @override
  Future<void> ensureDir(String relative) async => throw _error;

  @override
  Future<void> recoverInterruptedWrites() async {}
}
