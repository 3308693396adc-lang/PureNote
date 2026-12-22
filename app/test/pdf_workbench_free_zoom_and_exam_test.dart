import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';
import 'package:recording/pdf/pdf_annotations.dart';
import 'package:recording/pdf/pdf_fit.dart';
import 'package:recording/pdf/pdf_preserved_export.dart';
import 'package:recording/pdf/pdf_reader_location.dart';
import 'package:recording/pdf/pdf_reader_page.dart';
import 'package:recording/pdf/pdf_reading_state.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Free PDF zoom math & PureRead scroll physics', () {
    test('stabilizeFreeZoomMatrix never snaps zoomed-out pages back to fit-width and centers narrow pages', () {
      const view = Size(1200, 800);
      const page = Rect.fromLTWH(0, 0, 595, 842);
      const doc = Size(595, 842 * 2 + 12);
      final layout = PdfPageLayout(
        pageLayouts: const [
          Rect.fromLTWH(0, 0, 595, 842),
          Rect.fromLTWH(0, 854, 595, 842),
        ],
        documentSize: doc,
      );

      final fitWidth = documentFitWidthZoom(view, doc); // ~2.017
      expect(fitWidth, greaterThan(kPdfActualSizeZoom));

      // Zoom out to 60% actual size (far below fit-width) — must stay at 60%!
      final zoom60 = pdfPercentToZoom(60);
      final matrix60 = readingMatrix(
        zoom: zoom60,
        viewSize: view,
        centerX: 480, // off-center intentionally
        centerY: 421,
      );
      final stable60 = stabilizeFreeZoomMatrix(matrix60, view, layout);
      expect(stable60.zoom, closeTo(zoom60, 0.001));
      expect(pdfZoomToPercent(stable60.zoom), 60);
      // Narrow document must be horizontally centered inside the 1200px viewport.
      final visible60 = stable60.calcVisibleRect(view);
      expect(visible60.center.dx, closeTo(doc.width / 2, 1.0));

      // Fit-page zoom must show the full page height without snapping to fit-width.
      final fitPage = documentFitPageZoom(view, page);
      expect(fitPage, lessThan(fitWidth));
      final matrixFitPage = readingMatrix(
        zoom: fitPage,
        viewSize: view,
        centerX: page.center.dx,
        centerY: page.center.dy,
      );
      final stableFitPage = stabilizeFreeZoomMatrix(matrixFitPage, view, layout);
      expect(stableFitPage.zoom, closeTo(fitPage, 0.001));
      expect(stableFitPage.calcVisibleRect(view).height, greaterThanOrEqualTo(page.height));

      // Actual size (100%) stays exactly at kPdfActualSizeZoom.
      final matrixActual = readingMatrix(
        zoom: kPdfActualSizeZoom,
        viewSize: view,
        centerX: doc.width / 2,
        centerY: 421,
      );
      final stableActual = stabilizeFreeZoomMatrix(matrixActual, view, layout);
      expect(pdfZoomToPercent(stableActual.zoom), 100);

      // Zoomed in past viewport width (250%) clamps horizontal edges cleanly.
      final zoom250 = pdfPercentToZoom(250);
      final driftedRight = readingMatrix(
        zoom: zoom250,
        viewSize: view,
        centerX: 9999,
        centerY: 500,
      );
      final clampedRight = stabilizeFreeZoomMatrix(driftedRight, view, layout);
      expect(clampedRight.zoom, closeTo(zoom250, 0.001));
      expect(clampedRight.calcVisibleRect(view).right, closeTo(doc.width, 1.0));
    });

    test('PdfReaderLocation round-trips free zoom, fitPage, actualSize, and legacy records', () {
      const view = Size(1200, 800);
      const pageRect = Rect.fromLTWH(12, 12, 595, 842);
      final fitWidth = documentFitWidthZoom(view, const Size(619, 1720));

      // Free 75% zoom survives reload even if viewport resizes.
      final freeLoc = PdfReaderLocation.capture(
        page: 1,
        pageRect: pageRect,
        viewport: const Rect.fromLTWH(0, 12, 1200, 800),
        zoom: pdfPercentToZoom(75),
        fitWidth: fitWidth,
        zoomMode: PdfZoomMode.free,
      );
      final decodedFree = PdfReaderLocation.fromJson(freeLoc.toJson())!;
      expect(decodedFree.zoomMode, PdfZoomMode.free);
      final restoredFree = decodedFree.restore(pageRect, fitWidth * 1.3, viewSize: view);
      expect(pdfZoomToPercent(restoredFree.zoom), 75);

      // Actual size restores exactly 100%.
      final actualLoc = PdfReaderLocation.capture(
        page: 1,
        pageRect: pageRect,
        viewport: const Rect.fromLTWH(0, 12, 1200, 800),
        zoom: kPdfActualSizeZoom,
        fitWidth: fitWidth,
        zoomMode: PdfZoomMode.actualSize,
      );
      final restoredActual = PdfReaderLocation.fromJson(actualLoc.toJson())!
          .restore(pageRect, fitWidth * 1.5, viewSize: view);
      expect(pdfZoomToPercent(restoredActual.zoom), 100);

      // Fit-page recomputes against the current viewport height.
      final fitPageLoc = PdfReaderLocation.capture(
        page: 1,
        pageRect: pageRect,
        viewport: const Rect.fromLTWH(0, 12, 1200, 800),
        zoom: documentFitPageZoom(view, pageRect),
        fitWidth: fitWidth,
        zoomMode: PdfZoomMode.fitPage,
      );
      final smallerView = const Size(900, 600);
      final restoredFitPage = PdfReaderLocation.fromJson(fitPageLoc.toJson())!
          .restore(pageRect, fitWidth, viewSize: smallerView);
      expect(
        restoredFitPage.zoom,
        closeTo(documentFitPageZoom(smallerView, pageRect), 0.001),
      );

      // PurePdfScrollPhysics preserves smooth low-friction scrolling parameters.
      const physics = PurePdfScrollPhysics();
      expect(physics.flingDrag, closeTo(0.56, 0.001));
      expect(physics.maxFlingVelocity, closeTo(16000.0, 0.1));
    });
  });

  group('PdfReaderPage end-to-end exam solving, free zoom, persistence & export', () {
    late Directory vaultDir;
    late Directory cacheDir;
    late VaultRepository repo;
    late LibraryController library;
    const examRelPath = '试卷测试/2026护理模拟卷.pdf';

    setUp(() async {
      vaultDir = await Directory.systemTemp.createTemp('purenote-exam-vault-');
      cacheDir = await Directory.systemTemp.createTemp('purenote-exam-cache-');
      Pdfrx.cacheDirectoryPath = cacheDir.path;
      repo = VaultRepository(DirectoryVaultFs(vaultDir));
      await repo.createNotebook('试卷测试');
      final pdfBytes = _buildTwoPageMixedExamPdf();
      final pdfFile = File('${vaultDir.path}/$examRelPath');
      await pdfFile.parent.create(recursive: true);
      await pdfFile.writeAsBytes(pdfBytes, flush: true);
      await repo.ensureIndex();
      library = LibraryController(repo);
      await library.refresh();
    });

    tearDown(() async {
      library.dispose();
      for (var i = 0; i < 6; i++) {
        try {
          if (await vaultDir.exists()) await vaultDir.delete(recursive: true);
          break;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 120));
        }
      }
      for (var i = 0; i < 6; i++) {
        try {
          if (await cacheDir.exists()) await cacheDir.delete(recursive: true);
          break;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 120));
        }
      }
    });

    testWidgets(
      'supports free zoom controls, inline answer typing, ink, highlight, underline, eraser, undo/redo, non-blocking scanned page, reload persistence, and preserved export',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        Future<void> pumpUntil(bool Function() condition, {int maxSteps = 80}) async {
          for (var i = 0; i < maxSteps && !condition(); i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 50)),
            );
            await tester.pump(const Duration(milliseconds: 20));
          }
        }

        Widget buildReader(Key key) => MaterialApp(
          locale: const Locale('zh'),
          theme: recordingTheme(Brightness.light),
          home: PdfReaderPage(
            key: key,
            library: library,
            relativePath: examRelPath,
            title: '2026护理模拟卷.pdf',
          ),
        );

        await tester.pumpWidget(buildReader(const ValueKey('session-1')));
        await pumpUntil(
          () =>
              find.byKey(const ValueKey('pdf-zoom-slider')).evaluate().isNotEmpty &&
              find.text('1 / 2').evaluate().isNotEmpty,
        );
        expect(find.byKey(const ValueKey('pdf-zoom-slider')), findsOneWidget);
        expect(find.byKey(const ValueKey('pdf-zoom-percent-btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('pdf-zoom-fit-width')), findsOneWidget);
        expect(find.byKey(const ValueKey('pdf-zoom-fit-page')), findsOneWidget);
        expect(find.byKey(const ValueKey('pdf-zoom-actual-size')), findsOneWidget);

        // 1. Test free zoom controls: Actual Size (100%), Custom Percent (80%),
        //    Fit Page, Fit Width, and Zoom Slider.
        await tester.tap(find.byKey(const ValueKey('pdf-zoom-actual-size')));
        await pumpUntil(() => find.text('100%').evaluate().isNotEmpty);
        expect(find.text('100%'), findsOneWidget);

        // Open custom percent dialog and set 80%.
        await tester.tap(find.byKey(const ValueKey('pdf-zoom-percent-btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('pdf-custom-zoom-input')), findsOneWidget);
        await tester.enterText(
          find.byKey(const ValueKey('pdf-custom-zoom-input')),
          '80',
        );
        await tester.tap(find.byKey(const ValueKey('pdf-custom-zoom-confirm')));
        await tester.pumpAndSettle();
        await pumpUntil(() => find.text('80%').evaluate().isNotEmpty);
        expect(find.text('80%'), findsOneWidget);

        // Click Fit Page — page must remain freely scaled (not snapped back to fit width).
        await tester.tap(find.byKey(const ValueKey('pdf-zoom-fit-page')));
        await tester.pumpAndSettle();
        await pumpUntil(() => find.text('80%').evaluate().isEmpty);
        final fitPageLabel = (tester.widget<Text>(
          find.descendant(
            of: find.byKey(const ValueKey('pdf-zoom-percent-btn')),
            matching: find.byType(Text),
          ),
        )).data!;
        final fitPagePct = int.parse(fitPageLabel.replaceAll('%', ''));
        expect(fitPagePct, lessThan(100));

        // Drag zoom slider right to increase zoom freely, then set back to 85% via custom input.
        final sliderWidget = tester.widget<Slider>(
          find.byKey(const ValueKey('pdf-zoom-slider')),
        );
        sliderWidget.onChanged?.call(125.0);
        await pumpUntil(() => find.text('125%').evaluate().isNotEmpty);
        expect(find.text('125%'), findsOneWidget);

        // Set 85% before doing exam questions so we also verify 85% persists across reopen.
        sliderWidget.onChanged?.call(85.0);
        await pumpUntil(() => find.text('85%').evaluate().isNotEmpty);

        // 2. Inline Text Box Answer (no modal AlertDialog blocking the question!).
        await tester.tap(find.byKey(const ValueKey('pdf-tool-textbox')));
        await tester.pump();
        final canvasCenter = tester.getCenter(find.byType(PdfViewer));
        await tester.tapAt(canvasCenter);
        await tester.pump();

        expect(find.byKey(const ValueKey('pdf-inline-answer-input')), findsOneWidget);
        expect(find.byType(AlertDialog), findsNothing);
        await tester.enterText(
          find.byKey(const ValueKey('pdf-inline-answer-input')),
          '第1题答案B：保持呼吸道通畅',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(find.byKey(const ValueKey('pdf-inline-answer-input')), findsNothing);

        // 3. Draw a freehand ink stroke.
        await tester.tap(find.byKey(const ValueKey('pdf-tool-ink')));
        await tester.pump();
        await tester.dragFrom(
          canvasCenter + const Offset(-80, 60),
          const Offset(120, 24),
        );
        await tester.pump();

        // 4. Add a highlight and an underline markup.
        await tester.tap(find.byKey(const ValueKey('pdf-tool-highlight')));
        await tester.pump();
        await tester.dragFrom(
          canvasCenter + const Offset(-100, -100),
          const Offset(140, 14),
        );
        await tester.pump();

        await tester.tap(find.byKey(const ValueKey('pdf-tool-line')));
        await tester.pump();
        await tester.dragFrom(
          canvasCenter + const Offset(-100, -50),
          const Offset(130, 12),
        );
        await tester.pump();

        // 5. Undo and redo the underline markup.
        await tester.tap(find.byKey(const ValueKey('pdf-action-undo')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('pdf-action-redo')));
        await tester.pump();

        // 5b. Exercise eraser on the freehand ink stroke, then undo to restore it.
        await tester.tap(find.byKey(const ValueKey('pdf-tool-eraser')));
        await tester.pump();
        await tester.dragFrom(
          canvasCenter + const Offset(-80, 60),
          const Offset(120, 24),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('pdf-action-undo')));
        await tester.pump();

        // 6. Navigate to page 2 (pure scanned image page — NO native text layer)
        //    and immediately type an answer WITHOUT waiting for OCR!
        await tester.tap(find.byKey(const ValueKey('pdf-page-next')));
        await pumpUntil(() => find.text('2 / 2').evaluate().isNotEmpty);
        await tester.tap(find.byKey(const ValueKey('pdf-tool-textbox')));
        await tester.pump();
        await tester.tapAt(canvasCenter);
        await tester.pump();
        expect(find.byKey(const ValueKey('pdf-inline-answer-input')), findsOneWidget);
        await tester.enterText(
          find.byKey(const ValueKey('pdf-inline-answer-input')),
          '扫描页第2题：直接做题无需等待OCR',
        );
        await tester.tap(find.byKey(const ValueKey('pdf-inline-answer-confirm')));
        await tester.pump();

        // 7. Save explicitly via toolbar button and drain async file I/O layers.
        await tester.ensureVisible(find.byKey(const ValueKey('pdf-action-save')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('pdf-action-save')));
        await tester.pump(const Duration(milliseconds: 600));

        // Verify companion edit file & reading state on disk.
        final readingStore = PdfReadingStore(repo);
        late String entryId;
        await tester.runAsync(() async {
          entryId = await readingStore.entryIdFor(examRelPath);
        });
        var savedEditReady = false;
        var savedReadingReady = false;
        late PdfEditDocument savedDoc;
        PdfReadingState? savedReading;
        for (var i = 0; i < 80 && !(savedEditReady && savedReadingReady); i++) {
          await tester.runAsync(() async {
            await Future<void>.delayed(const Duration(milliseconds: 30));
            if (await repo.fs.exists(PdfEditStore(repo).pathFor(entryId))) {
              savedDoc = (await PdfEditStore(repo).read(entryId)).doc;
              savedEditReady = savedDoc.textBoxes.length >= 2;
            }
            if (await repo.fs.exists(readingStore.pathFor(entryId))) {
              savedReading = await readingStore.read(entryId);
              final loc = PdfReaderLocation.fromJson(
                savedReading?.extra['readerView'],
              );
              savedReadingReady =
                  savedReading?.page == 2 && loc?.zoomMode == PdfZoomMode.free;
            }
          });
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(savedEditReady, isTrue);
        expect(savedReadingReady, isTrue);
        expect(savedDoc.textBoxes, hasLength(2));
        expect(
          savedDoc.textBoxes.map((b) => b.text),
          containsAll([
            '第1题答案B：保持呼吸道通畅',
            '扫描页第2题：直接做题无需等待OCR',
          ]),
        );
        expect(savedDoc.strokes, hasLength(1));
        expect(savedDoc.markups.length, greaterThanOrEqualTo(2));
        expect(savedReading, isNotNull);
        final savedLoc = PdfReaderLocation.fromJson(
          savedReading!.extra['readerView'],
        );
        expect(savedLoc, isNotNull);
        expect(savedLoc!.zoomMode, PdfZoomMode.free);
        expect(pdfZoomToPercent(savedLoc.absoluteZoom!), 85);

        // 8. Close and reopen the reader — verify 85% zoom & all edits survive!
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 250));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 300)),
        );
        await tester.pumpWidget(buildReader(const ValueKey('session-2')));
        await pumpUntil(
          () =>
              find.text('85%').evaluate().isNotEmpty &&
              find.text('2 / 2').evaluate().isNotEmpty,
          maxSteps: 120,
        );
        expect(find.text('85%'), findsOneWidget);
        expect(find.text('2 / 2'), findsOneWidget);

        // 9. Export preserved PDF and confirm original text + Chinese answers are both present.
        await tester.runAsync(() async {
          final sourceFile = File('${vaultDir.path}/$examRelPath');
          final exportedFile = File('${vaultDir.path}/exported_exam.pdf');
          final origBytes = await sourceFile.readAsBytes();
          await exportPreservedPdf(
            source: sourceFile,
            editDoc: savedDoc,
            target: exportedFile,
          );
          expect(await sourceFile.readAsBytes(), origBytes);
          final outDoc = await PdfDocument.openFile(exportedFile.path);
          try {
            expect(outDoc.pages, hasLength(2));
            final p1Text = (await outDoc.pages[0].loadText())!.fullText;
            final p2Text = (await outDoc.pages[1].loadText())!.fullText;
            expect(p1Text, contains('Question 1'));
            expect(p1Text.replaceAll(RegExp(r'\s+'), ''), contains('第1题答案B：保持呼吸道通畅'));
            expect(p2Text.replaceAll(RegExp(r'\s+'), ''), contains('扫描页第2题：直接做题无需等待OCR'));
          } finally {
            await outDoc.dispose();
          }
        });

        // Cleanly unmount session-2 and flush pdfrx's background page-load timer.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 300));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
      },
    );
  });
}

/// Builds a real 2-page PDF:
/// - Page 1: native selectable text exam questions.
/// - Page 2: pure scanned image page (no embedded text layer) to verify
///   non-blocking editing without waiting for OCR.
List<int> _buildTwoPageMixedExamPdf() {
  final scanImg = img.Image(width: 240, height: 340);
  img.fill(scanImg, color: img.ColorRgb8(248, 247, 242));
  img.drawRect(
    scanImg,
    x1: 24,
    y1: 30,
    x2: 216,
    y2: 72,
    color: img.ColorRgb8(40, 45, 55),
  );
  final jpeg = img.encodeJpg(scanImg, quality: 85);

  const p1Content =
      'BT /F1 18 Tf 50 760 Td (PureNote Exam 2026 - Page 1) Tj '
      '0 -36 Td /F1 13 Tf (Question 1: First priority in airway care?) Tj '
      '0 -26 Td (A. Wait   B. Keep airway clear   C. Ignore) Tj '
      '0 -48 Td (Answer: ______________________________) Tj ET\n';
  const p2Content = 'q 595 0 0 842 0 0 cm /Im1 Do Q\n';

  final chunks = <List<int>>[];
  final offsets = <int>[];
  var cursor = 0;
  void writeAscii(String s) {
    final b = ascii.encode(s);
    chunks.add(b);
    cursor += b.length;
  }

  void writeObj(int id, List<int> body) {
    offsets.add(cursor);
    writeAscii('$id 0 obj\n');
    chunks.add(body);
    cursor += body.length;
    writeAscii('\nendobj\n');
  }

  writeAscii('%PDF-1.4\n');
  writeObj(1, ascii.encode('<< /Type /Catalog /Pages 2 0 R >>'));
  writeObj(2, ascii.encode('<< /Type /Pages /Count 2 /Kids [3 0 R 6 0 R] >>'));
  writeObj(
    3,
    ascii.encode(
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] '
      '/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
    ),
  );
  writeObj(
    4,
    ascii.encode('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'),
  );
  writeObj(
    5,
    ascii.encode(
      '<< /Length ${p1Content.length} >>\nstream\n${p1Content}endstream',
    ),
  );
  writeObj(
    6,
    ascii.encode(
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] '
      '/Resources << /XObject << /Im1 7 0 R >> >> /Contents 8 0 R >>',
    ),
  );
  final imgHeader = ascii.encode(
    '<< /Type /XObject /Subtype /Image /Width 240 /Height 340 '
    '/ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode '
    '/Length ${jpeg.length} >>\nstream\n',
  );
  final imgFooter = ascii.encode('\nendstream');
  writeObj(7, [...imgHeader, ...jpeg, ...imgFooter]);
  writeObj(
    8,
    ascii.encode(
      '<< /Length ${p2Content.length} >>\nstream\n${p2Content}endstream',
    ),
  );

  final xrefOffset = cursor;
  writeAscii('xref\n0 ${offsets.length + 1}\n0000000000 65535 f \n');
  for (final off in offsets) {
    writeAscii('${off.toString().padLeft(10, '0')} 00000 n \n');
  }
  writeAscii(
    'trailer\n<< /Size ${offsets.length + 1} /Root 1 0 R >>\n'
    'startxref\n$xrefOffset\n%%EOF\n',
  );

  final out = <int>[];
  for (final c in chunks) {
    out.addAll(c);
  }
  return out;
}
