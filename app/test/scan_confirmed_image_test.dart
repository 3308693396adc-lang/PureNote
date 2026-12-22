import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/scan/scan_service.dart';

void main() {
  test(
    'OCR refuses a file whose pixels differ from the confirmed preview',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'recording-confirmed-scan-',
      );
      try {
        final file = File('${dir.path}/old-image.png');
        await file.writeAsBytes([1, 2, 3, 4]);
        final image = ScanImage(
          file.path,
          10,
          10,
          previewBytes: Uint8List.fromList([5, 6, 7, 8]),
        );
        await expectLater(
          ScanService().recognize(image),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'reason',
              contains('checksum failed'),
            ),
          ),
        );
        expect(await file.readAsBytes(), [1, 2, 3, 4]);
      } finally {
        await dir.delete(recursive: true);
      }
    },
  );
}
