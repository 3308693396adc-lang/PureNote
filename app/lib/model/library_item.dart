import '../mindmap/mindmap_models.dart';
import '../vault/vault_repository.dart';

class LibraryItem {
  const LibraryItem.book(this.book) : entry = null, mindMap = null;
  const LibraryItem.note(this.entry) : book = null, mindMap = null;
  const LibraryItem.map(this.mindMap) : book = null, entry = null;

  final NotebookInfo? book;
  final EntryInfo? entry;
  final MindMapDocument? mindMap;

  bool get isBook => book != null;
  String get path =>
      book?.name ??
      entry?.relativePath ??
      '.recording/mindmaps/${mindMap!.id}.json';
  String get title => book?.title ?? entry?.title ?? mindMap!.title;
  String get readingKey =>
      mindMap != null ? 'map:${mindMap!.id}' : entry?.id ?? book?.id ?? path;
  DateTime get modified =>
      book?.modified ??
      entry?.modified ??
      DateTime.tryParse(mindMap!.updatedAt) ??
      DateTime.fromMillisecondsSinceEpoch(0);
}
