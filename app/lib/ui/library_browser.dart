import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../model/library_item.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import '../vault/library_tree.dart';
import 'book_navigation.dart';
import 'components.dart';

class _IndexedItem {
  const _IndexedItem(this.index, this.item);
  final int index;
  final LibraryItem item;
}

sealed class _BrowserRow {
  const _BrowserRow();
}

class _MastheadRow extends _BrowserRow {
  const _MastheadRow(this.child);
  final Widget child;
}

class _HeadingRow extends _BrowserRow {
  const _HeadingRow();
}

class _SectionBannerRow extends _BrowserRow {
  const _SectionBannerRow({
    required this.title,
    required this.count,
    required this.icon,
    this.trailing,
  });
  final String title;
  final int count;
  final IconData icon;
  final Widget? trailing;
}

class _EmptyRow extends _BrowserRow {
  const _EmptyRow();
}

class _FooterRow extends _BrowserRow {
  const _FooterRow(this.child);
  final Widget child;
}

class _GridChunkRow extends _BrowserRow {
  const _GridChunkRow({
    required this.cells,
    required this.columns,
    required this.includeTailSlot,
    required this.tailSlotIndex,
    this.tailSlotKey,
  });
  final List<_IndexedItem> cells;
  final int columns;
  final bool includeTailSlot;
  final int tailSlotIndex;
  final String? tailSlotKey;
}

class LibraryBrowser extends StatefulWidget {
  const LibraryBrowser({
    super.key,
    required this.items,
    required this.parent,
    required this.viewKey,
    required this.heading,
    required this.cardBuilder,
    required this.onInsert,
    required this.onMove,
    required this.onNavigate,
    required this.manual,
    required this.empty,
    this.onSort,
    this.columns = 1,
    this.masthead,
    this.splitBooksAndNotes = false,
    this.bookColumns = 2,
    this.noteColumns = 2,
    this.columnSpacing = 12.0,
    this.rowSpacing = 8.0,
    this.sectionTrailing,
    this.maxCanvasWidth,
    this.padding,
    this.onItemLongPressMenu,
    this.shrinkWrap = false,
    this.indexedCardBuilder,
    this.indexedItemBuilder,
    this.feedbackCardBuilder,
    this.feedbackWrapInSurface = false,
    this.footer,
    this.suppressEmpty = false,
    this.initialScrollOffsetForView,
    this.onScrollOffsetChanged,
  });

  final List<LibraryItem> items;
  final String parent, viewKey, heading;
  final Widget Function(LibraryItem) cardBuilder;
  final Widget Function(LibraryItem item, bool isLast)? indexedCardBuilder;
  final Widget Function(int index, LibraryItem item, bool isLast)?
      indexedItemBuilder;
  final Widget Function(LibraryItem item)? feedbackCardBuilder;
  final bool feedbackWrapInSurface;
  final Future<void> Function(LibraryItem, String, int) onInsert;
  final Future<void> Function(LibraryItem, String) onMove;
  final ValueChanged<String> onNavigate;
  final bool manual;
  final Widget empty;
  final ValueChanged<String>? onSort;
  final int columns;
  final Widget? masthead;
  final Widget? footer;
  final bool suppressEmpty;
  final bool shrinkWrap;
  final bool splitBooksAndNotes;
  final int bookColumns;
  final int noteColumns;
  final double columnSpacing;
  final double rowSpacing;
  final Widget? sectionTrailing;
  final double? maxCanvasWidth;
  final EdgeInsetsGeometry? padding;
  final ValueChanged<LibraryItem>? onItemLongPressMenu;
  final double? Function(String viewKey)? initialScrollOffsetForView;
  final void Function(String viewKey, double offset)? onScrollOffsetChanged;

  @override
  State<LibraryBrowser> createState() => _LibraryBrowserState();
}

class _LibraryBrowserState extends State<LibraryBrowser>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  final _controllers = <String, ScrollController>{};
  final _pendingPersistOffsets = <String, double>{};
  final _restoredKeys = <String>{};
  Timer? _scrollPersistTimer;
  LibraryItem? _drag;
  String? _hover;
  Timer? _hoverTimer;
  int? _pointer;
  Offset? _cursor;
  double _dragDistance = 0;
  late final Ticker _ticker;
  late final AnimationController _navigation;
  late final Animation<Offset> _entryOffset;
  Duration _lastTick = Duration.zero;

  ScrollController get _scroll {
    final key = widget.viewKey;
    final existing = _controllers[key];
    if (existing != null) return existing;
    final initial = widget.initialScrollOffsetForView?.call(key);
    final validInitial =
        initial != null && initial.isFinite && initial > 0.5 ? initial : 0.0;
    final controller = ScrollController(initialScrollOffset: validInitial);
    controller.addListener(() {
      if (!controller.hasClients) return;
      final offset = controller.offset;
      if (!offset.isFinite || offset < 0) return;
      _pendingPersistOffsets[key] = offset;
      _scrollPersistTimer?.cancel();
      _scrollPersistTimer = Timer(const Duration(milliseconds: 450), () {
        _flushPendingScrollOffsets();
      });
    });
    _controllers[key] = controller;
    if (validInitial > 0.5 && _restoredKeys.add(key)) {
      _clampRestoredOffset(controller, validInitial);
    }
    return controller;
  }

  void _clampRestoredOffset(
    ScrollController controller,
    double desired, {
    int attemptsLeft = 3,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!controller.hasClients) {
        if (attemptsLeft > 1) {
          _clampRestoredOffset(
            controller,
            desired,
            attemptsLeft: attemptsLeft - 1,
          );
        }
        return;
      }
      final maxExtent = controller.position.maxScrollExtent;
      final clamped = desired.clamp(0.0, maxExtent);
      if ((controller.offset - clamped).abs() > 1.0) {
        controller.jumpTo(clamped);
      }
    });
  }

  void _flushPendingScrollOffsets() {
    _scrollPersistTimer?.cancel();
    final callback = widget.onScrollOffsetChanged;
    if (callback == null || _pendingPersistOffsets.isEmpty) return;
    final entries = Map<String, double>.from(_pendingPersistOffsets);
    _pendingPersistOffsets.clear();
    entries.forEach(callback);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ticker = createTicker(_tick);
    _navigation = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      value: 1,
    );
    _entryOffset = Tween<Offset>(
      begin: const Offset(0, 0.018),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(parent: _navigation, curve: LiquidCurves.springSettle),
    );
  }

  @override
  void didUpdateWidget(LibraryBrowser old) {
    super.didUpdateWidget(old);
    if (old.viewKey != widget.viewKey && _drag == null) {
      // The desktop workspace already moves the page. A second motion here
      // also slid the grid when the sidebar changed its column count.
      if (MediaQuery.disableAnimationsOf(context) || _desktop) {
        _navigation.value = 1;
      } else {
        _navigation.forward(from: 0);
      }
    }
  }

  bool get _desktop => switch (Theme.of(context).platform) {
    TargetPlatform.windows ||
    TargetPlatform.linux ||
    TargetPlatform.macOS => true,
    _ => false,
  };

  void _tick(Duration elapsed) {
    final dt = (elapsed - _lastTick).inMicroseconds / 1000000;
    _lastTick = elapsed;
    if (_cursor == null || !_scroll.hasClients) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    final y = box.globalToLocal(_cursor!).dy, height = box.size.height;
    final speed = y < 120
        ? -700 * ((120 - y) / 120).clamp(0, 1)
        : y > height - 100
        ? 700 * ((y - height + 100) / 100).clamp(0, 1)
        : 0;
    if (speed != 0) {
      final p = _scroll.position;
      final next = (p.pixels + speed * dt.clamp(0, .05)).clamp(
        p.minScrollExtent,
        p.maxScrollExtent,
      );
      if ((next - p.pixels).abs() > 0.1) {
        _hoverTimer?.cancel();
        if (_hover != null && mounted) {
          setState(() => _hover = null);
        }
        _scroll.jumpTo(next);
      }
    }
  }

  void _start(LibraryItem item) {
    HapticFeedback.selectionClick();
    _dragDistance = 0;
    setState(() => _drag = item);
    _lastTick = Duration.zero;
    _ticker.start();
  }

  void _finish() {
    _hoverTimer?.cancel();
    _ticker.stop();
    if (mounted) {
      setState(() {
        _drag = null;
        _hover = null;
        _cursor = null;
      });
    }
  }

  bool _allowed(LibraryItem item, String target) =>
      !item.isBook ||
      (target != item.path && !target.startsWith('${item.path}/'));

  void _hoverAt(String target) {
    if (_hover == target) return;
    _hoverTimer?.cancel();
    setState(() => _hover = target);
    _hoverTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted && _drag != null && _hover == target) {
        widget.onNavigate(target);
        setState(() => _hover = null);
      }
    });
  }

  Future<void> _perform(Future<void> Function() action) async {
    _finish();
    try {
      await action();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: UiText(
              'Action failed: $e. Original content is retained.',
            ),
          ),
        );
      }
    }
  }

  Widget _containerTarget(
    String path,
    Widget child, {
    bool navigateOnHover = true,
  }) {
    final paper = PaperPalette.of(context);
    return DragTarget<LibraryItem>(
      onWillAcceptWithDetails: (d) =>
          _allowed(d.data, path) && libraryParent(d.data.path) != path,
      onMove: (d) {
        _cursor = d.offset;
        if (navigateOnHover) _hoverAt(path);
      },
      onLeave: (_) {
        if (_hover == path) {
          _hoverTimer?.cancel();
          if (mounted) setState(() => _hover = null);
        }
      },
      onAcceptWithDetails: (d) => _perform(() => widget.onMove(d.data, path)),
      builder: (_, candidate, _) => AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(RecordingStyle.cardRadius),
          color: _drag != null && candidate.isNotEmpty
              ? paper.accentSoft
              : paper.accentSoft.withValues(alpha: 0.0),
        ),
        child: child,
      ),
    );
  }

  Widget _edgeTarget(int index, bool after, bool grid) {
    return DragTarget<LibraryItem>(
      hitTestBehavior: HitTestBehavior.opaque,
      onWillAcceptWithDetails: (d) => _allowed(d.data, widget.parent),
      onMove: (d) => _hoverTimer?.cancel(),
      onAcceptWithDetails: (d) =>
          _perform(() => widget.onInsert(d.data, widget.parent, index)),
      builder: (context, candidates, _) {
        final line = BorderSide(color: Theme.of(context).colorScheme.primary, width: 3);
        return DecoratedBox(
          decoration: BoxDecoration(
            border: candidates.isEmpty ? null : Border(
              top: !grid && !after ? line : BorderSide.none,
              bottom: !grid && after ? line : BorderSide.none,
              left: grid && !after ? line : BorderSide.none,
              right: grid && after ? line : BorderSide.none,
            ),
          ),
        );
      },
    );
  }

  Widget _slot(int index, {String? keyName}) {
    final scheme = Theme.of(context).colorScheme;
    return DragTarget<LibraryItem>(
      onWillAcceptWithDetails: (d) => _allowed(d.data, widget.parent),
      onMove: (d) {
        _cursor = d.offset;
        _hoverTimer?.cancel();
      },
      onAcceptWithDetails: (d) =>
          _perform(() => widget.onInsert(d.data, widget.parent, index)),
      builder: (_, candidate, _) => AnimatedContainer(
        key: ValueKey(keyName ?? 'insert-$index'),
        duration: const Duration(milliseconds: 120),
        height: _drag == null ? 0 : 18,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Container(
          height: candidate.isNotEmpty ? 3.0 : 1.5,
          decoration: BoxDecoration(
            color: candidate.isNotEmpty
                ? scheme.primary
                : scheme.primary.withValues(alpha: 0.0),
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
    );
  }

  Widget _draggable(
    LibraryItem item,
    Widget child,
    WidgetBuilder feedbackBuilder, {
    required bool mouse,
  }) {
    // Maps are companion documents, never pass them to file move targets.
    if (item.mindMap != null) return child;
    final isDraggingThis = _drag?.path == item.path;
    return _MeasuredLibraryDraggable(
      item: item,
      mouse: mouse,
      isDraggingThis: isDraggingThis,
      feedbackBuilder: feedbackBuilder,
      wrapFeedbackInSurface: widget.feedbackWrapInSurface,
      onStart: () => _start(item),
      onUpdate: (details) {
        if (!mouse) {
          _dragDistance += details.delta.distance;
        }
        _cursor = details.globalPosition;
      },
      onEnd: (details) {
        final stationaryLongPress =
            !mouse && !details.wasAccepted && _dragDistance < 10;
        _finish();
        if (stationaryLongPress && mounted) {
          widget.onItemLongPressMenu?.call(item);
        }
      },
      onCancel: _finish,
      child: child,
    );
  }

  ({int length, _BrowserRow Function(int) at}) _buildRows() {
    final rows = <_BrowserRow>[];
    if (widget.masthead != null) {
      rows.add(_MastheadRow(widget.masthead!));
    }
    if (widget.heading.isNotEmpty || widget.onSort != null) {
      rows.add(const _HeadingRow());
    }
    if (widget.items.isEmpty) {
      if (!widget.suppressEmpty && widget.footer == null) {
        rows.add(const _EmptyRow());
      }
      if (widget.footer != null) {
        rows.add(_FooterRow(widget.footer!));
      }
      return (length: rows.length, at: rows.elementAt);
    }

    if (widget.splitBooksAndNotes) {
      final books = <_IndexedItem>[];
      final notes = <_IndexedItem>[];
      for (var idx = 0; idx < widget.items.length; idx++) {
        final item = widget.items[idx];
        if (item.isBook) {
          books.add(_IndexedItem(idx, item));
        } else {
          notes.add(_IndexedItem(idx, item));
        }
      }
      var trailingPlaced = false;
      if (books.isNotEmpty) {
        if (widget.sectionTrailing != null && notes.isEmpty) {
          rows.add(
            _SectionBannerRow(
              title: 'Books',
              count: books.length,
              icon: Icons.folder_outlined,
              trailing: widget.sectionTrailing,
            ),
          );
          trailingPlaced = true;
        }
        final cols = widget.bookColumns.clamp(1, 6);
        final booksTailIndex = notes.isEmpty
            ? widget.items.length
            : books.last.index + 1;
        final booksTailKey = notes.isEmpty ? null : 'insert-books-tail';
        for (var start = 0; start < books.length; start += cols) {
          final end = (start + cols).clamp(0, books.length);
          rows.add(
            _GridChunkRow(
              cells: books.sublist(start, end),
              columns: cols,
              includeTailSlot: end == books.length,
              tailSlotIndex: booksTailIndex,
              tailSlotKey: booksTailKey,
            ),
          );
        }
      }
      if (notes.isNotEmpty) {
        rows.add(
          _SectionBannerRow(
            title: 'Stationery Notes',
            count: notes.length,
            icon: Icons.description_outlined,
            trailing: trailingPlaced ? null : widget.sectionTrailing,
          ),
        );
        final cols = widget.noteColumns.clamp(1, 4);
        for (var start = 0; start < notes.length; start += cols) {
          final end = (start + cols).clamp(0, notes.length);
          rows.add(
            _GridChunkRow(
              cells: notes.sublist(start, end),
              columns: cols,
              includeTailSlot: end == notes.length,
              tailSlotIndex: widget.items.length,
            ),
          );
        }
      }
      if (widget.footer != null) {
        rows.add(_FooterRow(widget.footer!));
      }
      return (length: rows.length, at: rows.elementAt);
    }

    // Let ListView request the visible cells. The common shelf path previously
    // allocated a row, list and index wrapper for every document on each build.
    final items = widget.items;
    final footer = widget.footer;
    final cols = widget.columns.clamp(1, 6);
    final chunks = (items.length + cols - 1) ~/ cols;
    _BrowserRow rowAt(int index) {
      if (index < rows.length) return rows[index];
      final start = (index - rows.length) * cols;
      if (start >= items.length) return _FooterRow(footer!);
      final end = math.min(start + cols, items.length);
      return _GridChunkRow(
        cells: [
          for (var idx = start; idx < end; idx++) _IndexedItem(idx, items[idx]),
        ],
        columns: cols,
        includeTailSlot: end == items.length,
        tailSlotIndex: items.length,
      );
    }

    return (length: rows.length + chunks + (footer == null ? 0 : 1), at: rowAt);
  }

  Widget _buildInteractiveItem(
    _IndexedItem entry, {
    required bool desktop,
    required bool inMultiColumn,
    required PaperPalette paper,
  }) {
    final item = entry.item;
    final isLast =
        entry.index == widget.items.length - 1 && widget.footer == null;
    Widget card = widget.indexedItemBuilder != null
        ? widget.indexedItemBuilder!(entry.index, item, isLast)
        : widget.indexedCardBuilder != null
        ? widget.indexedCardBuilder!(item, isLast)
        : widget.cardBuilder(item);
    Widget buildFeedbackWidget(BuildContext _) => widget.feedbackCardBuilder != null
        ? widget.feedbackCardBuilder!(item)
        : widget.indexedItemBuilder != null
        ? widget.indexedItemBuilder!(entry.index, item, true)
        : widget.indexedCardBuilder != null
        ? widget.indexedCardBuilder!(item, true)
        : widget.cardBuilder(item);
    if (item.isBook) {
      final target = _containerTarget(item.path, card);
      card = Stack(
        fit: StackFit.passthrough,
        children: [
          target,
          if (widget.manual && _drag != null && _drag!.path != item.path)
            for (final after in [false, true])
              Positioned.fill(
                child: Align(
                  alignment: inMultiColumn
                      ? (after ? Alignment.centerRight : Alignment.centerLeft)
                      : (after ? Alignment.bottomCenter : Alignment.topCenter),
                  child: FractionallySizedBox(
                    widthFactor: inMultiColumn ? .30 : 1,
                    heightFactor: inMultiColumn ? 1 : .30,
                    child: _edgeTarget(entry.index + (after ? 1 : 0), after, inMultiColumn),
                  ),
                ),
              ),
        ],
      );
    }
    // The shelf shares its gesture surface with pull-to-refresh. Standalone
    // browsers without a hold menu retain their immediate mouse drag handle.
    if (desktop && widget.onItemLongPressMenu == null) {
      card = _draggable(item, card, buildFeedbackWidget, mouse: true);
    } else {
      card = _draggable(item, card, buildFeedbackWidget, mouse: false);
    }
    return Column(
      key: ValueKey(item.path),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.manual) _slot(entry.index),
        card,
      ],
    );
  }

  Widget _wrapCanvasWidth(Widget child) {
    final maxW = widget.maxCanvasWidth;
    if (maxW == null) return child;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxW),
        child: SizedBox(width: double.infinity, child: child),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _flushPendingScrollOffsets();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _flushPendingScrollOffsets();
    _scrollPersistTimer?.cancel();
    _hoverTimer?.cancel();
    _ticker.dispose();
    _navigation.dispose();
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final desktop = _desktop;
    final paper = PaperPalette.of(context);
    final rows = _buildRows();

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_pointer != null) {
            GestureBinding.instance.cancelPointer(_pointer!);
          }
          _finish();
        },
      },
      child: Listener(
        onPointerDown: (e) => _pointer = e.pointer,
        onPointerMove: (e) => _cursor = e.position,
        child: Column(
          mainAxisSize: widget.shrinkWrap ? MainAxisSize.min : MainAxisSize.max,
          children: [
            if (_drag != null)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Row(
                  children: [
                    for (final p in bookAncestors(widget.parent))
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: _containerTarget(
                          p,
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: paper.elevated,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  p.isEmpty
                                      ? Icons.home_outlined
                                      : Icons.folder_open_rounded,
                                  size: 16,
                                  color: paper.inkMuted,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  p.isEmpty
                                      ? uiLabel(context, 'Move to Vault Root')
                                      : libraryName(p),
                                  style: Theme.of(context).textTheme.labelMedium,
                                ),
                              ],
                            ),
                          ),
                          navigateOnHover: true,
                        ),
                      ),
                  ],
                ),
              ),
            Flexible(
              key: const ValueKey('library-browser-scroll-host'),
              fit: widget.shrinkWrap ? FlexFit.loose : FlexFit.tight,
              child: SlideTransition(
                position: _entryOffset,
                child: ListView.builder(
                  key: PageStorageKey(widget.viewKey),
                  controller: _scroll,
                  shrinkWrap: widget.shrinkWrap,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding:
                      widget.padding ??
                      (widget.shrinkWrap
                          ? EdgeInsets.zero
                          : const EdgeInsets.fromLTRB(16, 10, 16, 112)),
                  itemCount: rows.length,
                  itemBuilder: (context, i) {
                    final row = rows.at(i);
                    return _wrapCanvasWidth(switch (row) {
                      _MastheadRow(:final child) => child,
                      _FooterRow(:final child) => child,
                      _HeadingRow() => Padding(
                        padding: const EdgeInsets.fromLTRB(4, 2, 4, 12),
                        child: Row(
                          children: [
                            if (widget.heading.isEmpty)
                              const Spacer()
                            else
                              Expanded(
                                child: Text(
                                  widget.heading,
                                  style: Theme.of(context).textTheme.titleLarge
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                ),
                              ),
                            if (widget.onSort != null)
                              PopupMenuButton<String>(
                                tooltip: uiLabel(context, AppText.sort),
                                icon: Icon(
                                  Icons.sort_rounded,
                                  color: paper.inkMuted,
                                ),
                                onSelected: widget.onSort,
                                itemBuilder: (_) => const [
                                  PopupMenuItem(
                                    value: 'manual',
                                    child: UiText('Manual Order'),
                                  ),
                                  PopupMenuItem(
                                    value: 'name',
                                    child: UiText(AppText.name),
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ),
                      _SectionBannerRow(
                        :final title,
                        :final count,
                        :final icon,
                        :final trailing,
                      ) =>
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: PaperSectionHeader(
                                  title: title,
                                  icon: icon,
                                  padding: EdgeInsets.zero,
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: paper.subtleFill,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  '$count',
                                  style: EditorialStyle.tabular(
                                    TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: paper.inkMuted,
                                    ),
                                  ),
                                ),
                              ),
                              if (trailing != null) ...[
                                const SizedBox(width: 8),
                                trailing,
                              ],
                            ],
                          ),
                        ),
                      _EmptyRow() => _containerTarget(
                        widget.parent,
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 36,
                          ),
                          child: _drag == null
                              ? widget.empty
                              : const Center(
                                  child: UiText('Drop into This Book'),
                                ),
                        ),
                        navigateOnHover: false,
                      ),
                      _GridChunkRow(
                        :final cells,
                        :final columns,
                        :final includeTailSlot,
                        :final tailSlotIndex,
                        :final tailSlotKey,
                      ) =>
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (columns <= 1)
                              RepaintBoundary(
                                child: _buildInteractiveItem(
                                  cells.single,
                                  desktop: desktop,
                                  inMultiColumn: false,
                                  paper: paper,
                                ),
                              )
                            else
                              Padding(
                                padding: EdgeInsets.only(
                                  bottom: widget.rowSpacing,
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    for (var slot = 0; slot < columns; slot++) ...[
                                      if (slot > 0)
                                        SizedBox(width: widget.columnSpacing),
                                      Expanded(
                                        child: slot >= cells.length
                                            ? const SizedBox.shrink()
                                            : RepaintBoundary(
                                                child: _buildInteractiveItem(
                                                  cells[slot],
                                                  desktop: desktop,
                                                  inMultiColumn: true,
                                                  paper: paper,
                                                ),
                                              ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            if (widget.manual && includeTailSlot)
                              _slot(tailSlotIndex, keyName: tailSlotKey),
                          ],
                        ),
                    });
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Wraps a library list row or grid card so its drag feedback faithfully
/// preserves the original rendered width, height, rounded corners and
/// multi-line layout instead of collapsing into a narrow single-line pill.
class _MeasuredLibraryDraggable extends StatefulWidget {
  const _MeasuredLibraryDraggable({
    required this.item,
    required this.mouse,
    required this.isDraggingThis,
    required this.feedbackBuilder,
    required this.wrapFeedbackInSurface,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
    required this.onCancel,
    required this.child,
  });

  final LibraryItem item;
  final bool mouse;
  final bool isDraggingThis;
  final WidgetBuilder feedbackBuilder;
  final bool wrapFeedbackInSurface;
  final VoidCallback onStart;
  final DragUpdateCallback onUpdate;
  final DragEndCallback onEnd;
  final VoidCallback onCancel;
  final Widget child;

  @override
  State<_MeasuredLibraryDraggable> createState() =>
      _MeasuredLibraryDraggableState();
}

class _MeasuredLibraryDraggableState extends State<_MeasuredLibraryDraggable> {
  final GlobalKey _measureKey = GlobalKey();
  Size? _measuredSize;

  Size? _captureSize() {
    final renderBox =
        _measureKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox != null && renderBox.hasSize && !renderBox.size.isEmpty) {
      _measuredSize = renderBox.size;
    }
    return _measuredSize;
  }

  Widget _buildFeedback(BuildContext context, double slotWidth) {
    final paper = PaperPalette.of(context);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final liveSize = _captureSize();
    final rawWidth = liveSize?.width ??
        (slotWidth.isFinite && slotWidth > 0 ? slotWidth : screenWidth - 32);
    final maxWidth = math.max(120.0, screenWidth - 16.0);
    final targetWidth = rawWidth.clamp(120.0, maxWidth);
    final minHeight = widget.wrapFeedbackInSurface && liveSize != null
        ? math.max(0.0, liveSize.height - 1.0)
        : 0.0;
    final feedbackContent = widget.feedbackBuilder(context);

    final Widget body = widget.wrapFeedbackInSurface
        ? DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [paper.surfaceCardTop, paper.surfaceCardBottom],
              ),
              border: Border.all(color: paper.refractBottomColor, width: 1.0),
              boxShadow: paper.floatingShadows,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: feedbackContent,
            ),
          )
        : feedbackContent;

    return Material(
      type: MaterialType.transparency,
      child: IgnorePointer(
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(begin: 1.0, end: 1.02),
          duration: const Duration(milliseconds: 140),
          curve: LiquidCurves.springSettle,
          builder: (context, scale, child) => Transform.scale(
            scale: scale,
            alignment: Alignment.center,
            child: child,
          ),
          child: SizedBox(
            key: ValueKey('library-drag-feedback-${widget.item.path}'),
            width: targetWidth,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: minHeight),
              child: body,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final slotWidth = constraints.maxWidth;
        final feedback = Builder(
          builder: (feedbackCtx) => _buildFeedback(feedbackCtx, slotWidth),
        );
        final measuredChild = KeyedSubtree(
          key: _measureKey,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 120),
            opacity: widget.isDraggingThis
                ? (widget.mouse ? 0.36 : 0.32)
                : 1.0,
            child: widget.child,
          ),
        );

        if (widget.mouse) {
          return Draggable<LibraryItem>(
            data: widget.item,
            maxSimultaneousDrags: 1,
            feedback: feedback,
            onDragStarted: () {
              _captureSize();
              widget.onStart();
            },
            onDragUpdate: widget.onUpdate,
            onDragEnd: widget.onEnd,
            onDraggableCanceled: (_, _) => widget.onCancel(),
            child: measuredChild,
          );
        }

        return LongPressDraggable<LibraryItem>(
          data: widget.item,
          maxSimultaneousDrags: 1,
          delay: const Duration(milliseconds: 350),
          feedback: feedback,
          hapticFeedbackOnStart: false,
          onDragStarted: () {
            _captureSize();
            widget.onStart();
          },
          onDragUpdate: widget.onUpdate,
          onDragEnd: widget.onEnd,
          onDraggableCanceled: (_, _) => widget.onCancel(),
          child: measuredChild,
        );
      },
    );
  }
}
