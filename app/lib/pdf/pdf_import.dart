import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:pdfrx/pdfrx.dart';

import '../util/ids.dart';
import '../vault/vault_repository.dart';
import 'pdf_file_access.dart';

const maxImportedPdfBytes = 512 * 1024 * 1024;

/// Header check only. Device exports often keep a valid PDF body without
/// `%%EOF` inside the last 4 KB. PDFium decides whether the file can open.
String? pdfHeaderProblem(List<int> headerBytes, int length) {
  if (length < 16) return "PDF is empty or incomplete";
  if (length > maxImportedPdfBytes) {
    return "PDF exceeds 512 MB. Choose a smaller file.";
  }
  final header = latin1.decode(
    headerBytes,
    allowInvalid: true,
  );
  if (!header.contains('%PDF-')) {
    return "PDF is damaged or its download is incomplete";
  }
  return null;
}

Future<void> validatePdfFile(File file) async {
  final length = await file.length();
  final input = await file.open();
  try {
    final header = await input.read(math.min(1024, length));
    final problem = pdfHeaderProblem(header, length);
    if (problem != null) throw FormatException(problem);
  } finally {
    await input.close();
  }
  await pdfrxFlutterInitialize();
  PdfDocument? document;
  try {
    // Do not prompt for passwords during background validation.
    document = await PdfDocument.openFile(
      file.path,
      passwordProvider: () => null,
    );
    if (document.pages.isEmpty) {
      throw const FormatException("PDF has no readable pages");
    }
  } catch (error) {
    if (error is FormatException) rethrow;
    final text = '$error'.toLowerCase();
    if (text.contains('password') || text.contains('encrypt')) {
      throw const FormatException(
        "PDF is password protected. Unlock it and retry.",
      );
    }
    throw const FormatException(
      "PDF cannot be read. It may be damaged. If it opens in another reader, export a new copy and retry.",
    );
  } finally {
    await document?.dispose();
  }
}

/// Android pickers often hand back a content URI or an empty cache path.
/// A readable local file wins. Otherwise the one-shot provider stream is used.
Future<Stream<List<int>>> streamForPickedPdf({
  required String? path,
  Stream<List<int>>? readStream,
  List<int>? bytes,
  Future<bool> Function(String path)? fileExists,
  Future<int> Function(String path)? fileLength,
}) async {
  final local = path != null &&
      path.isNotEmpty &&
      !path.startsWith('content:');
  if (local) {
    final exists = fileExists == null
        ? await File(path).exists()
        : await fileExists(path);
    final length = !exists
        ? 0
        : fileLength == null
        ? await File(path).length()
        : await fileLength(path);
    if (exists && length > 0) return File(path).openRead();
  }
  if (readStream != null) return readStream;
  if (bytes != null && bytes.isNotEmpty) return Stream<List<int>>.value(bytes);
  throw StateError(
    "The file provider returned no readable file. Download it locally and retry.",
  );
}

/// The visible PDF Note is created only after the complete stream is validated.
/// Staging/validation failures leave neither a Note nor an overwritten original.
Future<String> importPdfStream({
  required VaultRepository repo,
  required String book,
  required String fileName,
  required Stream<List<int>> source,
  Directory? temporaryDirectory,
  Future<void> Function(File) validate = validatePdfFile,
}) async {
  final directory = temporaryDirectory ?? await pdfTemporaryDirectory();
  await directory.create(recursive: true);
  final file = File('${directory.path}/${newId()}.pdf');
  final local = LocalPdfFile(file, temporary: true);
  try {
    final sink = file.openWrite();
    var total = 0;
    try {
      await sink.addStream(
        source.map((chunk) {
          total += chunk.length;
          if (total > maxImportedPdfBytes) {
            throw const FormatException("PDF exceeds 512 MB");
          }
          return chunk;
        }),
      );
      await sink.flush();
    } finally {
      await sink.close();
    }
    await validate(file);
    return await repo.importPdfFile(
      notebook: book,
      fileName: fileName,
      source: file,
    );
  } finally {
    await local.dispose();
    if (temporaryDirectory != null && await file.exists()) {
      await file.delete();
    }
  }
}
