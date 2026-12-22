import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../util/ids.dart';
import '../vault/directory_vault_fs.dart';
import '../vault/saf_vault_fs.dart';
import '../vault/vault_fs.dart';

/// PDFs stay file-backed, including transfers across Android's SAF bridge.
/// Byte-array fallback is deliberately unavailable: it can kill Android's VM.
Future<void> copyPdfToVault(VaultFs fs, String relative, File source) async {
  if (fs is DirectoryVaultFs) {
    final target = File(fs.resolve(relative));
    await target.parent.create(recursive: true);
    await source.openRead().pipe(target.openWrite());
  } else if (fs is SafVaultFs) {
    await fs.copyPdfFromLocal(relative, source.path);
  } else {
    throw const FileSystemException(
      "This vault does not support PDF file transfer. Grant folder access again.",
    );
  }
}

/// A local file view of a vault PDF.
///
/// For a directory vault this is the user's original file and is never
/// deleted. For Android SAF it is a private temporary copy whose lifetime is
/// exactly this object's: it is registered as live until [dispose], and only
/// files inside the app's own temporary PDF directory can ever be deleted.
class LocalPdfFile {
  LocalPdfFile(this.file, {this.temporary = false}) {
    if (temporary) _livePdfCopies.add(p.normalize(file.absolute.path));
  }
  final File file;
  final bool temporary;
  bool _disposed = false;

  Future<void> dispose() async {
    if (!temporary || _disposed) return;
    final path = p.normalize(file.absolute.path);
    final root = _managedRoot;
    // Defence in depth: a "temporary" flag on a path outside the managed
    // directory (for example a user's original PDF) never leads to deletion.
    if (root == null || !p.isWithin(root, path)) {
      _disposed = true;
      _livePdfCopies.remove(path);
      return;
    }
    if (await file.exists()) await file.delete();
    _disposed = true;
    _livePdfCopies.remove(path);
  }
}

/// Temporary PDF copies that are still in use by this process.
final _livePdfCopies = <String>{};
String? _managedRoot;

/// Paths of temporary PDF copies currently in use (diagnostics and tests).
Set<String> get liveTemporaryPdfCopies => Set.unmodifiable(_livePdfCopies);

Future<Directory> pdfTemporaryDirectory() async {
  final dir = Directory(
    p.join((await getTemporaryDirectory()).path, 'recording-pdfs'),
  );
  await dir.create(recursive: true);
  _managedRoot = p.normalize(dir.absolute.path);
  return dir;
}

/// Our own temporary PDF names: `<id>.pdf` from [localPdfFromVault] and
/// `import-<micros>.pdf` from imports. Anything else is never touched.
final _managedName = RegExp(r'^(?:[A-Za-z0-9_-]{8,64}|import-\d{6,20})\.pdf$');

/// Removes temporary PDF copies left behind by a crash or a killed process.
///
/// Only regular files directly inside the managed `recording-pdfs` directory
/// with one of our generated names are candidates; files in use by this
/// process and files modified within [minAge] (possibly in use by another
/// running instance) are kept. User vault files are never inside this
/// directory, so they cannot be affected. Returns the number deleted.
Future<int> sweepStaleTemporaryPdfs({
  Duration minAge = const Duration(hours: 6),
  Directory? directory,
  DateTime? now,
}) async {
  final dir = directory ?? await pdfTemporaryDirectory();
  if (directory != null) _managedRoot = p.normalize(dir.absolute.path);
  if (!await dir.exists()) return 0;
  final clock = now ?? DateTime.now();
  var deleted = 0;
  await for (final entity in dir.list(followLinks: false)) {
    if (entity is! File) continue;
    final path = p.normalize(entity.absolute.path);
    if (!_managedName.hasMatch(p.basename(path))) continue;
    if (_livePdfCopies.contains(path)) continue;
    try {
      final modified = await entity.lastModified();
      if (clock.difference(modified) < minAge) continue;
      await entity.delete();
      deleted++;
    } catch (_) {
      // Locked or already gone: leave it for the next start.
    }
  }
  return deleted;
}

Future<LocalPdfFile> localPdfFromVault(VaultFs fs, String relative) async {
  if (fs is DirectoryVaultFs) return LocalPdfFile(File(fs.resolve(relative)));
  if (fs is! SafVaultFs) {
    throw StateError("Unable to access PDF. Grant vault folder access again.");
  }
  final file = File(
    p.join((await pdfTemporaryDirectory()).path, '${newId()}.pdf'),
  );
  try {
    await fs.copyPdfToLocal(relative, file.path);
    return LocalPdfFile(file, temporary: true);
  } catch (_) {
    if (await file.exists()) await file.delete();
    rethrow;
  }
}
