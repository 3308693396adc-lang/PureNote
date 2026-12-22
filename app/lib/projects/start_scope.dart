import 'chat_store.dart';
import 'project_models.dart';

/// Where the AI panel resumes after a restart. The remembered project or
/// folder can be gone (deleted, hidden, or a stale id); every fallback stays
/// inside data that actually exists, so switching never invents a chat or
/// points at another project's history.
class StartScope {
  const StartScope(this.scope, this.project);

  final ChatScope scope;
  final Project? project;
}

StartScope resolveStartScope(
  List<Project> projects,
  Map<String, dynamic>? uiState,
) {
  final activeProjectId = uiState?['activeProjectId'];
  final project = activeProjectId is String
      ? projects.where((item) => item.id == activeProjectId).firstOrNull
      : null;
  if (project == null) return const StartScope(LegacyChatScope(), null);
  final activeFolderId = uiState?['activeFolderId'];
  final folder = project.folder(
    activeFolderId is String ? activeFolderId : null,
  );
  return StartScope(
    folder == null
        ? ProjectChatScope(project.id)
        : FolderChatScope(project.id, folder.id),
    project,
  );
}
