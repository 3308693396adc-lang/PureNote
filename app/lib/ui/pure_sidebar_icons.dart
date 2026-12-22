import 'package:flutter/material.dart';

/// Refined Lucide / SF-Symbols-inspired thin-stroke vector icons for the
/// PureNote desktop sidebar (uniform 1.65px rounded geometry + subtle duotone
/// tint when selected).
enum PureSidebarIconKind {
  books,
  recent,
  quickNotes,
  starred,
  bookFolder,
  trash,
  settings,
  focus,
}

class PureSidebarIcon extends StatelessWidget {
  const PureSidebarIcon(
    this.kind, {
    super.key,
    this.size = 18.0,
    required this.color,
    this.selected = false,
    this.tintColor,
  });

  final PureSidebarIconKind kind;
  final double size;
  final Color color;
  final bool selected;
  final Color? tintColor;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _PureSidebarIconPainter(
          kind: kind,
          color: color,
          selected: selected,
          tintColor: tintColor ?? color,
        ),
      ),
    );
  }
}

class _PureSidebarIconPainter extends CustomPainter {
  const _PureSidebarIconPainter({
    required this.kind,
    required this.color,
    required this.selected,
    required this.tintColor,
  });

  final PureSidebarIconKind kind;
  final Color color;
  final bool selected;
  final Color tintColor;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 24.0;
    canvas.save();
    canvas.scale(scale, size.height / 24.0);

    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = selected ? 1.85 : 1.65
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    final fill = Paint()
      ..color = tintColor.withValues(alpha: selected ? 0.16 : 0.08)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    switch (kind) {
      case PureSidebarIconKind.books:
        _paintBooks(canvas, stroke, fill);
      case PureSidebarIconKind.recent:
        _paintRecent(canvas, stroke, fill);
      case PureSidebarIconKind.quickNotes:
        _paintQuickNotes(canvas, stroke, fill);
      case PureSidebarIconKind.starred:
        _paintStarred(canvas, stroke, fill);
      case PureSidebarIconKind.bookFolder:
        _paintBookFolder(canvas, stroke, fill);
      case PureSidebarIconKind.trash:
        _paintTrash(canvas, stroke, fill);
      case PureSidebarIconKind.settings:
        _paintSettings(canvas, stroke, fill);
      case PureSidebarIconKind.focus:
        _paintFocus(canvas, stroke, fill);
    }

    canvas.restore();
  }

  /// Airy open book with graceful curved spine (Lucide `book-open`).
  void _paintBooks(Canvas canvas, Paint stroke, Paint fill) {
    final leftPage = Path()
      ..moveTo(12, 7.2)
      ..cubicTo(12, 5.2, 10.2, 4.0, 8.0, 4.0)
      ..lineTo(4.2, 4.0)
      ..cubicTo(3.4, 4.0, 2.8, 4.6, 2.8, 5.4)
      ..lineTo(2.8, 17.6)
      ..cubicTo(2.8, 18.4, 3.4, 19.0, 4.2, 19.0)
      ..lineTo(8.5, 19.0)
      ..cubicTo(10.5, 19.0, 12.0, 19.9, 12.0, 21.0)
      ..close();

    final rightPage = Path()
      ..moveTo(12, 7.2)
      ..cubicTo(12, 5.2, 13.8, 4.0, 16.0, 4.0)
      ..lineTo(19.8, 4.0)
      ..cubicTo(20.6, 4.0, 21.2, 4.6, 21.2, 5.4)
      ..lineTo(21.2, 17.6)
      ..cubicTo(21.2, 18.4, 20.6, 19.0, 19.8, 19.0)
      ..lineTo(15.5, 19.0)
      ..cubicTo(13.5, 19.0, 12.0, 19.9, 12.0, 21.0)
      ..close();

    if (selected) {
      canvas.drawPath(leftPage, fill);
      canvas.drawPath(rightPage, fill);
    }
    canvas.drawPath(leftPage, stroke);
    canvas.drawPath(rightPage, stroke);
  }

  /// Minimal crisp circular clock without chunky reverse arrow (Lucide `clock-3`).
  void _paintRecent(Canvas canvas, Paint stroke, Paint fill) {
    const center = Offset(12, 12);
    if (selected) {
      canvas.drawCircle(center, 8.8, fill);
    }
    canvas.drawCircle(center, 8.8, stroke);
    final hands = Path()
      ..moveTo(12, 7.4)
      ..lineTo(12, 12.2)
      ..lineTo(15.6, 14.1);
    canvas.drawPath(hands, stroke);
  }

  /// Sleek rounded note sheet with angled pen nib (Lucide `square-pen`).
  void _paintQuickNotes(Canvas canvas, Paint stroke, Paint fill) {
    final sheetFill = RRect.fromRectAndRadius(
      const Rect.fromLTWH(3.6, 4.4, 15.6, 15.8),
      const Radius.circular(3.6),
    );
    if (selected) {
      canvas.drawRRect(sheetFill, fill);
    }
    final frame = Path()
      ..moveTo(12.2, 4.4)
      ..lineTo(6.8, 4.4)
      ..cubicTo(4.9, 4.4, 3.6, 5.7, 3.6, 7.6)
      ..lineTo(3.6, 17.2)
      ..cubicTo(3.6, 19.1, 4.9, 20.4, 6.8, 20.4)
      ..lineTo(16.4, 20.4)
      ..cubicTo(18.3, 20.4, 19.6, 19.1, 19.6, 17.2)
      ..lineTo(19.6, 11.8);
    canvas.drawPath(frame, stroke);

    final pen = Path()
      ..moveTo(18.1, 3.7)
      ..cubicTo(18.9, 2.9, 20.2, 2.9, 21.0, 3.7)
      ..cubicTo(21.8, 4.5, 21.8, 5.8, 21.0, 6.6)
      ..lineTo(13.1, 14.5)
      ..lineTo(9.8, 15.3)
      ..lineTo(10.6, 12.0)
      ..close();
    canvas.drawPath(pen, stroke);
  }

  /// Soft-cornered rounded star (Apple SF / Lucide balanced proportion).
  void _paintStarred(Canvas canvas, Paint stroke, Paint fill) {
    final star = Path()
      ..moveTo(12.0, 3.3)
      ..lineTo(14.65, 8.65)
      ..lineTo(20.55, 9.5)
      ..lineTo(16.28, 13.66)
      ..lineTo(17.29, 19.54)
      ..lineTo(12.0, 16.76)
      ..lineTo(6.71, 19.54)
      ..lineTo(7.72, 13.66)
      ..lineTo(3.45, 9.5)
      ..lineTo(9.35, 8.65)
      ..close();
    if (selected) {
      canvas.drawPath(star, fill);
    }
    canvas.drawPath(star, stroke);
  }

  /// Slim modern rounded notebook with delicate spine & subtle tinted cover.
  void _paintBookFolder(Canvas canvas, Paint stroke, Paint fill) {
    final cover = RRect.fromRectAndRadius(
      const Rect.fromLTWH(4.6, 3.2, 14.8, 17.6),
      const Radius.circular(3.4),
    );
    canvas.drawRRect(cover, fill);
    canvas.drawRRect(cover, stroke);
    // Delicate inner spine hairline
    canvas.drawLine(const Offset(8.4, 3.6), const Offset(8.4, 20.4), stroke);
    // Clean minimal title rule
    canvas.drawLine(const Offset(11.4, 8.6), const Offset(16.2, 8.6), stroke);
  }

  /// Light, tapered Lucide `trash-2`.
  void _paintTrash(Canvas canvas, Paint stroke, Paint fill) {
    final body = Path()
      ..moveTo(6.2, 7.2)
      ..lineTo(7.1, 18.6)
      ..cubicTo(7.2, 19.8, 8.2, 20.6, 9.4, 20.6)
      ..lineTo(14.6, 20.6)
      ..cubicTo(15.8, 20.6, 16.8, 19.8, 16.9, 18.6)
      ..lineTo(17.8, 7.2);
    if (selected) {
      canvas.drawPath(body, fill);
    }
    canvas.drawPath(body, stroke);
    // Top rim
    canvas.drawLine(const Offset(4.2, 7.2), const Offset(19.8, 7.2), stroke);
    // Slim top handle
    final handle = Path()
      ..moveTo(9.2, 7.2)
      ..lineTo(9.2, 5.2)
      ..cubicTo(9.2, 4.3, 9.9, 3.6, 10.8, 3.6)
      ..lineTo(13.2, 3.6)
      ..cubicTo(14.1, 3.6, 14.8, 4.3, 14.8, 5.2)
      ..lineTo(14.8, 7.2);
    canvas.drawPath(handle, stroke);
    // Two slender inner slats
    canvas.drawLine(const Offset(10.3, 11.2), const Offset(10.5, 16.4), stroke);
    canvas.drawLine(const Offset(13.7, 11.2), const Offset(13.5, 16.4), stroke);
  }

  /// Ultra-clean modern horizontal sliders (Lucide `sliders-horizontal`).
  void _paintSettings(Canvas canvas, Paint stroke, Paint fill) {
    // Top track + left-center knob
    canvas.drawLine(const Offset(4.0, 6.8), const Offset(8.0, 6.8), stroke);
    canvas.drawLine(const Offset(12.2, 6.8), const Offset(20.0, 6.8), stroke);
    if (selected) canvas.drawCircle(const Offset(10.1, 6.8), 2.1, fill);
    canvas.drawCircle(const Offset(10.1, 6.8), 2.1, stroke);

    // Middle track + right-center knob
    canvas.drawLine(const Offset(4.0, 12.0), const Offset(13.6, 12.0), stroke);
    canvas.drawLine(const Offset(17.8, 12.0), const Offset(20.0, 12.0), stroke);
    if (selected) canvas.drawCircle(const Offset(15.7, 12.0), 2.1, fill);
    canvas.drawCircle(const Offset(15.7, 12.0), 2.1, stroke);

    // Bottom track + left-ish knob
    canvas.drawLine(const Offset(4.0, 17.2), const Offset(6.8, 17.2), stroke);
    canvas.drawLine(const Offset(11.0, 17.2), const Offset(20.0, 17.2), stroke);
    if (selected) canvas.drawCircle(const Offset(8.9, 17.2), 2.1, fill);
    canvas.drawCircle(const Offset(8.9, 17.2), 2.1, stroke);
  }

  /// Minimal concentric focus ring with quiet center dot.
  void _paintFocus(Canvas canvas, Paint stroke, Paint fill) {
    const center = Offset(12, 12);
    if (selected) {
      canvas.drawCircle(center, 8.6, fill);
    }
    canvas.drawCircle(center, 8.6, stroke);
    final dot = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    canvas.drawCircle(center, selected ? 2.5 : 2.1, dot);
  }

  @override
  bool shouldRepaint(covariant _PureSidebarIconPainter old) =>
      old.kind != kind ||
      old.color != color ||
      old.selected != selected ||
      old.tintColor != tintColor;
}
