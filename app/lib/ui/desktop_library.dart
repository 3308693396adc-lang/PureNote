import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../model/library_item.dart';
import '../state/library_controller.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import '../vault/library_tree.dart';
import '../vault/vault_repository.dart';
import 'desktop_book_cover.dart';
import 'desktop_motion.dart';

List<String> desktopBookCounts({
  required int notes,
  required int books,
  required int maps,
  required bool chinese,
}) => [
  if (notes > 0)
    chinese ? '$notes 篇笔记' : (notes == 1 ? '1 note' : '$notes notes'),
  if (maps > 0) chinese ? '$maps 份脑图' : (maps == 1 ? '1 map' : '$maps maps'),
  if (books > 0)
    chinese ? '$books 个子书本' : (books == 1 ? '1 sub-book' : '$books sub-books'),
  if (notes == 0 && maps == 0 && books == 0) chinese ? '暂无内容' : 'Empty',
];

/// PureCloud-aligned water-drop micro-crystal list surface (`22px` continuous
/// radius, theme-tinted optical gradient, specular top rim, zero hard borders).
class DesktopSurface extends StatelessWidget {
  const DesktopSurface({super.key, required this.child, this.radius = 22.0});
  final Widget child;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final borderRadius = BorderRadius.circular(radius);
    final rimShape = RoundedRectangleBorder(borderRadius: borderRadius);

    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              tokens.surfacePanelTopSolid.withValues(alpha: dark ? 0.86 : 0.88),
              tokens.surfacePanelBottomSolid.withValues(
                alpha: dark ? 0.80 : 0.78,
              ),
            ],
          ),
          boxShadow: paper.waterDropCardShadows,
        ),
        child: CustomPaint(
          foregroundPainter: WaterDropRimPainter(
            shape: rimShape,
            dark: dark,
            refractColor: tokens.refractRgb,
          ),
          child: ClipRRect(
            borderRadius: borderRadius,
            child: Material(type: MaterialType.transparency, child: child),
          ),
        ),
      ),
    );
  }
}

class DesktopDocumentIcon extends StatelessWidget {
  const DesktopDocumentIcon({super.key, required this.kind});
  final EntryKind? kind;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final dark = paper.tokens.isDark;
    final (icon, color) = switch (kind) {
      null => (Icons.account_tree_outlined, const Color(0xff8561bb)),
      EntryKind.pdf => (Icons.picture_as_pdf_outlined, paper.cinnabar),
      EntryKind.image => (Icons.image_outlined, paper.jade),
      EntryKind.docx => (Icons.article_outlined, const Color(0xff416fc7)),
      _ => (Icons.description_outlined, paper.tokens.accentText),
    };
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: squircleShape(
          14,
          side: BorderSide(
            color: color.withValues(alpha: dark ? .20 : .14),
            width: 0.8,
          ),
        ),
        color: color.withValues(alpha: dark ? .18 : .10),
      ),
      child: SizedBox.square(
        dimension: 40,
        child: Icon(
          icon,
          color: dark ? Color.lerp(color, Colors.white, .26) : color,
          size: 20,
        ),
      ),
    );
  }
}

typedef _RecentDocument = ({LibraryItem item, DateTime time});

/// The query belongs to the current index snapshot, not to the widget's
/// build cycle. Retains the last non-empty snapshot during transitions so the
/// recent shelf never collapses and bounces on navigation.
class DesktopRecentBooks extends StatefulWidget {
  const DesktopRecentBooks({
    super.key,
    required this.library,
    required this.onOpen,
  });

  final LibraryController library;
  final ValueChanged<LibraryItem> onOpen;

  @override
  State<DesktopRecentBooks> createState() => _DesktopRecentBooksState();
}

class _DesktopRecentBooksState extends State<DesktopRecentBooks> {
  Future<List<_RecentDocument>>? _recent;
  List<_RecentDocument>? _cached;
  Object? _items;
  Object? _maps;

  void _update() {
    final library = widget.library;
    if (_items == library.items && _maps == library.allMindMaps) return;
    _items = library.items;
    _maps = library.allMindMaps;
    final syncSnapshot = library.peekRecentBookDocuments();
    if (syncSnapshot != null) {
      _cached = syncSnapshot;
      _recent = null;
      return;
    }
    final pending = library.recentBookDocuments();
    _recent = pending;
    pending.then((value) {
      if (!mounted || !identical(_recent, pending)) return;
      setState(() {
        _cached = value;
      });
    });
  }

  @override
  void initState() {
    super.initState();
    _update();
  }

  @override
  void didUpdateWidget(DesktopRecentBooks oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update();
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final documents = _cached;
    if (documents == null || documents.isEmpty) {
      return const SizedBox.shrink();
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final slots = constraints.maxWidth < 750 ? 2 : 3;
        final visible = documents.take(slots).toList();
        return Padding(
          key: const ValueKey('desktop-continue'),
          padding: const EdgeInsets.only(bottom: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      zh ? '最近使用' : 'Recently used',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15.5,
                        letterSpacing: -0.2,
                        color: paper.ink,
                      ),
                    ),
                  ),
                  SpringPressScale(
                    pressedScale: 0.97,
                    child: TextButton.icon(
                      key: const ValueKey('desktop-see-recent'),
                      onPressed: () => widget.library.setSection('recent'),
                      style: TextButton.styleFrom(
                        foregroundColor: paper.inkMuted,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 5,
                        ),
                        shape: const StadiumBorder(),
                      ),
                      iconAlignment: IconAlignment.end,
                      icon: const Icon(Icons.chevron_right_rounded, size: 16),
                      label: Text(
                        zh ? '查看全部' : 'View all',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  for (var index = 0; index < visible.length; index++) ...[
                    if (index > 0) const SizedBox(width: 14),
                    Expanded(
                      child: _DesktopRecentCard(
                        doc: visible[index],
                        zh: zh,
                        onOpen: widget.onOpen,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DesktopRecentCard extends StatefulWidget {
  const _DesktopRecentCard({
    required this.doc,
    required this.zh,
    required this.onOpen,
  });

  final _RecentDocument doc;
  final bool zh;
  final ValueChanged<LibraryItem> onOpen;

  @override
  State<_DesktopRecentCard> createState() => _DesktopRecentCardState();
}

class _DesktopRecentCardState extends State<_DesktopRecentCard> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final item = widget.doc.item;
    final path = item.entry?.notebook ?? item.mindMap!.bookPath;
    final title = item.title.isEmpty
        ? uiLabel(context, AppText.untitled)
        : item.title;
    final radius = BorderRadius.circular(20);
    final rimShape = RoundedRectangleBorder(borderRadius: radius);

    return RepaintBoundary(
      child: SpringPressScale(
        pressedScale: 0.985,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) {
            if (!_hovered) setState(() => _hovered = true);
          },
          onExit: (_) {
            if (_hovered) setState(() => _hovered = false);
          },
          child: AnimatedSlide(
            duration: DesktopMotion.hoverDuration,
            curve: DesktopMotion.smooth,
            offset: _hovered ? const Offset(0, -0.015) : Offset.zero,
            child: GestureDetector(
              key: ValueKey('desktop-recent-${item.path}'),
              behavior: HitTestBehavior.opaque,
              onTap: () => widget.onOpen(item),
              child: AnimatedContainer(
                duration: DesktopMotion.hoverDuration,
                curve: DesktopMotion.smooth,
                decoration: BoxDecoration(
                  borderRadius: radius,
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      _hovered
                          ? Color.lerp(
                              tokens.surfaceCardTopSolid,
                              Colors.white,
                              dark ? 0.05 : 0.35,
                            )!.withValues(alpha: dark ? 0.92 : 0.96)
                          : tokens.surfaceCardTop,
                      _hovered
                          ? tokens.surfaceCardTopSolid.withValues(
                              alpha: dark ? 0.86 : 0.90,
                            )
                          : tokens.surfaceCardBottom,
                    ],
                  ),
                  boxShadow: _hovered
                      ? paper.waterDropCardShadows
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
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 15,
                    ),
                    child: Row(
                      children: [
                        DesktopDocumentIcon(kind: item.entry?.kind),
                        const SizedBox(width: 13),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14.2,
                                  height: 1.35,
                                  fontWeight: FontWeight.w600,
                                  color: paper.ink,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${libraryName(path)}  ·  ${formatWhen(widget.doc.time, chinese: widget.zh)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: EditorialStyle.tabular(
                                  TextStyle(
                                    fontSize: 12,
                                    color: paper.inkMuted,
                                  ),
                                ),
                              ),
                            ],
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

/// Primary full-pill create action button matching PureCloud `.cg-btn-primary`.
class DesktopCreateButton extends StatelessWidget {
  const DesktopCreateButton({
    super.key,
    required this.label,
    required this.onPressed,
    required this.compact,
  });

  final String label;
  final VoidCallback onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return DesktopPillButton(
      primary: true,
      size: 36.0,
      icon: Icons.add_rounded,
      iconSize: 17.5,
      label: compact ? null : label,
      tooltip: label,
      padding: compact
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: 16),
      onPressed: onPressed,
    );
  }
}

/// Desktop shelf toolbar actions: water-drop circular refresh button,
/// PureCloud-style spring-sliding pill view toggle, and primary pill create CTA.
class DesktopShelfActions extends StatelessWidget {
  const DesktopShelfActions({
    super.key,
    required this.grid,
    required this.compact,
    required this.onChange,
    required this.onRefresh,
    required this.onCreate,
  });

  final bool grid;
  final bool compact;
  final ValueChanged<bool> onChange;
  final VoidCallback onRefresh;
  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';

    return Row(
      key: const ValueKey('desktop-library-actions'),
      mainAxisSize: MainAxisSize.min,
      children: [
        DesktopPillButton(
          key: const ValueKey('desktop-refresh-books'),
          size: 35,
          icon: Icons.refresh_rounded,
          iconSize: 18,
          tooltip: zh ? '刷新并同步' : 'Refresh and sync',
          onPressed: onRefresh,
        ),
        const SizedBox(width: 8),
        _SpringViewModePill(
          grid: grid,
          chinese: zh,
          onChange: onChange,
        ),
        const SizedBox(width: 12),
        DesktopCreateButton(
          key: const ValueKey('desktop-new-book'),
          onPressed: onCreate,
          compact: compact,
          label: zh ? '新建书本' : 'New Book',
        ),
      ],
    );
  }
}

/// PureCloud-style recessed capsule track with an underdamped physics spring
/// thumb (`List` <-> `Grid`). Preserves `desktop-active-view` and
/// `toggle-book-grid` keys for automated regression tests.
class _SpringViewModePill extends StatefulWidget {
  const _SpringViewModePill({
    required this.grid,
    required this.chinese,
    required this.onChange,
  });

  final bool grid;
  final bool chinese;
  final ValueChanged<bool> onChange;

  @override
  State<_SpringViewModePill> createState() => _SpringViewModePillState();
}

class _SpringViewModePillState extends State<_SpringViewModePill>
    with SingleTickerProviderStateMixin {
  late final AnimationController _thumbController;

  @override
  void initState() {
    super.initState();
    _thumbController = AnimationController.unbounded(
      vsync: this,
      value: widget.grid ? 1.0 : 0.0,
    );
  }

  @override
  void didUpdateWidget(covariant _SpringViewModePill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.grid == widget.grid) return;
    final target = widget.grid ? 1.0 : 0.0;
    if (MediaQuery.disableAnimationsOf(context)) {
      _thumbController.value = target;
      return;
    }
    _thumbController.animateWith(
      SpringSimulation(
        LiquidSpring.snappy,
        _thumbController.value.clamp(-0.15, 1.15),
        target,
        0.0,
      ),
    );
  }

  @override
  void dispose() {
    _thumbController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    const slotW = 34.0;
    const slotH = 30.0;

    Widget slot({
      required bool showGrid,
      required IconData icon,
      required String tooltip,
    }) {
      final selected = showGrid == widget.grid;
      return Tooltip(
        message: tooltip,
        child: SpringPressScale(
          pressedScale: 0.95,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              key: ValueKey(
                selected ? 'desktop-active-view' : 'toggle-book-grid',
              ),
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (!selected) widget.onChange(showGrid);
              },
              child: SizedBox(
                width: slotW,
                height: slotH,
                child: Center(
                  child: Icon(
                    icon,
                    size: 16.5,
                    color: selected ? paper.ink : paper.inkMuted,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: paper.slotTrackFill,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: dark
                ? Colors.white.withValues(alpha: 0.08)
                : tokens.borderRgb.withValues(alpha: 0.15),
            width: 0.85,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(2.5),
          child: SizedBox(
            width: slotW * 2,
            height: slotH,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                AnimatedBuilder(
                  animation: _thumbController,
                  builder: (context, child) {
                    final clamped = _thumbController.value.clamp(-0.12, 1.12);
                    return Transform.translate(
                      offset: Offset(clamped * slotW, 0),
                      child: child,
                    );
                  },
                  child: SizedBox(
                    width: slotW,
                    height: slotH,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: paper.slotThumbFill,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: dark
                              ? Colors.white.withValues(alpha: 0.10)
                              : tokens.borderRgb.withValues(alpha: 0.14),
                          width: 0.85,
                        ),
                        boxShadow: paper.waterDropThumbShadows,
                      ),
                    ),
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    slot(
                      showGrid: false,
                      icon: Icons.view_list_rounded,
                      tooltip: widget.chinese ? '列表视图' : 'List View',
                    ),
                    slot(
                      showGrid: true,
                      icon: Icons.grid_view_rounded,
                      tooltip: widget.chinese ? '书架视图' : 'Shelf Grid',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class DesktopShelfBook extends StatefulWidget {
  const DesktopShelfBook({
    super.key,
    required this.book,
    required this.repo,
    required this.summary,
    required this.onTap,
    required this.onMenu,
  });

  final NotebookInfo book;
  final VaultRepository repo;
  final String summary;
  final VoidCallback onTap;
  final VoidCallback onMenu;

  @override
  State<DesktopShelfBook> createState() => _DesktopShelfBookState();
}

class _DesktopShelfBookState extends State<DesktopShelfBook> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    return RepaintBoundary(
      child: SpringPressScale(
        pressedScale: 0.982,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) {
            if (!_hovered) setState(() => _hovered = true);
          },
          onExit: (_) {
            if (_hovered) setState(() => _hovered = false);
          },
          child: AnimatedSlide(
            duration: DesktopMotion.hoverDuration,
            curve: DesktopMotion.smooth,
            offset: _hovered ? const Offset(0, -0.015) : Offset.zero,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onTap,
              onSecondaryTap: widget.onMenu,
              child: Column(
                children: [
                  AspectRatio(
                    aspectRatio: .90,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        DesktopBookCover(
                          book: widget.book,
                          repo: widget.repo,
                          title: widget.book.title,
                        ),
                        if (widget.book.starred)
                          Positioned(
                            top: 0,
                            right: 12,
                            child: Icon(
                              Icons.bookmark_rounded,
                              color: paper.coverStarGold,
                              size: 22,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(left: 4, top: 7),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.summary,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: paper.ink,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                formatDateShort(widget.book.modified),
                                style: EditorialStyle.tabular(
                                  TextStyle(
                                    fontSize: 11.5,
                                    color: paper.inkMuted,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        SpringPressScale(
                          pressedScale: 0.90,
                          child: IconButton(
                            key: ValueKey('book-menu-${widget.book.name}'),
                            tooltip: uiLabel(
                              context,
                              'Book actions: ${widget.book.name}',
                            ),
                            onPressed: widget.onMenu,
                            style: IconButton.styleFrom(
                              shape: const CircleBorder(),
                              fixedSize: const Size(32, 32),
                              padding: EdgeInsets.zero,
                            ),
                            icon: Icon(
                              Icons.more_horiz_rounded,
                              size: 18,
                              color: paper.inkMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
