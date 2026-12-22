import 'package:flutter/material.dart';

import '../l10n/ui_text.dart';
import '../mindmap/mindmap_models.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import '../vault/vault_fs.dart';
import '../vault/vault_repository.dart';

class MindMapDeckMaterial {
  const MindMapDeckMaterial({
    required this.title,
    required this.subtitle,
    required this.anchor,
    this.tone = MindMapTone.pine,
    this.sourceBadge = '',
    this.scopeKey = '',
    this.scopeLabel = '',
    this.isCurrentBook = false,
  });

  final String title;
  final String subtitle;
  final MindMapSourceAnchor anchor;
  final MindMapTone tone;
  final String sourceBadge;
  final String scopeKey;
  final String scopeLabel;
  final bool isCurrentBook;
}

/// Pure Manuscript material drawer for the book's handmade mind-map canvas.
class MindMapDeckSheet extends StatefulWidget {
  const MindMapDeckSheet({
    super.key,
    required this.repo,
    required this.bookPath,
    required this.onAddMaterial,
    this.initialEntries,
    this.onClose,
  });

  final VaultRepository repo;
  final String bookPath;
  final ValueChanged<MindMapDeckMaterial> onAddMaterial;
  final List<EntryInfo>? initialEntries;
  final VoidCallback? onClose;

  @override
  State<MindMapDeckSheet> createState() => _MindMapDeckSheetState();
}

class _MindMapDeckSheetState extends State<MindMapDeckSheet> {
  static const _scopeAll = '__all__';
  static const _scopeCurrent = '__current__';
  static const _scopeQuick = '__quick__';

  String _query = '';
  String _scope = _scopeAll;
  bool _loading = true;
  List<MindMapDeckMaterial> _noteMaterials = const [];

  @override
  void initState() {
    super.initState();
    final seeded = widget.initialEntries;
    if (seeded != null) {
      final cleanBook = normalizeVaultRelative(widget.bookPath);
      _noteMaterials = [
        for (final entry in seeded)
          if (_isNoteKind(entry.kind))
            _materialFromNoteEntry(entry, cleanBook: cleanBook),
      ];
      _loading = false;
      _loadMaterials(silent: true);
    } else {
      _loadMaterials(silent: true);
    }
  }

  static bool _isNoteKind(EntryKind kind) =>
      kind == EntryKind.markdown ||
      kind == EntryKind.text ||
      kind == EntryKind.docx;

  static bool _isInBook(String itemBookPath, String cleanCurrentBook) {
    if (cleanCurrentBook.isEmpty) return false;
    final cleanItem = normalizeVaultRelative(itemBookPath);
    return cleanItem == cleanCurrentBook ||
        cleanItem.startsWith('$cleanCurrentBook/');
  }

  static MindMapDeckMaterial _materialFromNoteEntry(
    EntryInfo entry, {
    required String cleanBook,
  }) {
    final cleanNb = normalizeVaultRelative(entry.notebook);
    final isQuick = cleanNb.isEmpty;
    final scopeKey = isQuick ? _scopeQuick : 'book:$cleanNb';
    final scopeLabel = isQuick ? '速记' : cleanNb.replaceAll('/', ' · ');
    return MindMapDeckMaterial(
      title: entry.title,
      subtitle: entry.preview.isEmpty ? entry.fileName : entry.preview,
      tone: MindMapTone.pine,
      sourceBadge: scopeLabel,
      scopeKey: scopeKey,
      scopeLabel: scopeLabel,
      isCurrentBook: _isInBook(cleanNb, cleanBook),
      anchor: MindMapSourceAnchor(
        noteId: entry.id,
        notePath: entry.relativePath,
        sourceTitle: entry.title,
        excerpt: entry.preview,
      ),
    );
  }

  Future<void> _loadMaterials({bool silent = false}) async {
    if (!silent && !_loading && mounted) {
      setState(() => _loading = true);
    }
    try {
      final cleanBook = normalizeVaultRelative(widget.bookPath);
      await widget.repo.allNotebooks();
      final allEntries = await widget.repo.recent();

      final noteEntries = [
        for (final entry in allEntries)
          if (_isNoteKind(entry.kind)) entry,
      ]..sort((a, b) {
          final aCur = _isInBook(a.notebook, cleanBook) ? 0 : 1;
          final bCur = _isInBook(b.notebook, cleanBook) ? 0 : 1;
          if (aCur != bCur) return aCur - bCur;
          return b.modified.compareTo(a.modified);
        });
      final notes = [
        for (final entry in noteEntries)
          _materialFromNoteEntry(entry, cleanBook: cleanBook),
      ];

      if (!mounted) return;
      setState(() {
        _noteMaterials = notes;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<({String key, String label})> _buildScopeOptions(
    List<MindMapDeckMaterial> source,
    bool chinese,
  ) {
    final options = <({String key, String label})>[
      (key: _scopeAll, label: chinese ? '全部' : 'All'),
    ];
    if (normalizeVaultRelative(widget.bookPath).isNotEmpty ||
        source.any((m) => m.isCurrentBook)) {
      options.add((
        key: _scopeCurrent,
        label: chinese ? '当前书本' : 'Current Book',
      ));
    }
    final seen = <String>{};
    for (final m in source) {
      if (m.scopeKey.isEmpty || m.scopeLabel.isEmpty) continue;
      if (seen.add(m.scopeKey)) {
        final label = (m.scopeKey == _scopeQuick && !chinese)
            ? 'Quick Notes'
            : m.scopeLabel;
        options.add((key: m.scopeKey, label: label));
      }
    }
    return options;
  }

  List<MindMapDeckMaterial> _filterMaterials(List<MindMapDeckMaterial> source) {
    final q = _query.trim().toLowerCase();
    return [
      for (final item in source)
        if (_matchesScope(item) && _matchesQuery(item, q)) item,
    ];
  }

  bool _matchesScope(MindMapDeckMaterial item) {
    if (_scope == _scopeAll) return true;
    if (_scope == _scopeCurrent) return item.isCurrentBook;
    return item.scopeKey == _scope;
  }

  bool _matchesQuery(MindMapDeckMaterial item, String q) {
    if (q.isEmpty) return true;
    return item.title.toLowerCase().contains(q) ||
        item.subtitle.toLowerCase().contains(q) ||
        item.sourceBadge.toLowerCase().contains(q) ||
        item.anchor.excerpt.toLowerCase().contains(q);
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final rawSource = _noteMaterials;
    final scopeOptions = _buildScopeOptions(rawSource, chinese);
    if (!scopeOptions.any((o) => o.key == _scope)) {
      _scope = _scopeAll;
    }
    final materials = _filterMaterials(rawSource);

    return Material(
      key: const ValueKey('mindmap-deck-sheet'),
      color: paper.sheet,
      shape: const RoundedSuperellipseBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      elevation: 0,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          boxShadow: paper.floatingShadows,
        ),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 352,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    margin: const EdgeInsets.only(top: 10, bottom: 6),
                    width: 38,
                    height: 4,
                    decoration: BoxDecoration(
                      color: paper.inkSubtle.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 12, 6),
                  child: Row(
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.description_outlined,
                            size: 16,
                            color: paper.inkMuted,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            chinese ? '手稿笔记' : 'Manuscripts',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: paper.ink,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: SizedBox(
                          height: 34,
                          child: TextField(
                            key: const ValueKey('mindmap-deck-search'),
                            onChanged: (v) => setState(() => _query = v),
                            style: const TextStyle(fontSize: 13),
                            decoration: InputDecoration(
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 7,
                              ),
                              prefixIcon: Icon(
                                Icons.search_rounded,
                                size: 16,
                                color: paper.inkMuted,
                              ),
                              prefixIconConstraints: const BoxConstraints(
                                minWidth: 32,
                                minHeight: 32,
                              ),
                              hintText: chinese
                                  ? '检索本书手稿笔记...'
                                  : uiLabel(context, 'Filter cards...'),
                              filled: true,
                              fillColor: paper.subtleFill,
                              border: const OutlineInputBorder(
                                borderRadius: BorderRadius.all(
                                  Radius.circular(999),
                                ),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (widget.onClose != null) ...[
                        const SizedBox(width: 4),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: uiLabel(context, 'Close'),
                          onPressed: widget.onClose,
                          icon: Icon(
                            Icons.keyboard_arrow_down_rounded,
                            color: paper.inkMuted,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                SizedBox(
                  height: 34,
                  child: ListView.separated(
                    key: const ValueKey('mindmap-deck-scope-bar'),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    scrollDirection: Axis.horizontal,
                    itemCount: scopeOptions.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 6),
                    itemBuilder: (context, index) {
                      final opt = scopeOptions[index];
                      final selected = _scope == opt.key;
                      final keySuffix = opt.key == _scopeAll
                          ? 'all'
                          : (opt.key == _scopeCurrent ? 'current' : opt.key);
                      return Center(
                        child: GestureDetector(
                          key: ValueKey('mindmap-deck-scope-$keySuffix'),
                          onTap: () => setState(() => _scope = opt.key),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 4.5,
                            ),
                            decoration: BoxDecoration(
                              color: selected
                                  ? paper.accentSoft
                                  : paper.subtleFill,
                              borderRadius: BorderRadius.circular(999),
                              border: selected
                                  ? Border.all(
                                      color: scheme.primary.withValues(
                                        alpha: 0.35,
                                      ),
                                    )
                                  : null,
                            ),
                            child: Text(
                              opt.label,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: selected
                                    ? scheme.primary
                                    : paper.inkMuted,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : materials.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            child: Text(
                              chinese
                                  ? '当前筛选范围内暂无手稿或速记。'
                                  : 'No manuscripts in this scope.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13,
                                color: paper.inkMuted,
                              ),
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                          scrollDirection: Axis.horizontal,
                          itemCount: materials.length,
                          separatorBuilder: (_, _) => const SizedBox(width: 12),
                          itemBuilder: (context, index) {
                            final item = materials[index];
                            final card = _buildDeckCard(
                              context,
                              item,
                              paper,
                              scheme,
                            );
                            return LayoutBuilder(
                              builder: (context, deckConstraints) {
                                final cardHeight = deckConstraints.hasBoundedHeight
                                    ? deckConstraints.maxHeight
                                    : null;
                                return LongPressDraggable<MindMapDeckMaterial>(
                                  data: item,
                                  feedback: Material(
                                    color: Colors.transparent,
                                    child: IgnorePointer(
                                      child: TweenAnimationBuilder<double>(
                                        tween: Tween<double>(
                                          begin: 1.0,
                                          end: 1.02,
                                        ),
                                        duration: const Duration(
                                          milliseconds: 140,
                                        ),
                                        curve: LiquidCurves.springSettle,
                                        builder: (context, scale, child) =>
                                            Transform.scale(
                                              scale: scale,
                                              alignment: Alignment.center,
                                              child: child,
                                            ),
                                        child: Opacity(
                                          opacity: 0.96,
                                          child: SizedBox(
                                            width: 242,
                                            height: cardHeight,
                                            child: card,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  childWhenDragging: Opacity(
                                    opacity: 0.42,
                                    child: SizedBox(width: 242, child: card),
                                  ),
                                  child: SizedBox(width: 242, child: card),
                                );
                              },
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDeckCard(
    BuildContext context,
    MindMapDeckMaterial item,
    PaperPalette paper,
    ColorScheme scheme,
  ) {
    final toneColor = switch (item.tone) {
      MindMapTone.pine => paper.jade,
      MindMapTone.amber => paper.amberGlow,
      MindMapTone.indigo => scheme.primary,
      MindMapTone.cinnabar => paper.cinnabar,
    };
    final badgeText = item.sourceBadge;

    return Material(
      color: paper.surfacePillWhiteTop.withValues(alpha: 0.85),
      shape: squircleShape(
        14,
        side: BorderSide(color: paper.specularTopColor.withValues(alpha: 0.65)),
      ),
      child: InkWell(
        customBorder: squircleShape(14),
        onTap: () => widget.onAddMaterial(item),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    margin: const EdgeInsets.only(right: 7),
                    decoration: BoxDecoration(
                      color: toneColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: paper.ink,
                        height: 1.25,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8.5,
                      vertical: 3.5,
                    ),
                    decoration: BoxDecoration(
                      color: toneColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      Localizations.localeOf(context).languageCode == 'zh'
                          ? '+ 上墙'
                          : '+ Pin',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: toneColor,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: Text(
                  item.subtitle,
                  maxLines: 5,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: paper.inkMuted,
                    height: 1.45,
                  ),
                ),
              ),
              if (badgeText.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: paper.subtleFill,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    badgeText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.8,
                      fontWeight: FontWeight.w600,
                      color: paper.inkMuted,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
