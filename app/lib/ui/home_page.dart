import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../markdown/html_codec.dart';
import '../markdown/markdown_codec.dart';
import '../mindmap/mindmap_models.dart';
import '../model/document.dart';
import '../model/library_item.dart';
import '../pdf/pdf_reader_page.dart';
import '../state/app_host.dart';
import '../state/library_controller.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import '../vault/library_tree.dart';
import '../vault/note_images.dart';
import '../vault/reading_position_store.dart';
import '../vault/vault_repository.dart';
import 'book_navigation.dart';
import 'components.dart';
import 'desktop_book_cover.dart';
import 'desktop_library.dart';
import 'desktop_motion.dart';
import 'desktop_workspace.dart';
import 'file_page.dart';
import 'journal_book_view.dart';
import 'library_browser.dart';
import 'library_transfer.dart';
import 'mindmap_ai_sheet.dart';
import 'mindmap_page.dart';
import 'note_editor_page.dart';
import 'plus_visibility.dart';
import 'pure_focus_sheet.dart';
import 'scan_page.dart';
import 'settings_page.dart';
import 'storage_status.dart';
import 'visual_identity_picker.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.library,
    required this.host,
    this.embeddedInStudioShell = false,
    this.shellIsMobile,
    this.desktopActions,
  });

  final LibraryController library;
  final AppHost host;
  final bool embeddedInStudioShell;
  final bool? shellIsMobile;
  final DesktopActions? desktopActions;

  @override
  State<HomePage> createState() => HomePageState();
}

class HomePageState extends State<HomePage> with WidgetsBindingObserver {
  var _transferBusy = false;
  bool get _desktop => widget.desktopActions != null;
  var _bookGridMode = false;
  var _recentFilter = 'all';
  late final PlusVisibility _fabVisibility = PlusVisibility(
    hold: const Duration(milliseconds: 2800),
    hideWhenNotScrollable: true,
  );
  late final VoidCallback _stopCalendarClock;

  ReadingPositionStore get _positionStore =>
      ReadingPositionStore.of(library.repo);

  String? _persistedListKey(String viewKey) {
    if (library.query.trim().isNotEmpty) return null;
    if (viewKey.startsWith('journal:')) {
      final lastColon = viewKey.lastIndexOf(':');
      return lastColon > 'journal:'.length
          ? viewKey.substring(0, lastColon)
          : viewKey;
    }
    if (viewKey.startsWith('shelf:')) {
      return 'shelf:${library.section}:${library.notebook ?? ''}';
    }
    return 'list:${library.section}:${library.notebook ?? ''}';
  }

  double? _initialListOffsetForView(String viewKey) {
    final key = _persistedListKey(viewKey);
    if (key == null) return null;
    return _positionStore.peekListOffset(key);
  }

  void _onListOffsetChanged(String viewKey, double offset) {
    final key = _persistedListKey(viewKey);
    if (key == null) return;
    unawaited(_positionStore.saveListOffset(key, offset).catchError((Object _) {}));
  }

  @override
  void initState() {
    super.initState();
    _bookGridMode = widget.host.settings.booksViewMode == 'grid';
    WidgetsBinding.instance.addObserver(this);
    _stopCalendarClock = library.calendar.watchClock();
    unawaited(_positionStore.warmUp().catchError((Object _) {}));
    if (!_desktop) {
      _fabVisibility.startIdleTimer();
    }
  }

  @override
  void didUpdateWidget(covariant HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.host.settings != widget.host.settings) {
      _bookGridMode = widget.host.settings.booksViewMode == 'grid';
    }
    if (oldWidget.desktopActions != widget.desktopActions && !_desktop) {
      _fabVisibility.startIdleTimer();
    }
  }

  Future<void> _setBookGridMode(bool grid) async {
    final nextMode = grid ? 'grid' : 'list';
    if (_bookGridMode != grid) {
      if (mounted) {
        setState(() => _bookGridMode = grid);
      } else {
        _bookGridMode = grid;
      }
    }
    if (widget.host.settings.booksViewMode != nextMode) {
      widget.host.settings.booksViewMode = nextMode;
      await widget.host.settings.save();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      library.calendar.updateToday();
      library.calendar.refresh(silent: true);
      library.refreshExternal();
    }
  }

  @override
  void dispose() {
    _fabVisibility.dispose();
    _stopCalendarClock();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  LibraryController get library => widget.library;

  bool _refreshing = false;
  double _blankPull = 0;

  Future<void> _handlePullToRefresh() async {
    if (_refreshing) return;
    _refreshing = true;
    HapticFeedback.lightImpact();
    final sync = widget.host.pureCloudSync;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    var message = zh ? '已刷新' : 'Refreshed';
    try {
      await sync.ensureDirectCredentialsLoaded();
      if (sync.isConfigured) {
        final report = await sync.syncNow(silent: false);
        if (report == null || report.hasDeferredChanges) {
          message = zh ? '仍有更改待同步' : 'Sync pending';
        } else {
          message = zh
              ? '同步完成 · 拉取 ${report.downloaded} · 上传 ${report.uploaded}'
              : 'Synced · ↓${report.downloaded} ↑${report.uploaded}';
        }
      }
    } catch (_) {
      message = zh ? '同步失败，请查看设置' : 'Sync failed. Check Settings.';
    } finally {
      try {
        await Future.wait([
          library.refreshExternal(),
          library.calendar.refresh(silent: true),
        ]);
      } finally {
        _refreshing = false;
      }
    }
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          duration: const Duration(milliseconds: 1800),
          content: Text(message),
        ),
      );
    }
  }

  Widget _wrapPullRefresh({required Widget child}) {
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(
        dragDevices: const {
          PointerDeviceKind.touch,
          PointerDeviceKind.mouse,
          PointerDeviceKind.trackpad,
          PointerDeviceKind.stylus,
          PointerDeviceKind.unknown,
        },
      ),
      child: RefreshIndicator(
        onRefresh: _handlePullToRefresh,
        child: child,
      ),
    );
  }

  Future<void> importFiles() => _transfer(
    () => LibraryTransfer(library).importFiles(context),
  );

  Future<void> openSearch() => _search();

  Future<void> promptNewNotebook() => _newNotebook();

  Future<void> promptNewNote() =>
      library.notebook == null ? _newQuickNoteDirect() : _newNote();

  Future<void> moveLibraryItem(LibraryItem item, String parent) =>
      _moveItem(item, parent);

  Future<void> openBookMenu(NotebookInfo book) => _notebookMenu(book);

  void notifySectionInteraction() => _fabVisibility.onUserInteraction();

  Future<void> handleSectionDrop(
    LibraryItem item, {
    required bool promptBookForRootNote,
  }) async {
    if (promptBookForRootNote &&
        !item.isBook &&
        libraryParent(item.path).isEmpty) {
      await _promptMoveEntryToBook(item.entry!);
      return;
    }
    await _moveItem(item, '');
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: library,
      builder: (context, _) {
        final content = LayoutBuilder(
          builder: (context, constraints) => _scaffold(
            context,
            maxWidth: constraints.maxWidth,
          ),
        );
        final actions = widget.desktopActions;
        if (actions == null) return content;
        return DesktopWorkspace(
          library: library,
          actions: actions,
          onImport: importFiles,
          onNewQuickNote: _newQuickNoteDirect,
          onSettings: _openSettings,
          host: widget.host,
          onFocus: () => unawaited(
            showPureFocusSheet(context, host: widget.host),
          ),
          wrapDrop: _wrapBookDropTarget,
          child: content,
        );
      },
    );
  }

  Widget _scaffold(
    BuildContext context, {
    required double maxWidth,
  }) {
    final showStandaloneAppBar = !widget.embeddedInStudioShell;

    final canPopCurrent = library.notebook == null;

    return PopScope(
      canPop: canPopCurrent,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        library.up();
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyR, control: true):
              library.refreshExternal,
          const SingleActivator(LogicalKeyboardKey.keyN, control: true):
              promptNewNote,
          const SingleActivator(LogicalKeyboardKey.keyF, control: true):
              widget.desktopActions?.search ?? _search,
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            backgroundColor: Colors.transparent,
            appBar: showStandaloneAppBar ? _topBar(maxWidth: maxWidth) : null,
            body: SafeArea(
              top: !showStandaloneAppBar,
              bottom: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ?_storageNotice(),
                  if (_transferBusy)
                    const LinearProgressIndicator(minHeight: 2),
                  Expanded(
                    child: _content(canvasWidth: maxWidth),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  PreferredSizeWidget _topBar({required double maxWidth}) {
    final compact = maxWidth < 420;
    final horizontalPad = maxWidth >= 640 ? 24.0 : 14.0;
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final hasQuery = library.query.trim().isNotEmpty;

    return PreferredSize(
      preferredSize: const Size.fromHeight(50),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: recordingSystemOverlayStyle(theme.brightness),
        child: SafeArea(
          bottom: false,
          child: ColoredBox(
            color: Colors.transparent,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1120),
                child: SizedBox(
                  height: 50,
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: horizontalPad),
                    child: Row(
                      children: [
                        if (library.notebook != null) ...[
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(
                              minWidth: 32,
                              minHeight: 32,
                            ),
                            padding: _desktop
                                ? const EdgeInsets.symmetric(vertical: 4)
                                : EdgeInsets.zero,
                            tooltip: uiLabel(context, AppText.back),
                            onPressed: library.up,
                            icon: Icon(
                              Icons.arrow_back_rounded,
                              size: 19,
                              color: paper.ink,
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        Expanded(
                          child: Text(
                            library.notebook == null
                                ? (chinese ? '记录' : 'Records')
                                : libraryName(library.notebook!),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: paper.ink,
                              letterSpacing: -0.3,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        CloudGlassCapsuleButton(
                          key: const ValueKey('top-import-btn'),
                          height: 30,
                          icon: Icons.add_rounded,
                          tooltip: chinese ? '导入文件' : 'Import Files',
                          localizeLabel: false,
                          onTap: importFiles,
                        ),
                        const SizedBox(width: 6),
                        CloudGlassCapsuleButton(
                          key: const ValueKey('top-search-btn'),
                          height: 30,
                          icon: Icons.search_rounded,
                          selected: hasQuery,
                          tooltip: chinese ? '搜索' : 'Search',
                          localizeLabel: false,
                          onTap: _search,
                        ),
                        SizedBox(width: compact ? 4 : 6),
                        CloudGlassCapsuleButton(
                          key: const ValueKey('top-settings-btn'),
                          height: 30,
                          icon: Icons.settings_outlined,
                          label: compact ? null : (chinese ? '设置' : 'Settings'),
                          tooltip: chinese ? '设置' : 'Settings',
                          localizeLabel: false,
                          onTap: _openSettings,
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

  Widget _wrapBookDropTarget({
    required String targetPath,
    required Widget child,
    Key? dropKey,
    bool promptBookForRootNote = false,
  }) {
    final paper = PaperPalette.of(context);
    return DragTarget<LibraryItem>(
      key: dropKey,
      onWillAcceptWithDetails: (details) {
        final item = details.data;
        if (libraryParent(item.path) == targetPath) {
          return promptBookForRootNote &&
              targetPath.isEmpty &&
              !item.isBook &&
              library.allBooks.isNotEmpty;
        }
        if (item.isBook &&
            targetPath.isNotEmpty &&
            (targetPath == item.path ||
                targetPath.startsWith('${item.path}/'))) {
          return false;
        }
        return true;
      },
      onAcceptWithDetails: (details) async {
        final item = details.data;
        if (promptBookForRootNote &&
            targetPath.isEmpty &&
            !item.isBook &&
            libraryParent(item.path).isEmpty) {
          await _promptMoveEntryToBook(item.entry!);
          return;
        }
        await _moveItem(item, targetPath);
      },
      builder: (context, candidate, _) {
        if (candidate.isEmpty) return child;
        return DecoratedBox(
          key: ValueKey('book-drop-hover-$targetPath'),
          decoration: BoxDecoration(
            color: paper.accentSoft,
            borderRadius: BorderRadius.circular(_desktop ? 999 : 10),
          ),
          child: child,
        );
      },
    );
  }

  String get _effectiveTopSection {
    if (library.notebook != null) return 'all';
    final s = library.section;
    if (s == 'quick' || s == 'recent' || s == 'starred') return s;
    return 'all';
  }

  Widget _buildSectionSegmentedBar(
    BuildContext context, {
    required bool chinese,
    double? maxWidth,
  }) {
    return Align(
      alignment: Alignment.center,
      child: PureSectionFloatingIsland(
        activeSection: _effectiveTopSection,
        chinese: chinese,
        maxWidth: maxWidth,
        onSectionChanged: (value) {
          _fabVisibility.onUserInteraction();
          library.setSection(value);
        },
        booksWrapper: (ctx, child) => _wrapBookDropTarget(
          targetPath: '',
          dropKey: const ValueKey('sidebar-root-books-drop'),
          promptBookForRootNote: true,
          child: child,
        ),
        quickWrapper: (ctx, child) => _wrapBookDropTarget(
          targetPath: '',
          dropKey: const ValueKey('section-quick-drop'),
          child: child,
        ),
      ),
    );
  }

  /// Section heading, count and actions for views without a toolbar title.
  Widget _buildFramelessSectionHeader(
    BuildContext context, {
    required double panelWidth,
    required int itemCount,
    required bool chinese,
    required bool isMobile,
  }) {
    final isSearching = library.query.trim().isNotEmpty;
    final bookPath = library.notebook;
    if (_desktop && !isSearching && bookPath == null && library.section == 'recent') {
      final paper = PaperPalette.of(context);
      return Padding(
        key: const ValueKey('home-frameless-toolbar'),
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(
          children: [
            Flexible(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DesktopRecentFilterBar(
                  value: _recentFilter,
                  chinese: chinese,
                  onChanged: (next) {
                    if (_recentFilter != next) {
                      setState(() => _recentFilter = next);
                    }
                  },
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              chinese ? '共 $itemCount 项' : '$itemCount items',
              style: EditorialStyle.tabular(
                TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: paper.inkMuted,
                ),
              ),
            ),
          ],
        ),
      );
    }
    if (_desktop && bookPath != null && !isSearching) {
      final book = library.allBooks
          .where((b) => b.name == bookPath)
          .firstOrNull;
      return JournalBookHeader(
        bookPath: bookPath,
        noteCount: library.entries.length,
        subBookCount: library.notebooks.length,
        mindMapCount: library.currentMindMaps.length,
        starred: book?.starred ?? false,
        chinese: chinese,
        isMobile: false,
        compactDesktop: true,
        desktopLeading: _buildPanelHeaderLeading(context, chinese: chinese),
        desktopTrailing: _buildPanelHeaderTrailing(
          context,
          panelWidth: panelWidth,
          chinese: chinese,
        ),
      );
    }
    final title = isSearching
        ? (chinese ? '搜索 "${library.query}"' : 'Search "${library.query}"')
        : switch (library.section) {
            'quick' => chinese ? '速记' : 'Quick Notes',
            'recent' => chinese ? '最近' : 'Recent',
            'starred' => chinese ? '收藏' : 'Favorites',
            _ => chinese ? '书本' : 'Books',
          };

    final ultraCompactHeader = panelWidth < 340;
    final titleBlock = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: EditorialStyle.mastheadTitle(
              context,
              size: _desktop
                  ? 15.5
                  : (ultraCompactHeader ? 17.5 : (isMobile ? 18.0 : 23.0)),
            ),
          ),
        ),
        if (itemCount > 0) ...[
          SizedBox(width: ultraCompactHeader ? 6 : 9),
          LibraryCountBadge(
            itemCount,
            key: const ValueKey('home-section-count-badge'),
          ),
        ],
      ],
    );

    final leading = !isSearching && library.section == 'all'
        ? _wrapBookDropTarget(targetPath: '', child: titleBlock)
        : titleBlock;

    return Padding(
      key: const ValueKey('home-frameless-toolbar'),
      padding: _desktop
          ? const EdgeInsets.only(bottom: 12)
          : EdgeInsets.fromLTRB(2, isMobile ? 4 : 8, 2, isMobile ? 12 : 18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(child: leading),
          const SizedBox(width: 10),
          _buildPanelHeaderTrailing(
            context,
            panelWidth: panelWidth,
            chinese: chinese,
          ),
        ],
      ),
    );
  }

  Widget _buildPanelHeaderLeading(BuildContext context, {required bool chinese}) {
    if (library.query.trim().isNotEmpty) {
      return CloudGlassBreadcrumbs(
        items: [
          CloudGlassBreadcrumbItem(
            label: chinese ? '全部' : 'All',
            onTap: library.showAll,
          ),
          CloudGlassBreadcrumbItem(
            label: chinese
                ? '搜索 "${library.query}"'
                : 'Search "${library.query}"',
          ),
        ],
      );
    }

    if (library.notebook != null) {
      final segments = library.notebook!
          .split('/')
          .where((s) => s.isNotEmpty)
          .toList();
      final crumbs = <CloudGlassBreadcrumbItem>[
        CloudGlassBreadcrumbItem(
          label: chinese ? '书本' : 'Books',
          onTap: () => library.openBook(''),
          wrapper: (ctx, child) => _wrapBookDropTarget(
            targetPath: '',
            dropKey: const ValueKey('crumb-root-books-drop'),
            child: child,
          ),
        ),
      ];
      var accum = '';
      for (var i = 0; i < segments.length; i++) {
        accum = accum.isEmpty ? segments[i] : '$accum/${segments[i]}';
        final pathCopy = accum;
        final isLast = i == segments.length - 1;
        crumbs.add(
          CloudGlassBreadcrumbItem(
            label: segments[i],
            onTap: isLast ? null : () => library.openBook(pathCopy),
            wrapper: isLast
                ? null
                : (ctx, child) =>
                      _wrapBookDropTarget(targetPath: pathCopy, child: child),
          ),
        );
      }
      return CloudGlassBreadcrumbs(
        key: _desktop ? ValueKey(library.notebook) : null,
        items: crumbs,
        emphasizeCurrent: _desktop,
      );
    }

    final sectionLabel = switch (library.section) {
      'quick' => chinese ? '速记' : 'Quick Notes',
      'recent' => chinese ? '最近' : 'Recent',
      'starred' => chinese ? '收藏' : 'Favorites',
      _ => chinese ? '书本' : 'Books',
    };

    return CloudGlassBreadcrumbs(
      items: [
        CloudGlassBreadcrumbItem(
          label: chinese ? '全部' : 'All',
          onTap: () => library.setSection('all'),
          wrapper: (ctx, child) => _wrapBookDropTarget(
            targetPath: '',
            child: child,
          ),
        ),
        CloudGlassBreadcrumbItem(label: sectionLabel),
      ],
    );
  }

  Widget _buildPanelHeaderTrailing(
    BuildContext context, {
    required double panelWidth,
    required bool chinese,
  }) {
    if (library.query.trim().isNotEmpty) {
      return CloudGlassCapsuleButton(
        height: 28,
        icon: Icons.close_rounded,
        label: panelWidth < 380 ? null : (chinese ? '清除' : 'Clear'),
        tooltip: chinese ? '清除搜索' : 'Clear search',
        localizeLabel: false,
        onTap: library.showAll,
      );
    }

    final compactDesktop = panelWidth < 520;
    if (_desktop && library.notebook != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          DesktopCreateButton(
            label: chinese ? '新建笔记' : 'New Note',
            compact: compactDesktop,
            onPressed: _newNote,
          ),
          const SizedBox(width: 8),
          DesktopPillButton(
            key: const ValueKey('book-new-mindmap'),
            size: 35,
            icon: Icons.account_tree_outlined,
            iconSize: 17.5,
            tooltip: chinese ? '新建脑图' : 'New Mind Map',
            onPressed: _newMindMap,
          ),
          const SizedBox(width: 6),
          DesktopPillButton(
            key: const ValueKey('current-book-actions'),
            size: 35,
            icon: Icons.more_horiz_rounded,
            iconSize: 18.5,
            tooltip: chinese ? '书本更多操作' : 'Book Actions',
            onPressed: _currentBookHeaderMenu,
          ),
        ],
      );
    }
    if (library.notebook != null) {
      final ultraTight = panelWidth < 400;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CloudGlassCapsuleButton(
            height: 30,
            primary: true,
            icon: Icons.add_rounded,
            label: ultraTight ? null : (chinese ? '笔记' : 'Note'),
            tooltip: chinese ? '新建笔记' : 'New Note',
            localizeLabel: false,
            onTap: _newNote,
          ),
          const SizedBox(width: 6),
          CloudGlassCapsuleButton(
            key: const ValueKey('book-new-mindmap'),
            height: 30,
            icon: Icons.account_tree_outlined,
            label: ultraTight ? null : (chinese ? '脑图' : 'Mind Map'),
            tooltip: chinese ? '新建脑图' : 'New Mind Map',
            localizeLabel: false,
            onTap: _newMindMap,
          ),
          const SizedBox(width: 4),
          CloudGlassCapsuleButton(
            key: const ValueKey('current-book-actions'),
            height: 30,
            icon: Icons.more_horiz_rounded,
            tooltip: chinese ? '书本更多操作' : 'Book Actions',
            localizeLabel: false,
            onTap: _currentBookHeaderMenu,
          ),
        ],
      );
    }

    final actionHeight = panelWidth >= 520 ? 35.0 : 32.0;

    if (library.section == 'quick') {
      if (_desktop) {
        return DesktopCreateButton(
          label: chinese ? '新建速记' : 'New Quick Note',
          compact: compactDesktop,
          onPressed: _newQuickNoteDirect,
        );
      }
      final ultraTight = panelWidth < 360;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CloudGlassCapsuleButton(
            height: actionHeight,
            primary: true,
            icon: Icons.add_rounded,
            label: ultraTight ? null : (chinese ? '新建速记' : 'Quick Note'),
            tooltip: chinese ? '新建速记' : 'New Quick Note',
            localizeLabel: false,
            onTap: _newQuickNoteDirect,
          ),
        ],
      );
    }

    if (library.section == 'recent') {
      return const SizedBox.shrink();
    }

    if (library.section == 'starred') {
      return const SizedBox.shrink();
    }

    if (_desktop) {
      return DesktopShelfActions(
        grid: _bookGridMode,
        compact: compactDesktop,
        onChange: _setBookGridMode,
        onRefresh: _handlePullToRefresh,
        onCreate: _newNotebook,
      );
    }

    final wideBooks = panelWidth >= 520;
    final ultraTight = panelWidth < 360;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        CloudGlassCapsuleButton(
          height: actionHeight,
          primary: true,
          icon: Icons.add_rounded,
          label: ultraTight ? null : (chinese ? '新建书本' : 'New Book'),
          tooltip: chinese ? '新建书本' : 'New Book',
          localizeLabel: false,
          onTap: _newNotebook,
        ),
        if (wideBooks) ...[
          const SizedBox(width: 10),
          DecoratedBox(
            key: const ValueKey('desktop-library-actions'),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.52),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.42)),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (!(widget.shellIsMobile ?? false)) ...[
                IconButton(
                  key: const ValueKey('desktop-refresh-books'),
                  tooltip: chinese ? '刷新并同步' : 'Refresh and sync',
                  onPressed: _handlePullToRefresh,
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                ),
                Container(height: 16, width: 1, color: Theme.of(context).dividerColor),
              ],
              IconButton(
                key: const ValueKey('toggle-book-grid'),
                tooltip: _bookGridMode
                    ? (chinese ? '列表视图' : 'List View')
                    : (chinese ? '书架视图' : 'Shelf Grid'),
                icon: Icon(_bookGridMode ? Icons.view_agenda_outlined : Icons.grid_view_rounded, size: 19),
                onPressed: () => unawaited(_setBookGridMode(!_bookGridMode)),
              ),
            ]),
          ),
        ] else ...[
          const SizedBox(width: 6),
          CloudGlassCapsuleButton(
            key: const ValueKey('toggle-book-grid'),
            height: actionHeight,
            borderRadius: 11,
            padding: EdgeInsets.zero,
            icon: _bookGridMode
                ? Icons.view_agenda_outlined
                : Icons.grid_view_rounded,
            tooltip: _bookGridMode
                ? (chinese ? '列表视图' : 'List View')
                : (chinese ? '书架视图' : 'Shelf Grid'),
            localizeLabel: false,
            onTap: () => unawaited(_setBookGridMode(!_bookGridMode)),
          ),
        ],
      ],
    );
  }

  Future<void> _currentBookHeaderMenu() async {
    final bookName = library.notebook;
    if (bookName == null) return;
    final currentBook = library.allBooks
        .where((b) => b.name == bookName)
        .firstOrNull;
    final chinese = Localizations.localeOf(context).languageCode == 'zh';

    final action = await showRecordingActions<String>(
      context,
      title: libraryName(bookName),
      localizeTitle: false,
      actions: [
        RecordingAction(
          'subbook',
          Icons.create_new_folder_outlined,
          chinese ? '新建子书本' : 'New Sub-Book',
          localizeTitle: false,
        ),
        RecordingAction('mindmap_ai', Icons.account_tree_outlined,
          chinese ? '导入脑图' : 'Import Mind Map', localizeTitle: false),
        if (currentBook != null)
          RecordingAction(
            'manage',
            Icons.tune_rounded,
            chinese ? '编辑书本 / 收藏 / 移至回收站…' : 'Edit Book / Star / Trash...',
            localizeTitle: false,
          ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'subbook':
        await _newNotebook();
      case 'mindmap_ai':
        await _openCreateMindMapFromSource();
      case 'manage':
        if (currentBook != null) await _notebookMenu(currentBook);
    }
  }

  Widget _buildMobileSubpageBar(
    BuildContext context, {
    required bool chinese,
  }) {
    final paper = PaperPalette.of(context);
    final isSearching = library.query.trim().isNotEmpty;
    final title = isSearching
        ? (chinese ? '搜索 "${library.query}"' : 'Search "${library.query}"')
        : libraryName(library.notebook!);

    final backButton = CloudGlassIconButton(
      key: const ValueKey('home-mobile-back-btn'),
      icon: Icons.arrow_back_ios_new_rounded,
      iconSize: 18,
      tooltip: uiLabel(context, AppText.back),
      onTap: isSearching
          ? library.showAll
          : () => library.openBook(libraryParent(library.notebook!)),
    );

    final leading = library.notebook != null && !isSearching
        ? _wrapBookDropTarget(
            targetPath: '',
            dropKey: const ValueKey('crumb-root-books-drop'),
            child: backButton,
          )
        : backButton;

    return SizedBox(
      height: 44,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          leading,
          const SizedBox(width: 4),
          Expanded(
            child: isSearching
                ? Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w700,
                      color: paper.ink,
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          if (isSearching)
            CloudGlassIconButton(
              icon: Icons.close_rounded,
              tooltip: chinese ? '清除搜索' : 'Clear search',
              onTap: library.showAll,
            )
          else ...[
            CloudGlassIconButton(
              key: const ValueKey('top-import-btn'),
              icon: Icons.add_rounded,
              size: 34,
              tooltip: chinese ? '导入文件' : 'Import Files',
              onTap: importFiles,
            ),
            CloudGlassIconButton(
              icon: Icons.note_add_outlined,
              size: 34,
              tooltip: chinese ? '新建笔记' : 'New Note',
              onTap: _newNote,
            ),
            CloudGlassIconButton(
              key: const ValueKey('book-new-mindmap'),
              icon: Icons.account_tree_outlined,
              size: 34,
              tooltip: chinese ? '新建脑图' : 'New Mind Map',
              onTap: _newMindMap,
            ),
            CloudGlassIconButton(
              key: const ValueKey('current-book-actions'),
              icon: Icons.more_horiz_rounded,
              size: 34,
              tooltip: chinese ? '书本更多操作' : 'Book Actions',
              onTap: _currentBookHeaderMenu,
            ),
            CloudGlassIconButton(
              key: const ValueKey('home-subpage-settings-btn'),
              icon: Icons.settings_outlined,
              size: 34,
              tooltip: chinese ? '设置' : 'Settings',
              onTap: _openSettings,
            ),
          ],
        ],
      ),
    );
  }

  Widget _content({required double canvasWidth}) {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final isMobile = widget.shellIsMobile ?? (canvasWidth < 768);
    final inSubpage =
        library.notebook != null || library.query.trim().isNotEmpty;
    final horizontalPad = _desktop
        ? (canvasWidth >= 820 ? 28.0 : 18.0)
        : (canvasWidth >= 640 ? 28.0 : 16.0);
    final showCircleFab =
        isMobile &&
        library.query.trim().isEmpty &&
        !(library.notebook == null && library.section == 'recent');

    Widget listSurface({required bool expandBody, required Widget child}) {
      const key = ValueKey('records-main-panel');
      if (_desktop) return DesktopSurface(key: key, child: child);
      return CloudGlassPanel(
        key: key,
        librarySurface: true,
        expandBody: expandBody,
        child: child,
      );
    }

    Widget buildLocalBody() {
      if (library.loading &&
          library.notebooks.isEmpty &&
          library.entries.isEmpty) {
        return const SizedBox.shrink();
      }
      if (library.error != null) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(library.error!, textAlign: TextAlign.center),
                const SizedBox(height: 12),
                CloudGlassCapsuleButton(
                  height: 32,
                  label: 'Open Settings',
                  onTap: _openSettings,
                ),
              ],
            ),
          ),
        );
      }

      final rawItems = library.items;
      final browserItems =
          _desktop && !inSubpage && library.section == 'recent' && _recentFilter != 'all'
          ? rawItems.where((item) {
              return switch (_recentFilter) {
                'notes' =>
                  item.entry != null &&
                      (item.entry!.kind == EntryKind.markdown ||
                          item.entry!.kind == EntryKind.text),
                'maps' => item.mindMap != null,
                'docs' =>
                  item.entry != null &&
                      (item.entry!.kind == EntryKind.pdf ||
                          item.entry!.kind == EntryKind.docx ||
                          item.entry!.kind == EntryKind.image),
                _ => true,
              };
            }).toList()
          : rawItems;
      final isJournalBookView =
          library.notebook != null && library.query.trim().isEmpty;

      if (isJournalBookView && !_desktop) {
        final bookPath = library.notebook!;
        final currentBook = library.allBooks
            .where((b) => b.name == bookPath)
            .firstOrNull;
        final subBookCount = browserItems.where((i) => i.isBook).length;
        final noteCount = library.entries.length;
        final mindMapCount = library.currentMindMaps.length;
        Widget journalCard(LibraryItem item) {
          if (item.mindMap case final doc?) {
            return JournalMindMapCard(
              doc: doc,
              chinese: chinese,
              onTap: () => _openMindMap(doc),
              onToggleStar: () => library.toggleMindMapStar(doc),
              onMenu: () => _mindMapMenu(doc),
            );
          }
          return item.isBook
              ? _journalSubBookCard(item.book!, chinese: chinese)
              : _journalEntryCard(item.entry!, chinese: chinese);
        }

        return LayoutBuilder(
          builder: (context, panelBox) {
            const journalLimit = 780.0;
            final journalWidth = isMobile
                ? panelBox.maxWidth
                : math.min(panelBox.maxWidth, journalLimit);
            return SizedBox.expand(
              key: const ValueKey('records-main-panel'),
              child: _wrapPullRefresh(
                child: LibraryBrowser(
                  items: browserItems,
                  parent: bookPath,
                  viewKey: 'journal:$bookPath:${library.sortMode}',
                  heading: '',
                  maxCanvasWidth: isMobile ? null : journalLimit,
                  masthead: JournalBookHeader(
                    bookPath: bookPath,
                    noteCount: noteCount,
                    subBookCount: subBookCount,
                    mindMapCount: mindMapCount,
                    starred: currentBook?.starred ?? false,
                    chinese: chinese,
                    isMobile: isMobile,
                    desktopLeading: isMobile
                        ? null
                        : _buildPanelHeaderLeading(context, chinese: chinese),
                    desktopTrailing: isMobile
                        ? null
                        : _buildPanelHeaderTrailing(
                            context,
                            panelWidth: journalWidth,
                            chinese: chinese,
                          ),
                    onNavigateParent: () =>
                        library.openBook(libraryParent(bookPath)),
                  ),
                  shrinkWrap: false,
                  splitBooksAndNotes: false,
                  columns: 1,
                  padding: EdgeInsets.fromLTRB(0, isMobile ? 2 : 6, 0, 112),
                  manual: library.sortMode == 'manual',
                  empty: _empty(chinese: chinese),
                  cardBuilder: journalCard,
                  feedbackCardBuilder: journalCard,
                  indexedItemBuilder: (index, item, isLast) {
                    if (item.entry == null) return journalCard(item);
                    final entry = item.entry!;
                    String? monthHeading;
                    var isFirstEntry = true;
                    for (var prev = index - 1; prev >= 0; prev--) {
                      final prevItem = browserItems[prev];
                      if (prevItem.entry != null) {
                        isFirstEntry = false;
                        if (journalMonthKey(prevItem.entry!.modified) !=
                            journalMonthKey(entry.modified)) {
                          monthHeading = formatJournalMonthHeading(
                            entry.modified,
                            chinese: chinese,
                          );
                        }
                        break;
                      }
                    }
                    if (isFirstEntry) {
                      monthHeading = formatJournalMonthHeading(
                        entry.modified,
                        chinese: chinese,
                      );
                    }
                    return _journalEntryCard(
                      entry,
                      chinese: chinese,
                      monthHeading: monthHeading,
                      isFirstInSection: isFirstEntry,
                    );
                  },
                  onItemLongPressMenu: _itemMenu,
                  onInsert: library.insertItem,
                  onMove: _moveItem,
                  onNavigate: library.openBook,
                  initialScrollOffsetForView: _initialListOffsetForView,
                  onScrollOffsetChanged: _onListOffsetChanged,
                ),
              ),
            );
          },
        );
      }

      Widget listCard(LibraryItem item, bool isLast) {
        if (_desktop && isJournalBookView && !item.isBook) {
          final entry = item.entry;
          final map = item.mindMap;
          return DesktopJournalRow(
            key: ValueKey(
              map == null
                  ? 'journal-entry-card-${item.path}'
                  : 'mindmap-card-${map.id}',
            ),
            item: item,
            fs: library.repo.fs,
            chinese: chinese,
            isLast: isLast,
            onTap: () => map == null ? _open(entry!) : _openMindMap(map),
            onMenu: () => _itemMenu(item),
            onToggleStar: map != null
                ? () => library.toggleMindMapStar(map)
                : entry?.kind == EntryKind.markdown
                ? () => library.toggleStar(entry!)
                : null,
          );
        }
        if (item.mindMap case final doc?) {
          return _mindMapCard(context, doc, chinese: chinese,
              isLast: isLast, showInlineMenu: !isMobile);
        }
        return item.isBook
            ? _bookCard(item.book!, isLast: isLast, showInlineMenu: !isMobile, elevatedCard: false)
            : _entryCard(item.entry!, isLast: isLast, showInlineMenu: !isMobile,
                isMobileHome: isMobile && !inSubpage, elevatedPdfBookCard: false);
      }

      final totalRows = browserItems.length;
      final useShrinkWrap = totalRows <= 10;
      final useBookGrid =
          !isMobile &&
          _bookGridMode &&
          !inSubpage &&
          library.section == 'all' &&
          browserItems.isNotEmpty &&
          browserItems.every(
            (i) => i.isBook || i.entry?.kind == EntryKind.pdf,
          );

      return LayoutBuilder(
        builder: (context, panelBox) {
          final panelW = panelBox.maxWidth;
          final showFramelessHeader = _desktop
              ? inSubpage ||
                    library.section == 'all' ||
                    library.section == 'recent'
              : !isMobile || (!inSubpage && library.section != 'all');
          final maxDesktopCols = (panelW / 248).floor().clamp(2, 4);
          final bookCols = _desktop
              ? (browserItems.length >= 2 &&
                        browserItems.length < maxDesktopCols
                    ? browserItems.length
                    : maxDesktopCols)
              : panelW >= 800
              ? 4
              : (panelW >= 540 ? 3 : 2);
          final colGap = _desktop
              ? 14.0
              : (bookCols >= 4 ? 22.0 : (bookCols == 3 ? 18.0 : 14.0));
          final rowGap = _desktop
              ? 14.0
              : (bookCols >= 4 ? 24.0 : (bookCols == 3 ? 20.0 : 16.0));

          if (useBookGrid) {
            final useGridShrinkWrap = _desktop && totalRows <= bookCols * 2;
            final gridBrowser = _wrapPullRefresh(
              child: LibraryBrowser(
                items: browserItems,
                parent: library.notebook ?? '',
                viewKey:
                    'shelf:${library.section}:${library.notebook}:${library.query}',
                heading: '',
                shrinkWrap: useGridShrinkWrap,
                splitBooksAndNotes: false,
                columns: bookCols,
                bookColumns: bookCols,
                noteColumns: 1,
                columnSpacing: colGap,
                rowSpacing: rowGap,
                padding: _desktop
                    ? const EdgeInsets.fromLTRB(14, 14, 14, 18)
                    : EdgeInsets.fromLTRB(
                        2,
                        4,
                        2,
                        isMobile ? 104 : 112,
                      ),
                manual:
                    library.query.isEmpty &&
                    library.sortMode == 'manual' &&
                    library.section != 'recent' &&
                    library.section != 'starred',
                empty: _empty(chinese: chinese),
                cardBuilder: (item) => item.isBook
                    ? _bookCard(
                        item.book!,
                        isLast: false,
                        showInlineMenu: !isMobile,
                        elevatedCard: true,
                        compactCover: bookCols <= 2,
                      )
                    : _entryCard(
                        item.entry!,
                        isLast: false,
                        showInlineMenu: !isMobile,
                        elevatedPdfBookCard:
                            item.entry!.kind == EntryKind.pdf,
                        compactCover: bookCols <= 2,
                      ),
                indexedCardBuilder: (item, isLast) => item.isBook
                    ? _bookCard(
                        item.book!,
                        isLast: isLast,
                        showInlineMenu: !isMobile,
                        elevatedCard: true,
                        compactCover: bookCols <= 2,
                      )
                    : _entryCard(
                        item.entry!,
                        isLast: isLast,
                        showInlineMenu: !isMobile,
                        elevatedPdfBookCard:
                            item.entry!.kind == EntryKind.pdf,
                        compactCover: bookCols <= 2,
                      ),
                onItemLongPressMenu: _itemMenu,
                onInsert: library.insertItem,
                onMove: _moveItem,
                onNavigate: library.openBook,
                initialScrollOffsetForView: _initialListOffsetForView,
                onScrollOffsetChanged: _onListOffsetChanged,
              ),
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (showFramelessHeader)
                  _buildFramelessSectionHeader(
                    context,
                    panelWidth: panelW,
                    itemCount: totalRows,
                    chinese: chinese,
                    isMobile: isMobile,
                  ),
                Expanded(
                  child: _desktop
                      ? Stack(
                          fit: StackFit.expand,
                          children: [
                            if (useGridShrinkWrap)
                              GestureDetector(
                                key: const ValueKey('desktop-blank-pull'),
                                behavior: HitTestBehavior.opaque,
                                onVerticalDragStart: (_) => _blankPull = 0,
                                onVerticalDragUpdate: (event) {
                                  _blankPull += event.delta.dy;
                                },
                                onVerticalDragEnd: (_) {
                                  if (_blankPull >= 72) {
                                    unawaited(_handlePullToRefresh());
                                  }
                                },
                              ),
                            Align(
                              alignment: Alignment.topCenter,
                              child: DesktopSurface(
                                key: const ValueKey('records-main-panel'),
                                radius: 22,
                                child: gridBrowser,
                              ),
                            ),
                          ],
                        )
                      : KeyedSubtree(
                          key: const ValueKey('records-main-panel'),
                          child: gridBrowser,
                        ),
                ),
              ],
            );
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showFramelessHeader)
                _buildFramelessSectionHeader(
                  context,
                  panelWidth: panelW,
                  itemCount: totalRows,
                  chinese: chinese,
                  isMobile: isMobile,
                ),
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (!isMobile && useShrinkWrap)
                      GestureDetector(
                        key: const ValueKey('desktop-blank-pull'),
                        behavior: HitTestBehavior.opaque,
                        onVerticalDragStart: (_) => _blankPull = 0,
                        onVerticalDragUpdate: (event) {
                          _blankPull += event.delta.dy;
                        },
                        onVerticalDragEnd: (_) {
                          if (_blankPull >= 72) unawaited(_handlePullToRefresh());
                        },
                      ),
                    Align(
                      alignment: Alignment.topCenter,
                      child: listSurface(
                        expandBody: !useShrinkWrap,
                        child: _wrapPullRefresh(
                          child: LibraryBrowser(
                            items: browserItems,
                            parent: library.notebook ?? '',
                            viewKey:
                                '${library.section}:${library.notebook}:${library.query}',
                            heading: '',
                            shrinkWrap: useShrinkWrap,
                            splitBooksAndNotes: false,
                            columns: 1,
                            bookColumns: 1,
                            noteColumns: 1,
                            padding: _desktop
                                ? const EdgeInsets.symmetric(vertical: 4)
                                : EdgeInsets.zero,
                            feedbackWrapInSurface: true,
                            manual:
                                library.query.isEmpty &&
                                library.sortMode == 'manual' &&
                                library.section != 'recent' &&
                                library.section != 'starred',
                            empty: _empty(chinese: chinese),
                            cardBuilder: (item) => listCard(item, false),
                            indexedCardBuilder: listCard,
                            onItemLongPressMenu: _itemMenu,
                            onInsert: library.insertItem,
                            onMove: _moveItem,
                            onNavigate: library.openBook,
                            initialScrollOffsetForView: _initialListOffsetForView,
                            onScrollOffsetChanged: _onListOffsetChanged,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      );
    }

    final bodyWidget = _desktop
        ? DesktopSpringPageSwitch(
            transitionKey:
                '${library.section}:${library.notebook}:${library.query}:$_bookGridMode',
            child: buildLocalBody(),
          )
        : buildLocalBody();

    final bodyStack = Stack(
      fit: StackFit.expand,
      children: [
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: _desktop
                  ? 1280
                  : (isMobile || _bookGridMode ? 1080 : 920),
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                horizontalPad,
                isMobile ? 4 : (_desktop ? (inSubpage ? 12 : 18) : 16),
                horizontalPad,
                12,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (isMobile && inSubpage) ...[
                    _buildMobileSubpageBar(context, chinese: chinese),
                    const SizedBox(height: 8),
                  ] else if (!inSubpage &&
                      (!widget.embeddedInStudioShell || isMobile)) ...[
                    _buildSectionSegmentedBar(
                      context,
                      chinese: chinese,
                      maxWidth: isMobile ? double.infinity : null,
                    ),
                    SizedBox(height: isMobile ? 14 : 12),
                  ],
                  if (_desktop &&
                      !inSubpage &&
                      library.section == 'all' &&
                      !library.loading &&
                      library.error == null &&
                      MediaQuery.sizeOf(context).height >= 540)
                    DesktopRecentBooks(
                      key: ObjectKey(library.repo),
                      library: library,
                      onOpen: (item) => item.entry != null
                          ? _open(item.entry!)
                          : _openMindMap(item.mindMap!),
                      onOpenBook: (path) => unawaited(library.openBook(path)),
                    ),
                  Expanded(child: bodyWidget),
                ],
              ),
            ),
          ),
        ),
        if (showCircleFab)
          Positioned(
            right: isMobile ? 16 : 28,
            bottom: isMobile
                ? math.max(16.0, MediaQuery.paddingOf(context).bottom + 14.0)
                : 24,
            child: ListenableBuilder(
              listenable: _fabVisibility,
              builder: (context, child) {
                final visible = _fabVisibility.visible;
                final reduced = MediaQuery.disableAnimationsOf(context);
                return IgnorePointer(
                  ignoring: !visible,
                  child: AnimatedOpacity(
                    opacity: visible ? 1 : 0,
                    duration: reduced
                        ? Duration.zero
                        : const Duration(milliseconds: 180),
                    curve: LiquidCurves.liquidEase,
                    child: AnimatedScale(
                      scale: visible ? 1 : .86,
                      duration: reduced
                          ? Duration.zero
                          : const Duration(milliseconds: 210),
                      curve: LiquidCurves.springSettle,
                      child: child,
                    ),
                  ),
                );
              },
              child: RepaintBoundary(
                child: StudioCircleFab(
                  key: const ValueKey('home-fab-add'),
                  tooltip: chinese ? '新建与工具' : 'Create & Tools',
                  onTap: _openDriveCreateSheet,
                ),
              ),
            ),
          ),
      ],
    );

    if (_desktop) return bodyStack;

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _fabVisibility.onUserInteraction(),
      onPointerSignal: (_) => _fabVisibility.onUserInteraction(),
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification is ScrollStartNotification ||
              notification is ScrollUpdateNotification) {
            _fabVisibility.onScroll();
          } else if (notification is ScrollEndNotification) {
            _fabVisibility.onScrollEnd();
          }
          return false;
        },
        child: bodyStack,
      ),
    );
  }

  Widget? _storageNotice() {
    if (storageWarning(widget.host.settings, library.error) == null) {
      return null;
    }
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
      child: Material(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Icon(
                Icons.folder_off_outlined,
                color: scheme.onErrorContainer,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: UiText(
                  'Vault unavailable. Check the folder or grant access again.',
                  style: TextStyle(color: scheme.onErrorContainer),
                ),
              ),
              TextButton(
                onPressed: _openSettings,
                child: const UiText('Check Settings'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _empty({required bool chinese}) {
    final searching = library.query.trim().isNotEmpty;
    if (searching) {
      return PaperEmptyState(
        icon: Icons.search_off_rounded,
        title: 'No matching Notes',
        subtitle: uiLabel(
          context,
          'Try another keyword, or go back to all Books.',
        ),
        localizeSubtitle: false,
        action: CloudGlassCapsuleButton(
          height: 32,
          icon: Icons.arrow_back_rounded,
          label: 'View All',
          onTap: library.showAll,
        ),
      );
    }

    if (library.notebook == null && library.section == 'starred') {
      return PaperEmptyState(
        icon: Icons.star_border_rounded,
        title: 'Keep what matters here',
        subtitle: uiLabel(
          context,
          'Open a Note and add it to Favorites from its menu.',
        ),
        localizeSubtitle: false,
      );
    }

    if (library.notebook == null && library.section == 'recent') {
      return PaperEmptyState(
        icon: Icons.schedule_rounded,
        title: chinese ? '暂无最近记录' : 'No recent records yet',
        localizeTitle: false,
        subtitle: chinese
            ? '最近打开或编辑的笔记与书本会自动按时间显示在这里。'
            : 'Notes and books you recently opened or edited appear here.',
        localizeSubtitle: false,
      );
    }

    if (library.notebook == null && library.section == 'quick') {
      return PaperEmptyState(
        icon: Icons.edit_note_rounded,
        title: chinese ? '暂无速记' : 'No Quick Notes yet',
        localizeTitle: false,
        subtitle: chinese
            ? '随手记录灵光一现的想法，稍后可随时移入书本归档。'
            : 'Capture quick thoughts and file them into Books anytime.',
        localizeSubtitle: false,
        action: _desktop
            ? DesktopPillButton(
                primary: true,
                size: 36,
                icon: Icons.add_rounded,
                iconSize: 17.5,
                label: chinese ? '新建速记' : 'New Quick Note',
                tooltip: chinese ? '新建速记' : 'New Quick Note',
                onPressed: _newQuickNoteDirect,
              )
            : CloudGlassCapsuleButton(
                height: 34,
                primary: true,
                icon: Icons.add_rounded,
                label: chinese ? '新建速记' : 'New Quick Note',
                tooltip: chinese ? '新建速记' : 'New Quick Note',
                localizeLabel: false,
                onTap: _newQuickNoteDirect,
              ),
      );
    }

    if (library.notebook == null) {
      return PaperEmptyState(
        icon: Icons.menu_book_outlined,
        title: chinese ? '暂无书本' : 'No Books yet',
        localizeTitle: false,
        subtitle: chinese
            ? '新建书本，按专题收纳笔记、思维导图与参考文档。'
            : 'Create a Book to organize notes, mind maps and references.',
        localizeSubtitle: false,
        action: _desktop
            ? DesktopPillButton(
                primary: true,
                size: 36,
                icon: Icons.add_rounded,
                iconSize: 17.5,
                label: chinese ? '新建书本' : 'New Book',
                tooltip: chinese ? '新建书本' : 'New Book',
                onPressed: _newNotebook,
              )
            : CloudGlassCapsuleButton(
                height: 34,
                primary: true,
                icon: Icons.add_rounded,
                label: chinese ? '新建书本' : 'New Book',
                tooltip: chinese ? '新建书本' : 'New Book',
                localizeLabel: false,
                onTap: _newNotebook,
              ),
      );
    }

    return PaperEmptyState(
      icon: Icons.description_outlined,
      title: 'Start with a Note',
      subtitle: '${uiLabel(context, 'Current Book')}: ${library.notebook}',
      localizeSubtitle: false,
      action: Wrap(
        spacing: 8,
        runSpacing: 8,
        alignment: WrapAlignment.center,
        children: [
          CloudGlassCapsuleButton(
            height: 34,
            primary: true,
            icon: Icons.add_rounded,
            label: chinese ? '笔记' : 'New Note',
            localizeLabel: false,
            onTap: _newNote,
          ),
          CloudGlassCapsuleButton(
            height: 34,
            icon: Icons.account_tree_outlined,
            label: chinese ? '脑图' : 'Mind Map',
            localizeLabel: false,
            onTap: _newMindMap,
          ),
        ],
      ),
    );
  }

  Widget _bookCard(
    NotebookInfo book, {
    required bool isLast,
    bool showInlineMenu = true,
    bool elevatedCard = false,
    bool compactCover = false,
  }) {
    final childBooks = library.childBookCountOf(book.name);
    final mindMaps = library.mindMapCountOf(book.name);
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;

    final dateStr = formatDateShort(book.modified);
    final countParts = _desktop
        ? desktopBookCounts(
            notes: book.count,
            books: childBooks,
            maps: mindMaps,
            chinese: chinese,
          )
        : <String>[
            if (book.count > 0)
              chinese ? '${book.count} 篇笔记' : '${book.count} notes',
            if (mindMaps > 0) chinese ? '$mindMaps 脑图' : '$mindMaps maps',
            if (childBooks > 0)
              chinese ? '$childBooks 子书本' : '$childBooks sub-books',
            if (book.count == 0 && mindMaps == 0 && childBooks == 0)
              chinese ? '暂无内容' : 'Empty',
          ];

    final recentRecord = _desktop
        ? library.recentRecordForBook(book.name)
        : null;

    if (_desktop && library.notebook != null && library.query.trim().isEmpty) {
      return DesktopJournalRow(
        key: ValueKey('journal-subbook-${book.name}'),
        item: LibraryItem.book(book),
        fs: library.repo.fs,
        chinese: chinese,
        isLast: isLast,
        bookDetails: (
          cover: DesktopBookCover(
            book: book,
            repo: library.repo,
            recentRecord: recentRecord,
            chinese: chinese,
          ),
          summary: countParts.join(' · '),
        ),
        onTap: () => library.openBook(book.name),
        onMenu: () => _notebookMenu(book),
        onToggleStar: () => library.toggleBookStar(book),
      );
    }

    if (elevatedCard && _desktop) {
      return DesktopShelfBook(
        book: book,
        repo: library.repo,
        summary: countParts.join(' · '),
        recentRecord: recentRecord,
        chinese: chinese,
        onTap: () => library.openBook(book.name),
        onMenu: () => _notebookMenu(book),
      );
    }
    if (elevatedCard) {
      return PaperHardcoverBookCard(
        title: book.title,
        countLabel: countParts.join(' · '),
        modifiedLabel: dateStr,
        spineColor: scheme.primary,
        washSeed: book.name,
        starred: book.starred,
        compact: compactCover,
        verticalCover: true,
        isPdf: false,
        menuButtonKey: ValueKey('book-menu-${book.name}'),
        menuTooltip: uiLabel(context, 'Book actions: ${book.name}'),
        onMenuPressed: () => _notebookMenu(book),
        onTap: () => library.openBook(book.name),
        onLongPress: null,
        onSecondaryTapDown: (_) => _notebookMenu(book),
      );
    }

    final recentTitle = recentRecord == null
        ? null
        : (recentRecord.item.title.trim().isEmpty
              ? uiLabel(context, AppText.untitled)
              : recentRecord.item.title.trim());
    final desktop = _desktop ||
        (!(widget.shellIsMobile ?? false) && MediaQuery.sizeOf(context).width >= 820);
    return CloudGlassRowTile(
      title: book.title,
      subtitle: [
        ...countParts,
        if (_desktop && recentTitle != null)
          chinese ? '最近：$recentTitle' : 'Recent: $recentTitle',
        if (!desktop) dateStr,
      ].join(' · '),
      hoverRadius: _desktop ? 16 : 0,
      useThemeHoverTint: _desktop,
      trailing: desktop ? Text(
        dateStr,
        style: EditorialStyle.tabular(TextStyle(fontSize: 13, color: paper.inkMuted)),
      ) : null,
      showLeading: _desktop,
      leading: _desktop
          ? DesktopBookCover(
              book: book,
              repo: library.repo,
              recentRecord: recentRecord,
              chinese: chinese,
            )
          : null,
      showDivider: !isLast,
      showChevron: false,
      padding: _desktop
          ? const EdgeInsets.fromLTRB(20, 12, 16, 12)
          : desktop ? const EdgeInsets.fromLTRB(22, 15, 16, 15) : const EdgeInsets.fromLTRB(16, 13, 10, 13),
      titleTrailing: book.starred
          ? Icon(Icons.star_rounded, size: 15, color: paper.coverStarGold)
          : null,
      menu: _desktop
          ? SpringPressScale(
              pressedScale: 0.88,
              child: IconButton(
                key: ValueKey('book-menu-${book.name}'),
                tooltip: uiLabel(context, 'Book actions: ${book.name}'),
                style: IconButton.styleFrom(shape: const CircleBorder()),
                icon: Icon(Icons.more_horiz_rounded, size: 19, color: paper.inkMuted),
                onPressed: () => _notebookMenu(book),
              ),
            )
          : SubtleRowMenuButton(
              key: ValueKey('book-menu-${book.name}'),
              tooltip: uiLabel(context, 'Book actions: ${book.name}'),
              onTap: () => _notebookMenu(book),
            ),
      onTap: () => library.openBook(book.name),
      onLongPress: null,
      onSecondaryTapDown: (_) => _notebookMenu(book),
    );
  }

  Widget _entryCard(
    EntryInfo entry, {
    required bool isLast,
    bool showInlineMenu = true,
    bool isMobileHome = false,
    bool elevatedPdfBookCard = false,
    bool compactCover = false,
  }) {
    final title = entry.title.isEmpty
        ? uiLabel(context, AppText.untitled)
        : entry.title;
    final bookLabel = entry.notebook.isEmpty
        ? null
        : entry.notebook.replaceAll('/', ' › ');
    final dateStr = formatDateShort(entry.modified);
    final cleanPreview = stripMarkdownForPreview(entry.preview);
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final chinese = Localizations.localeOf(context).languageCode == 'zh';

    if (elevatedPdfBookCard && entry.kind == EntryKind.pdf) {
      return PaperHardcoverBookCard(
        title: title,
        countLabel: chinese ? 'PDF 书本' : 'PDF Document',
        modifiedLabel: dateStr,
        spineColor: scheme.tertiary,
        washSeed: entry.relativePath,
        starred: entry.starred,
        compact: compactCover,
        verticalCover: true,
        isPdf: true,
        menuTooltip: uiLabel(context, 'Note actions: $title'),
        onMenuPressed: () => _entryMenu(entry),
        onTap: () => _open(entry),
        onLongPress: () => _entryMenu(entry),
        onSecondaryTapDown: (_) => _entryMenu(entry),
      );
    }

    final kindTag = switch (entry.kind) {
      EntryKind.pdf => 'PDF',
      EntryKind.docx => 'Word',
      EntryKind.text => 'TXT',
      _ => null,
    };

    final desktopEmptyFallback = switch (entry.kind) {
      EntryKind.pdf => chinese ? 'PDF 文档' : 'PDF Document',
      EntryKind.docx => chinese ? 'Word 文档' : 'Word Document',
      EntryKind.image => chinese ? '图片记录' : 'Image Note',
      _ => chinese ? '暂无摘要' : 'No preview',
    };

    final subParts = <String>[
      if (library.notebook == null && bookLabel != null) bookLabel,
      if (!_desktop && entry.kind == EntryKind.pdf && cleanPreview.isEmpty)
        (chinese ? 'PDF 书本' : 'PDF Book'),
      if (cleanPreview.isNotEmpty) cleanPreview,
      if (!_desktop && cleanPreview.isEmpty) dateStr,
    ];
    if (_desktop && subParts.isEmpty) {
      subParts.add(desktopEmptyFallback);
    }

    Widget? buildTitleTrailing() {
      if (kindTag == null && !entry.starred) return null;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (kindTag != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
              decoration: BoxDecoration(
                color: entry.kind == EntryKind.pdf
                    ? paper.pdfBadgeBg
                    : paper.subtleFill,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                kindTag,
                style: TextStyle(
                  fontSize: 10.2,
                  fontWeight: FontWeight.w700,
                  color: entry.kind == EntryKind.pdf
                      ? paper.pdfBadgeInk
                      : paper.inkMuted,
                ),
              ),
            ),
          if (entry.starred) ...[
            if (kindTag != null) const SizedBox(width: 5),
            Icon(Icons.star_rounded, size: 15, color: paper.coverStarGold),
          ],
        ],
      );
    }

    return CloudGlassRowTile(
      title: title,
      subtitle: subParts.join(' · '),
      maxSubtitleLines: cleanPreview.isNotEmpty ? 2 : 1,
      hoverRadius: _desktop ? 16 : 0,
      useThemeHoverTint: _desktop,
      showLeading: _desktop,
      leading: _desktop ? DesktopDocumentIcon(kind: entry.kind) : null,
      showDivider: !isLast,
      showChevron: !isMobileHome && !_desktop,
      padding: _desktop
          ? const EdgeInsets.fromLTRB(20, 12, 16, 12)
          : (isMobileHome
                ? const EdgeInsets.fromLTRB(16, 13, 10, 13)
                : const EdgeInsets.symmetric(horizontal: 16, vertical: 13)),
      trailing: _desktop
          ? Text(
              dateStr,
              style: EditorialStyle.tabular(
                TextStyle(fontSize: 12.5, color: paper.inkMuted),
              ),
            )
          : (cleanPreview.isNotEmpty && !isMobileHome
                ? Text(
                    dateStr,
                    style: EditorialStyle.tabular(
                      TextStyle(fontSize: 11.5, color: paper.inkSubtle),
                    ),
                  )
                : null),
      titleTrailing: buildTitleTrailing(),
      menu: _desktop
          ? (showInlineMenu
                ? SpringPressScale(
                    pressedScale: 0.88,
                    child: IconButton(
                      tooltip: uiLabel(context, 'Note actions: $title'),
                      style: IconButton.styleFrom(
                        shape: const CircleBorder(),
                      ),
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        size: 19,
                        color: paper.inkMuted,
                      ),
                      onPressed: () => _entryMenu(entry),
                    ),
                  )
                : null)
          : (isMobileHome
                ? SubtleRowMenuButton(
                    tooltip: uiLabel(context, 'Note actions: $title'),
                    onTap: () => _entryMenu(entry),
                  )
                : (showInlineMenu
                      ? SubtleRowMenuButton(
                          tooltip: uiLabel(context, 'Note actions: $title'),
                          onTap: () => _entryMenu(entry),
                        )
                      : null)),
      onTap: () => _open(entry),
      onLongPress: () => _entryMenu(entry),
      onSecondaryTapDown: (_) => _entryMenu(entry),
    );
  }

  Future<void> handleQuickScanResult(ScanResult result) async {
    if (result.ai != null) {
      if (!widget.host.settings.aiEnabled) {
        _toast(
          'Enable and configure AI in Settings to use it. Text extraction still works offline.',
          localize: true,
        );
        return;
      }
      widget.host.scanDraft = result.ai;
      widget.host.openAi();
    } else if (result.image != null) {
      final parent = library.activeNotebook ?? '';
      final relative = await NoteImages(
        library.repo.fs,
        parent,
      ).add(result.image!, original: result.original);
      final note = await library.createNote(
        title: 'Scan ${DateTime.now().month}-${DateTime.now().day}',
        parent: parent,
      );
      final current = await library.repo.readNote(note.relativePath);
      final html = blocksToHtml([
        ImageBlock(src: relative),
        const ParagraphBlock(),
      ]);
      await library.repo.saveNote(
        relativePath: note.relativePath,
        expectedHash: current.hash,
        title: current.title,
        html: html,
        starred: current.starred,
        force: true,
      );
      await library.refresh();
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => NoteEditorPage(
            library: library,
            host: widget.host,
            relativePath: note.relativePath,
          ),
        ),
      );
      await library.refresh();
    } else if (result.text.trim().isNotEmpty) {
      final parent = library.activeNotebook ?? '';
      final note = await library.createNote(
        title: 'Scan ${DateTime.now().month}-${DateTime.now().day}',
        parent: parent,
      );
      final current = await library.repo.readNote(note.relativePath);
      final trimmed = result.text.trim();
      final parsed = parseMarkdown(trimmed);
      final html = parsed.blocks.isEmpty
          ? blocksToHtml([
              ParagraphBlock(inlines: [TextRun(trimmed)]),
            ])
          : blocksToHtml(parsed.blocks);
      await library.repo.saveNote(
        relativePath: note.relativePath,
        expectedHash: current.hash,
        title: current.title,
        html: html,
        starred: current.starred,
        force: true,
      );
      await library.refresh();
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => NoteEditorPage(
            library: library,
            host: widget.host,
            relativePath: note.relativePath,
          ),
        ),
      );
      await library.refresh();
    }
  }

  Future<void> _newNotebook() async {
    final details = await editEntityDetails(
      context,
      repo: library.repo,
      isNotebook: true,
      notebook: library.notebook,
    );
    if (details == null) return;
    try {
      await library.createNotebook(
        details.name,
        parent: details.parent,
      );
    } catch (error) {
      _toast('$error');
    }
  }

  Future<void> _newQuickNoteDirect({String parent = ''}) async {
    try {
      final note = await library.createNote(title: '', parent: parent);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => NoteEditorPage(
            library: library,
            host: widget.host,
            relativePath: note.relativePath,
            autoFocus: true,
          ),
        ),
      );
      await library.refresh();
    } catch (error) {
      _toast('$error');
    }
  }

  Future<void> _openCreateMindMapFromSource({String? initialBook}) async {
    final created = await showCreateMindMapFromSourceSheet(
      context: context,
      host: widget.host,
      library: library,
      initialBookPath: initialBook ?? library.activeNotebook,
    );
    if (created != null && mounted) {
      await _openMindMap(created);
    }
  }

  Future<void> _openDriveCreateSheet() async {
    _fabVisibility.setMenuOpen(true);
    try {
      await _openDriveCreateSheetBody();
    } finally {
      _fabVisibility.setMenuOpen(false);
    }
  }

  Future<void> _openDriveCreateSheetBody() async {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final inBook = library.notebook != null;
    final currentBook = inBook
        ? library.allBooks.where((b) => b.name == library.notebook).firstOrNull
        : null;
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;

    final primaryActions = [
      (id: 'quick', icon: Icons.edit_note_rounded, label: chinese ? '新建速记' : 'Quick Note'),
      (id: inBook ? 'subbook' : 'book', icon: Icons.create_new_folder_outlined,
       label: inBook ? (chinese ? '新建子书本' : 'New Sub-Book') : (chinese ? '新建书本' : 'New Book')),
    ];
    String? picked;
    final wide = MediaQuery.sizeOf(context).width >= 720;

    Widget buildPureRow(
      BuildContext ctx, {
      required String id,
      required IconData icon,
      required String label,
    }) {
      return Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('fab-action-$id'),
          borderRadius: BorderRadius.circular(13),
          hoverColor: paper.mistIce,
          splashColor: paper.menuActiveFill,
          onTap: () => Navigator.pop(ctx, id),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
            child: Row(
              children: [
                Icon(icon, size: 19, color: paper.inkMuted),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.2,
                      fontWeight: FontWeight.w500,
                      color: paper.ink,
                      letterSpacing: -0.1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    Widget buildSheet(BuildContext ctx) {
      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!wide)
                Center(
                  child: Container(
                    width: 32,
                    height: 3.5,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color: paper.hairlineStrong.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
              if (inBook)
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 0, 6, 12),
                  child: Text(
                    libraryName(library.notebook!),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: paper.inkMuted,
                    ),
                  ),
                ),
              Row(
                children: [
                  for (var i = 0; i < primaryActions.length; i++) ...[
                    if (i > 0) const SizedBox(width: 10),
                    Expanded(
                      child: Material(
                        color: i == 0
                            ? scheme.primary.withValues(
                                alpha: dark ? 0.22 : 0.11,
                              )
                            : (dark ? paper.subtleFill : paper.mistIce),
                        shape: squircleShape(15),
                        child: InkWell(
                          key: ValueKey('fab-action-${primaryActions[i].id}'),
                          borderRadius: BorderRadius.circular(15),
                          hoverColor: paper.menuActiveFill,
                          splashColor: paper.menuActiveFill,
                          onTap: () =>
                              Navigator.pop(ctx, primaryActions[i].id),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 14,
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  primaryActions[i].icon,
                                  size: 18.5,
                                  color: i == 0 ? scheme.primary : paper.ink,
                                ),
                                const SizedBox(width: 7),
                                Flexible(
                                  child: Text(
                                    primaryActions[i].label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.8,
                                      fontWeight: FontWeight.w600,
                                      color: paper.ink,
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
                ],
              ),
              const SizedBox(height: 10),
              buildPureRow(ctx, id: 'mindmap_ai', icon: Icons.account_tree_outlined,
                label: chinese ? '导入脑图' : 'Import Mind Map'),
              if (currentBook != null)
                buildPureRow(ctx,id: 'manage_book', icon: Icons.tune_rounded,
                  label: chinese ? '书本管理' : 'Manage Book'),
            ],
          ),
        ),
      );
    }

    final barrier = const Color(0xFF131D36).withValues(alpha: dark ? 0.52 : 0.14);
    if (wide) {
      picked = await showDialog<String>(
        context: context,
        barrierColor: barrier,
        builder: (ctx) => Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: GlassSurface(
              radius: 22,
              elevation: 1.35,
              crispSurface: true,
              child: buildSheet(ctx),
            ),
          ),
        ),
      );
    } else {
      picked = await showModalBottomSheet<String>(
        context: context,
        backgroundColor: Colors.transparent,
        barrierColor: barrier,
        elevation: 0,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (ctx) => Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: GlassSurface(
            radius: 24,
            elevation: 1.35,
            crispSurface: true,
            child: buildSheet(ctx),
          ),
        ),
      );
    }

    if (!mounted || picked == null) return;
    switch (picked) {
      case 'book':
      case 'subbook':
        await _newNotebook();
      case 'quick':
        await _newQuickNoteDirect(parent: library.notebook ?? '');
      case 'mindmap_ai':
        await _openCreateMindMapFromSource();
      case 'manage_book':
        if (currentBook != null) await _notebookMenu(currentBook);
    }
  }

  Future<void> _newNote({bool forceRoot = false}) async {
    if (forceRoot) {
      await _newQuickNoteDirect();
      return;
    }
    final details = await editEntityDetails(
      context,
      repo: library.repo,
      isNotebook: false,
      notebook: forceRoot ? null : library.activeNotebook,
    );
    if (details == null) return;
    try {
      final targetParent = forceRoot ? '' : details.parent;
      final note = await library.createNote(
        title: details.name,
        parent: targetParent,
      );
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => NoteEditorPage(
            library: library,
            host: widget.host,
            relativePath: note.relativePath,
            autoFocus: true,
          ),
        ),
      );
      await library.refresh();
    } catch (error) {
      _toast('$error');
    }
  }

  Widget _journalSubBookCard(
    NotebookInfo book, {
    required bool chinese,
  }) {
    final childBooks = library.childBookCountOf(book.name);
    final mindMaps = library.mindMapCountOf(book.name);
    final dateStr = formatDateShort(book.modified);
    final countParts = <String>[
      if (book.count > 0)
        chinese ? '${book.count} 篇笔记' : '${book.count} notes',
      if (mindMaps > 0) chinese ? '$mindMaps 脑图' : '$mindMaps maps',
      if (childBooks > 0)
        chinese ? '$childBooks 子书本' : '$childBooks sub-books',
      if (book.count == 0 && mindMaps == 0 && childBooks == 0)
        chinese ? '暂无内容' : 'Empty',
    ];
    return JournalSubBookCard(
      key: ValueKey('journal-subbook-${book.name}'),
      book: book,
      subtitle: [...countParts, dateStr].join(' · '),
      chinese: chinese,
      onTap: () => library.openBook(book.name),
      onMenu: () => _notebookMenu(book),
    );
  }

  Widget _journalEntryCard(
    EntryInfo entry, {
    required bool chinese,
    String? monthHeading,
    bool isFirstInSection = false,
  }) {
    return JournalEntryCard(
      key: ValueKey('journal-entry-card-${entry.relativePath}'),
      entry: entry,
      fs: library.repo.fs,
      chinese: chinese,
      monthHeading: monthHeading,
      isFirstInSection: isFirstInSection,
      onTap: () => _open(entry),
      onToggleStar: () => library.toggleStar(entry),
      onMenu: () => _entryMenu(entry),
    );
  }

  Future<void> _itemMenu(LibraryItem item) {
    if (item.mindMap case final doc?) return _mindMapMenu(doc);
    return item.isBook ? _notebookMenu(item.book!) : _entryMenu(item.entry!);
  }

  Widget _mindMapCard(
    BuildContext context,
    MindMapDocument doc, {
    required bool chinese,
    required bool isLast,
    bool showInlineMenu = true,
  }) {
    final paper = PaperPalette.of(context);
    final updatedTime =
        DateTime.tryParse(doc.updatedAt)?.toLocal() ?? DateTime.now();
    final dateStr = formatDateShort(updatedTime);
    final subLabel = _desktop
        ? (chinese
              ? '思维导图 · ${doc.nodeCount} 节点'
              : 'Mind Map · ${doc.nodeCount} nodes')
        : (chinese
              ? '$dateStr · 思维导图 · ${doc.nodeCount} 节点'
              : '$dateStr · Mind Map · ${doc.nodeCount} nodes');

    return CloudGlassRowTile(
      key: ValueKey('mindmap-card-${doc.id}'),
      title: doc.title,
      subtitle: subLabel,
      hoverRadius: _desktop ? 16 : 0,
      useThemeHoverTint: _desktop,
      showLeading: _desktop,
      leading: _desktop ? const DesktopDocumentIcon(kind: null) : null,
      showDivider: !isLast,
      showChevron: !_desktop,
      padding: _desktop
          ? const EdgeInsets.fromLTRB(20, 12, 16, 12)
          : const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      trailing: _desktop
          ? Text(
              dateStr,
              style: EditorialStyle.tabular(
                TextStyle(fontSize: 12.5, color: paper.inkMuted),
              ),
            )
          : null,
      titleTrailing: doc.starred
          ? Icon(Icons.star_rounded, size: 15, color: paper.amberGlow)
          : null,
      menu: showInlineMenu
          ? (_desktop
                ? SpringPressScale(
                    pressedScale: 0.88,
                    child: IconButton(
                      tooltip: uiLabel(context, 'Mind Map Actions'),
                      style: IconButton.styleFrom(
                        shape: const CircleBorder(),
                      ),
                      onPressed: () => _mindMapMenu(doc),
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        size: 19,
                        color: paper.inkMuted,
                      ),
                    ),
                  )
                : SizedBox(
                    width: 28,
                    height: 28,
                    child: IconButton(
                      padding: EdgeInsets.zero,
                      tooltip: uiLabel(context, 'Mind Map Actions'),
                      onPressed: () => _mindMapMenu(doc),
                      icon: Icon(
                        Icons.more_horiz_rounded,
                        size: 17,
                        color: paper.inkSubtle,
                      ),
                    ),
                  ))
          : null,
      onTap: () => _openMindMap(doc),
      onLongPress: () => _mindMapMenu(doc),
      onSecondaryTapDown: (_) => _mindMapMenu(doc),
    );
  }

  Future<void> _newMindMap() async {
    final targetBook = library.activeNotebook ?? '';
    final defaultTitle = targetBook.isEmpty
        ? uiLabel(context, 'Mind Map')
        : '${libraryName(targetBook)} · ${uiLabel(context, 'Mind Map')}';
    final ctrl = TextEditingController(text: defaultTitle);
    ctrl.selection = TextSelection(
      baseOffset: 0,
      extentOffset: defaultTitle.length,
    );
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const UiText('New Mind Map'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          onSubmitted: (v) => Navigator.pop(ctx, v),
          decoration: InputDecoration(
            hintText: uiLabel(ctx, AppText.name),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const UiText(AppText.create),
          ),
        ],
      ),
    );
    if (chosen == null || !mounted) return;
    try {
      final created = await library.createMindMap(
        title: chosen.trim().isEmpty ? defaultTitle : chosen.trim(),
        bookPath: targetBook,
      );
      if (!mounted) return;
      await _openMindMap(created, justCreated: true);
    } catch (error) {
      _toast('$error');
    }
  }

  Future<void> _openMindMap(MindMapDocument doc, {bool justCreated = false}) async {
    final latest = justCreated ? doc : await library.mindMapStore.read(doc.id) ?? doc;
    Future<void>? recordTask;
    if (!justCreated) {
      library.markMindMapOpenedInMemory(latest);
      recordTask = library.recordMapOpened(latest);
    }
    if (!mounted) {
      if (recordTask != null) await recordTask;
      return;
    }
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => MindMapPage(
          library: library,
          host: widget.host,
          initialDocument: latest,
        ),
      ),
    );
    if (recordTask != null) await recordTask;
    await library.refresh();
  }

  Future<void> _mindMapMenu(MindMapDocument doc) async {
    final action = await showRecordingActions<String>(
      context,
      title: doc.title,
      actions: [
        const RecordingAction(
          'rename',
          Icons.edit_outlined,
          'Rename Mind Map',
          localizeTitle: true,
        ),
        RecordingAction(
          'star',
          doc.starred ? Icons.star_rounded : Icons.star_border_rounded,
          doc.starred ? AppText.removeFromFavorites : AppText.addToFavorites,
          localizeTitle: true,
        ),
        const RecordingAction(
          'delete',
          Icons.delete_outline_rounded,
          'Delete Mind Map',
          destructive: true,
          localizeTitle: true,
        ),
      ],
    );
    if (action == null || !mounted) return;
    if (action == 'star') {
      await library.toggleMindMapStar(doc);
    } else if (action == 'rename') {
      final ctrl = TextEditingController(text: doc.title);
      final next = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const UiText('Rename Mind Map'),
          content: TextField(controller: ctrl, autofocus: true),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const UiText(AppText.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text),
              child: const UiText(AppText.save),
            ),
          ],
        ),
      );
      if (next != null && next.trim().isNotEmpty) {
        await library.renameMindMap(doc, next.trim());
      }
    } else if (action == 'delete') {
      await library.deleteMindMap(doc);
    }
  }

  Future<void> _open(EntryInfo entry) async {
    library.markEntryOpenedInMemory(entry);
    final recordTask = library.recordOpened(entry.relativePath);
    if (!mounted) {
      await recordTask;
      return;
    }
    final fs = library.repo.fs;
    if (entry.kind == EntryKind.markdown) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => NoteEditorPage(
            library: library,
            host: widget.host,
            relativePath: entry.relativePath,
          ),
        ),
      );
    } else if (entry.kind == EntryKind.text) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) =>
              TextFilePage(library: library, relativePath: entry.relativePath),
        ),
      );
    } else if (entry.kind == EntryKind.pdf) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PdfReaderPage(
            library: library,
            host: widget.host,
            relativePath: entry.relativePath,
            title: entry.title,
          ),
        ),
      );
    } else if (entry.kind == EntryKind.docx) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => NoteEditorPage(
            library: library,
            host: widget.host,
            relativePath: entry.relativePath,
            docx: true,
          ),
        ),
      );
    } else {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => BinaryFilePage(
            fs: fs,
            relativePath: entry.relativePath,
            kind: entry.kind,
            title: entry.title,
          ),
        ),
      );
    }
    await recordTask;
    await library.refresh();
  }

  Future<void> _transfer(Future<void> Function() action) async {
    if (_transferBusy) return;
    setState(() => _transferBusy = true);
    try {
      await action();
    } catch (error) {
      _toast('Action failed: $error');
    } finally {
      if (mounted) setState(() => _transferBusy = false);
    }
  }

  Future<void> _promptMoveEntryToBook(EntryInfo entry) async {
    if (!mounted) return;
    final target = await pickBook(
      context,
      repo: library.repo,
      initial: entry.notebook,
    );
    if (target == null || !mounted) return;
    if (entry.kind == EntryKind.pdf) {
      final ok = await _confirm(
        'Move PDF "${entry.title}" to "${target.isEmpty ? 'Quick Notes' : target}"?\n\n'
        'Reading progress, bookmarks and annotations stay with the file.',
      );
      if (!ok) return;
    }
    await _moveItem(LibraryItem.note(entry), target);
  }

  Future<void> _promptRenameEntry(EntryInfo entry) async {
    if (!mounted) return;
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final initialTitle = entry.title.isEmpty
        ? uiLabel(context, AppText.untitled)
        : entry.title;
    final ctrl = TextEditingController(text: initialTitle);
    ctrl.selection = TextSelection(
      baseOffset: 0,
      extentOffset: initialTitle.length,
    );
    final next = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(chinese ? '重命名' : 'Rename'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            labelText: chinese ? '标题' : 'Title',
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const UiText(AppText.save),
          ),
        ],
      ),
    );
    if (next == null || next.trim().isEmpty) return;
    await library.renameEntry(entry, next.trim());
  }

  Future<void> _entryMenu(EntryInfo entry) =>
      _menuAction(() => _entryMenuImpl(entry));
  Future<void> _entryMenuImpl(EntryInfo entry) async {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final isRootQuickNote = entry.notebook.isEmpty;
    final action = await showRecordingActions<String>(
      context,
      title: entry.title.isEmpty ? 'Note Actions' : entry.title,
      actions: [
        RecordingAction(
          'rename',
          Icons.drive_file_rename_outline_rounded,
          chinese ? '重命名' : 'Rename',
          localizeTitle: false,
        ),
        RecordingAction(
          'move',
          Icons.drive_file_move_outlined,
          isRootQuickNote
              ? (chinese ? '移入书本' : 'Move to Book')
              : (chinese ? '移动到...' : 'Move to...'),
          localizeTitle: false,
        ),
        RecordingAction(
          'star',
          entry.starred ? Icons.star_rounded : Icons.star_border_rounded,
          entry.starred ? AppText.removeFromFavorites : AppText.addToFavorites,
          localizeTitle: true,
        ),
        const RecordingAction(
          'export',
          Icons.archive_outlined,
          'Export Note ZIP',
          description:
              'Includes content and annotations; PDFs also include reading progress and bookmarks',
          localizeTitle: true,
          localizeDescription: true,
        ),
        const RecordingAction(
          'trash',
          Icons.delete_outline_rounded,
          AppText.moveToTrash,
          description: 'Restore it from Trash in Settings',
          destructive: true,
          localizeTitle: true,
          localizeDescription: true,
        ),
      ],
    );
    if (action == 'rename') {
      await _promptRenameEntry(entry);
    }
    if (action == 'star') await library.toggleStar(entry);
    if (action == 'export') {
      await _transfer(
        () => LibraryTransfer(library).exportNote(context, entry.relativePath),
      );
    }
    if (action == 'trash') {
      final ok = await _confirm(
        entry.kind == EntryKind.pdf
            ? 'Move "${entry.title}" to Trash?\n\n'
                  'Reading progress, bookmarks and annotations will be archived with it. '
                  'You can restore them from Trash. Other Books are unaffected.'
            : 'Move "${entry.title}" to Trash?',
      );
      if (ok) await library.trashEntry(entry);
    }
    if (action == 'move' && mounted) {
      await _promptMoveEntryToBook(entry);
    }
  }

  Future<void> _promptRenameBook(NotebookInfo book) async {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final ctrl = TextEditingController(text: book.title);
    ctrl.selection = TextSelection(
      baseOffset: 0,
      extentOffset: book.title.length,
    );
    final next = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(chinese ? '重命名书本' : 'Rename Book'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            labelText: chinese ? '书本名称' : 'Book name',
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const UiText(AppText.save),
          ),
        ],
      ),
    );
    if (next == null || next.trim().isEmpty || next.trim() == book.title) {
      return;
    }
    try {
      await library.renameNotebook(book.name, next.trim());
    } catch (error) {
      _toast('$error');
    }
  }

  Future<void> _promptExportBook(NotebookInfo book) async {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final choice = await showRecordingActions<String>(
      context,
      title: chinese ? '导出「${book.title}」' : 'Export "${book.title}"',
      actions: [
        RecordingAction(
          'markdown',
          Icons.description_outlined,
          chinese ? '导出为 Markdown (.md)' : 'Export as Markdown (.md)',
          description: chinese
              ? '合并本书及子书本的文字笔记为单个 Markdown 文档'
              : 'Combine text notes in this Book into a single Markdown file',
          localizeTitle: false,
          localizeDescription: false,
        ),
        RecordingAction(
          'zip',
          Icons.archive_outlined,
          chinese ? '导出完整书本备份 (.zip)' : 'Export Book ZIP',
          description: chinese
              ? '包含全部笔记、PDF、图片、标注与阅读进度'
              : 'Includes Notes, PDFs, images, annotations and reading progress',
          localizeTitle: false,
          localizeDescription: false,
        ),
      ],
    );
    if (!mounted || choice == null) return;
    if (choice == 'markdown') {
      await _transfer(
        () => LibraryTransfer(library).exportBookMarkdown(context, book.name),
      );
    } else if (choice == 'zip') {
      await _transfer(
        () => LibraryTransfer(library).exportBook(context, book.name),
      );
    }
  }

  Future<void> _notebookMenu(NotebookInfo book) =>
      _menuAction(() => _notebookMenuImpl(book));
  Future<void> _notebookMenuImpl(NotebookInfo book) async {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final action = await showRecordingActions<String>(
      context,
      title: book.title,
      actions: [
        RecordingAction(
          'rename',
          Icons.drive_file_rename_outline_rounded,
          chinese ? '重命名' : 'Rename',
          localizeTitle: false,
        ),
        RecordingAction(
          'export',
          Icons.ios_share_rounded,
          chinese ? '导出' : 'Export',
          description: chinese
              ? '导出 Markdown 笔记或书本备份 ZIP'
              : 'Export as Markdown or Book backup ZIP',
          localizeTitle: false,
          localizeDescription: false,
        ),
        RecordingAction(
          'star',
          book.starred ? Icons.star_rounded : Icons.star_border_rounded,
          book.starred ? AppText.removeFromFavorites : AppText.addToFavorites,
          localizeTitle: true,
        ),
        const RecordingAction(
          'move',
          Icons.drive_file_move_outlined,
          AppText.moveTo,
          localizeTitle: true,
        ),
        RecordingAction(
          'trash',
          Icons.delete_outline_rounded,
          chinese ? '删除' : 'Delete',
          description: chinese
              ? '移至回收站，可随时恢复'
              : 'Move Book and its Notes to Trash',
          destructive: true,
          localizeTitle: false,
          localizeDescription: false,
        ),
      ],
    );
    if (action == 'rename' && mounted) {
      await _promptRenameBook(book);
    }
    if (action == 'export' && mounted) {
      await _promptExportBook(book);
    }
    if (action == 'star') await library.toggleBookStar(book);
    if (action == 'move' && mounted) {
      final target = await pickBook(
        context,
        repo: library.repo,
        initial: book.parent,
        movingBook: book.name,
      );
      if (target != null) await _moveItem(LibraryItem.book(book), target);
    }
    if (action == 'trash') {
      final ok = await _confirm(
        'Move Book "${book.name}" and its Notes to Trash?',
      );
      if (ok) await library.trashNotebook(book.name);
    }
  }

  Future<void> _menuAction(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      _toast('Action failed: $e. Original content is retained.');
    }
  }

  Future<void> _moveItem(LibraryItem item, String parent) async {
    final oldParent = libraryParent(item.path);
    final newPath = await library.moveItem(item, parent);
    if (!mounted || newPath == item.path) return;
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final targetDisplay = parent.isEmpty
        ? (item.isBook
              ? uiLabel(context, 'Books')
              : (chinese ? '速记' : 'Quick Notes'))
        : parent.replaceAll('/', ' - ');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: UiText('Moved to $targetDisplay'),
        action: SnackBarAction(
          label: uiLabel(context, AppText.undo),
          onPressed: () async {
            try {
              if (item.isBook) {
                await library.repo.moveNotebook(newPath, oldParent);
              } else {
                await library.repo.moveEntry(newPath, oldParent);
              }
              await library.refresh();
            } catch (e) {
              _toast('Undo failed: $e');
            }
          },
        ),
      ),
    );
  }

  Future<void> _search() async {
    final text = await _ask(
      context,
      AppText.search,
      'Title or content',
      initial: library.query,
    );
    if (text == null) return;
    if (text.trim().isEmpty) return library.showAll();
    library.query = text.trim();
    library.notebook = null;
    await library.refresh();
  }

  Future<void> _openSettings() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => SettingsPage(host: widget.host)),
    );
    await library.refresh();
  }

  Future<bool> _confirm(String text) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const UiText(AppText.confirm),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const UiText(AppText.moveToTrash),
          ),
        ],
      ),
    );
    return result == true;
  }

  void _toast(String text, {bool localize = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: localize
            ? UiText(
                text
                    .replaceFirst('StateError: ', '')
                    .replaceFirst('Bad state: ', ''),
              )
            : Text(
                text
                    .replaceFirst('StateError: ', '')
                    .replaceFirst('Bad state: ', ''),
              ),
      ),
    );
  }
}

Future<String?> _ask(
  BuildContext context,
  String title,
  String label, {
  String initial = '',
}) {
  final controller = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: UiText(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: InputDecoration(labelText: uiLabel(context, label)),
        onSubmitted: (value) => Navigator.pop(context, value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const UiText(AppText.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, controller.text),
          child: const UiText(AppText.search),
        ),
      ],
    ),
  );
}
