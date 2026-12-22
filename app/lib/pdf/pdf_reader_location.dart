import 'package:flutter/widgets.dart';

import 'pdf_fit.dart';

/// How the user sized the PDF page when their reading state was captured.
enum PdfZoomMode { free, fitWidth, fitPage, actualSize }

/// A device-independent point within a PDF page, including both the legacy
/// fit-relative zoom ratio and optional explicit free-zoom / view-mode fields.
/// Stored as an optional field in the existing reading record (`schema: 1`).
class PdfReaderLocation {
  const PdfReaderLocation({
    required this.page,
    required this.x,
    required this.y,
    required this.zoomRatio,
    this.zoomMode,
    this.absoluteZoom,
  });

  final int page;
  final double x;
  final double y;
  final double zoomRatio;
  final PdfZoomMode? zoomMode;
  final double? absoluteZoom;

  factory PdfReaderLocation.capture({
    required int page,
    required Rect pageRect,
    required Rect viewport,
    required double zoom,
    required double fitWidth,
    PdfZoomMode? zoomMode,
  }) => PdfReaderLocation(
    page: page,
    x: (viewport.left - pageRect.left) / pageRect.width,
    y: (viewport.top - pageRect.top) / pageRect.height,
    zoomRatio: zoom / fitWidth,
    zoomMode: zoomMode,
    absoluteZoom: zoomMode == null ? null : zoom,
  );

  ({Offset offset, double zoom}) restore(
    Rect pageRect,
    double fitWidth, {
    Size? viewSize,
  }) {
    final double targetZoom;
    switch (zoomMode) {
      case PdfZoomMode.fitWidth:
        targetZoom = fitWidth.clamp(kPdfMinZoomScale, kPdfMaxZoomScale);
      case PdfZoomMode.fitPage:
        targetZoom = viewSize != null
            ? documentFitPageZoom(viewSize, pageRect)
            : (absoluteZoom ?? (zoomRatio * fitWidth)).clamp(
                kPdfMinZoomScale,
                kPdfMaxZoomScale,
              );
      case PdfZoomMode.actualSize:
        targetZoom = kPdfActualSizeZoom;
      case PdfZoomMode.free:
        targetZoom = (absoluteZoom ?? (zoomRatio * fitWidth)).clamp(
          kPdfMinZoomScale,
          kPdfMaxZoomScale,
        );
      case null:
        targetZoom = zoomRatio * fitWidth;
    }
    return (
      offset: Offset(
        pageRect.left + x * pageRect.width,
        pageRect.top + y * pageRect.height,
      ),
      zoom: targetZoom,
    );
  }

  Map<String, dynamic> toJson() => {
    'schema': 1,
    'page': page,
    'x': x,
    'y': y,
    'zoomRatio': zoomRatio,
    if (zoomMode != null) 'zoomMode': zoomMode!.name,
    if (absoluteZoom != null) 'absoluteZoom': absoluteZoom,
  };

  static PdfReaderLocation? fromJson(Object? raw) {
    if (raw is! Map ||
        raw['schema'] != 1 ||
        raw['page'] is! int ||
        (raw['page'] as int) < 1) {
      return null;
    }
    final x = raw['x'], y = raw['y'], z = raw['zoomRatio'];
    if (x is! num ||
        y is! num ||
        z is! num ||
        !x.isFinite ||
        !y.isFinite ||
        !z.isFinite ||
        x.abs() > 4 ||
        y.abs() > 4 ||
        z < .1 ||
        z > 20) {
      return null;
    }
    PdfZoomMode? parsedMode;
    final rawMode = raw['zoomMode'];
    if (rawMode is String) {
      for (final m in PdfZoomMode.values) {
        if (m.name == rawMode) {
          parsedMode = m;
          break;
        }
      }
    }
    double? parsedAbs;
    final rawAbs = raw['absoluteZoom'];
    if (rawAbs is num && rawAbs.isFinite && rawAbs >= 0.05 && rawAbs <= 12.0) {
      parsedAbs = rawAbs.toDouble();
    }
    return PdfReaderLocation(
      page: raw['page'] as int,
      x: x.toDouble(),
      y: y.toDouble(),
      zoomRatio: z.toDouble(),
      zoomMode: parsedMode,
      absoluteZoom: parsedAbs,
    );
  }
}
