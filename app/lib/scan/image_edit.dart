import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:math' as math;

import 'package:flutter/material.dart';

class ImageEditState {
  const ImageEditState({
    this.turns = 0,
    this.tilt = 0,
    this.enhance = false,
    this.crop = const Rect.fromLTWH(0, 0, 1, 1),
    this.strokes = const [],
    this.regions = const [],
  });
  final int turns;
  final double tilt;
  final bool enhance;
  final Rect crop;
  final List<List<Offset>> strokes;
  final List<Rect> regions;
  bool get hasRedactions => strokes.isNotEmpty || regions.isNotEmpty;
  ImageEditState copyWith({
    int? turns,
    double? tilt,
    bool? enhance,
    Rect? crop,
    List<List<Offset>>? strokes,
    List<Rect>? regions,
  }) => ImageEditState(
    turns: turns ?? this.turns,
    tilt: tilt ?? this.tilt,
    enhance: enhance ?? this.enhance,
    crop: crop ?? this.crop,
    strokes: strokes ?? this.strokes,
    regions: regions ?? this.regions,
  );

  ImageEditState rotate() => copyWith(
    turns: (turns + 1) % 4,
    crop: Rect.fromLTRB(1 - crop.bottom, crop.left, 1 - crop.top, crop.right),
    regions: [
      for (final r in regions)
        Rect.fromLTRB(1 - r.bottom, r.left, 1 - r.top, r.right),
    ],
    strokes: [
      for (final stroke in strokes)
        [for (final p in stroke) Offset(1 - p.dy, p.dx)],
    ],
  );

  ImageEditState deskew(ui.Image image, double degrees) {
    if (hasRedactions) throw StateError("Rotate before redacting");
    final oldSize = orientedImageSize(image, turns, tilt);
    final newSize = orientedImageSize(image, turns, degrees);
    final oldAngle = tilt * math.pi / 180;
    final newAngle = degrees * math.pi / 180;
    Offset map(Offset p) {
      final x = p.dx * oldSize.width - oldSize.width / 2;
      final y = p.dy * oldSize.height - oldSize.height / 2;
      final bx = math.cos(oldAngle) * x + math.sin(oldAngle) * y;
      final by = -math.sin(oldAngle) * x + math.cos(oldAngle) * y;
      return Offset(
        (math.cos(newAngle) * bx -
                math.sin(newAngle) * by +
                newSize.width / 2) /
            newSize.width,
        (math.sin(newAngle) * bx +
                math.cos(newAngle) * by +
                newSize.height / 2) /
            newSize.height,
      );
    }

    final points = [
      map(crop.topLeft),
      map(crop.topRight),
      map(crop.bottomLeft),
      map(crop.bottomRight),
    ];
    final left = points.map((p) => p.dx).reduce(math.min).clamp(0.0, 1.0);
    final top = points.map((p) => p.dy).reduce(math.min).clamp(0.0, 1.0);
    final right = points.map((p) => p.dx).reduce(math.max).clamp(0.0, 1.0);
    final bottom = points.map((p) => p.dy).reduce(math.max).clamp(0.0, 1.0);
    return copyWith(
      tilt: degrees,
      crop: Rect.fromLTRB(left, top, right, bottom),
    );
  }
}

Size orientedImageSize(ui.Image image, int turns, [double tilt = 0]) {
  final base = turns.isOdd
      ? Size(image.height.toDouble(), image.width.toDouble())
      : Size(image.width.toDouble(), image.height.toDouble());
  final angle = tilt * math.pi / 180;
  return Size(
    base.width * math.cos(angle).abs() + base.height * math.sin(angle).abs(),
    base.width * math.sin(angle).abs() + base.height * math.cos(angle).abs(),
  );
}

void paintEditedImage(
  Canvas canvas,
  ui.Image image,
  ImageEditState state,
  Size size,
) {
  canvas.save();
  canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
  final bounds = orientedImageSize(image, state.turns, state.tilt);
  final base = orientedImageSize(image, state.turns);
  canvas.scale(size.width / bounds.width, size.height / bounds.height);
  canvas.translate(bounds.width / 2, bounds.height / 2);
  canvas.rotate(state.tilt * math.pi / 180);
  canvas.translate(-base.width / 2, -base.height / 2);
  switch (state.turns % 4) {
    case 1:
      canvas.translate(image.height.toDouble(), 0);
      canvas.rotate(1.5707963267948966);
    case 2:
      canvas.translate(image.width.toDouble(), image.height.toDouble());
      canvas.rotate(3.141592653589793);
    case 3:
      canvas.translate(0, image.width.toDouble());
      canvas.rotate(-1.5707963267948966);
  }
  final paintImage = Paint()..filterQuality = FilterQuality.high;
  if (state.enhance) {
    paintImage.colorFilter = const ColorFilter.matrix([
      1.2,
      0,
      0,
      0,
      -25,
      0,
      1.2,
      0,
      0,
      -25,
      0,
      0,
      1.2,
      0,
      -25,
      0,
      0,
      0,
      1,
      0,
    ]);
  }
  canvas.drawImage(image, Offset.zero, paintImage);
  canvas.restore();
  for (final r in state.regions) {
    canvas.drawRect(
      Rect.fromLTRB(
        r.left * size.width,
        r.top * size.height,
        r.right * size.width,
        r.bottom * size.height,
      ),
      Paint()..color = Colors.black,
    );
  }
  final paint = Paint()
    ..color = Colors.black
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..strokeWidth = size.shortestSide * .045
    ..style = PaintingStyle.stroke;
  for (final stroke in state.strokes) {
    if (stroke.isEmpty) continue;
    final path = Path()
      ..moveTo(stroke.first.dx * size.width, stroke.first.dy * size.height);
    if (stroke.length == 1) {
      path.lineTo(
        stroke.first.dx * size.width + .01,
        stroke.first.dy * size.height,
      );
    }
    for (final p in stroke.skip(1)) {
      path.lineTo(p.dx * size.width, p.dy * size.height);
    }
    canvas.drawPath(path, paint);
  }
}

/// Produces a new flattened PNG: redaction is burned into pixels, no source is embedded.
Future<Uint8List> renderEditedImage(
  ui.Image image,
  ImageEditState state,
) async {
  final size = orientedImageSize(image, state.turns, state.tilt);
  final rect = Rect.fromLTRB(
    state.crop.left * size.width,
    state.crop.top * size.height,
    state.crop.right * size.width,
    state.crop.bottom * size.height,
  );
  if (rect.width < 1 || rect.height < 1) {
    throw StateError("Crop area is too small");
  }
  final ratio = math.min(1.0, 2560 / math.max(rect.width, rect.height));
  final width = (rect.width * ratio).round().clamp(1, 2560),
      height = (rect.height * ratio).round().clamp(1, 2560);
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.scale(width / rect.width, height / rect.height);
  canvas.translate(-rect.left, -rect.top);
  paintEditedImage(canvas, image, state, size);
  final picture = recorder.endRecording();
  final result = await picture.toImage(width, height);
  try {
    final bytes = await result.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null || bytes.lengthInBytes > 8 * 1024 * 1024) {
      throw StateError("Image is too large. Crop it and retry.");
    }
    return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
  } finally {
    result.dispose();
    picture.dispose();
  }
}
