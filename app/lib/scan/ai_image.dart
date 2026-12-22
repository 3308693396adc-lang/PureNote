import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Request copies only. The caller retains the unmodified vault attachment.
class PreparedAiImage {
  const PreparedAiImage(this.bytes, this.dataUrl, this.timings);
  final Uint8List bytes;
  final String dataUrl;
  final Map<String, int> timings;
}

Future<PreparedAiImage> prepareAiImage(Uint8List source) =>
    Isolate.run(() => prepareAiImageSync(source));

PreparedAiImage prepareAiImageSync(Uint8List source) {
  final clock = Stopwatch()..start();
  if (source.isEmpty || source.length > 50 * 1024 * 1024) {
    throw StateError('Choose a valid image under 50 MB');
  }
  final decoder = img.findDecoderForData(source);
  final info = decoder?.startDecode(source);
  if (info == null || info.width * info.height > 50000000) {
    throw StateError('Image is unreadable or too large.');
  }
  final decoded = decoder!.decodeFrame(0);
  if (decoded == null) {
    throw StateError('Unable to read this image. Choose it again.');
  }
  final decodeMs = clock.elapsedMilliseconds;
  final oriented = img.bakeOrientation(decoded);
  final longest = oriented.width > oriented.height
      ? oriented.width
      : oriented.height;
  var output = source;
  var mime = source.length > 2 && source[0] == 0xff && source[1] == 0xd8
      ? 'jpeg'
      : source.length > 8 && source[0] == 0x89 && source[1] == 0x50
      ? 'png'
      : source.length > 12 && source[8] == 0x57 && source[9] == 0x45
      ? 'webp'
      : '';
  // Preserve small, already efficient files (including lossless textbook PNGs).
  if (longest > 3072 || source.length > 6 * 1024 * 1024 || mime.isEmpty) {
    final resized = longest <= 3072
        ? oriented
        : img.copyResize(
            oriented,
            width: oriented.width >= oriented.height ? 3072 : null,
            height: oriented.height > oriented.width ? 3072 : null,
            interpolation: img.Interpolation.average,
          );
    final white = img.Image(width: resized.width, height: resized.height);
    img.fill(white, color: img.ColorRgb8(255, 255, 255));
    img.compositeImage(white, resized);
    output = Uint8List.fromList(img.encodeJpg(white, quality: 92));
    mime = 'jpeg';
  }
  if (output.length > 8 * 1024 * 1024) {
    throw StateError('Image is too large. Crop it and retry.');
  }
  final processMs = clock.elapsedMilliseconds - decodeMs;
  final url = 'data:image/$mime;base64,${base64Encode(output)}';
  return PreparedAiImage(output, url, {
    'decodeMs': decodeMs,
    'resizeEncodeMs': processMs,
    'base64Ms': clock.elapsedMilliseconds - decodeMs - processMs,
    'totalMs': clock.elapsedMilliseconds,
    'sourceBytes': source.length,
    'requestImageBytes': output.length,
  });
}
