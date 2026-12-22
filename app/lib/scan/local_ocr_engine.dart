import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';

import '../pdf/pdf_file_access.dart';
import '../scan/scan_service.dart';
import 'pdf_ocr_layout.dart';
import '../vault/vault_repository.dart';

/// Hard byte ceiling enforced by [ScanService.saveEdited] and Android
/// `ScanBridge.kt` (`8 * 1024 * 1024` bytes, valid PNG signature).
const int maxOcrPngBytes = 8 * 1024 * 1024;

/// Hard per-side pixel ceiling enforced by [ScanService.saveEdited] and
/// Android `ScanBridge.kt` (`2560` px).
const int maxOcrTileDimension = 2560;

/// Minimum short-side pixel resolution kept during whole-page downscaling
/// before switching to overlapping sub-tile recognition.
const int minWholePageReadableSide = 900;

/// Minimum pixel size on the longer side of a fallback sub-tile so characters
/// are never silently crushed into unreadable blur.
const int minSubTileReadableSide = 480;

/// Thrown when a PDF page image cannot fit within the platform OCR PNG limit
/// without destroying text legibility or exceeding safe tile bounds.
class OcrImageLimitException implements Exception {
  const OcrImageLimitException(this.message);

  final String message;

  @override
  String toString() => 'OcrImageLimitException: $message';
}

/// Planned sub-region (in virtual rendered page pixels) for [PdfPage.render].
class OcrRenderTile {
  const OcrRenderTile({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.fullWidth,
    required this.fullHeight,
  });

  final int x;
  final int y;
  final int width;
  final int height;
  final double fullWidth;
  final double fullHeight;
}

/// Plans either a single whole-page render or overlapping tiles (top-to-bottom,
/// left-to-right) when a very tall/wide/large-format scanned page would lose
/// text legibility if squeezed into a single [maxTilePixels] square.
List<OcrRenderTile> planOcrRenderTiles({
  required double pageWidth,
  required double pageHeight,
  int maxTilePixels = 2200,
}) {
  if (!pageWidth.isFinite ||
      !pageHeight.isFinite ||
      pageWidth <= 0 ||
      pageHeight <= 0) {
    throw OcrImageLimitException(
      'Invalid PDF page dimensions (${pageWidth}x$pageHeight pt).',
    );
  }
  final tileCap = maxTilePixels.clamp(256, maxOcrTileDimension);
  final maxSidePt = math.max(pageWidth, pageHeight);
  final minSidePt = math.min(pageWidth, pageHeight);
  final aspect = maxSidePt / minSidePt;
  if (aspect > 24.0) {
    throw OcrImageLimitException(
      'PDF page aspect ratio (${aspect.toStringAsFixed(1)}:1) exceeds safe OCR '
      'tiling bounds; split or crop the page before OCR.',
    );
  }

  final wholeScale = tileCap / maxSidePt;
  final wholeShortPx = minSidePt * wholeScale;
  final needsTiling =
      (aspect > 1.85 && wholeShortPx < math.min(1350.0, tileCap * 0.68)) ||
      (minSidePt >= 1200.0 && maxSidePt >= 1800.0 && wholeShortPx < 1500.0);

  if (!needsTiling) {
    final fullW = (pageWidth * wholeScale).round().clamp(1, tileCap);
    final fullH = (pageHeight * wholeScale).round().clamp(1, tileCap);
    return [
      OcrRenderTile(
        x: 0,
        y: 0,
        width: fullW,
        height: fullH,
        fullWidth: fullW.toDouble(),
        fullHeight: fullH.toDouble(),
      ),
    ];
  }

  // Choose a virtual canvas scale that keeps the short side readable while
  // capping the long side to at most 6 tiles' worth of pixels.
  final desiredShortPx = math.min(
    tileCap.toDouble(),
    math.max(1500.0, minSidePt * 2.2),
  );
  var virtualScale = desiredShortPx / minSidePt;
  final maxVirtualLongPx = tileCap * 5.2;
  if (maxSidePt * virtualScale > maxVirtualLongPx) {
    virtualScale = maxVirtualLongPx / maxSidePt;
  }

  final fullW = math.max(1, (pageWidth * virtualScale).round());
  final fullH = math.max(1, (pageHeight * virtualScale).round());
  final overlap = (tileCap * 0.08).round().clamp(48, 180);

  List<({int start, int length})> axisSlices(int total) {
    if (total <= tileCap) return [(start: 0, length: total)];
    final slices = <({int start, int length})>[];
    final stride = math.max(1, tileCap - overlap);
    var pos = 0;
    while (pos < total) {
      final remaining = total - pos;
      if (remaining <= tileCap) {
        final alignedStart = math.max(0, total - tileCap);
        if (slices.isEmpty || alignedStart > slices.last.start) {
          slices.add((start: alignedStart, length: total - alignedStart));
        }
        break;
      }
      slices.add((start: pos, length: tileCap));
      pos += stride;
    }
    return slices;
  }

  final xSlices = axisSlices(fullW);
  final ySlices = axisSlices(fullH);
  if (xSlices.length * ySlices.length > 16) {
    throw OcrImageLimitException(
      'Scanned page requires ${xSlices.length * ySlices.length} OCR tiles '
      '(limit 16); crop or split the oversized page.',
    );
  }

  final tiles = <OcrRenderTile>[];
  for (final ys in ySlices) {
    for (final xs in xSlices) {
      tiles.add(
        OcrRenderTile(
          x: xs.start,
          y: ys.start,
          width: xs.length,
          height: ys.length,
          fullWidth: fullW.toDouble(),
          fullHeight: fullH.toDouble(),
        ),
      );
    }
  }
  return tiles;
}

/// Converts raw BGRA8888 pixels from PDFium into a white-composited 1-channel
/// grayscale [img.Image]. Single-channel grayscale preserves crisp character
/// edges while cutting uncompressed pixel volume by 75% vs 4-channel RGBA.
img.Image grayscaleImageFromBgra({
  required Uint8List bgraPixels,
  required int width,
  required int height,
}) {
  if (width <= 0 || height <= 0) {
    throw OcrImageLimitException(
      'Rendered OCR bitmap has invalid dimensions (${width}x$height).',
    );
  }
  final pixelCount = width * height;
  if (bgraPixels.length < pixelCount * 4) {
    throw OcrImageLimitException(
      'Rendered OCR bitmap buffer is truncated '
      '(${bgraPixels.length} < ${pixelCount * 4} bytes).',
    );
  }
  final gray = Uint8List(pixelCount);
  for (var p = 0, i = 0; p < pixelCount; p++, i += 4) {
    final b = bgraPixels[i];
    final g = bgraPixels[i + 1];
    final r = bgraPixels[i + 2];
    final a = bgraPixels[i + 3];
    if (a == 255) {
      gray[p] = (77 * r + 150 * g + 29 * b) >> 8;
    } else if (a == 0) {
      gray[p] = 255;
    } else {
      final inv = 255 - a;
      final rw = (r * a + 255 * inv) ~/ 255;
      final gw = (g * a + 255 * inv) ~/ 255;
      final bw = (b * a + 255 * inv) ~/ 255;
      gray[p] = (77 * rw + 150 * gw + 29 * bw) >> 8;
    }
  }
  return img.Image.fromBytes(
    width: width,
    height: height,
    bytes: gray.buffer,
    numChannels: 1,
  );
}

/// Gently stretches contrast on low-contrast or yellowed/gray-background
/// scanned pages while leaving crisp high-contrast pages untouched. Preserves
/// anti-aliased glyph edges (no harsh thresholding) for higher OCR accuracy.
img.Image enhanceOcrGrayscale(img.Image gray) {
  if (gray.numChannels != 1 || gray.width < 16 || gray.height < 16) return gray;
  final raw = gray.toUint8List();
  final total = raw.length;
  if (total < 256) return gray;

  // Sample up to ~32k pixels in a stride for fast histogram computation.
  final step = math.max(1, total ~/ 32768);
  final hist = List<int>.filled(256, 0);
  var sampled = 0;
  for (var i = 0; i < total; i += step) {
    hist[raw[i]]++;
    sampled++;
  }
  if (sampled == 0) return gray;

  int percentile(double p) {
    final target = (sampled * p).round();
    var acc = 0;
    for (var v = 0; v < 256; v++) {
      acc += hist[v];
      if (acc >= target) return v;
    }
    return 255;
  }

  final low = percentile(0.02);
  final high = percentile(0.95);
  final span = high - low;
  // Skip flat/blank pages or already crisp black-on-white scans.
  if (span < 20 || (low <= 32 && high >= 232)) return gray;

  // Map [low, high] -> [10, 250] to brighten gray paper without clipping strokes.
  final lut = Uint8List(256);
  final scale = 240.0 / span;
  for (var v = 0; v < 256; v++) {
    lut[v] = (10.0 + (v - low) * scale).round().clamp(0, 255);
  }
  final out = Uint8List(total);
  for (var i = 0; i < total; i++) {
    out[i] = lut[raw[i]];
  }
  return img.Image.fromBytes(
    width: gray.width,
    height: gray.height,
    bytes: out.buffer,
    numChannels: 1,
  );
}

/// Converts an arbitrary [img.Image] (e.g. 3/4-channel RGBA) into a white-backed
/// 1-channel grayscale image if needed.
img.Image ensureGrayscaleOcrImage(img.Image source) {
  if (source.numChannels == 1 && source.format == img.Format.uint8) {
    return source;
  }
  final out = img.Image(
    width: source.width,
    height: source.height,
    numChannels: 1,
  );
  for (final pixel in source) {
    final a = source.numChannels >= 4 ? pixel.aNormalized : 1.0;
    final r = pixel.r * a + 255.0 * (1.0 - a);
    final g = pixel.g * a + 255.0 * (1.0 - a);
    final b = pixel.b * a + 255.0 * (1.0 - a);
    final lum = (0.299 * r + 0.587 * g + 0.114 * b).round().clamp(0, 255);
    out.setPixelR(pixel.x, pixel.y, lum);
  }
  return out;
}

/// Encodes [source] into one or more PNG payloads guaranteed to satisfy both
/// `bytes.length <= maxPngBytes` and `width, height <= maxTileDimension`.
///
/// Strategy:
/// 1. Composite to 1-channel grayscale and clamp to [maxTileDimension] when the
///    short side remains legible.
/// 2. Try lossless PNG compression (`level: 6`), then gentle anti-aliased
///    downscaling (`0.85x`, `0.72x`) while preserving character clarity.
/// 3. If a single PNG would still exceed [maxPngBytes] (or require excessive
///    blurring), split the image into overlapping sub-tiles in reading order.
/// 4. If even the smallest readable sub-tile exceeds [maxPngBytes], throw
///    [OcrImageLimitException] rather than truncating or returning unreadable blur.
class OcrEncodedRegion {
  const OcrEncodedRegion({
    required this.bytes,
    this.normLeft = 0.0,
    this.normTop = 0.0,
    this.normWidth = 1.0,
    this.normHeight = 1.0,
  });

  final Uint8List bytes;
  final double normLeft;
  final double normTop;
  final double normWidth;
  final double normHeight;
}

List<OcrEncodedRegion> prepareOcrPngRegionsSync(
  img.Image source, {
  int maxPngBytes = maxOcrPngBytes,
  int maxTileDimension = maxOcrTileDimension,
  int pageNumber = 1,
}) {
  if (source.width <= 0 || source.height <= 0) {
    throw OcrImageLimitException(
      'Page $pageNumber image has empty dimensions (${source.width}x${source.height}).',
    );
  }
  if (maxPngBytes < 64) {
    throw OcrImageLimitException(
      'Page $pageNumber OCR PNG byte budget ($maxPngBytes B) is below valid PNG size.',
    );
  }
  final gray = ensureGrayscaleOcrImage(source);
  final safeCap = maxTileDimension.clamp(128, maxOcrTileDimension);
  return _encodeOrSplitTileRegions(
    gray,
    maxPngBytes: maxPngBytes,
    maxTileDimension: safeCap,
    pageNumber: pageNumber,
    depth: 0,
    normLeft: 0.0,
    normTop: 0.0,
    normWidth: 1.0,
    normHeight: 1.0,
  );
}

List<Uint8List> prepareOcrPngPayloadsSync(
  img.Image source, {
  int maxPngBytes = maxOcrPngBytes,
  int maxTileDimension = maxOcrTileDimension,
  int pageNumber = 1,
}) => [
  for (final region in prepareOcrPngRegionsSync(
    source,
    maxPngBytes: maxPngBytes,
    maxTileDimension: maxTileDimension,
    pageNumber: pageNumber,
  ))
    region.bytes,
];

List<OcrEncodedRegion> _encodeOrSplitTileRegions(
  img.Image gray, {
  required int maxPngBytes,
  required int maxTileDimension,
  required int pageNumber,
  required int depth,
  required double normLeft,
  required double normTop,
  required double normWidth,
  required double normHeight,
}) {
  final longest = math.max(gray.width, gray.height);
  final shortest = math.min(gray.width, gray.height);

  // If dimensions exceed the platform 2560px cap and scaling down would crush
  // the short side below readable resolution, split before downscaling.
  if (longest > maxTileDimension && depth < 2) {
    final downscaleShort = shortest * (maxTileDimension / longest);
    if (downscaleShort < minWholePageReadableSide &&
        longest >= minSubTileReadableSide * 2) {
      return _splitAndEncodeSubTileRegions(
        gray,
        maxPngBytes: maxPngBytes,
        maxTileDimension: maxTileDimension,
        pageNumber: pageNumber,
        depth: depth + 1,
        normLeft: normLeft,
        normTop: normTop,
        normWidth: normWidth,
        normHeight: normHeight,
      );
    }
  }

  final clamped = longest <= maxTileDimension
      ? gray
      : img.copyResize(
          gray,
          width: gray.width >= gray.height ? maxTileDimension : null,
          height: gray.height > gray.width ? maxTileDimension : null,
          interpolation: img.Interpolation.average,
        );

  Uint8List encode(img.Image target, int level) => Uint8List.fromList(
    img.PngEncoder(level: level, filter: img.PngFilter.sub).encode(target),
  );

  OcrEncodedRegion wrap(Uint8List bytes) => OcrEncodedRegion(
    bytes: bytes,
    normLeft: normLeft,
    normTop: normTop,
    normWidth: normWidth,
    normHeight: normHeight,
  );

  var encoded = encode(clamped, 6);
  if (encoded.length <= maxPngBytes) return [wrap(encoded)];

  // Try maximum Deflate compression at full clarity first.
  encoded = encode(clamped, 9);
  if (encoded.length <= maxPngBytes) return [wrap(encoded)];

  // Gentle anti-aliased downscaling steps while keeping readable text height.
  final minReadable = depth == 0
      ? math.min(
          minWholePageReadableSide,
          math.min(clamped.width, clamped.height),
        )
      : minSubTileReadableSide;
  const factors = <double>[0.85, 0.72, 0.60];
  int lastTriedBytes = encoded.length;
  for (final factor in factors) {
    final targetW = (clamped.width * factor).round();
    final targetH = (clamped.height * factor).round();
    final nextShort = math.min(targetW, targetH);
    final nextLong = math.max(targetW, targetH);
    if (targetW < 1 || targetH < 1) break;
    // On whole-page pass (depth == 0), prefer splitting into crisp sub-tiles
    // rather than shrinking below readable resolution.
    if (depth == 0 &&
        nextShort < minWholePageReadableSide &&
        math.max(gray.width, gray.height) >= minSubTileReadableSide * 2) {
      break;
    }
    if (depth > 0 && nextLong < minSubTileReadableSide && factor < 0.85) {
      break;
    }
    if (nextShort < minReadable && depth == 0) break;
    final resized = img.copyResize(
      clamped,
      width: targetW,
      height: targetH,
      interpolation: img.Interpolation.average,
    );
    final candidate = encode(resized, 9);
    lastTriedBytes = candidate.length;
    if (candidate.length <= maxPngBytes) return [wrap(candidate)];
  }

  // Fallback to overlapping sub-tiles so each tile stays under the byte cap
  // without sacrificing legibility or truncating any portion of the page.
  if (depth < 2 && math.max(gray.width, gray.height) >= 256) {
    return _splitAndEncodeSubTileRegions(
      gray,
      maxPngBytes: maxPngBytes,
      maxTileDimension: maxTileDimension,
      pageNumber: pageNumber,
      depth: depth + 1,
      normLeft: normLeft,
      normTop: normTop,
      normWidth: normWidth,
      normHeight: normHeight,
    );
  }

  throw OcrImageLimitException(
    'Page $pageNumber image (${gray.width}x${gray.height}px) still measures '
    '$lastTriedBytes bytes after grayscale compression and sub-tiling, '
    'exceeding the $maxPngBytes-byte OCR PNG limit.',
  );
}

List<OcrEncodedRegion> _splitAndEncodeSubTileRegions(
  img.Image gray, {
  required int maxPngBytes,
  required int maxTileDimension,
  required int pageNumber,
  required int depth,
  required double normLeft,
  required double normTop,
  required double normWidth,
  required double normHeight,
}) {
  // Split along the longer axis (or tall pages top-to-bottom) with an 8%
  // overlap band so lines crossing the cut boundary remain intact in at least
  // one sub-tile.
  final splitVertical = gray.height >= gray.width;
  final total = splitVertical ? gray.height : gray.width;
  final overlap = (total * 0.08).round().clamp(16, 160);
  final half = (total + overlap) ~/ 2;
  final secondStart = math.max(0, total - half);

  final firstCrop = splitVertical
      ? img.copyCrop(gray, x: 0, y: 0, width: gray.width, height: half)
      : img.copyCrop(gray, x: 0, y: 0, width: half, height: gray.height);
  final secondCrop = splitVertical
      ? img.copyCrop(
          gray,
          x: 0,
          y: secondStart,
          width: gray.width,
          height: total - secondStart,
        )
      : img.copyCrop(
          gray,
          x: secondStart,
          y: 0,
          width: total - secondStart,
          height: gray.height,
        );

  final firstRatio = half / total;
  final secondOffsetRatio = secondStart / total;
  final secondSizeRatio = (total - secondStart) / total;

  return [
    ..._encodeOrSplitTileRegions(
      firstCrop,
      maxPngBytes: maxPngBytes,
      maxTileDimension: maxTileDimension,
      pageNumber: pageNumber,
      depth: depth,
      normLeft: normLeft,
      normTop: normTop,
      normWidth: splitVertical ? normWidth : normWidth * firstRatio,
      normHeight: splitVertical ? normHeight * firstRatio : normHeight,
    ),
    ..._encodeOrSplitTileRegions(
      secondCrop,
      maxPngBytes: maxPngBytes,
      maxTileDimension: maxTileDimension,
      pageNumber: pageNumber,
      depth: depth,
      normLeft: splitVertical
          ? normLeft
          : normLeft + normWidth * secondOffsetRatio,
      normTop: splitVertical
          ? normTop + normHeight * secondOffsetRatio
          : normTop,
      normWidth: splitVertical ? normWidth : normWidth * secondSizeRatio,
      normHeight: splitVertical ? normHeight * secondSizeRatio : normHeight,
    ),
  ];
}

/// Merges recognized text across overlapping vertical/horizontal tiles while
/// deduplicating boundary lines repeated inside the overlap band.
String mergeOcrTileTexts(Iterable<String> tileTexts) {
  final mergedLines = <String>[];
  String norm(String line) =>
      line.replaceAll(RegExp(r'\s+'), '').trim().toLowerCase();

  for (final rawTile in tileTexts) {
    final incoming = [
      for (final line in rawTile.split('\n'))
        if (line.trim().isNotEmpty) line.trim(),
    ];
    if (incoming.isEmpty) continue;
    if (mergedLines.isEmpty) {
      mergedLines.addAll(incoming);
      continue;
    }

    final maxWindow = math.min(
      5,
      math.min(mergedLines.length, incoming.length),
    );
    var matchedOverlap = 0;
    for (var k = maxWindow; k >= 1; k--) {
      var allMatch = true;
      for (var i = 0; i < k; i++) {
        final prev = norm(mergedLines[mergedLines.length - k + i]);
        final next = norm(incoming[i]);
        if (prev.isEmpty || prev != next) {
          allMatch = false;
          break;
        }
      }
      if (allMatch) {
        matchedOverlap = k;
        break;
      }
    }
    mergedLines.addAll(incoming.skip(matchedOverlap));
  }
  return mergedLines.join('\n').trim();
}

/// Renders PDF pages without a text layer to images and runs the platform's
/// own OCR (Windows OCR / Android ML Kit). No network, no API key, no cost.
/// Text that is too short to be meaningful is flagged low-confidence instead
/// of being silently accepted.
class LocalOcrResult {
  const LocalOcrResult({required this.text, this.confidence, this.model = ''});
  final String text;
  final double? confidence;
  final String model;
}

class LocalPdfOcrEngine {
  LocalPdfOcrEngine(
    this.repo, {
    this.maxPixels = 2200,
    ScanService? scanService,
    this.maxPngBytes = maxOcrPngBytes,
    this.sourceSha256,
    this.allowLegacyBoxes = true,
  }) : _scan = scanService ?? ScanService();

  final VaultRepository repo;
  final int maxPixels;
  final int maxPngBytes;
  final String? sourceSha256;
  final bool allowLegacyBoxes;
  final ScanService _scan;
  PdfDocument? _activeDocument;
  LocalPdfFile? _local;
  String? _source;

  String get modelName => 'Local OCR';

  Future<PdfDocument> _document(String path) async {
    if (_source == path && _activeDocument != null) return _activeDocument!;
    await dispose();
    await pdfrxFlutterInitialize();
    final local = await localPdfFromVault(repo.fs, path);
    try {
      final document = await PdfDocument.openFile(local.file.path);
      _local = local;
      _source = path;
      _activeDocument = document;
      return document;
    } catch (_) {
      await local.dispose();
      rethrow;
    }
  }

  Future<LocalOcrResult?> readPage({
    required String pdfPath,
    required int page,
    required int totalPages,
    PdfDocument? document,
  }) async {
    // A reader may lend its ref-held document. It remains reader-owned and
    // avoids a second large PDF copy/document while sampling for contents.
    final source = document ?? await _document(pdfPath);
    if (page < 1 || page > source.pages.length) return null;
    final target = source.pages[page - 1];
    final effectiveCap = maxPixels.clamp(256, maxOcrTileDimension);
    final renderTiles = planOcrRenderTiles(
      pageWidth: target.width,
      pageHeight: target.height,
      maxTilePixels: effectiveCap,
    );

    final recognizedChunks = <String>[];
    final pageLineBoxes = <OcrLineBox>[];
    var detectedEngine = '';

    for (var i = 0; i < renderTiles.length; i++) {
      final tile = renderTiles[i];
      final rendered = await target.render(
        x: tile.x,
        y: tile.y,
        width: tile.width,
        height: tile.height,
        fullWidth: tile.fullWidth,
        fullHeight: tile.fullHeight,
      );
      if (rendered == null) {
        if (renderTiles.length == 1) return null;
        throw OcrImageLimitException(
          'Failed to render OCR tile ${i + 1}/${renderTiles.length} on page $page.',
        );
      }

      final List<OcrEncodedRegion> pngRegions;
      try {
        final w = rendered.width;
        final h = rendered.height;
        final transferable = TransferableTypedData.fromList([rendered.pixels]);
        final byteCap = maxPngBytes;
        pngRegions = await Isolate.run(() {
          final bgra = transferable.materialize().asUint8List();
          final gray = enhanceOcrGrayscale(
            grayscaleImageFromBgra(bgraPixels: bgra, width: w, height: h),
          );
          return prepareOcrPngRegionsSync(
            gray,
            maxPngBytes: byteCap,
            maxTileDimension: effectiveCap,
            pageNumber: page,
          );
        });
      } finally {
        // Release the native PDFium bitmap immediately before running platform
        // OCR so multi-tile pages never accumulate uncompressed bitmaps.
        rendered.dispose();
      }

      for (final region in pngRegions) {
        final png = region.bytes;
        if (png.length < 8 || png.length > maxPngBytes) {
          throw OcrImageLimitException(
            'Prepared OCR PNG (${png.length} bytes) violates limit ($maxPngBytes bytes) on page $page.',
          );
        }
        // Use the existing owned-cache writer; native OCR deliberately rejects
        // arbitrary cache paths, including the former recording-kb-ocr path.
        final scanImage = await _scan.saveEdited(png);
        try {
          final text = await _scan.recognize(scanImage);
          if (detectedEngine.isEmpty && text.engine.isNotEmpty) {
            detectedEngine = text.engine;
          }
          final piece = text.text.trim();
          if (piece.isNotEmpty) {
            recognizedChunks.add(piece);
          }
          final fullW = math.max(1.0, tile.fullWidth);
          final fullH = math.max(1.0, tile.fullHeight);
          for (final ln in text.lines) {
            final l =
                ((tile.x +
                            (region.normLeft + ln.left * region.normWidth) *
                                tile.width) /
                        fullW)
                    .clamp(0.0, 1.0);
            final t =
                ((tile.y +
                            (region.normTop + ln.top * region.normHeight) *
                                tile.height) /
                        fullH)
                    .clamp(0.0, 1.0);
            final r =
                ((tile.x +
                            (region.normLeft + ln.right * region.normWidth) *
                                tile.width) /
                        fullW)
                    .clamp(0.0, 1.0);
            final b =
                ((tile.y +
                            (region.normTop + ln.bottom * region.normHeight) *
                                tile.height) /
                        fullH)
                    .clamp(0.0, 1.0);
            if (r > l && b > t && ln.text.trim().isNotEmpty) {
              final mappedWords = <OcrWordBox>[];
              for (final wd in ln.words) {
                final wl =
                    ((tile.x +
                                (region.normLeft + wd.left * region.normWidth) *
                                    tile.width) /
                            fullW)
                        .clamp(0.0, 1.0);
                final wt =
                    ((tile.y +
                                (region.normTop + wd.top * region.normHeight) *
                                    tile.height) /
                            fullH)
                        .clamp(0.0, 1.0);
                final wr =
                    ((tile.x +
                                (region.normLeft +
                                        wd.right * region.normWidth) *
                                    tile.width) /
                            fullW)
                        .clamp(0.0, 1.0);
                final wb =
                    ((tile.y +
                                (region.normTop +
                                        wd.bottom * region.normHeight) *
                                    tile.height) /
                            fullH)
                        .clamp(0.0, 1.0);
                if (wr > wl && wb > wt && wd.text.trim().isNotEmpty) {
                  mappedWords.add(
                    OcrWordBox(
                      text: wd.text.trim(),
                      left: wl,
                      top: wt,
                      right: wr,
                      bottom: wb,
                    ),
                  );
                }
              }
              pageLineBoxes.add(
                OcrLineBox(
                  text: ln.text.trim(),
                  left: l,
                  top: t,
                  right: r,
                  bottom: b,
                  words: mappedWords,
                ),
              );
            }
          }
        } finally {
          await _scan.release(scanImage);
        }
      }
    }

    final clean = mergeOcrTileTexts(recognizedChunks);
    if (clean.isEmpty) return null;
    if (pageLineBoxes.isNotEmpty) {
      await _savePageBoxesCache(
        pdfPath: pdfPath,
        page: page,
        boxes: _dedupeOverlappingBoxes(pageLineBoxes),
      );
    }
    return LocalOcrResult(
      text: clean,
      // Platform OCR does not expose a score; a nearly empty result is a
      // reliable signal that the page still needs manual review.
      confidence: clean.length < 40 ? .3 : null,
      model: detectedEngine.isEmpty ? modelName : detectedEngine,
    );
  }

  static String _boxCacheDirFor(String pdfPath) {
    final norm = pdfPath.replaceAll('\\', '/').trim();
    final hash = sha256.convert(utf8.encode(norm)).toString().substring(0, 24);
    return '.recording/cache/ocr-boxes/$hash';
  }

  static List<OcrLineBox> _dedupeOverlappingBoxes(List<OcrLineBox> raw) {
    if (raw.length <= 1) return raw;
    final sorted = List<OcrLineBox>.of(raw)
      ..sort((a, b) {
        final tc = a.top.compareTo(b.top);
        return tc != 0 ? tc : a.left.compareTo(b.left);
      });
    String norm(String s) => s.replaceAll(RegExp(r'\s+'), '').toLowerCase();
    final deduped = <OcrLineBox>[];
    final buckets = <String, List<OcrLineBox>>{};
    for (final box in sorted) {
      final key = norm(box.text);
      if (key.isEmpty) continue;
      final sameText = buckets.putIfAbsent(key, () => []);
      final duplicate = sameText.any((prev) {
        final prevMidY = (prev.top + prev.bottom) * 0.5;
        final curMidY = (box.top + box.bottom) * 0.5;
        final maxH = math.max(prev.bottom - prev.top, box.bottom - box.top);
        final overlap =
            math.min(prev.right, box.right) - math.max(prev.left, box.left);
        final narrowWidth = math.min(
          prev.right - prev.left,
          box.right - box.left,
        );
        return overlap >= narrowWidth * .55 &&
            (prevMidY - curMidY).abs() <= math.max(0.012, maxH * 0.65);
      });
      if (!duplicate) {
        sameText.add(box);
        deduped.add(box);
      }
    }
    return deduped;
  }

  Future<void> _savePageBoxesCache({
    required String pdfPath,
    required int page,
    required List<OcrLineBox> boxes,
  }) async {
    if (pdfPath.trim().isEmpty || boxes.isEmpty) return;
    try {
      final dir = _boxCacheDirFor(pdfPath);
      await repo.fs.ensureDir(dir);
      final path = '$dir/p_$page.json';
      final String? oldDigest;
      if (await repo.fs.exists(path)) {
        final existing = jsonDecode(await repo.fs.readString(path));
        if (existing is! Map ||
            (existing['schema'] != null && existing['schema'] != 1)) {
          return;
        }
        oldDigest = existing['sourceSha256'] as String?;
      } else {
        oldDigest = null;
      }
      // A content-aware reader cache takes precedence over a legacy indexer.
      if (oldDigest != null && sourceSha256 == null) return;
      final payload = jsonEncode({
        'schema': 1,
        'page': page,
        if (sourceSha256 != null) 'sourceSha256': sourceSha256,
        'lines': [for (final b in boxes) b.toJson()],
      });
      await repo.fs.writeBytesAtomic(
        path,
        Uint8List.fromList(utf8.encode(payload)),
      );
    } catch (_) {
      /* Optional highlight geometry cache; never fail indexing or reading. */
    }
  }

  Future<List<OcrLineBox>> loadCachedPageBoxes(String pdfPath, int page) async {
    if (pdfPath.trim().isEmpty || page < 1) return const [];
    try {
      final path = '${_boxCacheDirFor(pdfPath)}/p_$page.json';
      if (!await repo.fs.exists(path)) return const [];
      final raw = jsonDecode(utf8.decode(await repo.fs.readBytes(path)));
      if (raw is! Map || raw['lines'] is! List) return const [];
      if (raw['schema'] != null && raw['schema'] != 1) return const [];
      final digest = raw['sourceSha256'];
      if (sourceSha256 != null &&
          (digest == null ? !allowLegacyBoxes : digest != sourceSha256)) {
        return const [];
      }
      return orderPdfOcrLines([
        for (final item in raw['lines'] as List) ?OcrLineBox.fromJson(item),
      ]);
    } catch (_) {
      return const [];
    }
  }

  /// Loads all already-cached OCR page boxes for [pdfPath] without invoking
  /// platform OCR. Ideal for instant scanned-PDF search on previously OCR'd pages.
  Future<Map<int, List<OcrLineBox>>> loadAllCachedPageBoxes(
    String pdfPath,
  ) async {
    if (pdfPath.trim().isEmpty) return const {};
    try {
      final dir = _boxCacheDirFor(pdfPath);
      if (!await repo.fs.exists(dir)) return const {};
      final nodes = await repo.fs.list(dir);
      final out = <int, List<OcrLineBox>>{};
      final pattern = RegExp(r'^p_(\d+)\.json$');
      for (final node in nodes) {
        if (node.isDirectory) continue;
        final m = pattern.firstMatch(node.name);
        if (m == null) continue;
        final page = int.tryParse(m.group(1)!);
        if (page == null || page < 1) continue;
        final boxes = await loadCachedPageBoxes(pdfPath, page);
        if (boxes.isNotEmpty) out[page] = boxes;
      }
      return out;
    } catch (_) {
      return const {};
    }
  }

  /// Returns cached normalized OCR line boxes for [page], or runs single-page
  /// local OCR on demand when opening an uncached scanned page for highlighting.
  Future<List<OcrLineBox>> loadOrRecognizePageBoxes({
    required String pdfPath,
    required int page,
    PdfDocument? document,
  }) async {
    final cached = await loadCachedPageBoxes(pdfPath, page);
    if (cached.isNotEmpty) return cached;
    await readPage(
      pdfPath: pdfPath,
      page: page,
      totalPages: document?.pages.length ?? page,
      document: document,
    );
    return loadCachedPageBoxes(pdfPath, page);
  }

  Future<void> dispose() async {
    final document = _activeDocument;
    final local = _local;
    _activeDocument = null;
    _local = null;
    _source = null;
    if (document != null) await document.dispose();
    if (local != null) await local.dispose();
  }
}
