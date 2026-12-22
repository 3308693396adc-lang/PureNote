import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui' show Color, FilterQuality, Paint, Rect;

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import '../util/ids.dart';
import '../vault/vault_changes.dart';
import '../vault/vault_repository.dart';
import 'pdf_annotations.dart';
import 'pdf_file_access.dart';
import 'pdf_overlay_painter.dart';
import 'pdf_preserved_export.dart';
import 'pdf_reading_state.dart';

class PdfExportPageInput {
  const PdfExportPageInput({
    required this.widthPt,
    required this.heightPt,
    required this.jpegBytes,
    required this.pixelWidth,
    required this.pixelHeight,
  });

  final double widthPt;
  final double heightPt;
  final Uint8List jpegBytes;
  final int pixelWidth;
  final int pixelHeight;
}

/// Builds a valid, standards-compliant PDF 1.4 binary document from a sequence
/// of JPEG-encoded raster pages with exact PDF point dimensions (`/MediaBox`).
/// Zero external package dependencies; universally compatible with Adobe, Edge,
/// Preview, Chrome, and PDFium.
Uint8List buildPdf14FromJpegPages(List<PdfExportPageInput> pages) {
  if (pages.isEmpty) {
    throw ArgumentError('Cannot build PDF with zero pages.');
  }
  final out = BytesBuilder(copy: false);
  final offsets = <int, int>{};

  void writeAscii(String s) => out.add(ascii.encode(s));
  void startObj(int id) {
    offsets[id] = out.length;
    writeAscii('$id 0 obj\n');
  }

  void endObj() => writeAscii('\nendobj\n');

  writeAscii('%PDF-1.4\n');
  out.add(const [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]);

  // Object 1: Catalog, Object 2: Pages tree.
  final kidRefs = <String>[];
  for (var i = 0; i < pages.length; i++) {
    kidRefs.add('${3 + i * 3} 0 R');
  }

  startObj(1);
  writeAscii('<< /Type /Catalog /Pages 2 0 R >>');
  endObj();

  startObj(2);
  writeAscii(
    '<< /Type /Pages /Kids [${kidRefs.join(' ')}] /Count ${pages.length} >>',
  );
  endObj();

  var maxObj = 2;
  for (var i = 0; i < pages.length; i++) {
    final page = pages[i];
    final pageObjId = 3 + i * 3;
    final imgObjId = pageObjId + 1;
    final contentObjId = pageObjId + 2;
    maxObj = contentObjId;

    final wStr = page.widthPt.toStringAsFixed(2);
    final hStr = page.heightPt.toStringAsFixed(2);

    startObj(pageObjId);
    writeAscii(
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 $wStr $hStr] '
      '/Resources << /XObject << /Im0 $imgObjId 0 R >> >> '
      '/Contents $contentObjId 0 R >>',
    );
    endObj();

    startObj(imgObjId);
    writeAscii(
      '<< /Type /XObject /Subtype /Image /Width ${page.pixelWidth} '
      '/Height ${page.pixelHeight} /ColorSpace /DeviceRGB '
      '/BitsPerComponent 8 /Filter /DCTDecode /Length ${page.jpegBytes.length} >>\nstream\n',
    );
    out.add(page.jpegBytes);
    writeAscii('\nendstream');
    endObj();

    final draw = ascii.encode('q $wStr 0 0 $hStr 0 0 cm /Im0 Do Q');
    startObj(contentObjId);
    writeAscii('<< /Length ${draw.length} >>\nstream\n');
    out.add(draw);
    writeAscii('\nendstream');
    endObj();
  }

  final xrefOffset = out.length;
  writeAscii('xref\n0 ${maxObj + 1}\n');
  writeAscii('0000000000 65535 f \n');
  for (var id = 1; id <= maxObj; id++) {
    writeAscii('${offsets[id]!.toString().padLeft(10, '0')} 00000 n \n');
  }
  writeAscii(
    'trailer\n<< /Size ${maxObj + 1} /Root 1 0 R >>\nstartxref\n$xrefOffset\n%%EOF\n',
  );
  return out.takeBytes();
}

/// Renders [document] with all non-destructive edits from [editDoc] burned into
/// each page at crisp print resolution and writes the resulting PDF to [target].
Future<void> exportFlattenedPdf({
  required PdfDocument document,
  required PdfEditDocument editDoc,
  required File target,
  double renderScale = 2.0,
  int jpegQuality = 88,
  void Function(int current, int total)? onProgress,
  bool Function()? isCancelled,
}) async {
  final total = document.pages.length;
  final renderedPages = <PdfExportPageInput>[];

  for (var idx = 0; idx < total; idx++) {
    checkPdfExportCancelled(isCancelled);
    final pageNumber = idx + 1;
    onProgress?.call(pageNumber, total);
    final page = document.pages[idx];
    if (!page.isLoaded) await page.ensureLoaded();

    final maxSide = math.max(page.width, page.height);
    final clampedScale = math.min(renderScale, 2200.0 / math.max(1.0, maxSide));
    final pixelW = math.max(1, (page.width * clampedScale).round());
    final pixelH = math.max(1, (page.height * clampedScale).round());

    final pdfImage = await page.render(
      fullWidth: pixelW.toDouble(),
      fullHeight: pixelH.toDouble(),
    );
    if (pdfImage == null) {
      throw StateError('Unable to render page $pageNumber for export.');
    }

    ui.Image? baseUiImage;
    ui.Image? composedImage;
    try {
      baseUiImage = await pdfImage.createImage();
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(
        recorder,
        Rect.fromLTWH(0, 0, pixelW.toDouble(), pixelH.toDouble()),
      );
      canvas.drawRect(
        Rect.fromLTWH(0, 0, pixelW.toDouble(), pixelH.toDouble()),
        Paint()..color = const Color(0xFFFFFFFF),
      );
      canvas.drawImageRect(
        baseUiImage,
        Rect.fromLTWH(
          0,
          0,
          baseUiImage.width.toDouble(),
          baseUiImage.height.toDouble(),
        ),
        Rect.fromLTWH(0, 0, pixelW.toDouble(), pixelH.toDouble()),
        Paint()..filterQuality = FilterQuality.high,
      );

      if (editDoc.pageHasEdits(pageNumber)) {
        paintPdfEditLayerOnPage(
          canvas: canvas,
          pageRect: Rect.fromLTWH(0, 0, pixelW.toDouble(), pixelH.toDouble()),
          pageNumber: pageNumber,
          editDoc: editDoc,
        );
      }

      final picture = recorder.endRecording();
      composedImage = await picture.toImage(pixelW, pixelH);
      picture.dispose();
      final byteData = await composedImage.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (byteData == null) {
        throw StateError('Unable to encode page $pageNumber bitmap.');
      }
      final rgba = byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
      final encodedImage = img.Image.fromBytes(
        width: pixelW,
        height: pixelH,
        bytes: rgba.buffer,
        numChannels: 4,
      );
      final jpeg = Uint8List.fromList(
        img.encodeJpg(encodedImage, quality: jpegQuality),
      );
      renderedPages.add(
        PdfExportPageInput(
          widthPt: page.width,
          heightPt: page.height,
          jpegBytes: jpeg,
          pixelWidth: pixelW,
          pixelHeight: pixelH,
        ),
      );
    } finally {
      composedImage?.dispose();
      baseUiImage?.dispose();
      pdfImage.dispose();
    }
  }

  final bytes = buildPdf14FromJpegPages(renderedPages);
  await target.parent.create(recursive: true);
  final tmp = File('${target.path}.tmp-${newId()}');
  try {
    await tmp.writeAsBytes(bytes, flush: true);
    checkPdfExportCancelled(isCancelled);
    await tmp.rename(target.path);
  } catch (_) {
    if (await tmp.exists()) await tmp.delete();
    rethrow;
  }
}

/// Saves an independent PDF copy without reusing the original entry's edit layer.
Future<String> exportPdfToVault({
  required VaultRepository repo,
  required String sourceRelativePath,
  required Future<void> Function(File target) export,
  bool Function()? isCancelled,
}) async {
  final tempDir = await pdfTemporaryDirectory();
  final tempOut = File(p.join(tempDir.path, 'export-${newId()}.pdf'));
  try {
    await export(tempOut);
    checkPdfExportCancelled(isCancelled);
    final dir = p.posix.dirname(sourceRelativePath);
    final base = p.posix.basenameWithoutExtension(sourceRelativePath);
    var candidate = dir == '.' || dir.isEmpty
        ? '${base}_已编辑.pdf'
        : '$dir/${base}_已编辑.pdf';
    var suffix = 2;
    while (await repo.fs.exists(candidate)) {
      candidate = dir == '.' || dir.isEmpty
          ? '${base}_已编辑_$suffix.pdf'
          : '$dir/${base}_已编辑_$suffix.pdf';
      suffix++;
    }
    checkPdfExportCancelled(isCancelled);
    await copyPdfToVault(repo.fs, candidate, tempOut);
    VaultChanges.bump(repo.fs);
    return candidate;
  } finally {
    if (await tempOut.exists()) {
      try {
        await tempOut.delete();
      } catch (_) {}
    }
  }
}

/// Formats all annotations, highlights, text edits, and bookmarks into clean
/// Markdown ready to insert into the linked right-hand Note Editor.
String buildPdfAnnotationsMarkdown({
  required String title,
  required PdfEditDocument editDoc,
  PdfReadingState? readingState,
}) {
  final buf = StringBuffer();
  buf.writeln('## $title · PDF 批注与摘录');
  buf.writeln();

  final pages = <int>{
    for (final m in editDoc.markups) m.page,
    for (final t in editDoc.textBoxes) t.page,
    for (final e in editDoc.textEdits) e.page,
    if (readingState != null) ...[
      for (final b in readingState.bookmarks) b.page,
      for (final mk in readingState.marks) mk.page,
    ],
  }.toList()..sort();

  if (pages.isEmpty) {
    buf.writeln('_当前文档暂无文字批注或摘录。_');
    return buf.toString();
  }

  for (final page in pages) {
    buf.writeln('### 第 $page 页');
    for (final m in editDoc.markupsOn(page)) {
      final tag = switch (m.kind) {
        PdfMarkupKind.highlight => '高亮',
        PdfMarkupKind.underline => '下划线',
        PdfMarkupKind.squiggly => '波浪线',
        PdfMarkupKind.strikeout => '删除线',
      };
      if (m.quote.trim().isNotEmpty) {
        buf.writeln('> [$tag] ${m.quote.trim()}');
      }
      if (m.comment.trim().isNotEmpty) {
        buf.writeln('- **批注**：${m.comment.trim()}');
      }
    }
    for (final t in editDoc.textBoxesOn(page)) {
      if (t.text.trim().isNotEmpty) {
        buf.writeln('- **文本框**：${t.text.trim()}');
      }
    }
    for (final e in editDoc.textEditsOn(page)) {
      buf.writeln(
        '- **原文修订**：~~${e.originalText.trim()}~~ → ${e.editedText.trim()}',
      );
    }
    if (readingState != null) {
      for (final mk in readingState.marks.where((x) => x.page == page)) {
        if (mk.note.trim().isNotEmpty) {
          buf.writeln('- **页内笔记**：${mk.note.trim()}');
        }
      }
    }
    buf.writeln();
  }
  return buf.toString().trimRight();
}
