import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as img;
import 'package:win32/win32.dart';

/// Encoded payloads ready to be placed onto the Windows system clipboard.
class WindowsClipboardImagePayload {
  const WindowsClipboardImagePayload({
    required this.dibBytes,
    required this.pngBytes,
    required this.width,
    required this.height,
  });

  /// 40-byte `BITMAPINFOHEADER` + bottom-up 32-bit BGRA pixel buffer (`CF_DIB`).
  final Uint8List dibBytes;

  /// Lossless PNG bytes written under the registered `"PNG"` clipboard format
  /// so Chromium/WebView2/Office apps preserve crisp image data.
  final Uint8List pngBytes;
  final int width;
  final int height;
}

/// Decodes arbitrary image bytes (PNG, JPEG, WebP, BMP, GIF), bakes EXIF
/// orientation, composites alpha onto white, and produces both `CF_DIB` and
/// `PNG` payloads suitable for the Windows clipboard.
WindowsClipboardImagePayload encodeImageToWindowsClipboardPayloadSync(
  Uint8List sourceBytes,
) {
  if (sourceBytes.isEmpty || sourceBytes.length > 50 * 1024 * 1024) {
    throw StateError('Choose a valid image under 50 MB');
  }
  final decoded = img.decodeImage(sourceBytes);
  if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
    throw StateError('Unable to copy image. Please retry.');
  }
  if (decoded.width * decoded.height > 50000000) {
    throw StateError('Image is unreadable or too large.');
  }
  final oriented = img.bakeOrientation(decoded);
  final width = oriented.width;
  final height = oriented.height;

  const headerSize = 40;
  final stride = width * 4;
  final pixelBytesLen = stride * height;
  final dib = Uint8List(headerSize + pixelBytesLen);
  final header = ByteData.sublistView(dib, 0, headerSize);
  // BITMAPINFOHEADER (little-endian)
  header.setUint32(0, headerSize, Endian.little); // biSize
  header.setInt32(4, width, Endian.little); // biWidth
  header.setInt32(8, height, Endian.little); // biHeight (positive = bottom-up)
  header.setUint16(12, 1, Endian.little); // biPlanes
  header.setUint16(14, 32, Endian.little); // biBitCount (BGRA)
  header.setUint32(16, 0, Endian.little); // biCompression (BI_RGB)
  header.setUint32(20, pixelBytesLen, Endian.little); // biSizeImage
  header.setInt32(24, 3780, Endian.little); // biXPelsPerMeter (~96 DPI)
  header.setInt32(28, 3780, Endian.little); // biYPelsPerMeter (~96 DPI)
  header.setUint32(32, 0, Endian.little); // biClrUsed
  header.setUint32(36, 0, Endian.little); // biClrImportant

  final hasAlpha = oriented.numChannels >= 4;
  var outOffset = headerSize;
  for (var y = height - 1; y >= 0; y--) {
    for (var x = 0; x < width; x++) {
      final pixel = oriented.getPixel(x, y);
      final r = pixel.r.toDouble();
      final g = pixel.g.toDouble();
      final b = pixel.b.toDouble();
      final a = hasAlpha ? pixel.aNormalized : 1.0;
      final outR = (r * a + 255.0 * (1.0 - a)).round().clamp(0, 255);
      final outG = (g * a + 255.0 * (1.0 - a)).round().clamp(0, 255);
      final outB = (b * a + 255.0 * (1.0 - a)).round().clamp(0, 255);
      dib[outOffset++] = outB;
      dib[outOffset++] = outG;
      dib[outOffset++] = outR;
      dib[outOffset++] = 255;
    }
  }

  final isAlreadyPng =
      sourceBytes.length >= 8 &&
      sourceBytes[0] == 0x89 &&
      sourceBytes[1] == 0x50 &&
      sourceBytes[2] == 0x4e &&
      sourceBytes[3] == 0x47;
  final pngBytes = isAlreadyPng
      ? sourceBytes
      : Uint8List.fromList(img.encodePng(oriented));

  return WindowsClipboardImagePayload(
    dibBytes: dib,
    pngBytes: pngBytes,
    width: width,
    height: height,
  );
}

bool _writeClipboardFormat(int format, Uint8List bytes) {
  final hMem = GlobalAlloc(GMEM_MOVEABLE, bytes.length);
  if (hMem == nullptr) return false;
  final ptr = GlobalLock(hMem);
  if (ptr == nullptr) {
    GlobalFree(hMem);
    return false;
  }
  try {
    ptr.cast<Uint8>().asTypedList(bytes.length).setAll(0, bytes);
  } finally {
    GlobalUnlock(hMem);
  }
  final placed = SetClipboardData(format, hMem.address);
  if (placed == 0) {
    GlobalFree(hMem);
    return false;
  }
  return true;
}

/// Copies an image to the Windows system clipboard using native Win32 APIs
/// (`CF_DIB` + `"PNG"` format) so it pastes cleanly into PureNote, browsers,
/// Office apps, and chat tools.
Future<void> copyImageToWindowsClipboard(Uint8List imageBytes) async {
  if (!Platform.isWindows) {
    throw UnsupportedError('Windows image clipboard is only available on Windows.');
  }
  final payload = await Isolate.run(
    () => encodeImageToWindowsClipboardPayloadSync(imageBytes),
  );
  // Clipboard can be briefly locked by another app; retry a few times smoothly.
  var opened = false;
  for (var attempt = 0; attempt < 5; attempt++) {
    if (OpenClipboard(NULL) != 0) {
      opened = true;
      break;
    }
    await Future<void>.delayed(Duration(milliseconds: 25 * (attempt + 1)));
  }
  if (!opened) {
    throw StateError('Unable to copy image. Please retry.');
  }
  try {
    if (EmptyClipboard() == 0) {
      throw StateError('Unable to copy image. Please retry.');
    }
    final wroteDib = _writeClipboardFormat(CF_DIB, payload.dibBytes);
    final pngName = 'PNG'.toNativeUtf16();
    var wrotePng = false;
    try {
      final pngFormat = RegisterClipboardFormat(pngName);
      if (pngFormat != 0) {
        wrotePng = _writeClipboardFormat(pngFormat, payload.pngBytes);
      }
    } finally {
      calloc.free(pngName);
    }
    if (!wroteDib && !wrotePng) {
      throw StateError('Unable to copy image. Please retry.');
    }
  } finally {
    CloseClipboard();
  }
}

Uint8List? _readClipboardFormat(int format) {
  final handle = GetClipboardData(format);
  if (handle == 0) return null;
  final hMem = Pointer<Void>.fromAddress(handle);
  final size = GlobalSize(hMem);
  if (size <= 0 || size > 50 * 1024 * 1024) return null;
  final ptr = GlobalLock(hMem);
  if (ptr == nullptr) return null;
  try {
    return Uint8List.fromList(ptr.cast<Uint8>().asTypedList(size));
  } finally {
    GlobalUnlock(hMem);
  }
}

/// Reads an image (registered `"PNG"` format first, falling back to `CF_DIB`)
/// from the Windows system clipboard as PNG bytes, or returns `null` when no
/// image is present.
Future<Uint8List?> readImageFromWindowsClipboard() async {
  if (!Platform.isWindows) return null;
  var opened = false;
  for (var attempt = 0; attempt < 4; attempt++) {
    if (OpenClipboard(NULL) != 0) {
      opened = true;
      break;
    }
    await Future<void>.delayed(Duration(milliseconds: 20 * (attempt + 1)));
  }
  if (!opened) return null;
  Uint8List? pngBytes;
  Uint8List? dibBytes;
  try {
    final pngName = 'PNG'.toNativeUtf16();
    try {
      final pngFormat = RegisterClipboardFormat(pngName);
      if (pngFormat != 0 && IsClipboardFormatAvailable(pngFormat) != 0) {
        pngBytes = _readClipboardFormat(pngFormat);
      }
    } finally {
      calloc.free(pngName);
    }
    if (pngBytes == null && IsClipboardFormatAvailable(CF_DIB) != 0) {
      dibBytes = _readClipboardFormat(CF_DIB);
    }
  } finally {
    CloseClipboard();
  }
  if (pngBytes != null && pngBytes.isNotEmpty) return pngBytes;
  if (dibBytes == null || dibBytes.length < 40) return null;
  return Isolate.run(() {
    final header = ByteData.sublistView(dibBytes!, 0, 40);
    final biSize = header.getUint32(0, Endian.little);
    final biBitCount = header.getUint16(14, Endian.little);
    final biClrUsed = header.getUint32(32, Endian.little);
    final biCompression = header.getUint32(16, Endian.little);
    final paletteCount = biClrUsed > 0
        ? biClrUsed
        : (biBitCount <= 8 ? (1 << biBitCount) : 0);
    final maskBytes = biCompression == 3 && biSize == 40 ? 12 : 0;
    final pixelOffset = 14 + biSize + maskBytes + paletteCount * 4;
    final fileSize = 14 + dibBytes.length;
    final bmp = Uint8List(fileSize);
    final bmpHeader = ByteData.sublistView(bmp, 0, 14);
    bmpHeader.setUint8(0, 0x42); // 'B'
    bmpHeader.setUint8(1, 0x4D); // 'M'
    bmpHeader.setUint32(2, fileSize, Endian.little);
    bmpHeader.setUint32(10, pixelOffset, Endian.little);
    bmp.setAll(14, dibBytes);
    final decoded = img.decodeBmp(bmp);
    if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
      return null;
    }
    return Uint8List.fromList(img.encodePng(decoded));
  });
}

/// Reads copied local file paths (`CF_HDROP`, e.g. from Windows File Explorer
/// `Ctrl+C` on video or image files) from the Windows system clipboard.
Future<List<String>> readFilePathsFromWindowsClipboard() async {
  if (!Platform.isWindows) return const [];
  var opened = false;
  for (var attempt = 0; attempt < 4; attempt++) {
    if (OpenClipboard(NULL) != 0) {
      opened = true;
      break;
    }
    await Future<void>.delayed(Duration(milliseconds: 20 * (attempt + 1)));
  }
  if (!opened) return const [];
  final paths = <String>[];
  try {
    if (IsClipboardFormatAvailable(CF_HDROP) == 0) return const [];
    final hDrop = GetClipboardData(CF_HDROP);
    if (hDrop == 0) return const [];
    final count = DragQueryFile(hDrop, 0xFFFFFFFF, nullptr, 0);
    if (count <= 0 || count > 64) return const [];
    for (var i = 0; i < count; i++) {
      final needed = DragQueryFile(hDrop, i, nullptr, 0);
      if (needed <= 0 || needed > 4096) continue;
      final buf = wsalloc(needed + 1);
      try {
        final written = DragQueryFile(hDrop, i, buf, needed + 1);
        if (written > 0) {
          final path = buf.toDartString(length: written).trim();
          if (path.isNotEmpty) paths.add(path);
        }
      } finally {
        calloc.free(buf);
      }
    }
  } finally {
    CloseClipboard();
  }
  return paths;
}
