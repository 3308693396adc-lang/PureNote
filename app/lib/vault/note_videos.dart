import 'dart:io';

import 'package:path/path.dart' as p;

import '../util/ids.dart';
import 'directory_vault_fs.dart';
import 'vault_fs.dart';

const int maxNoteVideoBytes = 200 * 1024 * 1024;

const Set<String> supportedVideoExtensions = {
  'mp4',
  'webm',
  'mov',
  'm4v',
  'mkv',
  'avi',
  'ogv',
};

/// Returns true when [path] points to a supported video file extension.
bool isVideoAssetPath(String path) {
  final clean = path.split('?').first.split('#').first.trim().toLowerCase();
  final dot = clean.lastIndexOf('.');
  if (dot < 0 || dot == clean.length - 1) return false;
  return supportedVideoExtensions.contains(clean.substring(dot + 1));
}

/// Resolves a normalized video extension from file name, MIME type, or header bytes.
String videoExtension({
  String? fileName,
  String? mimeType,
  List<int>? bytes,
}) {
  if (fileName != null && fileName.trim().isNotEmpty) {
    final clean = fileName.trim().toLowerCase();
    final dot = clean.lastIndexOf('.');
    if (dot >= 0 && dot < clean.length - 1) {
      final ext = clean.substring(dot + 1);
      if (supportedVideoExtensions.contains(ext)) return ext;
    }
  }
  if (mimeType != null && mimeType.trim().isNotEmpty) {
    final lower = mimeType.toLowerCase().split(';').first.trim();
    switch (lower) {
      case 'video/mp4':
        return 'mp4';
      case 'video/webm':
        return 'webm';
      case 'video/quicktime':
        return 'mov';
      case 'video/x-m4v':
        return 'm4v';
      case 'video/x-matroska':
        return 'mkv';
      case 'video/x-msvideo':
        return 'avi';
      case 'video/ogg':
        return 'ogv';
    }
  }
  if (bytes != null && bytes.length >= 12) {
    // ISO Base Media File Format (MP4 / MOV / M4V): bytes 4..8 == 'ftyp'
    if (bytes[4] == 0x66 &&
        bytes[5] == 0x74 &&
        bytes[6] == 0x79 &&
        bytes[7] == 0x70) {
      final brand = String.fromCharCodes(bytes.sublist(8, 12)).toLowerCase();
      if (brand.startsWith('qt')) return 'mov';
      if (brand.startsWith('m4v')) return 'm4v';
      return 'mp4';
    }
    // Matroska / WebM EBML header: 0x1A 0x45 0xDF 0xA3
    if (bytes[0] == 0x1a &&
        bytes[1] == 0x45 &&
        bytes[2] == 0xdf &&
        bytes[3] == 0xa3) {
      return 'webm';
    }
    // AVI RIFF....AVI
    if (bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x41 &&
        bytes[9] == 0x56 &&
        bytes[10] == 0x49) {
      return 'avi';
    }
    // OggS
    if (bytes[0] == 0x4f &&
        bytes[1] == 0x67 &&
        bytes[2] == 0x67 &&
        bytes[3] == 0x53) {
      return 'ogv';
    }
  }
  throw StateError('Choose a valid MP4, WebM, MOV, M4V, MKV or AVI video.');
}

/// Stable vault attachment store for Note embedded videos.
/// Shares `assets/<uuid>.<ext>` under the notebook so sync, backup and trash
/// work identically without any schema migration.
class NoteVideos {
  const NoteVideos(this.fs, this.book);

  final VaultFs fs;
  final String book;

  String resolve(String source) {
    final relative = normalizeVaultRelative(source);
    if (!relative.startsWith('assets/') ||
        relative.contains(':') ||
        relative.split('/').length != 2 ||
        relative.endsWith('/')) {
      throw ArgumentError('Invalid video attachment');
    }
    if (book.isEmpty) return relative;
    final cleanBook = normalizeVaultRelative(book);
    return normalizeVaultRelative('$cleanBook/$relative');
  }

  Future<String> addBytes(
    List<int> bytes, {
    String? fileName,
    String? mimeType,
  }) async {
    if (bytes.isEmpty || bytes.length > maxNoteVideoBytes) {
      throw StateError('Choose a valid video under 200 MB.');
    }
    final ext = videoExtension(
      fileName: fileName,
      mimeType: mimeType,
      bytes: bytes,
    );
    final relative = 'assets/${newId()}.$ext';
    await fs.writeBytesAtomic(resolve(relative), bytes);
    return relative;
  }

  Future<String> addFromFile(String filePath, {String? mimeType}) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw StateError('Unable to read the selected video.');
    }
    final length = await file.length();
    if (length <= 0 || length > maxNoteVideoBytes) {
      throw StateError('Choose a valid video under 200 MB.');
    }
    List<int>? header;
    try {
      final raf = await file.open();
      try {
        header = await raf.read(length < 16 ? length : 16);
      } finally {
        await raf.close();
      }
    } catch (_) {
      header = null;
    }
    final ext = videoExtension(
      fileName: p.basename(filePath),
      mimeType: mimeType,
      bytes: header,
    );
    final relative = 'assets/${newId()}.$ext';
    final targetRel = resolve(relative);

    final vaultFs = fs;
    if (vaultFs is DirectoryVaultFs) {
      final dest = File(vaultFs.resolve(targetRel));
      await dest.parent.create(recursive: true);
      final tmp = File('${dest.path}.${newId()}.tmp');
      try {
        await file.copy(tmp.path);
        if (await dest.exists()) {
          await dest.delete();
        }
        await tmp.rename(dest.path);
      } catch (_) {
        try {
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
        rethrow;
      }
      return relative;
    }

    final bytes = await file.readAsBytes();
    await fs.writeBytesAtomic(targetRel, bytes);
    return relative;
  }
}
