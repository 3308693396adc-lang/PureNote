import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// Decode to a bounded intermediate image, apply orientation via Flutter's
/// codec, then store a 512px centre square PNG (first frame for animated files).
Future<Uint8List> cropCover(Uint8List bytes) async {
  if (bytes.isEmpty || bytes.length > 25 * 1024 * 1024) {
    throw const FormatException("Choose an image under 25 MB.");
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? source;
  ui.Image? result;
  ui.Picture? picture;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final scale = math.min(
      1.0,
      1536 / math.max(descriptor.width, descriptor.height),
    );
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (descriptor.width * scale).round()),
      targetHeight: math.max(1, (descriptor.height * scale).round()),
    );
    source = (await codec.getNextFrame()).image;
    final side = math.min(source.width, source.height).toDouble();
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(
      source,
      ui.Rect.fromLTWH(
        (source.width - side) / 2,
        (source.height - side) / 2,
        side,
        side,
      ),
      const ui.Rect.fromLTWH(0, 0, 512, 512),
      ui.Paint()..filterQuality = ui.FilterQuality.high,
    );
    picture = recorder.endRecording();
    result = await picture.toImage(512, 512);
    final png = await result.toByteData(format: ui.ImageByteFormat.png);
    if (png == null) throw const FormatException("Unable to create a cover.");
    return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
  } finally {
    result?.dispose();
    picture?.dispose();
    source?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}
