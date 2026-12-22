import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../ai/local_llm/llm_model_registry.dart';
import '../theme/app_theme.dart';

/// Official 24x24 SVG path data for Gemini, DeepSeek, and Qwen brand marks.
abstract final class OfficialAiBrandPaths {
  /// Google Gemini official 4-point sparkle (viewBox 0 0 24 24).
  static const String gemini =
      'M20.616 10.835a14.147 14.147 0 01-4.45-3.001 14.111 14.111 0 01-3.678-6.452.503.503 0 00-.975 0 14.134 14.134 0 01-3.679 6.452 14.155 14.155 0 01-4.45 3.001c-.65.28-1.318.505-2.002.678a.502.502 0 000 .975c.684.172 1.35.397 2.002.677a14.147 14.147 0 014.45 3.001 14.112 14.112 0 013.679 6.453.502.502 0 00.975 0c.172-.685.397-1.351.677-2.003a14.145 14.145 0 013.001-4.45 14.113 14.113 0 016.453-3.678.503.503 0 000-.975 13.245 13.245 0 01-2.003-.678z';

  /// DeepSeek official whale emblem (viewBox 0 0 24 24).
  static const String deepseek =
      'M23.748 4.482c-.254-.124-.364.113-.512.234-.051.039-.094.09-.137.136-.372.397-.806.657-1.373.626-.829-.046-1.537.214-2.163.848-.133-.782-.575-1.248-1.247-1.548-.352-.156-.708-.311-.955-.65-.172-.241-.219-.51-.305-.774-.055-.16-.11-.323-.293-.35-.2-.031-.278.136-.356.276-.313.572-.434 1.202-.422 1.84.027 1.436.633 2.58 1.838 3.393.137.093.172.187.129.323-.082.28-.18.552-.266.833-.055.179-.137.217-.329.14a5.526 5.526 0 01-1.736-1.18c-.857-.828-1.631-1.742-2.597-2.458a11.365 11.365 0 00-.689-.471c-.985-.957.13-1.743.388-1.836.27-.098.093-.432-.779-.428-.872.004-1.67.295-2.687.684a3.055 3.055 0 01-.465.137 9.597 9.597 0 00-2.883-.102c-1.885.21-3.39 1.102-4.497 2.623C.082 8.606-.231 10.684.152 12.85c.403 2.284 1.569 4.175 3.36 5.653 1.858 1.533 3.997 2.284 6.438 2.14 1.482-.085 3.133-.284 4.994-1.86.47.234.962.327 1.78.397.63.059 1.236-.03 1.705-.128.735-.156.684-.837.419-.961-2.155-1.004-1.682-.595-2.113-.926 1.096-1.296 2.746-2.642 3.392-7.003.05-.347.007-.565 0-.845-.004-.17.035-.237.23-.256a4.173 4.173 0 001.545-.475c1.396-.763 1.96-2.015 2.093-3.517.02-.23-.004-.467-.247-.588zM11.581 18c-2.089-1.642-3.102-2.183-3.52-2.16-.392.024-.321.471-.235.763.09.288.207.486.371.739.114.167.192.416-.113.603-.673.416-1.842-.14-1.897-.167-1.361-.802-2.5-1.86-3.301-3.307-.774-1.393-1.224-2.887-1.298-4.482-.02-.386.093-.522.477-.592a4.696 4.696 0 011.529-.039c2.132.312 3.946 1.265 5.468 2.774.868.86 1.525 1.887 2.202 2.891.72 1.066 1.494 2.082 2.48 2.914.348.292.625.514.891.677-.802.09-2.14.11-3.054-.614zm1-6.44a.306.306 0 01.415-.287.302.302 0 01.2.288.306.306 0 01-.31.307.303.303 0 01-.304-.308zm3.11 1.596c-.2.081-.399.151-.59.16a1.245 1.245 0 01-.798-.254c-.274-.23-.47-.358-.552-.758a1.73 1.73 0 01.016-.588c.07-.327-.008-.537-.239-.727-.187-.156-.426-.199-.688-.199a.559.559 0 01-.254-.078c-.11-.054-.2-.19-.114-.358.028-.054.16-.186.192-.21.356-.202.767-.136 1.146.016.352.144.618.408 1.001.782.391.451.462.576.685.914.176.265.336.537.445.848.067.195-.019.354-.25.452z';

  /// Qwen official tri-fold geometric mark (viewBox 0 0 24 24).
  static const String qwen =
      'M19.713 2.825h-5.907c0-.251-.066-.503-.196-.728L12.819.728A1.46 1.46 0 0 0 11.559 0h-1.58c-.52 0-1 .275-1.26.728l-2.42 4.19a1.45 1.45 0 0 0 0 1.453l.791 1.37c.26.448.74.727 1.26.727h11.36c.52 0 1-.275 1.26-.728l.79-1.37a1.45 1.45 0 0 0 0-1.451l-.79-1.37a1.46 1.46 0 0 0-1.26-.728zM.195 9.905l2.951 5.115a1.46 1.46 0 0 0-.531.531l-.791 1.37a1.45 1.45 0 0 0 0 1.452l.79 1.37c.26.448.74.727 1.26.727h4.84c.52 0 1-.275 1.26-.728l.79-1.37a1.45 1.45 0 0 0 0-1.451L5.086 7.083a1.46 1.46 0 0 0-1.26-.728h-1.58c-.52 0-1 .276-1.26.728l-.79 1.37a1.45 1.45 0 0 0 0 1.452m15.888 13.367 2.951-5.115c.217.125.469.196.728.196h1.582c.52 0 1-.275 1.26-.728l.79-1.37a1.45 1.45 0 0 0 0-1.451l-2.42-4.191a1.46 1.46 0 0 0-1.259-.728h-1.582c-.52 0-1 .276-1.259.728l-5.678 9.838a1.45 1.45 0 0 0 0 1.452l.79 1.37c.26.448.74.727 1.26.727h1.582c.52 0 1-.275 1.26-.728z';

  static Path? _geminiPath;
  static Path? _deepseekPath;
  static Path? _qwenPath;

  static Path pathFor(AiBrand brand) {
    return switch (brand) {
      AiBrand.gemini => _geminiPath ??= parseSvgPathData(gemini),
      AiBrand.deepseek =>
        _deepseekPath ??= (parseSvgPathData(deepseek)..fillType = PathFillType.evenOdd),
      AiBrand.qwen => _qwenPath ??= parseSvgPathData(qwen),
    };
  }
}

/// Standards-compliant zero-dependency W3C SVG `d` path parser supporting
/// M/m, L/l, H/h, V/v, C/c, S/s, Q/q, T/t, A/a (compact flags), and Z/z.
Path parseSvgPathData(String d) {
  final path = Path();
  final len = d.length;
  var i = 0;

  void skipWsAndCommas() {
    while (i < len) {
      final c = d.codeUnitAt(i);
      if (c == 32 || c == 9 || c == 10 || c == 13 || c == 44) {
        i++;
      } else {
        break;
      }
    }
  }

  bool isCommandChar(int c) => (c >= 65 && c <= 90) || (c >= 97 && c <= 122);

  bool hasNumberNext() {
    skipWsAndCommas();
    if (i >= len) return false;
    final c = d.codeUnitAt(i);
    return (c >= 48 && c <= 57) || c == 43 || c == 45 || c == 46;
  }

  double readNumber() {
    skipWsAndCommas();
    final start = i;
    if (i < len && (d.codeUnitAt(i) == 43 || d.codeUnitAt(i) == 45)) {
      i++;
    }
    while (i < len && d.codeUnitAt(i) >= 48 && d.codeUnitAt(i) <= 57) {
      i++;
    }
    if (i < len && d.codeUnitAt(i) == 46) {
      i++;
      while (i < len && d.codeUnitAt(i) >= 48 && d.codeUnitAt(i) <= 57) {
        i++;
      }
    }
    if (i < len && (d.codeUnitAt(i) == 101 || d.codeUnitAt(i) == 69)) {
      var expPos = i + 1;
      if (expPos < len &&
          (d.codeUnitAt(expPos) == 43 || d.codeUnitAt(expPos) == 45)) {
        expPos++;
      }
      if (expPos < len &&
          d.codeUnitAt(expPos) >= 48 &&
          d.codeUnitAt(expPos) <= 57) {
        i = expPos + 1;
        while (i < len && d.codeUnitAt(i) >= 48 && d.codeUnitAt(i) <= 57) {
          i++;
        }
      }
    }
    return double.parse(d.substring(start, i));
  }

  bool readFlag() {
    skipWsAndCommas();
    final c = d.codeUnitAt(i++);
    return c == 49; // '1'
  }

  var cx = 0.0;
  var cy = 0.0;
  var sx = 0.0;
  var sy = 0.0;
  var lastCtrlX = 0.0;
  var lastCtrlY = 0.0;
  var prevCmd = '';
  var cmd = '';

  while (true) {
    skipWsAndCommas();
    if (i >= len) break;
    final code = d.codeUnitAt(i);
    if (isCommandChar(code)) {
      cmd = String.fromCharCode(code);
      i++;
    } else if (cmd.isEmpty) {
      break;
    }

    switch (cmd) {
      case 'M':
      case 'm':
        final rel = cmd == 'm';
        var first = true;
        while (hasNumberNext()) {
          final x = readNumber() + (rel ? cx : 0.0);
          final y = readNumber() + (rel ? cy : 0.0);
          if (first) {
            path.moveTo(x, y);
            sx = x;
            sy = y;
            first = false;
          } else {
            path.lineTo(x, y);
          }
          cx = x;
          cy = y;
        }
        prevCmd = cmd;
        cmd = rel ? 'l' : 'L';
      case 'L':
      case 'l':
        final rel = cmd == 'l';
        while (hasNumberNext()) {
          final x = readNumber() + (rel ? cx : 0.0);
          final y = readNumber() + (rel ? cy : 0.0);
          path.lineTo(x, y);
          cx = x;
          cy = y;
        }
        prevCmd = cmd;
      case 'H':
      case 'h':
        final rel = cmd == 'h';
        while (hasNumberNext()) {
          cx = readNumber() + (rel ? cx : 0.0);
          path.lineTo(cx, cy);
        }
        prevCmd = cmd;
      case 'V':
      case 'v':
        final rel = cmd == 'v';
        while (hasNumberNext()) {
          cy = readNumber() + (rel ? cy : 0.0);
          path.lineTo(cx, cy);
        }
        prevCmd = cmd;
      case 'C':
      case 'c':
        final rel = cmd == 'c';
        while (hasNumberNext()) {
          final x1 = readNumber() + (rel ? cx : 0.0);
          final y1 = readNumber() + (rel ? cy : 0.0);
          final x2 = readNumber() + (rel ? cx : 0.0);
          final y2 = readNumber() + (rel ? cy : 0.0);
          final x = readNumber() + (rel ? cx : 0.0);
          final y = readNumber() + (rel ? cy : 0.0);
          path.cubicTo(x1, y1, x2, y2, x, y);
          lastCtrlX = x2;
          lastCtrlY = y2;
          cx = x;
          cy = y;
          prevCmd = cmd;
        }
      case 'S':
      case 's':
        final rel = cmd == 's';
        while (hasNumberNext()) {
          final reflect =
              prevCmd == 'C' || prevCmd == 'c' || prevCmd == 'S' || prevCmd == 's';
          final x1 = reflect ? 2 * cx - lastCtrlX : cx;
          final y1 = reflect ? 2 * cy - lastCtrlY : cy;
          final x2 = readNumber() + (rel ? cx : 0.0);
          final y2 = readNumber() + (rel ? cy : 0.0);
          final x = readNumber() + (rel ? cx : 0.0);
          final y = readNumber() + (rel ? cy : 0.0);
          path.cubicTo(x1, y1, x2, y2, x, y);
          lastCtrlX = x2;
          lastCtrlY = y2;
          cx = x;
          cy = y;
          prevCmd = cmd;
        }
      case 'Q':
      case 'q':
        final rel = cmd == 'q';
        while (hasNumberNext()) {
          final x1 = readNumber() + (rel ? cx : 0.0);
          final y1 = readNumber() + (rel ? cy : 0.0);
          final x = readNumber() + (rel ? cx : 0.0);
          final y = readNumber() + (rel ? cy : 0.0);
          path.quadraticBezierTo(x1, y1, x, y);
          lastCtrlX = x1;
          lastCtrlY = y1;
          cx = x;
          cy = y;
          prevCmd = cmd;
        }
      case 'T':
      case 't':
        final rel = cmd == 't';
        while (hasNumberNext()) {
          final reflect =
              prevCmd == 'Q' || prevCmd == 'q' || prevCmd == 'T' || prevCmd == 't';
          final x1 = reflect ? 2 * cx - lastCtrlX : cx;
          final y1 = reflect ? 2 * cy - lastCtrlY : cy;
          final x = readNumber() + (rel ? cx : 0.0);
          final y = readNumber() + (rel ? cy : 0.0);
          path.quadraticBezierTo(x1, y1, x, y);
          lastCtrlX = x1;
          lastCtrlY = y1;
          cx = x;
          cy = y;
          prevCmd = cmd;
        }
      case 'A':
      case 'a':
        final rel = cmd == 'a';
        while (hasNumberNext()) {
          final rx = readNumber().abs();
          final ry = readNumber().abs();
          final rotation = readNumber();
          final largeArc = readFlag();
          final sweep = readFlag();
          final x = readNumber() + (rel ? cx : 0.0);
          final y = readNumber() + (rel ? cy : 0.0);
          if (rx == 0 || ry == 0) {
            path.lineTo(x, y);
          } else {
            path.arcToPoint(
              Offset(x, y),
              radius: Radius.elliptical(rx, ry),
              rotation: rotation,
              largeArc: largeArc,
              clockwise: sweep,
            );
          }
          cx = x;
          cy = y;
          prevCmd = cmd;
        }
      case 'Z':
      case 'z':
        path.close();
        cx = sx;
        cy = sy;
        prevCmd = cmd;
      default:
        break;
    }
  }
  return path;
}

/// Crisp vector renderer for official Gemini, DeepSeek, and Qwen brand icons.
class AiBrandIcon extends StatelessWidget {
  const AiBrandIcon({
    super.key,
    required this.brand,
    this.size = 18,
    this.monochromeColor,
    this.muted = false,
  });

  factory AiBrandIcon.forModelId(
    String? modelId, {
    Key? key,
    String? fallbackLabel,
    double size = 18,
    Color? monochromeColor,
    bool muted = false,
  }) => AiBrandIcon(
    key: key,
    brand: LlmModelRegistry.brandForModelId(
      modelId,
      fallbackLabel: fallbackLabel,
    ),
    size: size,
    monochromeColor: monochromeColor,
    muted: muted,
  );

  final AiBrand brand;
  final double size;
  final Color? monochromeColor;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    Widget icon = CustomPaint(
      key: ValueKey('ai-brand-vector-${brand.name}'),
      size: Size.square(size),
      painter: _AiBrandVectorPainter(
        brand: brand,
        dark: dark,
        monochromeColor: monochromeColor,
      ),
    );
    if (muted) {
      icon = Opacity(opacity: 0.55, child: icon);
    }
    return SizedBox(
      width: size,
      height: size,
      child: Center(child: icon),
    );
  }
}

/// Refined squircle badge housing an official [AiBrandIcon] for Settings rows,
/// chat headers, and local model management cards.
class AiBrandBadge extends StatelessWidget {
  const AiBrandBadge({
    super.key,
    required this.brand,
    this.size = 38,
    this.iconScale = 0.54,
  });

  factory AiBrandBadge.forModelId(
    String? modelId, {
    Key? key,
    String? fallbackLabel,
    double size = 38,
    double iconScale = 0.54,
  }) => AiBrandBadge(
    key: key,
    brand: LlmModelRegistry.brandForModelId(
      modelId,
      fallbackLabel: fallbackLabel,
    ),
    size: size,
    iconScale: iconScale,
  );

  final AiBrand brand;
  final double size;
  final double iconScale;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tint = switch (brand) {
      AiBrand.gemini => const Color(0xFF3186FF),
      AiBrand.deepseek => const Color(0xFF4D6BFE),
      AiBrand.qwen => const Color(0xFF4B5EFF),
    };
    final bg = Color.alphaBlend(
      tint.withValues(alpha: dark ? 0.14 : 0.08),
      paper.iconBoxFill,
    );
    final radius = (size * 0.28).clamp(7.0, 14.0);
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: squircleShape(radius),
        color: bg,
      ),
      child: SizedBox(
        width: size,
        height: size,
        child: Center(
          child: AiBrandIcon(
            brand: brand,
            size: size * iconScale,
          ),
        ),
      ),
    );
  }
}

class _AiBrandVectorPainter extends CustomPainter {
  const _AiBrandVectorPainter({
    required this.brand,
    required this.dark,
    this.monochromeColor,
  });

  final AiBrand brand;
  final bool dark;
  final Color? monochromeColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final path = OfficialAiBrandPaths.pathFor(brand);
    canvas.save();
    canvas.scale(size.width / 24.0, size.height / 24.0);

    if (monochromeColor != null) {
      canvas.drawPath(
        path,
        Paint()
          ..color = monochromeColor!
          ..style = PaintingStyle.fill
          ..isAntiAlias = true,
      );
      canvas.restore();
      return;
    }

    switch (brand) {
      case AiBrand.gemini:
        // Official 4-color Google Gemini sparkle gradient layers (24x24 space).
        canvas.drawPath(
          path,
          Paint()
            ..color = const Color(0xFF3186FF)
            ..style = PaintingStyle.fill
            ..isAntiAlias = true,
        );
        canvas.drawPath(
          path,
          Paint()
            ..shader = ui.Gradient.linear(
              const Offset(7.0, 15.5),
              const Offset(11.0, 12.0),
              const [Color(0xFF08B962), Color(0x0008B962)],
            )
            ..style = PaintingStyle.fill
            ..isAntiAlias = true,
        );
        canvas.drawPath(
          path,
          Paint()
            ..shader = ui.Gradient.linear(
              const Offset(8.0, 5.5),
              const Offset(11.5, 11.0),
              const [Color(0xFFF94543), Color(0x00F94543)],
            )
            ..style = PaintingStyle.fill
            ..isAntiAlias = true,
        );
        canvas.drawPath(
          path,
          Paint()
            ..shader = ui.Gradient.linear(
              const Offset(3.5, 13.5),
              const Offset(17.5, 12.0),
              const [Color(0xFFFABC12), Color(0x00FABC12)],
              const [0.0, 0.46],
            )
            ..style = PaintingStyle.fill
            ..isAntiAlias = true,
        );
      case AiBrand.deepseek:
        canvas.drawPath(
          path,
          Paint()
            ..color = dark ? const Color(0xFF6B84FF) : const Color(0xFF4D6BFE)
            ..style = PaintingStyle.fill
            ..isAntiAlias = true,
        );
      case AiBrand.qwen:
        canvas.drawPath(
          path,
          Paint()
            ..color = dark ? const Color(0xFF5D76FF) : const Color(0xFF082DFF)
            ..style = PaintingStyle.fill
            ..isAntiAlias = true,
        );
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _AiBrandVectorPainter old) =>
      old.brand != brand ||
      old.dark != dark ||
      old.monochromeColor != monochromeColor;
}
