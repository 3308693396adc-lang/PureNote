/// Data model for AI projects and their textbook folders.
///
/// Files are forward compatible: unknown fields are kept in [extra] and
/// written back unchanged. A newer schema is rejected instead of overwritten,
/// so a future version can never be corrupted by an older build.
library;

import '../vault/library_tree.dart';

final _idPattern = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

bool validProjectId(String id) => _idPattern.hasMatch(id);

DateTime _date(Object? value, DateTime fallback) {
  final parsed = DateTime.tryParse('$value');
  return parsed ?? fallback;
}

class ProjectFolder {
  ProjectFolder({
    required this.id,
    required this.name,
    required this.bookPath,
    required this.bookId,
    required this.created,
    this.lastChatId,
    Map<String, dynamic>? extra,
  }) : extra = extra ?? {};

  final String id;
  final String name;
  final String bookPath;
  final String bookId;
  final DateTime created;
  final String? lastChatId;
  final Map<String, dynamic> extra;

  String get title => name.trim().isEmpty ? libraryName(bookPath) : name;

  ProjectFolder copyWith({
    String? name,
    String? bookPath,
    String? bookId,
    String? lastChatId,
    bool clearLastChat = false,
  }) => ProjectFolder(
    id: id,
    name: name ?? this.name,
    bookPath: bookPath ?? this.bookPath,
    bookId: bookId ?? this.bookId,
    created: created,
    lastChatId: clearLastChat ? null : (lastChatId ?? this.lastChatId),
    extra: Map.of(extra),
  );

  static ProjectFolder? fromJson(Object? value) {
    if (value is! Map) return null;
    final json = Map<String, dynamic>.from(value);
    final id = json['id'];
    final name = json['name'];
    if (id is! String || !validProjectId(id)) return null;
    final created = _date(
      json['created'],
      DateTime.fromMillisecondsSinceEpoch(0),
    );
    final extra = Map<String, dynamic>.from(json)
      ..remove('id')
      ..remove('name')
      ..remove('bookPath')
      ..remove('bookId')
      ..remove('created')
      ..remove('lastChatId');
    return ProjectFolder(
      id: id,
      name: name is String ? name : '',
      bookPath: json['bookPath'] is String ? json['bookPath'] as String : '',
      bookId: json['bookId'] is String ? json['bookId'] as String : '',
      created: created,
      lastChatId: json['lastChatId'] is String
          ? json['lastChatId'] as String
          : null,
      extra: extra,
    );
  }

  Map<String, dynamic> toJson() => {
    ...extra,
    'id': id,
    'name': name,
    'bookPath': bookPath,
    'bookId': bookId,
    'created': created.toIso8601String(),
    'lastChatId': ?lastChatId,
  };
}

/// One reference material file attached directly to a ChatGPT-style AI Project.
class ProjectMaterial {
  const ProjectMaterial({
    required this.id,
    required this.name,
    required this.relativePath,
    required this.sizeBytes,
    required this.addedAt,
    this.extractedPreview = '',
  });

  final String id;
  final String name;
  final String relativePath;
  final int sizeBytes;
  final DateTime addedAt;
  final String extractedPreview;

  static ProjectMaterial? fromJson(Object? value) {
    if (value is! Map) return null;
    final json = Map<String, dynamic>.from(value);
    final id = '${json['id'] ?? ''}'.trim();
    final name = '${json['name'] ?? ''}'.trim();
    final rel = '${json['relativePath'] ?? ''}'.trim();
    if (id.isEmpty || name.isEmpty || rel.isEmpty) return null;
    return ProjectMaterial(
      id: id,
      name: name,
      relativePath: rel,
      sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      addedAt: _date(json['addedAt'], DateTime.fromMillisecondsSinceEpoch(0)),
      extractedPreview: '${json['extractedPreview'] ?? ''}',
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'relativePath': relativePath,
    'sizeBytes': sizeBytes,
    'addedAt': addedAt.toIso8601String(),
    if (extractedPreview.isNotEmpty) 'extractedPreview': extractedPreview,
  };
}

class Project {
  Project({
    required this.id,
    required this.name,
    required this.builtin,
    required this.enabled,
    required this.created,
    required this.updated,
    required this.folders,
    this.activeFolderId,
    this.lastChatId,
    this.instructions = '',
    this.sourceOnly = false,
    this.materials = const [],
    this.schema = 1,
    Map<String, dynamic>? extra,
  }) : extra = extra ?? {};

  final String id;
  final String name;
  final bool builtin;
  final bool enabled;
  final DateTime created;
  final DateTime updated;
  final List<ProjectFolder> folders;
  final String? activeFolderId;
  final String? lastChatId;
  final String instructions;
  final bool sourceOnly;
  final List<ProjectMaterial> materials;
  final int schema;
  final Map<String, dynamic> extra;

  String get title {
    // The legacy built-in label is app-owned; custom project names are data.
    if (builtin && name == '学情分析') return 'Learning Analysis';
    return name.trim().isEmpty ? 'Untitled Project' : name;
  }

  Project copyWith({
    String? name,
    bool? enabled,
    DateTime? updated,
    List<ProjectFolder>? folders,
    String? activeFolderId,
    bool clearActiveFolder = false,
    String? lastChatId,
    bool clearLastChat = false,
    String? instructions,
    bool? sourceOnly,
    List<ProjectMaterial>? materials,
  }) => Project(
    id: id,
    name: name ?? this.name,
    builtin: builtin,
    enabled: enabled ?? this.enabled,
    created: created,
    updated: updated ?? this.updated,
    folders: folders ?? this.folders,
    activeFolderId: clearActiveFolder
        ? null
        : (activeFolderId ?? this.activeFolderId),
    lastChatId: clearLastChat ? null : (lastChatId ?? this.lastChatId),
    instructions: instructions ?? this.instructions,
    sourceOnly: sourceOnly ?? this.sourceOnly,
    materials: materials ?? this.materials,
    schema: schema,
    extra: Map.of(extra),
  );

  ProjectFolder? folder(String? folderId) =>
      folders.where((folder) => folder.id == folderId).firstOrNull;

  static Project fromJson(Map<String, dynamic> json, {required String id}) {
    final schema = json['schema'];
    if (schema != null && schema != 1) {
      throw const FormatException(
        "Project uses a newer format and is preserved as read-only",
      );
    }
    final jsonId = json['id'];
    if (jsonId != id || !validProjectId(id)) {
      throw const FormatException(
        "Invalid project ID. Original data is retained.",
      );
    }
    final created = _date(
      json['created'],
      DateTime.fromMillisecondsSinceEpoch(0),
    );
    final folders = <ProjectFolder>[];
    final rawFolders = json['folders'];
    if (rawFolders is List) {
      for (final raw in rawFolders) {
        final folder = ProjectFolder.fromJson(raw);
        if (folder != null) folders.add(folder);
      }
    }
    final materials = <ProjectMaterial>[];
    final rawMaterials = json['materials'];
    if (rawMaterials is List) {
      for (final raw in rawMaterials) {
        final mat = ProjectMaterial.fromJson(raw);
        if (mat != null) materials.add(mat);
      }
    }
    final extra = Map<String, dynamic>.from(json)
      ..remove('schema')
      ..remove('kind')
      ..remove('id')
      ..remove('name')
      ..remove('builtin')
      ..remove('enabled')
      ..remove('created')
      ..remove('updated')
      ..remove('folders')
      ..remove('activeFolderId')
      ..remove('lastChatId')
      ..remove('instructions')
      ..remove('sourceOnly')
      ..remove('materials');
    return Project(
      id: id,
      name: json['name'] is String ? json['name'] as String : '',
      builtin: json['builtin'] == true,
      enabled: json['enabled'] != false,
      created: created,
      updated: _date(json['updated'], created),
      folders: folders,
      activeFolderId: json['activeFolderId'] is String
          ? json['activeFolderId'] as String
          : null,
      lastChatId: json['lastChatId'] is String
          ? json['lastChatId'] as String
          : null,
      instructions: json['instructions'] is String
          ? json['instructions'] as String
          : '',
      sourceOnly: json['sourceOnly'] == true,
      materials: materials,
      extra: extra,
    );
  }

  Map<String, dynamic> toJson() => {
    ...extra,
    'schema': 1,
    'kind': 'project',
    'id': id,
    'name': name,
    'builtin': builtin,
    'enabled': enabled,
    'created': created.toIso8601String(),
    'updated': updated.toIso8601String(),
    'folders': folders.map((folder) => folder.toJson()).toList(),
    'activeFolderId': ?activeFolderId,
    'lastChatId': ?lastChatId,
    if (instructions.trim().isNotEmpty) 'instructions': instructions.trim(),
    if (sourceOnly) 'sourceOnly': true,
    if (materials.isNotEmpty)
      'materials': materials.map((m) => m.toJson()).toList(),
  };
}
