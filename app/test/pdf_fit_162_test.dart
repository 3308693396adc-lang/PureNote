import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:recording/pdf/pdf_fit.dart';
import 'package:recording/pdf/pdf_import.dart';

void main() {
  test('fit width keeps the full document column and ignores sideways drift', () {
    const view = Size(360, 640);
    const doc = Size(595, 842 * 3);
    final fit = documentFitWidthZoom(view, doc);
    final drifted = readingMatrix(
      zoom: fit * 0.98,
      viewSize: view,
      centerX: 420,
      centerY: 900,
    );
    final stable = stabilizeReadingMatrix(
      drifted,
      view,
      PdfPageLayout(
        pageLayouts: const [Rect.fromLTWH(0, 0, 595, 842)],
        documentSize: doc,
      ),
    );
    final visible = stable.calcVisibleRect(view);
    expect(visible.left, closeTo(0, 0.6));
    expect(visible.width, closeTo(doc.width, 1));
    expect(visible.top, greaterThan(0));
  });

  test('zoomed reading can move sideways but cannot leave the page', () {
    const view = Size(360, 640);
    const doc = Size(595, 2000);
    final zoom = documentFitWidthZoom(view, doc) * 2;
    final shifted = readingMatrix(
      zoom: zoom,
      viewSize: view,
      centerX: 2000,
      centerY: 100,
    );
    final stable = stabilizeReadingMatrix(
      shifted,
      view,
      PdfPageLayout(
        pageLayouts: const [Rect.fromLTWH(0, 0, 595, 2000)],
        documentSize: doc,
      ),
    );
    final visible = stable.calcVisibleRect(view);
    expect(stable.zoom, closeTo(zoom, 0.001));
    expect(visible.left, greaterThan(1));
    expect(visible.right, lessThanOrEqualTo(doc.width + 0.6));
    final inside = readingMatrix(
      zoom: zoom,
      viewSize: view,
      centerX: 300,
      centerY: 500,
    );
    final layout = PdfPageLayout(
      pageLayouts: const [Rect.fromLTWH(0, 0, 595, 2000)],
      documentSize: doc,
    );
    expect(identical(stabilizeReadingMatrix(inside, view, layout), inside), isTrue);
  });

  test('an already stable fit matrix is returned unchanged', () {
    const view = Size(300, 500);
    const doc = Size(300, 800);
    final matrix = readingMatrix(
      zoom: 1,
      viewSize: view,
      centerX: 150,
      centerY: 250,
    );
    final layout = PdfPageLayout(
      pageLayouts: const [Rect.fromLTWH(0, 0, 300, 800)],
      documentSize: doc,
    );
    expect(identical(stabilizeReadingMatrix(matrix, view, layout), matrix), isTrue);
  });

  test('device PDF header is accepted without a nearby EOF marker', () {
    final header = '%PDF-1.7\n'.codeUnits;
    expect(pdfHeaderProblem(header, 20000), isNull);
    expect(pdfHeaderProblem('not a pdf'.codeUnits, 20000), isNotNull);
    expect(pdfHeaderProblem(header, 8), isNotNull);
  });

  test('content URI and empty cache path fall back to the provider stream', () async {
    final bytes = <int>[1, 2, 3, 4];
    final fromUri = await streamForPickedPdf(
      path: 'content://media/external/file/9',
      readStream: Stream.value(bytes),
    );
    expect(await fromUri.fold<List<int>>([], (all, chunk) => all..addAll(chunk)), bytes);
    final fromEmpty = await streamForPickedPdf(
      path: '/cache/empty.pdf',
      readStream: Stream.value(bytes),
      fileExists: (_) async => true,
      fileLength: (_) async => 0,
    );
    expect(await fromEmpty.first, bytes);
    await expectLater(
      streamForPickedPdf(path: 'content://missing', readStream: null, bytes: null),
      throwsStateError,
    );
  });
}
