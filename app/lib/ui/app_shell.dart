import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import '../model/library_item.dart';
import '../services/app_update_service.dart';
import '../state/app_host.dart';
import '../state/library_controller.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import '../vault/library_tree.dart';
import 'ai_panel.dart';
import 'components.dart';
import 'desktop_workspace.dart';
import 'home_page.dart';
import 'page_backdrop.dart';
import 'pure_focus_sheet.dart';
import 'settings_page.dart';

/// Keeps the library mounted while the assistant is open. The desktop library
/// owns its window bar; mobile and the assistant use the shared top bar.
class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.library, required this.host});

  final LibraryController library;
  final AppHost host;

  @override
  State<AppShell> createState() => AppShellState();
}

class AppShellState extends State<AppShell> with TickerProviderStateMixin {
  final _homeKey = GlobalKey<HomePageState>();
  final _aiKey = GlobalKey<AiPanelState>();
  late final AnimationController _pageTransitionController;
  late final Animation<double> _pageFadeAnimation;

  var _index = 0;
  var _assistantMounted = false;
  var _searchDialogOpen = false;
  Timer? _updateCheckTimer;

  @override
  void initState() {
    super.initState();
    _pageTransitionController = AnimationController.unbounded(
      vsync: this,
      value: 1.0,
    );
    _pageFadeAnimation = _ClampedPageFadeAnimation(_pageTransitionController);
    if (kReleaseMode &&
        AppUpdateService.shouldAutoCheck(widget.host.settings)) {
      _updateCheckTimer = Timer(const Duration(seconds: 3), () {
        unawaited(_runSilentUpdateCheck());
      });
    }
  }

  Future<void> _runSilentUpdateCheck() async {
    final settings = widget.host.settings;
    if (!mounted || !AppUpdateService.shouldAutoCheck(settings)) return;
    settings.lastUpdateCheckMs = DateTime.now().millisecondsSinceEpoch;
    try {
      await settings.save();
    } catch (_) {}
    try {
      final info = await AppUpdateService().checkLatest();
      if (!mounted || info == null) return;
      if (settings.skippedUpdateVersion == info.version) return;
      await showAppUpdateDialog(
        context,
        info: info,
        settings: settings,
        onSettingsChanged: widget.host.onSettingsChanged,
      );
    } catch (_) {
      // Silent automatic checks never interrupt users on network failures.
    }
  }

  @override
  void dispose() {
    _updateCheckTimer?.cancel();
    _pageTransitionController.dispose();
    super.dispose();
  }

  void _selectSection(int next) {
    final changed = _index != next;
    if (!changed) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _index = next;
      if (next == 1) _assistantMounted = true;
    });
    if (MediaQuery.disableAnimationsOf(context)) {
      _pageTransitionController.value = 1.0;
      return;
    }
    _pageTransitionController.value = 0.0;
    _pageTransitionController.animateWith(
      SpringSimulation(LiquidSpring.gentle, 0.0, 1.0, 0.4),
    );
  }

  void showRecords() => _selectSection(0);

  void showAssistant() => _selectSection(1);

  Future<void> openGlobalSearch() => _openSearchOverlay(context);

  void _onAiHeaderChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _openSearchOverlay(BuildContext context) async {
    if (_searchDialogOpen || !mounted) return;
    _searchDialogOpen = true;
    final library = widget.library;
    final chinese = Localizations.localeOf(context).languageCode == 'zh';

    try {
      await showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: chinese ? '关闭搜索' : 'Close search',
        barrierColor: const Color(0xFF0F172A).withValues(alpha: 0.16),
        transitionDuration: const Duration(milliseconds: 240),
        pageBuilder: (dialogCtx, _, _) => _GlobalSearchModal(
          initialQuery: library.query,
          chinese: chinese,
          onApply: (clean) async {
            library.query = clean;
            await library.refresh();
            if (mounted) showRecords();
          },
        ),
        transitionBuilder: (ctx, anim, _, child) {
          final curved = CurvedAnimation(
            parent: anim,
            curve: LiquidCurves.springSettle,
            reverseCurve: Curves.easeInCubic,
          );
          final opacity = CurvedAnimation(
            parent: anim,
            curve: const Interval(0.0, 0.72, curve: Curves.easeOut),
          );
          return FadeTransition(
            opacity: opacity,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, -0.04),
                end: Offset.zero,
              ).animate(curved),
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
                child: child,
              ),
            ),
          );
        },
      );
    } finally {
      _searchDialogOpen = false;
    }
  }

  Future<void> _openSettings(BuildContext context) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => SettingsPage(host: widget.host)),
    );
    await widget.library.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final overlayStyle = recordingSystemOverlayStyle(theme.brightness);

    return PopScope(
      canPop: _index == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _index != 0) {
          showRecords();
        }
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
              _openSearchOverlay(context),
          const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
              _openSearchOverlay(context),
          const SingleActivator(LogicalKeyboardKey.escape): () {
            if (_index != 0) showRecords();
          },
        },
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final isMobile = width < 768;
            final desktop = DesktopWorkspace.supported(context, width);

            final pages = FadeTransition(
              opacity: _pageFadeAnimation,
              child: AnimatedBuilder(
                animation: _pageTransitionController,
                builder: (context, child) {
                  final t = _pageTransitionController.value;
                  final settled = (t - 1.0).abs() < 0.001;
                  final scale = settled
                      ? 1.0
                      : (0.978 + 0.022 * t).clamp(0.96, 1.012);
                  final dy = settled ? 0.0 : (1.0 - t).clamp(-0.08, 1.0) * 8.0;
                  return Transform.translate(
                    offset: Offset(0, dy),
                    child: Transform.scale(scale: scale, child: child),
                  );
                },
                child: IndexedStack(
                  index: _index,
                  sizing: StackFit.expand,
                  children: [
                    RepaintBoundary(
                      child: HomePage(
                        key: _homeKey,
                        library: widget.library,
                        host: widget.host,
                        embeddedInStudioShell: true,
                        shellIsMobile: !desktop && isMobile,
                        desktopActions: desktop
                            ? (
                                search: openGlobalSearch,
                                assistant: showAssistant,
                              )
                            : null,
                      ),
                    ),
                    _assistantMounted
                        ? RepaintBoundary(
                            child: AiPanel(
                              key: _aiKey,
                              host: widget.host,
                              onClose: showRecords,
                              embeddedInStudioShell: true,
                              shellIsMobile: isMobile,
                              onHeaderStateChanged: _onAiHeaderChanged,
                            ),
                          )
                        : const SizedBox.shrink(),
                  ],
                ),
              ),
            );

            return AnnotatedRegion<SystemUiOverlayStyle>(
              value: overlayStyle,
              child: Theme(
                data: theme.copyWith(
                  snackBarTheme: theme.snackBarTheme.copyWith(
                    insetPadding: EdgeInsets.fromLTRB(
                      16,
                      12,
                      16,
                      keyboard ? 16 : safeBottom + 16,
                    ),
                  ),
                ),
                child: Scaffold(
                  resizeToAvoidBottomInset: true,
                  backgroundColor: theme.scaffoldBackgroundColor,
                  body: PageBackdrop(
                    settings: widget.host.settings,
                    slot: _index == 1 ? 'assistant' : 'records',
                    child: SafeArea(
                      bottom: false,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (!desktop || _index == 1)
                            _buildUnifiedTopBar(
                              context,
                              paper: paper,
                              chinese: chinese,
                              width: width,
                              isMobile: isMobile,
                            ),
                          Expanded(child: pages),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildUnifiedTopBar(
    BuildContext context, {
    required PaperPalette paper,
    required bool chinese,
    required double width,
    required bool isMobile,
  }) {
    final library = widget.library;
    final scheme = Theme.of(context).colorScheme;
    final tight = width < 360;
    final btnSize = tight ? 34.0 : 38.0;
    final horizontalPad = isMobile ? (tight ? 12.0 : 16.0) : 24.0;

    return ListenableBuilder(
      listenable: library,
      builder: (context, _) {
        final hasQuery = library.query.trim().isNotEmpty;
        final hideForRecordsSubpage =
            isMobile && _index == 0 && (library.notebook != null || hasQuery);
        if (hideForRecordsSubpage) {
          return const SizedBox.shrink();
        }

        if (_index == 1) {
          final aiState = _aiKey.currentState;
          final scopeLabel =
              aiState?.scopeTitle(context) ??
              (chinese ? '普通对话' : 'General Chat');
          final canPickScope = aiState?.canChooseScope ?? false;
          final canNewChat = aiState?.canStartNewChat ?? true;
          final hasTurns = aiState?.hasTurns ?? false;
          final wideAi = width >= 680;
          final historyOpen =
              wideAi && (aiState?.isHistoryDrawerOpenForWidth(width) ?? false);

          return SizedBox(
            height: 54,
            child: Stack(
              fit: StackFit.expand,
              children: [
                const Positioned.fill(child: DesktopTitleBarDragRegion()),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: horizontalPad),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      CloudGlassIconButton(
                        key: const ValueKey('ai-back-btn'),
                        icon: Icons.arrow_back_ios_new_rounded,
                        size: btnSize,
                        iconSize: 17.5,
                        glassSurface: true,
                        tooltip: chinese ? '返回' : 'Back',
                        onTap: showRecords,
                      ),
                      if (wideAi) ...[
                        const SizedBox(width: 8),
                        CloudGlassIconButton(
                          key: const ValueKey('ai-history-drawer-toggle'),
                          icon: historyOpen
                              ? Icons.view_sidebar_rounded
                              : Icons.view_sidebar_outlined,
                          size: btnSize,
                          iconSize: 18.5,
                          selected: historyOpen,
                          glassSurface: !historyOpen,
                          tooltip: historyOpen
                              ? (chinese ? '隐藏历史' : 'Hide History')
                              : (chinese ? '显示历史' : 'Show History'),
                          onTap: () => aiState?.toggleHistoryDrawer(width),
                        ),
                      ],
                      const SizedBox(width: 10),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: SpringPressScale(
                            enabled: canPickScope,
                            pressedScale: 0.95,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                boxShadow: paper.waterDropPillShadows,
                              ),
                              child: TextButton.icon(
                                key: const ValueKey('chat-scope-picker'),
                                style: TextButton.styleFrom(
                                  backgroundColor: paper.surfacePillWhiteTop,
                                  foregroundColor: paper.ink,
                                  minimumSize: const Size(0, 35),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 13,
                                    vertical: 6,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(999),
                                    side: BorderSide(
                                      color: paper.refractBottomColor,
                                    ),
                                  ),
                                ),
                                onPressed: canPickScope
                                    ? () => aiState?.openScopePicker()
                                    : null,
                                icon: Icon(
                                  Icons.auto_stories_outlined,
                                  size: 14.5,
                                  color: scheme.primary,
                                ),
                                label: Text(
                                  scopeLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.8,
                                    fontWeight: FontWeight.w600,
                                    color: paper.ink,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      if (!wideAi) ...[
                        CloudGlassIconButton(
                          key: const ValueKey('mobile-ai-history-btn'),
                          icon: Icons.history_rounded,
                          size: btnSize,
                          iconSize: 19,
                          glassSurface: true,
                          tooltip: chinese ? '历史对话' : 'Chat History',
                          onTap: () => aiState?.openHistorySheet(),
                        ),
                        const SizedBox(width: 6),
                      ],
                      CloudGlassIconButton(
                        key: const ValueKey('chat-new-button'),
                        icon: Icons.add_comment_outlined,
                        size: btnSize,
                        iconSize: 19,
                        glassSurface: true,
                        tooltip: chinese ? '新对话' : 'New Chat',
                        onTap: canNewChat
                            ? () => aiState?.startNewChat()
                            : null,
                      ),
                      if (hasTurns || wideAi) ...[
                        const SizedBox(width: 6),
                        CloudGlassIconButton(
                          key: const ValueKey('chat-more-menu'),
                          icon: Icons.more_horiz_rounded,
                          size: btnSize,
                          iconSize: 19,
                          glassSurface: true,
                          tooltip: chinese ? '对话菜单' : 'Chat menu',
                          onTap: () => aiState?.openMobileChatActionsSheet(),
                        ),
                      ],
                      const DesktopWindowControls(),
                    ],
                  ),
                ),
              ],
            ),
          );
        }

        // Pure Home (_index == 0) top bar:
        // Zero sync pills or spinners on Home. On wide desktop screens, the
        // compact floating liquid-glass section island sits cleanly centered
        // in the 54px top bar alongside the Search / AI / Settings triggers.
        final showCenteredDesktopIsland =
            !isMobile && library.notebook == null && !hasQuery;
        final activeSection = switch (library.section) {
          'quick' || 'recent' || 'starred' => library.section,
          _ => 'all',
        };

        Widget wrapTopBarDrop({
          required Key dropKey,
          required bool promptBookForRootNote,
          required Widget child,
        }) {
          return DragTarget<LibraryItem>(
            key: dropKey,
            onWillAcceptWithDetails: (details) {
              final item = details.data;
              if (libraryParent(item.path).isEmpty) {
                return promptBookForRootNote &&
                    !item.isBook &&
                    library.allBooks.isNotEmpty;
              }
              return true;
            },
            onAcceptWithDetails: (details) async {
              await _homeKey.currentState?.handleSectionDrop(
                details.data,
                promptBookForRootNote: promptBookForRootNote,
              );
            },
            builder: (ctx, candidate, _) {
              if (candidate.isEmpty) return child;
              return DecoratedBox(
                decoration: BoxDecoration(
                  color: paper.accentSoft,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: child,
              );
            },
          );
        }

        final actionSize = isMobile ? (tight ? 36.0 : 40.0) : btnSize;
        final actionGap = isMobile ? 4.0 : 8.0;
        final focus = PureFocusTrigger(
          key: const ValueKey('pure-focus-trigger'),
          host: widget.host,
          onTap: () =>
              unawaited(showPureFocusSheet(context, host: widget.host)),
        );
        return SizedBox(
          height: 54,
          child: Stack(
            alignment: Alignment.center,
            children: [
              const Positioned.fill(child: DesktopTitleBarDragRegion()),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: horizontalPad),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (showCenteredDesktopIsland)
                      Align(
                        alignment: width < 1024
                            ? Alignment.centerLeft
                            : Alignment.center,
                        child: PureSectionFloatingIsland(
                          activeSection: activeSection,
                          chinese: chinese,
                          onSectionChanged: (value) {
                            _homeKey.currentState?.notifySectionInteraction();
                            library.setSection(value);
                          },
                          booksWrapper: (ctx, child) => wrapTopBarDrop(
                            dropKey: const ValueKey('sidebar-root-books-drop'),
                            promptBookForRootNote: true,
                            child: child,
                          ),
                          quickWrapper: (ctx, child) => wrapTopBarDrop(
                            dropKey: const ValueKey('section-quick-drop'),
                            promptBookForRootNote: false,
                            child: child,
                          ),
                        ),
                      ),
                    Row(
                      children: [
                        if (showCenteredDesktopIsland)
                          const Spacer()
                        else
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (isMobile &&
                                        !DesktopWindowController
                                            .instance
                                            .isAvailable) ...[
                                      Text(
                                        'PureNote',
                                        key: const ValueKey(
                                          'mobile-workspace-title',
                                        ),
                                        style: TextStyle(
                                          color: paper.ink,
                                          fontSize: 17,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: -.4,
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                    ],
                                    focus,
                                  ],
                                ),
                              ),
                            ),
                          ),
                        CloudGlassIconButton(
                          key: const ValueKey('top-import-btn'),
                          icon: isMobile
                              ? Icons.file_upload_outlined
                              : Icons.add_rounded,
                          size: actionSize,
                          iconSize: 21,
                          glassSurface: !isMobile,
                          tooltip: chinese ? '导入文件' : 'Import Files',
                          onTap: () => _homeKey.currentState?.importFiles(),
                        ),
                        SizedBox(width: actionGap),
                        CloudGlassIconButton(
                          key: const ValueKey('top-search-btn'),
                          icon: Icons.search_rounded,
                          size: actionSize,
                          iconSize: 19.5,
                          selected: hasQuery,
                          glassSurface: !isMobile && !hasQuery,
                          tooltip: chinese ? '搜索' : 'Search',
                          onTap: () => _openSearchOverlay(context),
                        ),
                        SizedBox(width: actionGap),
                        CloudGlassIconButton(
                          key: const ValueKey('nav-assistant'),
                          icon: Icons.auto_awesome_outlined,
                          size: actionSize,
                          iconSize: 19,
                          glassSurface: !isMobile,
                          tooltip: chinese ? 'AI 助手' : 'AI Assistant',
                          onTap: showAssistant,
                        ),
                        SizedBox(width: actionGap),
                        CloudGlassIconButton(
                          key: const ValueKey('top-settings-btn'),
                          icon: Icons.settings_outlined,
                          size: actionSize,
                          iconSize: 19,
                          glassSurface: !isMobile,
                          tooltip: chinese ? '设置' : 'Settings',
                          onTap: () => _openSettings(context),
                        ),
                        DesktopWindowControls(compact: isMobile),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _GlobalSearchModal extends StatefulWidget {
  const _GlobalSearchModal({
    required this.initialQuery,
    required this.chinese,
    required this.onApply,
  });

  final String initialQuery;
  final bool chinese;
  final Future<void> Function(String query) onApply;

  @override
  State<_GlobalSearchModal> createState() => _GlobalSearchModalState();
}

class _GlobalSearchModalState extends State<_GlobalSearchModal> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialQuery);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit(String raw) async {
    await widget.onApply(raw.trim());
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final hasText = _controller.text.trim().isNotEmpty;
    final activeQuery = widget.initialQuery.trim();

    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 68, 16, 16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: GlassSurface(
              radius: 22,
              elevation: 1.5,
              crispSurface: true,
              padding: const EdgeInsets.fromLTRB(16, 12, 14, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.search_rounded,
                        size: 20,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          key: const ValueKey('global-search-input'),
                          controller: _controller,
                          autofocus: true,
                          textInputAction: TextInputAction.search,
                          style: TextStyle(
                            fontSize: 15.5,
                            color: paper.ink,
                            fontWeight: FontWeight.w500,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            filled: false,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 6,
                            ),
                            hintText: widget.chinese
                                ? '搜索书本、笔记与思维导图…'
                                : 'Search books, notes & mind maps...',
                            hintStyle: TextStyle(
                              fontSize: 14.5,
                              color: paper.inkSubtle,
                              fontWeight: FontWeight.w400,
                            ),
                          ),
                          onChanged: (_) => setState(() {}),
                          onSubmitted: _submit,
                        ),
                      ),
                      if (hasText) ...[
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(
                            minWidth: 28,
                            minHeight: 28,
                          ),
                          padding: EdgeInsets.zero,
                          tooltip: widget.chinese ? '清空' : 'Clear',
                          icon: Icon(
                            Icons.close_rounded,
                            size: 16,
                            color: paper.inkSubtle,
                          ),
                          onPressed: () {
                            _controller.clear();
                            setState(() {});
                          },
                        ),
                        const SizedBox(width: 6),
                      ],
                      CloudGlassCapsuleButton(
                        height: 32,
                        primary: true,
                        label: widget.chinese ? '搜索' : 'Search',
                        localizeLabel: false,
                        onTap: () => _submit(_controller.text),
                      ),
                    ],
                  ),
                  if (activeQuery.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            widget.chinese
                                ? '当前筛选："$activeQuery"'
                                : 'Active filter: "$activeQuery"',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: paper.inkMuted,
                            ),
                          ),
                        ),
                        CloudGlassCapsuleButton(
                          key: const ValueKey('global-search-clear-btn'),
                          height: 28,
                          icon: Icons.filter_alt_off_outlined,
                          label: widget.chinese ? '清除搜索' : 'Clear',
                          localizeLabel: false,
                          onTap: () => _submit(''),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ClampedPageFadeAnimation extends Animation<double>
    with AnimationWithParentMixin<double> {
  _ClampedPageFadeAnimation(this.parent);

  @override
  final Animation<double> parent;

  @override
  double get value {
    final t = parent.value;
    if ((t - 1.0).abs() < 0.001) return 1.0;
    return (0.45 + 0.55 * t.clamp(0.0, 1.0)).clamp(0.0, 1.0);
  }
}
