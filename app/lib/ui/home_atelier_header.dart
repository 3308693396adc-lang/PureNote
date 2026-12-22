import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../settings/home_motto_pref.dart';
import '../theme/app_theme.dart';

const _zhWeekdays = ['一', '二', '三', '四', '五', '六', '日'];
const _enWeekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _enMonths = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// Formats date strictly without year, e.g. `11月22日 星期日` or `Nov 22, Sun`.
String formatNoYearDate(DateTime dateTime, {required bool chinese}) {
  final local = dateTime.toLocal();
  final weekdayIdx = (local.weekday - 1).clamp(0, 6);
  if (chinese) {
    return '${local.month}月${local.day}日 星期${_zhWeekdays[weekdayIdx]}';
  }
  final monthIdx = (local.month - 1).clamp(0, 11);
  return '${_enMonths[monthIdx]} ${local.day}, ${_enWeekdays[weekdayIdx]}';
}

/// Compact header strip combining a multi-style clock + no-year date on the
/// left and an automatically arranged artistic motto on the right.
class HomeAtelierHeader extends StatelessWidget {
  const HomeAtelierHeader({
    super.key,
    required this.pref,
    this.fixedNow,
    this.compactPreview = false,
    this.onTap,
  });

  final HomeMottoPref pref;
  final DateTime? fixedNow;
  final bool compactPreview;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final norm = pref.normalized();

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 360.0;
        final isWide = maxW >= 640;
        final ultraNarrow = maxW < 340;
        final isFlip = norm.clockStyle == 'flip';
        final dialSize = ultraNarrow ? 66.0 : (compactPreview ? 76.0 : 82.0);
        final leftColumnWidth = isFlip
            ? (ultraNarrow ? 112.0 : 132.0)
            : (ultraNarrow ? 92.0 : 108.0);
        final headerMaxH = ultraNarrow
            ? 112.0
            : (compactPreview ? 124.0 : 128.0);
        final dividerGap = ultraNarrow ? 10.0 : 16.0;
        final dividerReserve = dividerGap * 2 + 1.0;

        Widget inner = ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: isWide ? 480.0 : maxW,
            maxHeight: headerMaxH,
          ),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              ultraNarrow ? 4 : 8,
              4,
              ultraNarrow ? 4 : 8,
              4,
            ),
            child: LayoutBuilder(
              builder: (context, innerBox) {
                final availW = innerBox.maxWidth;
                final remainingW = math.max(
                  76.0,
                  availW - leftColumnWidth - dividerReserve,
                );
                final mottoMaxW = math.min(
                  remainingW,
                  isWide ? 312.0 : 256.0,
                );
                final paper = PaperPalette.of(context);

                return Align(
                  alignment: isWide ? Alignment.centerLeft : Alignment.center,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: leftColumnWidth,
                        child: _ClockDateColumn(
                          clockStyle: norm.clockStyle,
                          dialSize: dialSize,
                          chinese: chinese,
                          fixedNow: fixedNow,
                        ),
                      ),
                      SizedBox(width: dividerGap),
                      Container(
                        key: const ValueKey('home-header-divider'),
                        width: 1,
                        height: ultraNarrow ? 48 : 62,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(1),
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              paper.hairlineStrong.withValues(alpha: 0.0),
                              paper.hairlineStrong.withValues(alpha: 0.58),
                              paper.hairlineStrong.withValues(alpha: 0.0),
                            ],
                          ),
                        ),
                      ),
                      SizedBox(width: dividerGap),
                      Flexible(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: mottoMaxW,
                            maxHeight: headerMaxH - 8,
                          ),
                          child: ArtisticMottoDisplay(
                            key: const ValueKey('home-artistic-motto'),
                            pref: norm,
                            maxHeight: headerMaxH - 8,
                            maxWidth: mottoMaxW,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        );

        if (onTap != null) {
          inner = Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: onTap,
              child: inner,
            ),
          );
        }

        if (isWide) {
          inner = Align(alignment: Alignment.centerLeft, child: inner);
        }
        return inner;
      },
    );
  }
}

class _ClockDateColumn extends StatefulWidget {
  const _ClockDateColumn({
    required this.clockStyle,
    required this.dialSize,
    required this.chinese,
    this.fixedNow,
  });

  final String clockStyle;
  final double dialSize;
  final bool chinese;
  final DateTime? fixedNow;

  @override
  State<_ClockDateColumn> createState() => _ClockDateColumnState();
}

class _ClockDateColumnState extends State<_ClockDateColumn>
    with WidgetsBindingObserver {
  Timer? _timer;
  late DateTime _now;
  var _active = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _now = widget.fixedNow ?? DateTime.now();
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant _ClockDateColumn oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.fixedNow != oldWidget.fixedNow) {
      _now = widget.fixedNow ?? DateTime.now();
      _syncTimer();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (widget.fixedNow != null) return;
    if (state == AppLifecycleState.resumed) {
      _active = true;
      setState(() => _now = DateTime.now());
      _syncTimer();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _active = false;
      _timer?.cancel();
      _timer = null;
    }
  }

  void _syncTimer() {
    _timer?.cancel();
    _timer = null;
    if (widget.fixedNow != null || !_active) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final dateText = formatNoYearDate(_now, chinese: widget.chinese);

    return Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        ModernMinimalClock(
          key: const ValueKey('home-minimal-clock'),
          time: _now,
          size: widget.dialSize,
          style: widget.clockStyle,
        ),
        const SizedBox(height: 6),
        SizedBox(
          width: double.infinity,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              dateText,
              key: const ValueKey('home-clock-date'),
              maxLines: 1,
              softWrap: false,
              textAlign: TextAlign.center,
              style: EditorialStyle.tabular(
                TextStyle(
                  fontSize: 12.2,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.25,
                  height: 1.15,
                  color: paper.inkMuted.withValues(alpha: 0.86),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Multi-style crafted home clock supporting 5 distinct visual designs:
/// `atelier`, `roman`, `bauhaus`, `flip`, and `ring`.
class ModernMinimalClock extends StatelessWidget {
  const ModernMinimalClock({
    super.key,
    required this.time,
    this.size = 58.0,
    this.style = HomeMottoPref.defaultClockStyle,
  });

  final DateTime time;
  final double size;
  final String style;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final resolvedStyle =
        homeClockStyles.contains(style) ? style : HomeMottoPref.defaultClockStyle;

    if (resolvedStyle == 'flip') {
      return RepaintBoundary(
        child: _FlipDigitalClock(
          time: time,
          height: size * 0.78,
          paper: paper,
          accent: theme.colorScheme.primary,
          dark: dark,
        ),
      );
    }

    return RepaintBoundary(
      child: SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          size: Size.square(size),
          painter: _StyledClockPainter(
            style: resolvedStyle,
            time: time,
            paper: paper,
            accent: theme.colorScheme.primary,
            dark: dark,
          ),
        ),
      ),
    );
  }
}

class _FlipDigitalClock extends StatelessWidget {
  const _FlipDigitalClock({
    required this.time,
    required this.height,
    required this.paper,
    required this.accent,
    required this.dark,
  });

  final DateTime time;
  final double height;
  final PaperPalette paper;
  final Color accent;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final local = time.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    final cardW = (height * 0.88).clamp(36.0, 58.0);
    final cardH = height.clamp(40.0, 62.0);
    final fontSize = (cardH * 0.50).clamp(17.0, 29.0);
    final colonAlpha = local.second.isEven ? 0.88 : 0.34;

    Widget buildCard(String digits) {
      final topFill = dark
          ? const Color(0xFF222222)
          : const Color(0xFF222222);
      final bottomFill = dark
          ? const Color(0xFF171717)
          : const Color(0xFF141414);
      final digitColor = const Color(0xFFFAFAFA);
      final seamColor = dark
          ? Colors.black.withValues(alpha: 0.55)
          : Colors.black.withValues(alpha: 0.36);

      return Container(
        width: cardW,
        height: cardH,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(9),
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: const [0.0, 0.49, 0.51, 1.0],
            colors: [topFill, topFill, bottomFill, bottomFill],
          ),
          border: Border.all(
            color: dark
                ? Colors.white.withValues(alpha: 0.12)
                : const Color(0xFF111111).withValues(alpha: 0.25),
            width: 0.9,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: dark ? 0.32 : 0.14),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Text(
              digits,
              style: EditorialStyle.tabular(
                TextStyle(
                  fontSize: fontSize,
                  fontWeight: FontWeight.w700,
                  color: digitColor,
                  letterSpacing: 0.6,
                  height: 1.0,
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              child: Container(height: 1.1, color: seamColor),
            ),
            Positioned(
              left: 2.5,
              child: Container(
                width: 2.2,
                height: 5.5,
                decoration: BoxDecoration(
                  color: digitColor.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Positioned(
              right: 2.5,
              child: Container(
                width: 2.2,
                height: 5.5,
                decoration: BoxDecoration(
                  color: digitColor.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return SizedBox(
      height: cardH,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          buildCard(hh),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3.5),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 3.2,
                  height: 3.2,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: accent.withValues(alpha: colonAlpha),
                  ),
                ),
                const SizedBox(height: 5),
                Container(
                  width: 3.2,
                  height: 3.2,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: accent.withValues(alpha: colonAlpha),
                  ),
                ),
              ],
            ),
          ),
          buildCard(mm),
        ],
      ),
    );
  }
}

class _StyledClockPainter extends CustomPainter {
  const _StyledClockPainter({
    required this.style,
    required this.time,
    required this.paper,
    required this.accent,
    required this.dark,
  });

  final String style;
  final DateTime time;
  final PaperPalette paper;
  final Color accent;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide / 2 - 1.5;
    if (radius <= 6) return;

    switch (style) {
      case 'roman':
        _paintRoman(canvas, center, radius);
      case 'bauhaus':
        _paintBauhaus(canvas, center, radius);
      case 'ring':
        _paintRing(canvas, center, radius);
      case 'atelier':
      default:
        _paintAtelier(canvas, center, radius);
    }
  }

  /// Style 1: Atelier Classic — double warm-bronze bezel, soft shaded ivory
  /// face, fine 60-minute ticks, 12/3/6/9 numerals, and tapered dauphine hands.
  void _paintAtelier(Canvas canvas, Offset center, double radius) {
    // Soft drop shadow beneath watch case
    canvas.drawCircle(
      center.translate(0, 1.2),
      radius,
      Paint()
        ..color = Colors.black.withValues(alpha: dark ? 0.30 : 0.08)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
    );

    // Subtle radial dial shading (monochrome)
    final faceCenter = dark ? const Color(0xFF1F1F1F) : const Color(0xFFFFFFFF);
    final faceEdge = dark ? const Color(0xFF141414) : const Color(0xFFF2F2F2);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.2, -0.25),
          radius: 1.05,
          colors: [faceCenter, faceEdge],
        ).createShader(Rect.fromCircle(center: center, radius: radius))
        ..isAntiAlias = true,
    );

    // Outer monochrome rim + subtle inner bezel ring
    final bronzeRim = dark
        ? const Color(0xFF666666).withValues(alpha: 0.72)
        : const Color(0xFF222222).withValues(alpha: 0.45);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = bronzeRim
        ..isAntiAlias = true,
    );
    canvas.drawCircle(
      center,
      radius - 2.3,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.6
        ..color = paper.ink.withValues(alpha: dark ? 0.16 : 0.11)
        ..isAntiAlias = true,
    );

    // 60 fine minute marks + 12 emphasized hour bars
    final tickOuter = radius - 3.6;
    final minorPaint = Paint()
      ..color = paper.inkSubtle.withValues(alpha: dark ? 0.36 : 0.34)
      ..strokeWidth = 0.55
      ..strokeCap = StrokeCap.round;
    final hourPaint = Paint()
      ..color = paper.ink.withValues(alpha: dark ? 0.72 : 0.65)
      ..strokeWidth = 1.25
      ..strokeCap = StrokeCap.round;

    for (var i = 0; i < 60; i++) {
      final isHour = i % 5 == 0;
      final isCardinal = i % 15 == 0;
      if (isCardinal) continue; // Numerals occupy 12/3/6/9
      final angle = -math.pi / 2 + i * (math.pi * 2 / 60);
      final len = isHour ? 3.5 : 1.4;
      canvas.drawLine(
        Offset(
          center.dx + math.cos(angle) * (tickOuter - len),
          center.dy + math.sin(angle) * (tickOuter - len),
        ),
        Offset(
          center.dx + math.cos(angle) * tickOuter,
          center.dy + math.sin(angle) * tickOuter,
        ),
        isHour ? hourPaint : minorPaint,
      );
    }

    // 12 / 3 / 6 / 9 crisp editorial numerals
    final numR = radius - math.max(7.8, radius * 0.24);
    final numSize = (radius * 0.26).clamp(6.8, 11.4);
    const labels = [(0, '12'), (3, '3'), (6, '6'), (9, '9')];
    for (final (slot, text) in labels) {
      final angle = -math.pi / 2 + slot * (math.pi * 2 / 12);
      _drawCenteredLabel(
        canvas,
        text,
        Offset(
          center.dx + math.cos(angle) * numR,
          center.dy + math.sin(angle) * numR,
        ),
        TextStyle(
          fontSize: numSize,
          fontWeight: FontWeight.w700,
          color: paper.ink.withValues(alpha: 0.78),
          fontFamily: Platform.isWindows ? 'Georgia' : null,
          height: 1.0,
        ),
      );
    }

    // Tapered dauphine hands
    final (hourAngle, minAngle, secAngle) = _handAngles();
    _drawTaperedHand(
      canvas,
      center,
      hourAngle,
      length: radius * 0.47,
      tail: radius * 0.11,
      baseHalfWidth: 1.45,
      color: paper.ink,
    );
    _drawTaperedHand(
      canvas,
      center,
      minAngle,
      length: radius * 0.67,
      tail: radius * 0.13,
      baseHalfWidth: 1.05,
      color: paper.ink.withValues(alpha: 0.88),
    );

    // Amber second hand with circular counterbalance
    final secPaint = Paint()
      ..color = accent
      ..strokeWidth = 0.85
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;
    canvas.drawLine(
      Offset(
        center.dx - math.cos(secAngle) * (radius * 0.20),
        center.dy - math.sin(secAngle) * (radius * 0.20),
      ),
      Offset(
        center.dx + math.cos(secAngle) * (radius * 0.74),
        center.dy + math.sin(secAngle) * (radius * 0.74),
      ),
      secPaint,
    );
    canvas.drawCircle(
      Offset(
        center.dx - math.cos(secAngle) * (radius * 0.18),
        center.dy - math.sin(secAngle) * (radius * 0.18),
      ),
      1.35,
      Paint()..color = accent,
    );

    // Center cap
    canvas.drawCircle(center, 2.2, Paint()..color = paper.ink);
    canvas.drawCircle(center, 1.0, Paint()..color = accent);
  }

  /// Style 2: Vintage Roman — double railway minute track, XII/III/VI/IX
  /// Roman numerals, diamond indices, and classical needle hands.
  void _paintRoman(Canvas canvas, Offset center, double radius) {
    final bg = dark ? const Color(0xFF1A1A1A) : const Color(0xFFFFFFFF);
    final rim = dark ? const Color(0xFFA3A3A3) : const Color(0xFF333333);

    canvas.drawCircle(center, radius, Paint()..color = bg);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..color = rim.withValues(alpha: dark ? 0.68 : 0.72),
    );
    // Double railway track
    final trackOuter = radius - 3.0;
    final trackInner = radius - 5.2;
    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.55
      ..color = rim.withValues(alpha: 0.45);
    canvas.drawCircle(center, trackOuter, trackPaint);
    canvas.drawCircle(center, trackInner, trackPaint);

    for (var i = 0; i < 60; i++) {
      final angle = -math.pi / 2 + i * (math.pi * 2 / 60);
      canvas.drawLine(
        Offset(
          center.dx + math.cos(angle) * trackInner,
          center.dy + math.sin(angle) * trackInner,
        ),
        Offset(
          center.dx + math.cos(angle) * trackOuter,
          center.dy + math.sin(angle) * trackOuter,
        ),
        Paint()
          ..color = rim.withValues(alpha: i % 5 == 0 ? 0.75 : 0.34)
          ..strokeWidth = i % 5 == 0 ? 0.95 : 0.45,
      );
    }

    // Roman numerals at 12/3/6/9 + small dots elsewhere
    final numR = radius - math.max(9.4, radius * 0.28);
    final romanSize = (radius * 0.22).clamp(6.0, 9.8);
    const romans = [(0, 'XII'), (3, 'III'), (6, 'VI'), (9, 'IX')];
    for (final (slot, label) in romans) {
      final angle = -math.pi / 2 + slot * (math.pi * 2 / 12);
      _drawCenteredLabel(
        canvas,
        label,
        Offset(
          center.dx + math.cos(angle) * numR,
          center.dy + math.sin(angle) * numR,
        ),
        TextStyle(
          fontSize: romanSize,
          fontWeight: FontWeight.w700,
          color: paper.ink.withValues(alpha: 0.80),
          fontFamily: Platform.isWindows ? 'Georgia' : null,
          letterSpacing: -0.3,
          height: 1.0,
        ),
      );
    }
    for (var i = 0; i < 12; i++) {
      if (i % 3 == 0) continue;
      final angle = -math.pi / 2 + i * (math.pi * 2 / 12);
      canvas.drawCircle(
        Offset(
          center.dx + math.cos(angle) * (radius - 8.8),
          center.dy + math.sin(angle) * (radius - 8.8),
        ),
        0.95,
        Paint()..color = rim.withValues(alpha: 0.65),
      );
    }

    final (hourAngle, minAngle, secAngle) = _handAngles();
    final darkHand = dark ? const Color(0xFFF5F5F5) : const Color(0xFF111111);
    // Classical hands with Breguet-style tiny ring near tip
    _drawBreguetHand(canvas, center, hourAngle, radius * 0.46, 1.5, darkHand);
    _drawBreguetHand(canvas, center, minAngle, radius * 0.66, 1.1, darkHand);

    // Antique gold second hand
    canvas.drawLine(
      Offset(
        center.dx - math.cos(secAngle) * (radius * 0.18),
        center.dy - math.sin(secAngle) * (radius * 0.18),
      ),
      Offset(
        center.dx + math.cos(secAngle) * (radius * 0.72),
        center.dy + math.sin(secAngle) * (radius * 0.72),
      ),
      Paint()
        ..color = rim
        ..strokeWidth = 0.75
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(center, 2.0, Paint()..color = rim);
    canvas.drawCircle(center, 0.85, Paint()..color = bg);
  }

  /// Style 3: Bauhaus Minimal — bold contrast dial, geometric cardinal dots &
  /// double 12-bar, clean baton hands, vivid accent second hand.
  void _paintBauhaus(Canvas canvas, Offset center, double radius) {
    final bg = dark ? const Color(0xFF181818) : const Color(0xFFFAFAFA);
    canvas.drawCircle(center, radius, Paint()..color = bg);
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0
        ..color = paper.ink.withValues(alpha: dark ? 0.55 : 0.75),
    );

    final tickR = radius - 5.2;
    for (var i = 0; i < 12; i++) {
      final angle = -math.pi / 2 + i * (math.pi * 2 / 12);
      if (i == 0) {
        // Signature Bauhaus double bar at 12 o'clock
        final pA = Offset(center.dx - 1.8, center.dy - radius + 3.8);
        final pB = Offset(center.dx - 1.8, center.dy - radius + 8.6);
        final pC = Offset(center.dx + 1.8, center.dy - radius + 3.8);
        final pD = Offset(center.dx + 1.8, center.dy - radius + 8.6);
        final barPaint = Paint()
          ..color = accent
          ..strokeWidth = 1.35
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(pA, pB, barPaint);
        canvas.drawLine(pC, pD, barPaint);
      } else if (i % 3 == 0) {
        canvas.drawCircle(
          Offset(
            center.dx + math.cos(angle) * tickR,
            center.dy + math.sin(angle) * tickR,
          ),
          1.9,
          Paint()..color = paper.ink.withValues(alpha: 0.85),
        );
      } else {
        canvas.drawLine(
          Offset(
            center.dx + math.cos(angle) * (radius - 6.6),
            center.dy + math.sin(angle) * (radius - 6.6),
          ),
          Offset(
            center.dx + math.cos(angle) * (radius - 3.6),
            center.dy + math.sin(angle) * (radius - 3.6),
          ),
          Paint()
            ..color = paper.inkMuted.withValues(alpha: 0.55)
            ..strokeWidth = 1.0
            ..strokeCap = StrokeCap.round,
        );
      }
    }

    final (hourAngle, minAngle, secAngle) = _handAngles();
    canvas.drawLine(
      center,
      Offset(
        center.dx + math.cos(hourAngle) * (radius * 0.48),
        center.dy + math.sin(hourAngle) * (radius * 0.48),
      ),
      Paint()
        ..color = paper.ink
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawLine(
      center,
      Offset(
        center.dx + math.cos(minAngle) * (radius * 0.72),
        center.dy + math.sin(minAngle) * (radius * 0.72),
      ),
      Paint()
        ..color = paper.ink.withValues(alpha: 0.90)
        ..strokeWidth = 1.65
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawLine(
      Offset(
        center.dx - math.cos(secAngle) * (radius * 0.22),
        center.dy - math.sin(secAngle) * (radius * 0.22),
      ),
      Offset(
        center.dx + math.cos(secAngle) * (radius * 0.76),
        center.dy + math.sin(secAngle) * (radius * 0.76),
      ),
      Paint()
        ..color = accent
        ..strokeWidth = 1.05
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(center, 2.3, Paint()..color = accent);
    canvas.drawCircle(center, 0.9, Paint()..color = bg);
  }

  /// Style 5: Orbit Ring — clean digital readout centered inside a sweeping
  /// circular seconds progress orbit.
  void _paintRing(Canvas canvas, Offset center, double radius) {
    final bg = dark ? const Color(0xFF181818) : paper.surface;
    canvas.drawCircle(center, radius, Paint()..color = bg);

    final trackR = radius - 3.4;
    final ringStroke = (radius * 0.082).clamp(2.4, 3.4);
    canvas.drawCircle(
      center,
      trackR,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = ringStroke
        ..color = paper.ink.withValues(alpha: dark ? 0.14 : 0.09),
    );

    final local = time.toLocal();
    final sweep = (local.second / 60.0) * math.pi * 2;
    final rect = Rect.fromCircle(center: center, radius: trackR);
    if (sweep > 0.01) {
      canvas.drawArc(
        rect,
        -math.pi / 2,
        sweep,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = ringStroke + 0.3
          ..strokeCap = StrokeCap.round
          ..color = accent,
      );
    }

    // Glowing leading dot on the ring
    final tipAngle = -math.pi / 2 + sweep;
    final tip = Offset(
      center.dx + math.cos(tipAngle) * trackR,
      center.dy + math.sin(tipAngle) * trackR,
    );
    canvas.drawCircle(
      tip,
      ringStroke * 1.05,
      Paint()..color = accent.withValues(alpha: 0.25),
    );
    canvas.drawCircle(tip, ringStroke * 0.62, Paint()..color = accent);

    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    final ss = local.second.toString().padLeft(2, '0');

    _drawCenteredLabel(
      canvas,
      '$hh:$mm',
      center.translate(0, -radius * 0.09),
      EditorialStyle.tabular(
        TextStyle(
          fontSize: (radius * 0.45).clamp(11.5, 19.5),
          fontWeight: FontWeight.w700,
          color: paper.ink,
          letterSpacing: 0.2,
          height: 1.0,
        ),
      ),
    );
    _drawCenteredLabel(
      canvas,
      ss,
      center.translate(0, radius * 0.35),
      EditorialStyle.tabular(
        TextStyle(
          fontSize: (radius * 0.25).clamp(7.5, 11.4),
          fontWeight: FontWeight.w600,
          color: accent.withValues(alpha: 0.88),
          height: 1.0,
        ),
      ),
    );
  }

  (double hourAngle, double minAngle, double secAngle) _handAngles() {
    final local = time.toLocal();
    final secAngle = -math.pi / 2 + local.second * (math.pi * 2 / 60);
    final minAngle =
        -math.pi / 2 + (local.minute + local.second / 60.0) * (math.pi * 2 / 60);
    final hourAngle =
        -math.pi / 2 +
        ((local.hour % 12) + local.minute / 60.0) * (math.pi * 2 / 12);
    return (hourAngle, minAngle, secAngle);
  }

  void _drawTaperedHand(
    Canvas canvas,
    Offset center,
    double angle, {
    required double length,
    required double tail,
    required double baseHalfWidth,
    required Color color,
  }) {
    final cosA = math.cos(angle);
    final sinA = math.sin(angle);
    final perpX = -sinA;
    final perpY = cosA;

    final tip = Offset(center.dx + cosA * length, center.dy + sinA * length);
    final tailPt = Offset(center.dx - cosA * tail, center.dy - sinA * tail);
    final left = Offset(
      center.dx + perpX * baseHalfWidth,
      center.dy + perpY * baseHalfWidth,
    );
    final right = Offset(
      center.dx - perpX * baseHalfWidth,
      center.dy - perpY * baseHalfWidth,
    );

    final path = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo(left.dx, left.dy)
      ..lineTo(tailPt.dx, tailPt.dy)
      ..lineTo(right.dx, right.dy)
      ..close();

    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..isAntiAlias = true,
    );
  }

  void _drawBreguetHand(
    Canvas canvas,
    Offset center,
    double angle,
    double length,
    double width,
    Color color,
  ) {
    final cosA = math.cos(angle);
    final sinA = math.sin(angle);
    final ringDist = length * 0.72;
    final ringCenter = Offset(
      center.dx + cosA * ringDist,
      center.dy + sinA * ringDist,
    );
    final tip = Offset(center.dx + cosA * length, center.dy + sinA * length);
    final paint = Paint()
      ..color = color
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;
    canvas.drawLine(center, tip, paint);
    canvas.drawCircle(
      ringCenter,
      width * 1.15,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(0.7, width * 0.62)
        ..color = color
        ..isAntiAlias = true,
    );
  }

  void _drawCenteredLabel(
    Canvas canvas,
    String text,
    Offset center,
    TextStyle style,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(
      canvas,
      Offset(center.dx - painter.width / 2, center.dy - painter.height / 2),
    );
  }

  @override
  bool shouldRepaint(covariant _StyledClockPainter old) =>
      old.style != style ||
      old.time.hour != time.hour ||
      old.time.minute != time.minute ||
      old.time.second != time.second ||
      old.dark != dark ||
      old.accent != accent ||
      old.paper != paper;
}

/// Editorial / poster-style motto display supporting mixed vertical +
/// horizontal, horizontal, and vertical layouts, automatically adapting to
/// any pasted 1–3 phrase quote.
class ArtisticMottoDisplay extends StatelessWidget {
  const ArtisticMottoDisplay({
    super.key,
    required this.pref,
    required this.maxHeight,
    required this.maxWidth,
  });

  final HomeMottoPref pref;
  final double maxHeight;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final norm = pref.normalized();
    final paper = PaperPalette.of(context);
    final phrases = norm.phrases;
    final primaryIdx = norm.primaryIndex;

    final primaryColor = paper.ink.withValues(alpha: norm.inkOpacity);
    final secondaryColor = paper.inkMuted.withValues(
      alpha: (norm.inkOpacity * 0.90).clamp(0.35, 0.95),
    );
    final primaryWeight = HomeMottoPref.weightFromInt(norm.primaryWeight);
    final secondaryWeight = HomeMottoPref.weightFromInt(norm.secondaryWeight);

    TextStyle styleFor(
      int index, {
      double? overrideSize,
      double? letterSpacing,
      double height = 1.2,
    }) {
      final isPrimary = index == primaryIdx;
      final chars = phrases[index].characters.length;
      final autoScale = chars > 14 ? 0.80 : (chars > 9 ? 0.90 : 1.0);
      final fontSize =
          (overrideSize ??
              (isPrimary ? 24.5 * norm.scale : 14.2 * norm.scale)) *
          autoScale;
      return HomeMottoPref.resolveTextStyle(
        fontStyle: norm.fontStyle,
        fontSize: fontSize,
        color: isPrimary ? primaryColor : secondaryColor,
        fontWeight: isPrimary ? primaryWeight : secondaryWeight,
        letterSpacing: letterSpacing ?? (isPrimary ? 1.5 : 1.0),
        height: height,
      );
    }

    Widget buildBody() {
      switch (norm.layout) {
        case 'horizontal':
          return _buildHorizontalLayout(norm, phrases, styleFor);
        case 'vertical':
          return _buildVerticalLayout(norm, phrases, styleFor);
        case 'mixed':
        default:
          return _buildMixedLayout(norm, phrases, styleFor);
      }
    }

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: math.max(60.0, maxWidth),
        maxHeight: math.max(40.0, maxHeight),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: buildBody(),
      ),
    );
  }

  Widget _buildMixedLayout(
    HomeMottoPref norm,
    List<String> phrases,
    TextStyle Function(
      int index, {
      double? overrideSize,
      double? letterSpacing,
      double height,
    })
    styleFor,
  ) {
    if (phrases.length == 1) {
      return Text(
        phrases[0],
        maxLines: 1,
        style: styleFor(0, overrideSize: 25.0 * norm.scale),
      );
    }

    // If phrase[0] is long (> 7 chars), a vertical column gets too cramped;
    // gracefully fall back to staggered horizontal so pasted long quotes look crisp.
    if (phrases[0].characters.length > 7) {
      return _buildHorizontalLayout(norm, phrases, styleFor);
    }

    final scatter = norm.scatter;
    final leadIsPrimary = norm.primaryIndex == 0;
    final leadStyle = styleFor(
      0,
      overrideSize: leadIsPrimary
          ? 19.2 * norm.scale
          : 13.6 * norm.scale,
      letterSpacing: 0.0,
      height: 1.06,
    );

    final colGap = 11.0 + 4.5 * scatter;
    final leadTopOffset = leadIsPrimary ? 0.0 : (2.0 + 4.0 * scatter);

    if (phrases.length == 2) {
      final secondTopOffset = 4.0 + 9.0 * scatter;
      return Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.only(top: leadTopOffset),
            child: _VerticalPhrase(
              text: phrases[0],
              style: leadStyle,
              maxHeight: maxHeight,
            ),
          ),
          SizedBox(width: colGap),
          Padding(
            padding: EdgeInsets.only(top: secondTopOffset),
            child: Text(
              phrases[1],
              maxLines: 1,
              style: styleFor(1, overrideSize: 22.5 * norm.scale),
            ),
          ),
        ],
      );
    }

    final firstHorizontalPrimary = norm.primaryIndex == 1;
    final secondHorizontalPrimary = norm.primaryIndex == 2;
    final row1Indent = firstHorizontalPrimary ? 0.0 : (6.0 * scatter);
    final row2Indent = secondHorizontalPrimary
        ? (4.0 * scatter)
        : (16.0 + 22.0 * scatter);
    final lineGap = 4.0 + 3.5 * scatter;
    final rightBlockTopOffset = leadIsPrimary
        ? (6.0 + 6.0 * scatter)
        : (4.0 * scatter);

    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(top: leadTopOffset),
          child: _VerticalPhrase(
            text: phrases[0],
            style: leadStyle,
            maxHeight: maxHeight,
          ),
        ),
        SizedBox(width: colGap),
        Padding(
          padding: EdgeInsets.only(top: rightBlockTopOffset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.only(left: row1Indent),
                child: Text(
                  phrases[1],
                  maxLines: 1,
                  style: styleFor(
                    1,
                    overrideSize: leadIsPrimary ? 15.2 * norm.scale : null,
                  ),
                ),
              ),
              SizedBox(height: lineGap),
              Padding(
                padding: EdgeInsets.only(left: row2Indent),
                child: Text(
                  phrases[2],
                  maxLines: 1,
                  style: styleFor(
                    2,
                    overrideSize: leadIsPrimary ? 13.8 * norm.scale : null,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildHorizontalLayout(
    HomeMottoPref norm,
    List<String> phrases,
    TextStyle Function(
      int index, {
      double? overrideSize,
      double? letterSpacing,
      double height,
    })
    styleFor,
  ) {
    final scatter = norm.scatter;
    final primaryIdx = norm.primaryIndex;
    final children = <Widget>[];
    for (var i = 0; i < phrases.length; i++) {
      final isPrimary = i == primaryIdx;
      final indent = isPrimary
          ? (i == 0 ? 0.0 : 8.0 * scatter)
          : switch (i) {
              0 => 2.0 * scatter,
              1 => 14.0 + 16.0 * scatter,
              _ => 24.0 + 22.0 * scatter,
            };
      if (i > 0) {
        children.add(SizedBox(height: 3.5 + 3.0 * scatter));
      }
      children.add(
        Padding(
          padding: EdgeInsets.only(left: indent),
          child: Text(phrases[i], maxLines: 1, style: styleFor(i)),
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Widget _buildVerticalLayout(
    HomeMottoPref norm,
    List<String> phrases,
    TextStyle Function(
      int index, {
      double? overrideSize,
      double? letterSpacing,
      double height,
    })
    styleFor,
  ) {
    final scatter = norm.scatter;
    final primaryIdx = norm.primaryIndex;
    final cols = <Widget>[];
    for (var i = 0; i < phrases.length; i++) {
      final isPrimary = i == primaryIdx;
      final topDrop = switch (i) {
        0 => 0.0,
        1 => isPrimary ? (3.0 + 4.0 * scatter) : (6.0 + 7.0 * scatter),
        _ => isPrimary ? (5.0 + 6.0 * scatter) : (10.0 + 10.0 * scatter),
      };
      if (i > 0) {
        cols.add(SizedBox(width: 13.0 + 4.0 * scatter));
      }
      cols.add(
        Padding(
          padding: EdgeInsets.only(top: topDrop),
          child: _VerticalPhrase(
            text: phrases[i],
            style: styleFor(
              i,
              overrideSize: isPrimary
                  ? 20.4 * norm.scale
                  : 14.8 * norm.scale,
              letterSpacing: 0.0,
              height: 1.06,
            ),
            maxHeight: math.max(32.0, maxHeight - topDrop),
          ),
        ),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: cols,
    );
  }
}

class _VerticalPhrase extends StatelessWidget {
  const _VerticalPhrase({
    required this.text,
    required this.style,
    required this.maxHeight,
  });

  final String text;
  final TextStyle style;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final chars = text.characters.toList();
    if (chars.isEmpty) return const SizedBox.shrink();
    return Semantics(
      label: text,
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: math.max(24.0, maxHeight)),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.topCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final ch in chars) Text(ch, style: style),
            ],
          ),
        ),
      ),
    );
  }
}
