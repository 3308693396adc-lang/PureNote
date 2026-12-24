import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import '../l10n/ui_text.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import 'desktop_motion.dart';

export '../theme/glass_surface.dart' show LiquidCard, WaterDropRimPainter;
export 'desktop_window_controls.dart'
    show
        DesktopTitleBarDragRegion,
        DesktopWindowController,
        DesktopWindowControls;

/// Centered container enforcing `max-width: 720px` on desktop / wide viewports
/// for Settings, detail pages, and secondary lists (UI_TOKENS.md §3).
class PureCenteredBody extends StatelessWidget {
  const PureCenteredBody({
    super.key,
    required this.child,
    this.maxWidth = RecordingStyle.innerPageMaxWidth,
  });

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: SizedBox(width: double.infinity, child: child),
      ),
    );
  }
}

/// Precision Studio icon medallion: clean flat tonal wash without noisy inner
/// borders or dated glossy gradients.
class IconBadge extends StatelessWidget {
  const IconBadge(this.icon, {super.key, this.color, this.size = 38});
  final IconData icon;
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final tint = color ?? paper.tokens.accentText;
    final bg = color != null
        ? color!.withValues(alpha: dark ? 0.16 : 0.10)
        : paper.iconBoxFill;
    final r = (size * 0.28).clamp(8.0, 14.0);
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: squircleShape(r),
        color: bg,
      ),
      child: SizedBox(
        width: size,
        height: size,
        child: Icon(icon, size: size * 0.48, color: tint),
      ),
    );
  }
}

/// Crisp section heading with clean typography and optional trailing widget.
class PaperSectionHeader extends StatelessWidget {
  const PaperSectionHeader({
    super.key,
    required this.title,
    this.icon,
    this.subtitle,
    this.trailing,
    this.localizeTitle = true,
    this.padding = const EdgeInsets.only(bottom: 10),
  });

  final String title;
  final IconData? icon;
  final String? subtitle;
  final Widget? trailing;
  final bool localizeTitle;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final headingLead = Row(
      children: [
        if (icon != null) ...[
          Icon(icon, size: 17, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              localizeTitle
                  ? UiText(
                      title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.1,
                      ),
                    )
                  : Text(
                      title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.1,
                      ),
                    ),
              if (subtitle != null && subtitle!.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: paper.inkMuted,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
    if (trailing == null) {
      return Padding(padding: padding, child: headingLead);
    }
    return Padding(
      padding: padding,
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 360) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                headingLead,
                const SizedBox(height: 8),
                Align(alignment: Alignment.centerLeft, child: trailing!),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: headingLead),
              const SizedBox(width: 8),
              Flexible(flex: 0, child: trailing!),
            ],
          );
        },
      ),
    );
  }
}

/// Compact refined status pill.
class PaperStatusBadge extends StatelessWidget {
  const PaperStatusBadge({
    super.key,
    required this.label,
    this.icon,
    this.color,
    this.localize = true,
  });

  final String label;
  final IconData? icon;
  final Color? color;
  final bool localize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final tint = color ?? theme.colorScheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: dark ? 0.16 : 0.09),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12.5, color: tint),
            const SizedBox(width: 4.5),
          ],
          Flexible(
            child: localize
                ? UiText(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: tint,
                      height: 1.2,
                    ),
                  )
                : Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: tint,
                      height: 1.2,
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// Clean borderless empty state with refined iconography and typography.
class PaperEmptyState extends StatelessWidget {
  const PaperEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
    this.secondaryAction,
    this.localizeTitle = true,
    this.localizeSubtitle = true,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;
  final Widget? secondaryAction;
  final bool localizeTitle;
  final bool localizeSubtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 36),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconBadge(icon, size: 52),
              const SizedBox(height: 16),
              localizeTitle
                  ? UiText(
                      title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                      textAlign: TextAlign.center,
                    )
                  : Text(
                      title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                      textAlign: TextAlign.center,
                    ),
              if (subtitle != null && subtitle!.isNotEmpty) ...[
                const SizedBox(height: 6),
                localizeSubtitle
                    ? UiText(
                        subtitle!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: paper.inkMuted,
                          fontSize: 13,
                          height: 1.5,
                        ),
                        textAlign: TextAlign.center,
                      )
                    : Text(
                        subtitle!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: paper.inkMuted,
                          fontSize: 13,
                          height: 1.5,
                        ),
                        textAlign: TextAlign.center,
                      ),
              ],
              if (action != null) ...[const SizedBox(height: 20), action!],
              if (secondaryAction != null) ...[
                const SizedBox(height: 8),
                secondaryAction!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class RecordingAction<T> {
  const RecordingAction(
    this.value,
    this.icon,
    this.title, {
    this.description,
    this.destructive = false,
    this.localizeTitle = false,
    this.localizeDescription = false,
  });
  final T value;
  final IconData icon;
  final String title;
  final String? description;
  final bool destructive;
  final bool localizeTitle, localizeDescription;
}

/// Clean floating porcelain-white action sheet on mobile; crisp bounded modal on desktop.
Future<T?> showRecordingActions<T>(
  BuildContext context, {
  required String title,
  String? subtitle,
  bool localizeTitle = false,
  bool localizeSubtitle = false,
  required List<RecordingAction<T>> actions,
}) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  final barrier = const Color(0xFF131D36).withValues(alpha: dark ? 0.52 : 0.16);
  Widget content(BuildContext context) => ActionSheet<T>(
    title: title,
    subtitle: subtitle,
    actions: actions,
    localizeTitle: localizeTitle,
    localizeSubtitle: localizeSubtitle,
  );
  if (MediaQuery.sizeOf(context).width >= 720) {
    return showDesktopSpringDialog<T>(
      context: context,
      barrierColor: barrier,
      builder: (context) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        shape: const RoundedRectangleBorder(),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 420,
            maxHeight: MediaQuery.sizeOf(context).height * .85,
          ),
          child: GlassSurface(
            radius: 26,
            elevation: 1.35,
            crispSurface: true,
            child: content(context),
          ),
        ),
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    backgroundColor: Colors.transparent,
    barrierColor: barrier,
    elevation: 0,
    shape: const RoundedRectangleBorder(),
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: false,
    constraints: const BoxConstraints(maxWidth: 540),
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .78,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: GlassSurface(
          radius: 24,
          elevation: 1.35,
          crispSurface: true,
          child: content(context),
        ),
      ),
    ),
  );
}

class ActionSheet<T> extends StatelessWidget {
  const ActionSheet({
    super.key,
    required this.title,
    this.subtitle,
    this.localizeTitle = false,
    this.localizeSubtitle = false,
    required this.actions,
  });
  final String title;
  final String? subtitle;
  final bool localizeTitle, localizeSubtitle;
  final List<RecordingAction<T>> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final showPill = MediaQuery.sizeOf(context).width < 720;
    return SafeArea(
      top: false,
      child: ListView(
        shrinkWrap: true,
        padding: EdgeInsets.fromLTRB(12, showPill ? 10 : 16, 12, 12),
        children: [
          if (showPill)
            Center(
              child: Container(
                width: 38,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: paper.hairlineStrong,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  localizeTitle ? uiLabel(context, title) : title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: paper.ink,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    localizeSubtitle ? uiLabel(context, subtitle!) : subtitle!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: paper.inkMuted,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
          for (final action in actions)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: ListTile(
                dense: true,
                visualDensity: const VisualDensity(vertical: -1.4),
                minTileHeight: 48,
                hoverColor: paper.mistIce,
                splashColor: paper.menuActiveFill,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 3,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(13),
                ),
                leading: IconBadge(
                  action.icon,
                  size: 36,
                  color: action.destructive ? paper.cinnabar : null,
                ),
                title: Text(
                  action.localizeTitle
                      ? uiLabel(context, action.title)
                      : action.title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: action.destructive ? paper.cinnabar : paper.ink,
                  ),
                ),
                subtitle: action.description == null
                    ? null
                    : Text(
                        action.localizeDescription
                            ? uiLabel(context, action.description!)
                            : action.description!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: paper.inkMuted,
                        ),
                      ),
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: paper.inkSubtle,
                ),
                onTap: () => Navigator.pop(context, action.value),
              ),
            ),
        ],
      ),
    );
  }
}

class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.title,
    required this.children,
    this.trailing,
  });
  final String title;
  final List<Widget> children;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 4, right: 6, bottom: 8),
              child: Row(
                children: [
                  Expanded(
                    child: UiText(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: paper.inkMuted,
                        letterSpacing: 0.4,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (trailing != null) ...[
                    const SizedBox(width: 8),
                    trailing!,
                  ],
                ],
              ),
            ),
            LiquidCard(
              radius: 22,
              elevation: 0.85,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Recording app brand icon: renders the bundled monochrome white liquid-glass
/// app icon cleanly, with a matching vector fallback if asset loading fails.
class RecordingBrandMark extends StatelessWidget {
  const RecordingBrandMark({super.key, this.size = 28});

  final double size;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final r = (size * 0.25).clamp(6.0, 14.0);
    return SizedBox(
      width: size,
      height: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(r),
        child: Transform.scale(
          scale: 1.08,
          child: Image.asset(
            'assets/icon/app_icon.png',
            width: size,
            height: size,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.high,
            errorBuilder: (_, _, _) => CustomPaint(
              size: Size.square(size),
              painter: _RecordingBrandMarkPainter(
                dark: dark,
                cornerRadius: r,
                primary: primary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RecordingBrandMarkPainter extends CustomPainter {
  const _RecordingBrandMarkPainter({
    required this.dark,
    required this.cornerRadius,
    required this.primary,
  });

  final bool dark;
  final double cornerRadius;
  final Color primary;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final outerRect = Offset.zero & Size.square(s);
    final outerRRect = RRect.fromRectAndRadius(
      outerRect,
      Radius.circular(cornerRadius),
    );

    canvas.drawRRect(
      outerRRect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFFFFFFF), Color(0xFFF0F2F5)],
        ).createShader(outerRect),
    );
    canvas.drawRRect(
      outerRRect.deflate(0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = Colors.black.withValues(alpha: 0.12)
        ..isAntiAlias = true,
    );

    Path foldedCard(double left, double top, double side, double cut) {
      final r = side * 0.22;
      final right = left + side;
      final bottom = top + side;
      return Path()
        ..moveTo(left + r, top)
        ..lineTo(right - cut, top)
        ..lineTo(right, top + cut)
        ..lineTo(right, bottom - r)
        ..quadraticBezierTo(right, bottom, right - r, bottom)
        ..lineTo(left + r, bottom)
        ..quadraticBezierTo(left, bottom, left, bottom - r)
        ..lineTo(left, top + r)
        ..quadraticBezierTo(left, top, left + r, top)
        ..close();
    }

    // Back matte-black folded note layer
    final backCard = foldedCard(s * 0.18, s * 0.29, s * 0.50, s * 0.13);
    canvas.drawPath(
      backCard,
      Paint()
        ..color = const Color(0xFF121316)
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );

    // Front clear liquid-glass offset folded note layer
    final frontCard = foldedCard(s * 0.32, s * 0.19, s * 0.50, s * 0.13);
    canvas.drawPath(
      frontCard,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: 0.52),
            Colors.white.withValues(alpha: 0.14),
            Colors.white.withValues(alpha: 0.36),
          ],
        ).createShader(Rect.fromLTWH(s * 0.32, s * 0.19, s * 0.50, s * 0.50))
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );
    canvas.drawPath(
      frontCard,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (s * 0.045).clamp(1.1, 2.0)
        ..color = Colors.white.withValues(alpha: 0.92)
        ..isAntiAlias = true,
    );
    canvas.drawPath(
      frontCard,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (s * 0.022).clamp(0.7, 1.2)
        ..color = Colors.black.withValues(alpha: 0.35)
        ..isAntiAlias = true,
    );
  }

  @override
  bool shouldRepaint(covariant _RecordingBrandMarkPainter oldDelegate) =>
      oldDelegate.dark != dark ||
      oldDelegate.cornerRadius != cornerRadius ||
      oldDelegate.primary != primary;
}

/// Brand lockup for desktop sidebar and standalone headers.
class StudioBrandSeal extends StatelessWidget {
  const StudioBrandSeal({
    super.key,
    this.compact = false,
    this.trailing,
  });

  final bool compact;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    if (compact) {
      return const Center(child: RecordingBrandMark(size: 28));
    }
    final titleText = Text(
      'PureNote',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.35,
        height: 1.2,
        color: paper.ink,
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedWidth) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const RecordingBrandMark(size: 26),
              const SizedBox(width: 10),
              titleText,
              ?trailing,
            ],
          );
        }
        return Row(
          children: [
            const RecordingBrandMark(size: 26),
            const SizedBox(width: 10),
            Expanded(child: titleText),
            ?trailing,
          ],
        );
      },
    );
  }
}

/// Desktop Studio Sidebar navigation item with crisp indicator and optional badge.
class StudioSidebarNavItem extends StatefulWidget {
  const StudioSidebarNavItem({
    super.key,
    required this.icon,
    this.selectedIcon,
    required this.label,
    this.selected = false,
    this.collapsed = false,
    this.badge,
    this.trailingText,
    this.tooltip,
    this.onTap,
    this.onLongPress,
  });

  final IconData icon;
  final IconData? selectedIcon;
  final String label;
  final bool selected;
  final bool collapsed;
  final Widget? badge;
  final String? trailingText;
  final String? tooltip;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  State<StudioSidebarNavItem> createState() => _StudioSidebarNavItemState();
}

class _StudioSidebarNavItemState extends State<StudioSidebarNavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;

    final activeBg = paper.menuActiveFill;
    final hoverBg = dark
        ? Colors.white.withValues(alpha: 0.05)
        : paper.mistIce;
    final idleBg = hoverBg.withValues(alpha: 0.0);
    final bg = widget.selected
        ? activeBg
        : (_hovered ? hoverBg : idleBg);

    final fg = widget.selected
        ? paper.menuActiveInk
        : (_hovered ? paper.ink : paper.inkMuted);
    final iconColor = widget.selected ? paper.menuActiveInk : fg;

    Widget iconStack = Stack(
      clipBehavior: Clip.none,
      children: [
        Icon(
          widget.selected ? (widget.selectedIcon ?? widget.icon) : widget.icon,
          size: 19.5,
          color: iconColor,
        ),
        if (widget.badge != null)
          Positioned(right: -3, top: -3, child: widget.badge!),
      ],
    );

    Widget item = SpringPressScale(
      enabled: widget.onTap != null || widget.onLongPress != null,
      pressedScale: 0.97,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: LiquidCurves.liquidEase,
            height: 46,
            padding: EdgeInsets.symmetric(horizontal: widget.collapsed ? 0 : 12),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: widget.selected
                    ? paper.menuActiveBorder
                    : paper.menuActiveBorder.withValues(alpha: 0.0),
                width: 1.0,
              ),
            ),
            child: widget.collapsed
                ? Center(child: iconStack)
                : Row(
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        curve: LiquidCurves.liquidEase,
                        width: 3.0,
                        height: widget.selected ? 16.0 : 0.0,
                        margin: EdgeInsets.only(right: widget.selected ? 9 : 0),
                        decoration: BoxDecoration(
                          color: paper.menuActiveInk,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                      iconStack,
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          widget.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14.0,
                            fontWeight: widget.selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: fg,
                            height: 1.2,
                          ),
                        ),
                      ),
                      if (widget.trailingText != null &&
                          widget.trailingText!.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Text(
                          widget.trailingText!,
                          style: EditorialStyle.tabular(
                            TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: paper.inkSubtle,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
          ),
        ),
      ),
    );

    item = Semantics(
      button: true,
      selected: widget.selected,
      label: widget.tooltip ?? widget.label,
      child: item,
    );

    final tip = widget.tooltip ?? (widget.collapsed ? widget.label : null);
    if (tip != null && tip.isNotEmpty) {
      item = Tooltip(message: tip, child: item);
    }
    return item;
  }
}

/// Vector circular progress ring.
class PaperEditorialRing extends StatelessWidget {
  const PaperEditorialRing({
    super.key,
    required this.progress,
    this.size = 48,
    this.strokeWidth = 3.0,
    this.color,
    this.center,
  });

  final double progress;
  final double size;
  final double strokeWidth;
  final Color? color;
  final Widget? center;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final active = color ?? Theme.of(context).colorScheme.primary;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _PaperRingPainter(
          progress: progress.clamp(0.0, 1.0),
          strokeWidth: strokeWidth,
          trackColor: active.withValues(alpha: dark ? 0.16 : 0.10),
          activeColor: active,
        ),
        child: Center(child: center),
      ),
    );
  }
}

class _PaperRingPainter extends CustomPainter {
  const _PaperRingPainter({
    required this.progress,
    required this.strokeWidth,
    required this.trackColor,
    required this.activeColor,
  });

  final double progress;
  final double strokeWidth;
  final Color trackColor;
  final Color activeColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) - strokeWidth) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..color = trackColor;
    canvas.drawCircle(center, radius, trackPaint);

    if (progress > 0.002) {
      final arcPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round
        ..color = activeColor;
      canvas.drawArc(
        rect,
        -math.pi / 2,
        math.pi * 2 * progress,
        false,
        arcPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _PaperRingPainter old) =>
      old.progress != progress ||
      old.activeColor != activeColor ||
      old.trackColor != trackColor ||
      old.strokeWidth != strokeWidth;
}

/// Sculpted architectural hardcover book card with realistic spine accent and
/// clean metadata hierarchy.
class PaperHardcoverBookCard extends StatefulWidget {
  const PaperHardcoverBookCard({
    super.key,
    required this.title,
    required this.countLabel,
    required this.modifiedLabel,
    this.avatar,
    required this.spineColor,
    required this.onTap,
    required this.onLongPress,
    required this.onSecondaryTapDown,
    this.onMenuPressed,
    this.menuButtonKey,
    this.menuTooltip = '',
    this.starred = false,
    this.compact = false,
    this.isPdf = false,
    this.verticalCover = true,
    this.washSeed = '',
    this.customWashColor,
    this.aspectRatio = 0.90,
  });

  final String title;
  final String countLabel;
  final String modifiedLabel;
  final Widget? avatar;
  final Color spineColor;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final GestureTapDownCallback onSecondaryTapDown;
  final VoidCallback? onMenuPressed;
  final Key? menuButtonKey;
  final String menuTooltip;
  final bool starred;
  final bool compact;
  final bool isPdf;
  final bool verticalCover;
  final String washSeed;
  final Color? customWashColor;
  final double aspectRatio;

  @override
  State<PaperHardcoverBookCard> createState() => _PaperHardcoverBookCardState();
}

class _PaperHardcoverBookCardState extends State<PaperHardcoverBookCard> {
  var _hovered = false;

  Widget _buildPdfMicroBadge(PaperPalette paper) {
    return Container(
      key: const ValueKey('book-cover-pdf-badge'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: paper.pdfBadgeBg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        'PDF',
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.35,
          color: paper.pdfBadgeInk,
          height: 1.1,
        ),
      ),
    );
  }

  Widget _buildVerticalHardcover(
    BuildContext context, {
    required ThemeData theme,
    required PaperPalette paper,
    required bool dark,
  }) {
    final isTouch =
        theme.platform == TargetPlatform.android ||
        theme.platform == TargetPlatform.iOS;

    const coverRadius = BorderRadius.all(Radius.circular(20));
    final coverShape = squircleShape(20);

    Widget coverSurface = AnimatedContainer(
      duration: const Duration(milliseconds: 190),
      curve: LiquidCurves.liquidEase,
      transform: Matrix4.translationValues(0, _hovered ? -3.5 : 0, 0),
      decoration: BoxDecoration(
        borderRadius: coverRadius,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [paper.surfaceCardTop, paper.surfaceCardBottom],
        ),
        boxShadow: _hovered
            ? paper.shelfBookHoverShadows
            : paper.shelfBookShadows,
      ),
      child: CustomPaint(
        foregroundPainter: WaterDropRimPainter(
          shape: coverShape,
          dark: dark,
          hovered: _hovered,
          accent: theme.colorScheme.primary,
          refractColor: paper.tokens.refractRgb,
        ),
        child: ClipRRect(
          borderRadius: coverRadius,
          child: LayoutBuilder(
            builder: (context, box) {
              final narrow = box.maxWidth < 185 || widget.compact;
              final spineInset = narrow ? 10.0 : 12.0;
              final titleSize = narrow ? 15.5 : 18.0;
              final metaSize = narrow ? 10.8 : 11.5;
              final showMenuAlways = isTouch && widget.onMenuPressed != null;

              return Stack(
                fit: StackFit.expand,
                children: [
                  // 1) Tactile book-spine groove crease + top specular rim sheen
                  Positioned.fill(
                    child: IgnorePointer(
                      child: CustomPaint(
                        painter: _HardcoverOpticalOverlayPainter(
                          dark: dark,
                          spineInset: spineInset,
                          spineShadow: paper.spineShadow,
                          spineHighlight: paper.spineHighlight,
                          topSheen: paper.specularTopColor,
                          hovered: _hovered,
                        ),
                      ),
                    ),
                  ),

                  // 2) Cover editorial layout: centered bold title (or PDF doc thumbnail) + quiet footer metadata
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      spineInset + (narrow ? 10 : 14),
                      narrow ? 12 : 14,
                      narrow ? 11 : 14,
                      narrow ? 11 : 13,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(height: narrow ? 14 : 18),
                        Expanded(
                          child: Center(
                            child: widget.isPdf
                                ? Container(
                                    width: narrow ? 72 : 84,
                                    height: narrow ? 88 : 102,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 12,
                                    ),
                                    decoration: BoxDecoration(
                                      color: dark
                                          ? const Color(0x2E74A8FF)
                                          : const Color(0xFFE6EEFC),
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Container(
                                          width: 28,
                                          height: 3,
                                          decoration: BoxDecoration(
                                            color: dark
                                                ? Colors.white.withValues(
                                                    alpha: 0.24,
                                                  )
                                                : const Color(0xFFCAD7EE),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        Text(
                                          widget.title,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          textAlign: TextAlign.center,
                                          style: EditorialStyle.bookCoverTitle(
                                            context,
                                            size: narrow ? 12.5 : 13.5,
                                          ).copyWith(
                                            fontWeight: FontWeight.w700,
                                            height: 1.2,
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        Container(
                                          width: 22,
                                          height: 3,
                                          decoration: BoxDecoration(
                                            color: dark
                                                ? Colors.white.withValues(
                                                    alpha: 0.20,
                                                  )
                                                : const Color(0xFFCAD7EE),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                        ),
                                      ],
                                    ),
                                  )
                                : Padding(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: narrow ? 2 : 6,
                                    ),
                                    child: Text(
                                      widget.title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                      style: EditorialStyle.bookCoverTitle(
                                        context,
                                        size: titleSize,
                                      ).copyWith(
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: -0.35,
                                        height: 1.24,
                                      ),
                                    ),
                                  ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: Text(
                                widget.countLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: metaSize,
                                  fontWeight: FontWeight.w400,
                                  color: _hovered ? paper.ink : paper.inkMuted,
                                  height: 1.2,
                                ),
                              ),
                            ),
                            if (widget.modifiedLabel.isNotEmpty) ...[
                              const SizedBox(width: 4),
                              Flexible(
                                flex: 0,
                                child: Text(
                                  widget.modifiedLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: EditorialStyle.tabular(
                                    TextStyle(
                                      fontSize: metaSize,
                                      fontWeight: FontWeight.w400,
                                      color: paper.inkSubtle,
                                      height: 1.2,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),

                  // 3) Top-right badges (PDF micro-pill, favorite gold star, subtle hover menu)
                  Positioned(
                    top: narrow ? 9 : 11,
                    right: narrow ? 9 : 11,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.isPdf) _buildPdfMicroBadge(paper),
                        if (widget.starred) ...[
                          if (widget.isPdf) const SizedBox(width: 6),
                          Icon(
                            Icons.star_rounded,
                            size: narrow ? 16 : 18,
                            color: paper.coverStarGold,
                          ),
                        ],
                        if (widget.onMenuPressed != null) ...[
                          if (widget.isPdf || widget.starred)
                            const SizedBox(width: 4),
                          AnimatedOpacity(
                            duration: const Duration(milliseconds: 150),
                            opacity: _hovered
                                ? 0.94
                                : (showMenuAlways ? 0.52 : 0.0),
                            child: Tooltip(
                              message: widget.menuTooltip,
                              child: Semantics(
                                button: true,
                                label: widget.menuTooltip.isNotEmpty
                                    ? widget.menuTooltip
                                    : 'More',
                                child: MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  child: GestureDetector(
                                    key: widget.menuButtonKey,
                                    behavior: HitTestBehavior.opaque,
                                    onTap: widget.onMenuPressed,
                                    child: Container(
                                      width: 26,
                                      height: 26,
                                      decoration: BoxDecoration(
                                        color: dark
                                            ? Colors.white.withValues(alpha: 0.10)
                                            : Colors.white.withValues(alpha: 0.90),
                                        borderRadius: BorderRadius.circular(999),
                                        boxShadow: paper.waterDropThumbShadows,
                                      ),
                                      alignment: Alignment.center,
                                      child: Icon(
                                        Icons.more_horiz_rounded,
                                        size: 15,
                                        color: paper.inkMuted,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );

    return AspectRatio(
      aspectRatio: widget.aspectRatio,
      child: SpringPressScale(
        pressedScale: 0.968,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) {
            if (!_hovered) setState(() => _hovered = true);
          },
          onExit: (_) {
            if (_hovered) setState(() => _hovered = false);
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onLongPress: widget.onLongPress,
            onSecondaryTapDown: widget.onSecondaryTapDown,
            child: coverSurface,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;

    Widget card;
    if (widget.verticalCover) {
      card = _buildVerticalHardcover(
        context,
        theme: theme,
        paper: paper,
        dark: dark,
      );
    } else {
      final accent = dark
          ? Color.lerp(widget.spineColor, Colors.white, 0.16)!
          : widget.spineColor;
      final subtitle = widget.modifiedLabel.isNotEmpty
          ? '${widget.countLabel} · ${widget.modifiedLabel}'
          : widget.countLabel;
      card = MouseRegion(
        onEnter: (_) {
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: SpringTactileSurface(
          radius: 16,
          glowColor: accent,
          borderSide: BorderSide(
            color: _hovered ? paper.glassBorderHover : paper.glassBorder,
            width: 1.0,
          ),
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          onSecondaryTapDown: widget.onSecondaryTapDown,
          padding: EdgeInsets.zero,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              14,
              widget.compact ? 11 : 13,
              12,
              widget.compact ? 11 : 13,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (widget.avatar != null) ...[
                  widget.avatar!,
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              widget.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: EditorialStyle.bookCoverTitle(
                                context,
                                size: 14.8,
                              ),
                            ),
                          ),
                          if (widget.isPdf) ...[
                            const SizedBox(width: 6),
                            _buildPdfMicroBadge(paper),
                          ],
                          if (widget.starred) ...[
                            const SizedBox(width: 4),
                            Icon(
                              Icons.star_rounded,
                              size: 15,
                              color: paper.coverStarGold,
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3.5),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 12,
                          color: _hovered ? paper.ink : paper.inkMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.onMenuPressed != null) ...[
                  const SizedBox(width: 2),
                  SubtleRowMenuButton(
                    tooltip: widget.menuTooltip,
                    onTap: widget.onMenuPressed!,
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    if (widget.menuTooltip.isNotEmpty && widget.onMenuPressed == null) {
      card = Semantics(label: widget.menuTooltip, child: card);
    }
    return card;
  }
}

/// Paints the tactile vertical hardcover book-spine groove crease and top
/// optical specular sheen across the book cover surface.
class _HardcoverOpticalOverlayPainter extends CustomPainter {
  const _HardcoverOpticalOverlayPainter({
    required this.dark,
    required this.spineInset,
    required this.spineShadow,
    required this.spineHighlight,
    required this.topSheen,
    required this.hovered,
  });

  final bool dark;
  final double spineInset;
  final Color spineShadow;
  final Color spineHighlight;
  final Color topSheen;
  final bool hovered;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    // 1) Subtle convex spine contour band on the far left edge (0 -> spineInset)
    final spineRect = Rect.fromLTWH(0, 0, spineInset, size.height);
    canvas.drawRect(
      spineRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: dark
              ? [
                  Colors.white.withValues(alpha: 0.05),
                  Colors.white.withValues(alpha: 0.015),
                  Colors.black.withValues(alpha: 0.20),
                ]
              : [
                  const Color(0xFF9EB0CF).withValues(alpha: 0.14),
                  Colors.white.withValues(alpha: 0.24),
                  const Color(0xFF7D92B8).withValues(alpha: 0.08),
                ],
          stops: const [0.0, 0.45, 1.0],
        ).createShader(spineRect),
    );

    // 2) Crisp 1px spine hinge groove shadow + adjacent specular highlight line
    canvas.drawLine(
      Offset(spineInset, 0),
      Offset(spineInset, size.height),
      Paint()
        ..color = spineShadow
        ..strokeWidth = 1.0,
    );
    canvas.drawLine(
      Offset(spineInset + 1.0, 0),
      Offset(spineInset + 1.0, size.height),
      Paint()
        ..color = spineHighlight
        ..strokeWidth = 1.0,
    );

    // 3) Top specular optical rim sheen (crisp white light in light mode;
    //    Obsidian Aurora crescent sheen in dark mode)
    final topRect = Rect.fromLTWH(0, 0, size.width, 2.0);
    canvas.drawLine(
      const Offset(8, 0.75),
      Offset(size.width - 12, 0.75),
      Paint()
        ..strokeWidth = 1.1
        ..shader = LinearGradient(
          colors: [
            topSheen.withValues(alpha: 0.0),
            topSheen.withValues(alpha: hovered ? 0.96 : 0.78),
            topSheen.withValues(alpha: 0.0),
          ],
          stops: const [0.0, 0.5, 1.0],
        ).createShader(topRect),
    );
  }

  @override
  bool shouldRepaint(covariant _HardcoverOpticalOverlayPainter old) =>
      old.dark != dark ||
      old.spineInset != spineInset ||
      old.spineShadow != spineShadow ||
      old.spineHighlight != spineHighlight ||
      old.topSheen != topSheen ||
      old.hovered != hovered;
}

/// Editorial note card with title, multi-line readable excerpt and subtle date.
class PaperStationeryNoteCard extends StatelessWidget {
  const PaperStationeryNoteCard({
    super.key,
    required this.title,
    required this.excerpt,
    required this.dateLabel,
    this.kindLabel = '',
    this.avatar,
    required this.onTap,
    required this.onLongPress,
    required this.onSecondaryTapDown,
    this.onMenuPressed,
    this.menuButtonKey,
    this.menuTooltip = '',
    this.bookLabel,
    this.accentColor,
    this.starred = false,
    this.compact = false,
  });

  final String title;
  final String excerpt;
  final String dateLabel;
  final String kindLabel;
  final String? bookLabel;
  final Widget? avatar;
  final Color? accentColor;
  final bool starred;
  final bool compact;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final GestureTapDownCallback onSecondaryTapDown;
  final VoidCallback? onMenuPressed;
  final Key? menuButtonKey;
  final String menuTooltip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final tint = accentColor ?? theme.colorScheme.primary;
    final cleanExcerpt = excerpt.trim().replaceAll(RegExp(r'\s+'), ' ');
    final hasExcerpt = cleanExcerpt.isNotEmpty;

    if (compact) {
      return SpringTactileSurface(
        radius: 14,
        glowColor: tint,
        borderSide: BorderSide(color: paper.hairline, width: 1),
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTapDown: onSecondaryTapDown,
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (starred) ...[
                        const SizedBox(width: 6),
                        Icon(
                          Icons.star_rounded,
                          size: 14,
                          color: paper.amberGlow,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3.5),
                  Text(
                    [
                      if (hasExcerpt) cleanExcerpt,
                      dateLabel,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: paper.inkMuted,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return SpringTactileSurface(
      radius: 16,
      glowColor: tint,
      borderSide: BorderSide(color: paper.hairline, width: 1),
      onTap: onTap,
      onLongPress: onLongPress,
      onSecondaryTapDown: onSecondaryTapDown,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    height: 1.32,
                  ),
                ),
              ),
              if (starred) ...[
                const SizedBox(width: 6),
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    Icons.star_rounded,
                    size: 15,
                    color: paper.amberGlow,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          if (hasExcerpt)
            Text(
              cleanExcerpt,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: EditorialStyle.stationeryExcerpt(context),
            )
          else
            UiText(
              'Blank manuscript — tap to start writing...',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: EditorialStyle.stationeryExcerpt(context).copyWith(
                color: paper.inkSubtle,
              ),
            ),
          const SizedBox(height: 9),
          Row(
            children: [
              if (bookLabel != null && bookLabel!.isNotEmpty) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: paper.subtleFill,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    bookLabel!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: paper.inkMuted,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Text(
                dateLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: EditorialStyle.tabular(
                  theme.textTheme.labelSmall?.copyWith(
                    fontSize: 11.2,
                    color: paper.inkSubtle,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Native geometric physics loaders
// Zero external assets, zero idle ticker when unmounted or reduced-motion.
// ---------------------------------------------------------------------------

class _LdrsTickerHost extends StatefulWidget {
  const _LdrsTickerHost({
    required this.width,
    required this.height,
    required this.duration,
    required this.painterBuilder,
  });

  final double width;
  final double height;
  final Duration duration;
  final CustomPainter Function(double progress) painterBuilder;

  @override
  State<_LdrsTickerHost> createState() => _LdrsTickerHostState();
}

class _LdrsTickerHostState extends State<_LdrsTickerHost>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  bool _animating = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncMotion();
  }

  @override
  void didUpdateWidget(covariant _LdrsTickerHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _controller.duration = widget.duration;
      if (_animating) {
        _controller.repeat();
      }
    }
    _syncMotion();
  }

  void _syncMotion() {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduceMotion) {
      if (_animating) {
        _controller.stop();
        _animating = false;
      }
      _controller.value = 0.22;
    } else if (!_animating) {
      _animating = true;
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox(
        width: widget.width,
        height: widget.height,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) => CustomPaint(
            painter: widget.painterBuilder(_controller.value),
          ),
        ),
      ),
    );
  }
}

Duration _ldrsDuration(double baseSeconds, double speed) {
  final safeSpeed = speed.clamp(0.2, 5.0);
  return Duration(milliseconds: ((baseSeconds * 1000) / safeSpeed).round());
}

class LdrsWaveform extends StatelessWidget {
  const LdrsWaveform({
    super.key,
    this.size = 20,
    this.strokeWidth = 2.3,
    this.speed = 1.0,
    this.color,
  });

  final double size;
  final double strokeWidth;
  final double speed;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return _LdrsTickerHost(
      width: size,
      height: size * 0.9,
      duration: _ldrsDuration(1.0, speed),
      painterBuilder: (t) => _LdrsWaveformPainter(
        progress: t,
        strokeWidth: strokeWidth,
        color: color ?? scheme.primary,
      ),
    );
  }
}

class _LdrsWaveformPainter extends CustomPainter {
  const _LdrsWaveformPainter({
    required this.progress,
    required this.strokeWidth,
    required this.color,
  });

  final double progress;
  final double strokeWidth;
  final Color color;

  static const _offsets = <double>[-0.45, -0.30, -0.15, 0.0];

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    final usableWidth = math.max(0.0, size.width - strokeWidth);
    final step = usableWidth / 3.0;
    final cy = size.height / 2.0;
    final maxHalf = math.max(
      strokeWidth * 0.6,
      (size.height - strokeWidth) / 2,
    );

    for (var i = 0; i < 4; i++) {
      final phase = (progress + _offsets[i]) % 1.0;
      final wave = 0.5 - 0.5 * math.cos(phase * math.pi * 2);
      final scale = 0.28 + 0.72 * wave;
      final half = maxHalf * scale;
      final x = strokeWidth / 2 + step * i;
      canvas.drawLine(Offset(x, cy - half), Offset(x, cy + half), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _LdrsWaveformPainter old) =>
      old.progress != progress ||
      old.color != color ||
      old.strokeWidth != strokeWidth;
}

class LdrsOrbit extends StatelessWidget {
  const LdrsOrbit({
    super.key,
    this.size = 22,
    this.speed = 1.4,
    this.color,
    this.secondaryColor,
  });

  final double size;
  final double speed;
  final Color? color;
  final Color? secondaryColor;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    return _LdrsTickerHost(
      width: size,
      height: size * 0.56,
      duration: _ldrsDuration(1.5, speed),
      painterBuilder: (t) => _LdrsOrbitPainter(
        progress: t,
        primary: color ?? scheme.primary,
        secondary: secondaryColor ?? paper.jade,
      ),
    );
  }
}

class _LdrsOrbitPainter extends CustomPainter {
  const _LdrsOrbitPainter({
    required this.progress,
    required this.primary,
    required this.secondary,
  });

  final double progress;
  final Color primary;
  final Color secondary;

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final amp = size.width * 0.28;
    final baseR = size.width * 0.16;

    final bodies = <({double depth, Offset center, double r, Color color})>[];
    for (var i = 0; i < 2; i++) {
      final angle = ((progress + i * 0.5) % 1.0) * math.pi * 2;
      final dx = math.cos(angle) * amp;
      final depth = 0.5 + 0.5 * math.sin(angle);
      final scale = 0.47368 + 0.52632 * depth;
      final alpha = 0.30 + 0.70 * depth;
      final baseColor = i == 0 ? primary : secondary;
      bodies.add((
        depth: depth,
        center: Offset(cx + dx, cy),
        r: baseR * scale,
        color: baseColor.withValues(alpha: alpha.clamp(0.0, 1.0)),
      ));
    }
    bodies.sort((a, b) => a.depth.compareTo(b.depth));
    final paint = Paint()..style = PaintingStyle.fill;
    for (final b in bodies) {
      paint.color = b.color;
      canvas.drawCircle(b.center, b.r, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _LdrsOrbitPainter old) =>
      old.progress != progress ||
      old.primary != primary ||
      old.secondary != secondary;
}

class LdrsHelix extends StatelessWidget {
  const LdrsHelix({
    super.key,
    this.size = 24,
    this.speed = 2.0,
    this.color,
    this.secondaryColor,
  });

  final double size;
  final double speed;
  final Color? color;
  final Color? secondaryColor;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    return _LdrsTickerHost(
      width: size,
      height: size,
      duration: _ldrsDuration(2.4, speed),
      painterBuilder: (t) => _LdrsHelixPainter(
        progress: t,
        primary: color ?? scheme.primary,
        secondary: secondaryColor ?? paper.jade,
        rungColor: paper.hairlineStrong,
      ),
    );
  }
}

class _LdrsHelixPainter extends CustomPainter {
  const _LdrsHelixPainter({
    required this.progress,
    required this.primary,
    required this.secondary,
    required this.rungColor,
  });

  final double progress;
  final Color primary;
  final Color secondary;
  final Color rungColor;

  @override
  void paint(Canvas canvas, Size size) {
    const slices = 6;
    final cx = size.width / 2;
    final amp = size.width * 0.30;
    final baseR = size.width / 12.5;
    final topPad = baseR * 1.3;
    final spanY = math.max(1.0, size.height - topPad * 2);

    final rungPaint = Paint()
      ..color = rungColor.withValues(alpha: 0.45)
      ..strokeWidth = 0.9
      ..style = PaintingStyle.stroke;

    final nodes = <({double depth, Offset pos, double r, Color color})>[];
    for (var s = 0; s < slices; s++) {
      final y = topPad + spanY * (s / (slices - 1));
      final phaseA = (progress - s / slices) % 1.0;
      final angleA = phaseA * math.pi * 2;
      final angleB = angleA + math.pi;

      final xA = cx + math.cos(angleA) * amp;
      final xB = cx + math.cos(angleB) * amp;
      canvas.drawLine(Offset(xA, y), Offset(xB, y), rungPaint);

      for (var strand = 0; strand < 2; strand++) {
        final angle = strand == 0 ? angleA : angleB;
        final x = strand == 0 ? xA : xB;
        final depth = 0.5 + 0.5 * math.sin(angle);
        final scale = 0.48 + 0.52 * depth;
        final alpha = 0.32 + 0.68 * depth;
        final c = strand == 0 ? primary : secondary;
        nodes.add((
          depth: depth,
          pos: Offset(x, y),
          r: baseR * scale,
          color: c.withValues(alpha: alpha.clamp(0.0, 1.0)),
        ));
      }
    }
    nodes.sort((a, b) => a.depth.compareTo(b.depth));
    final fill = Paint()..style = PaintingStyle.fill;
    for (final n in nodes) {
      fill.color = n.color;
      canvas.drawCircle(n.pos, n.r, fill);
    }
  }

  @override
  bool shouldRepaint(covariant _LdrsHelixPainter old) =>
      old.progress != progress ||
      old.primary != primary ||
      old.secondary != secondary;
}

class LdrsQuantum extends StatelessWidget {
  const LdrsQuantum({
    super.key,
    this.size = 24,
    this.speed = 1.75,
    this.color,
  });

  final double size;
  final double speed;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return _LdrsTickerHost(
      width: size,
      height: size,
      duration: _ldrsDuration(1.75, speed),
      painterBuilder: (t) => _LdrsQuantumPainter(
        progress: t,
        color: color ?? scheme.primary,
      ),
    );
  }
}

class _LdrsQuantumPainter extends CustomPainter {
  const _LdrsQuantumPainter({required this.progress, required this.color});

  final double progress;
  final Color color;

  static const _axisDegrees = <double>[
    0,
    36,
    72,
    90,
    144,
    180,
    216,
    252,
    300,
    324,
    335,
    290,
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final maxR = size.width * 0.40;
    final dotR = size.width * 0.072;
    final fill = Paint()..style = PaintingStyle.fill;

    final particles = <({double depth, Offset pos, double r, double alpha})>[];
    for (var i = 0; i < _axisDegrees.length; i++) {
      final axisRad = _axisDegrees[i] * math.pi / 180.0;
      final phase = ((progress - i / _axisDegrees.length) % 1.0) * math.pi * 2;
      final radial = math.cos(phase) * maxR;
      final depth = 0.5 + 0.5 * math.sin(phase);
      particles.add((
        depth: depth,
        pos: Offset(
          cx + math.cos(axisRad) * radial,
          cy + math.sin(axisRad) * radial,
        ),
        r: dotR * (0.48 + 0.52 * depth),
        alpha: (0.28 + 0.72 * depth).clamp(0.0, 1.0),
      ));
    }
    particles.sort((a, b) => a.depth.compareTo(b.depth));
    for (final p in particles) {
      fill.color = color.withValues(alpha: p.alpha);
      canvas.drawCircle(p.pos, p.r, fill);
    }
  }

  @override
  bool shouldRepaint(covariant _LdrsQuantumPainter old) =>
      old.progress != progress || old.color != color;
}

class LdrsNewtonsCradle extends StatelessWidget {
  const LdrsNewtonsCradle({
    super.key,
    this.size = 28,
    this.speed = 1.3,
    this.color,
  });

  final double size;
  final double speed;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    return _LdrsTickerHost(
      width: size,
      height: size * 0.78,
      duration: _ldrsDuration(1.4, speed),
      painterBuilder: (t) => _LdrsNewtonsCradlePainter(
        progress: t,
        color: color ?? scheme.primary,
        wireColor: paper.inkSubtle,
      ),
    );
  }
}

class _LdrsNewtonsCradlePainter extends CustomPainter {
  const _LdrsNewtonsCradlePainter({
    required this.progress,
    required this.color,
    required this.wireColor,
  });

  final double progress;
  final Color color;
  final Color wireColor;

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.width * 0.082;
    final pivotY = size.height * 0.14;
    final arm = size.height * 0.62;
    final startX = (size.width - r * 6) / 2;
    const maxAngle = 66 * math.pi / 180.0;

    var leftAngle = 0.0;
    var rightAngle = 0.0;
    if (progress < 0.25) {
      leftAngle = maxAngle * Curves.easeOutCubic.transform(progress / 0.25);
    } else if (progress < 0.50) {
      leftAngle =
          maxAngle *
          (1.0 - Curves.easeInCubic.transform((progress - 0.25) / 0.25));
    } else if (progress < 0.75) {
      rightAngle =
          -maxAngle * Curves.easeOutCubic.transform((progress - 0.50) / 0.25);
    } else {
      rightAngle =
          -maxAngle *
          (1.0 - Curves.easeInCubic.transform((progress - 0.75) / 0.25));
    }

    final wirePaint = Paint()
      ..color = wireColor.withValues(alpha: 0.42)
      ..strokeWidth = 0.85
      ..style = PaintingStyle.stroke;
    final bobPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    for (var i = 0; i < 4; i++) {
      final pivot = Offset(startX + i * r * 2, pivotY);
      final theta = i == 0
          ? leftAngle
          : i == 3
          ? rightAngle
          : 0.0;
      final bob = Offset(
        pivot.dx - math.sin(theta) * arm,
        pivot.dy + math.cos(theta) * arm,
      );
      canvas.drawLine(pivot, bob, wirePaint);
      canvas.drawCircle(bob, r, bobPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _LdrsNewtonsCradlePainter old) =>
      old.progress != progress || old.color != color;
}

class LdrsInfinity extends StatelessWidget {
  const LdrsInfinity({
    super.key,
    this.size = 28,
    this.strokeWidth = 2.3,
    this.speed = 1.3,
    this.color,
  });

  final double size;
  final double strokeWidth;
  final double speed;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return _LdrsTickerHost(
      width: size,
      height: size * 0.54,
      duration: _ldrsDuration(1.3, speed),
      painterBuilder: (t) => _LdrsInfinityPainter(
        progress: t,
        strokeWidth: strokeWidth,
        color: color ?? scheme.primary,
      ),
    );
  }
}

class _LdrsInfinityPainter extends CustomPainter {
  const _LdrsInfinityPainter({
    required this.progress,
    required this.strokeWidth,
    required this.color,
  });

  final double progress;
  final double strokeWidth;
  final Color color;

  Path _buildLemniscate(Size size) {
    final pad = strokeWidth;
    final w = math.max(4.0, size.width - pad * 2);
    final h = math.max(4.0, size.height - pad * 2);
    final cx = size.width / 2;
    final cy = size.height / 2;
    final rx = w / 2;
    final ry = h / 2;

    return Path()
      ..moveTo(cx, cy)
      ..cubicTo(cx + rx * 0.46, cy - ry, cx + rx, cy - ry, cx + rx, cy)
      ..cubicTo(cx + rx, cy + ry, cx + rx * 0.46, cy + ry, cx, cy)
      ..cubicTo(cx - rx * 0.46, cy - ry, cx - rx, cy - ry, cx - rx, cy)
      ..cubicTo(cx - rx, cy + ry, cx - rx * 0.46, cy + ry, cx, cy)
      ..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final path = _buildLemniscate(size);
    final trackPaint = Paint()
      ..color = color.withValues(alpha: 0.14)
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, trackPaint);

    final metrics = path.computeMetrics().toList();
    if (metrics.isEmpty) return;
    final metric = metrics.first;
    final total = metric.length;
    if (total <= 0) return;

    final segLen = total * 0.22;
    final start = (progress % 1.0) * total;
    final end = start + segLen;
    final activePaint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    if (end <= total) {
      canvas.drawPath(metric.extractPath(start, end), activePaint);
    } else {
      canvas.drawPath(metric.extractPath(start, total), activePaint);
      canvas.drawPath(metric.extractPath(0, end - total), activePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _LdrsInfinityPainter old) =>
      old.progress != progress ||
      old.color != color ||
      old.strokeWidth != strokeWidth;
}

// ---------------------------------------------------------------------------
// Transient wave & rim-glow celebration highlight (Zero idle GPU/CPU cost)
// ---------------------------------------------------------------------------

enum DistortionWaveTone { jade, amber }

class DistortionWaveBurst extends StatefulWidget {
  const DistortionWaveBurst({
    super.key,
    required this.child,
    this.triggerCount = 0,
    this.anticipating = false,
    this.tone = DistortionWaveTone.jade,
    this.radius = RecordingStyle.cardRadius,
    this.origin = Alignment.center,
  });

  final Widget child;
  final int triggerCount;
  final bool anticipating;
  final DistortionWaveTone tone;
  final double radius;
  final Alignment origin;

  @override
  State<DistortionWaveBurst> createState() => _DistortionWaveBurstState();
}

class _DistortionWaveBurstState extends State<DistortionWaveBurst>
    with SingleTickerProviderStateMixin {
  late final AnimationController _burstController;

  @override
  void initState() {
    super.initState();
    _burstController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1050),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() {
            _burstController.reset();
          });
        }
      });
  }

  @override
  void didUpdateWidget(covariant DistortionWaveBurst oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.triggerCount > oldWidget.triggerCount) {
      final reduceMotion =
          MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      if (!reduceMotion) {
        _burstController.forward(from: 0.0);
      }
    }
  }

  @override
  void dispose() {
    _burstController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    final sampleScale = math.min(dpr, 2.0) / 2.0;

    // Keep the widget tree shape invariant regardless of animation /
    // anticipating state so child gesture recognizers & focus nodes are never
    // unmounted mid-tap.
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _burstController,
        builder: (context, child) {
          final active = _burstController.isAnimating || widget.anticipating;
          return CustomPaint(
            foregroundPainter: active
                ? _DistortionWavePainter(
                    progress: _burstController.value,
                    bursting: _burstController.isAnimating,
                    anticipating: widget.anticipating,
                    paper: paper,
                    isDark: isDark,
                    tone: widget.tone,
                    cornerRadius: widget.radius,
                    origin: widget.origin,
                    sampleScale: sampleScale,
                  )
                : null,
            child: child,
          );
        },
        child: widget.child,
      ),
    );
  }
}

class _DistortionWavePainter extends CustomPainter {
  const _DistortionWavePainter({
    required this.progress,
    required this.bursting,
    required this.anticipating,
    required this.paper,
    required this.isDark,
    required this.tone,
    required this.cornerRadius,
    required this.origin,
    required this.sampleScale,
  });

  final double progress;
  final bool bursting;
  final bool anticipating;
  final PaperPalette paper;
  final bool isDark;
  final DistortionWaveTone tone;
  final double cornerRadius;
  final Alignment origin;
  final double sampleScale;

  static const _frontCurve = Cubic(0.22, 1.0, 0.36, 1.0);
  static const _lobeWeights = <double>[
    0.92,
    0.38,
    0.78,
    0.26,
    0.96,
    0.44,
    0.84,
    0.92,
  ];

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(cornerRadius));

    final primaryTone =
        tone == DistortionWaveTone.jade ? paper.jade : paper.amberGlow;
    final secondaryTone =
        tone == DistortionWaveTone.jade ? paper.amberGlow : paper.jade;

    canvas.save();
    canvas.clipRRect(rrect);

    final center = origin.withinRect(rect);
    final maxDiag = math.sqrt(
      size.width * size.width + size.height * size.height,
    );

    if (anticipating && !bursting) {
      final gatherR = math.min(size.width, size.height) * 0.52;
      final gatherPaint = Paint()
        ..shader = ui.Gradient.radial(
          center,
          math.max(12.0, gatherR),
          [
            primaryTone.withValues(alpha: isDark ? 0.12 : 0.065),
            secondaryTone.withValues(alpha: isDark ? 0.045 : 0.025),
            primaryTone.withValues(alpha: 0.0),
          ],
          const [0.0, 0.55, 1.0],
        );
      canvas.drawRect(rect, gatherPaint);

      final rimPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.15
        ..color = primaryTone.withValues(alpha: isDark ? 0.28 : 0.18);
      canvas.drawRRect(rrect.deflate(0.6), rimPaint);
      canvas.restore();
      return;
    }

    final eased = _frontCurve.transform(progress.clamp(0.0, 1.0));
    final envelope =
        math.sin(progress.clamp(0.0, 1.0) * math.pi) * (1.0 - progress * 0.36);
    final waveRadius = 8.0 + maxDiag * 0.90 * eased;
    final aberrationShift = (1.8 + 1.1 * sampleScale) * (1.0 - progress * 0.45);

    final bandWidth = math.max(16.0, maxDiag * 0.20);
    final innerStop =
        ((waveRadius - bandWidth) / math.max(1.0, waveRadius + bandWidth))
            .clamp(0.0, 0.85);
    final crestStop =
        (waveRadius / math.max(1.0, waveRadius + bandWidth)).clamp(
          innerStop + 0.04,
          0.96,
        );
    final washPaint = Paint()
      ..shader = ui.Gradient.radial(
        center,
        math.max(8.0, waveRadius + bandWidth),
        [
          primaryTone.withValues(alpha: 0.0),
          secondaryTone.withValues(
            alpha: (isDark ? 0.08 : 0.04) * envelope,
          ),
          primaryTone.withValues(
            alpha: (isDark ? 0.12 : 0.065) * envelope,
          ),
          primaryTone.withValues(alpha: 0.0),
        ],
        [0.0, innerStop, crestStop, 1.0],
      );
    canvas.drawRect(rect, washPaint);

    final leadPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = isDark ? 1.3 : 1.1
      ..color = primaryTone.withValues(
        alpha: ((isDark ? 0.40 : 0.24) * envelope).clamp(0.0, 1.0),
      );
    final trailPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = isDark ? 1.0 : 0.85
      ..color = secondaryTone.withValues(
        alpha: ((isDark ? 0.28 : 0.16) * envelope).clamp(0.0, 1.0),
      );
    canvas.drawCircle(center, waveRadius + aberrationShift, leadPaint);
    if (waveRadius > aberrationShift) {
      canvas.drawCircle(center, waveRadius - aberrationShift, trailPaint);
    }

    final sweepColors = <Color>[];
    final sweepStops = <double>[];
    for (var i = 0; i < _lobeWeights.length; i++) {
      final stop = i / (_lobeWeights.length - 1);
      final w = _lobeWeights[i];
      final base = i.isOdd ? secondaryTone : primaryTone;
      final rimAlpha =
          ((isDark ? 0.48 : 0.28) * envelope * w).clamp(0.0, 1.0);
      sweepColors.add(base.withValues(alpha: rimAlpha));
      sweepStops.add(stop);
    }
    final sweepShader = ui.Gradient.sweep(
      rect.center,
      sweepColors,
      sweepStops,
      TileMode.clamp,
      progress * math.pi * 0.55,
      math.pi * 2 + progress * math.pi * 0.55,
    );

    final softRimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = isDark ? 2.4 : 2.0
      ..maskFilter = MaskFilter.blur(
        BlurStyle.normal,
        1.4 + 0.8 * sampleScale,
      )
      ..shader = sweepShader;
    canvas.drawRRect(rrect.deflate(1.0), softRimPaint);

    final crispRimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..shader = sweepShader;
    canvas.drawRRect(rrect.deflate(0.6), crispRimPaint);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _DistortionWavePainter old) =>
      old.progress != progress ||
      old.bursting != bursting ||
      old.anticipating != anticipating ||
      old.isDark != isDark ||
      old.tone != tone;
}

/// Squircle tactile card/option/pill surface with underdamped spring physics,
/// haptic feedback, and zero idle tickers once settled.
class SpringTactileSurface extends StatefulWidget {
  const SpringTactileSurface({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTapDown,
    this.radius = RecordingStyle.cardRadius,
    this.fillColor,
    this.glowColor,
    this.padding,
    this.margin,
    this.elevation = 0.5,
    this.pressedScale = 0.97,
    this.enableHaptics = true,
    this.enabled = true,
    this.borderSide,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final GestureTapDownCallback? onSecondaryTapDown;
  final double radius;
  final Color? fillColor;
  final Color? glowColor;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double elevation;
  final double pressedScale;
  final bool enableHaptics;
  final bool enabled;
  final BorderSide? borderSide;

  @override
  State<SpringTactileSurface> createState() => _SpringTactileSurfaceState();
}

class _SpringTactileSurfaceState extends State<SpringTactileSurface>
    with TickerProviderStateMixin {
  static const _spring = SpringDescription(
    mass: 1.0,
    stiffness: 380.0,
    damping: 24.0,
  );

  late final AnimationController _scaleController;
  late final AnimationController _glowController;
  var _hovered = false;
  var _pressed = false;
  Offset? _pressOrigin;

  bool get _interactive =>
      widget.enabled &&
      (widget.onTap != null ||
          widget.onLongPress != null ||
          widget.onSecondaryTapDown != null);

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

  void _onPointerDown(PointerDownEvent event) {
    if (!_interactive) return;
    _pressed = true;
    _pressOrigin = event.localPosition;
    if (widget.enableHaptics) {
      HapticFeedback.selectionClick();
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      _scaleController.value = widget.pressedScale;
      _glowController.value = 1.0;
      return;
    }
    _scaleController.animateTo(
      widget.pressedScale,
      duration: const Duration(milliseconds: 85),
      curve: Curves.easeOutCubic,
    );
    _glowController.forward();
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!_pressed || _pressOrigin == null) return;
    if ((event.localPosition - _pressOrigin!).distance > 12.0) {
      _release();
    }
  }

  void _release() {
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
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final accent = widget.glowColor ?? theme.colorScheme.primary;
    final shape = squircleShape(
      widget.radius,
      side: widget.borderSide ?? BorderSide.none,
    );
    final baseFill = widget.fillColor ?? paper.surface;
    final fill = _hovered && _interactive
        ? Color.alphaBlend(
            accent.withValues(alpha: dark ? 0.05 : 0.02),
            baseFill,
          )
        : baseFill;

    Widget body = AnimatedBuilder(
      animation: Listenable.merge([_scaleController, _glowController]),
      builder: (context, child) {
        final scale = _scaleController.value.clamp(0.90, 1.04);
        final painted = CustomPaint(
          foregroundPainter: SquircleRimGlowPainter(
            shape: shape,
            dark: dark,
            glowColor: accent,
            glowProgress: _glowController.value,
            touchPosition: _pressOrigin,
            hovered: _hovered && _interactive,
          ),
          child: DecoratedBox(
            decoration: ShapeDecoration(
              shape: shape,
              color: fill,
              shadows: widget.elevation <= 0
                  ? null
                  : [
                      BoxShadow(
                        color: (dark ? Colors.black : const Color(0xFF2B3B6B))
                            .withValues(
                              alpha:
                                  (dark ? 0.30 : 0.055) *
                                  (widget.elevation <= 0.65
                                      ? 1.0
                                      : widget.elevation) *
                                  (_hovered ? 1.3 : 1.0),
                            ),
                        blurRadius: 18,
                        offset: const Offset(0, 5),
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
          scale: _interactive ? scale : 1.0,
          alignment: Alignment.center,
          child: painted,
        );
      },
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: widget.padding ?? EdgeInsets.zero,
          child: widget.child,
        ),
      ),
    );

    if (_interactive) {
      body = Semantics(
        button: widget.onTap != null,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: (_) => _release(),
          onPointerCancel: (_) => _release(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onLongPress: widget.onLongPress,
            onSecondaryTapDown: widget.onSecondaryTapDown,
            child: body,
          ),
        ),
      );
    }

    final wrapped = RepaintBoundary(
      child: MouseRegion(
        cursor: _interactive ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) {
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: body,
      ),
    );

    if (widget.margin == null) return wrapped;
    return Padding(padding: widget.margin!, child: wrapped);
  }
}

/// Option descriptor for [SpringSegmentedPill].
class SpringSegmentItem<T> {
  const SpringSegmentItem({
    required this.value,
    this.label,
    this.icon,
    this.selectedIcon,
    this.tooltip,
    this.itemKey,
    this.wrapper,
  });

  final T value;
  final String? label;
  final IconData? icon;
  final IconData? selectedIcon;
  final String? tooltip;
  final Key? itemKey;
  final Widget Function(BuildContext context, Widget child)? wrapper;
}

/// Segmented switch with physically-overshooting underdamped spring thumb.
/// Zero idle tickers once settled.
class SpringSegmentedPill<T> extends StatefulWidget {
  const SpringSegmentedPill({
    super.key,
    required this.items,
    required this.selected,
    required this.onChanged,
    this.expand = false,
    this.compact = false,
    this.height,
    this.itemWidth,
    this.trackColor,
    this.thumbColor,
    this.activeTextColor,
    this.inactiveTextColor,
    this.showTrack = true,
    this.trackRadius = 999.0,
    this.thumbRadius = 999.0,
    this.thumbShadows,
    this.allowReselect = false,
    this.innerPadding = const EdgeInsets.all(3),
    this.activeFontWeight = FontWeight.w600,
  });

  final List<SpringSegmentItem<T>> items;
  final T selected;
  final ValueChanged<T> onChanged;
  final bool expand;
  final bool compact;
  final double? height;
  final double? itemWidth;
  final Color? trackColor;
  final Color? thumbColor;
  final Color? activeTextColor;
  final Color? inactiveTextColor;
  final bool showTrack;
  final double trackRadius;
  final double thumbRadius;
  final List<BoxShadow>? thumbShadows;
  final bool allowReselect;
  final EdgeInsetsGeometry innerPadding;
  final FontWeight activeFontWeight;

  @override
  State<SpringSegmentedPill<T>> createState() => _SpringSegmentedPillState<T>();
}

class _SpringSegmentedPillState<T> extends State<SpringSegmentedPill<T>>
    with SingleTickerProviderStateMixin {
  static const _spring = LiquidSpring.snappy;

  late final AnimationController _posController;

  int get _selectedIndex {
    final idx = widget.items.indexWhere((e) => e.value == widget.selected);
    return idx < 0 ? 0 : idx;
  }

  @override
  void initState() {
    super.initState();
    _posController = AnimationController.unbounded(
      vsync: this,
      value: _selectedIndex.toDouble(),
    );
  }

  @override
  void didUpdateWidget(covariant SpringSegmentedPill<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextIdx = _selectedIndex.toDouble();
    final oldIdx = oldWidget.items.indexWhere(
      (e) => e.value == oldWidget.selected,
    );
    if (oldIdx != _selectedIndex ||
        oldWidget.items.length != widget.items.length) {
      if (!mounted) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        _posController.value = nextIdx;
      } else {
        final start = _posController.value.clamp(
          0.0,
          math.max(0, widget.items.length - 1).toDouble(),
        );
        final sim = SpringSimulation(_spring, start, nextIdx, 0.0);
        _posController.animateWith(sim);
      }
    }
  }

  @override
  void dispose() {
    _posController.dispose();
    super.dispose();
  }

  double _estimateCompactSlotWidth(BuildContext context) {
    if (widget.itemWidth != null) return widget.itemWidth!;
    final hasAnyLabel = widget.items.any((e) => (e.label ?? '').isNotEmpty);
    if (!hasAnyLabel) return widget.compact ? 36.0 : 42.0;
    final hasAnyIcon = widget.items.any((e) => e.icon != null);
    var maxUnits = 2.0;
    for (final item in widget.items) {
      final text = item.label ?? '';
      var units = 0.0;
      for (final rune in text.runes) {
        units += rune > 0x2E80 ? 1.0 : 0.62;
      }
      if (units > maxUnits) maxUnits = units;
    }
    final fontSize = widget.compact ? 12.2 : 13.0;
    final iconSpace = hasAnyIcon ? 18.0 : 0.0;
    final paddingSpace = widget.compact ? 22.0 : 28.0;
    return (maxUnits * fontSize + iconSpace + paddingSpace).clamp(
      widget.compact ? 54.0 : 68.0,
      144.0,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final count = widget.items.length;
    final h = widget.height ?? (widget.compact ? 35.0 : 40.0);
    final trackFill =
        widget.trackColor ?? (dark ? paper.subtleFill : paper.sidebar);
    final thumbFill = widget.thumbColor ?? paper.elevated;
    final activeColor = widget.activeTextColor ?? paper.ink;
    final inactiveColor = widget.inactiveTextColor ?? paper.inkMuted;

    final rawSlotWidth =
        widget.expand ? null : _estimateCompactSlotWidth(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final desiredWidth =
            rawSlotWidth != null ? (rawSlotWidth * count + 6) : double.infinity;
        final constrainedNarrow =
            constraints.hasBoundedWidth && constraints.maxWidth < desiredWidth;
        final effectiveExpand = widget.expand || constrainedNarrow;
        final ultraTight =
            constraints.hasBoundedWidth && constraints.maxWidth < count * 68;

        Widget buildSlot(SpringSegmentItem<T> item) {
          final isSelected = item.value == widget.selected;
          final fg = isSelected ? activeColor : inactiveColor;
          final iconData =
              isSelected ? (item.selectedIcon ?? item.icon) : item.icon;
          final hasLabel = (item.label ?? '').isNotEmpty;

          Widget content = Center(
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: ultraTight ? 3 : (widget.compact ? 6 : 10),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (iconData != null)
                    Icon(
                      iconData,
                      size: widget.compact ? 15.5 : 17.0,
                      color: fg,
                    ),
                  if (iconData != null && hasLabel)
                    SizedBox(width: ultraTight ? 3 : (widget.compact ? 4 : 6)),
                  if (hasLabel)
                    Flexible(
                      child: Text(
                        item.label!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: widget.compact ? 12.2 : 13.0,
                          fontWeight: isSelected
                              ? widget.activeFontWeight
                              : FontWeight.w500,
                          color: fg,
                          height: 1.15,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );

          Widget tappable = SpringPressScale(
            pressedScale: 0.94,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                key: item.itemKey,
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (widget.allowReselect || !isSelected) {
                    HapticFeedback.selectionClick();
                    widget.onChanged(item.value);
                  }
                },
                child: content,
              ),
            ),
          );

          if (item.tooltip != null && item.tooltip!.isNotEmpty) {
            tappable = Tooltip(message: item.tooltip!, child: tappable);
          }

          if (item.wrapper != null) {
            tappable = item.wrapper!(context, tappable);
          }

          if (effectiveExpand) {
            return Expanded(child: tappable);
          }
          return SizedBox(
            width: rawSlotWidth,
            height: double.infinity,
            child: tappable,
          );
        }

        final stack = Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: FractionallySizedBox(
                alignment: AlignmentDirectional.centerStart,
                widthFactor: 1 / count,
                heightFactor: 1,
                child: AnimatedBuilder(
                  animation: _posController,
                  builder: (context, child) {
                    final offset = count <= 1
                        ? 0.0
                        : _posController.value.clamp(-.08, count - 1 + .08);
                    return FractionalTranslation(
                      translation: Offset(
                        Directionality.of(context) == TextDirection.rtl
                            ? -offset
                            : offset,
                        0,
                      ),
                      child: child,
                    );
                  },
                  child: RepaintBoundary(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: thumbFill,
                        borderRadius: BorderRadius.circular(widget.thumbRadius),
                        border: Border.all(
                          color: dark
                              ? Colors.white.withValues(alpha: .10)
                              : paper.tokens.borderRgb.withValues(alpha: .14),
                          width: .85,
                        ),
                        boxShadow:
                            widget.thumbShadows ?? paper.waterDropThumbShadows,
                      ),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
            ),
            Row(
              mainAxisSize:
                  effectiveExpand ? MainAxisSize.max : MainAxisSize.min,
              children: [for (final item in widget.items) buildSlot(item)],
            ),
          ],
        );

        final inner = SizedBox(
          height: h,
          width: effectiveExpand ? double.infinity : desiredWidth,
          child: Padding(padding: widget.innerPadding, child: stack),
        );

        if (!widget.showTrack) return inner;

        return DecoratedBox(
          decoration: BoxDecoration(
            color: trackFill,
            borderRadius: BorderRadius.circular(widget.trackRadius),
          ),
          child: inner,
        );
      },
    );
  }
}

/// Precision Studio segmented switch (`height: 40.0`, or lighter `soft` style).
class CloudGlassSegmentedBar<T> extends StatelessWidget {
  const CloudGlassSegmentedBar({
    super.key,
    required this.items,
    required this.selected,
    required this.onChanged,
    this.allowReselect = false,
    this.expand = true,
    this.soft = false,
  });

  final List<SpringSegmentItem<T>> items;
  final T selected;
  final ValueChanged<T> onChanged;
  final bool allowReselect;
  final bool expand;
  final bool soft;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final trackColor = paper.slotTrackFill;
    final borderColor = dark
        ? const Color(0x1EFFFFFF)
        : const Color(0x70FFFFFF);
    final trackRadius = soft ? 999.0 : 14.0;
    final thumbRadius = soft ? 999.0 : 11.0;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: trackColor,
        borderRadius: BorderRadius.circular(trackRadius),
        border: Border.all(
          color: borderColor,
          width: 1.0,
        ),
      ),
      child: SpringSegmentedPill<T>(
        items: items,
        selected: selected,
        onChanged: onChanged,
        expand: expand,
        showTrack: false,
        height: soft ? 38.0 : 40.0,
        innerPadding: EdgeInsets.all(soft ? 3.5 : 3),
        trackRadius: trackRadius,
        thumbRadius: thumbRadius,
        thumbColor: paper.slotThumbFill,
        activeTextColor: paper.ink,
        inactiveTextColor: paper.inkMuted,
        activeFontWeight: FontWeight.w600,
        allowReselect: allowReselect,
        thumbShadows: paper.waterDropThumbShadows,
      ),
    );
  }
}

/// Water-drop Micro-Crystal primary workspace panel (`22px` radius, clean
/// flat internal list dividers, zero hard grey frames).
class CloudGlassPanel extends StatelessWidget {
  const CloudGlassPanel({
    super.key,
    required this.child,
    this.librarySurface = false,
    this.headerLeading,
    this.headerTrailing,
    this.radius = 22.0,
    this.padding,
    this.margin,
    this.expandBody = false,
    this.headerPadding = const EdgeInsets.symmetric(horizontal: 18),
    this.clipBehavior = Clip.antiAlias,
  });

  final Widget child;
  final bool librarySurface;
  final Widget? headerLeading;
  final Widget? headerTrailing;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final bool expandBody;
  final EdgeInsetsGeometry headerPadding;
  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final hasHeader = headerLeading != null || headerTrailing != null;
    final borderRadius = BorderRadius.circular(radius);

    Widget body = padding != null
        ? Padding(padding: padding!, child: child)
        : child;

    if (hasHeader) {
      body = Column(
        mainAxisSize: expandBody ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 48,
            child: Padding(
              padding: headerPadding,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (headerLeading != null)
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: headerLeading!,
                      ),
                    )
                  else
                    const Spacer(),
                  if (headerLeading != null && headerTrailing != null)
                    const SizedBox(width: 8),
                  ?headerTrailing,
                ],
              ),
            ),
          ),
          const SizedBox(height: 4),
          if (expandBody)
            Expanded(child: body)
          else
            Flexible(fit: FlexFit.loose, child: body),
        ],
      );
    }

    final dark = Theme.of(context).brightness == Brightness.dark;
    final panelShape = squircleShape(radius);
    final panel = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: librarySurface
              ? [paper.tokens.libraryCardTop, paper.tokens.surfaceCardBottom]
              : [paper.surfacePanelTop, paper.surfacePanelBottom],
        ),
        borderRadius: borderRadius,
        boxShadow: paper.waterDropCardShadows,
      ),
      child: CustomPaint(
        foregroundPainter: WaterDropRimPainter(
          shape: panelShape,
          dark: dark,
          refractColor: paper.tokens.refractRgb,
        ),
        child: ClipRRect(
          borderRadius: borderRadius,
          clipBehavior: clipBehavior,
          child: Material(type: MaterialType.transparency, child: body),
        ),
      ),
    );

    if (margin == null) return panel;
    return Padding(padding: margin!, child: panel);
  }
}

/// Precision Studio compact action button (`10px` radius).
class CloudGlassCapsuleButton extends StatefulWidget {
  const CloudGlassCapsuleButton({
    super.key,
    this.label,
    this.icon,
    this.onTap,
    this.primary = false,
    this.selected = false,
    this.subtle = false,
    this.danger = false,
    this.height = 32.0,
    this.borderRadius = 999.0,
    this.tooltip,
    this.trailing,
    this.localizeLabel = true,
    this.padding,
  });

  final String? label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool primary;
  final bool selected;
  final bool subtle;
  final bool danger;
  final double height;
  final double borderRadius;
  final String? tooltip;
  final Widget? trailing;
  final bool localizeLabel;
  final EdgeInsetsGeometry? padding;

  @override
  State<CloudGlassCapsuleButton> createState() =>
      _CloudGlassCapsuleButtonState();
}

class _CloudGlassCapsuleButtonState extends State<CloudGlassCapsuleButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final enabled = widget.onTap != null;
    final rawLabel = widget.label ?? '';
    final displayLabel =
        rawLabel.isNotEmpty && widget.localizeLabel
            ? uiLabel(context, rawLabel)
            : rawLabel;
    final iconOnly = displayLabel.isEmpty && widget.trailing == null;

    Color bg;
    Gradient? gradient;
    Color fg;
    Border? border;
    List<BoxShadow>? shadows;

    if (widget.primary) {
      final basePrimary = scheme.primary;
      bg = _hovered && enabled
          ? Color.lerp(
              basePrimary,
              dark ? Colors.black : Colors.white,
              0.08,
            )!
          : basePrimary;
      if (enabled) {
        gradient = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.lerp(bg, Colors.white, dark ? 0.05 : 0.12)!,
            bg,
          ],
        );
      }
      fg = scheme.onPrimary;
      border = dark
          ? Border.all(color: Colors.white.withValues(alpha: 0.20), width: 0.8)
          : null;
      if (enabled) {
        shadows = dark
            ? paper.waterDropPillShadows
            : [
                BoxShadow(
                  color: basePrimary.withValues(alpha: _hovered ? 0.28 : 0.20),
                  blurRadius: _hovered ? 16 : 12,
                  spreadRadius: -2,
                  offset: const Offset(0, 5),
                ),
              ];
      }
    } else if (widget.danger) {
      bg = _hovered && enabled
          ? paper.cinnabar.withValues(alpha: dark ? 0.22 : 0.12)
          : paper.cinnabar.withValues(alpha: dark ? 0.14 : 0.08);
      fg = paper.cinnabar;
      border = Border.all(
        color: paper.cinnabar.withValues(alpha: 0.24),
        width: 1,
      );
    } else if (widget.selected) {
      bg = paper.menuActiveFill;
      fg = paper.menuActiveInk;
      border = Border.all(
        color: paper.menuActiveBorder,
        width: 1,
      );
    } else if (widget.subtle) {
      bg = _hovered && enabled
          ? Color.alphaBlend(
              paper.ink.withValues(alpha: dark ? 0.06 : 0.04),
              paper.subtleFill,
            )
          : paper.subtleFill;
      fg = paper.ink;
      border = null;
    } else {
      bg = _hovered && enabled ? paper.elevated : paper.surfacePillWhiteTop;
      gradient = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          _hovered && enabled
              ? paper.surfacePillWhiteTop
              : paper.surfacePillWhiteTop,
          _hovered && enabled
              ? paper.surfacePillWhiteTop
              : paper.surfacePillWhiteBottom,
        ],
      );
      fg = paper.ink;
      border = Border.all(
        color: dark ? paper.refractBottomColor : paper.specularTopColor,
        width: 1,
      );
      if (enabled) {
        shadows = paper.waterDropPillShadows;
      }
    }

    if (!enabled) {
      fg = fg.withValues(alpha: 0.45);
      bg = bg.withValues(alpha: 0.65);
    }

    final effectivePadding =
        widget.padding ??
        EdgeInsets.symmetric(horizontal: iconOnly ? 8.0 : 14.0, vertical: 0);

    Widget pill = SpringPressScale(
      enabled: enabled,
      pressedScale: 0.95,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            curve: LiquidCurves.liquidEase,
            height: widget.height,
            constraints: BoxConstraints(minWidth: iconOnly ? widget.height : 0),
            padding: effectivePadding,
            decoration: BoxDecoration(
              color: gradient == null ? bg : null,
              gradient: gradient,
              borderRadius: BorderRadius.circular(widget.borderRadius),
              border: border,
              boxShadow: shadows,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (widget.icon != null)
                  Icon(widget.icon, size: 15, color: fg),
                if (widget.icon != null && displayLabel.isNotEmpty)
                  const SizedBox(width: 5.5),
                if (displayLabel.isNotEmpty)
                  Flexible(
                    child: Text(
                      displayLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: widget.primary || widget.selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: fg,
                        height: 1.15,
                      ),
                    ),
                  ),
                if (widget.trailing != null) ...[
                  const SizedBox(width: 4.5),
                  widget.trailing!,
                ],
              ],
            ),
          ),
        ),
      ),
    );

    pill = Semantics(
      button: true,
      enabled: enabled,
      label: displayLabel.isNotEmpty ? displayLabel : widget.tooltip,
      child: pill,
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      final tip = widget.localizeLabel
          ? uiLabel(context, widget.tooltip!)
          : widget.tooltip!;
      pill = Tooltip(message: tip, child: pill);
    }
    return pill;
  }
}

enum CloudGlassBadgeTone { neutral, muted, success, warning, danger, accent }

/// Crisp Precision Studio micro-badge.
class CloudGlassStatusBadge extends StatelessWidget {
  const CloudGlassStatusBadge({
    super.key,
    required this.label,
    this.tone = CloudGlassBadgeTone.neutral,
    this.icon,
    this.localize = false,
  });

  final String label;
  final CloudGlassBadgeTone tone;
  final IconData? icon;
  final bool localize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;

    final (Color fg, Color bg) = switch (tone) {
      CloudGlassBadgeTone.success => (
        paper.jade,
        paper.jade.withValues(alpha: dark ? 0.16 : 0.10),
      ),
      CloudGlassBadgeTone.warning => (
        paper.amberGlow,
        paper.amberGlow.withValues(alpha: dark ? 0.16 : 0.10),
      ),
      CloudGlassBadgeTone.danger => (
        paper.cinnabar,
        paper.cinnabar.withValues(alpha: dark ? 0.16 : 0.10),
      ),
      CloudGlassBadgeTone.accent => (
        scheme.primary,
        scheme.primary.withValues(alpha: dark ? 0.16 : 0.10),
      ),
      CloudGlassBadgeTone.muted => (
        paper.inkSubtle,
        paper.subtleFill,
      ),
      CloudGlassBadgeTone.neutral => (
        paper.inkMuted,
        paper.subtleFill,
      ),
    };

    final text = localize ? uiLabel(context, label) : label;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 12, color: fg),
              const SizedBox(width: 4),
            ],
            Text(
              text,
              style: EditorialStyle.tabular(
                TextStyle(
                  fontSize: 11.5,
                  fontWeight: tone == CloudGlassBadgeTone.muted
                      ? FontWeight.w500
                      : FontWeight.w600,
                  color: fg,
                  height: 1.15,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Precision Studio structured list row for Books, Notes, MindMaps, Projects,
/// Materials and Chapters.
class CloudGlassRowTile extends StatefulWidget {
  const CloudGlassRowTile({
    super.key,
    required this.title,
    this.subtitle,
    this.subtitleWidget,
    this.maxSubtitleLines = 1,
    this.icon,
    this.iconColor,
    this.accentBarColor,
    this.leading,
    this.showLeading = true,
    this.titleTrailing,
    this.trailing,
    this.menu,
    this.showChevron = true,
    this.showDivider = true,
    this.selected = false,
    this.elevatedCard = false,
    this.hoverRadius = 0.0,
    this.useThemeHoverTint = false,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTapDown,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
  });

  final String title;
  final String? subtitle;
  final Widget? subtitleWidget;
  final int maxSubtitleLines;
  final IconData? icon;
  final Color? iconColor;
  final Color? accentBarColor;
  final Widget? leading;
  final bool showLeading;
  final Widget? titleTrailing;
  final Widget? trailing;
  final Widget? menu;
  final bool showChevron;
  final bool showDivider;
  final bool selected;
  final bool elevatedCard;
  final double hoverRadius;
  final bool useThemeHoverTint;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final GestureTapDownCallback? onSecondaryTapDown;
  final EdgeInsetsGeometry padding;

  @override
  State<CloudGlassRowTile> createState() => _CloudGlassRowTileState();
}

class _CloudGlassRowTileState extends State<CloudGlassRowTile> {
  bool _hovered = false;

  @override
  void didUpdateWidget(covariant CloudGlassRowTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    final interactive =
        widget.onTap != null ||
        widget.onLongPress != null ||
        widget.onSecondaryTapDown != null;
    if (!interactive && _hovered) {
      _hovered = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final interactive =
        widget.onTap != null ||
        widget.onLongPress != null ||
        widget.onSecondaryTapDown != null;

    final tint = widget.iconColor ?? widget.accentBarColor;
    // Use same-hue zero-alpha idle color instead of Colors.transparent (0x00000000)
    // so AnimatedContainer's Color.lerp never passes through a muddy dark-gray mid-frame.
    final hoverBase = widget.useThemeHoverTint
        ? (tint ?? paper.tokens.accent)
        : (tint ?? (dark ? Colors.white : const Color(0xFF2B3B6B)));
    final hoverBg = hoverBase.withValues(
      alpha: widget.useThemeHoverTint
          ? (dark ? 0.095 : 0.062)
          : (dark ? 0.065 : 0.042),
    );
    final selectedBg = scheme.primary.withValues(alpha: dark ? 0.14 : 0.068);
    final idleBg = hoverBase.withValues(alpha: 0.0);
    final rowBg = widget.selected
        ? selectedBg
        : (_hovered && interactive ? hoverBg : idleBg);

    final defaultIconFg =
        dark ? paper.inkMuted : paper.inkMuted;
    final iconFg = widget.iconColor != null
        ? (dark
              ? Color.lerp(widget.iconColor!, Colors.white, 0.22)!
              : widget.iconColor!)
        : defaultIconFg;

    final leadingWidget =
        widget.leading ??
        DecoratedBox(
          decoration: ShapeDecoration(
            shape: squircleShape(11),
            color: widget.iconColor != null
                ? iconFg.withValues(alpha: dark ? 0.15 : 0.09)
                : paper.iconBoxFill,
          ),
          child: SizedBox(
            width: 38,
            height: 38,
            child: Icon(
              widget.icon ?? Icons.description_outlined,
              size: 18.5,
              color: iconFg,
            ),
          ),
        );

    final hasSub =
        (widget.subtitle != null && widget.subtitle!.trim().isNotEmpty) ||
        widget.subtitleWidget != null;

    Widget rowContent = AnimatedContainer(
      duration: const Duration(milliseconds: 130),
      curve: Curves.easeOutCubic,
      decoration: widget.elevatedCard
          ? BoxDecoration(
              color: _hovered && interactive
                  ? Color.alphaBlend(
                      (tint ?? scheme.primary).withValues(
                        alpha: dark ? 0.08 : 0.03,
                      ),
                      paper.elevated,
                    )
                  : paper.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _hovered && interactive
                    ? paper.glassBorderHover
                    : paper.glassBorder,
                width: 1.0,
              ),
              boxShadow: _hovered && interactive
                  ? paper.cardShadows
                  : (dark
                        ? null
                        : const [
                            BoxShadow(
                              color: Color(0x0B2B3B6B),
                              blurRadius: 8,
                              offset: Offset(0, 2),
                            ),
                          ]),
            )
          : BoxDecoration(
              color: rowBg,
              borderRadius: widget.hoverRadius > 0
                  ? BorderRadius.circular(widget.hoverRadius)
                  : null,
            ),
      padding: widget.padding,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final tight =
              constraints.hasBoundedWidth && constraints.maxWidth < 300;
          final maxTrailingWidth = constraints.hasBoundedWidth
              ? math.max(36.0, (constraints.maxWidth - 124) * 0.46)
              : double.infinity;

          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (widget.accentBarColor != null) ...[
                Container(
                  width: 3.5,
                  height: 28,
                  margin: EdgeInsets.only(right: tight ? 7 : 10),
                  decoration: BoxDecoration(
                    color: dark
                        ? Color.lerp(widget.accentBarColor!, Colors.white, 0.2)!
                        : widget.accentBarColor!,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ],
              if (widget.showLeading) ...[
                leadingWidget,
                SizedBox(width: tight ? 9 : 13),
              ],
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.15,
                              color: paper.ink,
                              height: 1.3,
                            ),
                          ),
                        ),
                        if (widget.titleTrailing != null) ...[
                          const SizedBox(width: 6),
                          Flexible(
                            fit: FlexFit.loose,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: widget.titleTrailing!,
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (hasSub) ...[
                      const SizedBox(height: 3.5),
                      if (widget.subtitle != null &&
                          widget.subtitle!.trim().isNotEmpty)
                        Text(
                          widget.subtitle!,
                          maxLines: widget.maxSubtitleLines,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w400,
                            color: paper.inkMuted,
                            height: 1.4,
                          ),
                        ),
                      if (widget.subtitleWidget != null) widget.subtitleWidget!,
                    ],
                  ],
                ),
              ),
              if (widget.trailing != null) ...[
                SizedBox(width: tight ? 6 : 10),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxTrailingWidth),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: widget.trailing!,
                  ),
                ),
              ],
              if (widget.menu != null) ...[
                SizedBox(width: tight ? 2 : 4),
                widget.menu!,
              ],
              if (widget.showChevron) ...[
                SizedBox(width: tight ? 2 : 4),
                AnimatedSlide(
                  duration: const Duration(milliseconds: 130),
                  offset: _hovered && interactive
                      ? const Offset(0.12, 0)
                      : Offset.zero,
                  child: Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: _hovered && interactive
                        ? scheme.primary
                        : paper.inkSubtle,
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );

    if (interactive) {
      rowContent = SpringPressScale(
        pressedScale: 0.988,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) {
            if (!_hovered) setState(() => _hovered = true);
          },
          onExit: (_) {
            if (_hovered) setState(() => _hovered = false);
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onLongPress: widget.onLongPress,
            onSecondaryTapDown: widget.onSecondaryTapDown,
            child: rowContent,
          ),
        ),
      );
    }

    if (!widget.showDivider || widget.elevatedCard) return rowContent;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        rowContent,
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          height: 1,
          decoration: BoxDecoration(
            gradient: LinearGradient(colors: [
              for (final opacity in [0.0, 0.12, 0.12, 0.0])
                Theme.of(context).colorScheme.primary.withValues(alpha: opacity),
            ], stops: const [0, 0.1, 0.9, 1]),
          ),
        ),
      ],
    );
  }
}

/// Delicate 4px studio progress bar.
class AtelierProgressBar extends StatelessWidget {
  const AtelierProgressBar({
    super.key,
    required this.progress,
    this.color,
    this.height = 4.0,
  });

  final double progress;
  final Color? color;
  final double height;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final active = color ?? theme.colorScheme.primary;
    final clamped = progress.clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: SizedBox(
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(
              color: dark
                  ? paper.hairlineStrong.withValues(alpha: 0.5)
                  : paper.subtleFill,
            ),
            if (clamped > 0.005)
              FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: clamped,
                child: ColoredBox(color: active),
              ),
          ],
        ),
      ),
    );
  }
}

class CloudGlassBreadcrumbItem {
  const CloudGlassBreadcrumbItem({
    required this.label,
    this.icon,
    this.onTap,
    this.itemKey,
    this.wrapper,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final Key? itemKey;
  final Widget Function(BuildContext context, Widget child)? wrapper;
}

/// Clickable single-row hierarchical breadcrumb bar.
class CloudGlassBreadcrumbs extends StatelessWidget {
  const CloudGlassBreadcrumbs({
    super.key,
    required this.items,
    this.trailing,
    this.emphasizeCurrent = false,
  });

  final List<CloudGlassBreadcrumbItem> items;
  final Widget? trailing;
  final bool emphasizeCurrent;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final children = <Widget>[];

    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final isLast = i == items.length - 1;
      final clickable = item.onTap != null && !isLast;
      final asTitle = emphasizeCurrent && isLast;

      final pillRadius = emphasizeCurrent
          ? BorderRadius.circular(999)
          : BorderRadius.circular(7);
      Widget crumb = Container(
        key: item.itemKey,
        padding: emphasizeCurrent
            ? EdgeInsets.symmetric(
                horizontal: asTitle ? 12 : 9,
                vertical: asTitle ? 5 : 4,
              )
            : const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        decoration: BoxDecoration(
          borderRadius: pillRadius,
          color: asTitle
              ? paper.tokens.iconTrayBg.withValues(
                  alpha: paper.tokens.isDark ? 0.88 : 0.92,
                )
              : (isLast && !asTitle ? paper.subtleFill : Colors.transparent),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (item.icon != null) ...[
              Icon(
                item.icon,
                size: 14,
                color: isLast ? scheme.primary : paper.inkSubtle,
              ),
              const SizedBox(width: 4),
            ],
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: isLast ? 240 : 140),
              child: Text(
                item.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: asTitle ? 15.5 : (isLast ? 13.5 : 13.0),
                  fontWeight: asTitle
                      ? FontWeight.w700
                      : (isLast ? FontWeight.w600 : FontWeight.w500),
                  color: isLast ? paper.ink : paper.inkMuted,
                  height: 1.2,
                ),
              ),
            ),
          ],
        ),
      );

      if (clickable) {
        crumb = MouseRegion(
          cursor: SystemMouseCursors.click,
          child: InkWell(
            borderRadius: pillRadius,
            onTap: item.onTap,
            child: crumb,
          ),
        );
        if (emphasizeCurrent) {
          crumb = SpringPressScale(pressedScale: 0.94, child: crumb);
        }
      }

      if (item.wrapper != null) {
        crumb = item.wrapper!(context, crumb);
      }

      children.add(crumb);
      if (!isLast) {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Icon(
              Icons.chevron_right_rounded,
              size: 15,
              color: paper.inkSubtle,
            ),
          ),
        );
      }
    }

    if (trailing != null) {
      children.add(const SizedBox(width: 6));
      children.add(trailing!);
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      reverse: emphasizeCurrent,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: children,
      ),
    );
  }
}

/// Crisp `36×36` liquid-glass icon button with spring tap rebound and hover.
class CloudGlassIconButton extends StatelessWidget {
  const CloudGlassIconButton({
    super.key,
    required this.icon,
    this.onTap,
    this.onLongPress,
    this.tooltip,
    this.color,
    this.selected = false,
    this.glassSurface = false,
    this.size = 36.0,
    this.iconSize = 20.0,
    this.badge,
  });

  final IconData icon;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? tooltip;
  final Color? color;
  final bool selected;
  final bool glassSurface;
  final double size;
  final double iconSize;
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final enabled = onTap != null || onLongPress != null;
    final fg = color ??
        (selected
            ? scheme.primary
            : (enabled ? paper.ink : paper.inkSubtle.withValues(alpha: 0.6)));

    Widget content = SizedBox(
      width: size,
      height: size,
      child: Center(
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Icon(icon, size: iconSize, color: fg),
            if (badge != null) Positioned(right: -3, top: -3, child: badge!),
          ],
        ),
      ),
    );

    final circleRadius = BorderRadius.circular(glassSurface ? 999 : 12);

    if (selected) {
      content = DecoratedBox(
        decoration: BoxDecoration(
          color: paper.menuActiveFill,
          borderRadius: circleRadius,
          border: Border.all(
            color: paper.menuActiveBorder,
            width: 1.0,
          ),
        ),
        child: content,
      );
    } else if (glassSurface) {
      content = DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [paper.surfacePillWhiteTop, paper.surfacePillWhiteBottom],
          ),
          borderRadius: circleRadius,
          boxShadow: paper.waterDropPillShadows,
        ),
        child: CustomPaint(
          foregroundPainter: WaterDropRimPainter(
            shape: const CircleBorder(),
            dark: dark,
            refractColor: paper.tokens.refractRgb,
          ),
          child: content,
        ),
      );
    }

    Widget button = SpringPressScale(
      enabled: enabled,
      pressedScale: 0.945,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: circleRadius,
          splashColor: scheme.primary.withValues(alpha: 0.08),
          highlightColor: scheme.primary.withValues(alpha: 0.05),
          onTap: onTap,
          onLongPress: onLongPress,
          child: content,
        ),
      ),
    );

    button = Semantics(
      button: true,
      enabled: enabled,
      label: tooltip,
      child: button,
    );

    if (tooltip != null && tooltip!.isNotEmpty) {
      button = Tooltip(message: tooltip!, child: button);
    }
    return button;
  }
}

/// Primary create action bar for mobile level-1 lists.
class CloudGlassCreateBanner extends StatelessWidget {
  const CloudGlassCreateBanner({
    super.key,
    required this.label,
    this.icon = Icons.add_rounded,
    this.onTap,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final radius = BorderRadius.circular(14);

    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        enabled: onTap != null,
        label: label,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            color: scheme.primary,
            boxShadow: dark
                ? null
                : [
                    BoxShadow(
                      color: scheme.primary.withValues(alpha: 0.22),
                      blurRadius: 14,
                      offset: const Offset(0, 4),
                    ),
                  ],
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: radius,
              onTap: onTap,
              child: SizedBox(
                width: double.infinity,
                height: 46,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(icon, size: 18, color: scheme.onPrimary),
                        const SizedBox(width: 7),
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14.0,
                              fontWeight: FontWeight.w600,
                              color: scheme.onPrimary,
                              height: 1.2,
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
        ),
      ),
    );
  }
}

/// Pure white water-drop circular `+` floating action button (light mode
/// `#FFFFFF -> #F7FAFF`, dark mode `#24304A -> #1C263D`; black fill forbidden)
/// with optical specular rim highlight and underdamped spring rebound.
class StudioCircleFab extends StatefulWidget {
  const StudioCircleFab({
    super.key,
    required this.onTap,
    required this.tooltip,
    this.icon = Icons.add_rounded,
    this.size = 54.0,
  });

  final VoidCallback? onTap;
  final String tooltip;
  final IconData icon;
  final double size;

  @override
  State<StudioCircleFab> createState() => _StudioCircleFabState();
}

class _StudioCircleFabState extends State<StudioCircleFab>
    with SingleTickerProviderStateMixin {
  late final AnimationController _scaleController;
  var _hovered = false;

  @override
  void initState() {
    super.initState();
    _scaleController = AnimationController.unbounded(vsync: this, value: 1.0);
  }

  @override
  void dispose() {
    _scaleController.dispose();
    super.dispose();
  }

  void _animateTo(double target) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _scaleController.value = target;
      return;
    }
    _scaleController.animateWith(
      SpringSimulation(LiquidSpring.snappy, _scaleController.value, target, 0),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final enabled = widget.onTap != null;
    final primary = scheme.primary;

    final innerOrb = SizedBox(
      width: widget.size,
      height: widget.size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [paper.surfacePillWhiteTop, paper.surfacePillWhiteBottom],
          ),
        ),
        child: Center(
          child: Icon(
            widget.icon,
            size: widget.size * 0.48,
            color: paper.tokens.accentText,
          ),
        ),
      ),
    );

    final orb = RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: paper.waterDropPillShadows,
        ),
        child: CustomPaint(
          foregroundPainter: WaterDropRimPainter(
            shape: const CircleBorder(),
            dark: dark,
            hovered: _hovered,
            accent: primary,
            refractColor: paper.tokens.refractRgb,
          ),
          child: ClipOval(child: innerOrb),
        ),
      ),
    );

    return Tooltip(
      message: widget.tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: widget.tooltip,
        child: MouseRegion(
          cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
          onEnter: (_) {
            setState(() => _hovered = true);
            _animateTo(1.05);
          },
          onExit: (_) {
            setState(() => _hovered = false);
            _animateTo(1.0);
          },
          child: GestureDetector(
            onTapDown: enabled
                ? (_) {
                    HapticFeedback.lightImpact();
                    _scaleController.animateTo(
                      0.90,
                      duration: const Duration(milliseconds: 80),
                      curve: Curves.easeOutCubic,
                    );
                  }
                : null,
            onTapCancel: () => _animateTo(_hovered ? 1.05 : 1.0),
            onTapUp: (_) => _animateTo(_hovered ? 1.05 : 1.0),
            onTap: widget.onTap,
            child: AnimatedBuilder(
              animation: _scaleController,
              builder: (context, child) => Transform.scale(
                scale: _scaleController.value.clamp(0.84, 1.12),
                child: child,
              ),
              child: orb,
            ),
          ),
        ),
      ),
    );
  }
}

/// Bare, faint horizontal three-dots menu trigger with a generous invisible hit
/// target and zero circular/capsule backdrop.
class SubtleRowMenuButton extends StatefulWidget {
  const SubtleRowMenuButton({
    super.key,
    required this.onTap,
    this.tooltip = '',
  });

  final VoidCallback onTap;
  final String tooltip;

  @override
  State<SubtleRowMenuButton> createState() => _SubtleRowMenuButtonState();
}

class _SubtleRowMenuButtonState extends State<SubtleRowMenuButton> {
  var _hovered = false;
  var _pressed = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final baseAlpha = dark ? 0.46 : 0.42;
    final color = (_hovered || _pressed)
        ? paper.inkMuted.withValues(alpha: 0.85)
        : paper.inkSubtle.withValues(alpha: baseAlpha);

    Widget trigger = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: SizedBox(
          width: 38,
          height: 42,
          child: Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.only(right: 2),
              child: Icon(
                Icons.more_horiz_rounded,
                size: 16.5,
                color: color,
              ),
            ),
          ),
        ),
      ),
    );

    if (widget.tooltip.isNotEmpty) {
      trigger = Tooltip(message: widget.tooltip, child: trigger);
    }
    return Semantics(
      button: true,
      label: widget.tooltip.isNotEmpty ? widget.tooltip : 'More',
      child: trigger,
    );
  }
}

/// Jewel-like centered floating liquid-glass section navigation island
/// (`书本 | 最近 | 速记 | 收藏`), shared seamlessly between the desktop top bar
/// and compact mobile home header.
class PureSectionFloatingIsland extends StatelessWidget {
  const PureSectionFloatingIsland({
    super.key,
    required this.activeSection,
    required this.chinese,
    required this.onSectionChanged,
    this.booksWrapper,
    this.quickWrapper,
    this.maxWidth,
    this.height = 38.0,
  });

  final String activeSection;
  final bool chinese;
  final ValueChanged<String> onSectionChanged;
  final Widget Function(BuildContext context, Widget child)? booksWrapper;
  final Widget Function(BuildContext context, Widget child)? quickWrapper;
  final double? maxWidth;
  final double height;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final resolvedMaxW = maxWidth ?? (chinese ? 316.0 : 356.0);

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: resolvedMaxW),
      child: DecoratedBox(
        key: const ValueKey('home-section-pill'),
        decoration: BoxDecoration(
          color: paper.slotTrackFill,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: dark
                ? const Color(0x1EFFFFFF)
                : const Color(0x70FFFFFF),
            width: 1.0,
          ),
        ),
        child: SpringSegmentedPill<String>(
          expand: true,
          compact: true,
          showTrack: false,
          height: height,
          innerPadding: const EdgeInsets.all(3.5),
          thumbColor: paper.slotThumbFill,
          thumbShadows: paper.waterDropThumbShadows,
          activeTextColor: paper.tokens.accentText,
          inactiveTextColor: paper.inkMuted,
          activeFontWeight: FontWeight.w600,
          selected: activeSection,
          onChanged: onSectionChanged,
          items: [
            SpringSegmentItem<String>(
              value: 'all',
              label: chinese ? '书本' : 'Books',
              itemKey: const ValueKey('home-tab-books'),
              wrapper: booksWrapper,
            ),
            SpringSegmentItem<String>(
              value: 'recent',
              label: chinese ? '最近' : 'Recent',
              itemKey: const ValueKey('home-tab-recent'),
            ),
            SpringSegmentItem<String>(
              value: 'quick',
              label: chinese ? '速记' : 'Quick',
              itemKey: const ValueKey('home-tab-quick'),
              wrapper: quickWrapper,
            ),
            SpringSegmentItem<String>(
              value: 'starred',
              label: chinese ? '收藏' : 'Starred',
              itemKey: const ValueKey('home-tab-starred'),
            ),
          ],
        ),
      ),
    );
  }
}
