import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../markdown/markdown_codec.dart';
import '../mindmap/mindmap_models.dart';
import '../state/library_controller.dart';
import '../theme/app_theme.dart';
import '../vault/library_tree.dart';
import '../vault/vault_fs.dart';
import '../vault/vault_repository.dart';
import 'visual_identity_picker.dart';

// Match the existing shelf convention: the same path has the same tint on
// every device, independently of local database IDs and manual reordering.
int _coverSeed(NotebookInfo book) =>
    book.name.codeUnits.fold(0, (a, b) => (a * 31 + b) & 0x7fffffff);

Color desktopBookColor(NotebookInfo book) {
  final color = book.appearance.color;
  if (color != null) return Color(color);
  const bindings = [
    Color(0xff5979aa),
    Color(0xffad606d),
    Color(0xff43867e),
    Color(0xff8271af),
    Color(0xffb77947),
    Color(0xff637e52),
  ];
  return bindings[_coverSeed(book) % bindings.length];
}

/// Cleans a note's indexed preview by stripping Markdown syntax and any leading
/// repetition of its own title so cover excerpts read like Apple Journal cards.
String cleanRecentRecordExcerpt(EntryInfo entry) {
  final preview = stripMarkdownForPreview(entry.preview).trim();
  if (preview.isEmpty) return '';
  final title = entry.title.trim();
  if (title.isNotEmpty && preview.startsWith(title)) {
    final rest = preview.substring(title.length);
    if (rest.isEmpty || rest.trimLeft() != rest) {
      return rest.trimLeft();
    }
  }
  return preview;
}

/// Clears cached book-cover thumbnail bytes on system memory pressure.
void clearBookCoverImageCache() => _BookCoverImageCache.clear();

/// Diagnostic accessors for regression tests and memory-budget verification.
@visibleForTesting
int get debugBookCoverImageCacheBytes => _BookCoverImageCache.totalBytes;

@visibleForTesting
int get debugBookCoverImageCacheCount => _BookCoverImageCache.entryCount;

@visibleForTesting
void debugPutBookCoverImageCache(String key, Uint8List? value) =>
    _BookCoverImageCache.put(key, value);

/// Bounded in-memory LRU cache for recent-record cover photos so 120Hz shelf
/// scrolling never re-reads image files from disk while enforcing a strict
/// byte budget (24 MB) so high-resolution photos never bloat RAM (PN-BUG-040).
class _BookCoverImageCache {
  static const _maxEntries = 48;
  static const _maxTotalBytes = 24 * 1024 * 1024;
  static const _maxSingleEntryBytes = 4 * 1024 * 1024;
  static final _bytes = <String, Uint8List?>{};
  static int _totalBytes = 0;

  static int get totalBytes => _totalBytes;
  static int get entryCount => _bytes.length;

  static bool contains(String key) => _bytes.containsKey(key);

  static Uint8List? get(String key) {
    if (!_bytes.containsKey(key)) return null;
    final value = _bytes.remove(key);
    _bytes[key] = value;
    return value;
  }

  static void put(String key, Uint8List? value) {
    final prev = _bytes.remove(key);
    if (prev != null) {
      _totalBytes -= prev.lengthInBytes;
    }
    if (value != null && value.lengthInBytes > _maxSingleEntryBytes) {
      // Skip pinning oversized raw photo payloads in the in-memory cover cache.
      return;
    }
    _bytes[key] = value;
    if (value != null) {
      _totalBytes += value.lengthInBytes;
    }
    while (_bytes.length > _maxEntries ||
        (_totalBytes > _maxTotalBytes && _bytes.length > 1)) {
      final oldestKey = _bytes.keys.first;
      final evicted = _bytes.remove(oldestKey);
      if (evicted != null) {
        _totalBytes -= evicted.lengthInBytes;
      }
    }
    if (_totalBytes < 0) _totalBytes = 0;
  }

  static void clear() {
    _bytes.clear();
    _totalBytes = 0;
  }
}

/// Reusable async Vault image thumbnail backed by [_BookCoverImageCache].
/// Renders [fallback] seamlessly while loading or if the image is unavailable.
class VaultRecordThumbnail extends StatefulWidget {
  const VaultRecordThumbnail({
    super.key,
    required this.fs,
    required this.relativePath,
    required this.cacheKey,
    required this.cacheWidth,
    required this.fallback,
    this.imageBuilder,
  });

  final VaultFs fs;
  final String relativePath;
  final String cacheKey;
  final int cacheWidth;
  final Widget fallback;
  final Widget Function(BuildContext context, Uint8List bytes)? imageBuilder;

  @override
  State<VaultRecordThumbnail> createState() => _VaultRecordThumbnailState();
}

class _VaultRecordThumbnailState extends State<VaultRecordThumbnail> {
  Uint8List? _bytes;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant VaultRecordThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cacheKey != widget.cacheKey ||
        oldWidget.relativePath != widget.relativePath ||
        oldWidget.fs != widget.fs) {
      _load();
    }
  }

  Future<void> _load() async {
    final key = widget.cacheKey;
    if (_BookCoverImageCache.contains(key)) {
      final cached = _BookCoverImageCache.get(key);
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
        _BookCoverImageCache.put(key, null);
        if (mounted && widget.cacheKey == key) {
          setState(() {
            _bytes = null;
            _loaded = true;
          });
        }
        return;
      }
      final raw = await widget.fs.readBytes(widget.relativePath);
      final data = raw.isEmpty ? null : Uint8List.fromList(raw);
      _BookCoverImageCache.put(key, data);
      if (mounted && widget.cacheKey == key) {
        setState(() {
          _bytes = data;
          _loaded = true;
        });
      }
    } catch (_) {
      _BookCoverImageCache.put(key, null);
      if (mounted && widget.cacheKey == key) {
        setState(() {
          _bytes = null;
          _loaded = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    if (!_loaded || bytes == null || bytes.isEmpty) {
      return widget.fallback;
    }
    if (widget.imageBuilder != null) {
      return widget.imageBuilder!(context, bytes);
    }
    return Image.memory(
      bytes,
      fit: BoxFit.cover,
      cacheWidth: widget.cacheWidth,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => widget.fallback,
    );
  }
}

/// Apple Journal style dynamic book cover driven by the most recently opened
/// (or newest modified) record inside this book or its sub-books.
///
/// Renders a compact 44x44 thumbnail in list view (`title == null`) and a
/// rich journal-card preview in shelf grid view (`title != null`).
class DesktopBookCover extends StatelessWidget {
  const DesktopBookCover({
    super.key,
    required this.book,
    required this.repo,
    this.title,
    this.recentRecord,
    this.chinese = true,
  });

  final NotebookInfo book;
  final VaultRepository repo;
  final String? title;
  final BookRecentRecord? recentRecord;
  final bool chinese;

  @override
  Widget build(BuildContext context) {
    final small = title == null;
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final dark = tokens.isDark;
    final tint = desktopBookColor(book);
    final record = recentRecord;

    if (small) {
      return _buildCompactThumbnail(
        context,
        paper: paper,
        dark: dark,
        tint: tint,
        record: record,
      );
    }
    return _buildJournalShelfCover(
      context,
      paper: paper,
      dark: dark,
      tint: tint,
      record: record,
    );
  }

  Widget _buildCompactThumbnail(
    BuildContext context, {
    required PaperPalette paper,
    required bool dark,
    required Color tint,
    required BookRecentRecord? record,
  }) {
    final tokens = paper.tokens;
    final radius = BorderRadius.circular(12);
    final borderColor = dark
        ? Colors.white.withValues(alpha: 0.10)
        : tokens.borderRgb.withValues(alpha: 0.16);

    Widget wrap(Widget child, {Key? key, List<Color>? gradient}) {
      return RepaintBoundary(
        child: Container(
          key: key,
          width: 44,
          height: 44,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: radius,
            gradient: gradient == null
                ? null
                : LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: gradient,
                  ),
            border: Border.all(color: borderColor, width: 0.8),
            boxShadow: [
              BoxShadow(
                color: (dark ? Colors.black : tokens.shadowRgb).withValues(
                  alpha: dark ? 0.28 : 0.10,
                ),
                blurRadius: 8,
                spreadRadius: -2,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: child,
        ),
      );
    }

    if (record == null) {
      if (book.appearance.cover != null || book.appearance.icon != null) {
        return wrap(
          Center(
            child: IdentityAvatar(
              identity: book.appearance,
              notebook: book.name,
              repo: repo,
              fallback: Icons.auto_stories_outlined,
              size: 44,
            ),
          ),
          key: ValueKey('book-cover-empty-${book.name}'),
        );
      }
      final iconColor = dark
          ? Color.lerp(tint, Colors.white, 0.35)!
          : Color.lerp(tint, paper.ink, 0.20)!;
      return wrap(
        Center(
          child: Icon(Icons.auto_stories_outlined, size: 19, color: iconColor),
        ),
        key: ValueKey('book-cover-empty-${book.name}'),
        gradient: dark
            ? [
                Color.lerp(tokens.surfaceCardTopSolid, tint, 0.22)!,
                Color.lerp(tokens.surfaceCardBottomSolid, tint, 0.10)!,
              ]
            : [
                Color.lerp(Colors.white, tint, 0.08)!,
                Color.lerp(Colors.white, tint, 0.20)!,
              ],
      );
    }

    final map = record.item.mindMap;
    if (map != null) {
      final accent = dark
          ? Color.lerp(const Color(0xff9b7ede), Colors.white, 0.18)!
          : const Color(0xff7957b8);
      return wrap(
        CustomPaint(
          painter: _MiniMindMapThumbPainter(
            accent: accent,
            dark: dark,
            branchCount: math.min(3, math.max(1, map.root.children.length)),
          ),
        ),
        key: ValueKey('book-cover-recent-${book.name}'),
        gradient: dark
            ? [
                Color.lerp(tokens.surfaceCardTopSolid, accent, 0.22)!,
                tokens.surfaceCardBottomSolid,
              ]
            : [
                Color.lerp(Colors.white, accent, 0.06)!,
                Color.lerp(Colors.white, accent, 0.16)!,
              ],
      );
    }

    final entry = record.item.entry!;
    final kindColor = _entryKindAccent(entry.kind, paper: paper, fallback: tint);
    final miniPageFallback = _MiniJournalPageThumb(
      title: entry.title,
      accent: kindColor,
      kind: entry.kind,
      dark: dark,
      ink: paper.ink,
      inkMuted: paper.inkMuted,
    );

    final coverImg = entry.coverImage;
    if (coverImg != null && coverImg.isNotEmpty) {
      return wrap(
        VaultRecordThumbnail(
          fs: repo.fs,
          relativePath: coverImg,
          cacheKey:
              '${identityHashCode(repo.fs)}:$coverImg:${entry.modified.millisecondsSinceEpoch}:sm',
          cacheWidth: 128,
          fallback: miniPageFallback,
        ),
        key: ValueKey('book-cover-recent-${book.name}'),
        gradient: _paperThumbGradient(tokens, kindColor, dark),
      );
    }

    return wrap(
      miniPageFallback,
      key: ValueKey('book-cover-recent-${book.name}'),
      gradient: _paperThumbGradient(tokens, kindColor, dark),
    );
  }

  Widget _buildJournalShelfCover(
    BuildContext context, {
    required PaperPalette paper,
    required bool dark,
    required Color tint,
    required BookRecentRecord? record,
  }) {
    final tokens = paper.tokens;
    final radius = BorderRadius.circular(14);
    final borderColor = dark
        ? Colors.white.withValues(alpha: 0.09)
        : tokens.borderRgb.withValues(alpha: 0.14);

    Widget frame(Widget child, {Key? key, List<Color>? gradient}) {
      return RepaintBoundary(
        child: Container(
          key: key,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: radius,
            gradient: gradient == null
                ? null
                : LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: gradient,
                  ),
            border: Border.all(color: borderColor, width: 0.85),
          ),
          child: child,
        ),
      );
    }

    if (record == null) {
      return frame(
        _buildEmptyJournalPage(context, paper: paper, dark: dark, tint: tint),
        key: ValueKey('book-cover-empty-${book.name}'),
        gradient: dark
            ? [
                Color.lerp(tokens.surfaceElevatedTopSolid, tint, 0.16)!,
                Color.lerp(tokens.surfaceCardBottomSolid, tint, 0.08)!,
              ]
            : [
                Color.lerp(Colors.white, tint, 0.05)!,
                Color.lerp(Colors.white, tint, 0.15)!,
              ],
      );
    }

    final map = record.item.mindMap;
    if (map != null) {
      final accent = dark
          ? Color.lerp(const Color(0xff9b7ede), Colors.white, 0.16)!
          : const Color(0xff7856b8);
      return frame(
        _MindMapJournalCover(
          doc: map,
          bookPath: book.name,
          time: record.time,
          accent: accent,
          dark: dark,
          chinese: chinese,
        ),
        key: ValueKey('book-cover-recent-${book.name}'),
        gradient: dark
            ? [
                Color.lerp(tokens.surfaceElevatedTopSolid, accent, 0.18)!,
                Color.lerp(tokens.surfaceCardBottomSolid, accent, 0.07)!,
              ]
            : [
                Color.lerp(Colors.white, accent, 0.04)!,
                Color.lerp(Colors.white, accent, 0.12)!,
              ],
      );
    }

    final entry = record.item.entry!;
    final kindColor = _entryKindAccent(entry.kind, paper: paper, fallback: tint);
    final paperCover = _NoteJournalCover(
      entry: entry,
      bookPath: book.name,
      time: record.time,
      accent: kindColor,
      dark: dark,
      chinese: chinese,
    );

    final coverImg = entry.coverImage;
    if (coverImg != null && coverImg.isNotEmpty) {
      return frame(
        VaultRecordThumbnail(
          fs: repo.fs,
          relativePath: coverImg,
          cacheKey:
              '${identityHashCode(repo.fs)}:$coverImg:${entry.modified.millisecondsSinceEpoch}:lg',
          cacheWidth: 640,
          fallback: paperCover,
          imageBuilder: (ctx, bytes) => _PhotoJournalCover(
            bytes: bytes,
            entry: entry,
            bookPath: book.name,
            time: record.time,
            chinese: chinese,
            fallback: paperCover,
          ),
        ),
        key: ValueKey('book-cover-recent-${book.name}'),
        gradient: _paperCoverGradient(tokens, kindColor, dark),
      );
    }

    return frame(
      paperCover,
      key: ValueKey('book-cover-recent-${book.name}'),
      gradient: _paperCoverGradient(tokens, kindColor, dark),
    );
  }

  Widget _buildEmptyJournalPage(
    BuildContext context, {
    required PaperPalette paper,
    required bool dark,
    required Color tint,
  }) {
    if (book.appearance.cover != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: IdentityAvatar(
              identity: book.appearance,
              notebook: book.name,
              repo: repo,
              fallback: Icons.auto_stories_outlined,
              size: 96,
            ),
          ),
        ],
      );
    }
    final iconData =
        identityIcons[book.appearance.icon]?.$2 ?? Icons.auto_stories_outlined;
    final fg = dark
        ? Color.lerp(tint, Colors.white, 0.36)!
        : Color.lerp(tint, paper.ink, 0.22)!;

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxHeight < 120;
        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned(
              right: -18,
              top: -18,
              child: IgnorePointer(
                child: Container(
                  width: 92,
                  height: 92,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: tint.withValues(alpha: dark ? 0.14 : 0.11),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: compact ? 34 : 42,
                    height: compact ? 34 : 42,
                    decoration: BoxDecoration(
                      color: tint.withValues(alpha: dark ? 0.22 : 0.12),
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: Icon(
                      iconData,
                      size: compact ? 18 : 21,
                      color: fg,
                    ),
                  ),
                  if (!compact && constraints.maxHeight >= 112) ...[
                    const SizedBox(height: 8),
                    Flexible(
                      child: Text(
                        chinese ? '暂无记录' : 'No entries yet',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: paper.inkMuted,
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
    );
  }
}

Color _entryKindAccent(
  EntryKind kind, {
  required PaperPalette paper,
  required Color fallback,
}) {
  return switch (kind) {
    EntryKind.pdf => paper.cinnabar,
    EntryKind.docx => const Color(0xff416fc7),
    EntryKind.image => paper.jade,
    _ => fallback,
  };
}

List<Color> _paperThumbGradient(
  PureThemeTokens tokens,
  Color accent,
  bool dark,
) {
  if (dark) {
    return [
      Color.lerp(tokens.surfaceElevatedTopSolid, accent, 0.14)!,
      tokens.surfaceCardBottomSolid,
    ];
  }
  return [
    Color.lerp(Colors.white, accent, 0.03)!,
    Color.lerp(Colors.white, accent, 0.10)!,
  ];
}

List<Color> _paperCoverGradient(
  PureThemeTokens tokens,
  Color accent,
  bool dark,
) {
  if (dark) {
    return [
      Color.lerp(tokens.surfaceElevatedTopSolid, accent, 0.12)!,
      Color.lerp(tokens.surfaceCardBottomSolid, accent, 0.05)!,
    ];
  }
  return [
    Color.lerp(Colors.white, accent, 0.025)!,
    Color.lerp(Colors.white, accent, 0.095)!,
  ];
}

String? _subBookBadgeLabel(String rootBookPath, String recordBookPath) {
  final root = normalizeVaultRelative(rootBookPath);
  final rec = normalizeVaultRelative(recordBookPath);
  if (rec.isEmpty || rec == root) return null;
  return libraryName(rec);
}

class _PhotoJournalCover extends StatelessWidget {
  const _PhotoJournalCover({
    required this.bytes,
    required this.entry,
    required this.bookPath,
    required this.time,
    required this.chinese,
    required this.fallback,
  });

  final Uint8List bytes;
  final EntryInfo entry;
  final String bookPath;
  final DateTime time;
  final bool chinese;
  final Widget fallback;

  @override
  Widget build(BuildContext context) {
    final recordTitle = entry.title.isEmpty
        ? uiLabel(context, AppText.untitled)
        : entry.title;
    final subBook = _subBookBadgeLabel(bookPath, entry.notebook);
    final when = formatWhen(time, chinese: chinese);
    final meta = subBook == null ? when : '$subBook · $when';
    final kindLabel = entry.kind == EntryKind.image
        ? (chinese ? '图片' : 'Photo')
        : (chinese ? '笔记' : 'Note');

    return Stack(
      fit: StackFit.expand,
      children: [
        Image.memory(
          bytes,
          fit: BoxFit.cover,
          cacheWidth: 640,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => fallback,
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.28, 0.56, 1.0],
                  colors: [
                    Colors.black.withValues(alpha: 0.42),
                    Colors.black.withValues(alpha: 0.06),
                    Colors.black.withValues(alpha: 0.14),
                    Colors.black.withValues(alpha: 0.78),
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          top: 9,
          left: 10,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.2),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.64),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  entry.kind == EntryKind.image
                      ? Icons.photo_outlined
                      : Icons.auto_stories_rounded,
                  size: 11,
                  color: Colors.white.withValues(alpha: 0.94),
                ),
                const SizedBox(width: 4),
                Text(
                  kindLabel,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: Colors.white.withValues(alpha: 0.94),
                    height: 1.15,
                  ),
                ),
              ],
            ),
          ),
        ),
        Positioned(
          left: 11,
          right: 11,
          bottom: 10,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                recordTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                  color: Colors.white,
                  height: 1.26,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: EditorialStyle.tabular(
                  TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w500,
                    color: Colors.white.withValues(alpha: 0.84),
                    height: 1.2,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _NoteJournalCover extends StatelessWidget {
  const _NoteJournalCover({
    required this.entry,
    required this.bookPath,
    required this.time,
    required this.accent,
    required this.dark,
    required this.chinese,
  });

  final EntryInfo entry;
  final String bookPath;
  final DateTime time;
  final Color accent;
  final bool dark;
  final bool chinese;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final recordTitle = entry.title.isEmpty
        ? uiLabel(context, AppText.untitled)
        : entry.title;
    final excerpt = cleanRecentRecordExcerpt(entry);
    final subBook = _subBookBadgeLabel(bookPath, entry.notebook);
    final when = formatWhen(time, chinese: chinese);

    final (kindLabel, kindIcon) = switch (entry.kind) {
      EntryKind.pdf => ('PDF', Icons.picture_as_pdf_outlined),
      EntryKind.docx => ('Word', Icons.article_outlined),
      EntryKind.text => ('TXT', Icons.notes_rounded),
      EntryKind.image => (chinese ? '图片' : 'Photo', Icons.image_outlined),
      _ => (chinese ? '笔记' : 'Note', Icons.description_outlined),
    };
    final badgeFg = dark
        ? Color.lerp(accent, Colors.white, 0.34)!
        : Color.lerp(accent, paper.ink, 0.16)!;
    final badgeBg = accent.withValues(alpha: dark ? 0.22 : 0.11);

    return LayoutBuilder(
      builder: (context, constraints) {
        final textScale = MediaQuery.textScalerOf(context).scale(12) / 12.0;
        final tight = constraints.maxHeight < 140 * textScale.clamp(1.0, 1.4);
        final excerptLines = tight || textScale > 1.2 ? 2 : 3;

        return Stack(
          fit: StackFit.expand,
          children: [
            // Soft ambient journal corner bloom.
            Positioned(
              right: -24,
              top: -24,
              child: IgnorePointer(
                child: Container(
                  width: 96,
                  height: 96,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: accent.withValues(alpha: dark ? 0.12 : 0.08),
                  ),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                13,
                tight ? 10 : 12,
                13,
                tight ? 9 : 11,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: badgeBg,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(kindIcon, size: 11, color: badgeFg),
                            const SizedBox(width: 3.5),
                            Text(
                              kindLabel,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: badgeFg,
                                height: 1.15,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          when,
                          textAlign: TextAlign.right,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: EditorialStyle.tabular(
                            TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w500,
                              color: paper.inkSubtle,
                              height: 1.2,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: tight ? 7 : 9),
                  Text(
                    recordTitle,
                    maxLines: excerpt.isEmpty ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: tight ? 13.5 : 14.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.25,
                      height: 1.28,
                      color: paper.ink,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Expanded(
                    child: ClipRect(
                      child: LayoutBuilder(
                        builder: (context, bodyBox) {
                          if (bodyBox.maxHeight < 14) {
                            return const SizedBox.shrink();
                          }
                          if (excerpt.isNotEmpty) {
                            return Align(
                              alignment: Alignment.topLeft,
                              child: Text(
                                excerpt,
                                maxLines: excerptLines,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  height: 1.45,
                                  color: paper.inkMuted,
                                ),
                              ),
                            );
                          }
                          return _JournalPaperLinesPlaceholder(
                            accent: accent,
                            dark: dark,
                            availableHeight: bodyBox.maxHeight,
                            caption: switch (entry.kind) {
                              EntryKind.pdf =>
                                chinese ? 'PDF 文档 · 继续阅读' : 'PDF document',
                              EntryKind.docx =>
                                chinese ? 'Word 文档 · 继续编辑' : 'Word document',
                              _ => chinese ? '最近打开的笔记' : 'Recently opened note',
                            },
                            captionColor: paper.inkSubtle,
                          );
                        },
                      ),
                    ),
                  ),
                  if (subBook != null && !tight) ...[
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(
                          Icons.subdirectory_arrow_right_rounded,
                          size: 12,
                          color: paper.inkSubtle,
                        ),
                        const SizedBox(width: 3),
                        Expanded(
                          child: Text(
                            subBook,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w500,
                              color: paper.inkSubtle,
                              height: 1.2,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _JournalPaperLinesPlaceholder extends StatelessWidget {
  const _JournalPaperLinesPlaceholder({
    required this.accent,
    required this.dark,
    required this.availableHeight,
    required this.caption,
    required this.captionColor,
  });

  final Color accent;
  final bool dark;
  final double availableHeight;
  final String caption;
  final Color captionColor;

  @override
  Widget build(BuildContext context) {
    final lineColor = dark
        ? Colors.white.withValues(alpha: 0.08)
        : accent.withValues(alpha: 0.14);
    final captionHeight = MediaQuery.textScalerOf(context).scale(11) * 1.35;
    final showFirstLine = availableHeight >= captionHeight + 13;
    final showSecondLine = availableHeight >= captionHeight + 22;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            caption,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, color: captionColor, height: 1.3),
          ),
        ),
        if (showFirstLine) ...[
          const SizedBox(height: 6),
          FractionallySizedBox(
            widthFactor: 0.88,
            child: Container(
              height: 4,
              decoration: BoxDecoration(
                color: lineColor,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
          ),
        ],
        if (showSecondLine) ...[
          const SizedBox(height: 5),
          FractionallySizedBox(
            widthFactor: 0.62,
            child: Container(
              height: 4,
              decoration: BoxDecoration(
                color: lineColor.withValues(alpha: dark ? 0.05 : 0.09),
                borderRadius: BorderRadius.circular(99),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _MindMapJournalCover extends StatelessWidget {
  const _MindMapJournalCover({
    required this.doc,
    required this.bookPath,
    required this.time,
    required this.accent,
    required this.dark,
    required this.chinese,
  });

  final MindMapDocument doc;
  final String bookPath;
  final DateTime time;
  final Color accent;
  final bool dark;
  final bool chinese;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final when = formatWhen(time, chinese: chinese);
    final subBook = _subBookBadgeLabel(bookPath, doc.bookPath);
    final rootTitle = doc.root.title.trim().isNotEmpty
        ? doc.root.title.trim()
        : doc.title;
    final branches = doc.root.children
        .map((c) => c.title.trim())
        .where((t) => t.isNotEmpty)
        .take(3)
        .toList();
    final nodeLabel = chinese
        ? '${doc.nodeCount} 个节点'
        : '${doc.nodeCount} ${doc.nodeCount == 1 ? 'node' : 'nodes'}';
    final badgeFg = dark
        ? Color.lerp(accent, Colors.white, 0.30)!
        : Color.lerp(accent, paper.ink, 0.12)!;

    return LayoutBuilder(
      builder: (context, constraints) {
        final textScale = MediaQuery.textScalerOf(context).scale(12) / 12.0;
        final tight = constraints.maxHeight < 140 * textScale.clamp(1.0, 1.4);
        final visibleBranches = tight
            ? branches.take(2).toList()
            : branches;

        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned(
              left: -18,
              bottom: -24,
              child: IgnorePointer(
                child: Container(
                  width: 96,
                  height: 96,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: accent.withValues(alpha: dark ? 0.14 : 0.09),
                  ),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                12,
                tight ? 9 : 11,
                12,
                tight ? 8 : 10,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: dark ? 0.24 : 0.12),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.account_tree_outlined,
                              size: 11,
                              color: badgeFg,
                            ),
                            const SizedBox(width: 3.5),
                            Text(
                              chinese ? '脑图' : 'Mind Map',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: badgeFg,
                                height: 1.15,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          when,
                          textAlign: TextAlign.right,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: EditorialStyle.tabular(
                            TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w500,
                              color: paper.inkSubtle,
                              height: 1.2,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: ClipRect(
                      child: visibleBranches.isEmpty
                          ? Center(
                              child: _MindMapRootChip(
                                text: rootTitle,
                                accent: accent,
                                dark: dark,
                                ink: paper.ink,
                              ),
                            )
                          : Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Expanded(
                                  flex: 5,
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: _MindMapRootChip(
                                      text: rootTitle,
                                      accent: accent,
                                      dark: dark,
                                      ink: paper.ink,
                                    ),
                                  ),
                                ),
                                SizedBox(
                                  width: 22,
                                  height: double.infinity,
                                  child: CustomPaint(
                                    painter: _MiniMindMapCurvesPainter(
                                      count: visibleBranches.length,
                                      color: accent.withValues(
                                        alpha: dark ? 0.50 : 0.36,
                                      ),
                                    ),
                                  ),
                                ),
                                Expanded(
                                  flex: 6,
                                  child: Column(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceEvenly,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      for (final branch in visibleBranches)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 7,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            color: dark
                                                ? tokens.surfaceCardTopSolid
                                                    .withValues(alpha: 0.85)
                                                : Colors.white.withValues(
                                                    alpha: 0.86,
                                                  ),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            border: Border.all(
                                              color: accent.withValues(
                                                alpha: dark ? 0.24 : 0.16,
                                              ),
                                              width: 0.75,
                                            ),
                                          ),
                                          child: Text(
                                            branch,
                                            maxLines: 1,
                                            textScaler: TextScaler.noScaling,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w500,
                                              color: paper.ink,
                                              height: 1.2,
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
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          subBook == null
                              ? nodeLabel
                              : '$subBook · $nodeLabel',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: EditorialStyle.tabular(
                            TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w500,
                              color: paper.inkSubtle,
                              height: 1.2,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _MindMapRootChip extends StatelessWidget {
  const _MindMapRootChip({
    required this.text,
    required this.accent,
    required this.dark,
    required this.ink,
  });

  final String text;
  final Color accent;
  final bool dark;
  final Color ink;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8.5, vertical: 5.5),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: dark ? 0.28 : 0.15),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: accent.withValues(alpha: dark ? 0.44 : 0.28),
          width: 0.85,
        ),
      ),
      child: Text(
        text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: dark ? Colors.white.withValues(alpha: 0.94) : ink,
          height: 1.22,
        ),
      ),
    );
  }
}

class _MiniMindMapCurvesPainter extends CustomPainter {
  const _MiniMindMapCurvesPainter({required this.count, required this.color});

  final int count;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (count <= 0 || size.isEmpty) return;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    final start = Offset(0, size.height / 2);
    for (var i = 0; i < count; i++) {
      final y = size.height * ((i + 0.5) / count);
      final end = Offset(size.width, y);
      final path = Path()
        ..moveTo(start.dx, start.dy)
        ..cubicTo(
          size.width * 0.55,
          start.dy,
          size.width * 0.45,
          end.dy,
          end.dx,
          end.dy,
        );
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _MiniMindMapCurvesPainter old) =>
      old.count != count || old.color != color;
}

class _MiniMindMapThumbPainter extends CustomPainter {
  const _MiniMindMapThumbPainter({
    required this.accent,
    required this.dark,
    required this.branchCount,
  });

  final Color accent;
  final bool dark;
  final int branchCount;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final linePaint = Paint()
      ..color = accent.withValues(alpha: dark ? 0.55 : 0.42)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3
      ..strokeCap = StrokeCap.round;

    final rootRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.13, h * 0.37, w * 0.28, h * 0.26),
      const Radius.circular(3.5),
    );
    final rootFill = Paint()..color = accent.withValues(alpha: dark ? 0.85 : 0.78);
    final start = Offset(rootRect.right, h * 0.50);

    final count = branchCount.clamp(1, 3);
    final ys = switch (count) {
      1 => [h * 0.50],
      2 => [h * 0.33, h * 0.67],
      _ => [h * 0.24, h * 0.50, h * 0.76],
    };

    final nodeFill = Paint()
      ..color = accent.withValues(alpha: dark ? 0.36 : 0.22);
    for (final y in ys) {
      final end = Offset(w * 0.60, y);
      final path = Path()
        ..moveTo(start.dx, start.dy)
        ..cubicTo(w * 0.50, start.dy, w * 0.50, end.dy, end.dx, end.dy);
      canvas.drawPath(path, linePaint);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(end.dx, y - 3.2, w * 0.26, 6.4),
          const Radius.circular(2.5),
        ),
        nodeFill,
      );
    }
    canvas.drawRRect(rootRect, rootFill);
  }

  @override
  bool shouldRepaint(covariant _MiniMindMapThumbPainter old) =>
      old.accent != accent || old.dark != dark || old.branchCount != branchCount;
}

class _MiniJournalPageThumb extends StatelessWidget {
  const _MiniJournalPageThumb({
    required this.title,
    required this.accent,
    required this.kind,
    required this.dark,
    required this.ink,
    required this.inkMuted,
  });

  final String title;
  final Color accent;
  final EntryKind kind;
  final bool dark;
  final Color ink;
  final Color inkMuted;

  @override
  Widget build(BuildContext context) {
    final clean = title.trim();
    final glyph = clean.isNotEmpty ? String.fromCharCode(clean.runes.first) : '记';
    final lineAlpha = dark ? 0.22 : 0.16;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 5, 6, 5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Container(
                width: 12,
                height: 3,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: dark ? 0.85 : 0.75),
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
              const Spacer(),
              if (kind == EntryKind.pdf || kind == EntryKind.docx)
                Text(
                  kind == EntryKind.pdf ? 'P' : 'W',
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(
                    fontSize: 8.5,
                    fontWeight: FontWeight.w800,
                    color: accent,
                    height: 1.0,
                  ),
                ),
            ],
          ),
          Text(
            glyph,
            maxLines: 1,
            textScaler: TextScaler.noScaling,
            overflow: TextOverflow.clip,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: ink,
              height: 1.05,
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                height: 2.2,
                width: 26,
                decoration: BoxDecoration(
                  color: inkMuted.withValues(alpha: lineAlpha),
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
              const SizedBox(height: 2.5),
              Container(
                height: 2.2,
                width: 18,
                decoration: BoxDecoration(
                  color: inkMuted.withValues(alpha: lineAlpha * 0.7),
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
