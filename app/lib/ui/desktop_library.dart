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

/// Compact count shared by the library headings and selected navigation row.
class LibraryCountBadge extends StatelessWidget {
  const LibraryCountBadge(this.count, {super.key, this.selected = false});

  final int count;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: selected || tokens.isDark
            ? tokens.accent.withValues(alpha: tokens.isDark ? .19 : .12)
            : tokens.iconTrayBg.withValues(alpha: .92),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Text(
          '$count',
          maxLines: 1,
          style: EditorialStyle.tabular(
            TextStyle(
              color: tokens.accentText,
              fontSize: 10.5,
              height: 1.24,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

/// PureCloud `.liquid-surface` aligned elevated water-drop panel container.
///
/// Lifts section grids and file lists cleanly off the tinted floating stage
/// with a luminous top specular glint, hairline theme-refraction rim, and soft
/// theme-colored diffused elevation (zero BackdropFilter, zero harsh white ring).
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

    final topSurface = dark
        ? tokens.surfacePanelTopSolid.withValues(alpha: 0.86)
        : Color.lerp(
            tokens.surfaceCardTopSolid,
            Colors.white,
            tokens.isNeutral ? 0.0 : 0.24,
          )!.withValues(alpha: 0.93);
    final bottomSurface = dark
        ? tokens.surfacePanelBottomSolid.withValues(alpha: 0.80)
        : tokens.surfaceCardBottomSolid.withValues(alpha: 0.87);
    final rimColor = dark
        ? tokens.refractRgb.withValues(alpha: 0.16)
        : tokens.refractRgb.withValues(alpha: 0.36);

    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [topSurface, bottomSurface],
          ),
          boxShadow: paper.waterDropCardShadows,
        ),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: borderRadius,
            border: Border.all(color: rimColor, width: 0.85),
          ),
          child: ClipRRect(
            borderRadius: borderRadius,
            child: Stack(
              children: [
                Material(type: MaterialType.transparency, child: child),
                // PureCloud-style subtle crescent specular sheen along the top edge.
                Positioned(
                  top: 0,
                  left: 18,
                  right: 18,
                  height: 1.2,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            Colors.white.withValues(alpha: 0.0),
                            Colors.white.withValues(alpha: dark ? 0.14 : 0.72),
                            Colors.white.withValues(alpha: 0.0),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// PureCloud `.cg-icon-tray` style crystalline document icon pedestal.
class DesktopDocumentIcon extends StatelessWidget {
  const DesktopDocumentIcon({
    super.key,
    required this.kind,
    this.size = 40.0,
  });
  final EntryKind? kind;
  final double size;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final (icon, color) = switch (kind) {
      null => (Icons.account_tree_outlined, const Color(0xff8561bb)),
      EntryKind.pdf => (Icons.picture_as_pdf_outlined, paper.cinnabar),
      EntryKind.image => (Icons.image_outlined, paper.jade),
      EntryKind.docx => (Icons.article_outlined, const Color(0xff416fc7)),
      _ => (Icons.description_outlined, paper.tokens.accentText),
    };
    final radius = (size * 0.30).clamp(10.0, 14.0);
    final topBg = dark
        ? Color.lerp(tokens.surfacePillTop, color, 0.18)!
        : Color.lerp(Colors.white, color, 0.07)!;
    final bottomBg = dark
        ? Color.lerp(tokens.surfacePillBottom, color, 0.12)!
        : Color.lerp(tokens.iconTrayBg, color, 0.12)!;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [topBg, bottomBg],
        ),
        border: Border.all(
          color: color.withValues(alpha: dark ? 0.24 : 0.16),
          width: 0.8,
        ),
        boxShadow: [
          BoxShadow(
            color: (dark ? Colors.black : tokens.shadowRgb).withValues(
              alpha: dark ? 0.24 : 0.08,
            ),
            blurRadius: 6,
            spreadRadius: -2,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: SizedBox.square(
        dimension: size,
        child: Icon(
          icon,
          color: dark ? Color.lerp(color, Colors.white, .26) : color,
          size: size * 0.48,
        ),
      ),
    );
  }
}

/// PureCloud-aligned subtle ghost action button for section headers.
class _SectionGhostAction extends StatefulWidget {
  const _SectionGhostAction({
    super.key,
    required this.label,
    required this.onTap,
    this.leadingIcon,
    this.trailingIcon,
  });

  final String label;
  final VoidCallback onTap;
  final IconData? leadingIcon;
  final IconData? trailingIcon;

  @override
  State<_SectionGhostAction> createState() => _SectionGhostActionState();
}

class _SectionGhostActionState extends State<_SectionGhostAction> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final hoverTint = tokens.accent.withValues(alpha: dark ? 0.12 : 0.07);
    final fg = _hovered ? paper.ink : paper.inkMuted;

    return SpringPressScale(
      pressedScale: 0.96,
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
          child: AnimatedContainer(
            duration: DesktopMotion.hoverDuration,
            curve: DesktopMotion.smooth,
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: _hovered ? hoverTint : hoverTint.withValues(alpha: 0.0),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.leadingIcon != null) ...[
                  Icon(widget.leadingIcon, size: 15, color: fg),
                  const SizedBox(width: 3),
                ],
                Text(
                  widget.label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: fg,
                    height: 1.15,
                  ),
                ),
                if (widget.trailingIcon != null) ...[
                  const SizedBox(width: 2),
                  Icon(widget.trailingIcon, size: 15, color: fg),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

typedef _RecentDocument = ({LibraryItem item, DateTime time});

/// PureCloud `HomeWorkspace` aligned recent-activity section:
/// - Section header with count badge + collapse/expand + view-all ghost buttons
/// - Outer elevated `DesktopSurface` (.liquid-surface) hosting flat-inset
///   crystalline cards (.cg-video-flat-card) with previews & quick-jump action
/// - Retains the last non-empty snapshot during transitions so the recent shelf
///   never collapses and bounces on navigation.
class DesktopRecentBooks extends StatefulWidget {
  const DesktopRecentBooks({
    super.key,
    required this.library,
    required this.onOpen,
    this.onOpenBook,
  });

  final LibraryController library;
  final ValueChanged<LibraryItem> onOpen;
  final ValueChanged<String>? onOpenBook;

  @override
  State<DesktopRecentBooks> createState() => _DesktopRecentBooksState();
}

class _DesktopRecentBooksState extends State<DesktopRecentBooks> {
  Future<List<_RecentDocument>>? _recent;
  List<_RecentDocument>? _cached;
  Object? _items;
  Object? _maps;
  var _collapsed = false;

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
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            zh ? '最近使用' : 'Recently used',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                              letterSpacing: -.25,
                              color: paper.ink,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        LibraryCountBadge(documents.length),
                      ],
                    ),
                  ),
                  _SectionGhostAction(
                    key: const ValueKey('desktop-recent-collapse'),
                    label: _collapsed
                        ? (zh ? '展开' : 'Expand')
                        : (zh ? '收起' : 'Collapse'),
                    leadingIcon: _collapsed
                        ? Icons.keyboard_arrow_down_rounded
                        : Icons.keyboard_arrow_up_rounded,
                    onTap: () => setState(() => _collapsed = !_collapsed),
                  ),
                  const SizedBox(width: 4),
                  _SectionGhostAction(
                    key: const ValueKey('desktop-see-recent'),
                    label: zh ? '查看全部' : 'View all',
                    trailingIcon: Icons.chevron_right_rounded,
                    onTap: () => widget.library.setSection('recent'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (_collapsed)
                SpringPressScale(
                  pressedScale: 0.988,
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      key: const ValueKey('desktop-recent-collapsed-bar'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _collapsed = false),
                      child: DesktopSurface(
                        radius: 18,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 11,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.schedule_rounded,
                                size: 16,
                                color: paper.inkMuted,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  zh
                                      ? '已收起 ${documents.length} 项最近使用'
                                      : '${documents.length} recent items collapsed',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: paper.ink,
                                  ),
                                ),
                              ),
                              Text(
                                zh ? '展开' : 'Expand',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                  color: paper.inkMuted,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                Icons.keyboard_arrow_down_rounded,
                                size: 15,
                                color: paper.inkMuted,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                )
              else
                DesktopSurface(
                  key: const ValueKey('desktop-recent-panel'),
                  radius: 22,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        for (var index = 0; index < visible.length; index++) ...[
                          if (index > 0) const SizedBox(width: 12),
                          Expanded(
                            child: _DesktopRecentCard(
                              doc: visible[index],
                              repo: widget.library.repo,
                              zh: zh,
                              onOpen: widget.onOpen,
                              onOpenBook: widget.onOpenBook,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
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
    required this.repo,
    required this.zh,
    required this.onOpen,
    this.onOpenBook,
  });

  final _RecentDocument doc;
  final VaultRepository repo;
  final bool zh;
  final ValueChanged<LibraryItem> onOpen;
  final ValueChanged<String>? onOpenBook;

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
    final entry = item.entry;
    final map = item.mindMap;
    final path = entry?.notebook ?? map!.bookPath;
    final title = item.title.isEmpty
        ? uiLabel(context, AppText.untitled)
        : item.title;
    final radius = BorderRadius.circular(16);

    final (badgeLabel, badgeColor) = map != null
        ? (widget.zh ? '脑图' : 'Map', const Color(0xff8561bb))
        : switch (entry!.kind) {
            EntryKind.pdf => ('PDF', paper.cinnabar),
            EntryKind.docx => ('Word', const Color(0xff416fc7)),
            EntryKind.image => (widget.zh ? '图片' : 'Photo', paper.jade),
            EntryKind.text => ('TXT', tokens.accentText),
            _ => (widget.zh ? '笔记' : 'Note', tokens.accentText),
          };

    final excerpt = entry != null ? cleanRecentRecordExcerpt(entry) : '';
    final detailText = map != null
        ? (widget.zh ? '${map.nodeCount} 个节点' : '${map.nodeCount} nodes')
        : excerpt;

    final coverImg = entry?.coverImage;
    final iconWidget = DesktopDocumentIcon(kind: entry?.kind, size: 42);
    final leading = (coverImg != null && coverImg.isNotEmpty)
        ? ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox.square(
              dimension: 42,
              child: VaultRecordThumbnail(
                fs: widget.repo.fs,
                relativePath: coverImg,
                cacheKey:
                    '${identityHashCode(widget.repo.fs)}:$coverImg:${entry!.modified.millisecondsSinceEpoch}:rc',
                cacheWidth: 128,
                fallback: iconWidget,
              ),
            ),
          )
        : iconWidget;

    final cardFill = dark
        ? (_hovered
              ? tokens.surfacePillTop.withValues(alpha: 0.86)
              : tokens.surfaceCardTopSolid.withValues(alpha: 0.68))
        : (_hovered
              ? Colors.white.withValues(alpha: 0.94)
              : Colors.white.withValues(alpha: 0.74));
    final cardBorder = _hovered
        ? tokens.accent.withValues(alpha: dark ? 0.36 : 0.28)
        : (dark
              ? Colors.white.withValues(alpha: 0.08)
              : tokens.borderRgb.withValues(alpha: 0.12));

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
                  color: cardFill,
                  border: Border.all(color: cardBorder, width: 0.85),
                  boxShadow: [
                    BoxShadow(
                      color: (dark ? Colors.black : tokens.shadowRgb)
                          .withValues(alpha: dark ? .28 : .08),
                      blurRadius: 10,
                      spreadRadius: -3,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 11,
                  ),
                  child: Row(
                    children: [
                      leading,
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      height: 1.3,
                                      fontWeight: FontWeight.w600,
                                      color: paper.ink,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6.5,
                                    vertical: 1.8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: badgeColor.withValues(
                                      alpha: dark ? 0.22 : 0.11,
                                    ),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    badgeLabel,
                                    style: TextStyle(
                                      fontSize: 9.8,
                                      fontWeight: FontWeight.w700,
                                      color: dark
                                          ? Color.lerp(
                                              badgeColor,
                                              Colors.white,
                                              0.30,
                                            )
                                          : badgeColor,
                                      height: 1.15,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              detailText.isNotEmpty
                                  ? '${libraryName(path)} · ${formatWhen(widget.doc.time, chinese: widget.zh)} · $detailText'
                                  : '${libraryName(path)} · ${formatWhen(widget.doc.time, chinese: widget.zh)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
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
                      if (widget.onOpenBook != null && path.isNotEmpty)
                        AnimatedOpacity(
                          duration: DesktopMotion.hoverDuration,
                          opacity: _hovered ? 1.0 : 0.0,
                          child: IgnorePointer(
                            ignoring: !_hovered,
                            child: Tooltip(
                              message: widget.zh ? '打开所在书本' : 'Open Book',
                              child: IconButton(
                                key: ValueKey('desktop-recent-book-${item.path}'),
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints.tightFor(
                                  width: 28,
                                  height: 28,
                                ),
                                padding: EdgeInsets.zero,
                                onPressed: () => widget.onOpenBook!(path),
                                icon: Icon(
                                  Icons.folder_open_rounded,
                                  size: 15,
                                  color: paper.inkMuted,
                                ),
                              ),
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
    );
  }
}

/// PureCloud `.liquid-pill-track` recessed filter capsules for the desktop
/// Recent section (`全部 / 笔记 / 脑图 / 文档`).
class DesktopRecentFilterBar extends StatelessWidget {
  const DesktopRecentFilterBar({
    super.key,
    required this.value,
    required this.chinese,
    required this.onChanged,
  });

  final String value;
  final bool chinese;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final options = <(String, String)>[
      ('all', chinese ? '全部' : 'All'),
      ('notes', chinese ? '笔记' : 'Notes'),
      ('maps', chinese ? '脑图' : 'Maps'),
      ('docs', chinese ? '文档' : 'Docs'),
    ];
    return DecoratedBox(
      key: const ValueKey('desktop-recent-filter-bar'),
      decoration: BoxDecoration(
        color: paper.slotTrackFill,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: dark
              ? Colors.white.withValues(alpha: 0.08)
              : tokens.borderRgb.withValues(alpha: 0.14),
          width: 0.8,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(2.5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (id, label) in options)
              _FilterPillTab(
                key: ValueKey('desktop-recent-filter-$id'),
                label: label,
                selected: value == id,
                onTap: () => onChanged(id),
              ),
          ],
        ),
      ),
    );
  }
}

class _FilterPillTab extends StatelessWidget {
  const _FilterPillTab({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    return SpringPressScale(
      pressedScale: 0.96,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: DesktopMotion.hoverDuration,
            curve: DesktopMotion.smooth,
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4.5),
            decoration: BoxDecoration(
              color: selected
                  ? paper.slotThumbFill
                  : paper.slotThumbFill.withValues(alpha: 0.0),
              borderRadius: BorderRadius.circular(999),
              boxShadow: selected ? paper.waterDropThumbShadows : const [],
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? paper.ink : paper.inkMuted,
                height: 1.2,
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
        _SpringViewModePill(grid: grid, chinese: zh, onChange: onChange),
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

/// PureCloud `.cg-video-flat-card` flat-inset crystalline shelf book card
/// featuring an Apple Journal style cover rendered from the book's most
/// recently opened record.
class DesktopShelfBook extends StatefulWidget {
  const DesktopShelfBook({
    super.key,
    required this.book,
    required this.repo,
    required this.summary,
    required this.onTap,
    required this.onMenu,
    this.recentRecord,
    this.chinese = true,
  });

  final NotebookInfo book;
  final VaultRepository repo;
  final String summary;
  final VoidCallback onTap;
  final VoidCallback onMenu;
  final BookRecentRecord? recentRecord;
  final bool chinese;

  @override
  State<DesktopShelfBook> createState() => _DesktopShelfBookState();
}

class _DesktopShelfBookState extends State<DesktopShelfBook> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final cardRadius = BorderRadius.circular(18);
    final cardFill = dark
        ? (_hovered
              ? tokens.surfacePillTop.withValues(alpha: 0.86)
              : tokens.surfaceCardTopSolid.withValues(alpha: 0.68))
        : (_hovered
              ? Colors.white.withValues(alpha: 0.95)
              : Colors.white.withValues(alpha: 0.76));
    final borderColor = _hovered
        ? tokens.accent.withValues(alpha: dark ? 0.38 : 0.28)
        : (dark
              ? Colors.white.withValues(alpha: 0.08)
              : tokens.borderRgb.withValues(alpha: 0.12));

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
            offset: _hovered ? const Offset(0, -0.014) : Offset.zero,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onTap,
              onSecondaryTap: widget.onMenu,
              child: AnimatedContainer(
                duration: DesktopMotion.hoverDuration,
                curve: DesktopMotion.smooth,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  borderRadius: cardRadius,
                  color: cardFill,
                  border: Border.all(color: borderColor, width: 0.85),
                  boxShadow: [
                    BoxShadow(
                      color: (dark ? Colors.black : tokens.shadowRgb)
                          .withValues(alpha: dark ? 0.30 : 0.09),
                      blurRadius: _hovered ? 14 : 10,
                      spreadRadius: -3,
                      offset: Offset(0, _hovered ? 5 : 3),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AspectRatio(
                      aspectRatio: 1.24,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          DesktopBookCover(
                            book: widget.book,
                            repo: widget.repo,
                            title: widget.book.title,
                            recentRecord: widget.recentRecord,
                            chinese: widget.chinese,
                          ),
                          if (widget.book.starred)
                            Positioned(
                              top: 8,
                              right: 8,
                              child: Container(
                                width: 24,
                                height: 24,
                                decoration: BoxDecoration(
                                  color: dark
                                      ? Colors.black.withValues(alpha: 0.56)
                                      : Colors.white.withValues(alpha: 0.88),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Icon(
                                  Icons.bookmark_rounded,
                                  color: paper.coverStarGold,
                                  size: 15,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(6, 9, 0, 2),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  widget.book.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: -0.2,
                                    color: paper.ink,
                                    height: 1.28,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '${widget.summary} · ${formatDateShort(widget.book.modified)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: EditorialStyle.tabular(
                                    TextStyle(
                                      fontSize: 11.2,
                                      color: paper.inkMuted,
                                      height: 1.25,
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
                                fixedSize: const Size(30, 30),
                                minimumSize: const Size(30, 30),
                                padding: EdgeInsets.zero,
                              ),
                              icon: Icon(
                                Icons.more_horiz_rounded,
                                size: 17.5,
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
    );
  }
}
