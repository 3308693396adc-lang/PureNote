import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';
import 'package:recording/pdf/pdf_annotations.dart';
import 'package:recording/pdf/pdf_export_service.dart';
import 'package:recording/pdf/pdf_ocr_service.dart';
import 'package:recording/pdf/pdf_reading_state.dart';
import 'package:recording/scan/local_ocr_engine.dart';
import 'package:recording/scan/scan_service.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PdfEditStore & PdfEditController', () {
    late Directory temp;
    late VaultRepository repo;
    late PdfEditStore store;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('recording-pdf-edit-test-');
      repo = VaultRepository(DirectoryVaultFs(temp));
      await repo.ensureIndex();
      store = PdfEditStore(repo);
    });

    tearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    test(
      'round-trips markups, ink strokes, text boxes, original text edits, undo/redo, and eraser batches',
      () async {
        final ctrl = PdfEditController(store: store, entryId: 'pdf_test_1');

        // 1. Add highlight, underline, ink, text box, original text edit.
        final hl = ctrl.addMarkup(
          page: 1,
          kind: PdfMarkupKind.highlight,
          rects: const [
            PdfNormRect(left: 0.1, top: 0.2, right: 0.6, bottom: 0.24),
          ],
          color: 'yellow',
          quote: '重点段落',
          comment: '==核心结论==',
        );
        ctrl.addMarkup(
          page: 1,
          kind: PdfMarkupKind.squiggly,
          rects: const [
            PdfNormRect(left: 0.1, top: 0.3, right: 0.5, bottom: 0.33),
          ],
          color: 'pink',
        );
        ctrl.addStroke(
          page: 1,
          points: const [
            PdfNormPoint(0.2, 0.5),
            PdfNormPoint(0.3, 0.55),
            PdfNormPoint(0.4, 0.52),
          ],
          colorArgb: 0xFF1D4ED8,
          strokeWidth: 0.004,
        );
        final tb = ctrl.addTextBox(
          page: 1,
          rect: const PdfNormRect(
            left: 0.55,
            top: 0.6,
            right: 0.9,
            bottom: 0.72,
          ),
          text: '旁注文本框',
          bold: true,
        );
        ctrl.upsertTextEdit(
          page: 1,
          rect: const PdfNormRect(
            left: 0.12,
            top: 0.1,
            right: 0.45,
            bottom: 0.13,
          ),
          originalText: '旧标题',
          editedText: '修订后的标题',
        );

        expect(ctrl.doc.totalItemCount, 5);
        expect(ctrl.canUndo, isTrue);
        expect(ctrl.canRedo, isFalse);

        // Undo & redo original text edit.
        ctrl.undo();
        expect(ctrl.doc.textEdits, isEmpty);
        expect(ctrl.canRedo, isTrue);
        ctrl.redo();
        expect(ctrl.doc.textEdits.single.editedText, '修订后的标题');

        // Single eraser gesture erases stroke + text box as one undo step.
        ctrl.beginEraseGesture();
        expect(ctrl.eraseAt(1, const Offset(0.3, 0.54), radius: 0.03), isTrue);
        expect(ctrl.eraseAt(1, const Offset(0.7, 0.66), radius: 0.03), isTrue);
        ctrl.endEraseGesture();
        expect(ctrl.doc.strokes, isEmpty);
        expect(ctrl.doc.textBoxes, isEmpty);

        // Single undo restores both erased items.
        ctrl.undo();
        expect(ctrl.doc.strokes, hasLength(1));
        expect(ctrl.doc.textBoxes.single.id, tb.id);

        // Update markup rich comment & persist.
        ctrl.updateMarkup(hl.id, comment: '==更新后的荧光批注==');
        await ctrl.saveNow();
        expect(ctrl.dirty, isFalse);

        // Reload from disk and verify full fidelity.
        final reloaded = await store.read('pdf_test_1');
        expect(reloaded.protectedFuture, isFalse);
        expect(reloaded.doc.markups, hasLength(2));
        expect(reloaded.doc.markups.first.comment, '==更新后的荧光批注==');
        expect(reloaded.doc.strokes.single.points, hasLength(3));
        expect(reloaded.doc.textBoxes.single.bold, isTrue);
        expect(reloaded.doc.textEdits.single.originalText, '旧标题');
        expect(reloaded.doc.textEdits.single.editedText, '修订后的标题');

        // Verify Markdown export summary.
        final md = buildPdfAnnotationsMarkdown(
          title: '测试教材',
          editDoc: reloaded.doc,
          readingState: PdfReadingState(
            entryId: 'pdf_test_1',
            file: 'Book/测试.pdf',
            bookPath: 'Book',
            marks: [
              PdfMark(
                id: 'm1',
                page: 1,
                note: '复习提醒',
                created: DateTime(2026, 12, 1),
              ),
            ],
          ),
        );
        expect(md, contains('重点段落'));
        expect(md, contains('旁注文本框'));
        expect(md, contains('~~旧标题~~ → 修订后的标题'));
        expect(md, contains('复习提醒'));

        ctrl.dispose();
      },
    );

    test(
      'preserves unrecognized future schema edit files and refuses overwrite',
      () async {
        await repo.fs.ensureDir(PdfEditStore.root);
        const futureJson = '{"schema": 99, "entryId": "future_1", "custom": true}';
        await repo.fs.writeStringAtomic(store.pathFor('future_1'), futureJson);

        final loaded = await store.read('future_1');
        expect(loaded.protectedFuture, isTrue);

        await expectLater(
          store.save(PdfEditDocument(entryId: 'future_1')),
          throwsA(isA<FormatException>()),
        );
        expect(await repo.fs.readString(store.pathFor('future_1')), futureJson);
      },
    );
  });

  group('PDF 1.4 export generator', () {
    late Directory pdfrxCache;

    setUpAll(() async {
      pdfrxCache = await Directory.systemTemp.createTemp('recording-export-');
      Pdfrx.cacheDirectoryPath = pdfrxCache.path;
    });

    tearDownAll(() async {
      if (await pdfrxCache.exists()) await pdfrxCache.delete(recursive: true);
    });

    test('builds valid multi-page PDF 1.4 readable by PDFium', () async {
      final canvasImg = img.Image(width: 240, height: 320);
      img.fill(canvasImg, color: img.ColorRgb8(250, 250, 248));
      final jpg = Uint8List.fromList(img.encodeJpg(canvasImg, quality: 85));

      final pdfBytes = buildPdf14FromJpegPages([
        PdfExportPageInput(
          widthPt: 595,
          heightPt: 842,
          jpegBytes: jpg,
          pixelWidth: 240,
          pixelHeight: 320,
        ),
        PdfExportPageInput(
          widthPt: 842,
          heightPt: 595,
          jpegBytes: jpg,
          pixelWidth: 240,
          pixelHeight: 320,
        ),
      ]);

      expect(ascii.decode(pdfBytes.sublist(0, 8)), '%PDF-1.4');
      final doc = await PdfDocument.openData(pdfBytes);
      try {
        expect(doc.pages, hasLength(2));
        expect(doc.pages[0].width, closeTo(595, 0.5));
        expect(doc.pages[0].height, closeTo(842, 0.5));
        expect(doc.pages[1].width, closeTo(842, 0.5));
        expect(doc.pages[1].height, closeTo(595, 0.5));
      } finally {
        await doc.dispose();
      }
    });
  });

  group('Optimized Local OCR geometry, contrast, selection & search', () {
    test('OcrLineBox serializes word boxes and falls back for legacy caches', () {
      const richLine = OcrLineBox(
        text: 'Hello 世界',
        left: 0.1,
        top: 0.2,
        right: 0.5,
        bottom: 0.24,
        words: [
          OcrWordBox(text: 'Hello', left: 0.1, top: 0.2, right: 0.28, bottom: 0.24),
          OcrWordBox(text: '世', left: 0.30, top: 0.2, right: 0.39, bottom: 0.24),
          OcrWordBox(text: '界', left: 0.40, top: 0.2, right: 0.50, bottom: 0.24),
        ],
      );
      final parsed = OcrLineBox.fromJson(richLine.toJson())!;
      expect(parsed.words, hasLength(3));
      expect(parsed.effectiveWords()[1].text, '世');

      // Legacy cache entry without `w` array still synthesizes weighted tokens.
      final legacy = OcrLineBox.fromJson(const {
        'text': 'PureNote 笔记',
        'l': 0.1,
        't': 0.3,
        'r': 0.7,
        'b': 0.34,
      })!;
      expect(legacy.words, isEmpty);
      final synthetic = legacy.effectiveWords();
      expect(synthetic.map((w) => w.text), ['PureNote', '笔', '记']);
      expect(synthetic.first.left, closeTo(0.1, 0.001));
      expect(synthetic.last.right, closeTo(0.7, 0.001));
    });

    test('enhanceOcrGrayscale stretches low-contrast scans without clipping crisp scans', () {
      // Low-contrast gray-fog scan (ink ~95, paper ~180).
      final foggy = img.Image(width: 64, height: 64, numChannels: 1);
      for (var y = 0; y < 64; y++) {
        for (var x = 0; x < 64; x++) {
          final isInk = y >= 20 && y <= 40 && x >= 10 && x <= 54 && (x % 4 == 0);
          foggy.setPixelR(x, y, isInk ? 95 : 180);
        }
      }
      final boosted = enhanceOcrGrayscale(foggy);
      final inkVal = boosted.getPixel(12, 24).r;
      final bgVal = boosted.getPixel(2, 2).r;
      expect(inkVal, lessThan(40));
      expect(bgVal, greaterThan(230));

      // Already crisp scan (ink 12, paper 248) is returned unchanged.
      final crisp = img.Image(width: 64, height: 64, numChannels: 1);
      for (var y = 0; y < 64; y++) {
        for (var x = 0; x < 64; x++) {
          crisp.setPixelR(x, y, (x < 8) ? 12 : 248);
        }
      }
      final untouched = enhanceOcrGrayscale(crisp);
      expect(identical(untouched, crisp), isTrue);
    });

    test('PdfOcrController supports scanned text selection and search from disk cache', () async {
      final temp = await Directory.systemTemp.createTemp('recording-ocr-ctrl-');
      try {
        final repo = VaultRepository(DirectoryVaultFs(temp));
        await repo.ensureIndex();

        // Seed cached OCR boxes via the exact cache path LocalPdfOcrEngine uses.
        final engine = LocalPdfOcrEngine(repo);
        // Write a tiny valid PDF just to attach to PdfOcrController.
        final imgData = img.Image(width: 120, height: 160);
        img.fill(imgData, color: img.ColorRgb8(255, 255, 255));
        final pdfBytes = buildPdf14FromJpegPages([
          PdfExportPageInput(
            widthPt: 595,
            heightPt: 842,
            jpegBytes: Uint8List.fromList(img.encodeJpg(imgData)),
            pixelWidth: 120,
            pixelHeight: 160,
          ),
        ]);

        // Pre-populate disk OCR cache using the public cache format.
        final pdfPath = 'Books/scanned.pdf';
        final cacheHash = LocalPdfOcrEngine(repo);
        await cacheHash.dispose();
        // Trigger cache write through a stub scan service.
        final fakeScan = _StaticOcrScanService(
          temp,
          const OcrText(
            '心血管指南 2026\n冠状动脉介入治疗规范',
            'Test OCR',
            lines: [
              OcrLineBox(
                text: '心血管指南 2026',
                left: 0.1,
                top: 0.15,
                right: 0.6,
                bottom: 0.19,
                words: [
                  OcrWordBox(text: '心', left: 0.10, top: 0.15, right: 0.18, bottom: 0.19),
                  OcrWordBox(text: '血', left: 0.18, top: 0.15, right: 0.26, bottom: 0.19),
                  OcrWordBox(text: '管', left: 0.26, top: 0.15, right: 0.34, bottom: 0.19),
                  OcrWordBox(text: '指', left: 0.34, top: 0.15, right: 0.42, bottom: 0.19),
                  OcrWordBox(text: '南', left: 0.42, top: 0.15, right: 0.50, bottom: 0.19),
                  OcrWordBox(text: '2026', left: 0.51, top: 0.15, right: 0.60, bottom: 0.19),
                ],
              ),
              OcrLineBox(
                text: '冠状动脉介入治疗规范',
                left: 0.1,
                top: 0.22,
                right: 0.7,
                bottom: 0.26,
              ),
            ],
          ),
        );
        final seededEngine = LocalPdfOcrEngine(repo, scanService: fakeScan);
        final doc = await PdfDocument.openData(pdfBytes);
        try {
          await seededEngine.readPage(
            pdfPath: pdfPath,
            page: 1,
            totalPages: 1,
            document: doc,
          );
          await seededEngine.dispose();

          final ctrl = PdfOcrController(
            repo: repo,
            pdfPath: pdfPath,
            engine: engine,
          );
          await ctrl.attachDocument(doc);
          expect(ctrl.hasOcrBoxes(1), isTrue);

          // Word-accurate drag selection across "血管指".
          final sel = ctrl.selectByDrag(
            1,
            const Offset(0.19, 0.17),
            const Offset(0.41, 0.17),
          );
          expect(sel, isNotNull);
          expect(sel!.text, contains('血管指'));
          expect(sel.normalizedRects.single.left, closeTo(0.18, 0.02));
          expect(sel.normalizedRects.single.right, closeTo(0.42, 0.02));

          // Scanned PDF full-text OCR search.
          final hits = ctrl.search('介入治疗');
          expect(hits, hasLength(1));
          expect(hits.single.pageNumber, 1);
          expect(hits.single.normalizedRects, isNotEmpty);

          ctrl.dispose();
        } finally {
          await doc.dispose();
        }
      } finally {
        if (await temp.exists()) await temp.delete(recursive: true);
      }
    });
  });
}

class _StaticOcrScanService extends ScanService {
  _StaticOcrScanService(this.dir, this.result);
  final Directory dir;
  final OcrText result;

  @override
  Future<ScanImage> saveEdited(Uint8List bytes) async {
    final file = File('${dir.path}/tmp-${DateTime.now().microsecondsSinceEpoch}.png');
    await file.writeAsBytes(bytes, flush: true);
    return ScanImage(file.path, 120, 160, previewBytes: bytes);
  }

  @override
  Future<OcrText> recognize(ScanImage image, {bool latin = false}) async =>
      result;

  @override
  Future<void> release(ScanImage image) async {
    final f = File(image.path);
    if (await f.exists()) await f.delete();
  }
}
