import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;

import 'ocr_layout_formatter.dart';
import 'windows_ocr.dart';

// Keep the isolate closure out of widget state (which is not transferable).
Future<String> encodeScanImage(Uint8List bytes) => Isolate.run(
  () =>
      'data:${bytes.length > 1 && bytes[0] == 0xff && bytes[1] == 0xd8 ? 'image/jpeg' : 'image/png'};base64,${base64Encode(bytes)}',
);

class ScanImage {
  const ScanImage(
    this.path,
    this.width,
    this.height, {
    this.previewBytes,
    this.originalPath,
  });
  final String path;
  final int width, height;
  final Uint8List? previewBytes;
  final String? originalPath;
  Future<Uint8List> originalBytes() => File(originalPath ?? path).readAsBytes();
  Future<Uint8List> bytes() async =>
      previewBytes ?? await File(path).readAsBytes();
}

const _cjkGlyph = r'[、-〿㐀-䶿一-鿿豈-﫿！-｠￠-￦]';
const _fullWidthPunctuation = r'[、-〿！-｠￠-￦]';

/// Windows OCR reports every CJK glyph as its own word, so its text arrives as
/// "录 音 助 手"; ML Kit also joins same-row fragments with spaces. Collapse
/// spaces inside CJK runs and around full-width punctuation, while keeping the
/// conventional space between Chinese and Latin text.
String normalizeOcrText(String text) {
  var value = text.replaceAllMapped(
    RegExp('($_cjkGlyph)[ \\t\\u3000]+(?=$_cjkGlyph)'),
    (m) => m.group(1)!,
  );
  value = value.replaceAllMapped(
    RegExp('[ \\t]+($_fullWidthPunctuation)'),
    (m) => m.group(1)!,
  );
  return value.replaceAllMapped(
    RegExp('($_fullWidthPunctuation)[ \\t]+'),
    (m) => m.group(1)!,
  );
}

/// Normalized bounding box (`0.0..1.0` relative to full image/page width and
/// height) for a single recognized word/token inside an [OcrLineBox].
class OcrWordBox {
  const OcrWordBox({
    required this.text,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  final String text;
  final double left;
  final double top;
  final double right;
  final double bottom;

  Map<String, dynamic> toJson() => {
    'x': text,
    'l': double.parse(left.clamp(0.0, 1.0).toStringAsFixed(5)),
    't': double.parse(top.clamp(0.0, 1.0).toStringAsFixed(5)),
    'r': double.parse(right.clamp(0.0, 1.0).toStringAsFixed(5)),
    'b': double.parse(bottom.clamp(0.0, 1.0).toStringAsFixed(5)),
  };

  static OcrWordBox? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final text = '${raw['x'] ?? raw['text'] ?? ''}'.trim();
    if (text.isEmpty) return null;
    double? numOf(Object? v) => v is num ? v.toDouble() : double.tryParse('$v');
    final l = numOf(raw['l']);
    final t = numOf(raw['t']);
    final r = numOf(raw['r']);
    final b = numOf(raw['b']);
    if (l == null || t == null || r == null || b == null) return null;
    if (r <= l || b <= t) return null;
    return OcrWordBox(
      text: text,
      left: l.clamp(0.0, 1.0),
      top: t.clamp(0.0, 1.0),
      right: r.clamp(0.0, 1.0),
      bottom: b.clamp(0.0, 1.0),
    );
  }
}

/// Normalized bounding box (`0.0..1.0` relative to full image/page width and
/// height) for a single recognized OCR text line, with optional word-level
/// geometry for accurate scanned-PDF text selection and search highlighting.
class OcrLineBox {
  const OcrLineBox({
    required this.text,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    this.words = const [],
  });

  final String text;
  final double left;
  final double top;
  final double right;
  final double bottom;
  final List<OcrWordBox> words;

  /// Returns exact word boxes when available, or synthesizes width-weighted
  /// token boxes so legacy cached lines still support fine-grained selection.
  List<OcrWordBox> effectiveWords() {
    if (words.isNotEmpty) return words;
    final clean = text.trim();
    if (clean.isEmpty) return const [];
    final tokens = <String>[];
    final buf = StringBuffer();
    bool isCjk(int cu) =>
        (cu >= 0x3000 && cu <= 0x303F) ||
        (cu >= 0x3400 && cu <= 0x4DBF) ||
        (cu >= 0x4E00 && cu <= 0x9FFF) ||
        (cu >= 0xF900 && cu <= 0xFAFF) ||
        (cu >= 0xFF00 && cu <= 0xFFEF);
    void flush() {
      if (buf.isNotEmpty) {
        tokens.add(buf.toString());
        buf.clear();
      }
    }

    for (var i = 0; i < clean.length; i++) {
      final cu = clean.codeUnitAt(i);
      final ch = clean[i];
      if (ch == ' ' || ch == '\t') {
        flush();
      } else if (isCjk(cu)) {
        flush();
        tokens.add(ch);
      } else {
        buf.write(ch);
      }
    }
    flush();
    if (tokens.isEmpty) return const [];

    double tokenWeight(String t) {
      var w = 0.0;
      for (var i = 0; i < t.length; i++) {
        w += isCjk(t.codeUnitAt(i)) ? 1.0 : 0.56;
      }
      return w <= 0 ? 0.5 : w;
    }

    final weights = [for (final t in tokens) tokenWeight(t)];
    final total = weights.fold<double>(0.0, (a, b) => a + b);
    if (total <= 0) return const [];
    final spanW = right - left;
    final out = <OcrWordBox>[];
    var acc = 0.0;
    for (var i = 0; i < tokens.length; i++) {
      final wl = left + spanW * (acc / total);
      acc += weights[i];
      final wr = left + spanW * (acc / total);
      if (wr > wl) {
        out.add(
          OcrWordBox(
            text: tokens[i],
            left: wl.clamp(0.0, 1.0),
            top: top,
            right: wr.clamp(0.0, 1.0),
            bottom: bottom,
          ),
        );
      }
    }
    return out;
  }

  Map<String, dynamic> toJson() => {
    'text': text,
    'l': double.parse(left.clamp(0.0, 1.0).toStringAsFixed(5)),
    't': double.parse(top.clamp(0.0, 1.0).toStringAsFixed(5)),
    'r': double.parse(right.clamp(0.0, 1.0).toStringAsFixed(5)),
    'b': double.parse(bottom.clamp(0.0, 1.0).toStringAsFixed(5)),
    if (words.isNotEmpty) 'w': [for (final w in words) w.toJson()],
  };

  static OcrLineBox? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final text = normalizeOcrText('${raw['text'] ?? ''}').trim();
    if (text.isEmpty) return null;
    double? numOf(Object? v) => v is num ? v.toDouble() : double.tryParse('$v');
    final l = numOf(raw['l']);
    final t = numOf(raw['t']);
    final r = numOf(raw['r']);
    final b = numOf(raw['b']);
    if (l == null || t == null || r == null || b == null) return null;
    if (r <= l || b <= t) return null;
    final rawWords = raw['w'];
    final words = <OcrWordBox>[
      if (rawWords is List)
        for (final item in rawWords) ?OcrWordBox.fromJson(item),
    ];
    return OcrLineBox(
      text: text,
      left: l.clamp(0.0, 1.0),
      top: t.clamp(0.0, 1.0),
      right: r.clamp(0.0, 1.0),
      bottom: b.clamp(0.0, 1.0),
      words: words,
    );
  }
}

class OcrText {
  const OcrText(
    this.text,
    this.engine, {
    this.notice = '',
    this.lines = const [],
    this.formattedText = '',
  });
  final String text, engine, notice;
  final List<OcrLineBox> lines;
  final String formattedText;

  /// Returns layout-preserved Markdown reconstructed from [lines], falling back
  /// gracefully to plain [text] when geometry boxes are unavailable.
  String get bestFormattedText {
    if (formattedText.trim().isNotEmpty) return formattedText;
    if (lines.isNotEmpty) {
      final reconstructed = formatOcrLinesToMarkdown(lines);
      if (reconstructed.trim().isNotEmpty) return reconstructed;
    }
    return text;
  }
}

/// Conservative capability map: unknown providers/models use OCR, never pretend to see images.
bool scanSupportsVision(String baseUrl, String model) {
  final cleanModel = model.trim();
  if (const {
    'gemini-helium',
    'gemini-4-neon',
    'gemini-4-carbon',
    'gemini_helium',
    'gemini_neon',
    'gemini_carbon',
  }.contains(cleanModel)) {
    return true;
  }
  final uri = Uri.tryParse(baseUrl);
  if (uri?.scheme == 'https' &&
      uri?.host == 'generativelanguage.googleapis.com' &&
      cleanModel.toLowerCase().contains('gemini')) {
    return true;
  }
  return uri?.scheme == 'https' &&
      uri?.host == 'api.deepseek.com' &&
      {'deepseek-flash', 'deepseek-v4-flash-vision-exp'}.contains(cleanModel);
}

class ScanAiDraft {
  const ScanAiDraft({
    this.image,
    this.imageDataUrl,
    this.noteTitle = '',
    this.text = '',
    required this.description,
  });
  final Uint8List? image;
  final String text, description;
  final String? imageDataUrl;
  final String noteTitle;
}

class ScanService {
  static const channel = MethodChannel('app.recording/scan');
  Future<ScanImage> saveEdited(Uint8List bytes) async {
    if (bytes.length < 8 || bytes.length > 8 * 1024 * 1024) {
      throw StateError("Edited image is too large. Crop it and retry.");
    }
    if (Platform.isAndroid) {
      final value = await channel.invokeMapMethod<String, dynamic>(
        'saveEdited',
        {'bytes': bytes},
      );
      if (value == null) throw StateError("Edited image was not saved");
      return ScanImage(
        value['path'] as String,
        value['width'] as int,
        value['height'] as int,
        previewBytes: bytes,
      );
    }
    if (!Platform.isWindows) {
      throw StateError("Local scanning is unavailable on this platform");
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (descriptor.width > 2560 || descriptor.height > 2560) {
        throw StateError("Image dimensions are too large");
      }
      final root = Directory(
        p.join((await getTemporaryDirectory()).path, 'recording-scans'),
      );
      await root.create(recursive: true);
      final file = File(
        p.join(root.path, 'scan-${DateTime.now().microsecondsSinceEpoch}.png'),
      );
      await file.writeAsBytes(bytes, flush: true);
      return ScanImage(
        file.path,
        descriptor.width,
        descriptor.height,
        previewBytes: bytes,
      );
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
  }

  Future<ScanImage?> pick({required bool camera}) async {
    if (Platform.isAndroid) {
      final value = await channel.invokeMapMethod<String, dynamic>('pick', {
        'source': camera ? 'camera' : 'gallery',
      });
      if (value == null) return null;
      final preview = await File(value['path'] as String).readAsBytes();
      return ScanImage(
        value['path'] as String,
        value['width'] as int,
        value['height'] as int,
        previewBytes: preview,
        originalPath: value['originalPath'] as String?,
      );
    }
    if (!Platform.isWindows) {
      throw StateError("Local scanning is unavailable on this platform");
    }
    final root = Directory(
      p.join((await getTemporaryDirectory()).path, 'recording-scans'),
    );
    await root.create(recursive: true);
    await for (final entry in root.list(followLinks: false)) {
      if (entry is File &&
          p.basename(entry.path).startsWith('scan-') &&
          p.extension(entry.path) == '.png') {
        try {
          if (DateTime.now().difference((await entry.stat()).modified) >
              const Duration(hours: 24)) {
            await entry.delete();
          }
        } catch (_) {
          /* Retry owned, expired cache later. */
        }
      }
    }
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png', 'webp', 'bmp'],
      withData: false,
    );
    if (picked == null) return null;
    final source = picked.files.single;
    if (source.size > 50 * 1024 * 1024 || source.path == null) {
      throw StateError("Choose a valid image under 50 MB");
    }
    final data = await File(source.path!).readAsBytes();
    final descriptor = await ui.ImmutableBuffer.fromUint8List(data);
    final info = await ui.ImageDescriptor.encoded(descriptor);
    ui.Codec? codec;
    try {
      final ratio =
          (2560 / (info.width > info.height ? info.width : info.height)).clamp(
            0.0,
            1.0,
          );
      codec = await info.instantiateCodec(
        targetWidth: (info.width * ratio).round().clamp(1, 2560),
      );
      final frame = await codec.getNextFrame();
      try {
        final bytes = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        if (bytes == null || bytes.lengthInBytes > 8 * 1024 * 1024) {
          throw StateError("Image is too large. Crop it and retry.");
        }
        final file = File(
          p.join(
            root.path,
            'scan-${DateTime.now().microsecondsSinceEpoch}.png',
          ),
        );
        final preview = bytes.buffer.asUint8List(
          bytes.offsetInBytes,
          bytes.lengthInBytes,
        );
        await file.writeAsBytes(preview, flush: true);
        return ScanImage(
          file.path,
          frame.image.width,
          frame.image.height,
          previewBytes: preview,
          originalPath: source.path,
        );
      } finally {
        frame.image.dispose();
      }
    } finally {
      codec?.dispose();
      info.dispose();
      descriptor.dispose();
    }
  }

  Future<OcrText> recognize(ScanImage image, {bool latin = false}) async {
    // OCR reads a file; AI reads bytes. Refuse stale/mismatched files rather
    // than ever recognizing an unconfirmed original.
    final expected = image.previewBytes == null
        ? null
        : sha256.convert(image.previewBytes!).toString();
    if (expected != null) {
      final actual = (await sha256.bind(File(image.path).openRead()).first)
          .toString();
      if (actual != expected) {
        throw StateError(
          "Edited image checksum failed. Confirm the image again.",
        );
      }
    }
    if (Platform.isAndroid) {
      final value = await channel.invokeMapMethod<String, dynamic>(
        'recognize',
        {
          'path': image.path,
          'script': latin ? 'latin' : 'chinese',
          'sha256': expected,
        },
      );
      final rawLines = value?['lines'];
      final lines = <OcrLineBox>[
        if (rawLines is List)
          for (final item in rawLines) ?OcrLineBox.fromJson(item),
      ];
      final rawText = normalizeOcrText(value?['text'] as String? ?? '');
      final formatted = lines.isNotEmpty
          ? formatOcrLinesToMarkdown(lines)
          : rawText;
      return OcrText(
        rawText,
        value?['engine'] as String? ?? "Local OCR",
        lines: lines,
        formattedText: formatted,
      );
    }
    final result = await recognizeWindows(image.path);
    final rawText = normalizeOcrText(result.text);
    final formatted = result.lines.isNotEmpty
        ? formatOcrLinesToMarkdown(result.lines)
        : rawText;
    return OcrText(
      rawText,
      result.engine,
      notice: result.notice,
      lines: result.lines,
      formattedText: formatted,
    );
  }

  Future<void> release(ScanImage image) async {
    if (Platform.isAndroid) {
      await channel.invokeMethod<void>('release', {'path': image.path});
      if (image.originalPath != null) {
        await channel.invokeMethod<void>('release', {
          'path': image.originalPath,
        });
      }
    } else {
      final root = Directory(
        p.join((await getTemporaryDirectory()).path, 'recording-scans'),
      ).absolute.path;
      final file = File(image.path).absolute;
      if (p.equals(file.parent.path, root) &&
          file.uri.pathSegments.last.startsWith('scan-') &&
          await file.exists()) {
        for (var attempt = 0; attempt < 5; attempt++) {
          try {
            if (await file.exists()) await file.delete();
            return;
          } on FileSystemException {
            if (attempt == 4) rethrow;
            await Future<void>.delayed(
              Duration(milliseconds: 80 * (attempt + 1)),
            );
          }
        }
      }
    }
  }
}
