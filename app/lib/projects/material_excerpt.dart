import '../pdf/pdf_text_snippet.dart';
import '../vault/vault_repository.dart';

class MaterialExcerptException implements Exception {
  const MaterialExcerptException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A temporary reference is attached to one message only. It never changes
/// the active folder and never writes to another folder's history.
class TempReference {
  const TempReference({
    required this.folderId,
    required this.folderTitle,
    required this.fileName,
    required this.excerpt,
  });

  final String folderId;
  final String folderTitle;
  final String fileName;
  final String excerpt;

  String get label => '《$folderTitle》$fileName';

  String toPrompt() => '临时引用 — $label（仅本次请求，未切换文件夹）：\n$excerpt';
}

/// Reads a short, attributable excerpt for a one-off reference. Long material
/// is truncated; the full file stays untouched in the vault.
Future<String> readMaterialExcerpt(
  VaultRepository repo,
  String relativePath, {
  int maxChars = 4000,
}) async {
  final kind = kindOf(relativePath);
  String text;
  switch (kind) {
    case EntryKind.markdown:
      final note = await repo.readNote(relativePath);
      text = note.markdown;
    case EntryKind.text:
      text = await repo.fs.readString(relativePath);
    case EntryKind.docx:
      throw const MaterialExcerptException(
        "Insert the Word document into the current Note and use Confirm References Before Sending.",
      );
    case EntryKind.pdf:
      try {
        final snippet = await extractPdfTextSnippetFromVault(
          repo,
          relativePath,
          maxPages: 30,
          maxChars: maxChars,
        );
        if (snippet.text.isEmpty) {
          throw const MaterialExcerptException(
            '这份 PDF 没有可提取文字，可能是扫描版，暂时无法引用正文。',
          );
        }
        text = snippet.text;
      } on MaterialExcerptException {
        rethrow;
      } catch (error) {
        throw MaterialExcerptException('无法读取 PDF 正文：$error');
      }
    default:
      throw const MaterialExcerptException(
        "This file type cannot be used as a text reference",
      );
  }
  final clean = text.trim();
  if (clean.isEmpty) {
    throw const MaterialExcerptException(
      "This material has no text to reference",
    );
  }
  return clean.length <= maxChars ? clean : '${clean.substring(0, maxChars)}…';
}
