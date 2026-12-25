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

  /// OpenAI / GPT official hexagonal blossom mark (viewBox 0 0 24 24, exact cubic Beziers).
  static const String openai =
      'M22.282 9.821C22.55 9.013 22.643 8.157 22.554 7.31C22.465 6.464 22.196 5.646 21.766 4.911C21.128 3.8 20.154 2.921 18.984 2.4C17.814 1.879 16.508 1.742 15.256 2.011C14.303 0.951 13.008 0.261 11.597 0.061C10.186 -0.139 8.749 0.164 7.54 0.917C6.33 1.67 5.424 2.826 4.981 4.18C4.147 4.351 3.358 4.698 2.669 5.198C1.979 5.698 1.405 6.34 0.983 7.08C0.338 8.189 0.062 9.474 0.196 10.75C0.329 12.026 0.865 13.226 1.726 14.177C1.456 14.985 1.363 15.841 1.45 16.688C1.538 17.535 1.806 18.353 2.236 19.088C2.875 20.199 3.85 21.079 5.021 21.6C6.192 22.121 7.498 22.257 8.751 21.988C9.316 22.625 10.011 23.134 10.788 23.481C11.566 23.828 12.409 24.005 13.26 24C14.544 24.001 15.795 23.594 16.832 22.838C17.869 22.082 18.64 21.016 19.032 19.794C19.866 19.622 20.654 19.275 21.343 18.775C22.032 18.275 22.607 17.634 23.029 16.894C23.666 15.787 23.937 14.507 23.803 13.236C23.669 11.966 23.137 10.77 22.282 9.821ZM13.26 22.43C12.209 22.432 11.191 22.064 10.384 21.39L10.525 21.309L15.304 18.551C15.423 18.481 15.521 18.382 15.59 18.262C15.659 18.143 15.695 18.008 15.696 17.87V11.133L17.716 12.301C17.726 12.306 17.735 12.313 17.741 12.322C17.748 12.331 17.752 12.342 17.754 12.353V17.936C17.751 19.127 17.277 20.269 16.435 21.111C15.593 21.953 14.451 22.427 13.26 22.43ZM3.6 18.304C3.072 17.394 2.883 16.326 3.065 15.29L3.207 15.375L7.99 18.134C8.108 18.203 8.243 18.24 8.38 18.24C8.517 18.24 8.652 18.203 8.77 18.134L14.613 14.765V17.097C14.613 17.109 14.609 17.121 14.604 17.132C14.598 17.143 14.59 17.152 14.58 17.159L9.74 19.95C8.707 20.545 7.481 20.705 6.33 20.397C5.179 20.088 4.197 19.335 3.6 18.304ZM2.34 7.896C2.871 6.98 3.709 6.281 4.706 5.923V11.6C4.704 11.737 4.739 11.872 4.808 11.991C4.876 12.11 4.975 12.208 5.094 12.276L10.909 15.631L8.889 16.799C8.878 16.805 8.866 16.808 8.854 16.808C8.841 16.808 8.829 16.805 8.818 16.799L3.988 14.013C2.957 13.416 2.204 12.434 1.895 11.283C1.586 10.132 1.746 8.905 2.34 7.872ZM18.937 11.751L13.104 8.364L15.119 7.2C15.13 7.194 15.142 7.191 15.154 7.191C15.167 7.191 15.179 7.194 15.19 7.2L20.02 9.991C21.01 10.562 21.746 11.489 22.077 12.583C22.408 13.677 22.31 14.856 21.802 15.881C21.294 16.905 20.415 17.697 19.344 18.096V12.418C19.34 12.281 19.3 12.148 19.229 12.031C19.157 11.914 19.057 11.817 18.937 11.751ZM20.947 8.728L20.806 8.643L16.032 5.861C15.913 5.791 15.777 5.754 15.64 5.754C15.502 5.754 15.366 5.791 15.247 5.861L9.409 9.23V6.897C9.408 6.885 9.41 6.873 9.415 6.863C9.42 6.852 9.427 6.843 9.437 6.836L14.267 4.049C15.259 3.478 16.432 3.307 17.546 3.57C18.661 3.833 19.633 4.511 20.264 5.466C20.896 6.421 21.14 7.581 20.947 8.709ZM8.307 12.863L6.287 11.699C6.277 11.693 6.268 11.685 6.262 11.675C6.255 11.665 6.251 11.654 6.249 11.642V6.075C6.251 4.93 6.69 3.83 7.475 2.997C8.26 2.164 9.333 1.662 10.475 1.592C11.617 1.523 12.744 1.891 13.624 2.622L13.482 2.702L8.704 5.46C8.585 5.53 8.486 5.629 8.417 5.749C8.349 5.868 8.312 6.003 8.311 6.141ZM9.404 10.498L12.006 8.998L14.613 10.498V13.497L12.016 14.997L9.409 13.497Z';

  /// Anthropic Claude official starburst emblem (viewBox 0 0 24 24).
  static const String claude =
      'M4.709 15.955l4.72-2.647.08-.23-.08-.128H9.2l-.79-.048-2.698-.073-2.339-.097-2.266-.122-.571-.121L0 11.784l.055-.352.48-.321.686.06 1.52.103 2.278.158 1.652.097 2.449.255h.389l.055-.157-.134-.098-.103-.097-2.358-1.596-2.552-1.688-1.336-.972-.724-.491-.364-.462-.158-1.008.656-.722.881.06.225.061.893.686 1.908 1.476 2.491 1.833.365.304.145-.103.019-.073-.164-.274-1.355-2.446-1.446-2.49-.644-1.032-.17-.619a2.97 2.97 0 0 1-.104-.729L6.283.134 6.696 0l.996.134.42.364.62 1.414 1.002 2.229 1.555 3.03.456.898.243.832.091.255h.158V9.01l.128-1.706.237-2.095.23-2.695.08-.76.376-.91.747-.492.584.28.48.685-.067.444-.286 1.851-.559 2.903-.364 1.942h.212l.243-.242.985-1.306 1.652-2.064.73-.82.85-.904.547-.431h1.033l.76 1.129-.34 1.166-1.064 1.347-.881 1.142-1.264 1.7-.79 1.36.073.11.188-.02 2.856-.606 1.543-.28 1.841-.315.833.388.091.395-.328.807-1.969.486-2.309.462-3.439.813-.042.03.049.061 1.549.146.662.036h1.622l3.02.225.79.522.474.638-.079.485-1.215.62-1.64-.389-3.829-.91-1.312-.329h-.182v.11l1.093 1.068 2.006 1.81 2.509 2.33.127.578-.322.455-.34-.049-2.205-1.657-.851-.747-1.926-1.62h-.128v.17l.444.649 2.345 3.521.122 1.08-.17.353-.608.213-.668-.122-1.374-1.925-1.415-2.167-1.143-1.943-.14.08-.674 7.254-.316.37-.729.28-.607-.461-.322-.747.322-1.476.389-1.924.315-1.53.286-1.9.17-.632-.012-.042-.14.018-1.434 1.967-2.18 2.945-1.726 1.845-.414.164-.717-.37.067-.662.401-.589 2.388-3.036 1.44-1.882.93-1.086-.006-.158h-.055L4.132 18.56l-1.13.146-.487-.456.061-.746.231-.243 1.908-1.312-.006.006z';

  static Path? _geminiPath;
  static Path? _deepseekPath;
  static Path? _openaiPath;
  static Path? _claudePath;
  static Path? _qwenPath;

  static Path pathFor(AiBrand brand) {
    return switch (brand) {
      AiBrand.gemini => _geminiPath ??= parseSvgPathData(gemini),
      AiBrand.deepseek =>
        _deepseekPath ??= (parseSvgPathData(deepseek)..fillType = PathFillType.evenOdd),
      AiBrand.openai =>
        _openaiPath ??= (parseSvgPathData(openai)..fillType = PathFillType.evenOdd),
      AiBrand.claude => _claudePath ??= parseSvgPathData(claude),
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
      AiBrand.openai => dark ? const Color(0xFFE5E7EB) : const Color(0xFF18181B),
      AiBrand.claude => const Color(0xFFD97757),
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
      case AiBrand.openai:
        canvas.drawPath(
          path,
          Paint()
            ..color = dark ? const Color(0xFFF3F4F6) : const Color(0xFF111827)
            ..style = PaintingStyle.fill
            ..isAntiAlias = true,
        );
      case AiBrand.claude:
        canvas.drawPath(
          path,
          Paint()
            ..color = dark ? const Color(0xFFE68A6B) : const Color(0xFFD97757)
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
