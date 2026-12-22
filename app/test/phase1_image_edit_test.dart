import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/scan/image_edit.dart';
import 'package:recording/ui/scan_image_editor.dart';

Future<ui.Image> _sample() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawColor(Colors.red, BlendMode.src);
  return recorder.endRecording().toImage(100, 80);
}

Future<ui.Image> _decode(Uint8List data) async {
  final codec = await ui.instantiateImageCodec(data);
  final image = (await codec.getNextFrame()).image;
  codec.dispose();
  return image;
}

void main() {
  testWidgets('cropping and redaction are flattened into output pixels', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final source = await _sample();
      const edit = ImageEditState(
        crop: Rect.fromLTRB(.25, .25, .75, .75),
        strokes: [
          [Offset(.3, .5), Offset(.7, .5)],
        ],
      );
      final bytes = await renderEditedImage(source, edit);
      final output = await _decode(bytes);
      expect(output.width, 50);
      expect(output.height, 40);
      final pixels = (await output.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final center = (20 * output.width + 25) * 4;
      expect(
        [
          pixels.getUint8(center),
          pixels.getUint8(center + 1),
          pixels.getUint8(center + 2),
        ],
        [0, 0, 0],
      );
      final original = (await source.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      expect(original.getUint8((40 * source.width + 50) * 4), 244);
      final rotated = edit.rotate();
      expect(rotated.turns, 1);
      expect(rotated.strokes.first.first.dx, closeTo(.5, .00001));
      expect(rotated.strokes.first.first.dy, closeTo(.3, .00001));
      expect(() => edit.deskew(source, 4), throwsStateError);
      final corrected = const ImageEditState().deskew(source, 5);
      expect(
        orientedImageSize(source, corrected.turns, corrected.tilt).width,
        greaterThan(100),
      );
      final tiltedBytes = await renderEditedImage(source, corrected);
      final tilted = await _decode(tiltedBytes);
      expect(tilted.width, greaterThan(100));
      tilted.dispose();
      source.dispose();
      output.dispose();
    });
  });

  testWidgets(
    'editor exposes crop, redaction, rotation and undo on narrow screens',
    (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late ui.Image image;
      await tester.runAsync(() async {
        image = await _sample();
        final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
        final bytes = byteData!.buffer.asUint8List();
        await tester.pumpWidget(
          MaterialApp(home: ScanImageEditor(bytes: bytes)),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(find.text('Crop'), findsOneWidget);
      expect(find.text('Redact'), findsOneWidget);
      final maskChip = find.ancestor(
        of: find.text('Redact'),
        matching: find.byType(ChoiceChip),
      );
      await tester.ensureVisible(maskChip);
      await tester.pumpAndSettle();
      await tester.tap(maskChip);
      await tester.pump();
      expect(tester.widget<ChoiceChip>(maskChip).selected, isTrue);
      final painter = find.byKey(const ValueKey('crop-canvas'));
      await tester.drag(painter, const Offset(40, 0));
      await tester.pump();
      expect(find.text('Undo'), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Undo'))
            .onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      image.dispose();
    },
  );
}
