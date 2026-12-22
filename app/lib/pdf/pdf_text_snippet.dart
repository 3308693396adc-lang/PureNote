import 'package:pdfrx/pdfrx.dart';

import '../vault/vault_repository.dart';
import 'pdf_file_access.dart';

/// Lightweight standalone PDF text reader used by Recording for one-off AI
/// temporary attachments and book PDF excerpts, with zero Knowledge Base coupling.
Future<({String text, int totalPages, int pagesRead})> extractPdfTextSnippetFromFile(
  String filePath, {
  int maxPages = 16,
  int maxChars = 12000,
}) async {
  await pdfrxFlutterInitialize();
  final doc = await PdfDocument.openFile(filePath);
  try {
    final total = doc.pages.length;
    final limit = maxPages > 0 && maxPages < total ? maxPages : total;
    final buf = StringBuffer();
    var pagesRead = 0;
    for (var i = 0; i < limit; i++) {
      final page = doc.pages[i];
      pagesRead++;
      try {
        final structured = await page.loadStructuredText();
        final clean = structured.fullText
            .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]+'), ' ')
            .trim();
        if (clean.isNotEmpty) {
          if (buf.isNotEmpty) buf.write('\n\n');
          buf.write('[PDF 第 ${page.pageNumber} 页]\n');
          buf.write(clean);
          if (buf.length >= maxChars) break;
        }
      } catch (_) {}
    }
    var out = buf.toString().trim();
    if (out.length > maxChars) {
      out = '${out.substring(0, maxChars)}…';
    }
    return (text: out, totalPages: total, pagesRead: pagesRead);
  } finally {
    await doc.dispose();
  }
}

Future<({String text, int totalPages, int pagesRead})> extractPdfTextSnippetFromVault(
  VaultRepository repo,
  String relativePath, {
  int maxPages = 24,
  int maxChars = 8000,
}) async {
  final local = await localPdfFromVault(repo.fs, relativePath);
  try {
    return await extractPdfTextSnippetFromFile(
      local.file.path,
      maxPages: maxPages,
      maxChars: maxChars,
    );
  } finally {
    await local.dispose();
  }
}
