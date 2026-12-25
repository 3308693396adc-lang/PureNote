import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import 'app_theme.dart';

/// Rendering policy stored in the theme so surfaces respect light/full/reduced
/// preferences without altering user data.
@immutable
class GlassStyle extends ThemeExtension<GlassStyle> {
  const GlassStyle({this.mode = 'light'});

  final String mode;

  @override
  GlassStyle copyWith({String? mode}) => GlassStyle(mode: mode ?? this.mode);

  @override
  GlassStyle lerp(ThemeExtension<GlassStyle>? other, double t) =>
      t < .5 || other is! GlassStyle ? this : other;
}

ui.ImageFilter _studioOpticalFilter({required double sigma}) {
  return ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma);
}

/// Shared spring physics parameters for composed, responsive liquid-glass motion.
abstract final class LiquidSpring {
  static const snappy = SpringDescription(
    mass: 1.0,
    stiffness: 420.0,
    damping: 36.0,
  );
  static const bouncy = SpringDescription(
    mass: 1.0,
    stiffness: 340.0,
    damping: 30.5,
  );
  static const drawer = SpringDescription(
    mass: 1.0,
    stiffness: 320.0,
    damping: 33.0,
  );
  static const gentle = SpringDescription(
    mass: 1.0,
    stiffness: 280.0,
    damping: 31.0,
  );
}

/// Shared smooth curves for implicit transitions.
abstract final class LiquidCurves {
  /// Subtle restrained settle curve without jarring bounce.
  static const Curve springSettle = Cubic(0.22, 1.03, 0.36, 1.0);

  /// Responsive smooth deceleration without excessive bounce.
  static const Curve liquidEase = Cubic(0.18, 0.94, 0.32, 1.0);
}

/// Lightweight tactile wrapper that compresses subtly on pointer down and
/// settles crisply with composed spring physics on release. Zero idle tickers.
class SpringPressScale extends StatefulWidget {
  const SpringPressScale({
    super.key,
    required this.child,
    this.pressedScale = 0.97,
    this.enabled = true,
    this.haptic = false,
  });

  final Widget child;
  final double pressedScale;
  final bool enabled;
  final bool haptic;

  @override
  State<SpringPressScale> createState() => _SpringPressScaleState();
}

class _SpringPressScaleState extends State<SpringPressScale>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  var _pressed = false;
  Offset? _origin;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController.unbounded(vsync: this, value: 1.0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _press(PointerDownEvent e) {
    if (!widget.enabled) return;
    _pressed = true;
    _origin = e.localPosition;
    if (widget.haptic) HapticFeedback.selectionClick();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = widget.pressedScale;
      return;
    }
    _controller.animateTo(
      widget.pressedScale,
      duration: const Duration(milliseconds: 80),
      curve: Curves.easeOutCubic,
    );
  }

  void _move(PointerMoveEvent e) {
    if (!_pressed || _origin == null) return;
    if ((e.localPosition - _origin!).distance > 14.0) {
      _release();
    }
  }

  void _release() {
    if (!_pressed) return;
    _pressed = false;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1.0;
      return;
    }
    _controller.animateWith(
      SpringSimulation(LiquidSpring.snappy, _controller.value, 1.0, 0.0),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _press,
      onPointerMove: _move,
      onPointerUp: (_) => _release(),
      onPointerCancel: (_) => _release(),
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final s = _controller.value.clamp(0.92, 1.015);
          return Transform.scale(scale: s, child: child);
        },
        child: widget.child,
      ),
    );
  }
}

/// Paints a refined optical water-drop crystalline rim:
/// - For primary colored buttons (`isPrimary: true`): zero harsh white outer
///   outline; only a whisper-soft top-edge specular sheen matching PureCloud.
/// - For glass pills/cards: a single hairline theme-tinted refraction rim
///   without double-stacked thick white borders.
class WaterDropRimPainter extends CustomPainter {
  const WaterDropRimPainter({
    required this.shape,
    required this.dark,
    this.hovered = false,
    this.accent,
    this.refractColor,
    this.isPrimary = false,
  });

  final OutlinedBorder shape;
  final bool dark;
  final bool hovered;
  final Color? accent;
  final Color? refractColor;
  final bool isPrimary;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;

    if (isPrimary) {
      // Colored primary actions never draw an opaque white outer ring; only an
      // ultra-subtle top crescent sheen that fades seamlessly into the fill.
      final path = shape.getOuterPath(rect.deflate(0.5));
      final sheenShader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        stops: const [0.0, 0.34, 1.0],
        colors: [
          Colors.white.withValues(alpha: dark ? 0.20 : 0.24),
          Colors.white.withValues(alpha: 0.04),
          Colors.white.withValues(alpha: 0.0),
        ],
      ).createShader(rect);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.75
          ..isAntiAlias = true
          ..shader = sheenShader,
      );
      return;
    }

    final baseRefract =
        refractColor ?? (dark ? const Color(0xFF74A8FF) : const Color(0xFFB6D2FC));
    final topColor = dark
        ? Colors.white.withValues(alpha: hovered ? 0.18 : 0.11)
        : Color.lerp(Colors.white, baseRefract, 0.35)!
            .withValues(alpha: hovered ? 0.44 : 0.30);
    final midColor = dark
        ? baseRefract.withValues(alpha: hovered ? 0.10 : 0.05)
        : baseRefract.withValues(alpha: hovered ? 0.18 : 0.12);
    final bottomColor = hovered && accent != null
        ? accent!.withValues(alpha: dark ? 0.28 : 0.24)
        : baseRefract.withValues(alpha: dark ? 0.14 : 0.18);

    // Single hairline refraction rim — crisp glass definition with zero white glare.
    final outerPath = shape.getOuterPath(rect.deflate(0.45));
    final rimShader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      stops: const [0.0, 0.45, 1.0],
      colors: [topColor, midColor, bottomColor],
    ).createShader(rect);
    canvas.drawPath(
      outerPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.85
        ..isAntiAlias = true
        ..shader = rimShader,
    );
  }

  @override
  bool shouldRepaint(covariant WaterDropRimPainter old) =>
      old.dark != dark ||
      old.shape != shape ||
      old.hovered != hovered ||
      old.accent != accent ||
      old.refractColor != refractColor ||
      old.isPrimary != isPrimary;
}

class _LiquidSpecularRimPainter extends WaterDropRimPainter {
  const _LiquidSpecularRimPainter({
    required super.shape,
    required super.dark,
    super.refractColor,
  });
}

/// PureCloud v5 optical surface tiers mirroring `PureCloud/src/styles/index.css`:
/// - `stage`: `.cg-floating-stage` translucent desktop floating workspace stage
/// - `surface`: `.liquid-surface` outer convex container for card grids & lists
/// - `elevated`: `.liquid-glass-elevated` high-clarity popover / AI panel / modal
/// - `flatCard`: `.cg-video-flat-card` inner flat-inset crystalline card ("外凸内平")
enum PureCloudOpticalTier { stage, surface, elevated, flatCard }

/// Paints PureCloud's signature borderless water-drop optical rim:
/// - Zero harsh 4-sided outline (`border: 0` in CSS)
/// - Luminous crescent top specular sheen (`inset 0 1.5px 0 --cg-specular-top`)
/// - Whisper-soft bottom theme refraction edge (`inset 0 -1px 0 --cg-refract-bottom`)
class _PureCloudInsetOpticalPainter extends CustomPainter {
  const _PureCloudInsetOpticalPainter({
    required this.radius,
    required this.dark,
    required this.refractRgb,
    required this.tier,
    this.hovered = false,
    this.accent,
  });

  final double radius;
  final bool dark;
  final Color refractRgb;
  final PureCloudOpticalTier tier;
  final bool hovered;
  final Color? accent;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(
      rect.deflate(0.6),
      Radius.circular(math.max(0.0, radius - 0.6)),
    );

    final topAlpha = switch (tier) {
      PureCloudOpticalTier.flatCard => dark ? 0.14 : 0.88,
      PureCloudOpticalTier.stage => dark ? 0.16 : 0.90,
      PureCloudOpticalTier.surface => dark ? 0.16 : 0.94,
      PureCloudOpticalTier.elevated => dark ? 0.18 : 0.96,
    };
    final bottomAlpha = switch (tier) {
      PureCloudOpticalTier.flatCard => dark ? 0.12 : 0.34,
      PureCloudOpticalTier.stage => dark ? 0.14 : 0.36,
      PureCloudOpticalTier.surface => dark ? 0.15 : 0.42,
      PureCloudOpticalTier.elevated => dark ? 0.16 : 0.46,
    };

    final rimColorTop = Colors.white.withValues(alpha: topAlpha);
    final rimColorMid = Colors.white.withValues(alpha: dark ? 0.03 : 0.08);
    final rimColorBottom = hovered && accent != null
        ? accent!.withValues(alpha: dark ? 0.28 : 0.24)
        : refractRgb.withValues(alpha: bottomAlpha);

    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = tier == PureCloudOpticalTier.flatCard ? 1.0 : 1.25
      ..isAntiAlias = true
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        stops: const [0.0, 0.26, 0.74, 1.0],
        colors: [rimColorTop, rimColorMid, rimColorMid, rimColorBottom],
      ).createShader(rect);

    canvas.drawRRect(rrect, rimPaint);
  }

  @override
  bool shouldRepaint(covariant _PureCloudInsetOpticalPainter old) =>
      old.radius != radius ||
      old.dark != dark ||
      old.refractRgb != refractRgb ||
      old.tier != tier ||
      old.hovered != hovered ||
      old.accent != accent;
}

/// PureCloud-aligned borderless water-drop micro-crystal surface.
/// Eliminates nested hard `Border.all` outlines while preserving crisp depth,
/// top specular crescent sheen, and theme-tinted diffused shadows at 120Hz+.
class PureCloudOpticalSurface extends StatelessWidget {
  const PureCloudOpticalSurface({
    super.key,
    required this.child,
    this.radius = 22.0,
    this.tier = PureCloudOpticalTier.surface,
    this.elevated = false,
    this.hovered = false,
    this.padding,
    this.clipBehavior = Clip.antiAlias,
  });

  final Widget child;
  final double radius;
  final PureCloudOpticalTier tier;
  final bool elevated;
  final bool hovered;
  final EdgeInsetsGeometry? padding;
  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final effectiveTier = elevated ? PureCloudOpticalTier.elevated : tier;
    final borderRadius = BorderRadius.circular(radius);

    final List<Color> gradientColors;
    final List<BoxShadow> shadows;

    switch (effectiveTier) {
      case PureCloudOpticalTier.stage:
        gradientColors = [
          tokens.surfacePanelTopSolid.withValues(alpha: dark ? 0.82 : 0.68),
          tokens.surfacePanelBottomSolid.withValues(alpha: dark ? 0.76 : 0.56),
        ];
        shadows = paper.waterDropCardShadows;
      case PureCloudOpticalTier.surface:
        gradientColors = [
          tokens.surfacePanelTopSolid.withValues(alpha: dark ? 0.84 : 0.90),
          tokens.surfacePanelBottomSolid.withValues(alpha: dark ? 0.78 : 0.83),
        ];
        shadows = paper.waterDropCardShadows;
      case PureCloudOpticalTier.elevated:
        gradientColors = [
          tokens.surfaceElevatedTopSolid.withValues(alpha: dark ? 0.98 : 0.985),
          tokens.surfaceElevatedBottomSolid.withValues(
            alpha: dark ? 0.96 : 0.965,
          ),
        ];
        shadows = paper.floatingShadows;
      case PureCloudOpticalTier.flatCard:
        final top = dark
            ? (hovered
                  ? tokens.surfacePillTop.withValues(alpha: 0.86)
                  : tokens.surfaceCardTopSolid.withValues(alpha: 0.68))
            : (hovered
                  ? tokens.surfaceCardTopSolid.withValues(alpha: 0.95)
                  : tokens.surfaceCardTopSolid.withValues(alpha: 0.76));
        final bottom = dark
            ? (hovered
                  ? tokens.surfaceCardTopSolid.withValues(alpha: 0.78)
                  : tokens.surfaceCardBottomSolid.withValues(alpha: 0.60))
            : (hovered
                  ? tokens.surfaceCardBottomSolid.withValues(alpha: 0.90)
                  : tokens.surfaceCardBottomSolid.withValues(alpha: 0.70));
        gradientColors = [top, bottom];
        shadows = [
          BoxShadow(
            color: (dark ? Colors.black : tokens.shadowRgb).withValues(
              alpha: dark ? (hovered ? 0.36 : 0.28) : (hovered ? 0.12 : 0.08),
            ),
            blurRadius: hovered ? 12 : 8,
            spreadRadius: -2,
            offset: Offset(0, hovered ? 4 : 2),
          ),
        ];
    }

    Widget content = child;
    if (padding != null) {
      content = Padding(padding: padding!, child: content);
    }

    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: gradientColors,
          ),
          boxShadow: shadows,
        ),
        child: CustomPaint(
          foregroundPainter: _PureCloudInsetOpticalPainter(
            radius: radius,
            dark: dark,
            refractRgb: tokens.refractRgb,
            tier: effectiveTier,
            hovered: hovered,
            accent: tokens.accent,
          ),
          child: ClipRRect(
            borderRadius: borderRadius,
            clipBehavior: clipBehavior,
            child: Material(type: MaterialType.transparency, child: content),
          ),
        ),
      ),
    );
  }
}

/// Clean porcelain-white floating optical surface for drawers, sheets, menus,
/// modals and floating pods. Delivers a crisp, high-opacity luminous white
/// surface kissed with an ultra-subtle cool-mist top sheen, hairline cool
/// border and soft layered indigo-slate shadows — eliminating muddy frosted blur.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.radius = 20,
    this.padding,
    this.enabled = true,
    this.elevation = 1.0,
    this.tintColor,
    this.hovered = false,
    this.crispSurface = false,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final bool enabled;
  final double elevation;
  final Color? tintColor;
  final bool hovered;

  /// When true, renders a 100% crisp high-opacity floating menu/panel surface
  /// with zero BackdropFilter blur so drawers and menus never feel hazy or muddy.
  final bool crispSurface;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final mode = theme.extension<GlassStyle>()?.mode ?? 'light';
    final full = mode == 'full';
    // Per Pure Series Spec §5: standard cards (`LiquidCard`/`CloudGlassPanel`)
    // and crisp menus/drawers (`crispSurface: true`) keep `sigma = 0`, while
    // translucent overlays (`crispSurface: false`) cap blur strictly `<= 6.0`
    // (3.5 in light mode, 6.0 in full mode) and turn off in reduced motion.
    final reduced =
        crispSurface ||
        !enabled ||
        mode == 'reduced' ||
        MediaQuery.disableAnimationsOf(context);
    final dark = theme.brightness == Brightness.dark;
    final accent = tintColor ?? scheme.primary;

    final topAlpha = crispSurface
        ? (dark ? 0.98 : 0.985)
        : reduced
        ? (dark ? 0.86 : 0.94)
        : (dark ? 0.84 : 0.92);
    final bottomAlpha = crispSurface
        ? (dark ? 0.96 : 0.965)
        : reduced
        ? (dark ? 0.80 : 0.88)
        : (dark ? 0.78 : 0.86);

    final baseTop = crispSurface
        ? tokens.surfaceElevatedTopSolid
        : tokens.surfaceCardTopSolid;
    final baseBottom = crispSurface
        ? tokens.surfaceElevatedBottomSolid
        : tokens.surfaceCardBottomSolid;
    final baseMid = Color.lerp(baseTop, baseBottom, 0.42)!;

    final topColor = Color.alphaBlend(
      hovered
          ? accent.withValues(alpha: dark ? 0.08 : 0.03)
          : Colors.transparent,
      baseTop.withValues(alpha: topAlpha),
    );
    final midColor = baseMid.withValues(alpha: (topAlpha + bottomAlpha) * 0.5);
    final bottomColor = Color.alphaBlend(
      hovered
          ? accent.withValues(alpha: dark ? 0.04 : 0.015)
          : Colors.transparent,
      baseBottom.withValues(alpha: bottomAlpha),
    );

    final borderShape = radius > 0.5
        ? squircleShape(radius)
        : const RoundedRectangleBorder();

    final outerStrokeShape = radius > 0.5
        ? squircleShape(radius)
        : const RoundedRectangleBorder();

    final clampedElev = elevation.clamp(0.4, 1.8);
    final shadows = radius > 0.5 && elevation > 0
        ? (crispSurface
              ? paper.floatingShadows
              : <BoxShadow>[
                  BoxShadow(
                    color: (dark ? Colors.black : tokens.shadowRgb)
                        .withValues(
                          alpha: (dark ? 0.48 : 0.16) * clampedElev,
                        ),
                    blurRadius: 28 * elevation.clamp(0.65, 1.4),
                    spreadRadius: -4,
                    offset: Offset(0, 12 * elevation.clamp(0.65, 1.4)),
                  ),
                  if (!dark)
                    BoxShadow(
                      color: tokens.shadowRgb.withValues(alpha: 0.09),
                      blurRadius: 10,
                      spreadRadius: -2,
                      offset: const Offset(0, 4),
                    ),
                ])
        : null;

    Widget body = DecoratedBox(
      decoration: ShapeDecoration(
        shape: borderShape,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0.0, 0.28, 1.0],
          colors: [topColor, midColor, bottomColor],
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Padding(padding: padding ?? EdgeInsets.zero, child: child),
      ),
    );

    if (radius > 0.5) {
      body = CustomPaint(
        foregroundPainter: _LiquidSpecularRimPainter(
          shape: borderShape,
          dark: dark,
          refractColor: tokens.refractRgb,
        ),
        child: body,
      );
    }

    if (reduced) {
      if (shadows == null) return body;
      return DecoratedBox(
        decoration: ShapeDecoration(
          shape: outerStrokeShape,
          shadows: shadows,
        ),
        child: ClipPath(
          clipper: ShapeBorderClipper(shape: borderShape),
          child: body,
        ),
      );
    }

    final sigma = full ? 6.0 : 3.5;
    final clipped = radius > 0.5
        ? ClipPath(
            clipper: ShapeBorderClipper(shape: borderShape),
            child: BackdropFilter(
              filter: _studioOpticalFilter(sigma: sigma),
              child: body,
            ),
          )
        : BackdropFilter(
            filter: _studioOpticalFilter(sigma: sigma),
            child: body,
          );
    if (shadows == null) return clipped;
    return DecoratedBox(
      decoration: ShapeDecoration(shape: outerStrokeShape, shadows: shadows),
      child: clipped,
    );
  }
}

/// Floating clean white capsule container.
/// Retains a single subtle BackdropFilter when enabled for 120Hz fluidity.
class LiquidDock extends StatelessWidget {
  const LiquidDock({
    super.key,
    required this.child,
    this.reduced = false,
    this.padding = EdgeInsets.zero,
  });

  final Widget child;
  final bool reduced;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final mode = theme.extension<GlassStyle>()?.mode ?? 'light';
    final effectiveReduced =
        reduced || mode == 'reduced' || MediaQuery.disableAnimationsOf(context);
    final full = mode == 'full' && !effectiveReduced;
    final radius = BorderRadius.circular(999);

    final fillColor = effectiveReduced
        ? paper.menuSurface
        : paper.menuSurface.withValues(alpha: dark ? 0.94 : 0.96);
    final borderColor = paper.menuBorder;

    final surface = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        color: fillColor,
        border: Border.all(color: borderColor, width: 1.0),
      ),
      child: padding == EdgeInsets.zero
          ? child
          : Padding(padding: padding, child: child),
    );

    final outerDecoration = BoxDecoration(
      borderRadius: radius,
      border: Border.all(
        color: dark
            ? Colors.black.withValues(alpha: 0.30)
            : paper.tokens.shadowRgb.withValues(alpha: 0.08),
        width: 0.6,
      ),
      boxShadow: dark
          ? [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.48),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
            ]
          : [
              BoxShadow(
                color: paper.tokens.shadowRgb.withValues(alpha: 0.14),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
              BoxShadow(
                color: paper.tokens.shadowRgb.withValues(alpha: 0.07),
                blurRadius: 4,
                offset: const Offset(0, 1.5),
              ),
            ],
    );

    if (effectiveReduced) {
      return RepaintBoundary(
        child: DecoratedBox(
          decoration: outerDecoration,
          child: ClipRRect(borderRadius: radius, child: surface),
        ),
      );
    }
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: outerDecoration,
        child: ClipRRect(
          borderRadius: radius,
          child: BackdropFilter(
            filter: _studioOpticalFilter(sigma: full ? 6.0 : 3.5),
            child: surface,
          ),
        ),
      ),
    );
  }
}

/// Crisp tactile pill for toggles, filters, and toolbar modes.
class LiquidDropletPill extends StatelessWidget {
  const LiquidDropletPill({
    super.key,
    required this.child,
    this.selected = false,
    this.radius = 999,
    this.padding = const EdgeInsets.symmetric(horizontal: 13, vertical: 6.5),
    this.onTap,
    this.tint,
  });

  final Widget child;
  final bool selected;
  final double radius;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final accent = tint ?? scheme.primary;
    final effectiveRadius = radius >= 10 ? 999.0 : radius;
    final borderRadius = BorderRadius.circular(effectiveRadius);

    final fillGradient = selected
        ? LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: tint != null
                ? [
                    tint!.withValues(alpha: dark ? 0.26 : 0.16),
                    tint!.withValues(alpha: dark ? 0.18 : 0.10),
                  ]
                : [
                    paper.menuActiveFill,
                    paper.menuActiveFill.withValues(alpha: 0.92),
                  ],
          )
        : LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [paper.surfacePillWhiteTop, paper.surfacePillWhiteBottom],
          );
    final borderColor = selected
        ? (tint != null
              ? tint!.withValues(alpha: dark ? 0.44 : 0.30)
              : paper.menuActiveBorder)
        : paper.refractBottomColor;

    final content = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        gradient: fillGradient,
        border: Border.all(color: borderColor, width: 1.0),
        boxShadow: selected ? null : paper.waterDropPillShadows,
      ),
      child: Padding(padding: padding, child: child),
    );

    if (onTap == null) return content;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: borderRadius,
        splashColor: accent.withValues(alpha: 0.08),
        highlightColor: accent.withValues(alpha: 0.04),
        onTap: onTap,
        child: content,
      ),
    );
  }
}

/// Paints a crisp interactive anticipation rim glow anchored at the touch point
/// when pressed. Strictly zero strokes and zero repaints when idle.
class SquircleRimGlowPainter extends CustomPainter {
  const SquircleRimGlowPainter({
    required this.shape,
    required this.dark,
    required this.glowColor,
    required this.glowProgress,
    this.touchPosition,
    this.hovered = false,
  });

  final OutlinedBorder shape;
  final bool dark;
  final Color glowColor;
  final double glowProgress;
  final Offset? touchPosition;
  final bool hovered;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final g = glowProgress.clamp(0.0, 1.0);
    if (g <= 0.001) return;

    final rect = Offset.zero & size;
    final origin = touchPosition ?? rect.center;
    final radius = math.max(size.longestSide * 0.72, 96.0);

    canvas.save();
    canvas.clipPath(shape.getOuterPath(rect));

    final bloomPaint = Paint()
      ..shader = RadialGradient(
        colors: [
          glowColor.withValues(alpha: (dark ? 0.16 : 0.08) * g),
          glowColor.withValues(alpha: (dark ? 0.05 : 0.025) * g),
          glowColor.withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.50, 1.0],
      ).createShader(Rect.fromCircle(center: origin, radius: radius));
    canvas.drawRect(rect, bloomPaint);
    canvas.restore();

    final rimShader = RadialGradient(
      colors: [
        glowColor.withValues(alpha: (dark ? 0.48 : 0.32) * g),
        glowColor.withValues(alpha: (dark ? 0.16 : 0.10) * g),
        glowColor.withValues(alpha: 0.0),
      ],
      stops: const [0.0, 0.55, 1.0],
    ).createShader(Rect.fromCircle(center: origin, radius: radius * 1.15));

    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3
      ..shader = rimShader;
    canvas.drawPath(shape.getOuterPath(rect.deflate(0.7)), rimPaint);
  }

  @override
  bool shouldRepaint(covariant SquircleRimGlowPainter old) =>
      old.glowProgress != glowProgress ||
      (glowProgress > 0.001 &&
          (old.shape != shape ||
              old.dark != dark ||
              old.glowColor != glowColor ||
              old.touchPosition != touchPosition));
}

/// Precision Studio unified surface card.
/// Combines smooth squircle geometry, 1px hairline framing, whisper-soft
/// elevation, and spring compression when interactive.
/// Strictly zero BackdropFilter inside cards so 120Hz scrolling stays silky.
class LiquidCard extends StatefulWidget {
  const LiquidCard({
    super.key,
    required this.child,
    this.onTap,
    this.margin,
    this.padding,
    this.radius = RecordingStyle.cardRadius,
    this.elevation = 0.5,
    this.tintColor,
  });

  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry? margin;
  final EdgeInsetsGeometry? padding;
  final double radius;
  final double elevation;
  final Color? tintColor;

  @override
  State<LiquidCard> createState() => _LiquidCardState();
}

class _LiquidCardState extends State<LiquidCard> with TickerProviderStateMixin {
  static const _spring = LiquidSpring.snappy;

  late final AnimationController _scaleController;
  late final AnimationController _glowController;
  var _hovered = false;
  var _pressed = false;
  Offset? _pressOrigin;

  @override
  void initState() {
    super.initState();
    _scaleController = AnimationController.unbounded(vsync: this, value: 1.0);
    _glowController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 85),
      reverseDuration: const Duration(milliseconds: 200),
    );
  }

  @override
  void dispose() {
    _scaleController.dispose();
    _glowController.dispose();
    super.dispose();
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (widget.onTap == null) return;
    _pressed = true;
    _pressOrigin = event.localPosition;
    HapticFeedback.selectionClick();
    if (MediaQuery.disableAnimationsOf(context)) {
      _scaleController.value = 0.988;
      _glowController.value = 1.0;
      return;
    }
    _scaleController.animateTo(
      0.988,
      duration: const Duration(milliseconds: 85),
      curve: Curves.easeOutCubic,
    );
    _glowController.forward();
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (!_pressed || _pressOrigin == null) return;
    if ((event.localPosition - _pressOrigin!).distance > 12.0) {
      _releasePress();
    }
  }

  void _releasePress() {
    if (!_pressed) return;
    _pressed = false;
    if (MediaQuery.disableAnimationsOf(context)) {
      _scaleController.value = 1.0;
      _glowController.value = 0.0;
      return;
    }
    final sim = SpringSimulation(_spring, _scaleController.value, 1.0, 0.0);
    _scaleController.animateWith(sim);
    _glowController.reverse();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final accent = widget.tintColor ?? scheme.primary;
    final shape = squircleShape(widget.radius);

    final topColor = _hovered && widget.onTap != null
        ? Color.alphaBlend(
            accent.withValues(alpha: dark ? 0.08 : 0.025),
            paper.surfaceCardTop,
          )
        : paper.surfaceCardTop;
    final bottomColor = _hovered && widget.onTap != null
        ? Color.alphaBlend(
            accent.withValues(alpha: dark ? 0.05 : 0.015),
            paper.surfaceCardBottom,
          )
        : paper.surfaceCardBottom;

    final innerContent = Padding(
      padding: widget.padding ?? EdgeInsets.zero,
      child: widget.child,
    );

    final elevScale = widget.elevation <= 0.65 ? 1.0 : widget.elevation;

    Widget surface = AnimatedBuilder(
      animation: Listenable.merge([_scaleController, _glowController]),
      builder: (context, child) {
        final scale = _scaleController.value.clamp(0.97, 1.01);
        final cardVisual = CustomPaint(
          foregroundPainter: _glowController.value > 0.001
              ? SquircleRimGlowPainter(
                  shape: shape,
                  dark: dark,
                  glowColor: accent,
                  glowProgress: _glowController.value,
                  touchPosition: _pressOrigin,
                  hovered: _hovered,
                )
              : WaterDropRimPainter(
                  shape: shape,
                  dark: dark,
                  hovered: _hovered && widget.onTap != null,
                  accent: accent,
                  refractColor: paper.tokens.refractRgb,
                ),
          child: DecoratedBox(
            decoration: ShapeDecoration(
              shape: shape,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [topColor, bottomColor],
              ),
              shadows: widget.elevation <= 0
                  ? null
                  : [
                      BoxShadow(
                        color: (dark ? Colors.black : paper.tokens.shadowRgb)
                            .withValues(
                              alpha:
                                  (dark ? 0.44 : 0.15) *
                                  elevScale.clamp(0.6, 1.2) *
                                  (_hovered ? 1.25 : 1.0),
                            ),
                        blurRadius: _hovered ? 32 : 28,
                        spreadRadius: -4,
                        offset: Offset(0, _hovered ? 14 : 12),
                      ),
                      BoxShadow(
                        color: (dark
                                ? const Color(0xFF050A19)
                                : paper.tokens.shadowRgb)
                            .withValues(alpha: dark ? 0.35 : 0.08),
                        blurRadius: 10,
                        spreadRadius: -2,
                        offset: const Offset(0, 4),
                      ),
                    ],
            ),
            child: ClipPath(
              clipper: ShapeBorderClipper(shape: shape),
              child: child,
            ),
          ),
        );
        return Transform.scale(
          scale: widget.onTap == null ? 1.0 : scale,
          alignment: Alignment.center,
          child: cardVisual,
        );
      },
      child: Material(type: MaterialType.transparency, child: innerContent),
    );

    if (widget.onTap != null) {
      surface = Semantics(
        button: true,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _handlePointerDown,
          onPointerMove: _handlePointerMove,
          onPointerUp: (_) => _releasePress(),
          onPointerCancel: (_) => _releasePress(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: surface,
          ),
        ),
      );
    }

    final wrapped = RepaintBoundary(
      child: MouseRegion(
        cursor: widget.onTap != null
            ? SystemMouseCursors.click
            : MouseCursor.defer,
        onEnter: (_) {
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: surface,
      ),
    );
    if (widget.margin == null) return wrapped;
    return Padding(padding: widget.margin!, child: wrapped);
  }
}

/// Visual variants for [LiquidGlassButton].
enum LiquidGlassVariant {
  /// Translucent crystalline droplet pill with top specular crescent and theme refraction rim.
  glass,

  /// Luminous theme-accented primary liquid button with soft colored glow.
  primary,

  /// Soft theme-tinted crystal pill ideal for AI / highlighted utility actions.
  tinted,

  /// Minimal borderless button that lifts into a crystalline sheen on hover/active.
  ghost,

  /// Subtle error-tinted crystalline pill for destructive actions.
  danger,
}

/// High-craft dynamic liquid-crystal button with zero muddy Gaussian blur:
/// - Crystalline gradient fill + top specular sheen + full-perimeter [WaterDropRimPainter]
/// - Smooth GPU hover lift (`-0.75px`) with luminous border & glow expansion
/// - Real underdamped [SpringPressScale] press/rebound + touch-anchored [SquircleRimGlowPainter]
class LiquidGlassButton extends StatefulWidget {
  const LiquidGlassButton({
    super.key,
    required this.onPressed,
    this.icon,
    this.iconWidget,
    this.label,
    this.labelWidget,
    this.tooltip,
    this.variant = LiquidGlassVariant.glass,
    this.selected = false,
    this.height = 34.0,
    this.minWidth,
    this.iconSize = 16.5,
    this.fontSize = 13.0,
    this.radius = 999.0,
    this.padding,
    this.tintColor,
    this.pressedScale,
  });

  final VoidCallback? onPressed;
  final IconData? icon;
  final Widget? iconWidget;
  final String? label;
  final Widget? labelWidget;
  final String? tooltip;
  final LiquidGlassVariant variant;
  final bool selected;
  final double height;
  final double? minWidth;
  final double iconSize;
  final double fontSize;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final Color? tintColor;
  final double? pressedScale;

  @override
  State<LiquidGlassButton> createState() => _LiquidGlassButtonState();
}

class _LiquidGlassButtonState extends State<LiquidGlassButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _glowController;
  var _hovered = false;
  var _pressed = false;
  Offset? _pressOrigin;

  @override
  void initState() {
    super.initState();
    _glowController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 90),
      reverseDuration: const Duration(milliseconds: 220),
    );
  }

  @override
  void dispose() {
    _glowController.dispose();
    super.dispose();
  }

  void _onDown(PointerDownEvent e) {
    if (widget.onPressed == null) return;
    _pressed = true;
    _pressOrigin = e.localPosition;
    if (!MediaQuery.disableAnimationsOf(context)) {
      _glowController.forward();
    }
  }

  void _onUp() {
    if (!_pressed) return;
    _pressed = false;
    if (!MediaQuery.disableAnimationsOf(context)) {
      _glowController.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final enabled = widget.onPressed != null;
    final hasLabel =
        (widget.label != null && widget.label!.isNotEmpty) ||
        widget.labelWidget != null;
    final circle = !hasLabel && widget.radius >= 900;
    final accent = widget.tintColor ?? tokens.accent;
    final accentText = widget.tintColor ?? tokens.accentText;
    final effectiveRadius = widget.radius >= 900 ? 999.0 : widget.radius;
    final borderRadius = BorderRadius.circular(effectiveRadius);
    final rimShape = RoundedRectangleBorder(borderRadius: borderRadius);

    late final Color fg;
    late final Gradient? gradient;
    late final List<BoxShadow> shadows;
    var paintRim = true;
    Color rimRefract = tokens.refractRgb;
    Color glowAccent = accent;

    switch (widget.variant) {
      case LiquidGlassVariant.primary:
        final top = Color.lerp(accent, Colors.white, dark ? 0.16 : 0.22)!;
        final mid = accent;
        final bottom = Color.lerp(
          accent,
          dark ? Colors.black : const Color(0xFF0B101B),
          _hovered && enabled ? 0.04 : 0.10,
        )!;
        fg = widget.tintColor != null ? Colors.white : tokens.onAccent;
        gradient = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const [0.0, 0.48, 1.0],
          colors: [top, mid, bottom],
        );
        rimRefract = Color.lerp(accent, Colors.white, 0.45)!;
        shadows = enabled
            ? [
                BoxShadow(
                  color: accent.withValues(alpha: _hovered ? 0.36 : 0.24),
                  blurRadius: _hovered ? 18 : 13,
                  spreadRadius: -3,
                  offset: Offset(0, _hovered ? 6 : 4),
                ),
                BoxShadow(
                  color: accent.withValues(alpha: 0.14),
                  blurRadius: 4,
                  offset: const Offset(0, 1.5),
                ),
              ]
            : const [];
      case LiquidGlassVariant.tinted:
        fg = accentText;
        final topAlpha = dark ? (_hovered ? 0.30 : 0.22) : (_hovered ? 0.20 : 0.14);
        final botAlpha = dark ? (_hovered ? 0.18 : 0.12) : (_hovered ? 0.11 : 0.07);
        gradient = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(
              accent.withValues(alpha: topAlpha),
              paper.surfacePillWhiteTop,
            ),
            Color.alphaBlend(
              accent.withValues(alpha: botAlpha),
              paper.surfacePillWhiteBottom,
            ),
          ],
        );
        rimRefract = accent.withValues(alpha: dark ? 0.55 : 0.48);
        shadows = enabled
            ? [
                BoxShadow(
                  color: accent.withValues(alpha: _hovered ? 0.22 : 0.12),
                  blurRadius: _hovered ? 16 : 11,
                  spreadRadius: -3,
                  offset: Offset(0, _hovered ? 5 : 3),
                ),
              ]
            : const [];
      case LiquidGlassVariant.danger:
        final err = scheme.error;
        glowAccent = err;
        fg = err;
        gradient = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(
              err.withValues(alpha: dark ? (_hovered ? 0.24 : 0.16) : (_hovered ? 0.14 : 0.08)),
              paper.surfacePillWhiteTop,
            ),
            Color.alphaBlend(
              err.withValues(alpha: dark ? 0.10 : 0.04),
              paper.surfacePillWhiteBottom,
            ),
          ],
        );
        rimRefract = err.withValues(alpha: dark ? 0.42 : 0.32);
        shadows = enabled ? paper.waterDropPillShadows : const [];
      case LiquidGlassVariant.ghost:
        final active = widget.selected;
        fg = active
            ? accentText
            : (_hovered ? paper.ink : paper.inkMuted);
        paintRim = active || _hovered;
        if (active) {
          gradient = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.alphaBlend(
                accent.withValues(alpha: dark ? 0.24 : 0.15),
                paper.surfacePillWhiteTop,
              ),
              Color.alphaBlend(
                accent.withValues(alpha: dark ? 0.14 : 0.08),
                paper.surfacePillWhiteBottom,
              ),
            ],
          );
          rimRefract = accent.withValues(alpha: dark ? 0.45 : 0.36);
          shadows = [
            BoxShadow(
              color: accent.withValues(alpha: dark ? 0.18 : 0.10),
              blurRadius: 10,
              spreadRadius: -3,
              offset: const Offset(0, 3),
            ),
          ];
        } else if (_hovered && enabled) {
          gradient = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              paper.surfacePillWhiteTop.withValues(alpha: dark ? 0.86 : 0.94),
              paper.surfacePillWhiteBottom.withValues(alpha: dark ? 0.72 : 0.84),
            ],
          );
          shadows = paper.waterDropPillShadows;
        } else {
          gradient = null;
          shadows = const [];
        }
      case LiquidGlassVariant.glass:
        final active = widget.selected;
        fg = active
            ? accentText
            : (_hovered ? paper.ink : paper.ink.withValues(alpha: 0.84));
        if (active) {
          gradient = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.lerp(tokens.selectedFill, Colors.white, dark ? 0.06 : 0.44)!,
              tokens.selectedFill,
            ],
          );
          rimRefract = accent.withValues(alpha: dark ? 0.50 : 0.42);
        } else {
          final top = _hovered
              ? Color.lerp(paper.surfacePillWhiteTop, Colors.white, dark ? 0.10 : 0.48)!
              : paper.surfacePillWhiteTop;
          final bottom = _hovered
              ? Color.lerp(paper.surfacePillWhiteBottom, paper.surfacePillWhiteTop, 0.50)!
              : paper.surfacePillWhiteBottom;
          gradient = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [top, bottom],
          );
        }
        shadows = enabled
            ? (_hovered
                  ? [
                      BoxShadow(
                        color: (dark ? Colors.black : tokens.shadowRgb)
                            .withValues(alpha: dark ? 0.46 : 0.15),
                        blurRadius: 16,
                        spreadRadius: -3,
                        offset: const Offset(0, 5),
                      ),
                      BoxShadow(
                        color: accent.withValues(alpha: dark ? 0.14 : 0.08),
                        blurRadius: 8,
                        spreadRadius: -2,
                        offset: const Offset(0, 2),
                      ),
                    ]
                  : paper.waterDropPillShadows)
            : const [];
    }

    final effectiveFg = enabled ? fg : fg.withValues(alpha: 0.42);
    final leading =
        widget.iconWidget ??
        (widget.icon != null
            ? Icon(widget.icon, size: widget.iconSize, color: effectiveFg)
            : null);

    final innerContent = AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOutCubic,
      constraints: BoxConstraints(
        minWidth: widget.minWidth ?? widget.height,
        minHeight: widget.height,
        maxHeight: widget.height,
      ),
      padding:
          widget.padding ??
          (circle
              ? EdgeInsets.zero
              : EdgeInsets.symmetric(horizontal: hasLabel ? 13 : 8)),
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        gradient: gradient,
        boxShadow: shadows,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (leading != null)
            IconTheme.merge(
              data: IconThemeData(color: effectiveFg, size: widget.iconSize),
              child: leading,
            ),
          if (leading != null && hasLabel) const SizedBox(width: 6),
          if (widget.labelWidget != null)
            DefaultTextStyle.merge(
              style: TextStyle(
                color: effectiveFg,
                fontSize: widget.fontSize,
                fontWeight:
                    widget.variant == LiquidGlassVariant.primary || widget.selected
                        ? FontWeight.w600
                        : FontWeight.w500,
                height: 1.15,
              ),
              child: widget.labelWidget!,
            )
          else if (widget.label != null && widget.label!.isNotEmpty)
            Flexible(
              child: Text(
                widget.label!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: effectiveFg,
                  fontSize: widget.fontSize,
                  fontWeight:
                      widget.variant == LiquidGlassVariant.primary || widget.selected
                          ? FontWeight.w600
                          : FontWeight.w500,
                  height: 1.15,
                ),
              ),
            ),
        ],
      ),
    );

    Widget visual = AnimatedBuilder(
      animation: _glowController,
      builder: (context, child) {
        final hasGlow = _glowController.value > 0.001;
        if (!paintRim && !hasGlow) return child!;
        return CustomPaint(
          foregroundPainter: hasGlow
              ? SquircleRimGlowPainter(
                  shape: rimShape,
                  dark: dark,
                  glowColor: glowAccent,
                  glowProgress: _glowController.value,
                  touchPosition: _pressOrigin,
                  hovered: _hovered,
                )
              : WaterDropRimPainter(
                  shape: rimShape,
                  dark: dark,
                  hovered: _hovered && enabled,
                  accent: glowAccent,
                  refractColor: rimRefract,
                  isPrimary: widget.variant == LiquidGlassVariant.primary,
                ),
          child: child,
        );
      },
      child: innerContent,
    );

    if (enabled) {
      visual = AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOutCubic,
        transform: Matrix4.translationValues(0, _hovered && !_pressed ? -0.5 : 0, 0),
        child: visual,
      );
    }

    Widget interactive = RepaintBoundary(
      child: SpringPressScale(
        enabled: enabled,
        pressedScale: widget.pressedScale ?? (circle ? 0.945 : 0.972),
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _onDown,
          onPointerUp: (_) => _onUp(),
          onPointerCancel: (_) => _onUp(),
          child: MouseRegion(
            cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
            onEnter: (_) {
              if (!_hovered) setState(() => _hovered = true);
            },
            onExit: (_) {
              if (_hovered) setState(() => _hovered = false);
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onPressed,
              child: visual,
            ),
          ),
        ),
      ),
    );

    interactive = Semantics(
      button: true,
      enabled: enabled,
      selected: widget.selected,
      label: widget.label ?? widget.tooltip,
      child: interactive,
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      return Tooltip(message: widget.tooltip!, child: interactive);
    }
    return interactive;
  }
}

/// A crystalline grouped capsule pill (e.g., Top | Bottom jump bar) with a
/// unified optical specular rim and independent spring-press segments inside.
class LiquidGlassSegmentPill extends StatelessWidget {
  const LiquidGlassSegmentPill({
    super.key,
    required this.children,
    this.height = 32.0,
  });

  final List<Widget> children;
  final double height;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final borderRadius = BorderRadius.circular(999);
    final shape = RoundedRectangleBorder(borderRadius: borderRadius);

    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              paper.surfacePillWhiteTop,
              paper.surfacePillWhiteBottom,
            ],
          ),
          boxShadow: paper.waterDropPillShadows,
        ),
        child: CustomPaint(
          foregroundPainter: WaterDropRimPainter(
            shape: shape,
            dark: dark,
            refractColor: tokens.refractRgb,
          ),
          child: ClipRRect(
            borderRadius: borderRadius,
            child: SizedBox(
              height: height,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: children,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Interactive segment inside [LiquidGlassSegmentPill] with hover wash and
/// elastic spring press feedback.
class LiquidGlassSegmentItem extends StatefulWidget {
  const LiquidGlassSegmentItem({
    super.key,
    required this.onTap,
    required this.child,
    this.tooltip,
    this.padding = const EdgeInsets.symmetric(horizontal: 10),
  });

  final VoidCallback? onTap;
  final Widget child;
  final String? tooltip;
  final EdgeInsetsGeometry padding;

  @override
  State<LiquidGlassSegmentItem> createState() => _LiquidGlassSegmentItemState();
}

class _LiquidGlassSegmentItemState extends State<LiquidGlassSegmentItem> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final enabled = widget.onTap != null;

    Widget item = SpringPressScale(
      enabled: enabled,
      pressedScale: 0.96,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) {
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 130),
            curve: Curves.easeOutCubic,
            padding: widget.padding,
            alignment: Alignment.center,
            color: _hovered && enabled
                ? tokens.accent.withValues(alpha: dark ? 0.16 : 0.09)
                : Colors.transparent,
            child: DefaultTextStyle.merge(
              style: TextStyle(
                color: _hovered ? paper.ink : paper.inkMuted,
              ),
              child: IconTheme.merge(
                data: IconThemeData(
                  color: _hovered ? tokens.accentText : paper.inkMuted,
                ),
                child: widget.child,
              ),
            ),
          ),
        ),
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      return Tooltip(message: widget.tooltip!, child: item);
    }
    return item;
  }
}

/// Option descriptor for [LiquidSegmentedControl].
class LiquidSegmentOption<T> {
  const LiquidSegmentOption({
    required this.value,
    required this.label,
    this.icon,
    this.key,
  });

  final T value;
  final String label;
  final IconData? icon;
  final Key? key;
}

/// Optical recessed liquid-glass segmented switch with a physics-spring
/// gliding water-drop thumb (zero muddy blur).
class LiquidSegmentedControl<T> extends StatefulWidget {
  const LiquidSegmentedControl({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.height = 34.0,
    this.compact = false,
  });

  final List<LiquidSegmentOption<T>> options;
  final T value;
  final ValueChanged<T>? onChanged;
  final double height;
  final bool compact;

  @override
  State<LiquidSegmentedControl<T>> createState() =>
      _LiquidSegmentedControlState<T>();
}

class _LiquidSegmentedControlState<T> extends State<LiquidSegmentedControl<T>>
    with SingleTickerProviderStateMixin {
  late final AnimationController _thumbController;
  int? _hoveredIndex;

  int _selectedIndex() {
    final idx = widget.options.indexWhere((o) => o.value == widget.value);
    return idx < 0 ? 0 : idx;
  }

  @override
  void initState() {
    super.initState();
    _thumbController = AnimationController.unbounded(
      vsync: this,
      value: _selectedIndex().toDouble(),
    );
  }

  @override
  void didUpdateWidget(covariant LiquidSegmentedControl<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = _selectedIndex().toDouble();
    if ((next - _thumbController.value).abs() < 0.001) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _thumbController.value = next;
      return;
    }
    _thumbController.animateWith(
      SpringSimulation(LiquidSpring.snappy, _thumbController.value, next, 0.0),
    );
  }

  @override
  void dispose() {
    _thumbController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.options.isEmpty) return const SizedBox.shrink();
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final count = widget.options.length;
    final selectedIdx = _selectedIndex();
    final trackRadius = BorderRadius.circular(999);
    final thumbRadius = BorderRadius.circular(999);
    final thumbShape = RoundedRectangleBorder(borderRadius: thumbRadius);

    return RepaintBoundary(
      child: Container(
        height: widget.height,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: tokens.slotTrackTint,
          borderRadius: trackRadius,
          border: Border.all(
            color: dark
                ? Colors.white.withValues(alpha: 0.09)
                : tokens.border,
            width: 0.9,
          ),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final bounded = constraints.hasBoundedWidth && constraints.maxWidth.isFinite;
            final segW = bounded
                ? constraints.maxWidth / count
                : (widget.compact ? 84.0 : 102.0);
            final totalW = segW * count;
            return SizedBox(
              width: totalW,
              child: Stack(
                children: [
                  AnimatedBuilder(
                    animation: _thumbController,
                    builder: (context, child) {
                      final pos = _thumbController.value.clamp(
                        -0.08,
                        (count - 1) + 0.08,
                      );
                      return Transform.translate(
                        offset: Offset(pos * segW, 0),
                        child: child,
                      );
                    },
                    child: SizedBox(
                      width: segW,
                      height: double.infinity,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: thumbRadius,
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: dark
                                ? [
                                    Color.lerp(tokens.slotThumb, Colors.white, 0.08)!,
                                    tokens.slotThumb,
                                  ]
                                : [
                                    Colors.white,
                                    paper.surfacePillWhiteBottom,
                                  ],
                          ),
                          boxShadow: paper.waterDropPillShadows,
                        ),
                        child: CustomPaint(
                          foregroundPainter: WaterDropRimPainter(
                            shape: thumbShape,
                            dark: dark,
                            refractColor: tokens.refractRgb,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      for (var i = 0; i < count; i++)
                        SizedBox(
                          width: segW,
                          height: double.infinity,
                          child: MouseRegion(
                            cursor: widget.onChanged != null
                                ? SystemMouseCursors.click
                                : SystemMouseCursors.basic,
                            onEnter: (_) => setState(() => _hoveredIndex = i),
                            onExit: (_) {
                              if (_hoveredIndex == i) {
                                setState(() => _hoveredIndex = null);
                              }
                            },
                            child: GestureDetector(
                              key: widget.options[i].key,
                              behavior: HitTestBehavior.opaque,
                              onTap: widget.onChanged == null
                                  ? null
                                  : () => widget.onChanged!(widget.options[i].value),
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 6),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      if (widget.options[i].icon != null) ...[
                                        Icon(
                                          widget.options[i].icon,
                                          size: widget.compact ? 13.5 : 14.5,
                                          color: i == selectedIdx
                                              ? tokens.accentText
                                              : (_hoveredIndex == i
                                                    ? paper.ink
                                                    : paper.inkMuted),
                                        ),
                                        const SizedBox(width: 4.5),
                                      ],
                                      Flexible(
                                        child: Text(
                                          widget.options[i].label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: widget.compact ? 11.8 : 12.4,
                                            fontWeight: i == selectedIdx
                                                ? FontWeight.w600
                                                : FontWeight.w500,
                                            color: i == selectedIdx
                                                ? paper.ink
                                                : (_hoveredIndex == i
                                                      ? paper.ink
                                                      : paper.inkMuted),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Clean optical liquid-crystal dialog container with specular refraction rim
/// and layered shadows (zero muddy frosted blur).
class LiquidGlassDialog extends StatelessWidget {
  const LiquidGlassDialog({
    super.key,
    required this.child,
    this.maxWidth = 520,
    this.maxHeight,
    this.radius = 24.0,
    this.padding = const EdgeInsets.fromLTRB(22, 18, 22, 18),
  });

  final Widget child;
  final double maxWidth;
  final double? maxHeight;
  final double radius;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final borderRadius = BorderRadius.circular(radius);
    final shape = RoundedRectangleBorder(borderRadius: borderRadius);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: maxWidth,
          maxHeight: maxHeight ?? double.infinity,
        ),
        child: RepaintBoundary(
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: borderRadius,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0.0, 0.35, 1.0],
                colors: [
                  tokens.surfaceElevatedTopSolid.withValues(alpha: dark ? 0.97 : 0.985),
                  Color.lerp(
                    tokens.surfaceElevatedTopSolid,
                    tokens.surfaceElevatedBottomSolid,
                    0.45,
                  )!.withValues(alpha: dark ? 0.96 : 0.975),
                  tokens.surfaceElevatedBottomSolid.withValues(alpha: dark ? 0.95 : 0.965),
                ],
              ),
              boxShadow: paper.floatingShadows,
            ),
            child: CustomPaint(
              foregroundPainter: WaterDropRimPainter(
                shape: shape,
                dark: dark,
                refractColor: tokens.refractRgb,
              ),
              child: ClipRRect(
                borderRadius: borderRadius,
                child: Material(
                  type: MaterialType.transparency,
                  child: Padding(padding: padding, child: child),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Theme-responsive ambient canvas implementing Pure Series Spec v1.0 §4.4–§4.7.
/// Strictly zero tickers and zero idle GPU churn.
class LiquidAmbientCanvas extends StatelessWidget {
  const LiquidAmbientCanvas({
    super.key,
    required this.child,
    this.slot = 'records',
    this.reduced = false,
  });

  final Widget child;
  final String slot;
  final bool reduced;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    if (reduced) {
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              tokens.canvasTop,
              tokens.canvasMid,
              tokens.canvasBottom,
            ],
            stops: const [0.0, 0.50, 1.0],
          ),
        ),
        child: child,
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: IgnorePointer(
            child: CustomPaint(
              painter: StudioCanvasFieldPainter(
                tokens: tokens,
                slot: slot,
              ),
              child: const SizedBox.expand(),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class StudioCanvasFieldPainter extends CustomPainter {
  const StudioCanvasFieldPainter({
    required this.tokens,
    required this.slot,
  });

  final PureThemeTokens tokens;
  final String slot;

  void _paintEllipticalBloom(
    Canvas canvas,
    Size size, {
    required Offset centerFraction,
    required double radiusXFraction,
    required double radiusYFraction,
    required Color color,
    required double centerAlpha,
    required double midAlpha,
  }) {
    final cx = size.width * centerFraction.dx;
    final cy = size.height * centerFraction.dy;
    final rx = math.max(1.0, size.width * radiusXFraction);
    final ry = math.max(1.0, size.height * radiusYFraction);
    final baseRadius = math.max(rx, ry);

    canvas.save();
    canvas.translate(cx, cy);
    canvas.scale(rx / baseRadius, ry / baseRadius);
    final shaderRect = Rect.fromCircle(
      center: Offset.zero,
      radius: baseRadius,
    );
    final paint = Paint()
      ..shader = RadialGradient(
        colors: [
          color.withValues(alpha: centerAlpha),
          color.withValues(alpha: midAlpha),
          color.withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.45, 0.78],
      ).createShader(shaderRect);
    canvas.drawCircle(Offset.zero, baseRadius, paint);
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final isAssistant = slot == 'assistant';
    final dark = tokens.isDark;
    final neutral = tokens.isNeutral;

    // 1) Base 135deg diagonal canvas gradient (§4.4 / §4.5)
    final basePaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          tokens.canvasTop,
          tokens.canvasMid,
          tokens.canvasBottom,
        ],
        stops: const [0.0, 0.50, 1.0],
      ).createShader(rect);
    canvas.drawRect(rect, basePaint);

    // 2) Layer A — Primary bloom (§4.7: (12%, 8%), 66% x 54%)
    _paintEllipticalBloom(
      canvas,
      size,
      centerFraction: Offset(isAssistant ? 0.18 : 0.12, 0.08),
      radiusXFraction: 0.66,
      radiusYFraction: 0.54,
      color: tokens.auroraA,
      centerAlpha: dark ? (neutral ? 0.18 : 0.34) : (neutral ? 0.38 : 0.58),
      midAlpha: dark ? (neutral ? 0.07 : 0.14) : (neutral ? 0.14 : 0.24),
    );

    // 3) Layer B — Analogous secondary bloom (§4.7: (88%, 12%), 62% x 50%)
    _paintEllipticalBloom(
      canvas,
      size,
      centerFraction: Offset(isAssistant ? 0.84 : 0.88, 0.12),
      radiusXFraction: 0.62,
      radiusYFraction: 0.50,
      color: tokens.auroraB,
      centerAlpha: dark ? (neutral ? 0.14 : 0.26) : (neutral ? 0.30 : 0.46),
      midAlpha: dark ? (neutral ? 0.05 : 0.10) : (neutral ? 0.11 : 0.18),
    );

    // 4) Layer C — Ambient lower glow (§4.7: (52%, 88%), 74% x 56%)
    _paintEllipticalBloom(
      canvas,
      size,
      centerFraction: Offset(isAssistant ? 0.46 : 0.52, 0.88),
      radiusXFraction: 0.74,
      radiusYFraction: 0.56,
      color: tokens.auroraC,
      centerAlpha: dark ? (neutral ? 0.13 : 0.24) : (neutral ? 0.30 : 0.48),
      midAlpha: dark ? (neutral ? 0.05 : 0.09) : (neutral ? 0.10 : 0.18),
    );
  }

  @override
  bool shouldRepaint(covariant StudioCanvasFieldPainter oldDelegate) =>
      oldDelegate.slot != slot ||
      oldDelegate.tokens.brightness != tokens.brightness ||
      oldDelegate.tokens.canvasTop != tokens.canvasTop ||
      oldDelegate.tokens.canvasMid != tokens.canvasMid ||
      oldDelegate.tokens.canvasBottom != tokens.canvasBottom ||
      oldDelegate.tokens.auroraA != tokens.auroraA ||
      oldDelegate.tokens.auroraB != tokens.auroraB ||
      oldDelegate.tokens.auroraC != tokens.auroraC;
}
