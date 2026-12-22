import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdfrx/pdfrx.dart';
import 'package:recording/pdf/pdf_annotations.dart';
import 'package:recording/pdf/pdf_export_service.dart';
import 'package:recording/pdf/pdf_preserved_export.dart';
import 'package:recording/scan/pdf_ocr_layout.dart';
import 'package:recording/scan/scan_service.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

const _answerRect = PdfNormRect(left: .14, top: .36, right: .75, bottom: .57);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory scratch;
  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('purenote-study-');
    Pdfrx.cacheDirectoryPath = scratch.path;
  });
  tearDown(() async {
    await scratch.delete(recursive: true);
  });

  test('incremental export retains source bytes and searchable answers on a cropped rotated page', () async {
    await pdfrxFlutterInitialize();
    final bytes = _textPdf(rotation: 90);
    final source = await File('${scratch.path}/护理-试卷.pdf').writeAsBytes(bytes);
    final target = File('${scratch.path}/副本.pdf');
    final now = DateTime(2026);
    final edits = PdfEditDocument(
      entryId: 'study',
      textBoxes: [
        PdfTextBoxItem(
          id: 'answer',
          page: 1,
          rect: _answerRect,
          text: 'Answer B: 护理措施',
          fontSizeRatio: .027,
          fontFamily: 'serif',
          backgroundArgb: 0,
          created: now,
        ),
      ],
      markups: [
        PdfMarkupAnnotation(
          id: 'h',
          page: 1,
          kind: PdfMarkupKind.highlight,
          rects: const [_answerRect],
          created: now,
        ),
      ],
      strokes: [
        PdfInkStroke(
          id: 'ink',
          page: 1,
          points: const [PdfNormPoint(.15, .22), PdfNormPoint(.25, .24)],
          colorArgb: 0xffcc0000,
          strokeWidth: .01,
          created: now,
        ),
      ],
    );
    await exportPreservedPdf(source: source, editDoc: edits, target: target);
    expect(await source.readAsBytes(), bytes);
    final result = await target.readAsBytes();
    expect(result.sublist(0, bytes.length), bytes);
    expect(result.length, greaterThan(bytes.length));

    final pdf = await PdfDocument.openFile(target.path);
    try {
      final page = pdf.pages.single;
      expect(page.width, closeTo(510, .01));
      expect(page.height, closeTo(380, .01));
      final text = (await page.loadText())!.fullText;
      expect(text, contains('Original selectable question'));
      expect(text, contains('Answer B:'));
      expect(text, contains('护理措施'));
      final image = (await page.render(width: 510, height: 380))!;
      try {
        final pixels = image.pixels;
        final offset = (87 * 510 + 95) * 4;
        expect(pixels[offset + 2], greaterThan(130));
        expect(pixels[offset + 1], lessThan(120));
      } finally {
        image.dispose();
      }
    } finally {
      await pdf.dispose();
    }
  });

  test(
    'invisible OCR keeps every rendered pixel of the original scan',
    () async {
      await pdfrxFlutterInitialize();
      final image = img.Image(width: 103, height: 140);
      img.fill(image, color: img.ColorRgb8(235, 232, 221));
      img.drawRect(
        image,
        x1: 22,
        y1: 15,
        x2: 70,
        y2: 40,
        color: img.ColorRgb8(51, 54, 65),
      );
      final bytes = buildPdf14FromJpegPages([
        PdfExportPageInput(
          widthPt: 309,
          heightPt: 420,
          jpegBytes: img.encodeJpg(image),
          pixelWidth: 103,
          pixelHeight: 140,
        ),
      ]);
      final source = await File('${scratch.path}/scan.pdf').writeAsBytes(bytes);
      final target = File('${scratch.path}/scan-search.pdf');
      const line = OcrLineBox(
        text: 'Scan local OCR 护理',
        left: .15,
        top: .12,
        right: .62,
        bottom: .2,
        words: [
          OcrWordBox(text: 'Scan', left: .15, top: .12, right: .28, bottom: .2),
          OcrWordBox(text: '护理', left: .34, top: .12, right: .52, bottom: .2),
        ],
      );
      await exportPreservedPdf(
        source: source,
        editDoc: const PdfEditDocument(entryId: 'scan'),
        target: target,
        searchableOcr: const {
          1: [line],
        },
      );
      expect((await target.readAsBytes()).sublist(0, bytes.length), bytes);
      final original = await PdfDocument.openFile(source.path);
      final output = await PdfDocument.openFile(target.path);
      try {
        final text = (await output.pages.single.loadText())!.fullText;
        expect(text, contains('Scan local OCR'));
        expect(text, contains('护理'));
        expect(await _pixels(output), await _pixels(original));
      } finally {
        await output.dispose();
        await original.dispose();
      }
    },
  );

  test(
    'same-file and canceled export preserve the source and existing output',
    () async {
      final bytes = _textPdf();
      final source = await File('${scratch.path}/source.pdf')
          .writeAsBytes(bytes);
      const edits = PdfEditDocument(entryId: 'original');
      await expectLater(
        exportPreservedPdf(source: source, editDoc: edits, target: source),
        throwsStateError,
      );
      final target = await File('${scratch.path}/output.pdf')
          .writeAsString('existing');
      await expectLater(
        exportPreservedPdf(
          source: source,
          editDoc: edits,
          target: target,
          isCancelled: () => true,
        ),
        throwsA(isA<PdfExportCancelled>()),
      );
      expect(await source.readAsBytes(), bytes);
      expect(await target.readAsString(), 'existing');
    },
  );

  test('two stale editors merge independent items and keep a same-item recovery copy', () async {
    final repo = VaultRepository(DirectoryVaultFs(scratch));
    await repo.ensureIndex();
    final store = PdfEditStore(repo);
    PdfEditController editor([PdfEditDocument? initial]) => PdfEditController(
      store: store,
      entryId: 'exam',
      initial: initial,
      sourceSha256: 'source-a',
    );
    final laptop = editor();
    final otherDevice = editor();
    laptop.addTextBox(page: 1, rect: _answerRect, text: 'Answer A');
    otherDevice.addTextBox(
      page: 1,
      rect: _answerRect,
      text: 'Answer B',
      fontFamily: 'monospace',
    );
    await Future.wait([laptop.saveNow(), otherDevice.saveNow()]);
    final initial = (await store.read('exam')).doc;
    expect(initial.sourceSha256, 'source-a');
    expect(
      initial.textBoxes.map((box) => box.text),
      unorderedEquals(['Answer A', 'Answer B']),
    );
    expect(
      initial.textBoxes.singleWhere((e) => e.text == 'Answer B').fontFamily,
      'monospace',
    );
    expect(laptop.canUndo, isTrue);
    final first = editor(initial);
    final second = editor(initial);
    first.updateTextBox(initial.textBoxes.first.id, text: 'First revision');
    second.updateTextBox(initial.textBoxes.first.id, text: 'Second revision');
    await first.saveNow();
    await expectLater(second.saveNow(), throwsStateError);
    final recovery = (await repo.fs.list('.recording/pdf/conflicts')).single;
    expect(
      await repo.fs.readString('.recording/pdf/conflicts/${recovery.name}'),
      contains('Second revision'),
    );
    expect(
      (await store.read('exam')).doc.textBoxes.first.text,
      'First revision',
    );
    expect(
      store.save(
        const PdfEditDocument(
          entryId: 'exam',
          extra: {'sourceSha256': 'source-b'},
        ),
      ),
      throwsStateError,
    );
    laptop.dispose();
    otherDevice.dispose();
    first.dispose();
    second.dispose();
    await second.saveNow().catchError((Object _) {});
  });

  test('dispose queues the latest edit behind a pending write', () async {
    final repo = VaultRepository(DirectoryVaultFs(scratch));
    await repo.ensureIndex();
    final store = PdfEditStore(repo);
    final editor = PdfEditController(store: store, entryId: 'queue');
    final box = editor.addTextBox(page: 1, rect: _answerRect, text: 'First');
    final first = editor.saveNow();
    editor.updateTextBox(box.id, text: 'Latest');
    editor.dispose();
    await first;
    await editor.saveNow();
    expect((await store.read('queue')).doc.textBoxes.single.text, 'Latest');
  });

  test('OCR orders columns, retains headers and repeated labels, and splits joined columns', () {
    OcrLineBox line(String text, double left, double top, double right) =>
        OcrLineBox(
          text: text,
          left: left,
          top: top,
          right: right,
          bottom: top + .025,
        );
    OcrWordBox word(String text, double left, double right) => OcrWordBox(
      text: text,
      left: left,
      top: .29,
      right: right,
      bottom: .315,
    );
    final input = [
      line('Full width heading', .06, .04, .94),
      line('Right 1', .55, .12, .90),
      line('Left 1', .08, .12, .44),
      line('Repeat', .55, .20, .85),
      line('Repeat', .08, .20, .39),
      OcrLineBox(
        text: 'Left 3 Right 3',
        left: .08,
        top: .29,
        right: .90,
        bottom: .315,
        words: [
          word('Left', .08, .18),
          word('3', .20, .24),
          word('Right', .55, .69),
          word('3', .73, .76),
        ],
      ),
      line('Full width footer', .06, .90, .94),
    ];
    final result = orderPdfOcrLines(input);
    expect(result.map((line) => line.text), [
      'Full width heading',
      'Left 1',
      'Repeat',
      'Left 3',
      'Right 1',
      'Repeat',
      'Right 3',
      'Full width footer',
    ]);
    expect(result[3].words.last.right, .24);
    expect(result[6].words.first.left, .55);
  });
}

Future<Uint8List> _pixels(PdfDocument doc) async {
  final image = (await doc.pages.single.render(width: 103, height: 140))!;
  try {
    return Uint8List.fromList(image.pixels);
  } finally {
    image.dispose();
  }
}

Uint8List _textPdf({int rotation = 0}) {
  const content =
      '0 0.2 0.8 RG 40 250 110 30 re S\n'
      'BT /F1 16 Tf 55 480 Td (Original selectable question) Tj ET\n';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Count 1 /Kids [3 0 R] >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 420 595]'
        ' /CropBox [22 44 402 554] /Rotate $rotation'
        ' /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    '<< /Length ${content.length} >>\nstream\n${content}endstream',
  ];
  final pdf = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(pdf.length);
    pdf.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = pdf.length;
  pdf.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    pdf.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  pdf.write(
    'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  return ascii.encode(pdf.toString());
}
