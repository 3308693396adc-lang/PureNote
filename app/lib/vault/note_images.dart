import 'dart:typed_data';

import '../util/ids.dart';
import 'vault_fs.dart';

String imageExtension(List<int> bytes) {
  if (bytes.length >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50) return 'png';
  if (bytes.length >= 3 && bytes[0] == 0xff && bytes[1] == 0xd8) return 'jpg';
  if (bytes.length >= 6 && String.fromCharCodes(bytes.take(3)) == 'GIF') {
    return 'gif';
  }
  if (bytes.length >= 12 &&
      String.fromCharCodes(bytes.skip(8).take(4)) == 'WEBP') {
    return 'webp';
  }
  if (bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4d) return 'bmp';
  throw StateError('Choose a JPEG, PNG, GIF, WebP or BMP image.');
}

/// Paths are the existing stable attachment IDs. No schema change or migration.
class NoteImages {
  const NoteImages(this.fs, this.book);
  final VaultFs fs;
  final String book;

  String resolve(String source) {
    final relative = normalizeVaultRelative(source);
    if (!relative.startsWith('assets/') ||
        relative.contains(':') ||
        relative.split('/').length != 2 ||
        relative.endsWith('/')) {
      throw ArgumentError('Invalid image attachment');
    }
    if (book.isEmpty) return relative;
    final cleanBook = normalizeVaultRelative(book);
    return normalizeVaultRelative('$cleanBook/$relative');
  }

  Future<String> add(List<int> bytes, {List<int>? original}) async {
    if (bytes.isEmpty || bytes.length > 50 * 1024 * 1024) {
      throw StateError('Choose a valid image under 50 MB');
    }
    final id = newId();
    final relative = 'assets/$id.${imageExtension(bytes)}';
    // An edited image may be redacted: only the visible copy is used by AI.
    // Retain the original separately for lossless preservation and backup.
    if (original != null) {
      await fs.writeBytesAtomic(
        resolve('assets/$id-original.${imageExtension(original)}'),
        original,
      );
    }
    await fs.writeBytesAtomic(resolve(relative), bytes);
    return relative;
  }

  Future<Uint8List> read(String source) async =>
      Uint8List.fromList(await fs.readBytes(resolve(source)));

  // Removing a block is an editor transaction only. Never delete vault bytes:
  // another note, undo history, trash or a backup may still reference them.
}
