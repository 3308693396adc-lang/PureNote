import 'project_models.dart';

/// A parsed `@教材文件夹` prefix. [rest] is the remaining message text.
class FolderMention {
  const FolderMention({required this.folder, required this.rest});

  final ProjectFolder folder;
  final String rest;
}

/// Detects a leading `@文件夹名` mention. Only an exact folder-name prefix
/// counts, so `@内科护理学 第3章` matches while `@内科` does not silently
/// pick a different book.
FolderMention? parseFolderMention(String text, List<ProjectFolder> folders) {
  final trimmed = text.trimLeft();
  if (trimmed.length < 2) return null;
  if (!(trimmed.startsWith('@') || trimmed.startsWith('＠'))) return null;
  final content = trimmed.substring(1);
  final candidates = folders.toList()
    ..sort((a, b) => b.title.length.compareTo(a.title.length));
  for (final folder in candidates) {
    final name = folder.title;
    if (name.isEmpty) continue;
    if (content == name) return FolderMention(folder: folder, rest: '');
    if (content.startsWith(name) &&
        (content.length == name.length ||
            RegExp(r'[\s　]').hasMatch(content[name.length]))) {
      return FolderMention(
        folder: folder,
        rest: content.substring(name.length).trimLeft(),
      );
    }
  }
  return null;
}

/// Folder suggestions while the user types a leading mention. Empty prefix
/// lists all folders so `@` alone is a discoverable switcher.
List<ProjectFolder> folderMentionSuggestions(
  String text,
  List<ProjectFolder> folders,
) {
  final trimmed = text.trimLeft();
  if (!trimmed.startsWith('@') && !trimmed.startsWith('＠')) return const [];
  final prefix = trimmed.substring(1);
  if (prefix.contains(RegExp(r'[\s　]'))) {
    // Once a space is typed the mention is complete (or is a normal sentence).
    final exact = parseFolderMention(text, folders);
    return exact != null && exact.rest.isEmpty ? [exact.folder] : const [];
  }
  return folders
      .where((folder) => folder.title.startsWith(prefix))
      .toList();
}

/// Replaces the typed mention with the canonical folder name, keeping text
/// after an existing mention.
String completeFolderMention(
  String text,
  ProjectFolder folder,
  List<ProjectFolder> folders,
) {
  final exact = parseFolderMention(text, folders);
  final rest = exact?.rest ?? '';
  return '@${folder.title}${rest.isEmpty ? '' : ' $rest'}';
}
