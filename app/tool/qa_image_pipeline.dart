import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:recording/scan/image_edit.dart';
import 'package:recording/scan/scan_service.dart';

/// Explicit, local-only native OCR acceptance runner. Not part of unit-test
/// discovery: run with RECORDING_QA_OUTPUT pointing to an isolated test folder.
void main() {
  testWidgets('A/B/C/D actual flattened files and native Windows OCR', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final root = Directory(Platform.environment['RECORDING_QA_OUTPUT']!);
      final bytes = await File('${root.path}/fixtures/ocr-regions.png')
          .readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final image = (await codec.getNextFrame()).image;
      codec.dispose();
      final results = <Map<String, Object>>[];
      try {
        for (final (name, edit) in [
          ('A-original', const ImageEditState()),
          ('B-crop', const ImageEditState(crop: Rect.fromLTRB(0, 0, 1, .35))),
          (
            'C-redact',
            const ImageEditState(regions: [Rect.fromLTRB(0, .35, 1, 1)]),
          ),
          (
            'D-crop-redact',
            const ImageEditState(
              crop: Rect.fromLTRB(0, 0, 1, .65),
              regions: [Rect.fromLTRB(0, .35, 1, .65)],
            ),
          ),
        ]) {
          final flattened = await renderEditedImage(image, edit);
          final file = File(p.join(root.path, '$name.png'));
          await file.writeAsBytes(flattened, flush: true);
          final decoder = await ui.instantiateImageCodec(flattened);
          final output = (await decoder.getNextFrame()).image;
          decoder.dispose();
          final width = output.width, height = output.height;
          output.dispose();
          final ocr = await ScanService().recognize(
            ScanImage(file.path, width, height, previewBytes: flattened),
          );
          results.add({
            'case': name,
            'width': width,
            'height': height,
            'sha256': sha256.convert(flattened).toString(),
            'engine': ocr.engine,
            'text': ocr.text,
            'notice': ocr.notice,
          });
          final text = ocr.text.toUpperCase();
          expect(text, contains('ALPHA'));
          if (name == 'A-original') {
            // The engine may read CHARLIE as CHAR 凵 E in mixed-script mode.
            // Check independent numeric region IDs and retain raw OCR output.
            expect(text, contains('456'));
            expect(text, contains('789'));
          } else {
            expect(text, isNot(contains('456')));
            expect(text, isNot(contains('789')));
          }
        }
      } finally {
        image.dispose();
        await File('${root.path}/windows-ocr-ABCD.json')
            .writeAsString(const JsonEncoder.withIndent('  ').convert(results));
      }
    });
  });
}
