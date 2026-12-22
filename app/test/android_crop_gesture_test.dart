import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/scan/image_edit.dart';
import 'package:recording/ui/scan_image_editor.dart';

Future<Uint8List> sample() async {
  final r = ui.PictureRecorder();
  Canvas(r).drawColor(Colors.white, BlendMode.src);
  final picture = r.endRecording();
  final image = await picture.toImage(400, 300);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  testWidgets(
    'all eight touch handles resize crop; confirmed PNG matches selected pixel bounds',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late Uint8List bytes;
      await tester.runAsync(() async {
        bytes = await sample();
      });
      ScanImageEditResult? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await Navigator.push<ScanImageEditResult>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ScanImageEditor(
                        bytes: bytes,
                        initialState: const ImageEditState(
                          crop: Rect.fromLTRB(.15, .15, .85, .85),
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      for (final (point, delta, axis) in [
        (const Offset(.15, .15), const Offset(16, 16), 'tl'),
        (const Offset(.85, .15), const Offset(-16, 16), 'tr'),
        (const Offset(.15, .85), const Offset(16, -16), 'bl'),
        (const Offset(.85, .85), const Offset(-16, -16), 'br'),
        (const Offset(.5, .15), const Offset(0, 16), 't'),
        (const Offset(.5, .85), const Offset(0, -16), 'b'),
        (const Offset(.15, .5), const Offset(16, 0), 'l'),
        (const Offset(.85, .5), const Offset(-16, 0), 'r'),
      ]) {
        await tester.runAsync(() async {
          await tester.tap(find.text('Open'));
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pumpAndSettle();
        final canvas = tester.getRect(
          find.byKey(const ValueKey('crop-canvas')),
        );
        final scale = math.min(
          (canvas.width - 48) / 400,
          (canvas.height - 48) / 300,
        );
        final size = Size(400 * scale, 300 * scale);
        final origin = canvas.center - Offset(size.width / 2, size.height / 2);
        expect(
          origin.dx,
          greaterThanOrEqualTo(32),
          reason: 'Visible left handle must clear Android edge-back gestures',
        );
        final gesture = await tester.startGesture(
          origin + Offset(point.dx * size.width, point.dy * size.height),
        );
        await gesture.moveBy(delta);
        await gesture.moveBy(delta);
        await tester.pump();
        await gesture.up();
        await tester.pump();
        await tester.runAsync(() async {
          await tester.tap(find.text('Use Image').first);
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        for (
          var attempt = 0;
          attempt < 100 && find.text('Review Edited Image').evaluate().isEmpty;
          attempt++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        await tester.pumpAndSettle();
        expect(find.text('Review Edited Image'), findsOneWidget);
        await tester.tap(find.widgetWithText(FilledButton, 'Use Image'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(result, isNotNull);
        final crop = result!.state.crop;
        if (axis.contains('l')) {
          expect(crop.left, greaterThan(.15));
        } else {
          expect(crop.left, .15);
        }
        if (axis.contains('r')) {
          expect(crop.right, lessThan(.85));
        } else {
          expect(crop.right, .85);
        }
        if (axis.contains('t')) {
          expect(crop.top, greaterThan(.15));
        } else {
          expect(crop.top, .15);
        }
        if (axis.contains('b')) {
          expect(crop.bottom, lessThan(.85));
        } else {
          expect(crop.bottom, .85);
        }
        await tester.runAsync(() async {
          final codec = await ui.instantiateImageCodec(result!.bytes);
          final image = (await codec.getNextFrame()).image;
          expect(image.width, (crop.width * 400).round());
          expect(image.height, (crop.height * 300).round());
          image.dispose();
          codec.dispose();
        });
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'rectangular redaction burns full region and crop removes outside pixels',
    (tester) async {
      await tester.runAsync(() async {
        final codec = await ui.instantiateImageCodec(await sample());
        final original = (await codec.getNextFrame()).image;
        codec.dispose();
        const edit = ImageEditState(
          crop: Rect.fromLTRB(.25, .25, .75, .75),
          regions: [Rect.fromLTRB(.3, .3, .7, .7)],
        );
        final output = await renderEditedImage(original, edit);
        final decoder = await ui.instantiateImageCodec(output);
        final image = (await decoder.getNextFrame()).image;
        decoder.dispose();
        expect(image.width, 200);
        expect(image.height, 150);
        final pixels = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        for (var y = 20; y < 130; y += 5) {
          for (var x = 25; x < 175; x += 5) {
            final at = (y * image.width + x) * 4;
            expect(
              [
                pixels.getUint8(at),
                pixels.getUint8(at + 1),
                pixels.getUint8(at + 2),
              ],
              [0, 0, 0],
            );
          }
        }
        image.dispose();
        original.dispose();
      });
    },
  );
}
