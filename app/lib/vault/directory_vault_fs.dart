import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'vault_fs.dart';

/// Exclusive hold on a knowledge-build lock file. Release it when the build
/// finishes, including when the build fails. The operating system drops the
/// lock if this process is killed.
class HeldLock {
  HeldLock(this._file);

  final RandomAccessFile _file;

  Future<void> release() async {
    try {
      _file.unlockSync();
    } catch (_) {}
    try {
      _file.closeSync();
    } catch (_) {}
  }
}

class DirectoryVaultFs implements VaultFs {
  DirectoryVaultFs(
    this.root, {
    Future<void> Function(Duration)? delay,
  }) : _delay = delay ?? Future<void>.delayed;

  final Directory root;
  final Future<void> Function(Duration) _delay;
  final _tails = <String, Future<void>>{};
  var _partSerial = 0;

  @override
  String get label => root.path;

  String resolve(String relative) {
    final normalized = normalizeVaultRelative(relative);
    final full = p.normalize(p.join(root.path, normalized));
    final rootNorm = p.normalize(root.path);
    if (full != rootNorm && !full.startsWith('$rootNorm${p.separator}')) {
      throw ArgumentError("Invalid path");
    }
    return full;
  }

  @override
  Future<bool> exists(String relative) {
    final path = resolve(relative);
    return FileSystemEntity.type(
      path,
      followLinks: false,
    ).then((type) => type != FileSystemEntityType.notFound);
  }

  @override
  Future<List<VaultNode>> list(String relative) async {
    final dir = Directory(relative.isEmpty ? root.path : resolve(relative));
    if (!await dir.exists()) return const [];
    final nodes = <VaultNode>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is Link) continue;
      final stat = await entity.stat();
      final isDir = entity is Directory;
      nodes.add(
        VaultNode(
          name: p.basename(entity.path),
          isDirectory: isDir,
          modified: stat.modified,
          size: isDir ? null : stat.size,
        ),
      );
    }
    return nodes;
  }

  @override
  Future<String> readString(String relative) =>
      File(resolve(relative)).readAsString();

  @override
  Future<List<int>> readBytes(String relative) =>
      File(resolve(relative)).readAsBytes();

  @override
  Future<void> writeStringAtomic(String relative, String data) =>
      _atomic(relative, (file) => file.writeAsString(data, flush: true));

  @override
  Future<void> writeBytesAtomic(String relative, List<int> data) =>
      _atomic(relative, (file) => file.writeAsBytes(data, flush: true));

  /// Non-blocking lock for one knowledge build. A second process gets null
  /// instead of writing the same package at the same time.
  Future<HeldLock?> tryAcquire(String relative) async {
    final path = resolve(relative);
    await Directory(p.dirname(path)).create(recursive: true);
    final file = await _lockFile(path);
    RandomAccessFile? handle;
    try {
      handle = await file.open(mode: FileMode.write);
      // lockSync returns immediately. The async lock can stall under the
      // widget-test binding, which left chat saves unfinished.
      handle.lockSync(FileLock.exclusive);
      return HeldLock(handle);
    } catch (error) {
      await handle?.close();
      if (_transientFileLock(error)) return null;
      rethrow;
    }
  }

  Future<T> _serialized<T>(String key, Future<T> Function() action) {
    final previous = _tails[key] ?? Future<void>.value();
    final result = previous.catchError((Object _) {}).then((_) => action());
    final tail = result.then((_) {}, onError: (Object _) {});
    _tails[key] = tail;
    tail.whenComplete(() {
      if (identical(_tails[key], tail)) _tails.remove(key);
    });
    return result;
  }

  Future<void> _atomic(
    String relative,
    Future<void> Function(File file) write,
  ) async {
    final path = resolve(relative);
    await _serialized(path, () => _atomicUnlocked(path, write));
  }

  Future<void> _atomicUnlocked(
    String path,
    Future<void> Function(File file) write,
  ) async {
    await Directory(p.dirname(path)).create(recursive: true);
    final lockFile = await _lockFile(path);
    final handle = await _acquireWriteLock(lockFile);
    final serial = ++_partSerial;
    final tmp = File(
      '${p.dirname(path)}${p.separator}.${p.basename(path)}.part-$pid-$serial.tmp',
    );
    var committed = false;
    try {
      await write(tmp);
      if (path.endsWith('.json')) {
        final stat = await tmp.stat();
        if (stat.type == FileSystemEntityType.notFound || stat.size == 0) {
          throw StateError('Refusing to replace $path with an empty file.');
        }
      }
      await _replaceWithRetry(tmp, File(path));
      committed = true;
    } finally {
      if (committed) {
        try {
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
      }
      try {
        handle.unlockSync();
      } catch (_) {}
      try {
        handle.closeSync();
      } catch (_) {}
    }
  }

  Future<RandomAccessFile> _acquireWriteLock(File lockFile) async {
    Object? last;
    final handle = await _openRetry(lockFile);
    try {
      for (var attempt = 0; attempt < 6; attempt++) {
        try {
          handle.lockSync(FileLock.exclusive);
          return handle;
        } catch (error) {
          if (_unsupportedFileLock(error)) {
            // Some Android FUSE/external filesystems do not support POSIX flock;
            // in-process _serialized() still orders writes safely.
            return handle;
          }
          last = error;
          if (!_transientFileLock(error) || attempt == 5) break;
          await _delay(Duration(milliseconds: 40 * (1 << attempt)));
        }
      }
    } catch (error) {
      last = error;
    }
    await handle.close();
    throw last ?? StateError('Could not lock ${lockFile.path}');
  }

  Future<RandomAccessFile> _openRetry(File file) async {
    Object? last;
    for (var attempt = 0; attempt < 6; attempt++) {
      try {
        return await file.open(mode: FileMode.write);
      } catch (error) {
        last = error;
        if (!_transientFileLock(error) || attempt == 5) rethrow;
        await _delay(Duration(milliseconds: 40 * (1 << attempt)));
      }
    }
    throw last ?? StateError('Could not open ${file.path}');
  }

  Future<void> _replaceWithRetry(File tmp, File target) async {
    Object? last;
    for (var attempt = 0; attempt < 6; attempt++) {
      try {
        await _replaceOnce(tmp, target);
        return;
      } catch (error) {
        last = error;
        if (!_transientFileLock(error) || attempt == 5) break;
        await _delay(Duration(milliseconds: 40 * (1 << attempt)));
      }
    }
    Error.throwWithStackTrace(
      last ?? StateError('Could not replace ${target.path}'),
      StackTrace.current,
    );
  }

  Future<void> _replaceOnce(File tmp, File target) async {
    final bak = File('${target.path}.bak');
    final corrupt = File('${target.path}.corrupt');
    if (await target.exists()) {
      final targetOk = await _payloadLooksOk(target);
      if (!targetOk && await _payloadLooksOk(bak)) {
        if (await corrupt.exists()) await corrupt.delete();
        await target.rename(corrupt.path);
      } else {
        if (await bak.exists()) await bak.delete();
        await target.rename(bak.path);
      }
    }
    try {
      await tmp.rename(target.path);
    } catch (error) {
      if (!await target.exists() && await bak.exists()) {
        try {
          await bak.rename(target.path);
        } catch (_) {}
      }
      rethrow;
    }
    final keepBak = target.path.contains('${p.separator}.jobs${p.separator}') &&
        target.path.endsWith('.json');
    if (!keepBak && await bak.exists()) {
      try {
        await bak.delete();
      } catch (_) {}
    }
  }

  @override
  Future<void> delete(String relative) async {
    final path = resolve(relative);
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.directory) {
      await Directory(path).delete(recursive: true);
    } else if (type == FileSystemEntityType.file) {
      await File(path).delete();
    }
  }

  @override
  Future<void> move(String from, String to) async {
    final source = resolve(from);
    final dest = resolve(to);
    await Directory(p.dirname(dest)).create(recursive: true);
    if (await FileSystemEntity.type(dest, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw StateError("Destination already exists");
    }
    final type = await FileSystemEntity.type(source, followLinks: false);
    if (type == FileSystemEntityType.directory) {
      await Directory(source).rename(dest);
    } else if (type == FileSystemEntityType.file) {
      await File(source).rename(dest);
    } else {
      throw StateError("File not found");
    }
  }

  @override
  Future<void> ensureDir(String relative) =>
      Directory(relative.isEmpty ? root.path : resolve(relative))
          .create(recursive: true);

  static bool _skipRecoverySubtree(String relPath, String dirName) {
    if (dirName == 'assets') return true;
    return relPath == '.recording/kb' ||
        relPath == '.recording/knowledge' ||
        relPath == '.recording/trash' ||
        relPath == '.recording/locks' ||
        relPath == '.recording/cache' ||
        relPath == '.recording/originals' ||
        relPath == '.recording/knowledge/originals' ||
        relPath == '.recording/knowledge/index' ||
        relPath == '.recording/recordings/audio';
  }

  Future<void> _collectRecoveryCandidates(
    Directory current,
    String relPrefix,
    List<File> tmps,
    List<File> baks,
  ) async {
    await for (final entity in current.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (entity is File) {
        if (name.endsWith('.tmp')) {
          tmps.add(entity);
        } else if (name.endsWith('.bak')) {
          baks.add(entity);
        }
      } else if (entity is Directory) {
        final childRel = relPrefix.isEmpty ? name : '$relPrefix/$name';
        if (_skipRecoverySubtree(childRel, name)) continue;
        await _collectRecoveryCandidates(entity, childRel, tmps, baks);
      }
    }
  }

  /// Recovers interrupted atomic write artifacts (`.tmp` / `.bak`) for a single
  /// file without recursively walking unrelated sibling directories (e.g. caches
  /// or models inside `ApplicationSupportDirectory`).
  Future<void> recoverFile(String relative) async {
    final targetPath = resolve(relative);
    final dir = Directory(p.dirname(targetPath));
    if (!await dir.exists()) return;
    final normTarget = p.normalize(targetPath);
    final bakPath = '$normTarget.bak';
    final tmps = <File>[];
    File? bakFile;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final normEntity = p.normalize(entity.path);
      if (normEntity == bakPath) {
        bakFile = entity;
      } else if (normEntity.endsWith('.tmp')) {
        final mapped = _tmpTarget(normEntity);
        if (mapped != null && p.normalize(mapped) == normTarget) {
          tmps.add(entity);
        }
      }
    }
    for (final entity in tmps) {
      await _recoverTmp(entity);
    }
    if (bakFile != null) {
      final target = File(normTarget);
      if (!await target.exists() && await _payloadOk(bakFile)) {
        try {
          await bakFile.rename(target.path);
        } on FileSystemException catch (error) {
          if (!_transientFileLock(error)) rethrow;
        }
      }
    }
  }

  @override
  Future<void> recoverInterruptedWrites() async {
    if (!await root.exists()) return;
    final tmps = <File>[];
    final baks = <File>[];
    await _collectRecoveryCandidates(root, '', tmps, baks);
    for (final entity in tmps) {
      await _recoverTmp(entity);
    }
    for (final entity in baks) {
      final target = File(entity.path.substring(0, entity.path.length - 4));
      if (await target.exists()) continue;
      if (await _payloadOk(entity)) {
        try {
          await entity.rename(target.path);
        } on FileSystemException catch (error) {
          if (!_transientFileLock(error)) rethrow;
        }
      }
    }
  }

  Future<File> _lockFile(String targetPath) async {
    final dir = Directory(p.join(root.path, '.recording', 'locks'));
    await dir.create(recursive: true);
    final name = sha256.convert(utf8.encode(p.normalize(targetPath))).toString();
    return File(p.join(dir.path, '$name.lock'));
  }

  Future<void> _recoverTmp(File tmp) async {
    final targetPath = _tmpTarget(tmp.path);
    if (targetPath == null) return;
    final target = File(targetPath);
    final bak = File('$targetPath.bak');
    final corrupt = File('$targetPath.corrupt');
    final tmpOk = await _payloadOk(tmp);
    final targetOk = await target.exists() && await _payloadOk(target);
    try {
      if (targetOk) {
        if (!tmpOk) await tmp.delete();
        return;
      }
      if (tmpOk) {
        if (await target.exists()) {
          if (await corrupt.exists()) await corrupt.delete();
          await target.rename(corrupt.path);
        }
        await tmp.rename(target.path);
        return;
      }
      if (!await target.exists() && await bak.exists() && await _payloadOk(bak)) {
        await bak.rename(target.path);
      }
    } on FileSystemException catch (error) {
      if (_transientFileLock(error)) return;
      rethrow;
    }
  }
}

String? _tmpTarget(String path) {
  final name = p.basename(path);
  final part = RegExp(r'^\.(.+)\.part-\d+-\d+\.tmp$').firstMatch(name);
  if (part != null) return p.join(p.dirname(path), part.group(1)!);
  if (name.endsWith('.tmp') && !name.contains('.part-')) {
    return path.substring(0, path.length - 4);
  }
  return null;
}

const int _kBackgroundJsonDecodeThresholdBytes = 512 * 1024;
const int _kQuickJsonEdgeBytes = 64;

Future<bool> _payloadLooksOk(File file) async {
  if (!file.path.endsWith('.json')) {
    final stat = await file.stat();
    return stat.type != FileSystemEntityType.notFound && stat.size > 0;
  }
  RandomAccessFile? raf;
  try {
    raf = await file.open(mode: FileMode.read);
    final len = await raf.length();
    if (len <= 0) return false;
    final headLen = len < _kQuickJsonEdgeBytes ? len : _kQuickJsonEdgeBytes;
    final headBytes = await raf.read(headLen);
    final headTrimmed = _stripBomAndTrimLeft(
      utf8.decode(headBytes, allowMalformed: true),
    );
    if (headTrimmed.isEmpty) return false;
    final first = headTrimmed.codeUnitAt(0);
    if (first != 0x7B && first != 0x5B) return false;

    final List<int> tailBytes;
    if (len <= _kQuickJsonEdgeBytes) {
      tailBytes = headBytes;
    } else {
      await raf.setPosition(len - _kQuickJsonEdgeBytes);
      tailBytes = await raf.read(_kQuickJsonEdgeBytes);
    }
    final tailTrimmed = _stripBomAndTrimRight(
      utf8.decode(tailBytes, allowMalformed: true),
    );
    if (tailTrimmed.isEmpty) return false;
    final last = tailTrimmed.codeUnitAt(tailTrimmed.length - 1);
    return last == 0x7D || last == 0x5D;
  } catch (error) {
    if (_transientFileLock(error)) rethrow;
    return false;
  } finally {
    try {
      await raf?.close();
    } catch (_) {}
  }
}

String _stripBomAndTrimLeft(String text) {
  var start = 0;
  while (start < text.length) {
    final code = text.codeUnitAt(start);
    if (code == 0xFEFF ||
        code == 0x20 ||
        code == 0x09 ||
        code == 0x0A ||
        code == 0x0D) {
      start++;
    } else {
      break;
    }
  }
  return start == 0 ? text : text.substring(start);
}

String _stripBomAndTrimRight(String text) {
  var end = text.length;
  while (end > 0) {
    final code = text.codeUnitAt(end - 1);
    if (code == 0xFEFF ||
        code == 0x20 ||
        code == 0x09 ||
        code == 0x0A ||
        code == 0x0D) {
      end--;
    } else {
      break;
    }
  }
  return end == text.length ? text : text.substring(0, end);
}

bool _isValidJsonContainer(String text) {
  try {
    final value = jsonDecode(text);
    return value is Map || value is List;
  } catch (_) {
    return false;
  }
}

Future<bool> _payloadOk(File file) async {
  try {
    if (!await file.exists()) return false;
    final len = await file.length();
    if (len <= 0) return false;
    if (!file.path.endsWith('.json')) return true;
    final text = await file.readAsString();
    if (len > _kBackgroundJsonDecodeThresholdBytes) {
      try {
        return await Isolate.run(() => _isValidJsonContainer(text));
      } catch (_) {
        return _isValidJsonContainer(text);
      }
    }
    return _isValidJsonContainer(text);
  } catch (_) {
    return false;
  }
}

bool _unsupportedFileLock(Object error) {
  if (error is! FileSystemException) return false;
  final code = error.osError?.errorCode;
  // Linux/Android errno: ENOLCK(37), ENOSYS(38), EOPNOTSUPP(95), EINVAL(22)
  if (!Platform.isWindows &&
      (code == 37 || code == 38 || code == 95 || code == 22)) {
    return true;
  }
  final message = '${error.message} ${error.osError?.message ?? ''}'.toLowerCase();
  return message.contains('operation not supported') ||
      message.contains('function not implemented') ||
      message.contains('no locks available');
}

bool _transientFileLock(Object error) {
  if (error is! FileSystemException) return false;
  final code = error.osError?.errorCode;
  if (code == 32 || code == 33 || code == 5) return true;
  final message = '${error.message} ${error.osError?.message ?? ''}'.toLowerCase();
  return message.contains('being used') ||
      message.contains('another process') ||
      message.contains('cannot open file') ||
      message.contains('access is denied') ||
      message.contains('另一个程序');
}
