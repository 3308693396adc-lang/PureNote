import 'dart:io';
import 'dart:ffi';

import 'package:flutter/services.dart';
import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win;

import '../vault/directory_vault_fs.dart';
import '../vault/saf_vault_fs.dart';
import '../vault/vault_fs.dart';

Future<void> openVaultEntry(VaultFs fs, String relative) async {
  if (fs is DirectoryVaultFs) {
    await openExternal(fs.resolve(relative));
    return;
  }
  if (fs is SafVaultFs) {
    await fs.openExternal(relative);
    return;
  }
  throw VaultAccessException("This storage location cannot be opened by a system app");
}

Future<void> openExternal(String path) async {
  if (Platform.isWindows) {
    final operation = 'open'.toNativeUtf16();
    final file = path.toNativeUtf16();
    try {
      final result = win.ShellExecute(
        0,
        operation,
        file,
        nullptr,
        nullptr,
        win.SW_SHOWNORMAL,
      );
      if (result <= 32) throw FileSystemException("Unable to open file in a system app", path);
    } finally {
      malloc.free(operation);
      malloc.free(file);
    }
    return;
  }
  if (Platform.isAndroid) {
    await const MethodChannel('app.recording/system')
        .invokeMethod<void>('open', {'path': path});
    return;
  }
  throw UnsupportedError("External opening is unavailable on this system");
}
