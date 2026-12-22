import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:recording/scan/scan_service.dart';
import 'package:recording/ui/scan_page.dart';
import 'package:recording/ui/scan_image_editor.dart';
import 'package:recording/ui/note_image_viewer.dart';

class LocalOcr extends ScanService {
  @override
  Future<OcrText> recognize(ScanImage image, {bool latin = false}) async =>
      const OcrText('User text 用户文字', 'Local OCR');
}

void main() {
  final bytes = Uint8List.fromList(
    img.encodePng(img.Image(width: 100, height: 100)),
  );
  Widget app(String locale, Widget page) => MaterialApp(
    locale: Locale(locale),
    supportedLocales: const [Locale('en'), Locale('zh')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: page,
  );
  for (final locale in ['en', 'zh']) {
    testWidgets('$locale scan, OCR and crop use app locale', (tester) async {
      tester.view.physicalSize = const Size(1000, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        app(
          locale,
          ScanPage(
            image: ScanImage('', 100, 100, previewBytes: bytes),
            service: LocalOcr(),
            vision: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(locale == 'zh' ? '插入图片' : 'Insert Image'),
        findsOneWidget,
      );
      expect(find.text(locale == 'zh' ? '询问 AI' : 'Ask AI'), findsOneWidget);
      final button = find.byIcon(Icons.text_snippet_outlined);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('User text 用户文字'), findsOneWidget);
      await tester.pumpWidget(app(locale, ScanImageEditor(bytes: bytes)));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Crop'), locale == 'en' ? findsOneWidget : findsNothing);
      expect(
        find.textContaining('Drag an edge'),
        locale == 'en' ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('image viewer double tap, drag and zoom reset', (tester) async {
    await tester.pumpWidget(app('en', NoteImageViewer(bytes: bytes)));
    await tester.pumpAndSettle();
    final viewer = find.byType(InteractiveViewer);
    final center = tester.getCenter(viewer);
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(center);
    await tester.pumpAndSettle();
    final controller = tester
        .widget<InteractiveViewer>(viewer)
        .transformationController!;
    expect(controller.value.getMaxScaleOnAxis(), 3);
    await tester.drag(viewer, const Offset(60, 30));
    await tester.pumpAndSettle();
    expect(tester.widget<InteractiveViewer>(viewer).maxScale, 16);
    await tester.tap(find.byIcon(Icons.fit_screen));
    await tester.pumpAndSettle();
    expect(controller.value.getMaxScaleOnAxis(), 1);
    expect(tester.takeException(), isNull);
  });
}
