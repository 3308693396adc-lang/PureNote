import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../vault/vault_fs.dart';
import '../vault/appearance_store.dart';
import '../model/visual_identity.dart';
import '../util/hash.dart';
import '../util/ids.dart';
import '../calendar/calendar_event.dart';
import '../calendar/calendar_store.dart';
import '../mindmap/mindmap_models.dart';
import '../mindmap/mindmap_store.dart';
import '../vault/library_tree.dart';
import '../vault/vault_changes.dart';

enum RestoreMode { merge, replace, skip }

class BackupPreview {
  const BackupPreview({required this.files, required this.notebooks});

  final List<String> files;
  final List<String> notebooks;
  int get calendarEvents => files.where(CalendarStore.isEventPath).length;
  int get mindMaps => files.where(MindMapStore.isMapPath).length;
}

class BackupService {
  const BackupService();

  Future<Uint8List> exportVault(VaultFs fs, {String? prefix}) async {
    if (await fs.exists(LibraryTree.journal)) {
      throw StateError(
        "A pending move must be recovered before creating a consistent backup",
      );
    }
    final beforeTree = await fs.exists(LibraryTree.path)
        ? await fs.readString(LibraryTree.path)
        : null;
    final archive = Archive();
    if (prefix != null && prefix.isNotEmpty) {
      archive.addFile(ArchiveFile('$prefix/', 0, <int>[])..isFile = false);
    }
    await _walk(fs, prefix ?? '', (relative, bytes) async {
      final entry = ArchiveFile(relative, bytes.length, bytes);
      if (relative.endsWith('/')) entry.isFile = false;
      archive.addFile(entry);
    });
    if (prefix != null && beforeTree != null) {
      final tree = LibraryTree.decode(beforeTree);
      final nodes = Map<String, dynamic>.from(tree['nodes'] as Map)
        ..removeWhere(
          (p, _) =>
              p != prefix &&
              !p.startsWith('$prefix/') &&
              !prefix.startsWith('$p/'),
        );
      final ids = nodes.values.toSet();
      final order = <String, dynamic>{};
      for (final e in (tree['order'] as Map).entries) {
        final values = (e.value as List).where(ids.contains).toList();
        if (values.isNotEmpty) order[e.key as String] = values;
      }
      final text = utf8.encode(
        jsonEncode({
          ...tree,
          'nodes': nodes,
          'order': order,
          'bookStars': (tree['bookStars'] as List).where(ids.contains).toList(),
        }),
      );
      archive.addFile(ArchiveFile(LibraryTree.path, text.length, text));
    }
    if (prefix != null &&
        prefix.isNotEmpty &&
        await fs.exists(MindMapStore.directory)) {
      final snap = await MindMapStore(fs).load(includeTrashed: true);
      for (final map in snap.maps) {
        if (map.bookPath == prefix || map.bookPath.startsWith('$prefix/')) {
          final mapPath = MindMapStore.path(map.id);
          if (await fs.exists(mapPath)) {
            final mapBytes = await fs.readBytes(mapPath);
            archive.addFile(
              ArchiveFile(mapPath, mapBytes.length, mapBytes),
            );
          }
        }
      }
    }
    final afterTree = await fs.exists(LibraryTree.path)
        ? await fs.readString(LibraryTree.path)
        : null;
    if (beforeTree != afterTree || await fs.exists(LibraryTree.journal)) {
      throw StateError(
        "Books changed during export. Retry to obtain a complete snapshot.",
      );
    }
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  Future<BackupPreview> inspect(Uint8List bytes) async {
    final files = _safeEntries(bytes);
    final notebooks =
        files
            .map((file) => file.split('/').first)
            .where((name) => !name.startsWith('.'))
            .toSet()
            .toList()
          ..sort();
    return BackupPreview(files: files, notebooks: notebooks);
  }

  Future<int> restore(VaultFs fs, Uint8List bytes, RestoreMode mode) async {
    try {
      return await _restore(fs, bytes, mode);
    } finally {
      VaultChanges.bump(fs);
    }
  }

  Future<int> _restore(VaultFs fs, Uint8List bytes, RestoreMode mode) async {
    if (await fs.exists(LibraryTree.journal)) {
      throw StateError("Recover the pending move before restoring a backup");
    }
    // Validate the entire archive before writing any file.
    _safeEntries(bytes);
    final archive = ZipDecoder().decodeBytes(bytes);
    final visualIndexes = <String, AppearanceIndex>{};
    final existingBooks = <String, bool>{};
    final visuals = AppearanceStore(fs);
    final calendarEvents = <String, CalendarEvent>{};
    final mindMaps = <String, MindMapDocument>{};
    final hierarchy = LibraryTree(fs);
    await hierarchy.load();
    Map<String, dynamic>? incomingTree;
    final restoredPaths = <String, String>{};
    // Parse optional indexes and validate content-addressed covers before any
    // writes. Backups made by previous versions have neither and still work.
    for (final file in archive.files.where((file) => file.isFile)) {
      final name = _clean(file.name);
      if (name == null) continue;
      final data = Uint8List.fromList(file.content as List<int>);
      if (name == LibraryTree.path) {
        incomingTree = LibraryTree.decode(utf8.decode(data));
      }
      if (CalendarStore.isEventPath(name)) {
        calendarEvents[name] = CalendarStore.decodeFile(
          name,
          utf8.decode(data),
        );
        if (mode != RestoreMode.skip && await fs.exists(name)) {
          CalendarStore.decodeFile(name, await fs.readString(name));
        }
      }
      if (MindMapStore.isMapPath(name)) {
        mindMaps[name] = MindMapStore.decodeFile(name, utf8.decode(data));
        if (mode != RestoreMode.skip && await fs.exists(name)) {
          MindMapStore.decodeFile(name, await fs.readString(name));
        }
      }
      if (AppearanceStore.isIndexPath(name)) {
        final book = AppearanceStore.bookOfIndex(name);
        visualIndexes[book] = AppearanceIndex.parse(
          jsonDecode(utf8.decode(data)),
        );
        existingBooks[book] = await fs.exists(book);
        await visuals.read(book);
      }
      if (RegExp(r'(^|/)\.recording/covers/[a-f0-9]{64}\.png$')
          .hasMatch(name)) {
        AppearanceStore.validateCover(data);
        if (!name.endsWith('${sha256Bytes(data)}.png')) {
          throw const FormatException(
            "Backup cover checksum failed. Nothing was restored.",
          );
        }
      }
    }
    final restoredEntries = <String, Map<String, VisualIdentity>>{};
    var written = 0;
    // Empty Books are actual folders, not disposable UI state.
    for (final file in archive.files.where((f) => !f.isFile)) {
      final raw = file.name.replaceAll(RegExp(r'/+$'), '');
      final dir = _clean(raw);
      if (dir == null) throw const FormatException("Unsafe backup folder path");
      await fs.ensureDir(dir);
    }
    for (final file in archive.files) {
      if (!file.isFile) continue;
      final name = _clean(file.name);
      if (name == null) continue;
      if (AppearanceStore.isIndexPath(name)) continue;
      if (name == LibraryTree.path ||
          name == LibraryTree.journal ||
          name.startsWith('.recording/cache/')) {
        continue;
      }
      final data = _scrub(name, Uint8List.fromList(file.content as List<int>));
      final exists = await fs.exists(name);
      if (exists && mode == RestoreMode.skip) {
        restoredPaths[name] = name;
        continue;
      }
      final calendarEvent = calendarEvents[name];
      final mindMap = mindMaps[name];
      if (mindMap != null) {
        if (exists && mode == RestoreMode.merge) {
          if (_same(Uint8List.fromList(await fs.readBytes(name)), data)) {
            continue;
          }
          var id = newId();
          while (await fs.exists(MindMapStore.path(id))) {
            id = newId();
          }
          await fs.writeStringAtomic(
            MindMapStore.path(id),
            mindMap.copyWith(id: id).encode(),
          );
        } else {
          await fs.writeBytesAtomic(name, data);
        }
        written++;
        continue;
      }
      if (calendarEvent != null) {
        if (exists && mode == RestoreMode.merge) {
          if (_same(Uint8List.fromList(await fs.readBytes(name)), data)) {
            continue;
          }
          var id = newId();
          while (await fs.exists(CalendarStore.path(id))) {
            id = newId();
          }
          await fs.writeStringAtomic(
            CalendarStore.path(id),
            calendarEvent.copyWith(id: id).encode(),
          );
        } else {
          await fs.writeBytesAtomic(name, data);
        }
        written++;
        continue;
      }
      var target = name;
      if (exists && mode == RestoreMode.merge) {
        final current = Uint8List.fromList(await fs.readBytes(name));
        if (_same(current, data)) {
          restoredPaths[name] = name;
          continue;
        }
        target = await _sibling(fs, name);
      }
      await fs.writeBytesAtomic(target, data);
      restoredPaths[name] = target;
      final parent = libraryParent(name);
      if (visualIndexes.containsKey(parent) &&
          !libraryName(name).startsWith('.')) {
        (restoredEntries[parent] ??= {})[libraryName(target)] =
            visualIndexes[parent]!.entry(libraryName(name));
      }
      written++;
    }
    for (final entry in visualIndexes.entries) {
      if (await visuals.applyRestore(
        entry.key,
        bookIdentity:
            mode == RestoreMode.replace || existingBooks[entry.key] == false
            ? entry.value.book
            : null,
        entries: restoredEntries[entry.key] ?? const {},
      )) {
        written++;
      }
    }
    if (incomingTree != null) {
      final originalOrder = hierarchy.order;
      final sourceNodes = Map<String, dynamic>.from(
        incomingTree['nodes'] as Map,
      );
      final remap = <String, String>{};
      for (final e in sourceNodes.entries) {
        final destination = restoredPaths[e.key] ?? e.key;
        if (await fs.exists(destination)) {
          remap[e.value as String] = hierarchy.id(
            destination,
            preferred: e.value as String,
          );
        }
      }
      final merged = hierarchy.order;
      for (final e in (incomingTree['order'] as Map).entries) {
        final incoming = (e.value as List)
            .where((id) => remap.containsKey(id))
            .map((id) => remap[id]!)
            .toList();
        final current = ((originalOrder[e.key] as List?) ?? const [])
            .cast<String>();
        merged[e.key] = mode == RestoreMode.replace
            ? [...incoming, ...current.where((v) => !incoming.contains(v))]
            : [...current, ...incoming.where((v) => !current.contains(v))];
      }
      final stars = hierarchy.bookStars;
      stars.addAll(
        (incomingTree['bookStars'] as List)
            .where((id) => remap.containsKey(id))
            .map((id) => remap[id]!),
      );
      hierarchy.raw = {
        ...hierarchy.raw,
        'order': merged,
        'bookStars': stars.toList(),
      };
      hierarchy.dirty = true;
      await hierarchy.save();
    }
    return written;
  }

  List<String> _safeEntries(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    for (final dir in archive.files.where((f) => !f.isFile)) {
      if (_clean(dir.name.replaceAll(RegExp(r'/+$'), '')) == null) {
        throw const FormatException("Unsafe backup folder path");
      }
    }
    final files = archive.files
        .where((file) => file.isFile)
        .map((file) => _clean(file.name))
        .whereType<String>()
        .toList();
    final names = <String>{};
    for (final file in files) {
      if (!names.add(file.toLowerCase())) {
        throw const FormatException(
          "Backup contains duplicate file names. Restore stopped.",
        );
      }
    }
    return files;
  }

  Future<void> _walk(
    VaultFs fs,
    String relative,
    Future<void> Function(String relative, List<int> bytes) add,
  ) async {
    final nodes = await fs.list(relative);
    for (final node in nodes) {
      if (node.name.startsWith(r'~$') ||
          node.name.endsWith('.tmp') ||
          node.name.endsWith('.bak')) {
        continue;
      }
      final child = relative.isEmpty ? node.name : '$relative/${node.name}';
      if (child == '.recording/cache') continue;
      if (node.isDirectory) {
        final directory = ArchiveFile('$child/', 0, <int>[])..isFile = false;
        // Directory callbacks use an empty marker handled by exportVault below.
        await add(directory.name, const []);
        await _walk(fs, child, add);
      } else {
        await add(
          child,
          _scrub(child, Uint8List.fromList(await fs.readBytes(child))),
        );
      }
    }
  }

  String? _clean(String raw) {
    final name = raw.replaceAll('\\', '/');
    if (name.startsWith('/') || name.contains(':') || name.contains('\u0000')) {
      return null;
    }
    final parts = name.split('/');
    if (parts.isEmpty ||
        parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
      return null;
    }
    return parts.join('/');
  }

  Uint8List _scrub(String name, Uint8List data) {
    if (name != '.recording/settings.json') return data;
    try {
      final json = jsonDecode(utf8.decode(data));
      if (json is Map<String, dynamic>) {
        json.remove('apiKey');
        json.remove('deepseekApiKey');
        json.remove('geminiApiKey');
        json.remove('gemini_api_key');
        json.remove('googleApiKey');
        json.remove('token');
        return Uint8List.fromList(utf8.encode(jsonEncode(json)));
      }
    } on Object {
      return data;
    }
    return data;
  }

  bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<String> _sibling(VaultFs fs, String name) async {
    final slash = name.lastIndexOf('/');
    final parent = slash < 0 ? '' : name.substring(0, slash);
    final file = slash < 0 ? name : name.substring(slash + 1);
    final dot = file.lastIndexOf('.');
    final base = dot > 0 ? file.substring(0, dot) : file;
    final ext = dot > 0 ? file.substring(dot) : '';
    var index = 2;
    while (true) {
      final candidateName =
          "$base (Restored${index == 2 ? '' : ' $index'})$ext";
      final relative = parent.isEmpty
          ? candidateName
          : '$parent/$candidateName';
      if (!await fs.exists(relative)) return relative;
      index++;
    }
  }
}
