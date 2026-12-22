import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/pdf/pdf_annotations.dart';
import 'package:recording/pdf/pdf_fit.dart';
import 'package:recording/pdf/pdf_preserved_export.dart';
import 'package:recording/pdf/pdf_reader_location.dart';
import 'package:recording/pdf/pdf_reader_page.dart';
import 'package:recording/pdf/pdf_reading_state.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Windows real desktop end-to-end PDF exam solving, free zoom, reused note sidebar, reopen & export',
    (tester) async {
      final screenshotDir = Directory(
        Platform.environment['PURENOTE_WIN_TEST_SCREENSHOTS'] ??
            r'C:\Users\33086\.gemini\antigravity\brain\f1bc19eb-cf96-47db-a262-4d060bdd289d\scratch\win_pdf_acceptance',
      );
      await screenshotDir.create(recursive: true);

      final vaultDir = await Directory.systemTemp.createTemp(
        'purenote-win-exam-vault-',
      );
      final cacheDir = await Directory.systemTemp.createTemp(
        'purenote-win-exam-cache-',
      );
      Pdfrx.cacheDirectoryPath = cacheDir.path;

      final fs = DirectoryVaultFs(vaultDir);
      final repo = VaultRepository(fs);
      await repo.createNotebook('试卷实测');
      const examRelPath = '试卷实测/2026护理综合模拟卷.pdf';
      final examFile = File('${vaultDir.path}/$examRelPath');
      await examFile.parent.create(recursive: true);
      final originalPdfBytes = _buildRealisticExamPdf();
      await examFile.writeAsBytes(originalPdfBytes, flush: true);
      await repo.ensureIndex();

      final server = VaultServer(fs);
      await server.start();
      final settings = AppSettings()
        ..vaultPath = vaultDir.path
        ..language = 'zh';
      final library = LibraryController(repo);
      await library.refresh();
      final host = AppHost(
        library: library,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        settings: settings,
        secrets: SecretStore(),
        server: server,
        onSettingsChanged: () async {},
      );

      final captureKey = GlobalKey();
      Future<void> snap(String filename) async {
        await tester.pumpAndSettle(const Duration(milliseconds: 250));
        final boundary =
            captureKey.currentContext?.findRenderObject()
                as RenderRepaintBoundary?;
        if (boundary == null) return;
        final image = await boundary.toImage(pixelRatio: 1.0);
        try {
          final byteData = await image.toByteData(
            format: ui.ImageByteFormat.png,
          );
          if (byteData != null) {
            final file = File('${screenshotDir.path}/$filename');
            await file.writeAsBytes(byteData.buffer.asUint8List(), flush: true);
          }
        } finally {
          image.dispose();
        }
      }

      Future<void> waitFor(
        bool Function() predicate, {
        Duration timeout = const Duration(seconds: 12),
      }) async {
        final deadline = DateTime.now().add(timeout);
        while (DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(milliseconds: 60));
          if (predicate()) return;
        }
      }

      Widget buildApp(Key readerKey) => RepaintBoundary(
        key: captureKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('zh'),
          supportedLocales: const [Locale('zh'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: recordingTheme(Brightness.light),
          home: PdfReaderPage(
            key: readerKey,
            library: library,
            host: host,
            relativePath: examRelPath,
            title: '2026护理综合模拟卷.pdf',
          ),
        ),
      );

      try {
        await tester.pumpWidget(buildApp(const ValueKey('win-session-1')));
        await waitFor(
          () =>
              find.byKey(const ValueKey('pdf-zoom-slider')).evaluate().isNotEmpty &&
              find.text('1 / 2').evaluate().isNotEmpty,
        );
        expect(find.byKey(const ValueKey('pdf-zoom-slider')), findsOneWidget);
        expect(find.byKey(const ValueKey('pdf-zoom-percent-btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('pdf-zoom-fit-width')), findsOneWidget);
        expect(find.byKey(const ValueKey('pdf-zoom-fit-page')), findsOneWidget);
        expect(find.byKey(const ValueKey('pdf-zoom-actual-size')), findsOneWidget);

        // 1. Free zoom controls: Fit Page -> Actual Size (100%) -> Custom 115% ->
        //    Keyboard Ctrl+- -> Slider 90%.
        await tester.tap(find.byKey(const ValueKey('pdf-zoom-fit-page')));
        await tester.pump(const Duration(milliseconds: 300));
        await snap('01_fit_page.png');

        await tester.tap(find.byKey(const ValueKey('pdf-zoom-actual-size')));
        await waitFor(() => find.text('100%').evaluate().isNotEmpty);
        expect(find.text('100%'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('pdf-zoom-percent-btn')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('pdf-custom-zoom-input')),
          '115',
        );
        await tester.tap(find.byKey(const ValueKey('pdf-custom-zoom-confirm')));
        await tester.pumpAndSettle();
        await waitFor(() => find.text('115%').evaluate().isNotEmpty);
        expect(find.text('115%'), findsOneWidget);

        // Set 90% via zoom slider callback (simulating user dragging slider).
        final slider = tester.widget<Slider>(
          find.byKey(const ValueKey('pdf-zoom-slider')),
        );
        slider.onChanged?.call(90.0);
        await waitFor(() => find.text('90%').evaluate().isNotEmpty);
        expect(find.text('90%'), findsOneWidget);

        // 2. Solve Question 1 & Question 2 on Page 1 with Mouse + Keyboard.
        final viewerRect = tester.getRect(find.byType(PdfViewer));
        await tester.tap(find.byKey(const ValueKey('pdf-tool-textbox')));
        await tester.pump(const Duration(milliseconds: 120));

        // Question 1: tap blank area near Answer 1, type inline answer, press Enter to place!
        await tester.tapAt(
          Offset(viewerRect.center.dx - 40, viewerRect.top + viewerRect.height * 0.28),
        );
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.byKey(const ValueKey('pdf-inline-answer-input')), findsOneWidget);
        expect(find.byType(AlertDialog), findsNothing);
        await tester.enterText(
          find.byKey(const ValueKey('pdf-inline-answer-input')),
          '第1题选B：立即清理呼吸道保持通畅',
        );
        await tester.pump(const Duration(milliseconds: 80));
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await waitFor(
          () => find.byKey(const ValueKey('pdf-inline-answer-input')).evaluate().isEmpty,
        );

        // Question 2: tap blank area near Answer 2, toggle Bold, type answer & confirm.
        await tester.tapAt(
          Offset(viewerRect.center.dx - 40, viewerRect.top + viewerRect.height * 0.50),
        );
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.byKey(const ValueKey('pdf-inline-answer-input')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('pdf-textbox-bold')));
        await tester.pump(const Duration(milliseconds: 80));
        await tester.enterText(
          find.byKey(const ValueKey('pdf-inline-answer-input')),
          '第2题：半坐卧位，低流量吸氧2-4L/min',
        );
        await tester.tap(find.byKey(const ValueKey('pdf-inline-answer-confirm')));
        await waitFor(
          () => find.byKey(const ValueKey('pdf-inline-answer-input')).evaluate().isEmpty,
        );

        // Highlight key phrase on Page 1.
        await tester.tap(find.byKey(const ValueKey('pdf-tool-highlight')));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.dragFrom(
          Offset(viewerRect.center.dx - 160, viewerRect.top + viewerRect.height * 0.22),
          const Offset(240, 18),
        );
        await tester.pump(const Duration(milliseconds: 120));

        // Underline key concept on Page 1.
        await tester.tap(find.byKey(const ValueKey('pdf-tool-line')));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.dragFrom(
          Offset(viewerRect.center.dx - 160, viewerRect.top + viewerRect.height * 0.42),
          const Offset(220, 14),
        );
        await tester.pump(const Duration(milliseconds: 120));

        // Freehand pen circle / check mark beside Question 1.
        await tester.tap(find.byKey(const ValueKey('pdf-tool-ink')));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.dragFrom(
          Offset(viewerRect.center.dx + 145, viewerRect.top + viewerRect.height * 0.28),
          const Offset(45, 22),
        );
        await tester.pump(const Duration(milliseconds: 120));

        // Draw an extra stray ink stroke well below Question 2, erase it with Eraser,
        // then verify Undo restores it and Redo erases it cleanly.
        await tester.dragFrom(
          Offset(viewerRect.center.dx - 80, viewerRect.top + viewerRect.height * 0.78),
          const Offset(90, 20),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byKey(const ValueKey('pdf-tool-eraser')));
        await tester.pump(const Duration(milliseconds: 80));
        await tester.dragFrom(
          Offset(viewerRect.center.dx - 85, viewerRect.top + viewerRect.height * 0.78),
          const Offset(100, 24),
        );
        await tester.pump(const Duration(milliseconds: 100));
        // Undo restores erased stroke, Redo re-applies erase cleanly.
        await tester.tap(find.byKey(const ValueKey('pdf-action-undo')));
        await tester.pump(const Duration(milliseconds: 80));
        await tester.tap(find.byKey(const ValueKey('pdf-action-redo')));
        await tester.pump(const Duration(milliseconds: 120));

        await snap('02_page1_answered_and_annotated.png');

        // 3. Flip to Page 2 (pure scanned image page) — answer immediately WITHOUT waiting for OCR!
        await tester.tap(find.byKey(const ValueKey('pdf-page-next')));
        await waitFor(() => find.text('2 / 2').evaluate().isNotEmpty);
        await tester.tap(find.byKey(const ValueKey('pdf-tool-textbox')));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tapAt(
          Offset(viewerRect.center.dx - 50, viewerRect.top + viewerRect.height * 0.42),
        );
        await tester.pump(const Duration(milliseconds: 150));
        await tester.enterText(
          find.byKey(const ValueKey('pdf-inline-answer-input')),
          '第3题（扫描件直接作答）：严密监测SpO2与呼吸频率',
        );
        await tester.tap(find.byKey(const ValueKey('pdf-inline-answer-confirm')));
        await waitFor(
          () => find.byKey(const ValueKey('pdf-inline-answer-input')).evaluate().isEmpty,
        );

        // 4. Open reused right-hand NoteEditorPage sidebar & export annotations to linked note.
        await tester.tap(find.byKey(const ValueKey('pdf-toggle-right-sidebar')));
        await waitFor(
          () => find.byKey(const ValueKey('pdf-switch-linked-note')).evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(milliseconds: 500));

        // Open Save & Export menu -> Export All Notes to Right Editor.
        await tester.tap(find.byKey(const ValueKey('pdf-save-export-menu')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('汇总全部批注到右侧笔记'));
        await tester.pump(const Duration(milliseconds: 800));

        // Save all (PDF edits + reading zoom + right note) via Save button.
        await tester.tap(find.byKey(const ValueKey('pdf-action-save')));
        await tester.pump(const Duration(milliseconds: 600));
        await snap('03_page2_and_reused_right_note.png');

        // Verify disk persistence of edits, zoom (90%), and companion note file.
        final readingStore = PdfReadingStore(repo);
        final entryId = await readingStore.entryIdFor(examRelPath);
        final editStore = PdfEditStore(repo);
        late PdfEditDocument savedEdits;
        PdfReadingState? savedReading;
        final deadline = DateTime.now().add(const Duration(seconds: 8));
        while (DateTime.now().isBefore(deadline)) {
          savedEdits = (await editStore.read(entryId)).doc;
          savedReading = await readingStore.read(entryId);
          final loc = PdfReaderLocation.fromJson(savedReading?.extra['readerView']);
          if (savedEdits.textBoxes.length == 3 &&
              savedReading?.page == 2 &&
              loc?.zoomMode == PdfZoomMode.free) {
            break;
          }
          await tester.pump(const Duration(milliseconds: 100));
        }

        expect(savedEdits.textBoxes, hasLength(3));
        expect(savedEdits.strokes, hasLength(1));
        expect(savedEdits.markups.length, greaterThanOrEqualTo(2));
        final savedLoc = PdfReaderLocation.fromJson(savedReading?.extra['readerView']);
        expect(savedLoc, isNotNull);
        expect(pdfZoomToPercent(savedLoc!.absoluteZoom!), 90);

        final linkedNotePath = savedReading?.extra['linkedNotePath'] as String?;
        expect(linkedNotePath, isNotNull);
        expect(await fs.exists(linkedNotePath!), isTrue);
        final noteContent = await fs.readString(linkedNotePath);
        expect(noteContent, contains('2026护理综合模拟卷'));

        // 5. Close & Reopen the PDF Workbench completely — verify 0 data loss!
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 400));

        await tester.pumpWidget(buildApp(const ValueKey('win-session-2')));
        await waitFor(
          () =>
              find.text('90%').evaluate().isNotEmpty &&
              find.text('2 / 2').evaluate().isNotEmpty,
        );
        expect(find.text('90%'), findsOneWidget);
        expect(find.text('2 / 2'), findsOneWidget);
        await snap('04_reopened_90pct_and_answers_preserved.png');

        // 6. Export preserved PDF & validate via real PDFium on Windows!
        final exportedFile = File('${vaultDir.path}/2026护理综合模拟卷_已编辑.pdf');
        await exportPreservedPdf(
          source: examFile,
          editDoc: savedEdits,
          target: exportedFile,
        );
        expect(await examFile.readAsBytes(), originalPdfBytes);
        final exportedDoc = await PdfDocument.openFile(exportedFile.path);
        try {
          expect(exportedDoc.pages, hasLength(2));
          final p1Text = (await exportedDoc.pages[0].loadText())!.fullText;
          final p2Text = (await exportedDoc.pages[1].loadText())!.fullText;
          expect(p1Text, contains('Question 1'));
          expect(
            p1Text.replaceAll(RegExp(r'\s+'), ''),
            contains('立即清理呼吸道保持通畅'),
          );
          expect(
            p1Text.replaceAll(RegExp(r'\s+'), ''),
            contains('半坐卧位，低流量吸氧2-4L/min'),
          );
          expect(
            p2Text.replaceAll(RegExp(r'\s+'), ''),
            contains('严密监测SpO2与呼吸频率'),
          );
        } finally {
          await exportedDoc.dispose();
        }
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 350));
        await server.stop();
        library.dispose();
        for (final d in [vaultDir, cacheDir]) {
          for (var i = 0; i < 6; i++) {
            try {
              if (await d.exists()) await d.delete(recursive: true);
              break;
            } on FileSystemException {
              await Future<void>.delayed(const Duration(milliseconds: 150));
            }
          }
        }
      }
    },
  );
}

List<int> _buildRealisticExamPdf() {
  final scanImg = img.Image(width: 420, height: 595);
  img.fill(scanImg, color: img.ColorRgb8(252, 250, 244));
  // Draw crisp mock exam header & question lines on the scanned page.
  img.drawRect(
    scanImg,
    x1: 28,
    y1: 36,
    x2: 392,
    y2: 72,
    color: img.ColorRgb8(35, 42, 58),
  );
  img.drawRect(
    scanImg,
    x1: 28,
    y1: 110,
    x2: 392,
    y2: 185,
    color: img.ColorRgb8(210, 215, 224),
  );
  img.drawRect(
    scanImg,
    x1: 28,
    y1: 220,
    x2: 392,
    y2: 360,
    color: img.ColorRgb8(225, 230, 238),
  );
  final jpeg = img.encodeJpg(scanImg, quality: 88);

  const p1Content =
      'BT /F1 18 Tf 50 768 Td (PureNote 2026 Exam Paper - Page 1) Tj '
      '0 -40 Td /F1 13 Tf (Question 1: First priority when a patient has airway obstruction?) Tj '
      '0 -26 Td (A. Observe only   B. Clear airway immediately   C. Delay treatment) Tj '
      '0 -48 Td (Your Answer 1: __________________________________________) Tj '
      '0 -70 Td (Question 2: Recommended position and oxygen flow for mild hypoxia?) Tj '
      '0 -26 Td (Hint: Semi-Fowler position and low-flow oxygen therapy.) Tj '
      '0 -48 Td (Your Answer 2: __________________________________________) Tj ET\n';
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
    '<< /Type /XObject /Subtype /Image /Width 420 /Height 595 '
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
