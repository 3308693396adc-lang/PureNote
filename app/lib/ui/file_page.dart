import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';

import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../state/library_controller.dart';
import '../theme/app_theme.dart';
import '../util/hash.dart';
import '../util/ids.dart';
import '../util/open_external.dart';
import '../vault/library_tree.dart';
import '../vault/reading_position_store.dart';
import '../vault/vault_fs.dart';
import '../vault/vault_repository.dart';
import 'components.dart';
import 'note_image_viewer.dart';
import 'page_backdrop.dart';

class TextFilePage extends StatefulWidget {
  const TextFilePage({
    super.key,
    required this.library,
    required this.relativePath,
  });

  final LibraryController library;
  final String relativePath;

  @override
  State<TextFilePage> createState() => _TextFilePageState();
}

class _TextFilePageState extends State<TextFilePage> {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  late final AppLifecycleListener _lifecycle;
  Timer? _timer;
  Timer? _positionSaveTimer;
  String _entryId = '';
  String _hash = '';
  var _dirty = false;
  var _loading = true;
  var _restoringPosition = false;
  var _positionDirty = false;
  NoteReadingPosition? _latestPosition;
  String _status = AppText.saved;
  String? _error;

  ReadingPositionStore get _positionStore =>
      ReadingPositionStore.of(widget.library.repo);

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _lifecycle = AppLifecycleListener(
      onInactive: _flushPositionInBackground,
      onHide: _flushPositionInBackground,
      onPause: _flushPositionInBackground,
      onExitRequested: () async {
        await _save();
        await _persistPositionNow();
        return _dirty ? AppExitResponse.cancel : AppExitResponse.exit;
      },
    );
    _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _positionSaveTimer?.cancel();
    _lifecycle.dispose();
    final snap = _latestPosition;
    if (_positionDirty && snap != null) {
      _positionDirty = false;
      unawaited(
        _positionStore
            .saveNote(
              entryId: _entryId,
              relativePath: widget.relativePath,
              position: snap,
            )
            .catchError((Object _) {}),
      );
    }
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _text.dispose();
    super.dispose();
  }

  void _flushPositionInBackground() {
    unawaited(_persistPositionNow().catchError((Object _) {}));
  }

  void _onScroll() {
    if (_restoringPosition || !_scroll.hasClients) return;
    final pos = _scroll.position;
    final maxExtent = pos.maxScrollExtent;
    final offset = pos.pixels.clamp(0.0, maxExtent);
    final ratio = maxExtent > 0 ? (offset / maxExtent).clamp(0.0, 1.0) : 0.0;
    final atBottom = maxExtent > 24 && (maxExtent - offset) <= 32;
    _latestPosition = NoteReadingPosition(
      scrollY: offset,
      maxScrollY: maxExtent,
      ratio: ratio,
      atBottom: atBottom,
      mode: 'text',
      textOffset: offset,
      path: widget.relativePath,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    _positionDirty = true;
    _positionSaveTimer?.cancel();
    _positionSaveTimer = Timer(const Duration(milliseconds: 450), () {
      if (mounted) _flushPositionInBackground();
    });
  }

  Future<void> _persistPositionNow() async {
    _positionSaveTimer?.cancel();
    final snap = _latestPosition;
    if (!_positionDirty || snap == null) return;
    _positionDirty = false;
    await _positionStore.saveNote(
      entryId: _entryId,
      relativePath: widget.relativePath,
      position: snap,
    );
  }

  void _restoreInitialScroll(
    NoteReadingPosition? saved, {
    int attemptsLeft = 4,
  }) {
    if (!mounted || saved == null || !saved.hasPositionForMode('text')) return;
    _restoringPosition = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        _restoringPosition = false;
        return;
      }
      if (!_scroll.hasClients) {
        if (attemptsLeft > 1) {
          _restoreInitialScroll(saved, attemptsLeft: attemptsLeft - 1);
        } else {
          _restoringPosition = false;
        }
        return;
      }
      final maxExtent = _scroll.position.maxScrollExtent;
      if (maxExtent <= 0 && attemptsLeft > 1) {
        _restoreInitialScroll(saved, attemptsLeft: attemptsLeft - 1);
        return;
      }
      final target = saved.resolveNativeOffset(
        maxScrollExtent: maxExtent,
        targetMode: 'text',
      );
      if (target != null && target > 0.5) {
        _scroll.jumpTo(target);
      }
      _restoringPosition = false;
    });
  }

  Future<void> _load() async {
    NoteReadingPosition? savedPosition;
    try {
      try {
        _entryId = widget.library.repo.tree.id(widget.relativePath);
      } catch (_) {
        _entryId = '';
      }
      final raw = await widget.library.repo.fs.readString(widget.relativePath);
      if (!mounted) return;
      _hash = sha256Text(raw);
      _text.text = raw;
      savedPosition = await _positionStore.readNote(
        entryId: _entryId,
        relativePath: widget.relativePath,
      );
    } catch (error) {
      _error = '$error';
    } finally {
      _loading = false;
      if (mounted) {
        setState(() {});
        _restoreInitialScroll(savedPosition);
      }
    }
  }

  void _mark() {
    _dirty = true;
    _status = AppText.notSaved;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 700), _save);
    setState(() {});
  }

  Future<void> _save({bool force = false}) async {
    if (!_dirty) return;
    try {
      await widget.library.repo.saveRawText(
        widget.relativePath,
        _text.text,
        expectedHash: _hash,
        force: force,
      );
      _hash = sha256Text(
        _text.text.endsWith('\n') ? _text.text : '${_text.text}\n',
      );
      _dirty = false;
      _status = AppText.saved;
    } on SaveConflict {
      if (!mounted) return;
      final choice = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const UiText('This File Changed Elsewhere'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, 'disk'),
              child: const UiText('Use Disk Version'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, 'mine'),
              child: const UiText('Keep My Edits'),
            ),
          ],
        ),
      );
      if (choice == 'mine') await _save(force: true);
      if (choice == 'disk') {
        _timer?.cancel();
        _dirty = false;
        _status = AppText.saved;
        await _load();
      }
    } catch (error) {
      _status = 'Save Failed';
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.relativePath.split('/').last;
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final saved = _status == AppText.saved;

    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || !_dirty) return;
        await _save();
        if (context.mounted && !_dirty) Navigator.pop(context);
      },
      child: PageBackdrop(
        slot: 'records',
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            flexibleSpace: const DesktopTitleBarDragRegion(),
            title: _fileTitle(context, name, widget.relativePath),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Center(
                child: PaperStatusBadge(
                  icon: saved ? Icons.check_circle_outline_rounded : null,
                  label: _status,
                  color: saved ? paper.success : scheme.primary,
                ),
              ),
            ),
            const DesktopWindowControls(inAppBar: true),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
            : _error != null
            ? PaperEmptyState(
                icon: Icons.error_outline_rounded,
                title: 'Unable to Read File',
                subtitle: _error,
                localizeSubtitle: false,
              )
            : Padding(
                // 1440 - 32 (outer) - 56 (inner) = 1352px >= 1320px contract
                padding: EdgeInsets.fromLTRB(
                  wide ? 16 : 0,
                  wide ? 12 : 0,
                  wide ? 16 : 0,
                  0,
                ),
                child: SizedBox.expand(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: paper.sheet,
                      borderRadius: wide
                          ? const BorderRadius.vertical(
                              top: Radius.circular(22),
                            )
                          : BorderRadius.zero,
                      border: Border.all(
                        color: paper.specularTopColor.withValues(alpha: 0.72),
                      ),
                      boxShadow: wide ? paper.waterDropCardShadows : null,
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: wide ? 28 : 18,
                        vertical: 20,
                      ),
                      child: TextField(
                        controller: _text,
                        scrollController: _scroll,
                        maxLines: null,
                        expands: true,
                        style: TextStyle(
                          height: 1.75,
                          fontSize: 15,
                          color: paper.ink,
                        ),
                        onChanged: (_) => _mark(),
                        decoration: InputDecoration(
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          filled: false,
                          hintText: uiLabel(context, 'Plain Text'),
                          hintStyle: TextStyle(color: paper.inkSubtle),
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

class RestrictedDocxPage extends StatelessWidget {
  const RestrictedDocxPage({
    super.key,
    required this.library,
    required this.entry,
    required this.document,
  });

  final LibraryController library;
  final EntryInfo entry;
  final OpenDocument document;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final hasPreview = document.preview.trim().isNotEmpty;

    return PageBackdrop(
      slot: 'records',
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          flexibleSpace: const DesktopTitleBarDragRegion(),
          title: _fileTitle(context, entry.title, entry.relativePath),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 14),
              child: Center(
                child: PaperStatusBadge(
                  icon: Icons.shield_outlined,
                  label: 'Read-Only Archive',
                  color: scheme.primary,
                ),
              ),
            ),
            const DesktopWindowControls(inAppBar: true),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  wide ? 24 : 14,
                  18,
                  wide ? 24 : 14,
                  32,
                ),
                children: [
                  DecoratedBox(
                    key: const ValueKey('restricted-docx-stationery'),
                    decoration: BoxDecoration(
                      color: paper.sheet,
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(
                        color: paper.specularTopColor.withValues(alpha: 0.72),
                      ),
                      boxShadow: paper.waterDropCardShadows,
                    ),
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        wide ? 32 : 20,
                        24,
                        wide ? 32 : 20,
                        28,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              IconBadge(
                                Icons.description_outlined,
                                size: 44,
                                color: scheme.primary,
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    UiText(
                                      'Archival Protection',
                                      style: EditorialStyle.eyebrow(context),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      entry.title,
                                      style: EditorialStyle.mastheadTitle(
                                        context,
                                        size: wide ? 23 : 19.5,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 18),
                          Container(
                            padding: const EdgeInsets.all(15),
                            decoration: BoxDecoration(
                              color: paper.subtleFill,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: paper.listDividerSoft),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(
                                      Icons.info_outline_rounded,
                                      size: 17,
                                      color: scheme.primary,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: UiText(
                                        'This Word document contains unsupported content. The original file will not be overwritten.',
                                        style: theme.textTheme.bodyMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w600,
                                              color: paper.ink,
                                            ),
                                      ),
                                    ),
                                  ],
                                ),
                                if (document.reasons.isNotEmpty) ...[
                                  const SizedBox(height: 10),
                                  for (final reason in document.reasons)
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        left: 25,
                                        bottom: 4,
                                      ),
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              top: 7,
                                            ),
                                            child: Container(
                                              width: 4.5,
                                              height: 4.5,
                                              decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                color: paper.inkSubtle,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: UiText(
                                              reason,
                                              style: theme.textTheme.bodySmall
                                                  ?.copyWith(
                                                    color: paper.inkMuted,
                                                  ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: [
                              FilledButton.icon(
                                onPressed: () => openVaultEntry(
                                  library.repo.fs,
                                  entry.relativePath,
                                ),
                                icon: const Icon(
                                  Icons.open_in_new_rounded,
                                  size: 17,
                                ),
                                label: const UiText('Open in System App'),
                              ),
                              OutlinedButton.icon(
                                onPressed: () async {
                                  final bytes = document.bytes;
                                  if (bytes == null) return;
                                  final base = entry.notebook.isEmpty
                                      ? sanitizeFileName(entry.title)
                                      : '${entry.notebook}/${sanitizeFileName(entry.title)}';
                                  var target = '$base-Copy.docx';
                                  var index = 2;
                                  while (await library.repo.fs.exists(target)) {
                                    target = '$base-Copy-$index.docx';
                                    index++;
                                  }
                                  await library.repo.fs.writeBytesAtomic(
                                    target,
                                    bytes,
                                  );
                                  library.repo.invalidate();
                                  await library.refresh();
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: UiText(
                                          'Copy created. The original is unchanged.',
                                        ),
                                      ),
                                    );
                                  }
                                },
                                icon: const Icon(Icons.copy_outlined, size: 17),
                                label: const UiText('Create a Copy'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 28),
                          const PaperSectionHeader(
                            title: 'Document Excerpt',
                            icon: Icons.article_outlined,
                          ),
                          if (!hasPreview)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 28,
                              ),
                              decoration: BoxDecoration(
                                color: paper.subtleFill,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: paper.listDividerSoft,
                                ),
                              ),
                              child: Center(
                                child: UiText(
                                  'No content available to preview.',
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: paper.inkMuted,
                                  ),
                                ),
                              ),
                            )
                          else
                            SelectableText(
                              document.preview,
                              style: theme.textTheme.bodyLarge?.copyWith(
                                height: 1.78,
                                color: paper.ink,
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
    );
  }
}

class BinaryFilePage extends StatefulWidget {
  const BinaryFilePage({
    super.key,
    required this.fs,
    required this.relativePath,
    required this.kind,
    required this.title,
  });

  final VaultFs fs;
  final String relativePath;
  final EntryKind kind;
  final String title;

  @override
  State<BinaryFilePage> createState() => _BinaryFilePageState();
}

class _BinaryFilePageState extends State<BinaryFilePage> {
  Uint8List? _bytes;
  Object? _error;
  var _loading = true;

  @override
  void initState() {
    super.initState();
    if (widget.kind != EntryKind.image) {
      _loading = false;
      return;
    }
    widget.fs
        .readBytes(widget.relativePath)
        .then((value) {
          if (!mounted) return;
          setState(() {
            _bytes = Uint8List.fromList(value);
            _loading = false;
          });
        })
        .catchError((Object error) {
          if (!mounted) return;
          setState(() {
            _error = error;
            _loading = false;
          });
        });
  }

  Future<void> _open() async {
    try {
      await openVaultEntry(widget.fs, widget.relativePath);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  void _openLightbox() {
    final bytes = _bytes;
    if (bytes == null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => NoteImageViewer(bytes: bytes, title: widget.title),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final ext = widget.relativePath.contains('.')
        ? widget.relativePath.split('.').last.toUpperCase()
        : 'FILE';

    return PageBackdrop(
      slot: 'records',
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          flexibleSpace: const DesktopTitleBarDragRegion(),
          title: _fileTitle(context, widget.title, widget.relativePath),
          actions: [
            if (widget.kind == EntryKind.image && _bytes != null)
              IconButton(
                tooltip: uiLabel(context, 'View Image'),
                onPressed: _openLightbox,
                icon: const Icon(Icons.fullscreen_rounded),
              ),
            IconButton(
              tooltip: uiLabel(context, 'Open in System App'),
              onPressed: _open,
              icon: const Icon(Icons.open_in_new_rounded),
            ),
            const SizedBox(width: 6),
            const DesktopWindowControls(inAppBar: true),
          ],
        ),
        body: SafeArea(
          top: false,
          child: _loading
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
              : _error != null
              ? PaperEmptyState(
                  icon: Icons.broken_image_outlined,
                  title: 'Unable to Read File',
                  subtitle: '$_error',
                  localizeSubtitle: false,
                  action: OutlinedButton.icon(
                    onPressed: _open,
                    icon: const Icon(Icons.open_in_new_rounded, size: 18),
                    label: const UiText('Open in System App'),
                  ),
                )
              : Align(
                  alignment: widget.kind == EntryKind.image
                      ? Alignment.topCenter
                      : Alignment.center,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: widget.kind == EntryKind.image ? 1280 : 620,
                    ),
                    child: SizedBox(
                      width: double.infinity,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          wide ? 20 : 14,
                          16,
                          wide ? 20 : 14,
                          24,
                        ),
                        child: DecoratedBox(
                          key: const ValueKey('binary-file-stationery'),
                          decoration: BoxDecoration(
                            color: paper.sheet,
                            borderRadius: BorderRadius.circular(22),
                            border: Border.all(
                              color: paper.specularTopColor.withValues(
                                alpha: 0.72,
                              ),
                            ),
                            boxShadow: paper.waterDropCardShadows,
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(18),
                            child: Column(
                              mainAxisSize: widget.kind == EntryKind.image
                                  ? MainAxisSize.max
                                  : MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (widget.kind == EntryKind.image &&
                                    _bytes != null) ...[
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      18,
                                      12,
                                      14,
                                      10,
                                    ),
                                    child: Wrap(
                                      spacing: 8,
                                      runSpacing: 8,
                                      alignment: WrapAlignment.spaceBetween,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            PaperStatusBadge(
                                              icon: Icons.image_outlined,
                                              label: 'Vault Attachment',
                                              color: scheme.primary,
                                            ),
                                            const SizedBox(width: 8),
                                            PaperStatusBadge(
                                              label: ext,
                                              color: paper.inkMuted,
                                              localize: false,
                                            ),
                                          ],
                                        ),
                                        TextButton.icon(
                                          onPressed: _openLightbox,
                                          icon: const Icon(
                                            Icons.zoom_out_map_rounded,
                                            size: 16,
                                          ),
                                          label: const UiText('Darkroom Loupe'),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Expanded(
                                    child: Container(
                                      color: paper.canvas,
                                      padding: const EdgeInsets.all(16),
                                      child: InteractiveViewer(
                                        minScale: 0.8,
                                        maxScale: 8,
                                        child: Center(
                                          child: Image.memory(
                                            _bytes!,
                                            fit: BoxFit.contain,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ] else
                                  SingleChildScrollView(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: wide ? 36 : 22,
                                      vertical: 34,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconBadge(
                                          widget.kind == EntryKind.pdf
                                              ? Icons.picture_as_pdf_outlined
                                              : Icons.inventory_2_outlined,
                                          size: 56,
                                          color: scheme.primary,
                                        ),
                                        const SizedBox(height: 14),
                                        UiText(
                                          'Vault Attachment',
                                          style: EditorialStyle.eyebrow(
                                            context,
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          widget.title,
                                          textAlign: TextAlign.center,
                                          style: EditorialStyle.mastheadTitle(
                                            context,
                                            size: 21,
                                          ),
                                        ),
                                        const SizedBox(height: 12),
                                        Wrap(
                                          spacing: 8,
                                          runSpacing: 6,
                                          alignment: WrapAlignment.center,
                                          children: [
                                            PaperStatusBadge(
                                              label: ext,
                                              color: scheme.primary,
                                              localize: false,
                                            ),
                                            PaperStatusBadge(
                                              icon: Icons.folder_outlined,
                                              label:
                                                  libraryParent(
                                                    widget.relativePath,
                                                  ).isEmpty
                                                  ? uiLabel(context, 'Books')
                                                  : libraryParent(
                                                      widget.relativePath,
                                                    ),
                                              color: paper.inkMuted,
                                              localize: false,
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 18),
                                        ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            maxWidth: 440,
                                          ),
                                          child: UiText(
                                            widget.kind == EntryKind.pdf
                                                ? 'This PDF is stored as an attachment and is not modified in the app.'
                                                : 'Open this file in a system app.',
                                            textAlign: TextAlign.center,
                                            style: theme.textTheme.bodyMedium
                                                ?.copyWith(
                                                  color: paper.inkMuted,
                                                ),
                                          ),
                                        ),
                                        const SizedBox(height: 24),
                                        FilledButton.icon(
                                          onPressed: _open,
                                          icon: const Icon(
                                            Icons.open_in_new_rounded,
                                            size: 17,
                                          ),
                                          label: const UiText(
                                            'Open in System App',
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
      ),
    );
  }
}

Widget _fileTitle(BuildContext context, String name, String path) {
  final paper = PaperPalette.of(context);
  final parent = libraryParent(path);
  final source = parent.isEmpty
      ? uiLabel(context, 'Books')
      : parent.replaceAll('/', ' › ');
  return Tooltip(
    message: source,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.2,
            color: paper.ink,
          ),
        ),
        Text(
          source,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w500,
            color: paper.inkSubtle,
          ),
        ),
      ],
    ),
  );
}
