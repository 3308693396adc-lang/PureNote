import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import '../ui/annotation_rich_widgets.dart';
import 'pdf_annotations.dart';
import 'pdf_ocr_service.dart';

/// Shared page-layer renderer used both by [PdfViewerParams.pagePaintCallbacks]
/// (live interactive viewing) and by [PdfExportService] (flattening edits into
/// exported PDF pages).
void paintPdfEditLayerOnPage({
  required ui.Canvas canvas,
  required Rect pageRect,
  required int pageNumber,
  required PdfEditDocument editDoc,
  PdfInkStroke? activeStroke,
  PdfOcrSelection? ocrSelection,
  List<PdfOcrSearchMatch> ocrSearchMatches = const [],
  int? activeOcrSearchIndex,
  String? selectedItemId,
  String? hiddenTextBoxId,
  PdfNormRect? textBoxDragRect,
  bool showOriginalEditFrames = false,
}) {
  // 1. Original PDF text edits (paint paper mask first, then replacement text).
  for (final edit in editDoc.textEditsOn(pageNumber)) {
    final r = edit.rect.toCanvasRect(pageRect);
    final pad = math.max(1.5, pageRect.width * 0.0025);
    final coverRect = r.inflate(pad);
    canvas.drawRect(
      coverRect,
      Paint()
        ..color = Color(edit.coverColorArgb)
        ..style = PaintingStyle.fill,
    );
    if (showOriginalEditFrames || edit.id == selectedItemId) {
      canvas.drawRect(
        coverRect,
        Paint()
          ..color = const Color(0xFF2563EB).withValues(alpha: 0.55)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.1,
      );
    }
    if (edit.editedText.isNotEmpty) {
      final fontSize = math.max(6.0, edit.fontSizeRatio * pageRect.width);
      final tp = TextPainter(
        text: TextSpan(
          text: edit.editedText,
          style: TextStyle(
            color: Color(edit.colorArgb),
            fontSize: fontSize,
            fontWeight: edit.bold ? FontWeight.w700 : FontWeight.w400,
            fontStyle: edit.italic ? FontStyle.italic : FontStyle.normal,
            height: 1.18,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: math.max(24.0, r.width + pad * 2));
      tp.paint(canvas, Offset(r.left, r.top));
    }
  }

  // 2. Highlight & line markups (reusing PureNote annotation highlight palette).
  for (final markup in editDoc.markupsOn(pageNumber)) {
    final baseColor = markup.colorArgb != null
        ? Color(markup.colorArgb!)
        : annotationHighlightFill(markup.color);
    final strokeColor = markup.colorArgb != null
        ? Color(markup.colorArgb!)
        : annotationHighlightBorder(markup.color);
    final isSelected = markup.id == selectedItemId;

    for (final norm in markup.rects) {
      final r = norm.toCanvasRect(pageRect);
      if (r.isEmpty) continue;
      switch (markup.kind) {
        case PdfMarkupKind.highlight:
          final fillPaint = Paint()
            ..color = baseColor.withValues(alpha: 0.44)
            ..style = PaintingStyle.fill
            ..blendMode = BlendMode.multiply;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              r.inflate(math.max(1.0, r.height * 0.06)),
              Radius.circular(math.min(4.0, r.height * 0.2)),
            ),
            fillPaint,
          );
          if (isSelected) {
            canvas.drawRect(
              r,
              Paint()
                ..color = strokeColor
                ..style = PaintingStyle.stroke
                ..strokeWidth = 1.4,
            );
          }
        case PdfMarkupKind.underline:
          final lineW = math.max(1.5, r.height * 0.11);
          canvas.drawLine(
            Offset(r.left, r.bottom - lineW * 0.3),
            Offset(r.right, r.bottom - lineW * 0.3),
            Paint()
              ..color = strokeColor
              ..strokeWidth = lineW
              ..strokeCap = StrokeCap.round,
          );
        case PdfMarkupKind.strikeout:
          final lineW = math.max(1.5, r.height * 0.1);
          final midY = r.top + r.height * 0.52;
          canvas.drawLine(
            Offset(r.left, midY),
            Offset(r.right, midY),
            Paint()
              ..color = strokeColor
              ..strokeWidth = lineW
              ..strokeCap = StrokeCap.round,
          );
        case PdfMarkupKind.squiggly:
          final lineW = math.max(1.3, r.height * 0.09);
          final amp = math.max(1.5, r.height * 0.11);
          final step = math.max(3.5, amp * 2.2);
          final baseY = r.bottom - amp * 0.4;
          final path = Path()..moveTo(r.left, baseY);
          var x = r.left;
          var up = true;
          while (x < r.right) {
            final nx = math.min(r.right, x + step);
            final mx = (x + nx) * 0.5;
            path.quadraticBezierTo(
              mx,
              up ? baseY - amp : baseY + amp,
              nx,
              baseY,
            );
            x = nx;
            up = !up;
          }
          canvas.drawPath(
            path,
            Paint()
              ..color = strokeColor
              ..style = PaintingStyle.stroke
              ..strokeWidth = lineW
              ..strokeCap = StrokeCap.round,
          );
      }
    }

    // Small comment badge when markup carries a rich note.
    if (markup.comment.trim().isNotEmpty && markup.rects.isNotEmpty) {
      final first = markup.rects.first.toCanvasRect(pageRect);
      final dotCenter = Offset(
        math.min(pageRect.right - 6, first.right + 4),
        math.max(pageRect.top + 6, first.top + 4),
      );
      canvas.drawCircle(
        dotCenter,
        math.max(3.5, pageRect.width * 0.006),
        Paint()..color = strokeColor,
      );
    }
  }

  // 3. Freehand ink strokes (+ active live stroke if drawing on this page).
  final strokes = editDoc.strokesOn(pageNumber);
  for (final stroke in strokes) {
    _paintInkStroke(canvas, pageRect, stroke);
  }
  if (activeStroke != null && activeStroke.page == pageNumber) {
    _paintInkStroke(canvas, pageRect, activeStroke);
  }

  // 4. Free-positioned text boxes.
  for (final box in editDoc.textBoxesOn(pageNumber)) {
    if (hiddenTextBoxId != null && box.id == hiddenTextBoxId) continue;
    final isSelected = box.id == selectedItemId;
    final r = (isSelected ? textBoxDragRect ?? box.rect : box.rect)
        .toCanvasRect(pageRect);
    final radius = Radius.circular(math.max(4.0, pageRect.width * 0.008));
    final rrect = RRect.fromRectAndRadius(r, radius);
    if (box.backgroundArgb != 0) {
      canvas.drawRRect(
        rrect,
        Paint()
          ..color = Color(box.backgroundArgb)
          ..style = PaintingStyle.fill,
      );
    }
    if (isSelected) {
      canvas.drawRRect(
        rrect,
        Paint()
          ..color = const Color(0xFF2563EB)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6,
      );
    }
    final pad = math.max(3.0, pageRect.width * 0.006);
    final fontSize = math.max(7.0, box.fontSizeRatio * pageRect.width);
    final tp = TextPainter(
      text: TextSpan(
        text: box.text,
        style: TextStyle(
          color: Color(box.colorArgb),
          fontFamily: switch (box.fontFamily) {
            'serif' => Platform.isWindows ? 'Times New Roman' : 'serif',
            'monospace' => Platform.isWindows ? 'Consolas' : 'monospace',
            _ => null,
          },
          fontSize: fontSize,
          fontWeight: box.bold ? FontWeight.w700 : FontWeight.w400,
          fontStyle: box.italic ? FontStyle.italic : FontStyle.normal,
          height: 1.32,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: math.max(16.0, r.width - pad * 2));
    canvas.save();
    canvas.clipRRect(rrect);
    tp.paint(canvas, Offset(r.left + pad, r.top + pad));
    canvas.restore();
    if (isSelected) {
      canvas.drawCircle(
        r.bottomRight,
        4.5,
        Paint()..color = const Color(0xFF2563EB),
      );
    }
  }

  // 5. Scanned OCR search matches (if any).
  for (var i = 0; i < ocrSearchMatches.length; i++) {
    final match = ocrSearchMatches[i];
    if (match.pageNumber != pageNumber) continue;
    final active = activeOcrSearchIndex == i;
    final fill = Paint()
      ..color = active ? const Color(0x99F59E0B) : const Color(0x55FACC15)
      ..style = PaintingStyle.fill;
    final border = active
        ? (Paint()
            ..color = const Color(0xFFD97706)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.4)
        : null;
    for (final norm in match.normalizedRects) {
      final r = Rect.fromLTRB(
        pageRect.left + norm.left * pageRect.width,
        pageRect.top + norm.top * pageRect.height,
        pageRect.left + norm.right * pageRect.width,
        pageRect.top + norm.bottom * pageRect.height,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(r, const Radius.circular(2.5)),
        fill,
      );
      if (border != null) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(r, const Radius.circular(2.5)),
          border,
        );
      }
    }
  }

  // 6. Active OCR text selection overlay (for scanned PDFs).
  if (ocrSelection != null &&
      ocrSelection.pageNumber == pageNumber &&
      ocrSelection.isNotEmpty) {
    final selPaint = Paint()
      ..color = const Color(0x553B82F6)
      ..style = PaintingStyle.fill;
    for (final norm in ocrSelection.normalizedRects) {
      final r = Rect.fromLTRB(
        pageRect.left + norm.left * pageRect.width,
        pageRect.top + norm.top * pageRect.height,
        pageRect.left + norm.right * pageRect.width,
        pageRect.top + norm.bottom * pageRect.height,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(r, const Radius.circular(2.5)),
        selPaint,
      );
    }
  }
}

void _paintInkStroke(ui.Canvas canvas, Rect pageRect, PdfInkStroke stroke) {
  final pts = stroke.points;
  if (pts.isEmpty) return;
  final width = math.max(1.0, stroke.strokeWidth * pageRect.width);
  final paint = Paint()
    ..color = Color(stroke.colorArgb).withValues(
      alpha: stroke.isHighlighter ? (stroke.opacity * 0.42) : stroke.opacity,
    )
    ..style = PaintingStyle.stroke
    ..strokeWidth = stroke.isHighlighter ? width * 2.4 : width
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  if (stroke.isHighlighter) {
    paint.blendMode = BlendMode.multiply;
  }

  if (pts.length == 1) {
    final o = pts.first.toCanvasOffset(pageRect);
    canvas.drawCircle(
      o,
      paint.strokeWidth * 0.5,
      Paint()
        ..color = paint.color
        ..style = PaintingStyle.fill,
    );
    return;
  }

  final path = Path();
  final first = pts.first.toCanvasOffset(pageRect);
  path.moveTo(first.dx, first.dy);
  for (var i = 1; i < pts.length - 1; i++) {
    final cur = pts[i].toCanvasOffset(pageRect);
    final next = pts[i + 1].toCanvasOffset(pageRect);
    final mid = Offset((cur.dx + next.dx) * 0.5, (cur.dy + next.dy) * 0.5);
    path.quadraticBezierTo(cur.dx, cur.dy, mid.dx, mid.dy);
  }
  final last = pts.last.toCanvasOffset(pageRect);
  path.lineTo(last.dx, last.dy);
  canvas.drawPath(path, paint);
}

/// Converts a viewport-local point on [PdfViewer] into `(pageNumber, normPoint)`
/// if the point lies inside a visible PDF page.
({int pageNumber, Offset normPoint, Rect pageRectInDoc})?
hitTestPdfPageAtLocal({
  required PdfViewerController controller,
  required Offset localPosition,
}) {
  if (!controller.isReady) return null;
  final docPoint = controller.localToDocument(localPosition);
  final layouts = controller.layout.pageLayouts;
  for (var i = 0; i < layouts.length; i++) {
    final rect = layouts[i];
    if (rect.contains(docPoint) && rect.width > 0 && rect.height > 0) {
      final nx = ((docPoint.dx - rect.left) / rect.width).clamp(0.0, 1.0);
      final ny = ((docPoint.dy - rect.top) / rect.height).clamp(0.0, 1.0);
      return (
        pageNumber: i + 1,
        normPoint: Offset(nx, ny),
        pageRectInDoc: rect,
      );
    }
  }
  return null;
}

/// Converts a viewport-local point clamped to a specific [pageNumber]'s bounds
/// (used while dragging a stroke or selection box so fast moves stay smooth).
Offset? localToNormOnPage({
  required PdfViewerController controller,
  required int pageNumber,
  required Offset localPosition,
}) {
  if (!controller.isReady) return null;
  final layouts = controller.layout.pageLayouts;
  if (pageNumber < 1 || pageNumber > layouts.length) return null;
  final docPoint = controller.localToDocument(localPosition);
  final rect = layouts[pageNumber - 1];
  if (rect.width <= 0 || rect.height <= 0) return null;
  return Offset(
    ((docPoint.dx - rect.left) / rect.width).clamp(0.0, 1.0),
    ((docPoint.dy - rect.top) / rect.height).clamp(0.0, 1.0),
  );
}
