import 'dart:convert';

import '../util/ids.dart';
import '../vault/vault_changes.dart';
import '../vault/vault_repository.dart';
import '../l10n/app_text.dart';

/// A chat history is always bound to exactly one scope. Paths are explicit so
/// a project chat can never be shown inside another project or a folder chat.
sealed class ChatScope {
  const ChatScope();

  String get key;
}

class LegacyChatScope extends ChatScope {
  const LegacyChatScope();

  @override
  String get key => 'legacy';
  @override
  bool operator ==(Object other) => other is LegacyChatScope;
  @override
  int get hashCode => 7;
}

class ProjectChatScope extends ChatScope {
  const ProjectChatScope(this.projectId);
  final String projectId;

  @override
  String get key => 'project:$projectId';
  @override
  bool operator ==(Object other) =>
      other is ProjectChatScope && other.projectId == projectId;
  @override
  int get hashCode => Object.hash(8, projectId);
}

class FolderChatScope extends ChatScope {
  const FolderChatScope(this.projectId, this.folderId);
  final String projectId;
  final String folderId;

  @override
  String get key => 'folder:$projectId:$folderId';
  @override
  bool operator ==(Object other) =>
      other is FolderChatScope &&
      other.projectId == projectId &&
      other.folderId == folderId;
  @override
  int get hashCode => Object.hash(9, projectId, folderId);
}

final _idPattern = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
const _projectRoot = '.recording/projects';

void _checkId(String value) {
  if (!_idPattern.hasMatch(value)) {
    throw const FormatException("Invalid chat ID. Original data is retained.");
  }
}

class ChatLocation {
  const ChatLocation({
    required this.directory,
    required this.pointer,
    required this.extra,
  });

  final String directory;
  final String pointer;

  /// Metadata written next to every chat so a chat file stays identifiable
  /// even when copied between devices.
  final Map<String, dynamic> extra;

  static ChatLocation of(ChatScope scope) => switch (scope) {
    LegacyChatScope() => const ChatLocation(
      directory: '.recording/chats',
      pointer: '.recording/current-chat.json',
      extra: {},
    ),
    ProjectChatScope(:final projectId) => ChatLocation(
      directory: '$_projectRoot/$projectId/chats',
      pointer: '$_projectRoot/$projectId/chats/current.json',
      extra: {'projectId': projectId, 'scope': 'project'},
    ),
    FolderChatScope(:final projectId, :final folderId) => ChatLocation(
      directory: '$_projectRoot/$projectId/folders/$folderId/chats',
      pointer: '$_projectRoot/$projectId/folders/$folderId/chats/current.json',
      extra: {'projectId': projectId, 'folderId': folderId, 'scope': 'folder'},
    ),
  };
}

Future<void> saveScopedChat(
  VaultRepository repo,
  ChatScope scope,
  Map<String, dynamic> chat,
) async {
  final id = chat['id'];
  if (id is! String || !_idPattern.hasMatch(id)) {
    throw const FormatException("Invalid chat ID. Original data is retained.");
  }
  final location = ChatLocation.of(scope);
  final path = '${location.directory}/$id.json';
  var merged = <String, dynamic>{};
  if (await repo.fs.exists(path)) {
    final existing = jsonDecode(await repo.fs.readString(path));
    if (existing is! Map ||
        existing['id'] != id ||
        (existing['schema'] != null && existing['schema'] != 1)) {
      throw const FormatException(
        "Unknown chat format. Original data is retained.",
      );
    }
    merged = Map<String, dynamic>.from(existing);
  }
  await repo.fs.writeStringAtomic(
    path,
    jsonEncode({...merged, ...location.extra, ...chat}),
  );
  VaultChanges.bump(repo.fs);
}

Future<List<Map<String, dynamic>>> loadScopedChats(
  VaultRepository repo,
  ChatScope scope,
) async {
  final location = ChatLocation.of(scope);
  final nodes = await repo.fs.list(location.directory);
  final chats = <Map<String, dynamic>>[];
  for (final node in nodes.where(
    (item) =>
        !item.isDirectory &&
        item.name.endsWith('.json') &&
        item.name != 'current.json',
  )) {
    final value = jsonDecode(
      await repo.fs.readString('${location.directory}/${node.name}'),
    );
    final name = node.name.substring(0, node.name.length - 5);
    if (value is! Map ||
        value['id'] != name ||
        !_idPattern.hasMatch(name) ||
        (value['schema'] != null && value['schema'] != 1)) {
      throw const FormatException(
        "Unknown chat format. Original data is retained.",
      );
    }
    chats.add(Map<String, dynamic>.from(value));
  }
  chats.sort((a, b) => '${b['updated']}'.compareTo('${a['updated']}'));
  return chats;
}

class ChatPointer {
  const ChatPointer({required this.writable, required this.extra, this.id});

  final bool writable;
  final Map<String, dynamic> extra;
  final String? id;
}

Future<ChatPointer> readChatPointer(
  VaultRepository repo,
  ChatScope scope,
) async {
  final location = ChatLocation.of(scope);
  if (!await repo.fs.exists(location.pointer)) {
    return const ChatPointer(writable: true, extra: {});
  }
  try {
    final value = jsonDecode(await repo.fs.readString(location.pointer));
    if (value is! Map ||
        (value['schema'] != null && value['schema'] != 1) ||
        (value['id'] != null && value['id'] is! String)) {
      return const ChatPointer(writable: false, extra: {});
    }
    final extra = Map<String, dynamic>.from(value)..remove('id');
    return ChatPointer(
      writable: true,
      extra: extra,
      id: value['id'] is String ? value['id'] as String : null,
    );
  } catch (_) {
    return const ChatPointer(writable: false, extra: {});
  }
}

Future<void> writeChatPointer(
  VaultRepository repo,
  ChatScope scope,
  String id,
  Map<String, dynamic> extra,
) async {
  _checkId(id);
  await repo.fs.writeStringAtomic(
    ChatLocation.of(scope).pointer,
    jsonEncode({...extra, 'id': id}),
  );
  VaultChanges.bump(repo.fs);
}

/// A persistent empty draft, without creating an empty chat history file.
/// Each scope owns its own pointer, including manual New Chat across restarts.
Future<void> writeNewChatPointer(
  VaultRepository repo,
  ChatScope scope,
  Map<String, dynamic> extra,
) async {
  await repo.fs.writeStringAtomic(
    ChatLocation.of(scope).pointer,
    jsonEncode({...extra, 'id': null, 'newChat': true}),
  );
  VaultChanges.bump(repo.fs);
}

Future<void> deleteScopedChat(
  VaultRepository repo,
  ChatScope scope,
  String id,
) async {
  _checkId(id);
  final fs = repo.fs;
  final original = '${ChatLocation.of(scope).directory}/$id.json';
  if (!await fs.exists(original)) return;
  await fs.ensureDir('.recording/trash/chats');
  await fs.move(original, '.recording/trash/chats/$id-${newId()}.json');
  VaultChanges.bump(fs);
}

Future<Map<String, dynamic>?> readScopedChat(
  VaultRepository repo,
  ChatScope scope,
  String id,
) async {
  if (!_idPattern.hasMatch(id)) return null;
  final path = '${ChatLocation.of(scope).directory}/$id.json';
  if (!await repo.fs.exists(path)) return null;
  final value = jsonDecode(await repo.fs.readString(path));
  if (value is! Map ||
      value['id'] != id ||
      (value['schema'] != null && value['schema'] != 1)) {
    throw const FormatException(
      "Unknown chat format. Original data is retained.",
    );
  }
  return Map<String, dynamic>.from(value);
}

Future<void> renameScopedChat(
  VaultRepository repo,
  ChatScope scope,
  String id,
  String title,
) async {
  final chat = await readScopedChat(repo, scope, id);
  if (chat == null) throw const FormatException("Chat not found");
  await saveScopedChat(repo, scope, {
    ...chat,
    'title': title.trim().isEmpty ? AppText.chat : title.trim(),
    'updated': DateTime.now().toIso8601String(),
  });
}

class ScopedChatEntry {
  const ScopedChatEntry({
    required this.scope,
    required this.chat,
    required this.fileName,
    this.fromConflictCopy = false,
  });

  final ChatScope scope;
  final Map<String, dynamic> chat;
  final String fileName;
  final bool fromConflictCopy;

  String get id => '${chat['id']}';
}

class ResilientChatLoadResult {
  const ResilientChatLoadResult({
    required this.entries,
    required this.skippedFiles,
  });

  final List<ScopedChatEntry> entries;
  final List<String> skippedFiles;

  int get skippedCount => skippedFiles.length;
  List<Map<String, dynamic>> get chats => [for (final e in entries) e.chat];
}

bool _isTempChatArtifact(String name) {
  final lower = name.toLowerCase();
  return lower.endsWith('.tmp.json') ||
      lower.endsWith('.bak.json') ||
      lower.endsWith('.tmp') ||
      lower.endsWith('.bak');
}

String _chatSortTimestamp(Map<String, dynamic> chat) {
  for (final key in const ['updated', 'lastActiveAt', 'createdAt', 'created']) {
    final value = chat[key];
    if (value is String && value.trim().isNotEmpty) return value;
  }
  return '';
}

int _chatMessageCount(Map<String, dynamic> chat) {
  final messages = chat['messages'];
  return messages is List ? messages.length : 0;
}

bool _isBetterChatEntry(ScopedChatEntry candidate, ScopedChatEntry existing) {
  final countCmp = _chatMessageCount(
    candidate.chat,
  ).compareTo(_chatMessageCount(existing.chat));
  if (countCmp != 0) return countCmp > 0;
  final timeCmp = _chatSortTimestamp(
    candidate.chat,
  ).compareTo(_chatSortTimestamp(existing.chat));
  if (timeCmp != 0) return timeCmp > 0;
  return !candidate.fromConflictCopy && existing.fromConflictCopy;
}

/// Tolerantly loads readable chats in [scope] without letting one corrupt,
/// unknown-schema, temp, or conflict-renamed file block the rest of the scope.
Future<ResilientChatLoadResult> loadScopedChatsResilient(
  VaultRepository repo,
  ChatScope scope,
) async {
  final location = ChatLocation.of(scope);
  final nodes = await repo.fs.list(location.directory);
  final byId = <String, ScopedChatEntry>{};
  final skippedFiles = <String>[];

  for (final node in nodes) {
    final lower = node.name.toLowerCase();
    if (node.isDirectory ||
        !lower.endsWith('.json') ||
        lower == 'current.json') {
      continue;
    }
    if (_isTempChatArtifact(node.name)) continue;

    final filePath = '${location.directory}/${node.name}';
    try {
      final decoded = jsonDecode(await repo.fs.readString(filePath));
      if (decoded is! Map) {
        skippedFiles.add(filePath);
        continue;
      }
      final schema = decoded['schema'];
      if (schema != null && schema != 1) {
        // Keep future-schema files untouched on disk.
        skippedFiles.add(filePath);
        continue;
      }
      final fileStem = node.name.substring(0, node.name.length - 5);
      final rawId = decoded['id'];
      String? resolvedId;
      if (rawId is String && _idPattern.hasMatch(rawId)) {
        resolvedId = rawId;
      } else if (_idPattern.hasMatch(fileStem)) {
        resolvedId = fileStem;
      }
      if (resolvedId == null || decoded['messages'] is! List) {
        skippedFiles.add(filePath);
        continue;
      }
      final chat = Map<String, dynamic>.from(decoded);
      chat['id'] = resolvedId;
      final candidate = ScopedChatEntry(
        scope: scope,
        chat: chat,
        fileName: node.name,
        fromConflictCopy: node.name != '$resolvedId.json',
      );
      final existing = byId[resolvedId];
      if (existing == null || _isBetterChatEntry(candidate, existing)) {
        byId[resolvedId] = candidate;
      }
    } catch (_) {
      skippedFiles.add(filePath);
    }
  }

  final entries = byId.values.toList()
    ..sort(
      (a, b) =>
          _chatSortTimestamp(b.chat).compareTo(_chatSortTimestamp(a.chat)),
    );
  return ResilientChatLoadResult(entries: entries, skippedFiles: skippedFiles);
}

/// Scans legacy, project, and folder chat directories across the vault without
/// relying on `registry.json` or letting one damaged directory hide others.
Future<ResilientChatLoadResult> loadAllVaultChatsResilient(
  VaultRepository repo,
) async {
  final allEntries = <ScopedChatEntry>[];
  final allSkipped = <String>[];

  Future<void> scanScope(ChatScope scope) async {
    try {
      final result = await loadScopedChatsResilient(repo, scope);
      allEntries.addAll(result.entries);
      allSkipped.addAll(result.skippedFiles);
    } catch (_) {
      allSkipped.add(ChatLocation.of(scope).directory);
    }
  }

  await scanScope(const LegacyChatScope());

  try {
    final projectDirs = await repo.fs.list(_projectRoot);
    for (final projDir in projectDirs) {
      if (!projDir.isDirectory || !_idPattern.hasMatch(projDir.name)) {
        continue;
      }
      final projectId = projDir.name;
      await scanScope(ProjectChatScope(projectId));
      final foldersRoot = '$_projectRoot/$projectId/folders';
      try {
        final folderDirs = await repo.fs.list(foldersRoot);
        for (final folderDir in folderDirs) {
          if (!folderDir.isDirectory || !_idPattern.hasMatch(folderDir.name)) {
            continue;
          }
          await scanScope(FolderChatScope(projectId, folderDir.name));
        }
      } catch (_) {
        allSkipped.add(foldersRoot);
      }
    }
  } catch (_) {
    allSkipped.add(_projectRoot);
  }

  allEntries.sort(
    (a, b) => _chatSortTimestamp(b.chat).compareTo(_chatSortTimestamp(a.chat)),
  );
  return ResilientChatLoadResult(
    entries: allEntries,
    skippedFiles: allSkipped,
  );
}
