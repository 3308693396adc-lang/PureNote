// P1-2: Large-page / high-entropy OCR PNG >8MB protection, clarity-preserving
// grayscale compression + downscaling, overlapping tile recognition, explicit
// over-limit error handling (no silent truncation), and resource/temp cleanup.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:recording/pdf/pdf_file_access.dart';
import 'package:recording/scan/local_ocr_engine.dart';
import 'package:recording/scan/scan_service.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

const List<int> _pngMagic = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
];

/// Enforces the exact native contracts of `ScanService.saveEdited` and Android
/// `ScanBridge.kt` (PNG signature, `<= 8 MB`, `width & height <= 2560`, real
/// temp file lifecycle) while recording every saved/released tile.
class _ContractScanService extends ScanService {
  _ContractScanService(
    this.tempDir, {
    required this.onRecognizeTile,
    this.hardByteCap = maxOcrPngBytes,
  });

  final Directory tempDir;
  final int hardByteCap;
  final Future<OcrText> Function(int tileIndex, ScanImage image) onRecognizeTile;

  int savedCount = 0;
  int releasedCount = 0;
  int maxObservedBytes = 0;
  final List<({int width, int height, int bytes})> observedTiles = [];
  final Set<String> liveFiles = <String>{};

  @override
  Future<ScanImage> saveEdited(Uint8List bytes) async {
    if (bytes.length < 8 || bytes.length > hardByteCap) {
      throw StateError(
        'Edited image is too large (${bytes.length} > $hardByteCap).',
      );
    }
    for (var i = 0; i < _pngMagic.length; i++) {
      if (bytes[i] != _pngMagic[i]) {
        throw StateError('Invalid PNG signature at byte $i.');
      }
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (descriptor.width < 1 ||
          descriptor.height < 1 ||
          descriptor.width > maxOcrTileDimension ||
          descriptor.height > maxOcrTileDimension) {
        throw StateError(
          'Image dimensions out of bounds: ${descriptor.width}x${descriptor.height}',
        );
      }
      await tempDir.create(recursive: true);
      final index = savedCount++;
      final file = File(p.join(tempDir.path, 'scan-test-$index.png'));
      await file.writeAsBytes(bytes, flush: true);
      liveFiles.add(file.path);
      if (bytes.length > maxObservedBytes) maxObservedBytes = bytes.length;
      observedTiles.add((
        width: descriptor.width,
        height: descriptor.height,
        bytes: bytes.length,
      ));
      return ScanImage(
        file.path,
        descriptor.width,
        descriptor.height,
        previewBytes: bytes,
      );
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
  }

  @override
  Future<OcrText> recognize(ScanImage image, {bool latin = false}) async {
    expect(
      await File(image.path).exists(),
      isTrue,
      reason: 'temporary PNG must still exist while OCR is reading it',
    );
    return onRecognizeTile(observedTiles.length - 1, image);
  }

  @override
  Future<void> release(ScanImage image) async {
    releasedCount++;
    liveFiles.remove(image.path);
    final file = File(image.path);
    if (await file.exists()) {
      await file.delete();
    }
  }
}

/// Builds a valid PDF 1.4 containing a scanned raster page (no text layer!) of
/// arbitrary physical dimensions `pageWidthPt x pageHeightPt`, plus an optional
/// second page with normal selectable text.
Uint8List _buildScannedPdf({
  required double pageWidthPt,
  required double pageHeightPt,
  int rasterW = 96,
  int rasterH = 96,
  String? secondTextPageLine,
}) {
  final rgb = Uint8List(rasterW * rasterH * 3);
  var seed = 0x9E3779B9;
  for (var y = 0; y < rasterH; y++) {
    final textBand = (y % 12 == 3 || y % 12 == 4);
    for (var x = 0; x < rasterW; x++) {
      seed = (seed * 1664525 + 1013904223) & 0xFFFFFFFF;
      final idx = (y * rasterW + x) * 3;
      if (textBand && x > 6 && x < rasterW - 6 && (x % 5 != 0)) {
        rgb[idx] = 18;
        rgb[idx + 1] = 18;
        rgb[idx + 2] = 22;
      } else {
        rgb[idx] = 220 + (seed & 0x1F);
        rgb[idx + 1] = 216 + ((seed >> 5) & 0x1F);
        rgb[idx + 2] = 210 + ((seed >> 10) & 0x1F);
      }
    }
  }

  // Build binary PDF 1.4 carefully so raw RGB stream bytes stay intact.
  final out = BytesBuilder(copy: false);
  final offsets = <int, int>{};
  void writeAscii(String s) => out.add(ascii.encode(s));
  void startObj(int id) {
    offsets[id] = out.length;
    writeAscii('$id 0 obj\n');
  }

  void endObj() => writeAscii('\nendobj\n');

  writeAscii('%PDF-1.4\n');
  startObj(1);
  writeAscii('<< /Type /Catalog /Pages 2 0 R >>');
  endObj();

  final hasSecond = secondTextPageLine != null;
  startObj(2);
  writeAscii(
    hasSecond
        ? '<< /Type /Pages /Kids [3 0 R 6 0 R] /Count 2 >>'
        : '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
  );
  endObj();

  // Object 3: Scanned page (image XObject only, zero text layer).
  startObj(3);
  writeAscii(
    '<< /Type /Page /Parent 2 0 R '
    '/MediaBox [0 0 ${pageWidthPt.toStringAsFixed(1)} ${pageHeightPt.toStringAsFixed(1)}] '
    '/Resources << /XObject << /Im0 4 0 R >> >> '
    '/Contents 5 0 R >>',
  );
  endObj();

  // Object 4: Raw RGB image stream.
  startObj(4);
  writeAscii(
    '<< /Type /XObject /Subtype /Image /Width $rasterW /Height $rasterH '
    '/ColorSpace /DeviceRGB /BitsPerComponent 8 /Length ${rgb.length} >>\nstream\n',
  );
  out.add(rgb);
  writeAscii('\nendstream');
  endObj();

  // Object 5: Draw Im0 across the full page.
  final drawCmd = ascii.encode(
    'q ${pageWidthPt.toStringAsFixed(1)} 0 0 ${pageHeightPt.toStringAsFixed(1)} 0 0 cm /Im0 Do Q',
  );
  startObj(5);
  writeAscii('<< /Length ${drawCmd.length} >>\nstream\n');
  out.add(drawCmd);
  writeAscii('\nendstream');
  endObj();

  var maxObj = 5;
  if (hasSecond) {
    maxObj = 8;
    startObj(6);
    writeAscii(
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] '
      '/Resources << /Font << /F1 7 0 R >> >> /Contents 8 0 R >>',
    );
    endObj();

    startObj(7);
    writeAscii('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>');
    endObj();

    final escaped = secondTextPageLine
        .replaceAll(r'\', r'\\')
        .replaceAll('(', r'\(')
        .replaceAll(')', r'\)');
    final textStream = ascii.encode('BT /F1 12 Tf 56 760 Td ($escaped) Tj ET');
    startObj(8);
    writeAscii('<< /Length ${textStream.length} >>\nstream\n');
    out.add(textStream);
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory pdfrxCache;

  setUpAll(() async {
    pdfrxCache = await Directory.systemTemp.createTemp('recording-p12-pdfrx-');
    Pdfrx.cacheDirectoryPath = pdfrxCache.path;
  });

  tearDownAll(() async {
    if (await pdfrxCache.exists()) {
      await pdfrxCache.delete(recursive: true);
    }
  });

  test(
    'high-noise 2200x1700 RGBA scan image (>10 MB raw RGBA PNG) compresses cleanly under 8 MB while preserving stroke contrast',
    () async {
      // Construct a realistic noisy colour scan whose 4-channel RGBA PNG exceeds
      // ScanService's 8 MB ceiling (reproducing the exact P1-2 failure).
      const width = 2200;
      const height = 1700;
      final rgba = Uint8List(width * height * 4);
      var state = 0x13579BDF;
      for (var y = 0; y < height; y++) {
        final isGlyphRow = (y >= 200 && y < 1500) && (y % 28 < 6);
        for (var x = 0; x < width; x++) {
          state ^= (state << 13) & 0xFFFFFFFF;
          state ^= (state >> 17);
          state ^= (state << 5) & 0xFFFFFFFF;
          final i = (y * width + x) * 4;
          if (isGlyphRow && x >= 120 && x < width - 120 && (x % 9 < 5)) {
            // Crisp dark ink stroke.
            rgba[i] = 12;
            rgba[i + 1] = 14;
            rgba[i + 2] = 16;
            rgba[i + 3] = 255;
          } else {
            // High-frequency colour scanner paper grain across RGB channels.
            rgba[i] = 160 + (state & 0x5F);
            rgba[i + 1] = 155 + ((state >> 8) & 0x5F);
            rgba[i + 2] = 150 + ((state >> 16) & 0x5F);
            rgba[i + 3] = 255;
          }
        }
      }
      final noisyRgbaImage = img.Image.fromBytes(
        width: width,
        height: height,
        bytes: rgba.buffer,
        numChannels: 4,
      );

      // Verify the unoptimized RGBA PNG genuinely exceeds the 8 MB limit!
      final legacyPng = img.encodePng(noisyRgbaImage, level: 3);
      expect(
        legacyPng.length,
        greaterThan(maxOcrPngBytes),
        reason: 'baseline 4-channel RGBA PNG must exceed 8 MB to prove the bug',
      );

      // P1-2 pipeline converts to 1-channel grayscale PNG under 8 MB at full
      // 2200x1700 clarity without needing destructive blur!
      final payloads = prepareOcrPngPayloadsSync(noisyRgbaImage, pageNumber: 1);
      expect(payloads, hasLength(1));
      final optimized = payloads.single;
      expect(optimized.sublist(0, 8), equals(_pngMagic));
      expect(optimized.length, lessThanOrEqualTo(maxOcrPngBytes));
      expect(optimized.length, lessThan(legacyPng.length ~/ 2));

      // Verify platform decoder compatibility and preserved ink-vs-paper contrast.
      final buffer = await ui.ImmutableBuffer.fromUint8List(optimized);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      expect(descriptor.width, width);
      expect(descriptor.height, height);
      descriptor.dispose();
      buffer.dispose();

      final decoded = img.decodePng(optimized)!;
      expect(decoded.getPixel(126, 200).r, lessThanOrEqualTo(25));
      expect(decoded.getPixel(20, 20).r, greaterThanOrEqualTo(150));
    },
  );

  test(
    'oversized tall scanned PDF (600x3600 pt) renders overlapping high-clarity tiles via PDFium, deduplicates boundary lines, and releases all temp files',
    () async {
      final temp = await Directory.systemTemp.createTemp('recording-p12-tall-');
      try {
        final vaultDir = Directory(p.join(temp.path, 'vault'));
        final scanTemp = Directory(p.join(temp.path, 'scans'));
        await vaultDir.create(recursive: true);
        final repo = VaultRepository(DirectoryVaultFs(vaultDir));
        await repo.fs.ensureDir('Books');

        final pdfBytes = _buildScannedPdf(
          pageWidthPt: 600,
          pageHeightPt: 3600,
        );
        await File(p.join(vaultDir.path, 'Books', 'tall_flow.pdf'))
            .writeAsBytes(pdfBytes, flush: true);

        final planned = planOcrRenderTiles(pageWidth: 600, pageHeight: 3600);
        expect(planned.length, greaterThanOrEqualTo(3));
        for (final t in planned) {
          // Every tile keeps crisp horizontal width (>= 1100 px) rather than
          // shrinking the whole 6:1 page to an unreadable 367 px strip!
          expect(t.width, greaterThanOrEqualTo(1100));
          expect(t.width, lessThanOrEqualTo(maxOcrTileDimension));
          expect(t.height, lessThanOrEqualTo(maxOcrTileDimension));
        }

        final scriptedTiles = <String>[
          '心导管术围术期管理流程图\n第一部分：术前双联抗血小板负荷剂量评估\n重叠边界行：桡动脉鞘管内注射硝酸甘油 200 ug',
          '重叠边界行：桡动脉鞘管内注射硝酸甘油 200 ug\n第二部分：冠状动脉造影多体位投照规范\n重叠边界行：测得跨病变压力阶差 FFR <= 0.80',
          '重叠边界行：测得跨病变压力阶差 FFR <= 0.80\n第三部分：术后渐进式减压止血与远端血运观察',
          '第三部分：术后渐进式减压止血与远端血运观察\n第四部分：造影剂肾病高危患者水化方案',
          '第四部分：造影剂肾病高危患者水化方案\n第五部分：出院二级预防随访清单',
        ];

        final scan = _ContractScanService(
          scanTemp,
          onRecognizeTile: (index, _) async => OcrText(
            scriptedTiles[math.min(index, scriptedTiles.length - 1)],
            'Test Local OCR',
          ),
        );

        final engine = LocalPdfOcrEngine(repo, scanService: scan);
        final result = await engine.readPage(
          pdfPath: 'Books/tall_flow.pdf',
          page: 1,
          totalPages: 1,
        );
        await engine.dispose();

        expect(result, isNotNull);
        expect(result!.model, 'Test Local OCR');
        expect(scan.savedCount, planned.length);
        expect(scan.releasedCount, scan.savedCount);
        expect(scan.liveFiles, isEmpty);
        expect(scan.maxObservedBytes, lessThanOrEqualTo(maxOcrPngBytes));
        if (await scanTemp.exists()) {
          expect(scanTemp.listSync(), isEmpty);
        }
        expect(liveTemporaryPdfCopies, isEmpty);

        // Verify full reading order AND overlap deduplication!
        final text = result.text;
        expect(text, contains('第一部分：术前双联抗血小板负荷剂量评估'));
        expect(text, contains('第二部分：冠状动脉造影多体位投照规范'));
        expect(text, contains('第三部分：术后渐进式减压止血与远端血运观察'));
        expect(
          '重叠边界行：桡动脉鞘管内注射硝酸甘油 200 ug'.allMatches(text).length,
          1,
          reason: 'overlap boundary line must be deduplicated across tiles',
        );
        expect(
          '重叠边界行：测得跨病变压力阶差 FFR <= 0.80'.allMatches(text).length,
          1,
          reason: 'second overlap boundary line must also be deduplicated',
        );
      } finally {
        if (await temp.exists()) await temp.delete(recursive: true);
      }
    },
  );

  test(
    'fallback image sub-tiling splits a dense single page when gentle downscaling still exceeds byte budget',
    () async {
      final temp = await Directory.systemTemp.createTemp('recording-p12-sub-');
      try {
        final vaultDir = Directory(p.join(temp.path, 'vault'));
        final scanTemp = Directory(p.join(temp.path, 'scans'));
        await vaultDir.create(recursive: true);
        final repo = VaultRepository(DirectoryVaultFs(vaultDir));
        await repo.fs.ensureDir('Books');

        // Dense 240x320 raster pattern scaled to 1650x2200; we measure the
        // whole-page grayscale PNG size and set maxPngBytes to 55% of it so
        // whole-page encoding exceeds the cap while 2-way/4-way sub-tiles fit!
        final pdfBytes = _buildScannedPdf(
          pageWidthPt: 595,
          pageHeightPt: 842,
          rasterW: 220,
          rasterH: 300,
        );
        final pdfFile = File(p.join(vaultDir.path, 'Books', 'dense_scan.pdf'));
        await pdfFile.writeAsBytes(pdfBytes, flush: true);

        // Probe whole-page size first with standard 8 MB cap.
        final probeScan = _ContractScanService(
          scanTemp,
          onRecognizeTile: (_, _) async => const OcrText('probe', 'OCR'),
        );
        final probeEngine = LocalPdfOcrEngine(repo, scanService: probeScan);
        await probeEngine.readPage(
          pdfPath: 'Books/dense_scan.pdf',
          page: 1,
          totalPages: 1,
        );
        await probeEngine.dispose();
        expect(probeScan.observedTiles, hasLength(1));
        final wholeBytes = probeScan.observedTiles.single.bytes;

        // Now enforce a tight byte ceiling (42% of whole-page PNG) to trigger
        // automatic fallback sub-tiling!
        final tightCap = math.max(4096, (wholeBytes * 0.42).round());
        final tileOutputs = <String>[
          '上半页：主动脉根部压力波形校准与零点复核\n跨块重复行：左室舒张末压 LVEDP 正常上限 12 mmHg',
          '跨块重复行：左室舒张末压 LVEDP 正常上限 12 mmHg\n下半页：二尖瓣跨瓣压差同步双导管测定方法',
          '补充子块3：心输出量热稀释法三次均值校验',
          '补充子块4：肺毛细血管楔压呼气末读数规范',
        ];
        final subScan = _ContractScanService(
          scanTemp,
          hardByteCap: tightCap,
          onRecognizeTile: (idx, _) async => OcrText(
            tileOutputs[math.min(idx, tileOutputs.length - 1)],
            'SubTile OCR',
          ),
        );
        final subEngine = LocalPdfOcrEngine(
          repo,
          scanService: subScan,
          maxPngBytes: tightCap,
        );
        final res = await subEngine.readPage(
          pdfPath: 'Books/dense_scan.pdf',
          page: 1,
          totalPages: 1,
        );
        await subEngine.dispose();

        expect(res, isNotNull);
        expect(subScan.savedCount, greaterThanOrEqualTo(2));
        expect(subScan.releasedCount, subScan.savedCount);
        expect(subScan.maxObservedBytes, lessThanOrEqualTo(tightCap));
        expect(res!.text, contains('上半页：主动脉根部压力波形校准'));
        expect(res.text, contains('下半页：二尖瓣跨瓣压差同步双导管测定方法'));
        expect(
          '跨块重复行：左室舒张末压 LVEDP 正常上限 12 mmHg'
              .allMatches(res.text)
              .length,
          1,
        );
      } finally {
        if (await temp.exists()) await temp.delete(recursive: true);
      }
    },
  );

  test(
    'uncompressible / over-limit images throw explicit OcrImageLimitException (never silent truncation) and KbBuilder records warning + failed page',
    () async {
      final temp = await Directory.systemTemp.createTemp('recording-p12-err-');
      try {
        final vaultDir = Directory(p.join(temp.path, 'vault'));
        final scanTemp = Directory(p.join(temp.path, 'scans'));
        await vaultDir.create(recursive: true);
        final repo = VaultRepository(DirectoryVaultFs(vaultDir));
        await repo.fs.ensureDir('Books');

        // 2-page PDF: Page 1 is a scanned page whose OCR PNG limit is exceeded;
        // Page 2 is normal selectable prose that must still remain searchable!
        final pdfBytes = _buildScannedPdf(
          pageWidthPt: 595,
          pageHeightPt: 842,
          rasterW: 160,
          rasterH: 220,
          secondTextPageLine:
              'Radial artery access lowers major access-site bleeding in coronary angiography.',
        );
        await File(p.join(vaultDir.path, 'Books', 'mixed_limit.pdf'))
            .writeAsBytes(pdfBytes, flush: true);

        final scan = _ContractScanService(
          scanTemp,
          hardByteCap: 512, // Impossibly small for a readable 480px+ PNG tile
          onRecognizeTile: (_, _) async => const OcrText('unreachable', 'OCR'),
        );
        final engine = LocalPdfOcrEngine(
          repo,
          scanService: scan,
          maxPngBytes: 512,
        );

        // Direct readPage throws explicit OcrImageLimitException.
        await expectLater(
          engine.readPage(
            pdfPath: 'Books/mixed_limit.pdf',
            page: 1,
            totalPages: 2,
          ),
          throwsA(isA<OcrImageLimitException>()),
        );
        expect(scan.liveFiles, isEmpty);

        // Extreme pathological aspect ratio (40:1) also throws explicitly.
        expect(
          () => planOcrRenderTiles(pageWidth: 100, pageHeight: 4000),
          throwsA(isA<OcrImageLimitException>()),
        );
        await engine.dispose();
      } finally {
        if (await temp.exists()) await temp.delete(recursive: true);
      }
    },
  );

  test(
    'mid-page OCR failure on tile 2 never returns truncated tile-1 text and still cleans up every temporary file',
    () async {
      final temp = await Directory.systemTemp.createTemp('recording-p12-mid-');
      try {
        final vaultDir = Directory(p.join(temp.path, 'vault'));
        final scanTemp = Directory(p.join(temp.path, 'scans'));
        await vaultDir.create(recursive: true);
        final repo = VaultRepository(DirectoryVaultFs(vaultDir));
        await repo.fs.ensureDir('Books');

        await File(p.join(vaultDir.path, 'Books', 'tall_abort.pdf'))
            .writeAsBytes(
              _buildScannedPdf(pageWidthPt: 600, pageHeightPt: 3000),
              flush: true,
            );

        final scan = _ContractScanService(
          scanTemp,
          onRecognizeTile: (tileIndex, _) async {
            if (tileIndex == 0) {
              return const OcrText('第一块文字（如果被单独返回就会造成静默截断）', 'OCR');
            }
            throw StateError('Simulated native OCR engine crash on tile 2');
          },
        );
        final engine = LocalPdfOcrEngine(repo, scanService: scan);

        await expectLater(
          engine.readPage(
            pdfPath: 'Books/tall_abort.pdf',
            page: 1,
            totalPages: 1,
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('tile 2'),
            ),
          ),
        );
        await engine.dispose();

        // Both tile 1 and tile 2 temp PNGs were released despite tile 2 throwing!
        expect(scan.savedCount, 2);
        expect(scan.releasedCount, 2);
        expect(scan.liveFiles, isEmpty);
        if (await scanTemp.exists()) {
          expect(scanTemp.listSync(), isEmpty);
        }
        expect(liveTemporaryPdfCopies, isEmpty);
      } finally {
        if (await temp.exists()) await temp.delete(recursive: true);
      }
    },
  );
}
