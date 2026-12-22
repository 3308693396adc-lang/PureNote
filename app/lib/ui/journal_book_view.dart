import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../markdown/markdown_codec.dart';
import '../mindmap/mindmap_models.dart';
import '../model/library_item.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import '../vault/library_tree.dart';
import '../vault/vault_fs.dart';
import '../vault/vault_repository.dart';
import 'components.dart';
import 'desktop_library.dart';

DateTime _cleanJournalDate(DateTime time) {
  final local = time.toLocal();
  if (time.millisecondsSinceEpoch <= 86400000 || local.year <= 1970) {
    return DateTime.now();
  }
  return local;
}

String journalMonthKey(DateTime time) {
  final local = _cleanJournalDate(time);
  return '${local.year}-${local.month.toString().padLeft(2, '0')}';
}

String formatJournalMonthHeading(
  DateTime time, {
  required bool chinese,
}) {
  final local = _cleanJournalDate(time);
  if (chinese) {
    return '${local.year}年${local.month}月';
  }
  const months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];
  return '${months[local.month - 1]} ${local.year}';
}

String formatJournalFooterDate(
  DateTime time, {
  required bool chinese,
  DateTime? now,
}) {
  final local = _cleanJournalDate(time);
  final ref = (now ?? DateTime.now()).toLocal();
  if (chinese) {
    const weekdays = ['星期一', '星期二', '星期三', '星期四', '星期五', '星期六', '星期日'];
    final weekday = weekdays[local.weekday - 1];
    if (local.year == ref.year) {
      return '${local.month}月${local.day}日 $weekday';
    }
    return '${local.year}年${local.month}月${local.day}日 $weekday';
  }
  const weekdays = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  const shortMonths = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  final weekday = weekdays[local.weekday - 1];
  final month = shortMonths[local.month - 1];
  if (local.year == ref.year) {
    return '$weekday, $month ${local.day}';
  }
  return '$weekday, $month ${local.day}, ${local.year}';
}

/// Lightweight bounded in-memory LRU cache for journal card cover thumbnails.
class _JournalCoverCache {
  static const _maxEntries = 36;
  static final _bytes = <String, Uint8List?>{};

  static Uint8List? get(String key) {
    if (!_bytes.containsKey(key)) return null;
    final value = _bytes.remove(key);
    _bytes[key] = value;
    return value;
  }

  static bool contains(String key) => _bytes.containsKey(key);

  static void put(String key, Uint8List? value) {
    _bytes.remove(key);
    _bytes[key] = value;
    while (_bytes.length > _maxEntries) {
      _bytes.remove(_bytes.keys.first);
    }
  }
}

class _JournalCoverPreview extends StatefulWidget {
  const _JournalCoverPreview({
    required this.fs,
    required this.relativePath,
    required this.cacheKey,
    this.thumbnailFallback,
  });

  final VaultFs fs;
  final String relativePath;
  final String cacheKey;
  final Widget? thumbnailFallback;

  @override
  State<_JournalCoverPreview> createState() => _JournalCoverPreviewState();
}

class _JournalCoverPreviewState extends State<_JournalCoverPreview> {
  Uint8List? _bytes;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _JournalCoverPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cacheKey != widget.cacheKey ||
        oldWidget.relativePath != widget.relativePath) {
      _load();
    }
  }

  Future<void> _load() async {
    if (_JournalCoverCache.contains(widget.cacheKey)) {
      final cached = _JournalCoverCache.get(widget.cacheKey);
      if (mounted) {
        setState(() {
          _bytes = cached;
          _loaded = true;
        });
      }
      return;
    }
    try {
      if (!await widget.fs.exists(widget.relativePath)) {
        _JournalCoverCache.put(widget.cacheKey, null);
        if (mounted) setState(() => _loaded = true);
        return;
      }
      final raw = await widget.fs.readBytes(widget.relativePath);
      final data = raw.isEmpty ? null : Uint8List.fromList(raw);
      _JournalCoverCache.put(widget.cacheKey, data);
      if (mounted) {
        setState(() {
          _bytes = data;
          _loaded = true;
        });
      }
    } catch (_) {
      _JournalCoverCache.put(widget.cacheKey, null);
      if (mounted) setState(() => _loaded = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final fallback = widget.thumbnailFallback;
    if (!_loaded || _bytes == null || _bytes!.isEmpty) {
      return fallback ?? const SizedBox.shrink();
    }
    if (fallback != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(9),
        child: Image.memory(
          _bytes!,
          width: 40,
          height: 40,
          cacheWidth: 120,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => fallback,
        ),
      );
    }
    final paper = PaperPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Container(
          height: 176,
          width: double.infinity,
          color: paper.subtleFill,
          child: Image.memory(
            _bytes!,
            fit: BoxFit.cover,
            cacheWidth: 960,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          ),
        ),
      ),
    );
  }
}

/// Apple Journal inspired masthead rendered at the top of an opened Book.
class JournalBookHeader extends StatelessWidget {
  const JournalBookHeader({
    super.key,
    required this.bookPath,
    required this.noteCount,
    required this.subBookCount,
    required this.mindMapCount,
    required this.starred,
    required this.chinese,
    required this.isMobile,
    this.desktopLeading,
    this.desktopTrailing,
    this.compactDesktop = false,
    this.onNavigateParent,
  });

  final String bookPath;
  final int noteCount;
  final int subBookCount;
  final int mindMapCount;
  final bool starred;
  final bool chinese;
  final bool isMobile;
  final Widget? desktopLeading;
  final Widget? desktopTrailing;
  final bool compactDesktop;
  final VoidCallback? onNavigateParent;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final title = libraryName(bookPath);
    final parent = libraryParent(bookPath);

    if (compactDesktop) {
      final total = noteCount + subBookCount + mindMapCount;
      final summary = desktopBookCounts(
        notes: noteCount,
        books: subBookCount,
        maps: mindMapCount,
        chinese: chinese,
      );
      return Padding(
        key: const ValueKey('journal-book-header'),
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) => Row(
                  children: [
                    Flexible(child: desktopLeading ?? Text(title)),
                    if (starred)
                      Icon(
                        Icons.bookmark_rounded,
                        size: 16,
                        color: paper.amberGlow,
                      ),
                    if (total > 0 && box.maxWidth >= 260)
                      Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: Tooltip(
                          message: summary.join(' · '),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: paper.countBadgeFill,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              summary.length == 1 && box.maxWidth >= 380
                                  ? summary.single
                                  : (chinese ? '$total 项' : '$total items'),
                              style: EditorialStyle.tabular(
                                TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: paper.inkMuted,
                                  height: 1.15,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            ?desktopTrailing,
          ],
        ),
      );
    }

    final stats = <String>[
      if (noteCount > 0) chinese ? '$noteCount 篇记录' : '$noteCount entries',
      if (subBookCount > 0)
        chinese ? '$subBookCount 个子书本' : '$subBookCount sub-books',
      if (mindMapCount > 0) chinese ? '$mindMapCount 份脑图' : '$mindMapCount maps',
      if (noteCount == 0 && subBookCount == 0 && mindMapCount == 0)
        chinese ? '开始写下第一篇手记' : 'Start your first journal entry',
    ].join(' · ');

    return Padding(
      key: const ValueKey('journal-book-header'),
      padding: EdgeInsets.fromLTRB(
        isMobile ? 4 : 4,
        isMobile ? 2 : 6,
        isMobile ? 4 : 4,
        isMobile ? 14 : 18,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!isMobile &&
              (desktopLeading != null || desktopTrailing != null)) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (desktopLeading != null)
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: desktopLeading!,
                    ),
                  )
                else
                  const Spacer(),
                if (desktopLeading != null && desktopTrailing != null)
                  const SizedBox(width: 8),
                ?desktopTrailing,
              ],
            ),
            const SizedBox(height: 16),
          ],
          if (isMobile && parent.isNotEmpty) ...[
            Align(
              alignment: Alignment.centerLeft,
              child: GestureDetector(
                onTap: onNavigateParent,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        parent.replaceAll('/', ' › '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: paper.inkMuted,
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 14,
                        color: paper.inkSubtle,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: isMobile ? 28 : 30,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.65,
                    height: 1.18,
                    color: paper.ink,
                  ),
                ),
              ),
              if (starred) ...[
                const SizedBox(width: 10),
                Icon(
                  Icons.bookmark_rounded,
                  size: 20,
                  color: paper.amberGlow,
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          Text(
            stats,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: EditorialStyle.tabular(
              TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: paper.inkMuted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One desktop row keeps the date and document actions beside the excerpt.
class DesktopJournalRow extends StatelessWidget {
  const DesktopJournalRow({
    super.key,
    required this.item,
    required this.fs,
    required this.chinese,
    required this.isLast,
    required this.onTap,
    required this.onMenu,
    required this.onToggleStar,
    this.bookDetails,
  });

  final LibraryItem item;
  final VaultFs fs;
  final bool chinese;
  final bool isLast;
  final VoidCallback onTap;
  final VoidCallback onMenu;
  final VoidCallback? onToggleStar;
  final ({Widget cover, String summary})? bookDetails;

  String _description() {
    if (bookDetails case final book?) return book.summary;
    if (item.mindMap case final doc?) {
      return chinese
          ? '思维导图 · ${doc.nodeCount} 个节点'
          : 'Mind map · ${doc.nodeCount} ${doc.nodeCount == 1 ? "node" : "nodes"}';
    }
    final entry = item.entry!;
    final preview = stripMarkdownForPreview(entry.preview).trim();
    final title = entry.title.trim();
    // The index may include a note's first Markdown heading in its excerpt.
    if (title.isNotEmpty && preview.startsWith(title)) {
      final rest = preview.substring(title.length);
      if (rest.isEmpty || rest.trimLeft() != rest) return rest.trimLeft();
    }
    if (preview.isNotEmpty) return preview;
    return switch (entry.kind) {
      EntryKind.pdf => 'PDF',
      EntryKind.docx => 'Word',
      EntryKind.text => 'TXT',
      EntryKind.image => chinese ? '图片' : 'Image',
      _ => '',
    };
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final entry = item.entry;
    final title = item.title.isEmpty
        ? uiLabel(context, AppText.untitled)
        : item.title;
    final starred =
        item.book?.starred ?? entry?.starred ?? item.mindMap!.starred;
    final date = formatJournalFooterDate(item.modified, chinese: chinese);
    final cover = entry?.coverImage;
    final icon = bookDetails?.cover ?? DesktopDocumentIcon(kind: entry?.kind);
    final menuLabel = item.isBook
        ? 'Book actions: ${item.path}'
        : (entry == null ? 'Mind Map Actions' : 'Note actions: $title');
    return RepaintBoundary(
      child: CloudGlassRowTile(
        title: title,
        subtitle: _description(),
        hoverRadius: 16,
        useThemeHoverTint: true,
        padding: item.isBook
            ? const EdgeInsets.fromLTRB(20, 8, 12, 8)
            : const EdgeInsets.fromLTRB(16, 11, 12, 11),
        leading: cover == null || cover.isEmpty
            ? icon
            : _JournalCoverPreview(
                fs: fs,
                relativePath: cover,
                cacheKey:
                    '${identityHashCode(fs)}:$cover:${item.modified.millisecondsSinceEpoch}',
                thumbnailFallback: icon,
              ),
        showDivider: !isLast,
        showChevron: false,
        trailing: Tooltip(
          message: date,
          child: Text(
            MediaQuery.sizeOf(context).width < 760
                ? MaterialLocalizations.of(context)
                      .formatShortMonthDay(_cleanJournalDate(item.modified))
                : date,
            style: EditorialStyle.tabular(
              TextStyle(fontSize: 12, color: paper.inkMuted),
            ),
          ),
        ),
        menu: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (onToggleStar != null)
              _JournalCardActionIcon(
                key: ValueKey('journal-star-${item.path}'),
                icon: starred
                    ? Icons.bookmark_rounded
                    : Icons.bookmark_border_rounded,
                color: starred ? paper.amberGlow : paper.inkMuted,
                tooltip: uiLabel(
                  context,
                  starred ? AppText.removeFromFavorites : AppText.addToFavorites,
                ),
                spring: true,
                onTap: onToggleStar!,
              ),
            _JournalCardActionIcon(
              key: ValueKey(
                item.isBook
                    ? 'book-menu-${item.path}'
                    : 'journal-menu-${item.path}',
              ),
              icon: Icons.more_horiz_rounded,
              color: paper.inkMuted,
              tooltip: uiLabel(context, menuLabel),
              spring: true,
              onTap: onMenu,
            ),
          ],
        ),
        onTap: onTap,
        onLongPress: onMenu,
        onSecondaryTapDown: (_) => onMenu(),
      ),
    );
  }
}

/// Apple Journal style month/year section heading above journal entry cards.
class JournalMonthHeader extends StatelessWidget {
  const JournalMonthHeader({
    super.key,
    required this.label,
    this.isFirst = false,
  });

  final String label;
  final bool isFirst;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(4, isFirst ? 4 : 14, 4, 10),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.1,
          color: paper.inkMuted,
        ),
      ),
    );
  }
}

/// Apple Journal style standalone entry card with optional cover photo, rich
/// multi-line excerpt, hairline footer divider, full weekday date, quick
/// bookmark toggle, and crisp overflow menu trigger.
class JournalEntryCard extends StatefulWidget {
  const JournalEntryCard({
    super.key,
    required this.entry,
    required this.fs,
    required this.chinese,
    required this.onTap,
    required this.onToggleStar,
    required this.onMenu,
    this.monthHeading,
    this.isFirstInSection = false,
  });

  final EntryInfo entry;
  final VaultFs fs;
  final bool chinese;
  final VoidCallback onTap;
  final VoidCallback onToggleStar;
  final VoidCallback onMenu;
  final String? monthHeading;
  final bool isFirstInSection;

  @override
  State<JournalEntryCard> createState() => _JournalEntryCardState();
}

class _JournalEntryCardState extends State<JournalEntryCard> {
  bool _hovered = false;

  String? _kindBadgeLabel() {
    return switch (widget.entry.kind) {
      EntryKind.pdf => 'PDF',
      EntryKind.docx => 'Word',
      EntryKind.text => 'TXT',
      EntryKind.image => widget.chinese ? '图片' : 'Photo',
      _ => null,
    };
  }

  String _emptyHintForNonMarkdown() {
    return switch (widget.entry.kind) {
      EntryKind.pdf => widget.chinese ? '点击阅读 PDF 文档与标注' : 'Tap to read PDF & annotations',
      EntryKind.docx => widget.chinese ? '点击查看或编辑 Word 文档' : 'Tap to view or edit Word document',
      EntryKind.text => widget.chinese ? '纯文本文件' : 'Plain text document',
      _ => '',
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final entry = widget.entry;

    final title = entry.title.isEmpty
        ? uiLabel(context, AppText.untitled)
        : entry.title;
    final cleanPreview = stripMarkdownForPreview(entry.preview);
    final fallbackHint =
        cleanPreview.isEmpty && entry.coverImage == null
            ? _emptyHintForNonMarkdown()
            : '';
    final excerpt = cleanPreview.isNotEmpty ? cleanPreview : fallbackHint;
    final kindBadge = _kindBadgeLabel();
    final footerDate = formatJournalFooterDate(
      entry.modified,
      chinese: widget.chinese,
    );

    final borderColor = _hovered
        ? paper.glassBorderHover
        : paper.glassBorder;
    final shape = squircleShape(
      22,
      side: BorderSide(color: borderColor, width: 1.0),
    );
    final cardColor = dark ? paper.surface : Colors.white;
    final shadows = dark
        ? [
            BoxShadow(
              color: Colors.black.withValues(alpha: _hovered ? 0.44 : 0.32),
              blurRadius: _hovered ? 22 : 16,
              offset: Offset(0, _hovered ? 8 : 5),
            ),
          ]
        : [
            BoxShadow(
              color: const Color(0x082B3B6B),
              blurRadius: 5,
              offset: const Offset(0, 1.5),
            ),
            BoxShadow(
              color: Color.fromRGBO(43, 59, 107, _hovered ? 0.11 : 0.065),
              blurRadius: _hovered ? 26 : 20,
              offset: Offset(0, _hovered ? 10 : 7),
            ),
          ];

    final card = Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: SpringPressScale(
        pressedScale: 0.986,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onLongPress: widget.onMenu,
            onSecondaryTapDown: (_) => widget.onMenu(),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              decoration: ShapeDecoration(
                shape: shape,
                color: cardColor,
                shadows: shadows,
              ),
              child: ClipPath(
                clipper: ShapeBorderClipper(shape: shape),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (entry.coverImage != null &&
                        entry.coverImage!.isNotEmpty)
                      _JournalCoverPreview(
                        fs: widget.fs,
                        relativePath: entry.coverImage!,
                        cacheKey:
                            '${identityHashCode(widget.fs)}:${entry.coverImage!}:${entry.modified.millisecondsSinceEpoch}',
                      ),
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        20,
                        entry.coverImage != null ? 15 : 19,
                        20,
                        15,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (kindBadge != null) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: dark ? paper.subtleFill : paper.mistIce,
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: paper.hairline,
                                  width: 0.8,
                                ),
                              ),
                              child: Text(
                                kindBadge,
                                style: TextStyle(
                                  fontSize: 10.8,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.2,
                                  color: paper.inkMuted,
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                          ],
                          Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 17.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                              height: 1.32,
                              color: paper.ink,
                            ),
                          ),
                          if (excerpt.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Text(
                              excerpt,
                              maxLines: 4,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14.3,
                                fontWeight: FontWeight.w400,
                                height: 1.62,
                                color: paper.inkMuted,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 10, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              footerDate,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: EditorialStyle.tabular(
                                TextStyle(
                                  fontSize: 12.2,
                                  fontWeight: FontWeight.w500,
                                  color: paper.inkSubtle,
                                ),
                              ),
                            ),
                          ),
                          if (entry.kind == EntryKind.markdown)
                            _JournalCardActionIcon(
                              key: ValueKey(
                                'journal-star-${entry.relativePath}',
                              ),
                              icon: entry.starred
                                  ? Icons.bookmark_rounded
                                  : Icons.bookmark_border_rounded,
                              color: entry.starred
                                  ? paper.amberGlow
                                  : paper.inkSubtle,
                              tooltip: uiLabel(
                                context,
                                entry.starred
                                    ? AppText.removeFromFavorites
                                    : AppText.addToFavorites,
                              ),
                              onTap: widget.onToggleStar,
                            ),
                          _JournalCardActionIcon(
                            key: ValueKey('journal-menu-${entry.relativePath}'),
                            icon: Icons.more_horiz_rounded,
                            color: paper.inkSubtle,
                            tooltip: uiLabel(context, 'Note actions: $title'),
                            onTap: widget.onMenu,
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

    if (widget.monthHeading == null) return card;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        JournalMonthHeader(
          label: widget.monthHeading!,
          isFirst: widget.isFirstInSection,
        ),
        card,
      ],
    );
  }
}

/// Compact Apple Journal styled sub-book card inside a Book.
class JournalSubBookCard extends StatefulWidget {
  const JournalSubBookCard({
    super.key,
    required this.book,
    required this.subtitle,
    required this.chinese,
    required this.onTap,
    required this.onMenu,
  });

  final NotebookInfo book;
  final String subtitle;
  final bool chinese;
  final VoidCallback onTap;
  final VoidCallback onMenu;

  @override
  State<JournalSubBookCard> createState() => _JournalSubBookCardState();
}

class _JournalSubBookCardState extends State<JournalSubBookCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final shape = squircleShape(
      18,
      side: BorderSide(
        color: _hovered ? paper.glassBorderHover : paper.glassBorder,
        width: 1.0,
      ),
    );
    final fill = dark
        ? paper.elevated
        : Color.lerp(paper.mistIce, Colors.white, 0.52)!;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: SpringPressScale(
        pressedScale: 0.988,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onLongPress: widget.onMenu,
            onSecondaryTapDown: (_) => widget.onMenu(),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              curve: Curves.easeOutCubic,
              decoration: ShapeDecoration(
                shape: shape,
                color: fill,
                shadows: dark
                    ? null
                    : const [
                        BoxShadow(
                          color: Color(0x082B3B6B),
                          blurRadius: 12,
                          offset: Offset(0, 4),
                        ),
                      ],
              ),
              padding: const EdgeInsets.fromLTRB(18, 14, 10, 14),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: dark
                                    ? paper.subtleFill
                                    : Colors.white.withValues(alpha: 0.92),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: paper.hairline,
                                  width: 0.8,
                                ),
                              ),
                              child: Text(
                                widget.chinese ? '子书本' : 'Sub-Book',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: paper.inkMuted,
                                ),
                              ),
                            ),
                            if (widget.book.starred) ...[
                              const SizedBox(width: 6),
                              Icon(
                                Icons.bookmark_rounded,
                                size: 14,
                                color: paper.amberGlow,
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          widget.book.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.25,
                            color: paper.ink,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          widget.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: EditorialStyle.tabular(
                            TextStyle(fontSize: 12.2, color: paper.inkMuted),
                          ),
                        ),
                      ],
                    ),
                  ),
                  _JournalCardActionIcon(
                    key: ValueKey('book-menu-${widget.book.name}'),
                    icon: Icons.more_horiz_rounded,
                    color: paper.inkSubtle,
                    tooltip: uiLabel(
                      context,
                      'Book actions: ${widget.book.name}',
                    ),
                    onTap: widget.onMenu,
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 19,
                    color: paper.inkSubtle,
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

/// Apple Journal style standalone card for Mind Maps attached to a Book.
class JournalMindMapCard extends StatefulWidget {
  const JournalMindMapCard({
    super.key,
    required this.doc,
    required this.chinese,
    required this.onTap,
    required this.onToggleStar,
    required this.onMenu,
  });

  final MindMapDocument doc;
  final bool chinese;
  final VoidCallback onTap;
  final VoidCallback onToggleStar;
  final VoidCallback onMenu;

  @override
  State<JournalMindMapCard> createState() => _JournalMindMapCardState();
}

class _JournalMindMapCardState extends State<JournalMindMapCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final doc = widget.doc;
    final updatedTime =
        DateTime.tryParse(doc.updatedAt)?.toLocal() ?? DateTime.now();
    final footerDate = formatJournalFooterDate(
      updatedTime,
      chinese: widget.chinese,
    );
    final nodeLabel = widget.chinese
        ? '${doc.nodeCount} 个节点'
        : '${doc.nodeCount} nodes';

    final shape = squircleShape(
      22,
      side: BorderSide(
        color: _hovered ? paper.glassBorderHover : paper.glassBorder,
        width: 1.0,
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: SpringPressScale(
        pressedScale: 0.986,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            key: ValueKey('mindmap-card-${doc.id}'),
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onLongPress: widget.onMenu,
            onSecondaryTapDown: (_) => widget.onMenu(),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              decoration: ShapeDecoration(
                shape: shape,
                color: dark ? paper.surface : Colors.white,
                shadows: dark
                    ? [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.32),
                          blurRadius: 16,
                          offset: const Offset(0, 5),
                        ),
                      ]
                    : [
                        const BoxShadow(
                          color: Color(0x082B3B6B),
                          blurRadius: 5,
                          offset: Offset(0, 1.5),
                        ),
                        BoxShadow(
                          color: Color.fromRGBO(
                            43,
                            59,
                            107,
                            _hovered ? 0.11 : 0.065,
                          ),
                          blurRadius: _hovered ? 26 : 20,
                          offset: Offset(0, _hovered ? 10 : 7),
                        ),
                      ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 18, 20, 15),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8.5,
                                vertical: 3.5,
                              ),
                              decoration: BoxDecoration(
                                color: dark
                                    ? paper.subtleFill
                                    : paper.mistLavender,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.account_tree_outlined,
                                    size: 12.5,
                                    color: scheme.primary,
                                  ),
                                  const SizedBox(width: 4.5),
                                  Text(
                                    widget.chinese ? '思维导图' : 'Mind Map',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: scheme.primary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              nodeLabel,
                              style: EditorialStyle.tabular(
                                TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  color: paper.inkSubtle,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          doc.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 17.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                            height: 1.32,
                            color: paper.ink,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 10, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            footerDate,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: EditorialStyle.tabular(
                              TextStyle(
                                fontSize: 12.2,
                                fontWeight: FontWeight.w500,
                                color: paper.inkSubtle,
                              ),
                            ),
                          ),
                        ),
                        _JournalCardActionIcon(
                          icon: doc.starred
                              ? Icons.bookmark_rounded
                              : Icons.bookmark_border_rounded,
                          color: doc.starred
                              ? paper.amberGlow
                              : paper.inkSubtle,
                          tooltip: uiLabel(
                            context,
                            doc.starred
                                ? AppText.removeFromFavorites
                                : AppText.addToFavorites,
                          ),
                          onTap: widget.onToggleStar,
                        ),
                        _JournalCardActionIcon(
                          icon: Icons.more_horiz_rounded,
                          color: paper.inkSubtle,
                          tooltip: uiLabel(context, 'Mind Map Actions'),
                          onTap: widget.onMenu,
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

class _JournalCardActionIcon extends StatelessWidget {
  const _JournalCardActionIcon({
    super.key,
    required this.icon,
    required this.color,
    required this.tooltip,
    required this.onTap,
    this.spring = false,
  });

  final IconData icon;
  final Color color;
  final String tooltip;
  final VoidCallback onTap;
  final bool spring;

  @override
  Widget build(BuildContext context) {
    Widget button = Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: SizedBox(
          width: 34,
          height: 32,
          child: Center(child: Icon(icon, size: 18.5, color: color)),
        ),
      ),
    );
    if (spring) {
      button = SpringPressScale(pressedScale: 0.88, child: button);
    }
    return Tooltip(message: tooltip, child: button);
  }
}
