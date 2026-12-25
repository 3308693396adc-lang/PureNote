import 'dart:async';
import 'dart:convert';

import '../util/ids.dart';
import '../vault/library_tree.dart';
import '../vault/vault_changes.dart';
import '../vault/vault_fs.dart';
import '../vault/vault_repository.dart';
import 'project_models.dart';
import '../l10n/app_text.dart';

/// Projects live under `.recording/projects`. Reads tolerate a missing or
/// stale registry by rebuilding it from the project directories. Writes are
/// serialized so two UI actions can never interleave a read-modify-write.
class ProjectStore {
  ProjectStore(this.repo);

  final VaultRepository repo;

  static const root = '.recording/projects';
  static const defaultProjectId = 'proj_learning_analytics';
  static const defaultProjectName = AppText.learningAnalysis;
  static const uiStatePath = '$root/ui-state.json';

  Future<void> _writes = Future.value();
  Future<Project?>? _ensuring;

  Future<T> _mutate<T>(Future<T> Function() action) {
    final result = _writes.then((_) async {
      final out = await action();
      VaultChanges.bump(repo.fs);
      return out;
    });
    _writes = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  String _projectDir(String id) => '$root/$id';
  String _projectPath(String id) => '${_projectDir(id)}/project.json';

  Future<void> _ensureDirs() async {
    final fs = repo.fs;
    await fs.ensureDir(root);
    await fs.ensureDir('.recording/trash/projects');
    await fs.ensureDir('.recording/trash/project-folders');
  }

  /// IDs known from the registry plus directories found on disk. A registry
  /// entry without a readable project file is ignored but kept untouched.
  Future<List<String>> _knownIds() async {
    final fs = repo.fs;
    final ids = <String>{};
    var hadRegistry = false;
    final registryPath = '$root/registry.json';
    if (await fs.exists(registryPath)) {
      hadRegistry = true;
      try {
        final value = jsonDecode(await fs.readString(registryPath));
        if (value is Map &&
            (value['schema'] == null || value['schema'] == 1) &&
            value['ids'] is List) {
          for (final id in value['ids']) {
            if (id is String && validProjectId(id)) ids.add(id);
          }
        }
      } catch (_) {
        /* rebuild below */
      }
    }
    for (final node in await fs.list(root)) {
      if (!node.isDirectory) continue;
      if (validProjectId(node.name)) ids.add(node.name);
    }
    if (!hadRegistry &&
        ids.isEmpty &&
        await fs.exists(_projectPath(defaultProjectId))) {
      ids.add(defaultProjectId);
    }
    return ids.toList()..sort();
  }

  Future<void> _writeRegistry(List<String> ids) async {
    final idsNow = ids.toSet().toList()..sort();
    final path = '$root/registry.json';
    final merged = <String, dynamic>{};
    if (await repo.fs.exists(path)) {
      try {
        final value = jsonDecode(await repo.fs.readString(path));
        if (value is Map && (value['schema'] == null || value['schema'] == 1)) {
          merged.addAll(Map<String, dynamic>.from(value));
        }
      } catch (_) {
        /* replace corrupt index; project files are authoritative */
      }
    }
    await repo.fs.writeStringAtomic(
      path,
      jsonEncode({
        ...merged,
        'schema': 1,
        'kind': 'projectRegistry',
        'updated': DateTime.now().toIso8601String(),
        'ids': idsNow,
      }),
    );
  }

  Future<Project> readProject(String id) async {
    if (!validProjectId(id)) throw const FormatException("Invalid project ID");
    final path = _projectPath(id);
    if (!await repo.fs.exists(path)) {
      throw FormatException("Project $id does not exist");
    }
    final value = jsonDecode(await repo.fs.readString(path));
    if (value is! Map) {
      throw const FormatException(
        "Project file is damaged. Original data is retained.",
      );
    }
    return Project.fromJson(Map<String, dynamic>.from(value), id: id);
  }

  /// Returns readable projects. Unreadable ones are reported in [errors] and
  /// left untouched on disk.
  Future<ProjectList> listProjects({bool enabledOnly = false}) async {
    final ids = await _knownIds();
    final projects = <Project>[];
    final errors = <String>[];
    for (final id in ids) {
      try {
        final project = await readProject(id);
        if (enabledOnly && !project.enabled) continue;
        projects.add(project);
      } catch (error) {
        errors.add('$error');
      }
    }
    projects.sort((a, b) {
      if (a.builtin != b.builtin) return a.builtin ? -1 : 1;
      final byCreated = a.created.compareTo(b.created);
      return byCreated != 0 ? byCreated : a.name.compareTo(b.name);
    });
    return ProjectList(projects: projects, errors: errors);
  }

  Future<Project> saveProject(Project project) => _mutate(() async {
    final now = DateTime.now();
    final next = project.copyWith(updated: now);
    await _ensureDirs();
    await repo.fs.writeStringAtomic(
      _projectPath(next.id),
      jsonEncode(next.toJson()),
    );
    final ids = await _knownIds();
    await _writeRegistry([...ids, next.id]);
    return next;
  });

  /// Creates the built-in project once. Repeated calls (or repeated app
  /// launches) reuse the existing built-in project instead of duplicating it.
  Future<Project?> ensureDefaultProject() => _ensuring ??= _ensureDefault();

  Future<Project?> _ensureDefault() async {
    try {
      final list = await listProjects();
      final existing = list.projects
          .where((project) => project.builtin || project.id == defaultProjectId)
          .firstOrNull;
      if (existing != null) return existing;
      final now = DateTime.now();
      final project = Project(
        id: defaultProjectId,
        name: defaultProjectName,
        builtin: true,
        enabled: true,
        created: now,
        updated: now,
        folders: [],
      );
      await _ensureDirs();
      await repo.fs.writeStringAtomic(
        _projectPath(defaultProjectId),
        jsonEncode(project.toJson()),
      );
      final ids = await _knownIds();
      await _writeRegistry([...ids, defaultProjectId]);
      return project;
    } catch (_) {
      return null;
    }
  }

  Future<Project> createProject(
    String name, {
    String instructions = '',
    bool sourceOnly = false,
  }) => _mutate(() async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const FormatException("Project name cannot be empty");
    }
    final now = DateTime.now();
    final project = Project(
      id: 'proj_${newId()}',
      name: trimmed,
      builtin: false,
      enabled: true,
      created: now,
      updated: now,
      folders: [],
      instructions: instructions.trim(),
      sourceOnly: sourceOnly,
      materials: const [],
    );
    await _ensureDirs();
    await repo.fs.writeStringAtomic(
      _projectPath(project.id),
      jsonEncode(project.toJson()),
    );
    final ids = await _knownIds();
    await _writeRegistry([...ids, project.id]);
    return project;
  });

  /// Updates ChatGPT-style project preferences (name, custom instructions, source-only mode).
  Future<Project> updateProjectConfig(
    String id, {
    String? name,
    String? instructions,
    bool? sourceOnly,
  }) => _mutate(() async {
    final project = await readProject(id);
    final nextName = (name != null && name.trim().isNotEmpty)
        ? name.trim()
        : project.name;
    final next = project.copyWith(
      name: nextName,
      instructions: instructions != null ? instructions.trim() : project.instructions,
      sourceOnly: sourceOnly ?? project.sourceOnly,
      updated: DateTime.now(),
    );
    await repo.fs.writeStringAtomic(
      _projectPath(id),
      jsonEncode(next.toJson()),
    );
    return next;
  });

  /// Stores an imported text/markdown/extracted material inside `.recording/projects/<id>/materials/`.
  Future<Project> addProjectMaterial({
    required String projectId,
    required String name,
    required String textContent,
  }) => _mutate(() async {
    final project = await readProject(projectId);
    final cleanName = name.trim().isEmpty ? 'material.txt' : name.trim();
    final matId = 'mat_${newId()}';
    final safeFile = cleanName.replaceAll(RegExp(r'[^a-zA-Z0-9._\-\u4e00-\u9fff]'), '_');
    final materialsDir = '${_projectDir(projectId)}/materials';
    final relPath = '$materialsDir/${matId}_$safeFile.txt';
    await repo.fs.ensureDir(materialsDir);
    final trimmedContent = textContent.trim();
    await repo.fs.writeStringAtomic(relPath, trimmedContent);
    final preview = trimmedContent.length > 140
        ? '${trimmedContent.substring(0, 140)}…'
        : trimmedContent;
    final mat = ProjectMaterial(
      id: matId,
      name: cleanName,
      relativePath: relPath,
      sizeBytes: utf8.encode(trimmedContent).length,
      addedAt: DateTime.now(),
      extractedPreview: preview,
    );
    final next = project.copyWith(
      materials: [...project.materials, mat],
      updated: DateTime.now(),
    );
    await repo.fs.writeStringAtomic(
      _projectPath(projectId),
      jsonEncode(next.toJson()),
    );
    return next;
  });

  Future<Project> removeProjectMaterial({
    required String projectId,
    required String materialId,
  }) => _mutate(() async {
    final project = await readProject(projectId);
    final target = project.materials.where((m) => m.id == materialId).firstOrNull;
    if (target != null && await repo.fs.exists(target.relativePath)) {
      try {
        await repo.fs.delete(target.relativePath);
      } catch (_) {}
    }
    final next = project.copyWith(
      materials: project.materials.where((m) => m.id != materialId).toList(),
      updated: DateTime.now(),
    );
    await repo.fs.writeStringAtomic(
      _projectPath(projectId),
      jsonEncode(next.toJson()),
    );
    return next;
  });

  /// Loads concatenated project materials bounded by [maxChars] for prompt grounding.
  Future<String> readProjectMaterialsContext(
    Project project, {
    int maxChars = 16000,
  }) async {
    if (project.materials.isEmpty) return '';
    final buf = StringBuffer();
    for (final mat in project.materials) {
      if (buf.length >= maxChars) break;
      String body = '';
      try {
        if (await repo.fs.exists(mat.relativePath)) {
          body = (await repo.fs.readString(mat.relativePath)).trim();
        }
      } catch (_) {}
      if (body.isEmpty) body = mat.extractedPreview.trim();
      if (body.isEmpty) continue;
      final remaining = maxChars - buf.length - 64;
      if (remaining <= 0) break;
      final clipped = body.length > remaining
          ? '${body.substring(0, remaining)}\n...(已截断)'
          : body;
      buf.writeln('### 资料：${mat.name}');
      buf.writeln(clipped);
      buf.writeln();
    }
    return buf.toString().trim();
  }

  Future<Project> renameProject(String id, String name) => _mutate(() async {
    final project = await readProject(id);
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const FormatException("Project name cannot be empty");
    }
    final next = project.copyWith(name: trimmed, updated: DateTime.now());
    await repo.fs.writeStringAtomic(
      _projectPath(id),
      jsonEncode(next.toJson()),
    );
    return next;
  });

  Future<Project> setProjectEnabled(String id, bool enabled) => _mutate(
    () async {
      final project = await readProject(id);
      final next = project.copyWith(enabled: enabled, updated: DateTime.now());
      await repo.fs.writeStringAtomic(
        _projectPath(id),
        jsonEncode(next.toJson()),
      );
      return next;
    },
  );

  /// Removes the project from the registry and archives its folder. Book
  /// contents, textbook files and knowledge bases are never touched.
  Future<void> deleteProject(String id) => _mutate(() async {
    final project = await readProject(id);
    if (project.builtin) {
      throw StateError(
        "Built-in projects cannot be deleted. Hide them in Settings.",
      );
    }
    final ids = await _knownIds();
    ids.remove(id);
    await _writeRegistry(ids);
    final dir = _projectDir(id);
    if (await repo.fs.exists(dir)) {
      final dest = '.recording/trash/projects/$id-${newId()}';
      await repo.fs.move(dir, dest);
      await repo.fs.writeStringAtomic(
        '$dest/manifest.json',
        jsonEncode({
          'kind': 'projectArchive',
          'schema': 1,
          'projectId': id,
          'name': project.name,
          'deletedAt': DateTime.now().toIso8601String(),
        }),
      );
    }
  });

  Future<ProjectFolder> addFolder(
    String projectId,
    String bookPath, {
    String? name,
  }) => _mutate(() async {
    final project = await readProject(projectId);
    final normalized = normalizeVaultRelative(bookPath);
    if (normalized.isEmpty) {
      throw const FormatException("Choose a textbook folder");
    }
    if (!await repo.fs.exists(normalized)) {
      throw const FormatException("Textbook folder does not exist");
    }
    await repo.ensureIndex();
    final bookId = repo.tree.id(normalized);
    final existing = project.folders
        .where(
          (folder) => folder.bookPath == normalized || folder.bookId == bookId,
        )
        .firstOrNull;
    if (existing != null) {
      if (existing.bookPath == normalized) return existing;
      final healed = existing.copyWith(bookPath: normalized);
      final next = project.copyWith(
        folders: [
          for (final folder in project.folders)
            if (folder.id == existing.id) healed else folder,
        ],
        updated: DateTime.now(),
      );
      await repo.fs.writeStringAtomic(
        _projectPath(projectId),
        jsonEncode(next.toJson()),
      );
      return healed;
    }
    await repo.tree.save();
    final folder = ProjectFolder(
      id: 'fold_${newId()}',
      name: name?.trim().isNotEmpty == true
          ? name!.trim()
          : libraryName(normalized),
      bookPath: normalized,
      bookId: bookId,
      created: DateTime.now(),
    );
    await repo.fs.ensureDir('$root/$projectId/folders/${folder.id}/chats');
    await repo.fs.writeStringAtomic(
      '$root/$projectId/folders/${folder.id}/folder.json',
      jsonEncode({
        'schema': 1,
        'kind': 'projectFolder',
        'id': folder.id,
        'projectId': projectId,
        'bookPath': folder.bookPath,
        'created': folder.created.toIso8601String(),
      }),
    );
    final next = project.copyWith(
      folders: [...project.folders, folder],
      updated: DateTime.now(),
    );
    await repo.fs.writeStringAtomic(
      _projectPath(projectId),
      jsonEncode(next.toJson()),
    );
    return folder;
  });

  Future<void> removeFolder(String projectId, String folderId) => _mutate(
    () async {
      final project = await readProject(projectId);
      final folder = project.folder(folderId);
      if (folder == null) return;
      final next = project.copyWith(
        folders: project.folders.where((f) => f.id != folderId).toList(),
        clearActiveFolder: project.activeFolderId == folderId,
        updated: DateTime.now(),
      );
      await repo.fs.writeStringAtomic(
        _projectPath(projectId),
        jsonEncode(next.toJson()),
      );
      final dir = '$root/$projectId/folders/$folderId';
      if (await repo.fs.exists(dir)) {
        final dest =
            '.recording/trash/project-folders/$projectId-$folderId-${newId()}';
        await repo.fs.move(dir, dest);
        await repo.fs.writeStringAtomic(
          '$dest/manifest.json',
          jsonEncode({
            'kind': 'folderArchive',
            'schema': 1,
            'projectId': projectId,
            'folderId': folderId,
            'bookPath': folder.bookPath,
            'deletedAt': DateTime.now().toIso8601String(),
          }),
        );
      }
    },
  );

  Future<String> folderDirectory(String projectId, String folderId) async =>
      '$root/$projectId/folders/$folderId';

  Future<Project> rememberFolderChat(
    String projectId,
    String folderId,
    String? chatId,
  ) => _mutate(() async {
    final project = await readProject(projectId);
    final folders = project.folders
        .map(
          (folder) => folder.id == folderId
              ? folder.copyWith(
                  lastChatId: chatId,
                  clearLastChat: chatId == null,
                )
              : folder,
        )
        .toList();
    final next = project.copyWith(
      folders: folders,
      activeFolderId: folderId,
      updated: DateTime.now(),
    );
    await repo.fs.writeStringAtomic(
      _projectPath(projectId),
      jsonEncode(next.toJson()),
    );
    return next;
  });

  Future<Project> rememberProjectChat(String projectId, String? chatId) =>
      _mutate(() async {
        final project = await readProject(projectId);
        final next = project.copyWith(
          lastChatId: chatId,
          clearLastChat: chatId == null,
          updated: DateTime.now(),
        );
        await repo.fs.writeStringAtomic(
          _projectPath(projectId),
          jsonEncode(next.toJson()),
        );
        return next;
      });

  /// Finds the current path of a folder's textbook. After a Book rename or
  /// move the stored path is stale; the stable Book ID is used to heal it.
  Future<String?> resolveBookPath(ProjectFolder folder) async {
    if (folder.bookPath.isNotEmpty && await repo.fs.exists(folder.bookPath)) {
      return folder.bookPath;
    }
    if (folder.bookId.isEmpty) return null;
    try {
      await repo.ensureIndex(verify: true);
      final books = await repo.allNotebooks();
      final match = books.where((book) => book.id == folder.bookId).firstOrNull;
      return match?.name;
    } catch (_) {
      return null;
    }
  }

  Future<void> healFolderPath(
    String projectId,
    String folderId,
    String bookPath,
  ) => _mutate(() async {
    final project = await readProject(projectId);
    final folders = project.folders
        .map(
          (folder) => folder.id == folderId
              ? folder.copyWith(bookPath: bookPath)
              : folder,
        )
        .toList();
    final next = project.copyWith(folders: folders, updated: DateTime.now());
    await repo.fs.writeStringAtomic(
      _projectPath(projectId),
      jsonEncode(next.toJson()),
    );
  });

  Future<Map<String, dynamic>?> readUiState() async {
    if (!await repo.fs.exists(uiStatePath)) return null;
    try {
      final value = jsonDecode(await repo.fs.readString(uiStatePath));
      if (value is! Map || (value['schema'] != null && value['schema'] != 1)) {
        return null;
      }
      return Map<String, dynamic>.from(value);
    } catch (_) {
      return null;
    }
  }

  Future<void> writeUiState({String? projectId, String? folderId}) async {
    await repo.fs.writeStringAtomic(
      uiStatePath,
      jsonEncode({
        'schema': 1,
        'kind': 'projectUiState',
        'activeProjectId': ?projectId,
        'activeFolderId': ?folderId,
        'updated': DateTime.now().toIso8601String(),
      }),
    );
  }
}

class ProjectList {
  const ProjectList({required this.projects, required this.errors});

  final List<Project> projects;
  final List<String> errors;

  bool get isEmpty => projects.isEmpty;
}
