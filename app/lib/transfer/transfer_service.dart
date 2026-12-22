import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../release_info.dart';
import '../util/hash.dart';
import '../util/ids.dart';
import '../vault/library_tree.dart';
import '../vault/vault_fs.dart';
import 'transfer_models.dart';

/// Scoped, versioned ZIP export/import with checksums and a transactional
/// restore. Exports never include API keys, tokens, caches or the trash.
///
/// The restore pipeline is: validate everything → write into a staging area →
/// back up files that would be replaced → move staged files into the vault.
/// Any failure rolls every move back, so a broken ZIP cannot leave a half
/// restored vault behind.
class TransferService {
  TransferService(this.fs, {this.appVersion = releaseVersion, String? platform})
    : platform = platform ?? _currentPlatform();

  final VaultFs fs;
  final String appVersion;
  final String platform;

  static const stagingRoot = '.recording/restore-staging';
  static const _maxFiles = 20000;
  static const _maxFileBytes = 512 * 1024 * 1024;
  static const _maxTotalBytes = 2 * 1024 * 1024 * 1024;

  static String _currentPlatform() {
    if (Platform.isAndroid) return 'android';
    if (Platform.isWindows) return 'windows';
    if (Platform.isIOS) return 'ios';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isLinux) return 'linux';
    return 'unknown';
  }

  // ---------------------------------------------------------------------------
  // Export
  // ---------------------------------------------------------------------------

  Future<Uint8List> exportNote(String notePath) async {
    final path = _vaultPath(notePath);
    if (!await fs.exists(path)) {
      throw StateError(
        "This Note does not exist. It may have been moved or deleted.",
      );
    }
    final files = <String, List<int>>{};
    final dirs = <String>{};
    await _addFile(files, path);
    final nodes = _nodes(await _readHierarchy());
    final noteId = nodes[path];
    if (noteId != null) {
      await _addIfExists(files, '.recording/pdf/$noteId.json');
    }
    await _addAnnotations(files, await _noteTexts(files), noteIds: {?noteId});
    await _addHierarchy(files, [path]);
    return _pack(
      kind: 'note',
      root: {'notePath': path},
      files: files,
      dirs: dirs,
    );
  }

  Future<Uint8List> exportBook(String bookPath) async {
    final root = _vaultPath(bookPath);
    if (root.isEmpty || !await fs.exists(root)) {
      throw StateError(
        "This Book does not exist. It may have been moved or deleted.",
      );
    }
    final files = <String, List<int>>{};
    final dirs = <String>{};
    await _collectInto(root, files, dirs);
    final tree = await _readHierarchy();
    final nodes = _nodes(tree);
    await _addBookSidecars(files, dirs, root, nodes);
    await _addHierarchy(files, [root]);
    return _pack(
      kind: 'book',
      root: {'bookPath': root},
      files: files,
      dirs: dirs,
    );
  }

  Future<Uint8List> exportProject(String projectId) async {
    final id = projectId.trim();
    if (!_validId(id)) throw StateError("Invalid project ID");
    final projectDir = '.recording/projects/$id';
    if (!await fs.exists('$projectDir/project.json')) {
      throw StateError("This AI project does not exist");
    }
    final files = <String, List<int>>{};
    final dirs = <String>{};
    await _collectInto(projectDir, files, dirs);
    final project = await _readJson('$projectDir/project.json');
    final folders = _projectFolders(project);
    final books = <String>[];
    final tree = await _readHierarchy();
    final nodes = _nodes(tree);
    for (final folder in folders) {
      final path = folder['bookPath'];
      if (path is! String || path.isEmpty || books.contains(path)) continue;
      if (!await fs.exists(path)) continue;
      books.add(path);
      await _collectInto(path, files, dirs);
      await _addBookSidecars(files, dirs, path, nodes);
    }
    await _addHierarchy(files, books);
    return _pack(
      kind: 'project',
      root: {
        'projectId': id,
        'projectTitle': project?['name'] is String
            ? project!['name']
            : "AI Project",
        'books': books,
      },
      files: files,
      dirs: dirs,
    );
  }

  Future<Uint8List> exportVault() async {
    if (await fs.exists(LibraryTree.journal)) {
      throw StateError(
        "Recover the pending move before creating a consistent backup",
      );
    }
    final files = <String, List<int>>{};
    final dirs = <String>{};
    await _collectInto('', files, dirs);
    final treeBefore = await fs.exists(LibraryTree.path)
        ? await fs.readString(LibraryTree.path)
        : null;
    final treeAfter = await fs.exists(LibraryTree.path)
        ? await fs.readString(LibraryTree.path)
        : null;
    if (treeBefore != treeAfter || await fs.exists(LibraryTree.journal)) {
      throw StateError(
        "Books changed during export. Retry to obtain a complete snapshot.",
      );
    }
    return _pack(kind: 'vault', root: const {}, files: files, dirs: dirs);
  }

  Future<Uint8List> _pack({
    required String kind,
    required Map<String, dynamic> root,
    required Map<String, List<int>> files,
    required Set<String> dirs,
  }) async {
    final paths = files.keys.toList()..sort();
    final manifest = TransferManifest(
      version: transferVersion,
      kind: kind,
      createdAt: DateTime.now(),
      appVersion: appVersion,
      platform: platform,
      root: root,
      files: [
        for (final path in paths)
          TransferFile(
            path: path,
            sha256: sha256Bytes(files[path]!),
            size: files[path]!.length,
          ),
      ],
    );
    final archive = Archive();
    final manifestBytes = utf8.encode(manifest.encode());
    archive.addFile(
      ArchiveFile('manifest.json', manifestBytes.length, manifestBytes),
    );
    final sortedDirs = dirs.toList()..sort();
    for (final dir in sortedDirs) {
      if (dir.isEmpty) continue;
      archive.addFile(ArchiveFile('data/$dir/', 0, <int>[])..isFile = false);
    }
    for (final path in paths) {
      final data = files[path]!;
      archive.addFile(ArchiveFile('data/$path', data.length, data));
    }
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  Future<void> _addBookSidecars(
    Map<String, List<int>> files,
    Set<String> dirs,
    String bookPath,
    Map<String, String> nodes,
  ) async {
    final entryIds = <String>{};
    nodes.forEach((path, id) {
      if (path == bookPath || path.startsWith('$bookPath/')) entryIds.add(id);
    });
    for (final id in entryIds) {
      await _addIfExists(files, '.recording/pdf/$id.json');
    }
    await _addAnnotations(files, await _noteTexts(files));
  }

  Future<List<String>> _noteTexts(Map<String, List<int>> files) async {
    final texts = <String>[];
    for (final entry in files.entries) {
      if (entry.key.contains('/.recording/') ||
          entry.key.startsWith('.recording/')) {
        continue;
      }
      if (!entry.key.endsWith('.md') && !entry.key.endsWith('.txt')) continue;
      texts.add(utf8.decode(entry.value, allowMalformed: true));
    }
    return texts;
  }

  Future<void> _addAnnotations(
    Map<String, List<int>> files,
    List<String> noteTexts, {
    Set<String> noteIds = const {},
  }) async {
    if (noteTexts.isEmpty && noteIds.isEmpty) return;
    if (!await fs.exists('.recording/annotations')) return;
    for (final node in await fs.list('.recording/annotations')) {
      if (node.isDirectory || !node.name.endsWith('.json')) continue;
      final path = '.recording/annotations/${node.name}';
      try {
        final value = jsonDecode(await fs.readString(path));
        final noteId = value is Map ? value['noteId'] : null;
        if (noteId is! String) continue;
        if (!noteIds.contains(noteId) &&
            !noteTexts.any((text) => text.contains(noteId))) {
          continue;
        }
        await _addFile(files, path);
      } catch (_) {
        /* unreadable annotation metadata is never exported as if valid */
      }
    }
  }

  Future<void> _addHierarchy(
    Map<String, List<int>> files,
    List<String> roots,
  ) async {
    final tree = await _readHierarchy();
    if (tree == null || roots.isEmpty) return;
    final nodes = _nodes(tree);
    final subset = <String, String>{
      for (final entry in nodes.entries)
        if (roots.any(
          (root) => entry.key == root || entry.key.startsWith('$root/'),
        ))
          entry.key: entry.value,
    };
    if (subset.isEmpty) return;
    final ids = subset.values.toSet();
    final order = <String, dynamic>{};
    for (final entry in (tree['order'] as Map).entries) {
      final values = (entry.value as List)
          .where((value) => ids.contains(value))
          .toList();
      if (values.isNotEmpty) order['${entry.key}'] = values;
    }
    final stars = (tree['bookStars'] as List)
        .where((value) => ids.contains(value))
        .toList();
    final subsetTree = {
      'version': 1,
      'nodes': subset,
      'order': order,
      'bookStars': stars,
    };
    files[LibraryTree.path] = utf8.encode(jsonEncode(subsetTree));
  }

  Future<Map<String, dynamic>?> _readHierarchy() async {
    if (!await fs.exists(LibraryTree.path)) return null;
    try {
      return LibraryTree.decode(await fs.readString(LibraryTree.path));
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> _readJson(String path) async {
    if (!await fs.exists(path)) return null;
    try {
      final value = jsonDecode(await fs.readString(path));
      return value is Map ? Map<String, dynamic>.from(value) : null;
    } catch (_) {
      return null;
    }
  }

  Map<String, String> _nodes(Map<String, dynamic>? tree) {
    final raw = tree?['nodes'];
    if (raw is! Map) return const {};
    return {
      for (final entry in raw.entries)
        if (entry.key is String && entry.value is String)
          entry.key as String: entry.value as String,
    };
  }

  List<Map<String, dynamic>> _projectFolders(Map<String, dynamic>? project) {
    final raw = project?['folders'];
    return [
      for (final item in (raw is List ? raw : const []))
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  Future<void> _collectInto(
    String root,
    Map<String, List<int>> files,
    Set<String> dirs,
  ) async {
    if (!await fs.exists(root)) return;
    await _walk(root, root, files, dirs);
  }

  Future<void> _walk(
    String root,
    String relative,
    Map<String, List<int>> files,
    Set<String> dirs,
  ) async {
    List<VaultNode> nodes;
    try {
      nodes = await fs.list(relative);
    } catch (_) {
      return;
    }
    for (final node in nodes) {
      final child = relative.isEmpty ? node.name : '$relative/${node.name}';
      if (_skipPath(child)) continue;
      if (node.isDirectory) {
        dirs.add(child);
        await _walk(root, child, files, dirs);
      } else {
        await _addFile(files, child);
      }
    }
  }

  bool _skipPath(String path) {
    final name = libraryName(path);
    if (name.startsWith(r'~$') ||
        name.endsWith('.tmp') ||
        name.endsWith('.bak')) {
      return true;
    }
    return path == '.recording/cache' ||
        path.startsWith('.recording/cache/') ||
        path == '.recording/trash' ||
        path.startsWith('.recording/trash/') ||
        path == stagingRoot ||
        path.startsWith('$stagingRoot/') ||
        path == '.recording/projects/ui-state.json' ||
        path == LibraryTree.journal;
  }

  Future<void> _addFile(Map<String, List<int>> files, String path) async {
    if (files.containsKey(path)) return;
    try {
      files[path] = _scrubBytes(path, await fs.readBytes(path));
    } catch (_) {
      /* skip unreadable files instead of exporting partial content */
    }
  }

  Future<void> _addIfExists(Map<String, List<int>> files, String path) async {
    if (await fs.exists(path)) await _addFile(files, path);
  }

  // ---------------------------------------------------------------------------
  // Inspect
  // ---------------------------------------------------------------------------

  Future<TransferPreview> inspect(Uint8List bytes) async {
    final loaded = _decode(bytes);
    final conflicts = <String>[];
    final notebooks = <String>[];
    final manifest = loaded.manifest;
    if (manifest.kind == 'note') {
      final path = manifest.root['notePath'];
      if (path is String && await fs.exists(path)) conflicts.add(path);
    } else if (manifest.kind == 'book') {
      final path = manifest.root['bookPath'];
      if (path is String) {
        if (await fs.exists(path)) conflicts.add(path);
        notebooks.add(libraryName(path));
      }
    } else if (manifest.kind == 'project') {
      final id = manifest.root['projectId'];
      if (id is String && await fs.exists('.recording/projects/$id')) {
        conflicts.add("Project: $id");
      }
      final books = manifest.root['books'];
      if (books is List) {
        for (final path in books.whereType<String>()) {
          if (await fs.exists(path)) conflicts.add(path);
          notebooks.add(libraryName(path));
        }
      }
    } else {
      for (final file in manifest.files) {
        if (await fs.exists(file.path)) conflicts.add(file.path);
      }
    }
    return TransferPreview(
      manifest: manifest,
      conflicts: conflicts.take(50).toList(),
      notebooks: notebooks,
      missing: loaded.missing,
      legacy: loaded.legacy,
      warnings: manifest.warnings,
    );
  }

  // ---------------------------------------------------------------------------
  // Restore
  // ---------------------------------------------------------------------------

  Future<TransferResult> restore(
    Uint8List bytes, {
    TransferConflictMode mode = TransferConflictMode.skip,
  }) async {
    final loaded = _decode(bytes);
    final manifest = loaded.manifest;
    final entries = loaded.entries;
    final kind = manifest.kind;
    final warnings = <String>[];
    final skipped = <String>{};
    var renamedUnits = 0;

    // Unit-level collisions first: note / book / project.
    String? notePath = manifest.root['notePath'] is String
        ? _vaultPath(manifest.root['notePath'] as String)
        : null;
    final bookRoots = <String>[];
    if (manifest.root['bookPath'] is String) {
      bookRoots.add(_vaultPath(manifest.root['bookPath'] as String));
    }
    if (manifest.root['books'] is List) {
      for (final path in (manifest.root['books'] as List).whereType<String>()) {
        final clean = _vaultPath(path);
        if (clean.isNotEmpty && !bookRoots.contains(clean)) {
          bookRoots.add(clean);
        }
      }
    }
    if (kind == 'note' && notePath != null && await fs.exists(notePath)) {
      if (mode == TransferConflictMode.skip) {
        return TransferResult(
          written: 0,
          skipped: entries.length,
          renamed: 0,
          replaced: 0,
          warnings: const ["Existing Note retained. Nothing imported."],
        );
      }
      if (mode == TransferConflictMode.copy ||
          mode == TransferConflictMode.merge) {
        notePath = await _sibling(notePath);
        renamedUnits++;
      }
    }

    String? projectOldId;
    String? projectNewId;
    if (kind == 'project') {
      final id = manifest.root['projectId'];
      projectOldId = id is String && _validId(id) ? id : null;
      if (projectOldId == null) {
        throw const FormatException("Project ZIP has no valid project ID");
      }
      if (await fs.exists('.recording/projects/$projectOldId')) {
        if (mode == TransferConflictMode.skip) {
          return TransferResult(
            written: 0,
            skipped: entries.length,
            renamed: 0,
            replaced: 0,
            warnings: const ["Existing project retained. Nothing imported."],
          );
        }
        if (mode == TransferConflictMode.copy) {
          var candidate = newId();
          while (await fs.exists('.recording/projects/$candidate')) {
            candidate = newId();
          }
          projectNewId = candidate;
          renamedUnits++;
        }
      }
    }
    final projectFrom = projectOldId == null
        ? null
        : '.recording/projects/$projectOldId';
    final projectTo = projectNewId == null
        ? projectFrom
        : '.recording/projects/$projectNewId';

    final bookTargets = <String, String>{};
    for (final root in bookRoots) {
      if (root.isEmpty || !await fs.exists(root)) {
        bookTargets[root] = root;
        continue;
      }
      if (kind == 'book' && mode == TransferConflictMode.skip) {
        return TransferResult(
          written: 0,
          skipped: entries.length,
          renamed: 0,
          replaced: 0,
          warnings: const ["Existing Book retained. Nothing imported."],
        );
      }
      if (mode == TransferConflictMode.copy) {
        bookTargets[root] = await _siblingBook(root);
        renamedUnits++;
      } else {
        bookTargets[root] = root;
      }
    }

    final overrides = <String, String>{};
    String remapPath(String path) {
      if (notePath != null && path == manifest.root['notePath']) {
        return notePath;
      }
      for (final entry in bookTargets.entries) {
        if (entry.key.isEmpty) continue;
        if (path == entry.key) return entry.value;
        if (path.startsWith('${entry.key}/')) {
          return entry.value + path.substring(entry.key.length);
        }
      }
      if (projectFrom != null && projectTo != null) {
        if (path == projectFrom) return projectTo;
        if (path.startsWith('$projectFrom/')) {
          return projectTo + path.substring(projectFrom.length);
        }
      }
      return path;
    }

    String finalTarget(String path) => overrides[path] ?? remapPath(path);

    // Content conflicts are resolved before any write, so the hierarchy can be
    // given stable ids for the final paths.
    final contentTargets = <String, String>{};
    for (final path in entries.keys) {
      if (_isMetadata(path)) continue;
      if (path == LibraryTree.path) continue;
      final target = finalTarget(path);
      contentTargets[path] = target;
      if (!await fs.exists(target)) continue;
      if (_sameBytes(entries[path]!, await fs.readBytes(target))) {
        skipped.add(path);
        contentTargets.remove(path);
        continue;
      }
      if (mode == TransferConflictMode.skip) {
        skipped.add(path);
        contentTargets.remove(path);
      } else if (mode == TransferConflictMode.copy ||
          mode == TransferConflictMode.merge) {
        final sibling = await _sibling(target);
        overrides[path] = sibling;
        contentTargets[path] = sibling;
      }
    }

    // Hierarchy ids: reuse the incoming id when free, otherwise allocate. This
    // keeps annotations/reading state attached when importing from another
    // device, and prevents shared ids when copying the same vault.
    final tree = LibraryTree(fs);
    await tree.load();
    final previousOrder = tree.order;
    final incomingTree = entries[LibraryTree.path] == null
        ? null
        : _decodeTree(entries[LibraryTree.path]!);
    final incomingNodes = _nodes(incomingTree);
    final idRemap = <String, String>{};
    final pathTargets = <String, String>{};
    for (final entry in incomingNodes.entries) {
      // Full vault exports have no selected book roots. Map every node
      // before resolving PDF sidecars, ordering and book stars.
      if (kind != 'vault' && !_underRoots(entry.key, bookRoots, notePath)) continue;
      final target = finalTarget(entry.key);
      pathTargets[entry.key] = target;
      final current = (tree.raw['nodes'] as Map)[target];
      if (current is String) {
        idRemap[entry.value] = current;
      } else if (!(tree.raw['nodes'] as Map).containsValue(entry.value)) {
        idRemap[entry.value] = tree.id(target, preferred: entry.value);
      } else {
        idRemap[entry.value] = tree.id(target);
      }
    }
    for (final root in bookRoots) {
      final target = bookTargets[root] ?? root;
      if (target.isNotEmpty) tree.id(target);
    }
    final writes = <String, List<int>>{};
    final replaceTargets = <String>{};

    for (final entry in entries.entries) {
      final path = entry.key;
      if (path.startsWith('.recording/kb/') ||
          path.startsWith('.recording/knowledge/')) {
        skipped.add(path);
        continue;
      }
      if (!_allowedIncoming(path)) {
        skipped.add(path);
        continue;
      }
      if (path == LibraryTree.path) continue;
      if (skipped.contains(path)) continue;
      var target = contentTargets[path] ?? remapPath(path);
      List<int> data = _scrubBytes(path, entry.value);

      if (_isPdfState(path)) {
        final oldId = libraryName(path).replaceAll('.json', '');
        final entryId = idRemap[oldId] ?? oldId;
        final sourcePath = _pathForId(incomingNodes, oldId);
        final targetPath = sourcePath == null ? null : finalTarget(sourcePath);
        final bookOf = targetPath == null ? null : _bookOf(targetPath);
        target = '.recording/pdf/$entryId.json';
        data = _rewriteJson(data, (json) {
          json['entryId'] = entryId;
          if (targetPath != null) json['file'] = targetPath;
          if (bookOf != null) {
            json['bookPath'] = bookOf;
            final id = (tree.raw['nodes'] as Map)[bookOf];
            if (id is String) json['bookId'] = id;
          }
        });
        if (await fs.exists(target)) {
          if (_sameBytes(data, await fs.readBytes(target))) {
            skipped.add(path);
            continue;
          }
          if (mode == TransferConflictMode.replace) {
            replaceTargets.add(target);
          } else {
            skipped.add(path);
            warnings.add("Existing PDF reading state retained: $target");
            continue;
          }
        }
      } else if (_isAnalyticsRecords(path)) {
        if (await fs.exists(target)) {
          if (mode == TransferConflictMode.skip ||
              mode == TransferConflictMode.copy) {
            skipped.add(path);
            continue;
          }
          if (mode == TransferConflictMode.replace) {
            replaceTargets.add(target);
          } else {
            data = await _mergeAnalytics(target, data);
            replaceTargets.add(target);
          }
        }
      } else if (_isAnnotation(path)) {
        if (await fs.exists(target)) {
          if (_sameBytes(data, await fs.readBytes(target))) {
            skipped.add(path);
            continue;
          }
          if (mode == TransferConflictMode.replace) {
            replaceTargets.add(target);
          } else if (mode == TransferConflictMode.skip) {
            skipped.add(path);
            continue;
          } else {
            final newAnnotation = newId();
            target = '.recording/annotations/$newAnnotation.json';
            data = _rewriteJson(data, (json) => json['id'] = newAnnotation);
          }
        }
      } else if (_isChat(path)) {
        if (await fs.exists(target)) {
          if (_sameBytes(data, await fs.readBytes(target))) {
            skipped.add(path);
            continue;
          }
          if (mode == TransferConflictMode.replace) {
            replaceTargets.add(target);
          } else if (mode == TransferConflictMode.skip) {
            skipped.add(path);
            continue;
          } else {
            final newChat = newId();
            target = '${libraryParent(target)}/$newChat.json';
            data = _rewriteJson(data, (json) => json['id'] = newChat);
          }
        }
        if (projectNewId != null) {
          data = _rewriteJson(data, (json) {
            if (json['projectId'] is String) json['projectId'] = projectNewId;
          });
        }
      } else if (_isChatPointer(path)) {
        if (await fs.exists(target) && mode != TransferConflictMode.replace) {
          skipped.add(path);
          continue;
        }
        if (await fs.exists(target)) replaceTargets.add(target);
      } else if (_isProjectConfig(path)) {
        final existed = await fs.exists(target);
        if (existed && mode == TransferConflictMode.skip) {
          skipped.add(path);
          continue;
        }
        data = _rewriteJson(data, (json) {
          if (projectNewId != null && json['id'] is String) {
            json['id'] = projectNewId;
          }
          final folders = json['folders'];
          if (folders is List) {
            for (final item in folders) {
              if (item is! Map) continue;
              final oldPath = item['bookPath'];
              if (oldPath is! String) continue;
              final targetPath = bookTargets[oldPath];
              if (targetPath == null || targetPath == oldPath) continue;
              item['bookPath'] = targetPath;
              final id = (tree.raw['nodes'] as Map)[targetPath];
              if (id is String) item['bookId'] = id;
            }
          }
        });
        if (existed) {
          if (mode == TransferConflictMode.replace) {
            replaceTargets.add(target);
          } else if (mode == TransferConflictMode.merge) {
            data = await _mergeProjectConfig(target, data);
            replaceTargets.add(target);
          } else {
            skipped.add(path);
            continue;
          }
        }
      } else if (_isFolderConfig(path)) {
        data = _rewriteJson(data, (json) {
          final oldPath = json['bookPath'];
          if (oldPath is! String) return;
          final targetPath = bookTargets[oldPath];
          if (targetPath == null || targetPath == oldPath) return;
          json['bookPath'] = targetPath;
          final id = (tree.raw['nodes'] as Map)[targetPath];
          if (id is String) json['bookId'] = id;
        });
        if (await fs.exists(target) && mode != TransferConflictMode.replace) {
          skipped.add(path);
          continue;
        }
      } else if (_isAppearance(path)) {
        if (await fs.exists(target)) {
          if (mode == TransferConflictMode.replace) {
            replaceTargets.add(target);
          } else if (mode == TransferConflictMode.merge) {
            final merged = await _mergeAppearance(target, data);
            if (merged == null) {
              skipped.add(path);
              continue;
            }
            data = merged;
            replaceTargets.add(target);
          } else if (mode == TransferConflictMode.skip) {
            skipped.add(path);
            continue;
          } else {
            skipped.add(path);
            warnings.add("Existing icon settings retained: $target");
            continue;
          }
        }
      } else if (path == '.recording/settings.json') {
        if (await fs.exists(target) && mode != TransferConflictMode.replace) {
          skipped.add(path);
          continue;
        }
        if (await fs.exists(target)) replaceTargets.add(target);
      } else if (await fs.exists(target)) {
        if (mode == TransferConflictMode.replace) {
          replaceTargets.add(target);
        } else {
          skipped.add(path);
          continue;
        }
      }
      writes[target] = data;
    }

    // Empty Books and directories must survive too.
    final directories = <String>{};
    for (final entry in entries.keys) {
      final root = _rootFor(entry, bookRoots, notePath);
      if (root != null) {
        final target = finalTarget(entry);
        var dir = libraryParent(target);
        while (dir.isNotEmpty && dir != libraryParent(root)) {
          directories.add(dir);
          dir = libraryParent(dir);
        }
      }
    }

    final result = await _commit(
      writes: writes,
      directories: directories,
      replaceTargets: replaceTargets,
    );

    // Merge ordering/starred state additively. Never drops existing nodes.
    if (incomingTree != null) {
      await _mergeHierarchy(
        tree: tree,
        incoming: incomingTree,
        targetFor: finalTarget,
        idRemap: idRemap,
        previousOrder: previousOrder,
        replaceOrder: mode == TransferConflictMode.replace,
      );
    }

    return TransferResult(
      written: result.written,
      skipped: skipped.length,
      renamed: overrides.length + renamedUnits,
      replaced: result.replaced,
      warnings: [...warnings, ...result.warnings],
    );
  }

  Future<({int written, int replaced, List<String> warnings})> _commit({
    required Map<String, List<int>> writes,
    required Set<String> directories,
    required Set<String> replaceTargets,
  }) async {
    if (writes.isEmpty && directories.isEmpty) {
      return (written: 0, replaced: 0, warnings: const <String>[]);
    }
    final staging = '$stagingRoot/${newId()}';
    final staged = <(String, String)>[];
    final backups = <(String, String)>[];
    final created = <String>[];
    final createdDirs = <String>[];
    final warnings = <String>[];
    try {
      await fs.ensureDir(staging);
      var index = 0;
      for (final entry in writes.entries) {
        final stagedPath = '$staging/s/$index.bin';
        await fs.ensureDir(libraryParent(stagedPath));
        await fs.writeBytesAtomic(stagedPath, entry.value);
        staged.add((stagedPath, entry.key));
        index++;
      }
      for (final target in replaceTargets) {
        if (directories.contains(target)) continue;
        if (!await fs.exists(target)) continue;
        final backupPath = '$staging/b/$index.bin';
        await fs.ensureDir(libraryParent(backupPath));
        await fs.move(target, backupPath);
        backups.add((target, backupPath));
        index++;
      }
      for (final dir in directories.toList()..sort()) {
        if (await fs.exists(dir)) continue;
        await fs.ensureDir(dir);
        createdDirs.add(dir);
      }
      for (final item in staged) {
        await fs.ensureDir(libraryParent(item.$2));
        await fs.move(item.$1, item.$2);
        created.add(item.$2);
      }
    } catch (error) {
      for (final target in created.reversed) {
        try {
          await fs.delete(target);
        } catch (_) {
          /* best-effort rollback */
        }
      }
      for (final item in backups.reversed) {
        try {
          await fs.move(item.$2, item.$1);
        } catch (_) {
          warnings.add("Rollback could not restore: ${item.$1}");
        }
      }
      for (final dir in createdDirs.reversed) {
        try {
          await fs.delete(dir);
        } catch (_) {
          /* ignore */
        }
      }
      try {
        await fs.delete(staging);
      } catch (_) {
        /* ignore */
      }
      throw StateError("Import failed and was rolled back: $error");
    }
    // Preserve replaced originals in the trash, not in a hidden temp folder.
    var replaced = 0;
    if (backups.isNotEmpty) {
      final trash =
          '.recording/trash/import-${DateTime.now().millisecondsSinceEpoch}';
      await fs.ensureDir(trash);
      final index = <String, String>{};
      var count = 0;
      for (final item in backups) {
        final name = '$count-${libraryName(item.$1)}';
        await fs.move(item.$2, '$trash/$name');
        index[name] = item.$1;
        count++;
      }
      await fs.writeStringAtomic(
        '$trash/restore-index.json',
        const JsonEncoder.withIndent('  ').convert(index),
      );
      replaced = count;
    }
    try {
      await fs.delete(staging);
    } catch (_) {
      warnings.add(
        "Temporary folder cleanup failed. It will be retried on next launch.",
      );
    }
    return (written: staged.length, replaced: replaced, warnings: warnings);
  }

  Future<void> _mergeHierarchy({
    required LibraryTree tree,
    required Map<String, dynamic> incoming,
    required String Function(String) targetFor,
    required Map<String, String> idRemap,
    required Map<String, dynamic> previousOrder,
    required bool replaceOrder,
  }) async {
    final sourceNodes = _nodes(incoming);
    for (final entry in sourceNodes.entries) {
      final target = targetFor(entry.key);
      final mapped = idRemap[entry.value];
      if (mapped != null) {
        // id() reuses an existing mapping when the path already has an id.
        tree.id(target, preferred: mapped);
      }
    }
    final order = tree.order;
    for (final entry in (incoming['order'] as Map).entries) {
      final parent = targetFor('${entry.key}');
      // Creating IDs appends them in traversal order. Only the pre-import
      // positions are local user choices.
      final current = ((previousOrder[parent] as List?) ?? const []).cast<String>();
      final assigned = ((order[parent] as List?) ?? const []).cast<String>();
      final incomingIds = <String>[
        for (final value in (entry.value as List))
          if (idRemap[value] != null) idRemap[value]!,
      ];
      final merged = replaceOrder
          ? [
              ...incomingIds,
              ...current.where((id) => !incomingIds.contains(id)),
            ]
          : [...current, ...incomingIds.where((id) => !current.contains(id))];
      order[parent] = [
        ...merged,
        ...assigned.where((id) => !merged.contains(id)),
      ];
    }
    final timestamps = incoming['bookTimestamps'];
    if (timestamps is Map) {
      for (final e in timestamps.entries) {
        final mapped = idRemap[e.key];
        if (mapped != null && e.value is int &&
            (replaceOrder || tree.bookTimestampOf(mapped) == null)) {
          tree.setBookTimestamp(mapped, e.value as int);
        }
      }
    }
    final stars = tree.bookStars;
    stars.addAll(
      (incoming['bookStars'] as List)
          .map((value) => idRemap[value])
          .whereType<String>(),
    );
    tree.raw = {...tree.raw, 'order': order, 'bookStars': stars.toList()};
    tree.dirty = true;
    await tree.save();
  }

  Map<String, dynamic>? _decodeTree(List<int> bytes) {
    try {
      return LibraryTree.decode(utf8.decode(bytes));
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> _mergeAppearance(String target, List<int> data) async {
    try {
      final existing = jsonDecode(await fs.readString(target));
      final incoming = jsonDecode(utf8.decode(data));
      if (existing is! Map || incoming is! Map) return null;
      final merged = Map<String, dynamic>.from(existing);
      final entries = Map<String, dynamic>.from(
        existing['entries'] is Map ? existing['entries'] as Map : const {},
      );
      final incomingEntries = incoming['entries'];
      if (incomingEntries is Map) {
        for (final entry in incomingEntries.entries) {
          if (entry.key is! String || entry.value is! Map) continue;
          entries.putIfAbsent(entry.key as String, () => entry.value);
        }
      }
      merged['entries'] = entries;
      merged.putIfAbsent('book', () => incoming['book'] ?? const {});
      return utf8.encode(jsonEncode(merged));
    } catch (_) {
      return null;
    }
  }

  List<int> _rewriteJson(
    List<int> data,
    void Function(Map<String, dynamic> json) edit,
  ) {
    try {
      final value = jsonDecode(utf8.decode(data));
      if (value is! Map) return data;
      final json = Map<String, dynamic>.from(value);
      edit(json);
      return utf8.encode(const JsonEncoder.withIndent('  ').convert(json));
    } catch (_) {
      return data;
    }
  }

  // ---------------------------------------------------------------------------
  // Archive validation
  // ---------------------------------------------------------------------------

  ({
    TransferManifest manifest,
    Map<String, List<int>> entries,
    bool legacy,
    List<String> missing,
  })
  _decode(Uint8List bytes) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException("ZIP is damaged or invalid");
    }
    if (!archive.files.any((file) => file.isFile)) {
      throw const FormatException("ZIP is damaged or invalid");
    }
    final entries = <String, List<int>>{};
    final seen = <String>{};
    var total = 0;
    String? manifestText;
    var sawData = false;
    for (final file in archive.files) {
      if (!file.isFile) continue;
      final raw = file.name.replaceAll('\\', '/');
      if (raw == 'manifest.json') {
        final content = file.content;
        manifestText = utf8.decode(content, allowMalformed: true);
        continue;
      }
      var name = raw;
      if (name.startsWith('data/')) {
        sawData = true;
        name = name.substring(5);
      }
      final clean = _clean(name);
      if (clean == null) {
        throw const FormatException("ZIP contains unsafe paths");
      }
      if (!_allowedIncoming(clean)) continue;
      final content = file.content;
      if (content.length > _maxFileBytes) {
        throw const FormatException("A file in the ZIP is too large");
      }
      if (seen.add(clean.toLowerCase())) {
        if (entries.length >= _maxFiles) {
          throw const FormatException("ZIP contains too many files");
        }
        total += content.length;
        if (total > _maxTotalBytes) {
          throw const FormatException("Uncompressed ZIP is too large");
        }
        entries[clean] = content;
      }
    }
    final legacy = manifestText == null;
    final manifest = manifestText == null || !sawData
        ? _legacyManifest(entries)
        : TransferManifest.tryParse(manifestText) ??
              (throw const FormatException(
                "Unknown ZIP manifest format. No files imported.",
              ));
    final missing = <String>[];
    for (final file in manifest.files) {
      final data = entries[file.path];
      if (data == null) {
        missing.add(file.path);
        continue;
      }
      if (data.length != file.size || sha256Bytes(data) != file.sha256) {
        throw const FormatException(
          "ZIP checksum failed. It may be damaged. Nothing imported.",
        );
      }
    }
    if (missing.isNotEmpty) {
      throw FormatException(
        "ZIP is incomplete: ${missing.length} files missing. Nothing imported.",
      );
    }
    return (
      manifest: manifest,
      entries: entries,
      legacy: legacy,
      missing: missing,
    );
  }

  TransferManifest _legacyManifest(Map<String, List<int>> entries) {
    final paths = entries.keys.toList()..sort();
    return TransferManifest(
      version: 1,
      kind: 'vault',
      createdAt: DateTime.now(),
      appVersion: '',
      platform: '',
      root: const {},
      files: [
        for (final path in paths)
          TransferFile(
            path: path,
            sha256: sha256Bytes(entries[path]!),
            size: entries[path]!.length,
          ),
      ],
      warnings: const ["Legacy backup (no manifest); import as a full vault"],
    );
  }

  String? _clean(String raw) {
    final name = raw.replaceAll('\\', '/');
    if (name.isEmpty ||
        name.startsWith('/') ||
        name.contains(':') ||
        name.contains('\u0000')) {
      return null;
    }
    final parts = name.split('/');
    if (parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
      return null;
    }
    return parts.join('/');
  }

  bool _allowedIncoming(String path) {
    if (_skipPath(path)) return false;
    if (path == '.recording/projects/ui-state.json') return false;
    if (path.startsWith('.recording/trash/')) return false;
    if (path == '.recording/restore-staging' ||
        path.startsWith('$stagingRoot/')) {
      return false;
    }
    if (path == LibraryTree.journal) return false;
    return true;
  }

  String _vaultPath(String raw) {
    final normalized = raw.replaceAll('\\', '/');
    final clean = _clean(normalized);
    if (clean == null) throw StateError("Unsafe path");
    return clean;
  }

  bool _validId(String id) => RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(id);

  bool _isMetadata(String path) =>
      path == LibraryTree.path ||
      path == '.recording/settings.json' ||
      path == '.recording/meta.json' ||
      path == '.recording/current-chat.json' ||
      path.startsWith('.recording/projects/') ||
      path.startsWith('.recording/annotations/') ||
      path.startsWith('.recording/pdf/') ||
      path.startsWith('.recording/kb/') ||
      path.startsWith('.recording/calendar/') ||
      path.startsWith('.recording/focus/') ||
      path.startsWith('.recording/covers/') ||
      path.startsWith('.recording/chats/') ||
      _isAppearance(path);

  bool _isAppearance(String path) =>
      path == '.recording/appearance.json' ||
      path.endsWith('/.recording/appearance.json');

  bool _isPdfState(String path) =>
      path.startsWith('.recording/pdf/') && path.endsWith('.json');

  bool _isAnalyticsRecords(String path) => RegExp(
    r'^\.recording/projects/[^/]+/folders/[^/]+/analytics/records\.json$',
  ).hasMatch(path);

  Future<List<int>> _mergeProjectConfig(
    String target,
    List<int> incoming,
  ) async {
    try {
      final oldValue = jsonDecode(await fs.readString(target));
      final newValue = jsonDecode(utf8.decode(incoming));
      if (oldValue is! Map || newValue is! Map) return incoming;
      final merged = Map<String, dynamic>.from(oldValue);
      final folders = merged['folders'] is List
          ? List<dynamic>.from(merged['folders'] as List)
          : <dynamic>[];
      final ids = {
        for (final item in folders)
          if (item is Map) item['id'],
      };
      final incomingFolders = newValue['folders'] is List
          ? newValue['folders'] as List
          : const [];
      for (final item in incomingFolders) {
        if (item is Map && !ids.contains(item['id'])) folders.add(item);
      }
      merged['folders'] = folders;
      return utf8.encode(const JsonEncoder.withIndent('  ').convert(merged));
    } catch (_) {
      return incoming;
    }
  }

  Future<List<int>> _mergeAnalytics(String target, List<int> incoming) async {
    try {
      final oldValue = jsonDecode(await fs.readString(target));
      final newValue = jsonDecode(utf8.decode(incoming));
      if (oldValue is! Map || newValue is! Map) return incoming;
      final records = <String, Map<String, dynamic>>{};
      void addAll(Map source) {
        final raw = source['records'];
        if (raw is! Map) return;
        for (final entry in raw.entries) {
          final id = '${entry.key}';
          final value = entry.value is Map
              ? Map<String, dynamic>.from(entry.value as Map)
              : <String, dynamic>{'kpId': id};
          final current = records[id];
          if (current == null) {
            records[id] = value;
            continue;
          }
          final evidence = <Map<String, dynamic>>[];
          final keys = <String>{};
          final items = <dynamic>[
            ...(current['evidence'] is List
                ? current['evidence'] as List
                : const []),
            ...(value['evidence'] is List
                ? value['evidence'] as List
                : const []),
          ];
          for (final item in items) {
            if (item is! Map) continue;
            final key = jsonEncode([
              item['type'],
              item['ref'],
              item['at'],
              item['score'],
              item['cause'],
              item['note'],
            ]);
            if (keys.add(key)) {
              evidence.add(Map<String, dynamic>.from(item));
            }
          }
          current['evidence'] = evidence;
        }
      }

      addAll(Map<String, dynamic>.from(oldValue));
      addAll(Map<String, dynamic>.from(newValue));
      final merged = Map<String, dynamic>.from(oldValue)..['records'] = records;
      return utf8.encode(const JsonEncoder.withIndent('  ').convert(merged));
    } catch (_) {
      return incoming;
    }
  }

  bool _isAnnotation(String path) =>
      path.startsWith('.recording/annotations/') && path.endsWith('.json');

  bool _isChat(String path) =>
      RegExp(r'(^|/)\.recording/(chats|projects/.*?/chats)/[^/]+\.json$')
          .hasMatch(path) &&
      !_isChatPointer(path);

  bool _isChatPointer(String path) =>
      path.endsWith('/chats/current.json') ||
      path == '.recording/current-chat.json';

  bool _isProjectConfig(String path) =>
      RegExp(r'^\.recording/projects/[^/]+/project\.json$').hasMatch(path);

  bool _isFolderConfig(String path) =>
      RegExp(r'^\.recording/projects/[^/]+/folders/[^/]+/folder\.json$')
          .hasMatch(path);

  bool _underRoots(String path, List<String> roots, String? note) {
    if (note != null && path == note) return true;
    for (final root in roots) {
      if (root.isEmpty) return true;
      if (path == root || path.startsWith('$root/')) return true;
    }
    return false;
  }

  String? _rootFor(String path, List<String> roots, String? note) {
    if (note != null && path == note) return note;
    for (final root in roots) {
      if (path == root || path.startsWith('$root/')) return root;
    }
    return null;
  }

  String? _pathForId(Map<String, String> nodes, String id) {
    for (final entry in nodes.entries) {
      if (entry.value == id) return entry.key;
    }
    return null;
  }

  String? _bookOf(String path) =>
      libraryParent(path).isEmpty ? null : libraryParent(path);

  Future<String> _sibling(String path) async {
    final parent = libraryParent(path);
    final name = libraryName(path);
    final dot = name.lastIndexOf('.');
    final base = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    var index = 2;
    while (true) {
      final candidate =
          "$base (Imported${index == 2 ? '' : ' $index'})$ext";
      final relative = parent.isEmpty ? candidate : '$parent/$candidate';
      if (!await fs.exists(relative)) return relative;
      index++;
    }
  }

  Future<String> _siblingBook(String path) async {
    final parent = libraryParent(path);
    final name = libraryName(path);
    var index = 2;
    while (true) {
      final candidate = "$name (Imported${index == 2 ? '' : ' $index'})";
      final relative = parent.isEmpty ? candidate : '$parent/$candidate';
      if (!await fs.exists(relative)) return relative;
      index++;
    }
  }

  bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Uint8List _scrubBytes(String path, List<int> data) {
    if (path != '.recording/settings.json') {
      return data is Uint8List ? data : Uint8List.fromList(data);
    }
    try {
      final value = jsonDecode(utf8.decode(data));
      if (value is Map<String, dynamic>) {
        value
          ..remove('apiKey')
          ..remove('deepseekApiKey')
          ..remove('geminiApiKey')
          ..remove('gemini_api_key')
          ..remove('googleApiKey')
          ..remove('token')
          ..remove('password');
        return Uint8List.fromList(utf8.encode(jsonEncode(value)));
      }
    } catch (_) {
      /* keep an unreadable settings file out of exports */
    }
    return Uint8List(0);
  }
}
