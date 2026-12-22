import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';

/// Four standard menu rows; Flutter supplies scrolling for the remaining rows.
/// Grow with the user's text size instead of clipping accessible menu labels.
/// Renders on a crisp high-opacity floating porcelain-white menu surface with
/// a kinetic water-drop crystal trigger pill.
class CompactMoreMenu<T> extends StatefulWidget {
  const CompactMoreMenu({
    super.key,
    required this.tooltip,
    required this.itemBuilder,
    required this.onSelected,
  });

  final String tooltip;
  final PopupMenuItemBuilder<T> itemBuilder;
  final PopupMenuItemSelected<T> onSelected;

  @override
  State<CompactMoreMenu<T>> createState() => _CompactMoreMenuState<T>();
}

class _CompactMoreMenuState<T> extends State<CompactMoreMenu<T>> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = theme.brightness == Brightness.dark;
    final pillRadius = BorderRadius.circular(999);
    final rimShape = RoundedRectangleBorder(borderRadius: pillRadius);

    return SpringPressScale(
      pressedScale: 0.945,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: PopupMenuButton<T>(
          tooltip: widget.tooltip,
          color: paper.menuSurface,
          surfaceTintColor: Colors.transparent,
          elevation: dark ? 14 : 10,
          shadowColor: dark
              ? Colors.black.withValues(alpha: 0.52)
              : tokens.shadowRgb.withValues(alpha: 0.16),
          shape: squircleShape(
            16,
            side: BorderSide(color: paper.menuBorder, width: 1.0),
          ),
          constraints: BoxConstraints(
            maxHeight:
                16 +
                4 *
                    48 *
                    math.max(
                      1,
                      MediaQuery.textScalerOf(context).scale(14) / 14,
                    ),
          ),
          menuPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          itemBuilder: widget.itemBuilder,
          onSelected: widget.onSelected,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
              width: 32,
              height: 32,
              transform: Matrix4.translationValues(0, _hovered ? -0.5 : 0, 0),
              decoration: BoxDecoration(
                borderRadius: pillRadius,
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: _hovered
                      ? [
                          Color.lerp(
                            paper.surfacePillWhiteTop,
                            Colors.white,
                            dark ? 0.08 : 0.45,
                          )!,
                          paper.surfacePillWhiteTop,
                        ]
                      : [
                          paper.surfacePillWhiteTop,
                          paper.surfacePillWhiteBottom,
                        ],
                ),
                boxShadow: _hovered
                    ? [
                        BoxShadow(
                          color: (dark ? Colors.black : tokens.shadowRgb)
                              .withValues(alpha: dark ? 0.44 : 0.14),
                          blurRadius: 14,
                          spreadRadius: -3,
                          offset: const Offset(0, 4),
                        ),
                      ]
                    : paper.waterDropPillShadows,
              ),
              child: CustomPaint(
                foregroundPainter: WaterDropRimPainter(
                  shape: rimShape,
                  dark: dark,
                  hovered: _hovered,
                  accent: tokens.accent,
                  refractColor: tokens.refractRgb,
                ),
                child: Center(
                  child: Icon(
                    Icons.more_vert,
                    size: 18,
                    color: _hovered ? paper.ink : paper.inkMuted,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
