import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

/// Zero-dependency ISO/IEC 18004 QR Code matrix generator (Versions 1..10,
/// Byte mode, Error Correction Level L, Mask 0) so Quark scan-login QR codes
/// render natively with crisp vector modules and zero third-party packages.
class QrMatrix {
  QrMatrix._(this.size, this._modules);

  final int size;
  final Uint8List _modules;

  bool isDark(int row, int col) => _modules[row * size + col] != 0;

  // (version, totalCodewords, ecCodewordsPerBlock, dataBlockSizes, alignmentCenters, versionInfoBits)
  static const List<(int, int, int, List<int>, List<int>, int)> _vSpecs = [
    (1, 26, 7, [19], [], 0),
    (2, 44, 10, [34], [6, 18], 0),
    (3, 70, 15, [55], [6, 22], 0),
    (4, 100, 20, [80], [6, 26], 0),
    (5, 134, 26, [108], [6, 30], 0),
    (6, 172, 18, [68, 68], [6, 34], 0),
    (7, 196, 20, [78, 78], [6, 22, 38], 0x07C94),
    (8, 242, 24, [97, 97], [6, 24, 42], 0x085BC),
    (9, 292, 30, [116, 116], [6, 26, 46], 0x09A99),
    (10, 346, 18, [68, 68, 69, 69], [6, 28, 50], 0x0A4D3),
  ];

  // Format info for EC Level L (01) + Mask 0 (000) -> 0x77C4.
  static const int _formatBitsLMask0 = 0x77C4;

  static QrMatrix encode(String text) {
    final dataBytes = utf8.encode(text);
    (int, int, int, List<int>, List<int>, int)? chosen;
    for (final spec in _vSpecs) {
      final ver = spec.$1;
      final totalDataCw = spec.$4.fold<int>(0, (a, b) => a + b);
      final countBits = ver <= 9 ? 8 : 16;
      final maxBytes = ((totalDataCw * 8) - 4 - countBits) ~/ 8;
      if (dataBytes.length <= maxBytes) {
        chosen = spec;
        break;
      }
    }
    if (chosen == null) {
      throw ArgumentError('QR payload exceeds Version 10-L capacity');
    }

    final version = chosen.$1;
    final ecPerBlock = chosen.$3;
    final blockSizes = chosen.$4;
    final alignCenters = chosen.$5;
    final versionBits = chosen.$6;
    final totalDataCw = blockSizes.fold<int>(0, (a, b) => a + b);

    // 1. Encode bit stream (Byte mode 0100 + count + bytes + terminator + pad).
    final bits = <int>[];
    void appendBits(int val, int len) {
      for (var i = len - 1; i >= 0; i--) {
        bits.add((val >> i) & 1);
      }
    }

    appendBits(0x4, 4);
    appendBits(dataBytes.length, version <= 9 ? 8 : 16);
    for (final b in dataBytes) {
      appendBits(b, 8);
    }
    final capacityBits = totalDataCw * 8;
    final termLen = (capacityBits - bits.length).clamp(0, 4);
    appendBits(0, termLen);
    while (bits.length % 8 != 0) {
      bits.add(0);
    }
    final dataCodewords = <int>[];
    for (var i = 0; i < bits.length; i += 8) {
      var byte = 0;
      for (var b = 0; b < 8; b++) {
        byte = (byte << 1) | bits[i + b];
      }
      dataCodewords.add(byte);
    }
    var padToggle = true;
    while (dataCodewords.length < totalDataCw) {
      dataCodewords.add(padToggle ? 0xEC : 0x11);
      padToggle = !padToggle;
    }

    // 2. Split into blocks, compute Reed-Solomon EC codewords, and interleave.
    final dataBlocks = <List<int>>[];
    final ecBlocks = <List<int>>[];
    final genPoly = _rsGeneratorPoly(ecPerBlock);
    var offset = 0;
    for (final bSize in blockSizes) {
      final block = dataCodewords.sublist(offset, offset + bSize);
      offset += bSize;
      dataBlocks.add(block);
      ecBlocks.add(_rsRemainder(block, genPoly, ecPerBlock));
    }

    final finalCodewords = <int>[];
    final maxDataLen = blockSizes.reduce((a, b) => a > b ? a : b);
    for (var i = 0; i < maxDataLen; i++) {
      for (final b in dataBlocks) {
        if (i < b.length) finalCodewords.add(b[i]);
      }
    }
    for (var i = 0; i < ecPerBlock; i++) {
      for (final eb in ecBlocks) {
        finalCodewords.add(eb[i]);
      }
    }

    // 3. Build module grid & function patterns.
    final size = version * 4 + 17;
    final modules = Uint8List(size * size);
    final isFunc = Uint8List(size * size);

    void setFunc(int r, int c, bool dark) {
      if (r < 0 || r >= size || c < 0 || c >= size) return;
      final idx = r * size + c;
      modules[idx] = dark ? 1 : 0;
      isFunc[idx] = 1;
    }

    void drawFinder(int topR, int leftC) {
      for (var dr = -1; dr <= 7; dr++) {
        for (var dc = -1; dc <= 7; dc++) {
          final r = topR + dr;
          final c = leftC + dc;
          if (r < 0 || r >= size || c < 0 || c >= size) continue;
          final inOuter = dr >= 0 && dr <= 6 && dc >= 0 && dc <= 6;
          final onBorder = dr == 0 || dr == 6 || dc == 0 || dc == 6;
          final inCenter = dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4;
          setFunc(r, c, inOuter && (onBorder || inCenter));
        }
      }
    }

    drawFinder(0, 0);
    drawFinder(0, size - 7);
    drawFinder(size - 7, 0);

    // Timing patterns.
    for (var i = 8; i < size - 8; i++) {
      setFunc(6, i, i.isEven);
      setFunc(i, 6, i.isEven);
    }

    // Alignment patterns.
    for (var i = 0; i < alignCenters.length; i++) {
      for (var j = 0; j < alignCenters.length; j++) {
        if ((i == 0 && j == 0) ||
            (i == 0 && j == alignCenters.length - 1) ||
            (i == alignCenters.length - 1 && j == 0)) {
          continue;
        }
        final cr = alignCenters[i];
        final cc = alignCenters[j];
        for (var dr = -2; dr <= 2; dr++) {
          for (var dc = -2; dc <= 2; dc++) {
            final dark =
                dr.abs() == 2 || dc.abs() == 2 || (dr == 0 && dc == 0);
            setFunc(cr + dr, cc + dc, dark);
          }
        }
      }
    }

    // Reserve format info & dark module.
    for (var i = 0; i <= 8; i++) {
      if (i != 6) {
        setFunc(8, i, false);
        setFunc(i, 8, false);
      }
    }
    for (var i = 0; i < 8; i++) {
      setFunc(8, size - 1 - i, false);
      setFunc(size - 1 - i, 8, false);
    }
    setFunc(size - 8, 8, true);

    // Version 7+ 6x3 version info blocks.
    if (version >= 7) {
      for (var i = 0; i < 18; i++) {
        final bit = ((versionBits >> i) & 1) != 0;
        final a = size - 11 + (i % 3);
        final b = i ~/ 3;
        setFunc(b, a, bit);
        setFunc(a, b, bit);
      }
    }

    // 4. Zig-zag data placement + Mask 0 `((r + c) % 2 == 0)`.
    var bitIdx = 0;
    final totalCwBits = finalCodewords.length * 8;
    var upward = true;
    for (var right = size - 1; right >= 1; right -= 2) {
      if (right == 6) right = 5;
      for (var vert = 0; vert < size; vert++) {
        final r = upward ? (size - 1 - vert) : vert;
        for (var j = 0; j < 2; j++) {
          final c = right - j;
          final idx = r * size + c;
          if (isFunc[idx] != 0) continue;
          var dark = false;
          if (bitIdx < totalCwBits) {
            final cw = finalCodewords[bitIdx >> 3];
            dark = ((cw >> (7 - (bitIdx & 7))) & 1) != 0;
            bitIdx++;
          }
          if ((r + c).isEven) {
            dark = !dark;
          }
          modules[idx] = dark ? 1 : 0;
        }
      }
      upward = !upward;
    }

    // 5. Write Format Information bits (0x77C4).
    for (var i = 0; i <= 5; i++) {
      setFunc(8, i, ((_formatBitsLMask0 >> (14 - i)) & 1) != 0);
    }
    setFunc(8, 7, ((_formatBitsLMask0 >> 8) & 1) != 0);
    setFunc(8, 8, ((_formatBitsLMask0 >> 7) & 1) != 0);
    setFunc(7, 8, ((_formatBitsLMask0 >> 6) & 1) != 0);
    for (var i = 9; i < 15; i++) {
      setFunc(14 - i, 8, ((_formatBitsLMask0 >> (14 - i)) & 1) != 0);
    }
    for (var i = 0; i < 8; i++) {
      setFunc(8, size - 1 - i, ((_formatBitsLMask0 >> i) & 1) != 0);
    }
    for (var i = 8; i < 15; i++) {
      setFunc(
        size - 15 + i,
        8,
        ((_formatBitsLMask0 >> i) & 1) != 0,
      );
    }

    return QrMatrix._(size, modules);
  }

  static final Uint8List _gfExp = () {
    final exp = Uint8List(512);
    var x = 1;
    for (var i = 0; i < 255; i++) {
      exp[i] = x;
      exp[i + 255] = x;
      x <<= 1;
      if ((x & 0x100) != 0) x ^= 0x11D;
    }
    return exp;
  }();

  static final Uint8List _gfLog = () {
    final log = Uint8List(256);
    for (var i = 0; i < 255; i++) {
      log[_gfExp[i]] = i;
    }
    return log;
  }();

  static int _gfMul(int a, int b) {
    if (a == 0 || b == 0) return 0;
    return _gfExp[_gfLog[a] + _gfLog[b]];
  }

  static List<int> _rsGeneratorPoly(int degree) {
    var poly = <int>[1];
    for (var i = 0; i < degree; i++) {
      final next = List<int>.filled(poly.length + 1, 0);
      final root = _gfExp[i];
      for (var j = 0; j < poly.length; j++) {
        next[j] ^= poly[j];
        next[j + 1] ^= _gfMul(poly[j], root);
      }
      poly = next;
    }
    return poly;
  }

  static List<int> _rsRemainder(
    List<int> data,
    List<int> genPoly,
    int degree,
  ) {
    final rem = List<int>.filled(degree, 0, growable: true);
    for (final byte in data) {
      final factor = byte ^ rem[0];
      rem.removeAt(0);
      rem.add(0);
      if (factor != 0) {
        for (var j = 0; j < degree; j++) {
          rem[j] ^= _gfMul(genPoly[j + 1], factor);
        }
      }
    }
    return rem;
  }
}

class QrMatrixView extends StatelessWidget {
  const QrMatrixView({
    super.key,
    required this.data,
    this.dimension = 188,
  });

  final String data;
  final double dimension;

  @override
  Widget build(BuildContext context) {
    final matrix = QrMatrix.encode(data);
    return Container(
      width: dimension,
      height: dimension,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.black12),
      ),
      child: CustomPaint(
        painter: _QrPainter(matrix),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  const _QrPainter(this.matrix);

  final QrMatrix matrix;

  @override
  void paint(Canvas canvas, Size size) {
    final cell = size.width / matrix.size;
    final paint = Paint()
      ..color = const Color(0xFF09090B)
      ..style = PaintingStyle.fill;
    for (var r = 0; r < matrix.size; r++) {
      for (var c = 0; c < matrix.size; c++) {
        if (matrix.isDark(r, c)) {
          canvas.drawRect(
            Rect.fromLTWH(c * cell, r * cell, cell + 0.35, cell + 0.35),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrPainter oldDelegate) =>
      oldDelegate.matrix != matrix;
}
