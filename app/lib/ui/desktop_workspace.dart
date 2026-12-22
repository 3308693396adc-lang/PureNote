import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../state/app_host.dart';
import '../state/library_controller.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import '../vault/vault_repository.dart';
import 'book_navigation.dart';
import 'desktop_book_cover.dart';
import 'desktop_motion.dart';
import 'desktop_window_controls.dart';
import 'pure_focus_sheet.dart';
import 'pure_sidebar_icons.dart';
import 'trash_page.dart';

typedef DesktopActions = ({VoidCallback search, VoidCallback assistant});
typedef DesktopDropWrapper = Widget Function({
  required String targetPath,
  required Widget child,
  Key? dropKey,
  bool promptBookForRootNote,
});

/// PureCloud-aligned desktop workspace shell:
/// - Transparent sidebar directly over the 3-layer aurora backdrop with no app
///   icon, clean wordmark, circular water-drop collapse pill, elastic width
///   transitions, full-pill elevated active nav states, and spring-expanding
///   book directory branches.
/// - Floating `26px` water-drop crystal stage with rounded pill command bar.
class DesktopWorkspace extends StatefulWidget {
  const DesktopWorkspace({
    super.key,
    required this.library,
    required this.actions,
    required this.onImport,
    required this.onSettings,
    required this.wrapDrop,
    required this.child,
    this.host,
    this.onFocus,
  });

  final LibraryController library;
  final DesktopActions actions;
  final VoidCallback onImport;
  final VoidCallback onSettings;
  final DesktopDropWrapper wrapDrop;
  final Widget child;
  final AppHost? host;
  final VoidCallback? onFocus;

  static bool supported(BuildContext context, double width) =>
      width >= 480 &&
      switch (Theme.of(context).platform) {
        TargetPlatform.windows ||
        TargetPlatform.macOS ||
        TargetPlatform.linux => true,
        _ => false,
      };

  @override
  State<DesktopWorkspace> createState() => _DesktopWorkspaceState();
}

class _DesktopWorkspaceState extends State<DesktopWorkspace>
    with SingleTickerProviderStateMixin {
  bool? _collapsed;
  bool _sidebarTransitioning = false;
  double? _frozenStageWidth;
  double _animFromSidebarWidth = 220.0;
  double _animToSidebarWidth = 220.0;
  double? _lastLayoutWidth;
  late final AnimationController _sidebarController;
  late final Animation<double> _sidebarCurve;
  final _expanded = <String>{};
  String? _lastBook;

  LibraryController get library => widget.library;
  bool get zh => Localizations.localeOf(context).languageCode == 'zh';

  @override
  void initState() {
    super.initState();
    _sidebarController = AnimationController(
      vsync: this,
      duration: DesktopMotion.sidebarDuration,
      value: 1.0,
    );
    _sidebarCurve = CurvedAnimation(
      parent: _sidebarController,
      curve: DesktopMotion.springSidebar,
    );
    _sidebarController.addStatusListener(_handleSidebarStatus);
    _followBook();
  }

  void _handleSidebarStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _sidebarTransitioning && mounted) {
      setState(() {
        _sidebarTransitioning = false;
        _frozenStageWidth = null;
      });
    }
  }

  @override
  void dispose() {
    _sidebarController.removeStatusListener(_handleSidebarStatus);
    _sidebarController.dispose();
    super.dispose();
  }

  void _toggleSidebar({
    required bool currentRail,
    required double currentSidebarWidth,
    required double nextSidebarWidth,
    required double currentStageWidth,
  }) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (reduceMotion) {
      setState(() {
        _collapsed = !currentRail;
        _sidebarTransitioning = false;
        _frozenStageWidth = null;
      });
      return;
    }
    final liveFrom = _sidebarTransitioning
        ? lerpDouble(
            _animFromSidebarWidth,
            _animToSidebarWidth,
            _sidebarCurve.value,
          )!
        : currentSidebarWidth;
    setState(() {
      // Freeze stage content at the PRE-CLICK width so Frame 0 and every
      // flight frame perform ZERO HomePage / card-grid relayout or texture
      // re-rasterization. Content settles cleanly once the glide lands.
      _frozenStageWidth ??= currentStageWidth;
      _animFromSidebarWidth = liveFrom;
      _animToSidebarWidth = nextSidebarWidth;
      _collapsed = !currentRail;
      _sidebarTransitioning = true;
    });
    _sidebarController.forward(from: 0.0);
  }

  @override
  void didUpdateWidget(DesktopWorkspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.library != library) {
      _expanded.clear();
      _lastBook = null;
    }
    _followBook();
  }

  void _followBook() {
    if (_lastBook == library.notebook) return;
    _lastBook = library.notebook;
    _expanded.addAll(
      bookAncestors(_lastBook ?? '').where((path) => path.isNotEmpty),
    );
  }

  Future<void> _openTrash() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => TrashPage(library: library)),
    );
    if (mounted) await library.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    const stageRadiusValue = 26.0;
    final stageRadius = BorderRadius.circular(stageRadiusValue);
    final stageBorderColor = dark
        ? Colors.white.withValues(alpha: 0.08)
        : tokens.borderRgb.withValues(alpha: 0.14);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        if (_lastLayoutWidth != null && (_lastLayoutWidth! - width).abs() > 0.5) {
          if (_sidebarTransitioning) {
            _sidebarController.value = 1.0;
            _sidebarTransitioning = false;
            _frozenStageWidth = null;
          }
        }
        _lastLayoutWidth = width;
        final forcedRail = width < 840;
        final rail = forcedRail || (_collapsed ?? width < 960);
        final expandedWidth = (width * .178).clamp(206.0, 250.0);
        final targetSidebarWidth = rail ? 68.0 : expandedWidth;
        final settledStageWidth =
            (width - targetSidebarWidth - 10).clamp(120.0, double.infinity);

        // During flight, keep the expanded sidebar's cached GPU layer mounted
        // and glide it cleanly via Transform.translate rather than snapping
        // text away on Frame 0 and exposing a 160px empty gap.
        final renderRailContent = !_sidebarTransitioning && rail;
        final sidebarContentWidth = renderRailContent ? 68.0 : expandedWidth;
        final lockedStageWidth = _sidebarTransitioning
            ? (_frozenStageWidth ?? settledStageWidth)
            : null;
        final toolbarStageWidth = lockedStageWidth ?? settledStageWidth;

        // Pre-build stable RepaintBoundary subtrees OUTSIDE AnimatedBuilder so
        // every flight frame performs zero widget rebuilds inside the sidebar
        // or main library stage.
        final cachedSidebar = RepaintBoundary(
          child: _sidebar(
            paper,
            rail: renderRailContent,
            effectiveRail: rail,
            forced: forcedRail,
            expandedWidth: expandedWidth,
            currentStageWidth: settledStageWidth,
            interactive: true,
          ),
        );
        final cachedToolbar = _toolbar(paper, stageWidth: toolbarStageWidth);
        final cachedStageContent = RepaintBoundary(child: widget.child);

        final stageDecoration = BoxDecoration(
          borderRadius: stageRadius,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              tokens.surfacePanelTopSolid.withValues(
                alpha: dark ? 0.84 : 0.72,
              ),
              tokens.surfacePanelBottomSolid.withValues(
                alpha: dark ? 0.78 : 0.58,
              ),
            ],
          ),
          border: Border.all(
            color: stageBorderColor,
            width: 0.85,
          ),
          // Constant ultra-light shadow avoids any end-of-flight shadow pop.
          boxShadow: [
            BoxShadow(
              color: (dark ? Colors.black : tokens.shadowRgb)
                  .withValues(alpha: dark ? 0.18 : 0.05),
              blurRadius: 8,
              spreadRadius: -2,
              offset: const Offset(0, 3),
            ),
          ],
        );

        Widget buildShell(double liveSidebarWidth, double progress) {
          final slideDx = _sidebarTransitioning
              ? (rail ? -progress * 14.0 : -(1.0 - progress) * 14.0)
              : 0.0;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnimatedContainer(
                key: const ValueKey('desktop-sidebar'),
                duration: Duration.zero,
                width: liveSidebarWidth,
                child: ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    minWidth: sidebarContentWidth,
                    maxWidth: sidebarContentWidth,
                    child: Transform.translate(
                      offset: Offset(slideDx, 0),
                      child: cachedSidebar,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(0, 10, 10, 10),
                  child: DecoratedBox(
                    decoration: stageDecoration,
                    child: ClipRRect(
                      borderRadius: stageRadius,
                      child: Column(
                        children: [
                          cachedToolbar,
                          Expanded(
                            child: ClipRect(
                              child: OverflowBox(
                                alignment: Alignment.topLeft,
                                minWidth: lockedStageWidth,
                                maxWidth: lockedStageWidth,
                                child: cachedStageContent,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        }

        if (!_sidebarTransitioning) {
          return buildShell(targetSidebarWidth, 1.0);
        }

        return AnimatedBuilder(
          animation: _sidebarCurve,
          builder: (context, _) {
            final t = _sidebarCurve.value;
            final liveWidth = lerpDouble(
              _animFromSidebarWidth,
              _animToSidebarWidth,
              t,
            )!;
            return buildShell(liveWidth, t);
          },
        );
      },
    );
  }

  Widget _sidebar(
    PaperPalette paper, {
    required bool rail,
    required bool effectiveRail,
    required bool forced,
    required double expandedWidth,
    required double currentStageWidth,
    bool interactive = true,
  }) {
    final tokens = paper.tokens;
    final active = library.query.isEmpty && library.notebook == null
        ? library.section
        : null;
    final collapse = DesktopPillButton(
      key: interactive ? const ValueKey('desktop-toggle-sidebar') : null,
      size: 32,
      tooltip: effectiveRail
          ? (zh ? '展开侧栏' : 'Expand sidebar')
          : (zh ? '收起侧栏' : 'Collapse sidebar'),
      onPressed: () {
        final curW = effectiveRail ? 68.0 : expandedWidth;
        final nextW = effectiveRail ? expandedWidth : 68.0;
        _toggleSidebar(
          currentRail: effectiveRail,
          currentSidebarWidth: curW,
          nextSidebarWidth: nextW,
          currentStageWidth: currentStageWidth,
        );
      },
      iconWidget: DesktopSidebarToggleGlyph(
        collapsed: effectiveRail,
        size: 15.5,
      ),
    );

    Widget section(String id, String label, PureSidebarIconKind iconKind) {
      final selected = active == id;
      final button = _NavigationItem(
        key: interactive
            ? ValueKey('home-tab-${id == 'all' ? 'books' : id}')
            : null,
        label: label,
        icon: PureSidebarIcon(
          iconKind,
          size: 18.0,
          selected: selected,
          color: selected
              ? tokens.accentText
              : tokens.accentText.withValues(alpha: 0.78),
          tintColor: tokens.accent,
        ),
        selected: selected,
        rail: rail,
        paintSelection: false,
        onTap: () => library.setSection(id),
      );
      if (!interactive || (id != 'all' && id != 'quick')) return button;
      return widget.wrapDrop(
        targetPath: '',
        dropKey: ValueKey(
          id == 'all' ? 'sidebar-root-books-drop' : 'section-quick-drop',
        ),
        promptBookForRootNote: id == 'all',
        child: button,
      );
    }

    const sectionIds = ['all', 'recent', 'quick', 'starred'];
    final activeSectionIndex =
        active == null ? null : sectionIds.indexOf(active);

    return Padding(
      padding: EdgeInsets.fromLTRB(rail ? 10 : 14, 10, rail ? 10 : 14, 14),
      child: Column(
        children: [
          SizedBox(
            height: 54,
            child: DesktopTitleBarDragRegion(
              child: rail
                  ? Center(
                      child: forced
                          ? GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: library.showAll,
                              child: Text(
                                'PN',
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 15,
                                  letterSpacing: -0.6,
                                  color: paper.ink,
                                ),
                              ),
                            )
                          : collapse,
                    )
                  : Row(
                      children: [
                        const SizedBox(width: 8),
                        Expanded(
                          child: SpringPressScale(
                            pressedScale: 0.975,
                            child: MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: library.showAll,
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      'PureNote',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 16.5,
                                        letterSpacing: -0.45,
                                        color: paper.ink,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        collapse,
                      ],
                    ),
            ),
          ),
          Expanded(
            child: CustomScrollView(
              primary: false,
              slivers: [
                SliverList.list(
                  children: [
                    if (!rail) _heading(zh ? '工作区' : 'Workspace'),
                    _WorkspaceSectionGroup(
                      activeIndex: activeSectionIndex != null &&
                              activeSectionIndex >= 0
                          ? activeSectionIndex
                          : null,
                      children: [
                        section(
                          'all',
                          zh ? '书本' : 'Books',
                          PureSidebarIconKind.books,
                        ),
                        section(
                          'recent',
                          zh ? '最近' : 'Recent',
                          PureSidebarIconKind.recent,
                        ),
                        section(
                          'quick',
                          zh ? '速记' : 'Quick Notes',
                          PureSidebarIconKind.quickNotes,
                        ),
                        section(
                          'starred',
                          zh ? '收藏' : 'Favorites',
                          PureSidebarIconKind.starred,
                        ),
                      ],
                    ),
                  ],
                ),
                if (!rail) ..._directory(interactive: interactive),
              ],
            ),
          ),
          Divider(
            height: 18,
            indent: 8,
            endIndent: 8,
            color: tokens.border,
          ),
          if (widget.onFocus != null)
            _NavigationItem(
              key: interactive ? const ValueKey('desktop-focus') : null,
              label: zh ? '专注' : 'Focus',
              rail: rail,
              icon: PureSidebarIcon(
                PureSidebarIconKind.focus,
                size: 18.0,
                color: tokens.accentText.withValues(alpha: 0.72),
                tintColor: tokens.accent,
              ),
              trailing: !rail && widget.host != null
                  ? PureFocusSidebarBadge(host: widget.host!)
                  : null,
              onTap: widget.onFocus!,
            ),
          _NavigationItem(
            key: interactive ? const ValueKey('desktop-trash') : null,
            label: zh ? '回收站' : 'Trash',
            rail: rail,
            icon: PureSidebarIcon(
              PureSidebarIconKind.trash,
              size: 18.0,
              color: tokens.accentText.withValues(alpha: 0.80),
              tintColor: tokens.accent,
            ),
            onTap: _openTrash,
          ),
          _NavigationItem(
            key: interactive ? const ValueKey('top-settings-btn') : null,
            label: zh ? '设置' : 'Settings',
            rail: rail,
            icon: PureSidebarIcon(
              PureSidebarIconKind.settings,
              size: 18.0,
              color: tokens.accentText.withValues(alpha: 0.80),
              tintColor: tokens.accent,
            ),
            onTap: widget.onSettings,
          ),
        ],
      ),
    );
  }

  Widget _heading(String label) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 12, 8, 6),
    child: Text(
      label,
      style: TextStyle(
        fontSize: 11.2,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.25,
        color: PaperPalette.of(context).inkSubtle,
      ),
    ),
  );

  List<Widget> _directory({bool interactive = true}) {
    final books = library.allBooks;
    if (books.isEmpty ||
        (library.notebook == null &&
            library.section == 'all' &&
            library.query.isEmpty &&
            books.every((book) => book.parent.isEmpty))) {
      return const [];
    }
    final byParent = <String, List<NotebookInfo>>{};
    for (final book in books) {
      (byParent[book.parent] ??= []).add(book);
    }

    List<NotebookInfo> orderedChildren(String parent) {
      final children = byParent[parent];
      if (children == null || children.isEmpty) return const [];
      final byName = parent.isNotEmpty || library.sortMode == 'name';
      if (byName) {
        final copy = [...children];
        copy.sort(
          (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        );
        return copy;
      }
      return library.repo.tree.sort(parent, children, (book) => book.id);
    }

    Widget buildBranch(NotebookInfo book, int depth) {
      final open = _expanded.contains(book.name);
      final children = orderedChildren(book.name);
      final hasChildren = children.isNotEmpty;

      final bookAccent = Color.lerp(
        desktopBookColor(book),
        PaperPalette.of(context).ink,
        .18,
      )!;
      final navItem = _NavigationItem(
        key: interactive ? ValueKey('directory-book-${book.name}') : null,
        label: book.title,
        tooltip: book.name.replaceAll('/', ' › '),
        icon: PureSidebarIcon(
          PureSidebarIconKind.bookFolder,
          size: 17.0,
          selected: library.notebook == book.name && library.query.isEmpty,
          color: bookAccent,
          tintColor: desktopBookColor(book),
        ),
        selected: library.notebook == book.name && library.query.isEmpty,
        indent: depth.clamp(0, 4) * 13.0,
        onTap: () => library.openBook(book.name),
        trailing: !hasChildren
            ? null
            : _DirectoryExpandButton(
                key: interactive
                    ? ValueKey('directory-expand-${book.name}')
                    : null,
                open: open,
                tooltip: open
                    ? (zh ? '收起子书本' : 'Collapse sub-books')
                    : (zh ? '展开子书本' : 'Expand sub-books'),
                onPressed: () => setState(() {
                  if (open) {
                    _expanded.remove(book.name);
                  } else {
                    _expanded.add(book.name);
                  }
                }),
              ),
      );
      final row = interactive
          ? widget.wrapDrop(
              targetPath: book.name,
              dropKey: ValueKey('directory-drop-${book.name}'),
              child: navItem,
            )
          : navItem;

      if (!hasChildren) return row;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          row,
          DesktopCollapse(
            open: open,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final child in children) buildBranch(child, depth + 1),
              ],
            ),
          ),
        ],
      );
    }

    final roots = orderedChildren('');
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: _heading(zh ? '书本目录' : 'Book folders'),
        ),
      ),
      SliverList.builder(
        itemCount: roots.length,
        itemBuilder: (context, index) => buildBranch(roots[index], 0),
      ),
    ];
  }

  Widget _toolbar(PaperPalette paper, {required double stageWidth}) {
    final tokens = paper.tokens;
    final query = library.query.trim();
    final wide =
        stageWidth >= 820 && MediaQuery.textScalerOf(context).scale(13) < 17;

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: SizedBox(
        key: const ValueKey('desktop-toolbar'),
        height: 62,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const DesktopTitleBarDragRegion(),
            Padding(
              padding: EdgeInsets.only(left: wide ? 24 : 16, right: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: RepaintBoundary(
                        child: _DesktopSearchPill(
                          maxWidth: (stageWidth * .36).clamp(128, 348),
                          query: query,
                          wide: wide,
                          zh: zh,
                          onTap: widget.actions.search,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  RepaintBoundary(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        DesktopPillButton(
                          key: const ValueKey('top-import-btn'),
                          size: 34,
                          icon: Icons.file_upload_outlined,
                          iconSize: 16.5,
                          label: wide ? (zh ? '导入' : 'Import') : null,
                          tooltip: zh ? '导入' : 'Import',
                          onPressed: widget.onImport,
                        ),
                        const SizedBox(width: 8),
                        DesktopPillButton(
                          key: const ValueKey('nav-assistant'),
                          size: 34,
                          icon: Icons.auto_awesome_outlined,
                          iconSize: 16.5,
                          label: wide ? (zh ? 'AI 助手' : 'AI Assistant') : null,
                          tooltip: zh ? 'AI 助手' : 'AI Assistant',
                          onPressed: widget.actions.assistant,
                        ),
                        const SizedBox(width: 4),
                        DesktopWindowControls(
                          compact: stageWidth < 500,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DesktopSearchPill extends StatefulWidget {
  const _DesktopSearchPill({
    required this.maxWidth,
    required this.query,
    required this.wide,
    required this.zh,
    required this.onTap,
  });

  final double maxWidth;
  final String query;
  final bool wide;
  final bool zh;
  final VoidCallback onTap;

  @override
  State<_DesktopSearchPill> createState() => _DesktopSearchPillState();
}

class _DesktopSearchPillState extends State<_DesktopSearchPill> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final hasQuery = widget.query.isNotEmpty;

    return SpringPressScale(
      pressedScale: 0.985,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: GestureDetector(
          key: const ValueKey('top-search-btn'),
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: DesktopMotion.hoverDuration,
            curve: DesktopMotion.smooth,
            constraints: BoxConstraints(
              minWidth: 0,
              maxWidth: widget.maxWidth,
              minHeight: 36,
              maxHeight: 36,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 13),
            decoration: BoxDecoration(
              color: _hovered || hasQuery
                  ? (dark
                        ? tokens.surfaceCardTopSolid.withValues(alpha: 0.92)
                        : Colors.white.withValues(alpha: 0.90))
                  : tokens.wellBg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: hasQuery || _hovered
                    ? tokens.accent.withValues(alpha: dark ? 0.30 : 0.24)
                    : (dark
                          ? Colors.white.withValues(alpha: 0.08)
                          : tokens.borderRgb.withValues(alpha: 0.16)),
                width: 0.85,
              ),
              boxShadow: _hovered
                  ? [
                      BoxShadow(
                        color: tokens.shadowRgb.withValues(
                          alpha: dark ? 0.34 : 0.08,
                        ),
                        blurRadius: 12,
                        offset: const Offset(0, 3),
                      ),
                    ]
                  : const [],
            ),
            child: Row(
              children: [
                Icon(
                  Icons.search_rounded,
                  size: 17.5,
                  color: hasQuery ? tokens.accentText : paper.inkMuted,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    hasQuery
                        ? widget.query
                        : (widget.zh
                              ? '搜索笔记、书本和脑图'
                              : 'Search notes, books and maps'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: hasQuery ? FontWeight.w600 : FontWeight.w400,
                      color: hasQuery ? paper.ink : paper.inkMuted,
                    ),
                  ),
                ),
                if (widget.wide && !hasQuery)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: dark
                          ? Colors.white.withValues(alpha: 0.07)
                          : Colors.white.withValues(alpha: 0.68),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      'Ctrl K',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: paper.inkSubtle,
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

class _DirectoryExpandButton extends StatelessWidget {
  const _DirectoryExpandButton({
    super.key,
    required this.open,
    required this.tooltip,
    required this.onPressed,
  });

  final bool open;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    return Tooltip(
      message: tooltip,
      child: SpringPressScale(
        pressedScale: 0.93,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onPressed,
            child: SizedBox.square(
              dimension: 28,
              child: Center(
                child: AnimatedRotation(
                  turns: open ? 0.25 : 0.0,
                  duration: DesktopMotion.collapseDuration,
                  curve: DesktopMotion.springElastic,
                  child: Icon(
                    Icons.chevron_right_rounded,
                    size: 16.5,
                    color: paper.inkMuted,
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

/// Pure static water-drop selection pill for sidebar items.
/// Always animated via holistic `AnimatedOpacity` / transform rather than
/// `BoxDecoration.lerp`, preventing Flutter's `Border.lerp(border, null, t)`
/// from flashing a hollow white outline while the fill fades out.
class _DesktopNavSelectionPill extends StatelessWidget {
  const _DesktopNavSelectionPill({super.key});

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? [
                  Color.lerp(tokens.selectedFill, Colors.white, 0.05)!,
                  tokens.surfaceCardBottomSolid.withValues(alpha: 0.90),
                ]
              : [
                  Color.lerp(tokens.selectedFill, Colors.white, 0.52)!,
                  tokens.selectedFill.withValues(alpha: 0.94),
                ],
        ),
        border: Border.all(
          color: dark
              ? Colors.white.withValues(alpha: 0.10)
              : tokens.borderRgb.withValues(alpha: 0.14),
          width: 0.85,
        ),
        boxShadow: paper.waterDropPillShadows,
      ),
    );
  }
}

/// Hosts the 4 primary workspace tabs with a single physics-spring water-drop
/// selection pill gliding smoothly along Y so switching sections never flashes
/// dual or hollow borders.
class _WorkspaceSectionGroup extends StatefulWidget {
  const _WorkspaceSectionGroup({
    required this.activeIndex,
    required this.children,
  });

  final int? activeIndex;
  final List<Widget> children;

  static const double itemSlotHeight = 44.0;

  @override
  State<_WorkspaceSectionGroup> createState() => _WorkspaceSectionGroupState();
}

class _WorkspaceSectionGroupState extends State<_WorkspaceSectionGroup>
    with SingleTickerProviderStateMixin {
  late final AnimationController _slideController;

  @override
  void initState() {
    super.initState();
    _slideController = AnimationController.unbounded(
      vsync: this,
      value: (widget.activeIndex ?? 0).toDouble(),
    );
  }

  @override
  void didUpdateWidget(covariant _WorkspaceSectionGroup oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.activeIndex;
    final prev = oldWidget.activeIndex;
    if (next == null || next == prev) return;
    if (prev == null || MediaQuery.disableAnimationsOf(context)) {
      _slideController.value = next.toDouble();
      return;
    }
    final maxIdx = (widget.children.length - 1).toDouble();
    _slideController.animateWith(
      SpringSimulation(
        LiquidSpring.snappy,
        _slideController.value.clamp(-0.2, maxIdx + 0.2),
        next.toDouble(),
        0.0,
      ),
    );
  }

  @override
  void dispose() {
    _slideController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final visible = widget.activeIndex != null;
    final maxIdx = (widget.children.length - 1).toDouble();
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: 2,
          height: 40,
          child: IgnorePointer(
            child: AnimatedOpacity(
              duration: DesktopMotion.hoverDuration,
              curve: DesktopMotion.smooth,
              opacity: visible ? 1.0 : 0.0,
              child: AnimatedBuilder(
                animation: _slideController,
                builder: (context, child) {
                  final pos = _slideController.value.clamp(-0.14, maxIdx + 0.14);
                  return Transform.translate(
                    offset: Offset(0, pos * _WorkspaceSectionGroup.itemSlotHeight),
                    child: child,
                  );
                },
                child: const _DesktopNavSelectionPill(
                  key: ValueKey('desktop-workspace-spring-pill'),
                ),
              ),
            ),
          ),
        ),
        Column(
          mainAxisSize: MainAxisSize.min,
          children: widget.children,
        ),
      ],
    );
  }
}

class _NavigationItem extends StatefulWidget {
  const _NavigationItem({
    super.key,
    required this.label,
    required this.icon,
    required this.onTap,
    this.rail = false,
    this.selected = false,
    this.paintSelection = true,
    this.indent = 0,
    this.trailing,
    this.tooltip,
  });

  final String label;
  final Widget icon;
  final VoidCallback onTap;
  final bool rail;
  final bool selected;
  final bool paintSelection;
  final double indent;
  final Widget? trailing;
  final String? tooltip;

  @override
  State<_NavigationItem> createState() => _NavigationItemState();
}

class _NavigationItemState extends State<_NavigationItem> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final selected = widget.selected;
    final fg = selected ? paper.ink : paper.ink.withValues(alpha: 0.88);
    final radius = BorderRadius.circular(999);
    final hoverTint = tokens.accent.withValues(alpha: dark ? 0.11 : 0.065);

    final button = Semantics(
      button: true,
      selected: selected,
      label: widget.rail ? widget.label : null,
      child: RepaintBoundary(
        child: SpringPressScale(
          pressedScale: 0.978,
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
              child: SizedBox(
                height: 40,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // Pure same-hue hover wash (never lerps Border <-> null or gradient <-> color).
                    AnimatedContainer(
                      duration: DesktopMotion.hoverDuration,
                      curve: DesktopMotion.smooth,
                      decoration: BoxDecoration(
                        borderRadius: radius,
                        color: (_hovered && !selected)
                            ? hoverTint
                            : hoverTint.withValues(alpha: 0.0),
                      ),
                    ),
                    // Holistic alpha/scale selection pill for directory items (zero hollow-border frame).
                    if (widget.paintSelection)
                      IgnorePointer(
                        child: AnimatedOpacity(
                          duration: DesktopMotion.hoverDuration,
                          curve: DesktopMotion.smooth,
                          opacity: selected ? 1.0 : 0.0,
                          child: AnimatedScale(
                            duration: const Duration(milliseconds: 180),
                            curve: DesktopMotion.springSidebar,
                            scale: selected ? 1.0 : 0.965,
                            child: const _DesktopNavSelectionPill(),
                          ),
                        ),
                      ),
                    IconTheme.merge(
                      data: IconThemeData(
                        color: selected ? tokens.accentText : fg,
                      ),
                      child: widget.rail
                          ? Center(child: widget.icon)
                          : Padding(
                              padding: EdgeInsets.only(
                                left: 13 + widget.indent,
                                right: widget.trailing == null ? 12 : 6,
                              ),
                              child: Row(
                                children: [
                                  widget.icon,
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      widget.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: fg,
                                        fontSize: 13.2,
                                        fontWeight: selected
                                            ? FontWeight.w600
                                            : FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                  ?widget.trailing,
                                ],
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
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: widget.rail || widget.tooltip != null
          ? Tooltip(message: widget.tooltip ?? widget.label, child: button)
          : button,
    );
  }
}
