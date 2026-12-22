import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:recording/pdf/pdf_reader_location.dart';
import 'package:recording/pdf/pdf_reader_outline.dart';

void main() {
  test('reading location preserves within-page position and fit-relative zoom on resize', () {
    final saved = PdfReaderLocation.capture(
      page: 100,
      pageRect: const Rect.fromLTWH(2, 84000, 595, 842),
      viewport: const Rect.fromLTWH(121, 84210.5, 300, 450),
      zoom: 1.2,
      fitWidth: .6,
    );
    final restored = PdfReaderLocation.fromJson(saved.toJson())!
        .restore(const Rect.fromLTWH(2, 42000, 297.5, 421), 1.4);
    expect(restored.offset.dx, closeTo(61.5, .001));
    expect(restored.offset.dy, closeTo(42105.25, .001));
    expect(restored.zoom, closeTo(2.8, .001));
    expect(PdfReaderLocation.fromJson(saved.toJson())!.page, 100);
  });
  test('invalid or future location does not produce an invalid matrix', () {
    for (final raw in [
      null,
      {'schema': 2},
      {'schema': 1, 'page': 1, 'x': double.nan, 'y': 0, 'zoomRatio': 1},
      {'schema': 1, 'page': 1, 'x': 0, 'y': 0, 'zoomRatio': 0},
    ]) {
      expect(PdfReaderLocation.fromJson(raw), isNull);
    }
  });
  test('embedded hierarchical outline keeps real titles and exact native destinations', () {
    const dest = PdfDest(23, PdfDestCommand.fitH, [null]);
    final entries = embeddedReaderOutline(const [
      PdfOutlineNode(
        title: '用户原有目录',
        dest: null,
        children: [
          PdfOutlineNode(title: 'Chapter 2', dest: dest, children: []),
        ],
      ),
    ], 385);
    expect(entries.single.title, '用户原有目录');
    expect(entries.single.page, isNull);
    expect(entries.single.children.single.page, 23);
    expect(entries.single.children.single.destination, dest);
  });
  test(
    'generated outline uses only headings actually seen on physical pages',
    () {
      final result = outlineFromSampledText({
        1: 'Introduction\nText',
        7: 'Chapter 1 Respiratory care\nEvidence',
        12: 'Chapter 2 Assessment\nSource text',
      }, 385);
      expect(result.entries.map((e) => e.page), [7, 12]);
      expect(result.entries.map((e) => e.title), [
        'Chapter 1 Respiratory care',
        'Chapter 2 Assessment',
      ]);
    },
  );
  test(
    'printed contents is mapped only after three consistent printed footers',
    () {
      final result = outlineFromSampledText({
        2: 'Contents\nRespiratory care .... 1\nClinical assessment .... 10',
        7: 'Source text\n1',
        8: 'Source text\n2',
        9: 'Source text\n3',
      }, 385);
      expect(result.entries.map((e) => e.page), [7, 16]);
      expect(result.entries.first.title, 'Respiratory care');
    },
  );
  test(
    'ambiguous page offsets and empty scans do not invent a contents list',
    () {
      final result = outlineFromSampledText({
        2: 'Contents\nRespiratory care .... 1\nClinical assessment .... 10',
        7: 'Evidence\n1',
        8: 'Evidence\n3',
        9: 'Evidence\n2',
      }, 385);
      expect(result.entries, isEmpty);
      expect(result.message, contains('No chapters were invented'));
      expect(outlineFromSampledText({1: '', 2: ''}, 385).entries, isEmpty);
    },
  );
  test(
    'generated data keeps source text and rejects destinations outside the PDF',
    () {
      const entry = ReaderOutlineEntry(title: '原文目录', page: 300);
      expect(ReaderOutlineEntry.fromJson(entry.toJson(), 385)!.title, '原文目录');
      expect(ReaderOutlineEntry.fromJson(entry.toJson(), 80), isNull);
    },
  );
  test(
    'contents rows without a reliable page offset are not chapter destinations',
    () {
      final result = outlineFromSampledText({
        2: 'Contents\nChapter 1 Intro .... 1\nChapter 2 Review .... 20',
      }, 385);
      expect(result.entries, isEmpty);
      final direct = outlineFromSampledText({
        7: 'Chapter 1 Intro\nActual body text',
        8: 'Chapter  1  Intro\nRepeated running header',
      }, 385);
      expect(direct.entries, hasLength(1));
      expect(direct.entries.single.page, 7);
    },
  );
  test('OCR contents digits cannot create unverified distant destinations', () {
    final result = outlineFromSampledText(
      {
        2: 'Contents\nChapter 1 Intro .... 1\nChapter 2 Review .... 23',
        7: 'Actual body\n1',
        8: 'Actual body\n2',
        9: 'Actual body\n3',
        10: 'Chapter 1 Intro\nVisible chapter heading\n4',
      },
      385,
      ocrPages: {2, 7, 8, 9, 10},
    );
    expect(result.entries, hasLength(1));
    expect(result.entries.single.page, 10);
  });
}
