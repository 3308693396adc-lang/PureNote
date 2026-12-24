import 'dart:async';
import 'dart:math' as math;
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
import 'desktop_library.dart';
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

/// Desktop library with a collapsible book directory and a persistent stage.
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
    this.onNewQuickNote,
  });

  final LibraryController library;
  final DesktopActions actions;
  final VoidCallback onImport;
  final VoidCallback onSettings;
  final DesktopDropWrapper wrapDrop;
  final Widget child;
  final AppHost? host;
  final VoidCallback? onFocus;
  final VoidCallback? onNewQuickNote;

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
  static const _railWidth = 68.0;
  static const _minSidebarWidth = 180.0;
  static const _maxSidebarWidth = 380.0;
  static const _minStageWidth = 420.0;
  bool? _collapsed;
  bool _settledRail = false;
  double? _customExpandedWidth;
  bool _resizerHovered = false;
  bool _resizing = false;
  final _shelfSnapshot = SnapshotController();
  Size? _lastLayoutSize;
  late final AnimationController _reveal = AnimationController(
    vsync: this,
    value: 1,
    duration: DesktopMotion.sidebarDuration,
  );
  late final Animation<double> _labels = _reveal.drive(
    CurveTween(curve: const Interval(.34, .94, curve: Curves.easeInOut)),
  );
  final _expanded = <String>{};
  String? _lastBook;
  String? _openingBook;

  LibraryController get library => widget.library;
  bool get zh => Localizations.localeOf(context).languageCode == 'zh';

  @override
  void initState() {
    super.initState();
    _customExpandedWidth = widget.host?.settings.desktopSidebarWidth;
    _followBook();
  }

  @override
  void dispose() {
    _shelfSnapshot.dispose();
    _reveal.dispose();
    super.dispose();
  }

  void _toggleSidebar() {
    final collapse = !(_collapsed ?? _settledRail);
    _collapsed = collapse;
    final target = collapse ? 0.0 : 1.0;
    if (MediaQuery.disableAnimationsOf(context)) {
      _shelfSnapshot.allowSnapshotting = false;
      _reveal.value = target;
      setState(() => _settledRail = collapse);
      return;
    }
    // animateTo starts at the live position and cancels the previous future.
    // The shelf keeps its last committed constraints until the final tick.
    _shelfSnapshot.allowSnapshotting = true;
    _reveal.animateTo(target, curve: DesktopMotion.springSidebar).then((_) {
      if (!mounted || _collapsed != collapse) return;
      _shelfSnapshot.allowSnapshotting = false;
      if (_settledRail != collapse) {
        setState(() => _settledRail = collapse);
      }
    });
  }

  @override
  void didUpdateWidget(DesktopWorkspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.child != widget.child) {
      _shelfSnapshot.allowSnapshotting = false;
    }
    if (oldWidget.host != widget.host) {
      _customExpandedWidth = widget.host?.settings.desktopSidebarWidth;
    }
    if (oldWidget.library != library) {
      _expanded.clear();
      _lastBook = null;
      _openingBook = null;
    }
    _followBook();
  }

  void _followBook() {
    if (_lastBook == library.notebook) return;
    _lastBook = library.notebook;
    // A directory click already opened the path. Don't undo any chevron
    // clicks made while the vault was loading it.
    if (_lastBook == _openingBook) return;
    _expanded.addAll(
      bookAncestors(_lastBook ?? '').where((path) => path.isNotEmpty),
    );
  }

  Future<void> _openFromDirectory(String path) async {
    _openingBook = path;
    try {
      await library.openBook(path);
    } finally {
      if (mounted && _openingBook == path) {
        _followBook();
        _openingBook = null;
      }
    }
  }

  Future<void> _openTrash() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => TrashPage(library: library)),
    );
    if (mounted) await library.refresh();
  }

  void _persistSidebarWidth(double? width) {
    final settings = widget.host?.settings;
    if (settings == null) return;
    settings.desktopSidebarWidth = width;
    unawaited(settings.save().catchError((Object _) {}));
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    const stageRadiusValue = 26.0;
    final stageRadius = BorderRadius.circular(stageRadiusValue);
    final stageBorderColor = dark
        ? tokens.refractRgb.withValues(alpha: 0.14)
        : tokens.refractRgb.withValues(alpha: 0.34);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final forcedRail = width < 840;
        if (_lastLayoutSize != constraints.biggest ||
            (MediaQuery.disableAnimationsOf(context) && _reveal.isAnimating)) {
          _lastLayoutSize = constraints.biggest;
          _shelfSnapshot.allowSnapshotting = false;
          _settledRail = forcedRail || (_collapsed ?? width < 960);
          // Setting the value cancels a running ticker without firing a
          // setState from a completion listener inside LayoutBuilder.
          _reveal.value = _settledRail ? 0 : 1;
        }
        final defaultExpanded = (width * .178).clamp(206.0, 250.0);
        final maxAllowedExpanded = math
            .min(_maxSidebarWidth, math.max(_minSidebarWidth, width - _minStageWidth))
            .toDouble();
        final expandedWidth = (_customExpandedWidth ?? defaultExpanded).clamp(
          _minSidebarWidth,
          maxAllowedExpanded,
        );
        final canResizeSidebar =
            !forcedRail && !_settledRail && !_reveal.isAnimating;
        final stageWidth =
            width - (_settledRail ? _railWidth : expandedWidth) - 10;
        final shelf = Listener(
          onPointerDown: (_) => _shelfSnapshot.allowSnapshotting = false,
          onPointerSignal: (_) => _shelfSnapshot.allowSnapshotting = false,
          child: SnapshotWidget(
            mode: SnapshotMode.permissive,
            controller: _shelfSnapshot,
            child: RepaintBoundary(child: widget.child),
          ),
        );
        final sidebar = _sidebar(
          paper,
          rail: _settledRail,
          forced: forcedRail,
          expandedWidth: expandedWidth,
        );

        final stageDecoration = BoxDecoration(
          borderRadius: stageRadius,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              tokens.surfacePanelTopSolid.withValues(alpha: dark ? 0.82 : 0.66),
              tokens.surfacePanelBottomSolid.withValues(
                alpha: dark ? 0.76 : 0.54,
              ),
            ],
          ),
          border: Border.all(color: stageBorderColor, width: 0.85),
          // PureCloud `.cg-floating-stage` constant diffused elevation without pop.
          boxShadow: [
            BoxShadow(
              color: (dark ? Colors.black : tokens.shadowRgb).withValues(
                alpha: dark ? 0.42 : 0.14,
              ),
              blurRadius: 24,
              spreadRadius: -4,
              offset: const Offset(0, 10),
            ),
            BoxShadow(
              color: (dark ? Colors.black : tokens.shadowRgb).withValues(
                alpha: dark ? 0.22 : 0.07,
              ),
              blurRadius: 8,
              spreadRadius: -2,
              offset: const Offset(0, 3),
            ),
          ],
        );

        // Keep this ancestry identical at rest, in motion and on reversal.
        // Only the sidebar's outer constraints follow the animation.
        return Stack(
          fit: StackFit.expand,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AnimatedContainer(
                  key: const ValueKey('desktop-sidebar'),
                  duration: Duration.zero,
                  child: AnimatedBuilder(
                    animation: _reveal,
                    builder: (context, child) => SizedBox(
                      width: lerpDouble(_railWidth, expandedWidth, _reveal.value),
                      child: child,
                    ),
                    child: sidebar,
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(0, 10, 10, 10),
                    child: DecoratedBox(
                      decoration: stageDecoration,
                      child: ClipRRect(
                        borderRadius: stageRadius,
                        child: Stack(
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _toolbar(paper, stageWidth: stageWidth),
                                Expanded(
                                  // Keep both edges (including the actions) visible while the
                                  // live list is locked to its last committed layout.
                                  child: LayoutBuilder(
                                    builder: (_, box) => FittedBox(
                                      fit: BoxFit.fill,
                                      alignment: Alignment.topLeft,
                                      child: SizedBox(
                                        width: stageWidth,
                                        height: box.maxHeight,
                                        child: shelf,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            // PureCloud `.cg-floating-stage` top specular glint.
                            Positioned(
                              top: 0,
                              left: 24,
                              right: 24,
                              height: 1.3,
                              child: IgnorePointer(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: [
                                        Colors.white.withValues(alpha: 0.0),
                                        Colors.white.withValues(
                                          alpha: dark ? 0.15 : 0.78,
                                        ),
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
                ),
              ],
            ),
            if (canResizeSidebar)
              Positioned(
                left: expandedWidth - 6,
                top: 14,
                bottom: 14,
                width: 12,
                child: Tooltip(
                  message: zh ? '拖动调整侧栏宽度（双击恢复默认）' : 'Drag to resize sidebar (double-click to reset)',
                  waitDuration: const Duration(milliseconds: 650),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.resizeColumn,
                    onEnter: (_) {
                      if (!_resizerHovered) {
                        setState(() => _resizerHovered = true);
                      }
                    },
                    onExit: (_) {
                      if (_resizerHovered) {
                        setState(() => _resizerHovered = false);
                      }
                    },
                    child: GestureDetector(
                      key: const ValueKey('desktop-sidebar-resizer'),
                      behavior: HitTestBehavior.translucent,
                      onHorizontalDragStart: (_) {
                        _shelfSnapshot.allowSnapshotting = false;
                        setState(() {
                          _resizing = true;
                          _customExpandedWidth = expandedWidth;
                        });
                      },
                      onHorizontalDragUpdate: (details) {
                        final next =
                            ((_customExpandedWidth ?? expandedWidth) +
                                    details.delta.dx)
                                .clamp(_minSidebarWidth, maxAllowedExpanded);
                        if (next != _customExpandedWidth) {
                          setState(() => _customExpandedWidth = next);
                        }
                      },
                      onHorizontalDragEnd: (_) {
                        setState(() => _resizing = false);
                        _persistSidebarWidth(_customExpandedWidth);
                      },
                      onHorizontalDragCancel: () {
                        setState(() => _resizing = false);
                        _persistSidebarWidth(_customExpandedWidth);
                      },
                      onDoubleTap: () {
                        _shelfSnapshot.allowSnapshotting = false;
                        setState(() => _customExpandedWidth = null);
                        _persistSidebarWidth(null);
                      },
                      child: Center(
                        child: AnimatedContainer(
                          duration: DesktopMotion.hoverDuration,
                          curve: DesktopMotion.smooth,
                          width: _resizing ? 3.5 : (_resizerHovered ? 2.5 : 0),
                          height: _resizing ? 64 : (_resizerHovered ? 44 : 28),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(99),
                            color: tokens.accent.withValues(
                              alpha: _resizing
                                  ? (dark ? 0.72 : 0.56)
                                  : (_resizerHovered
                                        ? (dark ? 0.44 : 0.34)
                                        : 0.0),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _sidebar(
    PaperPalette paper, {
    required bool rail,
    required bool forced,
    required double expandedWidth,
  }) {
    final tokens = paper.tokens;
    final active = library.query.isEmpty && library.notebook == null
        ? library.section
        : null;
    final collapse = DesktopPillButton(
      key: const ValueKey('desktop-toggle-sidebar'),
      size: 32,
      tooltip: rail
          ? (zh ? '展开侧栏' : 'Expand sidebar')
          : (zh ? '收起侧栏' : 'Collapse sidebar'),
      onPressed: _toggleSidebar,
      iconWidget: DesktopSidebarToggleGlyph(collapsed: rail, size: 15.5),
    );

    Widget section(String id, String label, PureSidebarIconKind iconKind) {
      final selected = active == id;
      final button = _NavigationItem(
        key: ValueKey('home-tab-${id == 'all' ? 'books' : id}'),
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
        labelOpacity: _labels,
        trailing: selected && library.items.isNotEmpty && !rail
            ? LibraryCountBadge(library.items.length, selected: true)
            : null,
        paintSelection: false,
        onTap: () => library.setSection(id),
      );
      if (id != 'all' && id != 'quick') return button;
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
    final activeSectionIndex = active == null
        ? null
        : sectionIds.indexOf(active);

    final directory = _directory();
    const inset = 14.0;
    final panelWidth = expandedWidth - inset * 2;
    final sections = _WorkspaceSectionGroup(
      activeIndex: activeSectionIndex != null && activeSectionIndex >= 0
          ? activeSectionIndex
          : null,
      children: [
        section('all', zh ? '书本' : 'Books', PureSidebarIconKind.books),
        section('recent', zh ? '最近' : 'Recent', PureSidebarIconKind.recent),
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
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(inset, 10, inset, 14),
      child: Column(
        children: [
          SizedBox(
            height: 62,
            // The window's double-click recognizer must only see empty
            // title-bar space. As a parent it delayed each tap by ~300 ms.
            child: Stack(
              fit: StackFit.expand,
              children: [
                const DesktopTitleBarDragRegion(),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: forced
                              ? Alignment.center
                              : Alignment.centerLeft,
                          child: FadeTransition(
                            opacity: forced
                                ? kAlwaysCompleteAnimation
                                : _labels,
                            child: MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: library.showAll,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    forced ? 'PN' : 'PureNote',
                                    maxLines: 1,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: forced ? 14 : 16,
                                      letterSpacing: -.45,
                                      color: paper.ink,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (!forced) collapse,
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minWidth: panelWidth,
                maxWidth: panelWidth,
                child: CustomScrollView(
                  primary: false,
                  slivers: [
                    SliverToBoxAdapter(
                      child: SizeTransition(
                        sizeFactor: _reveal,
                        alignment: Alignment.topLeft,
                        child: FadeTransition(
                          opacity: _labels,
                          child: _heading(zh ? '工作区' : 'Workspace'),
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: AnimatedBuilder(
                          animation: _reveal,
                          builder: (context, child) => SizedBox(
                            width: lerpDouble(
                              _railWidth - inset * 2,
                              panelWidth,
                              _reveal.value,
                            ),
                            child: child,
                          ),
                          child: sections,
                        ),
                      ),
                    ),
                    if (directory.isNotEmpty && !forced)
                      AnimatedBuilder(
                        animation: _reveal,
                        builder: (context, child) => SliverOffstage(
                          offstage: _reveal.value == 0,
                          sliver: SliverIgnorePointer(
                            ignoring: _reveal.value < .95,
                            sliver: child,
                          ),
                        ),
                        child: SliverFadeTransition(
                          opacity: _labels,
                          sliver: SliverMainAxisGroup(slivers: directory),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          Divider(height: 18, indent: 8, endIndent: 8, color: tokens.border),
          if (widget.onFocus != null)
            _NavigationItem(
              key: const ValueKey('desktop-focus'),
              label: zh ? '专注' : 'Focus',
              rail: rail,
              labelOpacity: _labels,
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
            key: const ValueKey('desktop-trash'),
            label: zh ? '回收站' : 'Trash',
            rail: rail,
            labelOpacity: _labels,
            icon: PureSidebarIcon(
              PureSidebarIconKind.trash,
              size: 18.0,
              color: tokens.accentText.withValues(alpha: 0.80),
              tintColor: tokens.accent,
            ),
            onTap: _openTrash,
          ),
          _NavigationItem(
            key: const ValueKey('top-settings-btn'),
            label: zh ? '设置' : 'Settings',
            rail: rail,
            labelOpacity: _labels,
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
    padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
    child: Text(
      label,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.25,
        color: PaperPalette.of(context).inkMuted,
      ),
    ),
  );

  List<Widget> _directory() {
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
      final path = book.name;
      final hasChildren = byParent.containsKey(path);
      final tint = desktopBookColor(book);
      final bookAccent = Color.lerp(tint, PaperPalette.of(context).ink, .18)!;
      return StatefulBuilder(
        key: ValueKey('directory-branch-$path'),
        builder: (context, updateBranch) {
          final open = _expanded.contains(path);
          final selected = library.notebook == path && library.query.isEmpty;
          void toggle() => updateBranch(() {
            if (!_expanded.remove(path)) _expanded.add(path);
          });

          final row = widget.wrapDrop(
            targetPath: path,
            dropKey: ValueKey('directory-drop-$path'),
            child: _NavigationItem(
              key: ValueKey('directory-book-$path'),
              label: book.title,
              tooltip: path.replaceAll('/', ' › '),
              icon: PureSidebarIcon(
                PureSidebarIconKind.bookFolder,
                size: 17,
                selected: selected,
                color: bookAccent,
                tintColor: tint,
              ),
              selected: selected,
              indent: depth.clamp(0, 4) * 13.0,
              onTap: () async {
                if ((_openingBook ?? library.notebook) != path ||
                    library.query.isNotEmpty) {
                  if (hasChildren && !_expanded.contains(path)) toggle();
                  await _openFromDirectory(path);
                } else if (hasChildren) {
                  toggle();
                }
              },
              trailing: !hasChildren
                  ? null
                  : _DirectoryExpandButton(
                      key: ValueKey('directory-expand-$path'),
                      open: open,
                      tooltip: open
                          ? (zh ? '收起子书本' : 'Collapse sub-books')
                          : (zh ? '展开子书本' : 'Expand sub-books'),
                      onPressed: toggle,
                    ),
            ),
          );
          if (!hasChildren) return row;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              row,
              DesktopCollapse(
                open: open,
                // Do not sort or instantiate descendants of closed branches.
                child: Builder(
                  builder: (_) => Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final child in orderedChildren(path))
                        buildBranch(child, depth + 1),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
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
    final searching = library.query.trim().isNotEmpty;
    final inBook = !searching && library.notebook != null;
    final compact =
        stageWidth < 610 || MediaQuery.textScalerOf(context).scale(13) > 17;
    final title = searching
        ? (zh ? '搜索结果' : 'Search results')
        : inBook
        ? (zh ? '书本' : 'Books')
        : switch (library.section) {
            'quick' => zh ? '速记' : 'Quick Notes',
            'recent' => zh ? '最近' : 'Recent',
            'starred' => zh ? '收藏' : 'Favorites',
            _ => zh ? '首页' : 'Home',
          };
    final isCollection = !searching && !inBook && library.section != 'all';
    Widget action(
      String key,
      String tooltip,
      IconData icon,
      VoidCallback onTap,
    ) {
      return IconButton(
        key: ValueKey(key),
        tooltip: tooltip,
        onPressed: onTap,
        icon: Icon(icon, size: 18),
        style: IconButton.styleFrom(
          fixedSize: const Size.square(36),
          minimumSize: const Size.square(36),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor: paper.inkMuted,
          hoverColor: paper.tokens.accent.withValues(alpha: .1),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: paper.tokens.border)),
      ),
      child: SizedBox(
        key: const ValueKey('desktop-toolbar'),
        height: 62,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const DesktopTitleBarDragRegion(),
            Padding(
              padding: EdgeInsets.only(left: compact ? 14 : 24, right: 12),
              child: Row(
                children: [
                  if (inBook) ...[
                    DesktopPillButton(
                      key: const ValueKey('desktop-up'),
                      size: 34,
                      icon: Icons.arrow_back_rounded,
                      iconSize: 17,
                      tooltip: zh ? '返回上一级' : 'Go up',
                      onPressed: library.up,
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            key: const ValueKey('desktop-section-title'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: paper.ink,
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -.35,
                            ),
                          ),
                        ),
                        if (isCollection &&
                            library.items.isNotEmpty &&
                            !compact) ...[
                          const SizedBox(width: 8),
                          LibraryCountBadge(library.items.length),
                        ],
                      ],
                    ),
                  ),
                  if (isCollection &&
                      library.section == 'quick' &&
                      widget.onNewQuickNote != null) ...[
                    DesktopCreateButton(
                      label: zh ? '新建速记' : 'New Quick Note',
                      compact: compact,
                      onPressed: widget.onNewQuickNote!,
                    ),
                    const SizedBox(width: 8),
                  ],
                  action(
                    'top-search-btn',
                    zh
                        ? '搜索笔记、书本和脑图 (Ctrl+K)'
                        : 'Search notes, books and maps (Ctrl+K)',
                    Icons.search_rounded,
                    widget.actions.search,
                  ),
                  action(
                    'top-import-btn',
                    zh ? '导入' : 'Import',
                    Icons.file_upload_outlined,
                    widget.onImport,
                  ),
                  action(
                    'nav-assistant',
                    zh ? 'AI 助手' : 'AI Assistant',
                    Icons.auto_awesome_outlined,
                    widget.actions.assistant,
                  ),
                  DesktopWindowControls(compact: stageWidth < 500),
                ],
              ),
            ),
          ],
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
              dimension: 32,
              child: Center(
                child: AnimatedRotation(
                  turns: open ? 0.25 : 0.0,
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : open
                      ? DesktopMotion.collapseDuration
                      : DesktopMotion.collapseReverseDuration,
                  curve: DesktopMotion.springSidebar,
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
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? [
                  Color.lerp(tokens.selectedFill, Colors.white, 0.06)!,
                  tokens.surfaceCardBottomSolid.withValues(alpha: 0.90),
                ]
              : [
                  Color.lerp(
                    tokens.surfaceCardTopSolid,
                    Colors.white,
                    tokens.isNeutral ? 0.0 : 0.45,
                  )!.withValues(alpha: 0.96),
                  tokens.selectedFill.withValues(alpha: 0.90),
                ],
        ),
        border: Border.all(
          color: dark
              ? Colors.white.withValues(alpha: 0.10)
              : tokens.accent.withValues(alpha: tokens.isNeutral ? .18 : .30),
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
                  final pos = _slideController.value.clamp(
                    -0.14,
                    maxIdx + 0.14,
                  );
                  return Transform.translate(
                    offset: Offset(
                      0,
                      pos * _WorkspaceSectionGroup.itemSlotHeight,
                    ),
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
        Column(mainAxisSize: MainAxisSize.min, children: widget.children),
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
    this.labelOpacity,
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
  final Animation<double>? labelOpacity;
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
    final radius = BorderRadius.circular(16);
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
                      child: Padding(
                        padding: EdgeInsets.only(
                          left: 11 + widget.indent,
                          right:
                              widget.trailing == null ||
                                  widget.labelOpacity != null
                              ? 10
                              : 4,
                        ),
                        child: Row(
                          children: [
                            widget.icon,
                            Expanded(
                              child: FadeTransition(
                                opacity:
                                    widget.labelOpacity ??
                                    kAlwaysCompleteAnimation,
                                child: Padding(
                                  padding: const EdgeInsets.only(left: 10),
                                  child: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Expanded(
                                        flex: 3,
                                        child: Text(
                                          widget.label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: fg,
                                            fontSize: 13,
                                            fontWeight: selected
                                                ? FontWeight.w600
                                                : FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                      if (widget.trailing != null)
                                        Flexible(
                                          flex: widget.labelOpacity == null
                                              ? 0
                                              : 2,
                                          child: FittedBox(
                                            fit: BoxFit.scaleDown,
                                            child: widget.trailing!,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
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
      child: Tooltip(
        message: widget.rail ? widget.label : (widget.tooltip ?? ''),
        waitDuration: const Duration(milliseconds: 720),
        child: button,
      ),
    );
  }
}
