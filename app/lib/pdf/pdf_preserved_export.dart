import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdfium_dart/pdfium_dart.dart' as native;
import 'package:pdfrx/pdfrx.dart';

import '../ui/annotation_rich_widgets.dart'
    show annotationHighlightBorder, annotationHighlightFill;
import '../scan/scan_service.dart';
import '../util/ids.dart';
import 'pdf_annotations.dart';

typedef _Progress = ({int page, int total});

class PdfExportCancelled implements Exception {
  const PdfExportCancelled();
}

void checkPdfExportCancelled(bool Function()? isCancelled) {
  if (isCancelled?.call() == true) throw const PdfExportCancelled();
}

/// Saves an incremental PDF copy with text and vector objects on edited pages.
/// The writer runs on pdfrx's PDFium worker, which already serializes native calls.
Future<void> exportPreservedPdf({
  required File source,
  required PdfEditDocument editDoc,
  required File target,
  Map<int, List<OcrLineBox>> searchableOcr = const {},
  void Function(int current, int total)? onProgress,
  bool Function()? isCancelled,
}) async {
  checkPdfExportCancelled(isCancelled);
  if (await target.exists()) {
    if (await FileSystemEntity.identical(source.path, target.path)) {
      throw StateError('Choose a different file to preserve the original PDF.');
    }
  }

  Uint8List? fallbackFont;
  final needsFallback =
      editDoc.textBoxes.any((box) => _needsFallback(box.text)) ||
      editDoc.textEdits.any((edit) => _needsFallback(edit.editedText)) ||
      searchableOcr.values
          .expand((lines) => lines)
          .any((line) => _needsFallback(line.text));
  if (needsFallback) {
    final data = await rootBundle.load('assets/fonts/DroidSansFallback.ttf');
    fallbackFont = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
  }

  final staged = File('${target.path}.tmp-${newId()}');
  final progress = ReceivePort();
  progress.listen((event) {
    final update = event as _Progress;
    onProgress?.call(update.page, update.total);
  });
  try {
    checkPdfExportCancelled(isCancelled);
    if (editDoc.isEmpty && searchableOcr.isEmpty) {
      await source.copy(staged.path);
    } else {
      await PdfrxEntryFunctions.instance.compute(_writePreservedPdf, (
        source: source.absolute.path,
        target: staged.absolute.path,
        edits: editDoc,
        ocr: searchableOcr,
        fallbackFont: fallbackFont,
        progress: progress.sendPort,
        modulePath: Pdfrx.pdfiumModulePath,
      ));
    }
    checkPdfExportCancelled(isCancelled);
    await staged.rename(target.path);
  } finally {
    progress.close();
    if (await staged.exists()) await staged.delete();
  }
}

typedef _ExportRequest = ({
  String source,
  String target,
  PdfEditDocument edits,
  Map<int, List<OcrLineBox>> ocr,
  Uint8List? fallbackFont,
  SendPort progress,
  String? modulePath,
});

void _writePreservedPdf(_ExportRequest request) {
  final engine = native.getPdfium(modulePath: request.modulePath);
  using((arena) {
    final sourcePath = request.source.toNativeUtf8(allocator: arena);
    final doc = engine.FPDF_LoadDocument(sourcePath.cast(), ffi.nullptr);
    if (doc == ffi.nullptr) {
      throw StateError('PDFium could not open the original PDF for export.');
    }
    final fonts = _ExportFonts(engine, doc, request.fallbackFont, arena);
    try {
      if (engine.FPDF_GetSignatureCount(doc) > 0 ||
          engine.FPDF_GetSecurityHandlerRevision(doc) >= 0) {
        throw StateError(
          'This signed or encrypted PDF needs a separate compatible copy.',
        );
      }
      final total = engine.FPDF_GetPageCount(doc);
      if (total < 1) throw StateError('The original PDF has no pages.');
      final changedPages = {
        ...request.edits.markups.map((item) => item.page),
        ...request.edits.strokes.map((item) => item.page),
        ...request.edits.textBoxes.map((item) => item.page),
        ...request.edits.textEdits.map((item) => item.page),
        ...request.ocr.keys,
      }.toList()..sort();
      for (final pageNumber in changedPages) {
        if (pageNumber < 1 || pageNumber > total) {
          throw StateError('An edit refers to missing PDF page $pageNumber.');
        }
        request.progress.send((page: pageNumber, total: total));
        final page = engine.FPDF_LoadPage(doc, pageNumber - 1);
        if (page == ffi.nullptr) {
          throw StateError('Could not open PDF page $pageNumber for export.');
        }
        try {
          using((pageArena) {
            final layer = _PdfPageLayer(engine, page, fonts, pageArena);
            layer.draw(
              request.edits,
              pageNumber,
              request.ocr[pageNumber] ?? const [],
            );
            _check(
              engine.FPDFPage_GenerateContent(page),
              'write page $pageNumber',
            );
          });
        } finally {
          engine.FPDF_ClosePage(page);
        }
      }
      _saveCopy(engine, doc, request.target, arena);
      final output = engine.FPDF_LoadDocument(
        request.target.toNativeUtf8(allocator: arena).cast(),
        ffi.nullptr,
      );
      if (output == ffi.nullptr) {
        throw StateError('The PDF copy could not be reopened.');
      }
      try {
        if (engine.FPDF_GetPageCount(output) != total) {
          throw StateError('The PDF copy has a mismatched page count.');
        }
      } finally {
        engine.FPDF_CloseDocument(output);
      }
    } finally {
      fonts.close();
      engine.FPDF_CloseDocument(doc);
    }
  });
}

void _saveCopy(
  native.PDFium engine,
  native.FPDF_DOCUMENT doc,
  String path,
  Arena arena,
) {
  final file = File(path).openSync(mode: FileMode.write);
  int writeBlock(
    ffi.Pointer<native.FPDF_FILEWRITE> _,
    ffi.Pointer<ffi.Void> data,
    int count,
  ) {
    file.writeFromSync(data.cast<ffi.Uint8>().asTypedList(count));
    return 1;
  }

  final write =
      ffi.NativeCallable<
        ffi.Int Function(
          ffi.Pointer<native.FPDF_FILEWRITE>,
          ffi.Pointer<ffi.Void>,
          ffi.UnsignedLong,
        )
      >.isolateLocal(writeBlock, exceptionalReturn: 0);
  try {
    final writer = arena<native.FPDF_FILEWRITE>();
    writer.ref
      ..version = 1
      ..WriteBlock = write.nativeFunction;
    _check(engine.FPDF_SaveAsCopy(doc, writer, 1), 'save an incremental copy');
    file.flushSync();
  } finally {
    write.close();
    file.closeSync();
  }
}

bool _needsFallback(String text) => text.runes.any((code) => code > 0x7e);

void _check(int ok, String action) {
  if (ok == 0) throw StateError('PDFium could not $action.');
}

class _ExportFonts {
  _ExportFonts(this.engine, this.doc, this.fallbackBytes, this.arena);

  final native.PDFium engine;
  final native.FPDF_DOCUMENT doc;
  final Uint8List? fallbackBytes;
  final Arena arena;
  final _fonts = <String, native.FPDF_FONT>{};

  native.FPDF_FONT get(String name) => _fonts.putIfAbsent(name, () {
    final native.FPDF_FONT font;
    if (name == 'fallback') {
      final bytes = fallbackBytes!;
      final buffer = arena<ffi.Uint8>(bytes.length);
      buffer.asTypedList(bytes.length).setAll(0, bytes);
      font = engine.FPDFText_LoadFont(doc, buffer, bytes.length, 2, 1);
    } else {
      font = engine.FPDFText_LoadStandardFont(
        doc,
        name.toNativeUtf8(allocator: arena).cast(),
      );
    }
    if (font == ffi.nullptr) {
      throw StateError('Could not load the PDF export font $name.');
    }
    return font;
  });

  void close() {
    for (final font in _fonts.values) {
      engine.FPDFFont_Close(font);
    }
  }
}

class _PdfPageLayer {
  _PdfPageLayer(this.engine, this.page, this.fonts, this.arena) {
    width = engine.FPDF_GetPageWidthF(page);
    height = engine.FPDF_GetPageHeightF(page);
    final x = arena<ffi.Double>();
    final y = arena<ffi.Double>();
    const grid = 10000;
    Offset point(int px, int py) {
      _check(
        engine.FPDF_DeviceToPage(page, 0, 0, grid, grid, 0, px, py, x, y),
        'map page coordinates',
      );
      return Offset(x.value, y.value);
    }

    origin = point(0, 0);
    right = (point(grid, 0) - origin) / width;
    down = (point(0, grid) - origin) / height;
  }

  final native.PDFium engine;
  final native.FPDF_PAGE page;
  final _ExportFonts fonts;
  final Arena arena;
  late final double width;
  late final double height;
  late final Offset origin;
  late final Offset right;
  late final Offset down;

  Offset _point(Offset p) => origin + right * p.dx + down * p.dy;

  void draw(PdfEditDocument doc, int number, List<OcrLineBox> ocr) {
    final pageRect = Rect.fromLTWH(0, 0, width, height);
    for (final edit in doc.textEditsOn(number)) {
      final rect = edit.rect.toCanvasRect(pageRect);
      _fill(
        rect.inflate(math.max(1.5, width * .0025)),
        Color(edit.coverColorArgb),
      );
      _textBlock(
        edit.editedText,
        rect,
        math.max(6, edit.fontSizeRatio * width),
        Color(edit.colorArgb),
        family: 'sans',
        bold: edit.bold,
        italic: edit.italic,
        lineHeight: 1.18,
      );
    }
    for (final markup in doc.markupsOn(number)) {
      final fill = markup.colorArgb == null
          ? annotationHighlightFill(markup.color)
          : Color(markup.colorArgb!);
      final stroke = markup.colorArgb == null
          ? annotationHighlightBorder(markup.color)
          : fill;
      for (final box in markup.rects) {
        final rect = box.toCanvasRect(pageRect);
        final lineWidth = math.max(.8, width * .0018);
        switch (markup.kind) {
          case PdfMarkupKind.highlight:
            _fill(rect, fill);
          case PdfMarkupKind.underline:
            _stroke([rect.bottomLeft, rect.bottomRight], stroke, lineWidth);
          case PdfMarkupKind.strikeout:
            _stroke([rect.centerLeft, rect.centerRight], stroke, lineWidth);
          case PdfMarkupKind.squiggly:
            final step = math.max(1.5, lineWidth * 2);
            _stroke(
              [
                for (var i = 0; i <= (rect.width / step).ceil(); i++)
                  Offset(
                    math.min(rect.right, rect.left + step * i),
                    rect.bottom + (i.isEven ? 0 : -step * .55),
                  ),
              ],
              stroke,
              lineWidth,
            );
        }
      }
    }
    for (final stroke in doc.strokesOn(number)) {
      final points = [
        for (final point in stroke.points) point.toCanvasOffset(pageRect),
      ];
      if (points.isEmpty) continue;
      final baseWidth = math.max(1.0, stroke.strokeWidth * width);
      if (points.length == 1) points.add(points.first + const Offset(.01, 0));
      _stroke(
        points,
        Color(stroke.colorArgb),
        stroke.isHighlighter ? baseWidth * 2.4 : baseWidth,
      );
    }
    for (final box in doc.textBoxesOn(number)) {
      final rect = box.rect.toCanvasRect(pageRect);
      if (box.backgroundArgb != 0) _fill(rect, Color(box.backgroundArgb));
      final pad = math.max(3.0, width * .006);
      _textBlock(
        box.text,
        rect.deflate(pad),
        math.max(7, box.fontSizeRatio * width),
        Color(box.colorArgb),
        family: box.fontFamily,
        bold: box.bold,
        italic: box.italic,
        lineHeight: 1.32,
      );
    }
    for (final line in ocr) {
      final rect = Rect.fromLTRB(
        line.left * width,
        line.top * height,
        line.right * width,
        line.bottom * height,
      );
      if (rect.isEmpty || line.text.trim().isEmpty) continue;
      // Keeping a single text run per line preserves the recognizer's spaces
      // in readers that infer word boundaries differently from PDFium.
      _textLine(
        normalizeOcrText(line.text),
        rect.bottomLeft,
        rect.height,
        const Color(0xff000000),
        family: 'sans',
        bold: false,
        italic: false,
        invisible: true,
        fitWidth: rect.width,
      );
    }
  }

  void _fill(Rect rect, Color color) {
    if (rect.isEmpty || color.a == 0) return;
    _path([rect.topLeft, rect.topRight, rect.bottomRight, rect.bottomLeft], (
      path,
    ) {
      _check(engine.FPDFPath_Close(path), 'close a filled path');
      final (r, g, b, a) = _channels(color);
      _check(
        engine.FPDFPageObj_SetFillColor(path, r, g, b, a),
        'set fill color',
      );
      _check(engine.FPDFPath_SetDrawMode(path, 2, 0), 'set the path fill');
    });
  }

  void _stroke(List<Offset> points, Color color, double weight) {
    if (points.length < 2 || color.a == 0) return;
    _path(points, (path) {
      final (r, g, b, a) = _channels(color);
      _check(
        engine.FPDFPageObj_SetStrokeColor(path, r, g, b, a),
        'set stroke color',
      );
      _check(
        engine.FPDFPageObj_SetStrokeWidth(path, weight),
        'set stroke width',
      );
      _check(engine.FPDFPageObj_SetLineCap(path, 1), 'set a round line cap');
      _check(engine.FPDFPageObj_SetLineJoin(path, 1), 'set a round line join');
      _check(engine.FPDFPath_SetDrawMode(path, 0, 1), 'set the path stroke');
    });
  }

  void _path(List<Offset> points, void Function(native.FPDF_PAGEOBJECT) style) {
    final start = _point(points.first);
    final path = engine.FPDFPageObj_CreateNewPath(start.dx, start.dy);
    if (path == ffi.nullptr) throw StateError('Could not create a PDF path.');
    try {
      for (final point in points.skip(1).map(_point)) {
        _check(
          engine.FPDFPath_LineTo(path, point.dx, point.dy),
          'extend a path',
        );
      }
      style(path);
    } catch (_) {
      engine.FPDFPageObj_Destroy(path);
      rethrow;
    }
    _check(engine.FPDFPage_InsertObject(page, path), 'insert a path');
  }

  void _textBlock(
    String value,
    Rect rect,
    double size,
    Color color, {
    required String family,
    required bool bold,
    required bool italic,
    required double lineHeight,
  }) {
    if (rect.isEmpty || value.trim().isEmpty) return;
    var baseline = rect.top + size;
    final leading = size * lineHeight;
    final font = _fontFor(value, family, bold, italic);
    final glyphWidth = arena<ffi.Float>();
    final widths = <int, double>{};
    double advance(int rune) => widths.putIfAbsent(rune, () {
      final ok = engine.FPDFFont_GetGlyphWidth(font, rune, size, glyphWidth);
      return ok == 0 || glyphWidth.value <= 0 ? size * .55 : glyphWidth.value;
    });
    for (final line in value.replaceAll('\r', '').split('\n')) {
      var current = StringBuffer();
      var occupied = 0.0;
      void emit() {
        if (baseline <= rect.bottom && current.isNotEmpty) {
          _textLine(
            current.toString().trimRight(),
            Offset(rect.left, baseline),
            size,
            color,
            family: family,
            bold: bold,
            italic: italic,
            fontOverride: font,
          );
        }
        current = StringBuffer();
        occupied = 0;
        baseline += leading;
      }

      for (final token in RegExp(r'\S+|\s+').allMatches(line)) {
        final value = token.group(0)!;
        final measured = value.runes.fold(
          0.0,
          (sum, rune) => sum + advance(rune),
        );
        if (current.isNotEmpty &&
            occupied + measured > rect.width &&
            value.trim().isNotEmpty) {
          emit();
        }
        for (final rune in value.runes) {
          if (current.isNotEmpty && occupied + advance(rune) > rect.width) {
            emit();
          }
          if (current.isEmpty && rune == 32) continue;
          current.writeCharCode(rune);
          occupied += advance(rune);
        }
      }
      emit();
      if (baseline > rect.bottom) break;
    }
  }

  native.FPDF_FONT _fontFor(
    String text,
    String family,
    bool bold,
    bool italic,
  ) {
    if (_needsFallback(text)) return fonts.get('fallback');
    final name = switch (family) {
      'serif' =>
        bold
            ? (italic ? 'Times-BoldItalic' : 'Times-Bold')
            : (italic ? 'Times-Italic' : 'Times-Roman'),
      'monospace' =>
        bold
            ? (italic ? 'Courier-BoldOblique' : 'Courier-Bold')
            : (italic ? 'Courier-Oblique' : 'Courier'),
      _ =>
        bold
            ? (italic ? 'Helvetica-BoldOblique' : 'Helvetica-Bold')
            : (italic ? 'Helvetica-Oblique' : 'Helvetica'),
    };
    return fonts.get(name);
  }

  void _textLine(
    String value,
    Offset baseline,
    double size,
    Color color, {
    required String family,
    required bool bold,
    required bool italic,
    native.FPDF_FONT? fontOverride,
    bool invisible = false,
    double? fitWidth,
  }) {
    if (value.isEmpty) return;
    final font = fontOverride ?? _fontFor(value, family, bold, italic);
    final text = engine.FPDFPageObj_CreateTextObj(fonts.doc, font, size);
    if (text == ffi.nullptr) throw StateError('Could not create PDF text.');
    try {
      using((local) {
        final units = value.codeUnits;
        final buffer = local<ffi.Uint16>(units.length + 1);
        buffer.asTypedList(units.length).setAll(0, units);
        _check(engine.FPDFText_SetText(text, buffer.cast()), 'encode the text');
        final (r, g, b, a) = _channels(color);
        _check(
          engine.FPDFPageObj_SetFillColor(text, r, g, b, a),
          'set text color',
        );
        var horizontalScale = 1.0;
        if (invisible) {
          _check(
            engine.FPDFTextObj_SetTextRenderMode(
              text,
              native.FPDF_TEXT_RENDERMODE.FPDF_TEXTRENDERMODE_INVISIBLE,
            ),
            'hide OCR text',
          );
          final l = local<ffi.Float>();
          final bottom = local<ffi.Float>();
          final r = local<ffi.Float>();
          final top = local<ffi.Float>();
          if (engine.FPDFPageObj_GetBounds(text, l, bottom, r, top) != 0 &&
              r.value > l.value &&
              fitWidth != null) {
            horizontalScale = fitWidth / (r.value - l.value);
          }
        }
        final point = _point(baseline);
        engine.FPDFPageObj_Transform(
          text,
          right.dx * horizontalScale,
          right.dy * horizontalScale,
          -down.dx,
          -down.dy,
          point.dx,
          point.dy,
        );
      });
    } catch (_) {
      engine.FPDFPageObj_Destroy(text);
      rethrow;
    }
    _check(engine.FPDFPage_InsertObject(page, text), 'insert text');
  }

  (int, int, int, int) _channels(Color color) {
    final argb = color.toARGB32();
    return ((argb >> 16) & 255, (argb >> 8) & 255, argb & 255, argb >> 24);
  }
}
