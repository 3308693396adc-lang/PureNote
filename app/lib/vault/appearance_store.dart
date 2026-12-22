import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../model/visual_identity.dart';
import '../util/hash.dart';
import 'vault_fs.dart';
import 'library_tree.dart';
import 'vault_changes.dart';

class _WriteQueue {
  Future<void> tail = Future<void>.value();
}

class AppearanceStore {
  AppearanceStore(this.fs, {this.onChanged});
  final VaultFs fs;
  final void Function(String book)? onChanged;
  final _covers = <String, Future<Uint8List>>{};
  static final _queues = Expando<_WriteQueue>();
  static String indexPath(String book) =>
      libraryJoin(book, '.recording/appearance.json');
  static bool isIndexPath(String path) =>
      path == '.recording/appearance.json' ||
      path.endsWith('/.recording/appearance.json');
  static String bookOfIndex(String path) => path == '.recording/appearance.json'
      ? ''
      : path.substring(0, path.length - '/.recording/appearance.json'.length);

  Future<T> _serial<T>(Future<T> Function() action) {
    final queue = _queues[fs] ??= _WriteQueue();
    final next = queue.tail.then((_) => action());
    queue.tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<AppearanceIndex> read(String book) async {
    final path = indexPath(book);
    if (!await fs.exists(path)) return AppearanceIndex.empty();
    try {
      return AppearanceIndex.parse(jsonDecode(await fs.readString(path)));
    } on FormatException {
      rethrow;
    } on TypeError {
      throw const FormatException(
        "Icon metadata is damaged. Original was not overwritten.",
      );
    }
  }

  Future<VisualIdentity> book(String name) async {
    try {
      return (await read(name)).book;
    } catch (_) {
      return const VisualIdentity(unavailable: true);
    }
  }

  Future<VisualIdentity> entry(String relative) async {
    final (book, name) = splitEntry(relative);
    try {
      return (await read(book)).entry(name);
    } catch (_) {
      return const VisualIdentity(unavailable: true);
    }
  }

  static (String, String) splitEntry(String relative) {
    final parts = normalizeVaultRelative(relative).split('/');
    if (parts.any((p) => p.isEmpty || p.startsWith('.'))) {
      throw ArgumentError("Invalid Note path");
    }
    return (libraryParent(relative), parts.last);
  }

  Future<Uint8List> coverBytes(String book, String relative) async {
    final key = libraryJoin(book, relative);
    if (_covers[key] case final cached?) return cached;
    if (_covers.length >= 64) _covers.remove(_covers.keys.first);
    final next = _readCover(book, relative);
    _covers[key] = next;
    try {
      return await next;
    } catch (_) {
      _covers.remove(key);
      rethrow;
    }
  }

  Future<Uint8List> _readCover(String book, String relative) async {
    if (!VisualIdentity.coverPattern.hasMatch(relative)) {
      throw const FormatException("Unsafe cover reference");
    }
    final bytes = Uint8List.fromList(
      await fs.readBytes(libraryJoin(book, relative)),
    );
    validateCover(bytes);
    if (!relative.endsWith('${sha256Bytes(bytes)}.png')) {
      throw const FormatException("Cover file checksum failed");
    }
    return bytes;
  }

  static void validateCover(Uint8List bytes) {
    const magic = [137, 80, 78, 71, 13, 10, 26, 10];
    if (bytes.length < 24 ||
        bytes.length > 2 * 1024 * 1024 ||
        Iterable<int>.generate(8).any((i) => bytes[i] != magic[i])) {
      throw const FormatException("Cover must be a PNG within the size limit");
    }
    final data = ByteData.sublistView(bytes);
    final width = data.getUint32(16);
    final height = data.getUint32(20);
    if (width < 1 || width > 1024 || height != width) {
      throw const FormatException("Cover must be a square thumbnail");
    }
  }

  Future<VisualIdentity> _materialize(String book, VisualChoice choice) async {
    VisualIdentity.fromJson(choice.identity.toJson());
    final data = choice.pngBytes;
    if (data == null) {
      VisualIdentity.fromJson(choice.identity.toJson());
      return choice.identity;
    }
    validateCover(data);
    final relative = '.recording/covers/${sha256Bytes(data)}.png';
    // A content-addressed local copy never depends on the gallery source URI.
    await fs.writeBytesAtomic(libraryJoin(book, relative), data);
    return VisualIdentity(
      icon: choice.identity.icon,
      color: choice.identity.color,
      cover: relative,
    );
  }

  Future<bool> _write(
    String book,
    AppearanceIndex previous,
    Map<String, dynamic> raw,
  ) async {
    if (jsonEncode(previous.raw) == jsonEncode(raw)) return false;
    await fs.writeStringAtomic(indexPath(book), jsonEncode(raw));
    if (onChanged == null) VaultChanges.bump(fs);
    onChanged?.call(book);
    return true;
  }

  Future<void> saveBook(String book, VisualChoice choice) => _serial(() async {
    final old = await read(book);
    final identity = await _materialize(book, choice);
    await _write(book, old, {...old.raw, 'book': identity.toJson()});
  });
  Future<void> saveEntry(String relative, VisualChoice choice) =>
      _serial(() async {
        final (book, name) = splitEntry(relative);
        final old = await read(book);
        final identity = await _materialize(book, choice);
        final entries = old.entries;
        if (identity.isDefault) {
          entries.remove(name);
        } else {
          entries[name] = identity.toJson();
        }
        await _write(book, old, {...old.raw, 'entries': entries});
      });

  /// Used for managed rename/move. Copies the cover before changing its index;
  /// neither an original image nor an unreferenced cover is automatically deleted.
  Future<void> moveEntry(String from, String to) => _serial(() async {
    if (from == to) return;
    final (sourceBook, sourceName) = splitEntry(from);
    final (targetBook, targetName) = splitEntry(to);
    final source = await read(sourceBook);
    final raw = source.entries[sourceName];
    if (raw == null) return;
    final identity = VisualIdentity.fromJson(raw);
    if (sourceBook == targetBook) {
      final entries = source.entries..remove(sourceName);
      entries[targetName] = raw;
      await _write(sourceBook, source, {...source.raw, 'entries': entries});
    } else {
      final target = await read(targetBook);
      if (identity.cover != null) {
        final data = await coverBytes(sourceBook, identity.cover!);
        await fs.writeBytesAtomic(
          libraryJoin(targetBook, identity.cover!),
          data,
        );
      }
      final entries = target.entries..[targetName] = raw;
      await _write(targetBook, target, {...target.raw, 'entries': entries});
      final remaining = source.entries..remove(sourceName);
      await _write(sourceBook, source, {...source.raw, 'entries': remaining});
    }
  });

  /// Restore is additive to existing metadata, remapping record names when the
  /// backup service has restored a conflict as a sibling file.
  Future<bool> applyRestore(
    String book, {
    VisualIdentity? bookIdentity,
    required Map<String, VisualIdentity> entries,
  }) => _serial(() async {
    final old = await read(book);
    final merged = old.entries;
    for (final item in entries.entries) {
      if (item.value.isDefault) {
        merged.remove(item.key);
      } else {
        merged[item.key] = item.value.toJson();
      }
    }
    return _write(book, old, {
      ...old.raw,
      if (bookIdentity != null) 'book': bookIdentity.toJson(),
      'entries': merged,
    });
  });
}
