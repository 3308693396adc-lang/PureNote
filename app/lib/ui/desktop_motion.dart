import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';

/// Shared PureCloud-aligned desktop spring motion tokens.
///
/// Curves with gentle overshoot are used exclusively for transform / layout
/// motion. Opacity and color/shadow decorations always stay within `[0, 1]`.
abstract final class DesktopMotion {
  /// Strictly zero-overshoot deceleration for crisp, butter-smooth sidebar gliding.
  static const Curve springSidebar = Cubic(0.22, 1.0, 0.36, 1.0);

  /// Restrained micro-spring curve for content switches, drawers and collapses.
  static const Curve springElastic = Cubic(0.22, 1.04, 0.36, 1.0);

  /// Composed subtle pop curve for dialogs and segmented switches.
  static const Curve springPop = Cubic(0.22, 1.06, 0.34, 1.0);

  /// Strict `[0, 1]` easing for opacity and decoration transitions.
  static const Curve smooth = Curves.easeOutCubic;

  /// Snappy exit easing.
  static const Curve exit = Curves.easeInCubic;

  static const Duration sidebarDuration = Duration(milliseconds: 195);
  static const Duration collapseDuration = Duration(milliseconds: 220);
  static const Duration collapseReverseDuration = Duration(milliseconds: 175);
  static const Duration contentSwitchDuration = Duration(milliseconds: 210);
  static const Duration dialogDuration = Duration(milliseconds: 220);
  static const Duration hoverDuration = Duration(milliseconds: 135);
}

/// Elastic scale-and-lift modal transition aligned with PureCloud dialogs.
Future<T?> showDesktopSpringDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color? barrierColor,
  String? barrierLabel,
}) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  final effectiveBarrier =
      barrierColor ??
      const Color(0xFF131D36).withValues(alpha: dark ? 0.52 : 0.16);
  final effectiveLabel =
      barrierLabel ??
      MaterialLocalizations.of(context).modalBarrierDismissLabel;
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierLabel: effectiveLabel,
    barrierColor: effectiveBarrier,
    transitionDuration: DesktopMotion.dialogDuration,
    pageBuilder: (dialogContext, _, _) => builder(dialogContext),
    transitionBuilder: (dialogContext, animation, _, child) {
      if (MediaQuery.disableAnimationsOf(dialogContext)) return child;
      final spring = CurvedAnimation(
        parent: animation,
        curve: DesktopMotion.springPop,
        reverseCurve: DesktopMotion.exit,
      );
      final fade = CurvedAnimation(
        parent: animation,
        curve: const Interval(0.0, 0.68, curve: DesktopMotion.smooth),
        reverseCurve: DesktopMotion.exit,
      );
      return FadeTransition(
        opacity: fade,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.015),
            end: Offset.zero,
          ).animate(spring),
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.96, end: 1.0).animate(spring),
            child: child,
          ),
        ),
      );
    },
  );
}

/// PureCloud-style crisp water-drop pill / circle button with spring press
/// rebound and zero Gaussian blur overhead.
class DesktopPillButton extends StatefulWidget {
  const DesktopPillButton({
    super.key,
    required this.onPressed,
    this.icon,
    this.iconWidget,
    this.label,
    this.tooltip,
    this.size = 34.0,
    this.iconSize = 17.0,
    this.primary = false,
    this.selected = false,
    this.padding,
  });

  final VoidCallback? onPressed;
  final IconData? icon;
  final Widget? iconWidget;
  final String? label;
  final String? tooltip;
  final double size;
  final double iconSize;
  final bool primary;
  final bool selected;
  final EdgeInsetsGeometry? padding;

  @override
  State<DesktopPillButton> createState() => _DesktopPillButtonState();
}

class _DesktopPillButtonState extends State<DesktopPillButton> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final enabled = widget.onPressed != null;
    final hasLabel = widget.label != null && widget.label!.isNotEmpty;
    final circle = !hasLabel;

    final Color fg;
    final Gradient gradient;
    final Color rimRefract;
    final List<BoxShadow> shadows;

    if (widget.primary) {
      final base = tokens.accent;
      final top = Color.lerp(base, Colors.white, dark ? 0.08 : 0.14)!;
      final bottom = _hovered && enabled
          ? Color.lerp(base, dark ? Colors.white : Colors.black, 0.05)!
          : base;
      fg = tokens.onAccent;
      gradient = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [top, bottom],
      );
      rimRefract = base;
      shadows = [
        BoxShadow(
          color: base.withValues(alpha: _hovered ? 0.34 : 0.24),
          blurRadius: _hovered ? 18 : 14,
          spreadRadius: -3,
          offset: const Offset(0, 5),
        ),
        BoxShadow(
          color: base.withValues(alpha: 0.14),
          blurRadius: 5,
          offset: const Offset(0, 2),
        ),
      ];
    } else if (widget.selected) {
      fg = tokens.accentText;
      gradient = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color.lerp(tokens.selectedFill, Colors.white, dark ? 0.04 : 0.36)!,
          tokens.selectedFill,
        ],
      );
      rimRefract = tokens.accent.withValues(alpha: dark ? 0.38 : 0.30);
      shadows = paper.waterDropPillShadows;
    } else {
      fg = _hovered ? paper.ink : paper.inkMuted;
      final top = _hovered
          ? Color.lerp(paper.surfacePillWhiteTop, Colors.white, dark ? 0.06 : 0.35)!
          : paper.surfacePillWhiteTop;
      final bottom = _hovered
          ? Color.lerp(paper.surfacePillWhiteBottom, paper.surfacePillWhiteTop, 0.45)!
          : paper.surfacePillWhiteBottom;
      gradient = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [top, bottom],
      );
      rimRefract = _hovered
          ? tokens.accent.withValues(alpha: dark ? 0.30 : 0.24)
          : tokens.refractRgb;
      shadows = paper.waterDropPillShadows;
    }

    final effectiveFg = enabled ? fg : fg.withValues(alpha: 0.45);
    final leading =
        widget.iconWidget ??
        (widget.icon != null
            ? Icon(widget.icon, size: widget.iconSize, color: effectiveFg)
            : null);

    final pillRadius = BorderRadius.circular(999);
    final rimShape = RoundedRectangleBorder(borderRadius: pillRadius);
    Widget content = AnimatedContainer(
      duration: DesktopMotion.hoverDuration,
      curve: DesktopMotion.smooth,
      transform: Matrix4.translationValues(0, _hovered && enabled ? -0.5 : 0, 0),
      constraints: BoxConstraints(
        minWidth: widget.size,
        minHeight: widget.size,
        maxHeight: widget.size,
      ),
      padding:
          widget.padding ??
          (circle
              ? EdgeInsets.zero
              : const EdgeInsets.symmetric(horizontal: 14)),
      decoration: BoxDecoration(
        gradient: gradient,
        borderRadius: pillRadius,
        boxShadow: enabled ? shadows : const [],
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
          if (hasLabel)
            Flexible(
              child: Text(
                widget.label!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: effectiveFg,
                  fontSize: 13,
                  fontWeight:
                      widget.primary || widget.selected
                          ? FontWeight.w600
                          : FontWeight.w500,
                  height: 1.15,
                ),
              ),
            ),
        ],
      ),
    );

    content = CustomPaint(
      foregroundPainter: WaterDropRimPainter(
        shape: rimShape,
        dark: dark,
        hovered: _hovered && enabled,
        accent: tokens.accent,
        refractColor: rimRefract,
        isPrimary: widget.primary,
      ),
      child: content,
    );

    content = RepaintBoundary(
      child: SpringPressScale(
        enabled: enabled,
        pressedScale: circle ? 0.945 : 0.972,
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
            child: content,
          ),
        ),
      ),
    );

    content = Semantics(
      button: true,
      enabled: enabled,
      label: hasLabel ? widget.label : widget.tooltip,
      child: content,
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      return Tooltip(
        message: widget.tooltip!,
        waitDuration: const Duration(milliseconds: 520),
        child: content,
      );
    }
    return content;
  }
}

/// Elastic vertical collapse/expand container mirroring PureCloud `CgCollapse`.
/// Unmounts children once collapsed so closed directory branches stay out of
/// layout, hit testing and widget-test finders.
class DesktopCollapse extends StatefulWidget {
  const DesktopCollapse({
    super.key,
    required this.open,
    required this.child,
  });

  final bool open;
  final Widget child;

  @override
  State<DesktopCollapse> createState() => _DesktopCollapseState();
}

class _DesktopCollapseState extends State<DesktopCollapse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _sizeAnim;
  late final Animation<double> _fadeAnim;
  late final Animation<Offset> _slideAnim;
  late bool _mountedChild;

  @override
  void initState() {
    super.initState();
    _mountedChild = widget.open;
    _controller = AnimationController(
      vsync: this,
      duration: DesktopMotion.collapseDuration,
      reverseDuration: DesktopMotion.collapseReverseDuration,
      value: widget.open ? 1.0 : 0.0,
    );
    _sizeAnim = CurvedAnimation(
      parent: _controller,
      curve: DesktopMotion.springSidebar,
      reverseCurve: DesktopMotion.exit,
    );
    _fadeAnim = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.08, 1.0, curve: DesktopMotion.smooth),
      reverseCurve: DesktopMotion.exit,
    );
    _slideAnim = Tween<Offset>(
      begin: const Offset(0, -0.06),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(
        parent: _controller,
        curve: DesktopMotion.springElastic,
        reverseCurve: DesktopMotion.exit,
      ),
    );
    _controller.addStatusListener(_handleStatus);
  }

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !widget.open && _mountedChild) {
      if (mounted) setState(() => _mountedChild = false);
    }
  }

  @override
  void didUpdateWidget(covariant DesktopCollapse oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.open == widget.open) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _mountedChild = widget.open;
      _controller.value = widget.open ? 1.0 : 0.0;
      return;
    }
    if (widget.open) {
      if (!_mountedChild) _mountedChild = true;
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_handleStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_mountedChild) return const SizedBox.shrink();
    return ClipRect(
      child: SizeTransition(
        sizeFactor: _sizeAnim,
        alignment: Alignment.topCenter,
        child: FadeTransition(
          opacity: _fadeAnim,
          child: SlideTransition(
            position: _slideAnim,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// GPU-composited elastic entrance transition when desktop workspace views
/// switch (books/recent/quick/starred, opening a book, or toggling list/grid).
class DesktopSpringPageSwitch extends StatefulWidget {
  const DesktopSpringPageSwitch({
    super.key,
    required this.transitionKey,
    required this.child,
  });

  final Object transitionKey;
  final Widget child;

  @override
  State<DesktopSpringPageSwitch> createState() =>
      _DesktopSpringPageSwitchState();
}

class _DesktopSpringPageSwitchState extends State<DesktopSpringPageSwitch>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController.unbounded(vsync: this, value: 1.0);
  }

  @override
  void didUpdateWidget(covariant DesktopSpringPageSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transitionKey == widget.transitionKey) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1.0;
      return;
    }
    _controller.value = 0.0;
    _controller.animateWith(
      SpringSimulation(LiquidSpring.snappy, 0.0, 1.0, 0.2),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final t = _controller.value;
          if ((t - 1.0).abs() < 0.001) return child!;
          final opacity = (0.82 + 0.18 * t.clamp(0.0, 1.0)).clamp(0.0, 1.0);
          final dy = (1.0 - t).clamp(-0.04, 1.0) * 4.0;
          final scale = (0.995 + 0.005 * t).clamp(0.99, 1.003);
          return Opacity(
            opacity: opacity,
            child: Transform.translate(
              offset: Offset(0, dy),
              child: Transform.scale(
                scale: scale,
                alignment: Alignment.topCenter,
                child: child,
              ),
            ),
          );
        },
        child: widget.child,
      ),
    );
  }
}

/// PureCloud-style crisp rounded panel-left close/open glyph (`PanelLeftClose`).
class DesktopSidebarToggleGlyph extends StatelessWidget {
  const DesktopSidebarToggleGlyph({
    super.key,
    required this.collapsed,
    this.size = 15.0,
    this.color,
  });

  final bool collapsed;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final fg = color ?? IconTheme.of(context).color ?? PaperPalette.of(context).inkMuted;
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _SidebarGlyphPainter(collapsed: collapsed, color: fg),
      ),
    );
  }
}

class _SidebarGlyphPainter extends CustomPainter {
  const _SidebarGlyphPainter({
    required this.collapsed,
    required this.color,
  });

  final bool collapsed;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    final outerRect = Rect.fromLTWH(w * 0.07, h * 0.14, w * 0.86, h * 0.72);
    final outer = RRect.fromRectAndRadius(outerRect, Radius.circular(w * 0.22));
    final dividerX = w * 0.37;

    // Subtle frosted accent inside the left pane so the panel silhouette reads effortlessly.
    final leftPaneFill = Paint()
      ..color = color.withValues(alpha: 0.11)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    canvas.save();
    canvas.clipRRect(outer);
    canvas.drawRect(
      Rect.fromLTRB(outerRect.left, outerRect.top, dividerX, outerRect.bottom),
      leftPaneFill,
    );
    canvas.restore();

    canvas.drawRRect(outer, paint);
    canvas.drawLine(
      Offset(dividerX, outerRect.top),
      Offset(dividerX, outerRect.bottom),
      paint,
    );

    final chevron = Path();
    if (collapsed) {
      chevron
        ..moveTo(w * 0.57, h * 0.39)
        ..lineTo(w * 0.71, h * 0.50)
        ..lineTo(w * 0.57, h * 0.61);
    } else {
      chevron
        ..moveTo(w * 0.69, h * 0.39)
        ..lineTo(w * 0.55, h * 0.50)
        ..lineTo(w * 0.69, h * 0.61);
    }
    canvas.drawPath(chevron, paint);
  }

  @override
  bool shouldRepaint(covariant _SidebarGlyphPainter old) =>
      old.collapsed != collapsed || old.color != color;
}
