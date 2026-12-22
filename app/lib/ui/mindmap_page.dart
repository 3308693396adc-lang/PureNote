import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../mindmap/mindmap_ai_codec.dart';
import '../mindmap/mindmap_models.dart';
import '../mindmap/mindmap_store.dart';
import '../pdf/pdf_reader_page.dart';
import '../state/app_host.dart';
import '../state/library_controller.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import '../util/ids.dart';
import '../vault/library_tree.dart';
import 'compact_more_menu.dart';
import 'components.dart';
import 'mindmap_ai_sheet.dart';
import 'mindmap_canvas.dart';
import 'mindmap_deck_sheet.dart';
import 'note_editor_page.dart';

class MindMapPage extends StatefulWidget {
  const MindMapPage({
    super.key,
    required this.library,
    required this.host,
    required this.initialDocument,
  });

  final LibraryController library;
  final AppHost host;
  final MindMapDocument initialDocument;

  @override
  State<MindMapPage> createState() => _MindMapPageState();
}

class _MindMapPageState extends State<MindMapPage> {
  late MindMapDocument _doc;
  late MindMapTreeLayout _layout;

  final _canvasKey = GlobalKey<MindMapCanvasViewState>();
  final _transformController = TransformationController();

  final List<MindMapDocument> _undoStack = [];
  final List<MindMapDocument> _redoStack = [];

  String _viewMode = 'map'; // 'map' | 'outline'
  String? _selectedNodeId;
  final Set<String> _multiSelectedIds = {};
  String? _linkingFromNodeId;
  bool _deckOpen = false;
  bool _dirty = false;
  Future<void>? _saving;
  bool _editing = false;
  bool _exiting = false;
  bool _conflictPending = false;
  bool _conflictDialogOpen = false;
  bool _pendingExternalReload = false;
  bool _modifiedInSession = false;
  bool _deletedInSession = false;
  bool _mirrorExitNotified = false;
  bool _centeredOnce = false;
  Timer? _saveTimer;

  String get _sessionMapPath => MindMapStore.path(_doc.id);

  // Outline mode controllers & focus nodes keyed by nodeId
  final Map<String, TextEditingController> _outlineControllers = {};
  final Map<String, FocusNode> _outlineFocusNodes = {};

  @override
  void initState() {
    super.initState();
    _doc = widget.initialDocument;
    _selectedNodeId = _doc.root.id;
    _layout = MindMapTreeLayout.compute(_doc);
    _bindSession();
  }

  void _bindSession() {
    final session = widget.host.session;
    session.title = _doc.title;
    session.activeEditingPath = _sessionMapPath;
    session.hasUnsavedChanges = () =>
        _dirty || _saving != null || _editing || _conflictPending;
    session.reloadFromDiskIfClean = (changedPaths) async {
      if (!mounted || _deletedInSession || _conflictPending) return;
      if (!changedPaths.contains(_sessionMapPath)) return;
      if (_dirty || _saving != null || _editing) {
        _pendingExternalReload = true;
        return;
      }
      await _reloadFromDiskNow();
    };
  }

  void _unbindSession() {
    final session = widget.host.session;
    if (session.activeEditingPath == _sessionMapPath) {
      session.clear();
    }
  }

  Future<void> _reloadFromDiskNow() async {
    if (!mounted || _deletedInSession) return;
    _pendingExternalReload = false;
    try {
      final latest = await widget.library.mindMapStore.read(_doc.id);
      if (!mounted || latest == null || _dirty || _saving != null) return;
      if (latest.revision == _doc.revision) return;
      setState(() {
        _doc = latest;
        _layout = MindMapTreeLayout.compute(_doc);
        if (_selectedNodeId != null &&
            _doc.root.findNode(_selectedNodeId!) == null) {
          _selectedNodeId = _doc.root.id;
        }
      });
      widget.host.session.title = _doc.title;
    } catch (_) {}
  }

  void _notifyMirrorOnExit() {
    if (_mirrorExitNotified || !_modifiedInSession || _deletedInSession) {
      return;
    }
    _mirrorExitNotified = true;
    widget.host.cloudMirror.markMindMapDirty(
      mindMapId: _doc.id,
      triggerFlush: widget.host.settings.cloudMirrorAutoOnExit,
    );
  }

  @override
  void dispose() {
    _unbindSession();
    _notifyMirrorOnExit();
    _saveTimer?.cancel();
    _transformController.dispose();
    for (final c in _outlineControllers.values) {
      c.dispose();
    }
    for (final f in _outlineFocusNodes.values) {
      f.dispose();
    }
    super.dispose();
  }

  void _applyMutation(
    MindMapDocument next, {
    bool recordUndo = true,
    String? selectNodeId,
  }) {
    final pruned = next.pruned();
    setState(() {
      if (recordUndo) {
        _undoStack.add(_doc);
        if (_undoStack.length > 50) _undoStack.removeAt(0);
        _redoStack.clear();
      }
      _doc = pruned;
      _layout = MindMapTreeLayout.compute(_doc);
      if (selectNodeId != null) {
        _selectedNodeId = selectNodeId;
      } else if (_selectedNodeId != null &&
          _doc.root.findNode(_selectedNodeId!) == null) {
        _selectedNodeId = _doc.root.id;
      }
      _dirty = true;
    });
    _scheduleSave();
  }

  void _scheduleSave() {
    if (_conflictPending) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 350), () {
      unawaited(_persistNow());
    });
  }

  Future<void> _persistNow({bool force = false}) {
    _saveTimer?.cancel();
    if (_saving != null) {
      if (!force) return _saving!;
      return _saving!.then((_) => _persistNow(force: true));
    }
    return _saving = _flushChanges(forceFirst: force)
        .whenComplete(() => _saving = null);
  }

  static String _canonicalMindMapContent(MindMapDocument doc) => doc
      .pruned()
      .copyWith(
        createdAt: '',
        updatedAt: '',
        priorRevisions: const [],
      )
      .encode();

  Future<void> _flushChanges({bool forceFirst = false}) async {
    var forceNext = forceFirst;
    try {
      while (_dirty && !_deletedInSession) {
        final snapshot = _doc;
        final saved = await widget.library.mindMapStore.save(
          snapshot,
          force: forceNext,
        );
        forceNext = false;
        _conflictPending = false;
        _modifiedInSession = true;
        if (_deletedInSession) return;
        // A new child or rename may have arrived while storage was busy.
        // Carry only the revision & prior history forward, then write the newer tree.
        if (!identical(_doc, snapshot)) {
          _doc = _doc.copyWith(
            revision: saved.revision,
            priorRevisions: saved.priorRevisions,
          );
          continue;
        }
        _doc = saved;
        _dirty = false;
        widget.host.session.title = _doc.title;
        if (mounted) setState(() {});
        unawaited(widget.library.refresh());
      }
      if (!_dirty && _pendingExternalReload && !_editing) {
        await _reloadFromDiskNow();
      }
    } on MindMapSaveConflictError {
      if (_deletedInSession) return;
      // Check if disk actually holds identical logical content (e.g. self-replayed save)
      // or a strict ancestor of our current edits from the same sync race.
      try {
        final diskDoc = await widget.library.mindMapStore.read(_doc.id);
        if (diskDoc != null && diskDoc.revision != null) {
          final sameContent =
              _canonicalMindMapContent(diskDoc) ==
              _canonicalMindMapContent(_doc);
          final diskIsOurAncestor =
              diskDoc.revision == _doc.revision ||
              _doc.priorRevisions.contains(diskDoc.revision);
          if (sameContent) {
            _doc = _doc.copyWith(
              revision: diskDoc.revision,
              priorRevisions: diskDoc.priorRevisions,
            );
            _dirty = false;
            _conflictPending = false;
            if (mounted) setState(() {});
            return;
          }
          if (diskIsOurAncestor) {
            // Disk reverted to an earlier revision of our own chain; rebase revision
            // and safely write our newer edits without nagging the user.
            _doc = _doc.copyWith(
              revision: diskDoc.revision,
              priorRevisions: diskDoc.priorRevisions,
            );
            final saved = await widget.library.mindMapStore.save(_doc);
            _modifiedInSession = true;
            _doc = saved;
            _dirty = false;
            _conflictPending = false;
            if (mounted) setState(() {});
            unawaited(widget.library.refresh());
            return;
          }
        }
      } catch (_) {}
      _conflictPending = true;
      _saveTimer?.cancel();
      if (mounted) {
        setState(() {});
        unawaited(_resolveMindMapConflict());
      }
    } catch (error) {
      if (mounted) _toast('$error');
    }
  }

  Future<void> _resolveMindMapConflict() async {
    if (!mounted || _conflictDialogOpen) return;
    _conflictDialogOpen = true;
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    try {
      final choice = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          key: const ValueKey('mindmap-conflict-dialog'),
          title: Text(
            chinese ? '脑图已在别处更新' : 'Mind Map Changed Elsewhere',
          ),
          content: Text(
            chinese
                ? '检测到磁盘上的脑图文件已发生变化。请选择保留您的当前编辑、另存为新脑图，或重新加载最新磁盘版本。'
                : 'This mind map changed on disk. Keep your edits, save a copy, or reload the latest version from disk.',
          ),
          actions: [
            TextButton(
              key: const ValueKey('mindmap-conflict-disk'),
              onPressed: () => Navigator.pop(ctx, 'disk'),
              child: Text(chinese ? '使用磁盘版本' : 'Use Disk Version'),
            ),
            TextButton(
              key: const ValueKey('mindmap-conflict-copy'),
              onPressed: () => Navigator.pop(ctx, 'copy'),
              child: Text(chinese ? '另存为新脑图' : 'Save Copy'),
            ),
            FilledButton(
              key: const ValueKey('mindmap-conflict-mine'),
              onPressed: () => Navigator.pop(ctx, 'mine'),
              child: Text(chinese ? '保留我的修改' : 'Keep My Edits'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (choice == 'mine') {
        _conflictPending = false;
        _dirty = true;
        await _persistNow(force: true);
      } else if (choice == 'copy') {
        final copyTitle = '${_doc.title}（副本）';
        final created = await widget.library.createMindMap(
          title: copyTitle,
          bookPath: _doc.bookPath,
          initialRoot: _doc.root,
          crossLinks: _doc.crossLinks,
          summaries: _doc.summaries,
        );
        if (_doc.layoutMode != MindMapLayoutMode.right) {
          await widget.library.saveMindMap(
            created.copyWith(layoutMode: _doc.layoutMode),
          );
        }
        _conflictPending = false;
        _dirty = false;
        await _reloadFromDiskNow();
        if (mounted) {
          _toast(chinese ? '已另存当前修改为新脑图副本' : 'Saved your edits as a new copy');
        }
      } else if (choice == 'disk') {
        _conflictPending = false;
        _dirty = false;
        await _reloadFromDiskNow();
      }
    } finally {
      _conflictDialogOpen = false;
    }
  }

  void _undo() {
    _canvasKey.currentState?.commitInlineEdit();
    if (_undoStack.isEmpty) return;
    final prev = _undoStack.removeLast();
    setState(() {
      _redoStack.add(_doc);
      _doc = prev.copyWith(revision: _doc.revision);
      _layout = MindMapTreeLayout.compute(_doc);
      _dirty = true;
    });
    _scheduleSave();
  }

  void _redo() {
    _canvasKey.currentState?.commitInlineEdit();
    if (_redoStack.isEmpty) return;
    final next = _redoStack.removeLast();
    setState(() {
      _undoStack.add(_doc);
      _doc = next.copyWith(revision: _doc.revision);
      _layout = MindMapTreeLayout.compute(_doc);
      _dirty = true;
    });
    _scheduleSave();
  }

  void _addChildNode([String? targetParentId]) {
    _canvasKey.currentState?.commitInlineEdit();
    final parentId = targetParentId ?? _selectedNodeId ?? _doc.root.id;
    final parent = _doc.root.findNode(parentId) ?? _doc.root;
    final child = MindMapNode(
      id: newId(),
      title: uiLabel(context, 'New Branch'),
      tone: parent.id == _doc.root.id ? MindMapTone.pine : parent.tone,
    );
    final nextRoot = _doc.root.addChildTo(parent.id, child);
    _applyMutation(_doc.copyWith(root: nextRoot), selectNodeId: child.id);
    if (_viewMode == 'map') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _canvasKey.currentState?.beginInlineEdit(child);
      });
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _outlineFocusNodes[child.id]?.requestFocus();
      });
    }
  }

  void _addSiblingNode([String? referenceId]) {
    _canvasKey.currentState?.commitInlineEdit();
    final refId = referenceId ?? _selectedNodeId ?? _doc.root.id;
    if (refId == _doc.root.id) {
      _addChildNode(_doc.root.id);
      return;
    }
    final refNode = _doc.root.findNode(refId);
    final sibling = MindMapNode(
      id: newId(),
      title: uiLabel(context, 'New Branch'),
      tone: refNode?.tone ?? MindMapTone.pine,
    );
    final nextRoot = _doc.root.addSiblingNear(refId, sibling);
    _applyMutation(_doc.copyWith(root: nextRoot), selectNodeId: sibling.id);
    if (_viewMode == 'map') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _canvasKey.currentState?.beginInlineEdit(sibling);
      });
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _outlineFocusNodes[sibling.id]?.requestFocus();
      });
    }
  }

  void _deleteSelectedNode() {
    final targetId = _selectedNodeId;
    if (targetId == null || targetId == _doc.root.id) return;
    final parent = _doc.root.findParent(targetId);
    final (nextRoot, _) = _doc.root.removeById(targetId);
    _multiSelectedIds.remove(targetId);
    _applyMutation(
      _doc.copyWith(root: nextRoot),
      selectNodeId: parent?.id ?? _doc.root.id,
    );
  }

  void _setSelectedTone(MindMapTone tone) {
    final targetId = _selectedNodeId;
    if (targetId == null) return;
    final nextRoot = _doc.root.updateById(
      targetId,
      (n) => n.copyWith(tone: tone),
    );
    _applyMutation(_doc.copyWith(root: nextRoot));
  }

  void _toggleCollapse(String nodeId) {
    final nextRoot = _doc.root.updateById(
      nodeId,
      (n) => n.copyWith(collapsed: !n.collapsed),
    );
    _applyMutation(_doc.copyWith(root: nextRoot));
  }

  void _setLayoutMode(MindMapLayoutMode mode) {
    final nextRoot = _doc.root.copyWith(
      children: [
        for (final branch in _doc.root.children)
          branch.copyWith(clearDirection: true),
      ],
    );
    _applyMutation(_doc.copyWith(layoutMode: mode, root: nextRoot));
  }

  void _setBranchDirection(String nodeId, MindMapDirection direction) {
    final branch = _doc.root.findTopLevelBranch(nodeId);
    if (branch == null) return;
    final nextRoot = _doc.root.updateById(
      branch.id,
      (n) => n.copyWith(direction: direction),
    );
    _applyMutation(_doc.copyWith(root: nextRoot));
  }

  Future<String?> _resolveNotePath(MindMapSourceAnchor anchor) async {
    if (anchor.hasNote && await widget.library.repo.fs.exists(anchor.notePath!)) {
      return anchor.notePath!;
    }
    final noteId = anchor.noteId;
    if (noteId != null && noteId.isNotEmpty) {
      try {
        final entries = await widget.library.repo.recent();
        final match = entries.where((e) => e.id == noteId).firstOrNull;
        if (match != null &&
            await widget.library.repo.fs.exists(match.relativePath)) {
          return match.relativePath;
        }
      } catch (_) {}
    }
    return anchor.hasNote ? anchor.notePath : null;
  }

  void _onSelectNode(String? nodeId) {
    if (_linkingFromNodeId != null &&
        nodeId != null &&
        nodeId != _linkingFromNodeId) {
      final fromId = _linkingFromNodeId!;
      setState(() => _linkingFromNodeId = null);
      _createCrossLink(fromId, nodeId);
      return;
    }
    setState(() {
      _selectedNodeId = nodeId;
      _linkingFromNodeId = null;
      _multiSelectedIds.clear();
      if (nodeId != null) _multiSelectedIds.add(nodeId);
    });
  }

  void _onToggleMultiSelect(String nodeId) {
    if (nodeId == _doc.root.id) return;
    final parent = _doc.root.findParent(nodeId);
    if (parent == null) return;
    setState(() {
      if (_multiSelectedIds.isNotEmpty) {
        final firstParent = _doc.root.findParent(_multiSelectedIds.first);
        if (firstParent?.id != parent.id) {
          _multiSelectedIds.clear();
        }
      }
      if (!_multiSelectedIds.add(nodeId)) {
        _multiSelectedIds.remove(nodeId);
      }
      _selectedNodeId = nodeId;
    });
  }

  Future<void> _createCrossLink(String fromId, String toId) async {
    final label = await _promptSingleInput(
      title: uiLabel(context, 'Cross-Branch Relation'),
      hint: uiLabel(context, 'Relation label (e.g. leads to, contrasts)'),
      initial: '',
      allowEmpty: true,
    );
    if (label == null || !mounted) return;
    final link = MindMapCrossLink(
      id: newId(),
      fromNodeId: fromId,
      toNodeId: toId,
      label: label.trim(),
    );
    _applyMutation(
      _doc.copyWith(crossLinks: [..._doc.crossLinks, link]),
      selectNodeId: toId,
    );
  }

  Future<void> _editCrossLink(MindMapCrossLink link) async {
    final controller = TextEditingController(text: link.label);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: UiText('Cross-Branch Relation'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(
            hintText: uiLabel(ctx, 'Relation label'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, '__DELETE__'),
            child: Text(
              uiLabel(ctx, AppText.delete),
              style: TextStyle(color: PaperPalette.of(ctx).cinnabar),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const UiText(AppText.save),
          ),
        ],
      ),
    );
    if (result == null || !mounted) return;
    if (result == '__DELETE__') {
      _applyMutation(
        _doc.copyWith(
          crossLinks: _doc.crossLinks.where((l) => l.id != link.id).toList(),
        ),
      );
    } else {
      _applyMutation(
        _doc.copyWith(
          crossLinks: [
            for (final l in _doc.crossLinks)
              if (l.id == link.id) l.copyWith(label: result) else l,
          ],
        ),
      );
    }
  }

  Future<void> _createOrEditSummaryBracket([MindMapSummaryGroup? existing]) async {
    if (existing != null) {
      final controller = TextEditingController(text: existing.title);
      final result = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const UiText('Summary Bracket'),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(
              hintText: uiLabel(ctx, 'Summary title'),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, '__DELETE__'),
              child: Text(
                uiLabel(ctx, AppText.delete),
                style: TextStyle(color: PaperPalette.of(ctx).cinnabar),
              ),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const UiText(AppText.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: const UiText(AppText.save),
            ),
          ],
        ),
      );
      if (result == null || !mounted) return;
      if (result == '__DELETE__') {
        _applyMutation(
          _doc.copyWith(
            summaries: _doc.summaries
                .where((s) => s.id != existing.id)
                .toList(),
          ),
        );
      } else if (result.isNotEmpty) {
        _applyMutation(
          _doc.copyWith(
            summaries: [
              for (final s in _doc.summaries)
                if (s.id == existing.id) s.copyWith(title: result) else s,
            ],
          ),
        );
      }
      return;
    }

    final selId = _selectedNodeId;
    if (selId == null || selId == _doc.root.id) {
      _toast(uiLabel(context, 'Select a branch node to add a summary bracket.'));
      return;
    }
    final parent = _doc.root.findParent(selId);
    if (parent == null) return;

    final targetIds = _multiSelectedIds.length >= 2
        ? parent.children
              .where((c) => _multiSelectedIds.contains(c.id))
              .map((c) => c.id)
              .toList()
        : parent.children.length >= 2
        ? parent.children.map((c) => c.id).toList()
        : [selId];

    final title = await _promptSingleInput(
      title: uiLabel(context, 'Summary Bracket'),
      hint: uiLabel(context, 'Enter summary conclusion'),
      initial: '',
    );
    if (title == null || title.trim().isEmpty || !mounted) return;
    final group = MindMapSummaryGroup(
      id: newId(),
      parentNodeId: parent.id,
      childNodeIds: targetIds,
      title: title.trim(),
    );
    _applyMutation(_doc.copyWith(summaries: [..._doc.summaries, group]));
  }

  void _addMaterialFromDeck(
    MindMapDeckMaterial material, [
    String? targetParentId,
  ]) {
    final parentId = targetParentId ?? _selectedNodeId ?? _doc.root.id;
    final node = MindMapNode(
      id: newId(),
      title: material.title,
      backsideNote: material.anchor.excerpt,
      tone: material.tone,
      anchor: material.anchor,
    );
    final nextRoot = _doc.root.addChildTo(parentId, node);
    _applyMutation(_doc.copyWith(root: nextRoot), selectNodeId: node.id);
    HapticFeedback.selectionClick();
  }

  Future<void> _openBacksideAndAnchorSheet(MindMapNode node) async {
    final noteCtrl = TextEditingController(text: node.backsideNote);
    final titleCtrl = TextEditingController(text: node.title);
    String? linkedNotePreview;
    String? resolvedNotePath;
    final anchor = node.anchor;
    if (anchor != null && (anchor.hasNote || (anchor.noteId?.isNotEmpty ?? false))) {
      try {
        resolvedNotePath = await _resolveNotePath(anchor);
        if (resolvedNotePath != null &&
            await widget.library.repo.fs.exists(resolvedNotePath)) {
          final snap = await widget.library.repo.readNote(resolvedNotePath);
          linkedNotePreview = snap.markdown.trim();
        }
      } catch (_) {}
    }
    if (!mounted) {
      noteCtrl.dispose();
      titleCtrl.dispose();
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final paper = PaperPalette.of(ctx);
        final scheme = Theme.of(ctx).colorScheme;
        return Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(ctx).bottom,
          ),
          child: Material(
            color: paper.sheet,
            shape: const RoundedSuperellipseBorder(
              borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
            ),
            child: SafeArea(
              top: false,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 38,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 14),
                        decoration: BoxDecoration(
                          color: paper.inkSubtle.withValues(alpha: 0.35),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                    Text(
                      uiLabel(ctx, 'Card Front & Backside Notes'),
                      style: EditorialStyle.mastheadTitle(ctx, size: 18),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: titleCtrl,
                      decoration: InputDecoration(
                        labelText: uiLabel(ctx, 'Node Title'),
                        filled: true,
                        fillColor: paper.subtleFill,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(18),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: noteCtrl,
                      minLines: 4,
                      maxLines: 8,
                      decoration: InputDecoration(
                        hintText: uiLabel(
                          ctx,
                          'Write detailed annotations, mnemonics, or clinical pearls on the card back...',
                        ),
                        filled: true,
                        fillColor: paper.subtleFill,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(20),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                    if (anchor != null && !anchor.isEmpty) ...[
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: ShapeDecoration(
                          color: paper.elevated,
                          shape: squircleShape(20),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  anchor.hasPdf
                                      ? Icons.picture_as_pdf_outlined
                                      : Icons.description_outlined,
                                  size: 16,
                                  color: scheme.primary,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    anchor.sourceTitle.isNotEmpty
                                        ? anchor.sourceTitle
                                        : (anchor.notePath ??
                                              anchor.pdfPath ??
                                              ''),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: paper.ink,
                                    ),
                                  ),
                                ),
                                if (anchor.pageNumber != null)
                                  Text(
                                    'P.${anchor.pageNumber}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: scheme.primary,
                                    ),
                                  ),
                              ],
                            ),
                            if ((linkedNotePreview ?? anchor.excerpt)
                                .trim()
                                .isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Text(
                                (linkedNotePreview ?? anchor.excerpt).trim(),
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.2,
                                  height: 1.4,
                                  color: paper.inkMuted,
                                ),
                              ),
                            ],
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                if (anchor.hasNote || resolvedNotePath != null) ...[
                                  FilledButton.tonalIcon(
                                    style: FilledButton.styleFrom(
                                      shape: const StadiumBorder(),
                                    ),
                                    onPressed: () {
                                      Navigator.pop(ctx);
                                      _jumpToAnchor(node);
                                    },
                                    icon: const Icon(
                                      Icons.open_in_new_rounded,
                                      size: 16,
                                    ),
                                    label: UiText('Open Manuscript'),
                                  ),
                                  FilledButton.tonalIcon(
                                    style: FilledButton.styleFrom(
                                      shape: const StadiumBorder(),
                                    ),
                                    onPressed: () async {
                                      final noteText = noteCtrl.text.trim();
                                      final targetPath =
                                          resolvedNotePath ?? anchor.notePath;
                                      if (noteText.isEmpty ||
                                          targetPath == null ||
                                          targetPath.isEmpty) {
                                        return;
                                      }
                                      await _syncAppendToManuscript(
                                        targetPath,
                                        noteText,
                                      );
                                    },
                                    icon: const Icon(
                                      Icons.sync_rounded,
                                      size: 16,
                                    ),
                                    label: UiText('Sync to Manuscript'),
                                  ),
                                ],
                                if (anchor.hasPdf)
                                  FilledButton.tonalIcon(
                                    style: FilledButton.styleFrom(
                                      shape: const StadiumBorder(),
                                    ),
                                    onPressed: () {
                                      Navigator.pop(ctx);
                                      _jumpToAnchor(node);
                                    },
                                    icon: const Icon(
                                      Icons.menu_book_rounded,
                                      size: 16,
                                    ),
                                    label: Text(
                                      anchor.pageNumber != null
                                          ? '${uiLabel(ctx, 'Jump to PDF')} P.${anchor.pageNumber}'
                                          : uiLabel(ctx, 'Jump to PDF'),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const UiText(AppText.cancel),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            shape: const StadiumBorder(),
                          ),
                          onPressed: () {
                            final nextTitle = titleCtrl.text.trim();
                            final nextBack = noteCtrl.text.trim();
                            final updatedRoot = _doc.root.updateById(
                              node.id,
                              (n) => n.copyWith(
                                title: nextTitle.isEmpty ? n.title : nextTitle,
                                backsideNote: nextBack,
                              ),
                            );
                            _applyMutation(_doc.copyWith(root: updatedRoot));
                            Navigator.pop(ctx);
                          },
                          child: const UiText(AppText.save),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _syncAppendToManuscript(
    String noteRelativePath,
    String annotation,
  ) async {
    try {
      if (!await widget.library.repo.fs.exists(noteRelativePath)) {
        if (!mounted) return;
        _toast(uiLabel(context, 'Original manuscript not found.'));
        return;
      }
      final raw = await widget.library.repo.fs.readString(noteRelativePath);
      final snap = await widget.library.repo.readNote(noteRelativePath);
      final stamp = DateTime.now().toLocal().toString().substring(0, 16);
      final appended =
          '${raw.trimRight()}\n\n> **[脑图批注 · $stamp]**\n> ${annotation.replaceAll('\n', '\n> ')}\n';
      await widget.library.repo.saveRawText(
        noteRelativePath,
        appended,
        expectedHash: snap.hash,
        force: true,
      );
      widget.host.cloudMirror.markNoteDirty(
        relativePath: noteRelativePath,
        noteId: snap.id.isNotEmpty ? snap.id : null,
        triggerFlush: false,
      );
      await widget.library.refresh();
      if (mounted) {
        _toast(uiLabel(context, 'Synced annotation to manuscript.'));
      }
    } catch (error) {
      if (mounted) _toast('$error');
    }
  }

  Future<void> _jumpToAnchor(MindMapNode node) async {
    final anchor = node.anchor;
    if (anchor == null || anchor.isEmpty) return;
    await _persistNow();
    if (!mounted) return;

    if (anchor.hasPdf) {
      final pdfRel = anchor.pdfPath!;
      if (!await widget.library.repo.fs.exists(pdfRel)) {
        if (mounted) _toast(uiLabel(context, 'Source PDF not found in Book.'));
        return;
      }
      if (!mounted) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => PdfReaderPage(
            library: widget.library,
            host: widget.host,
            relativePath: pdfRel,
            title: anchor.sourceTitle.isNotEmpty
                ? anchor.sourceTitle
                : libraryName(pdfRel),
            openAtPage: anchor.pageNumber,
            highlight: anchor.excerpt.trim().isEmpty
                ? null
                : anchor.excerpt.trim(),
          ),
        ),
      );
      return;
    }

    if (anchor.hasNote || (anchor.noteId?.isNotEmpty ?? false)) {
      final noteRel = await _resolveNotePath(anchor);
      if (noteRel == null || !await widget.library.repo.fs.exists(noteRel)) {
        if (mounted) _toast(uiLabel(context, 'Manuscript not found in Book.'));
        return;
      }
      if (!mounted) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => NoteEditorPage(
            library: widget.library,
            host: widget.host,
            relativePath: noteRel,
            docx: noteRel.toLowerCase().endsWith('.docx'),
          ),
        ),
      );
    }
  }

  Future<void> _renameDocument() async {
    final next = await _promptSingleInput(
      title: uiLabel(context, 'Rename Mind Map'),
      hint: uiLabel(context, AppText.name),
      initial: _doc.title,
    );
    if (next == null || next.trim().isEmpty || !mounted) return;
    final clean = next.trim();
    final nextRoot = _doc.root.title == _doc.title
        ? _doc.root.copyWith(title: clean)
        : _doc.root;
    _applyMutation(_doc.copyWith(title: clean, root: nextRoot));
  }

  Future<void> _exportPng() async {
    try {
      final paper = PaperPalette.of(context);
      final bytes = await exportMindMapPng(_doc, paper: paper);
      final safeStem = sanitizeFileName(_doc.title);
      final path = await FilePicker.platform.saveFile(
        fileName: '$safeStem.png',
        type: FileType.custom,
        allowedExtensions: const ['png'],
        bytes: bytes,
      );
      if (path == null) return;
      if (!Platform.isAndroid) {
        await File(path).writeAsBytes(bytes, flush: true);
      }
      if (mounted) _toast(uiLabel(context, 'Exported HD Mind Map PNG'));
    } catch (error) {
      if (mounted) _toast('$error');
    }
  }

  Future<void> _exportMarkdown() async {
    try {
      final md = exportMindMapForAiMarkdown(_doc);
      final bytes = Uint8List.fromList(utf8.encode(md));
      final safeStem = sanitizeFileName(_doc.title);
      final path = await FilePicker.platform.saveFile(
        fileName: '$safeStem.md',
        type: FileType.custom,
        allowedExtensions: const ['md'],
        bytes: bytes,
      );
      if (path == null) return;
      if (!Platform.isAndroid) {
        await File(path).writeAsBytes(bytes, flush: true);
      }
      if (mounted) _toast(uiLabel(context, AppText.exported));
    } catch (error) {
      if (mounted) _toast('$error');
    }
  }

  Future<void> _exportDocx() async {
    try {
      final bytes = exportMindMapToDocx(_doc);
      final safeStem = sanitizeFileName(_doc.title);
      final path = await FilePicker.platform.saveFile(
        fileName: '$safeStem.docx',
        type: FileType.custom,
        allowedExtensions: const ['docx'],
        bytes: bytes,
      );
      if (path == null) return;
      if (!Platform.isAndroid) {
        await File(path).writeAsBytes(bytes, flush: true);
      }
      if (mounted) {
        final zh = Localizations.localeOf(context).languageCode == 'zh';
        _toast(zh ? '已导出 Word 脑图大纲' : uiLabel(context, AppText.exported));
      }
    } catch (error) {
      if (mounted) _toast('$error');
    }
  }

  Future<void> _openAiWorkshop() async {
    await showMindMapAiWorkshopSheet(
      context: context,
      document: _doc,
      host: widget.host,
      library: widget.library,
      onApplyResult: _applyWorkshopResult,
    );
  }

  Future<void> _applyWorkshopResult(
    MindMapImportResult result,
    MindMapWorkshopApplyMode mode,
  ) async {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    if (mode == MindMapWorkshopApplyMode.saveAsNew) {
      try {
        var created = await widget.library.createMindMap(
          title: '${result.title} (AI)',
          bookPath: _doc.bookPath,
          initialRoot: result.root,
          crossLinks: result.crossLinks,
          summaries: result.summaries,
        );
        if (result.layoutMode != null &&
            result.layoutMode != MindMapLayoutMode.right) {
          created = await widget.library.saveMindMap(
            created.copyWith(layoutMode: result.layoutMode),
          );
        }
        if (!mounted) return;
        _toast(chinese ? '已另存为新脑图并打开' : 'Saved as new Mind Map');
        await Navigator.pushReplacement(
          context,
          MaterialPageRoute<void>(
            builder: (_) => MindMapPage(
              library: widget.library,
              host: widget.host,
              initialDocument: created,
            ),
          ),
        );
      } catch (e) {
        if (mounted) _toast('$e');
      }
      return;
    }

    _outlineControllers.clear();
    _outlineFocusNodes.clear();
    _multiSelectedIds.clear();
    _applyMutation(
      _doc.copyWith(
        title: result.title,
        layoutMode: result.layoutMode ?? _doc.layoutMode,
        root: result.root,
        crossLinks: result.crossLinks,
        summaries: result.summaries,
      ),
      selectNodeId: result.root.id,
    );
    _toast(
      chinese
          ? '已应用到当前脑图（共 ${result.nodeCount} 个节点，支持撤销）'
          : 'Applied ${result.nodeCount} nodes (undoable)',
    );
  }

  Future<void> _convertToManuscriptNote() async {
    try {
      await _persistNow();
      final created = await widget.library.createNote(
        title: '${_doc.title}（大纲手稿）',
        parent: _doc.bookPath,
      );
      final rawExisting = await widget.library.repo.fs.readString(
        created.relativePath,
      );
      final snap = await widget.library.repo.readNote(created.relativePath);
      final mdBody = _doc.toMarkdown();
      final combined = '${rawExisting.trimRight()}\n\n$mdBody';
      await widget.library.repo.saveRawText(
        created.relativePath,
        combined,
        expectedHash: snap.hash,
        force: true,
      );
      await widget.library.refresh();
      if (!mounted) return;
      _toast(uiLabel(context, 'Converted to Manuscript Note'));
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => NoteEditorPage(
            library: widget.library,
            host: widget.host,
            relativePath: created.relativePath,
          ),
        ),
      );
    } catch (error) {
      if (mounted) _toast('$error');
    }
  }

  Future<void> _confirmDeleteDocument() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const UiText('Delete Mind Map'),
        content: Text(
          uiLabel(ctx, 'Delete this Mind Map? Linked Notes and PDFs remain untouched.'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const UiText(AppText.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    _deletedInSession = true;
    _saveTimer?.cancel();
    _dirty = false;
    await widget.library.deleteMindMap(_doc);
    if (mounted) Navigator.pop(context);
  }

  Future<String?> _promptSingleInput({
    required String title,
    required String hint,
    required String initial,
    bool allowEmpty = false,
  }) async {
    final ctrl = TextEditingController(text: initial);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          onSubmitted: (v) => Navigator.pop(ctx, v),
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () {
              if (!allowEmpty && ctrl.text.trim().isEmpty) return;
              Navigator.pop(ctx, ctrl.text);
            },
            child: const UiText(AppText.save),
          ),
        ],
      ),
    );
    return res;
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _zoomBy(double factor, Size viewport) {
    _transformController.value = mindMapZoomAroundPoint(
      _transformController.value,
      factor: factor,
      focalPoint: Offset(viewport.width / 2, viewport.height / 2),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final scheme = theme.colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final selectedNode = _selectedNodeId != null
        ? _doc.root.findNode(_selectedNodeId!)
        : null;

    return PopScope(
      canPop: !_dirty && !_editing && !_conflictPending,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _exiting) return;
        _exiting = true;
        _canvasKey.currentState?.commitInlineEdit();
        if (_conflictPending) {
          await _resolveMindMapConflict();
        } else {
          await _persistNow();
        }
        _exiting = false;
        if (context.mounted && !_dirty && !_editing && !_conflictPending) {
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        backgroundColor: paper.canvas,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          flexibleSpace: const DesktopTitleBarDragRegion(),
          systemOverlayStyle: recordingSystemOverlayStyle(theme.brightness),
          titleSpacing: 4,
          title: Row(
            children: [
              Flexible(
                child: InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: _renameDocument,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Text(
                      _doc.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SpringSegmentedPill<String>(
                key: const ValueKey('mindmap-mode-switch'),
                compact: true,
                height: 34,
                selected: _viewMode,
                onChanged: (next) {
                  _canvasKey.currentState?.commitInlineEdit();
                  setState(() => _viewMode = next);
                },
                items: [
                  SpringSegmentItem<String>(
                    value: 'map',
                    icon: Icons.account_tree_outlined,
                    selectedIcon: Icons.account_tree_rounded,
                    label: width >= 430 ? uiLabel(context, 'Mind Map') : null,
                    tooltip: uiLabel(context, 'Mind Map'),
                  ),
                  SpringSegmentItem<String>(
                    value: 'outline',
                    icon: Icons.format_list_bulleted_rounded,
                    label: width >= 430 ? uiLabel(context, 'Outline') : null,
                    tooltip: uiLabel(context, 'Outline'),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            if (width >= 520) ...[
              IconButton(
                tooltip: uiLabel(context, AppText.undo),
                visualDensity: VisualDensity.compact,
                onPressed: _undoStack.isEmpty ? null : _undo,
                icon: const Icon(Icons.undo_rounded, size: 19),
              ),
              IconButton(
                tooltip: uiLabel(context, AppText.redo),
                visualDensity: VisualDensity.compact,
                onPressed: _redoStack.isEmpty ? null : _redo,
                icon: const Icon(Icons.redo_rounded, size: 19),
              ),
            ],
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 3),
              child: LiquidDropletPill(
                key: const ValueKey('mindmap-ai-btn'),
                onTap: _openAiWorkshop,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.auto_awesome_rounded,
                      size: 15.5,
                      color: scheme.primary,
                    ),
                    if (width >= 420) ...[
                      const SizedBox(width: 5),
                      Text(
                        Localizations.localeOf(context).languageCode == 'zh'
                            ? 'AI 互通'
                            : 'AI Sync',
                        style: TextStyle(
                          fontSize: 12.2,
                          fontWeight: FontWeight.w600,
                          color: scheme.primary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 3),
              child: LiquidDropletPill(
                key: const ValueKey('mindmap-deck-toggle'),
                selected: _deckOpen,
                onTap: () => setState(() => _deckOpen = !_deckOpen),
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.style_outlined,
                      size: 15.5,
                      color: _deckOpen ? scheme.primary : paper.inkMuted,
                    ),
                    if (width >= 520) ...[
                      const SizedBox(width: 5),
                      Text(
                        uiLabel(context, 'Card Deck'),
                        style: TextStyle(
                          fontSize: 12.2,
                          fontWeight: FontWeight.w600,
                          color: _deckOpen ? scheme.primary : paper.inkMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            CompactMoreMenu<String>(
              key: const ValueKey('mindmap-more-menu'),
              tooltip: uiLabel(context, AppText.moreActions),
              onSelected: (action) {
                switch (action) {
                  case 'undo':
                    _undo();
                  case 'redo':
                    _redo();
                  case 'ai_workshop':
                    _openAiWorkshop();
                  case 'rename':
                    _renameDocument();
                  case 'star':
                    _applyMutation(_doc.copyWith(starred: !_doc.starred));
                  case 'png':
                    _exportPng();
                  case 'md':
                    _exportMarkdown();
                  case 'docx':
                    _exportDocx();
                  case 'to_note':
                    _convertToManuscriptNote();
                  case 'delete':
                    _confirmDeleteDocument();
                }
              },
              itemBuilder: (_) {
                final zh = Localizations.localeOf(context).languageCode == 'zh';
                return [
                  if (width < 520) ...[
                    PopupMenuItem(
                      value: 'undo',
                      enabled: _undoStack.isNotEmpty,
                      child: const UiText(AppText.undo),
                    ),
                    PopupMenuItem(
                      value: 'redo',
                      enabled: _redoStack.isNotEmpty,
                      child: const UiText(AppText.redo),
                    ),
                  ],
                  PopupMenuItem(
                    value: 'ai_workshop',
                    child: Text(zh ? 'AI 评价与导入导出' : 'AI Review & Sync'),
                  ),
                  const PopupMenuItem(
                    value: 'rename',
                    child: UiText('Rename Mind Map'),
                  ),
                  PopupMenuItem(
                    value: 'star',
                    child: UiText(
                      _doc.starred
                          ? AppText.removeFromFavorites
                          : AppText.addToFavorites,
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'png',
                    child: UiText('Export HD PNG'),
                  ),
                  const PopupMenuItem(
                    value: 'md',
                    child: UiText('Export Markdown Outline'),
                  ),
                  PopupMenuItem(
                    value: 'docx',
                    child: Text(zh ? '导出 Word (.docx)' : 'Export Word (.docx)'),
                  ),
                  const PopupMenuItem(
                    value: 'to_note',
                    child: UiText('Convert to Manuscript Note'),
                  ),
                  const PopupMenuItem(
                    value: 'delete',
                    child: UiText('Delete Mind Map'),
                  ),
                ];
              },
            ),
            const SizedBox(width: 4),
            const DesktopWindowControls(inAppBar: true),
          ],
        ),
        body: Column(
          children: [
            Expanded(
              child: _viewMode == 'map'
                  ? _buildCanvasWorkspace(context, selectedNode, paper, scheme)
                  : _buildOutlineWorkspace(context, paper, scheme),
            ),
            if (_deckOpen)
              MindMapDeckSheet(
                repo: widget.library.repo,
                bookPath: _doc.bookPath,
                initialEntries:
                    (widget.library.notebook ?? '') == _doc.bookPath &&
                        widget.library.query.trim().isEmpty
                    ? widget.library.entries
                    : null,
                onAddMaterial: (mat) => _addMaterialFromDeck(mat),
                onClose: () => setState(() => _deckOpen = false),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCanvasWorkspace(
    BuildContext context,
    MindMapNode? selectedNode,
    PaperPalette paper,
    ColorScheme scheme,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = Size(constraints.maxWidth, constraints.maxHeight);
        if (!_centeredOnce && viewport.width > 0 && viewport.height > 0) {
          _centeredOnce = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _canvasKey.currentState?.centerContent(viewport);
          });
        }

        return Stack(
          children: [
            Positioned.fill(
              child: MindMapCanvasView(
                key: _canvasKey,
                document: _doc,
                layout: _layout,
                selectedNodeId: _selectedNodeId,
                multiSelectedSiblingIds: _multiSelectedIds,
                linkingFromNodeId: _linkingFromNodeId,
                transformationController: _transformController,
                onViewportChanged: () {},
                onSelectNode: _onSelectNode,
                onToggleMultiSelectNode: _onToggleMultiSelect,
                onEditingChanged: (value) {
                  setState(() => _editing = value);
                  if (!value && !_dirty && _pendingExternalReload) {
                    unawaited(_reloadFromDiskNow());
                  }
                },
                onRenameNode: (id, nextTitle) {
                  final updatedRoot = _doc.root.updateById(
                    id,
                    (n) => n.copyWith(title: nextTitle),
                  );
                  _applyMutation(_doc.copyWith(root: updatedRoot));
                },
                onToggleCollapse: _toggleCollapse,
                onMoveNode: (action) {
                  final moved = _doc.root.moveNodeToIndex(
                    draggedId: action.draggedId,
                    targetParentId: action.targetParentId,
                    insertIndex: action.insertIndex,
                    newDirection: action.newDirection,
                    clearDirection: action.clearDirection,
                  );
                  _applyMutation(
                    _doc.copyWith(root: moved),
                    selectNodeId: action.draggedId,
                  );
                },
                onDropDeckMaterial: _addMaterialFromDeck,
                onTapAnchor: _jumpToAnchor,
                onTapCrossLink: _editCrossLink,
                onTapSummaryGroup: _createOrEditSummaryBracket,
              ),
            ),
            if (_linkingFromNodeId != null)
              Positioned(
                top: 12,
                left: 16,
                right: 16,
                child: Center(
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: paper.cinnabar.withValues(alpha: 0.14),
                      shape: const StadiumBorder(),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.timeline_rounded,
                            size: 16,
                            color: paper.cinnabar,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              uiLabel(
                                context,
                                'Tap another branch node to link...',
                              ),
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: paper.ink,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          GestureDetector(
                            onTap: () =>
                                setState(() => _linkingFromNodeId = null),
                            child: Icon(
                              Icons.close_rounded,
                              size: 16,
                              color: paper.inkMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              )
            else if (selectedNode != null)
              Positioned(
                top: 10,
                left: 12,
                right: 12,
                child: Center(
                  child: _buildFloatingNodeToolbar(
                    context,
                    selectedNode,
                    paper,
                    scheme,
                  ),
                ),
              ),
            Positioned(
              right: 16,
              bottom: 16,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: paper.surfacePillWhiteTop.withValues(alpha: 0.94),
                  shape: StadiumBorder(
                    side: BorderSide(
                      color: paper.specularTopColor.withValues(alpha: 0.72),
                    ),
                  ),
                  shadows: paper.waterDropPillShadows,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: uiLabel(context, 'Zoom Out'),
                        onPressed: () => _zoomBy(0.85, viewport),
                        icon: const Icon(Icons.remove_rounded, size: 17),
                      ),
                      ValueListenableBuilder<Matrix4>(
                        valueListenable: _transformController,
                        builder: (context, matrix, _) {
                          final pct = (mindMapMatrixScale(matrix) * 100)
                              .round();
                          return Text(
                            '$pct%',
                            style: EditorialStyle.tabular(
                              TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: paper.inkMuted,
                              ),
                            ),
                          );
                        },
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: uiLabel(context, 'Zoom In'),
                        onPressed: () => _zoomBy(1.18, viewport),
                        icon: const Icon(Icons.add_rounded, size: 17),
                      ),
                      IconButton(
                        key: const ValueKey('mindmap-center-btn'),
                        visualDensity: VisualDensity.compact,
                        tooltip: uiLabel(context, 'Center Map'),
                        onPressed: () =>
                            _canvasKey.currentState?.centerContent(viewport),
                        icon: const Icon(
                          Icons.center_focus_strong_rounded,
                          size: 17,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildFloatingNodeToolbar(
    BuildContext context,
    MindMapNode node,
    PaperPalette paper,
    ColorScheme scheme,
  ) {
    final isRoot = node.id == _doc.root.id;
    final isTopBranch =
        !isRoot && _doc.root.children.any((c) => c.id == node.id);
    final chinese = Localizations.localeOf(context).languageCode == 'zh';

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DecoratedBox(
        key: const ValueKey('mindmap-node-toolbar'),
        decoration: ShapeDecoration(
          color: paper.surfacePillWhiteTop.withValues(alpha: 0.94),
          shape: StadiumBorder(
            side: BorderSide(
              color: paper.specularTopColor.withValues(alpha: 0.72),
            ),
          ),
          shadows: paper.waterDropPillShadows,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _toolbarAction(
                key: const ValueKey('mindmap-add-child'),
                icon: Icons.subdirectory_arrow_right_rounded,
                label: uiLabel(context, '+ Child'),
                onTap: () => _addChildNode(node.id),
                paper: paper,
              ),
              if (!isRoot)
                _toolbarAction(
                  key: const ValueKey('mindmap-add-sibling'),
                  icon: Icons.add_rounded,
                  label: uiLabel(context, '+ Sibling'),
                  onTap: () => _addSiblingNode(node.id),
                  paper: paper,
                ),
              _toolbarAction(
                key: const ValueKey('mindmap-edit-backside'),
                icon: Icons.flip_to_back_rounded,
                label: uiLabel(context, 'Backside'),
                onTap: () => _openBacksideAndAnchorSheet(node),
                paper: paper,
              ),
              if (isRoot) ...[
                const SizedBox(width: 2),
                _buildRootLayoutModeMenu(context, chinese, paper, scheme),
              ] else if (isTopBranch) ...[
                const SizedBox(width: 4),
                _buildBranchDirectionSwitcher(
                  node,
                  chinese: chinese,
                  paper: paper,
                  scheme: scheme,
                ),
              ],
              const SizedBox(width: 4),
              for (final tone in MindMapTone.values)
                GestureDetector(
                  onTap: () => _setSelectedTone(tone),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3.5),
                    child: Container(
                      width: node.tone == tone ? 16 : 13,
                      height: node.tone == tone ? 16 : 13,
                      decoration: BoxDecoration(
                        color: mindMapToneColor(tone, paper),
                        shape: BoxShape.circle,
                        boxShadow: node.tone == tone
                            ? [
                                BoxShadow(
                                  color: mindMapToneColor(
                                    tone,
                                    paper,
                                  ).withValues(alpha: 0.45),
                                  blurRadius: 6,
                                ),
                              ]
                            : null,
                      ),
                    ),
                  ),
                ),
              const SizedBox(width: 4),
              if (node.children.isNotEmpty)
                _toolbarAction(
                  icon: node.collapsed
                      ? Icons.unfold_more_rounded
                      : Icons.unfold_less_rounded,
                  label: node.collapsed
                      ? uiLabel(context, 'Expand')
                      : uiLabel(context, 'Fold'),
                  onTap: () => _toggleCollapse(node.id),
                  paper: paper,
                ),
              _toolbarAction(
                key: const ValueKey('mindmap-start-link'),
                icon: Icons.timeline_rounded,
                label: uiLabel(context, 'Link'),
                onTap: () => setState(() => _linkingFromNodeId = node.id),
                paper: paper,
              ),
              if (!isRoot)
                _toolbarAction(
                  key: const ValueKey('mindmap-add-summary'),
                  icon: Icons.data_object_rounded,
                  label: uiLabel(context, 'Summary'),
                  onTap: _createOrEditSummaryBracket,
                  paper: paper,
                ),
              if (!isRoot)
                _toolbarAction(
                  key: const ValueKey('mindmap-delete-node'),
                  icon: Icons.delete_outline_rounded,
                  label: null,
                  color: paper.cinnabar,
                  onTap: _deleteSelectedNode,
                  paper: paper,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRootLayoutModeMenu(
    BuildContext context,
    bool chinese,
    PaperPalette paper,
    ColorScheme scheme,
  ) {
    String labelFor(MindMapLayoutMode mode) => switch (mode) {
      MindMapLayoutMode.right => chinese ? '向右' : 'Right',
      MindMapLayoutMode.left => chinese ? '向左' : 'Left',
      MindMapLayoutMode.down => chinese ? '向下' : 'Down',
      MindMapLayoutMode.up => chinese ? '向上' : 'Up',
      MindMapLayoutMode.balanced => chinese ? '左右对称' : 'Balanced',
      MindMapLayoutMode.radial => chinese ? '四向发散' : '4-Way',
    };
    IconData iconFor(MindMapLayoutMode mode) => switch (mode) {
      MindMapLayoutMode.right => Icons.arrow_forward_rounded,
      MindMapLayoutMode.left => Icons.arrow_back_rounded,
      MindMapLayoutMode.down => Icons.arrow_downward_rounded,
      MindMapLayoutMode.up => Icons.arrow_upward_rounded,
      MindMapLayoutMode.balanced => Icons.compare_arrows_rounded,
      MindMapLayoutMode.radial => Icons.open_with_rounded,
    };

    return PopupMenuButton<MindMapLayoutMode>(
      key: const ValueKey('mindmap-layout-mode-btn'),
      tooltip: chinese ? '整图生长方位预设' : 'Map Growth Direction',
      initialValue: _doc.layoutMode,
      onSelected: _setLayoutMode,
      itemBuilder: (_) => [
        for (final mode in MindMapLayoutMode.values)
          PopupMenuItem<MindMapLayoutMode>(
            key: ValueKey('mindmap-layout-mode-${mode.name}'),
            value: mode,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  iconFor(mode),
                  size: 16,
                  color: _doc.layoutMode == mode
                      ? scheme.primary
                      : paper.inkMuted,
                ),
                const SizedBox(width: 8),
                Text(
                  labelFor(mode),
                  style: TextStyle(
                    fontWeight: _doc.layoutMode == mode
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: _doc.layoutMode == mode
                        ? scheme.primary
                        : paper.ink,
                  ),
                ),
              ],
            ),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(iconFor(_doc.layoutMode), size: 16, color: scheme.primary),
            const SizedBox(width: 4),
            Text(
              labelFor(_doc.layoutMode),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: scheme.primary,
              ),
            ),
            Icon(
              Icons.arrow_drop_down_rounded,
              size: 16,
              color: scheme.primary,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBranchDirectionSwitcher(
    MindMapNode node, {
    required bool chinese,
    required PaperPalette paper,
    required ColorScheme scheme,
  }) {
    final current = _doc.resolveNodeDirection(node.id);
    const items = <(MindMapDirection, String, String)>[
      (MindMapDirection.up, '↑ 上', '↑ Up'),
      (MindMapDirection.down, '↓ 下', '↓ Down'),
      (MindMapDirection.left, '← 左', '← Left'),
      (MindMapDirection.right, '→ 右', '→ Right'),
    ];
    return DecoratedBox(
      key: const ValueKey('mindmap-branch-dir-group'),
      decoration: BoxDecoration(
        color: paper.subtleFill,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (dir, zhLabel, enLabel) in items)
              GestureDetector(
                key: ValueKey('mindmap-branch-dir-${dir.name}'),
                onTap: () => _setBranchDirection(node.id, dir),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: current == dir
                        ? paper.sheet
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: current == dir ? paper.cardShadows : null,
                  ),
                  child: Text(
                    chinese ? zhLabel : enLabel,
                    style: TextStyle(
                      fontSize: 11.2,
                      fontWeight:
                          current == dir ? FontWeight.w700 : FontWeight.w500,
                      color:
                          current == dir ? scheme.primary : paper.inkMuted,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _toolbarAction({
    Key? key,
    required IconData icon,
    required String? label,
    required VoidCallback onTap,
    required PaperPalette paper,
    Color? color,
  }) {
    final fg = color ?? paper.ink;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: fg),
              if (label != null) ...[
                const SizedBox(width: 4),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildOutlineWorkspace(
    BuildContext context,
    PaperPalette paper,
    ColorScheme scheme,
  ) {
    final entries = _doc.root.flattenOutline(respectCollapsed: true);
    final activeIds = entries.map((e) => e.node.id).toSet();
    _outlineControllers.removeWhere((id, ctrl) {
      if (!activeIds.contains(id)) {
        ctrl.dispose();
        return true;
      }
      return false;
    });

    return ListView.builder(
      key: const ValueKey('mindmap-outline-list'),
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 88),
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final entry = entries[index];
        final node = entry.node;
        final isRoot = entry.depth == 0;
        final tone = mindMapToneColor(node.tone, paper);
        final ctrl = _outlineControllers.putIfAbsent(
          node.id,
          () => TextEditingController(text: node.title),
        );
        if (ctrl.text != node.title &&
            !(_outlineFocusNodes[node.id]?.hasFocus ?? false)) {
          ctrl.text = node.title;
        }
        final focus = _outlineFocusNodes.putIfAbsent(
          node.id,
          () => FocusNode(),
        );

        return Padding(
          padding: EdgeInsets.only(
            left: (entry.depth * 22.0).clamp(0.0, 132.0),
            bottom: 8,
          ),
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: isRoot
                  ? Color.alphaBlend(tone.withValues(alpha: 0.05), paper.sheet)
                  : paper.sheet,
              shape: squircleShape(
                isRoot ? 20 : 16,
                side: BorderSide(
                  color: isRoot
                      ? tone.withValues(alpha: 0.28)
                      : paper.hairline,
                ),
              ),
              shadows: paper.cardShadows,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (node.children.isNotEmpty)
                        GestureDetector(
                          onTap: () => _toggleCollapse(node.id),
                          child: Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: Icon(
                              node.collapsed
                                  ? Icons.chevron_right_rounded
                                  : Icons.expand_more_rounded,
                              size: 18,
                              color: paper.inkMuted,
                            ),
                          ),
                        )
                      else
                        Padding(
                          padding: const EdgeInsets.only(left: 4, right: 10),
                          child: Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: tone,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                      Expanded(
                        child: TextField(
                          key: ValueKey('outline-input-${node.id}'),
                          controller: ctrl,
                          focusNode: focus,
                          textInputAction: TextInputAction.next,
                          style: TextStyle(
                            fontSize: isRoot ? 16 : 14,
                            fontWeight: isRoot
                                ? FontWeight.w700
                                : FontWeight.w600,
                            color: paper.ink,
                          ),
                          decoration: const InputDecoration(
                            isDense: true,
                            filled: false,
                            contentPadding: EdgeInsets.symmetric(vertical: 4),
                            border: InputBorder.none,
                          ),
                          onChanged: (value) {
                            final clean = value.trim();
                            if (clean.isEmpty) return;
                            final updatedRoot = _doc.root.updateById(
                              node.id,
                              (n) => n.copyWith(title: value),
                            );
                            _applyMutation(
                              _doc.copyWith(root: updatedRoot),
                              recordUndo: false,
                            );
                          },
                          onSubmitted: (_) {
                            if (isRoot) {
                              _addChildNode(node.id);
                            } else {
                              _addSiblingNode(node.id);
                            }
                          },
                        ),
                      ),
                      if (!isRoot) ...[
                        IconButton(
                          key: ValueKey('outline-outdent-${node.id}'),
                          visualDensity: VisualDensity.compact,
                          tooltip: uiLabel(context, 'Outdent'),
                          onPressed: entry.depth <= 1
                              ? null
                              : () {
                                  final moved = _doc.root.outdentNode(node.id);
                                  _applyMutation(_doc.copyWith(root: moved));
                                },
                          icon: const Icon(
                            Icons.format_indent_decrease_rounded,
                            size: 17,
                          ),
                        ),
                        IconButton(
                          key: ValueKey('outline-indent-${node.id}'),
                          visualDensity: VisualDensity.compact,
                          tooltip: uiLabel(context, 'Indent'),
                          onPressed: entry.siblingIndex == 0
                              ? null
                              : () {
                                  final moved = _doc.root.indentNode(node.id);
                                  _applyMutation(_doc.copyWith(root: moved));
                                },
                          icon: const Icon(
                            Icons.format_indent_increase_rounded,
                            size: 17,
                          ),
                        ),
                      ],
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: uiLabel(context, 'Backside'),
                        onPressed: () => _openBacksideAndAnchorSheet(node),
                        icon: Icon(
                          node.hasBacksideNote
                              ? Icons.sticky_note_2_rounded
                              : Icons.sticky_note_2_outlined,
                          size: 17,
                          color: node.hasBacksideNote
                              ? scheme.primary
                              : paper.inkSubtle,
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: uiLabel(context, '+ Child'),
                        onPressed: () => _addChildNode(node.id),
                        icon: const Icon(Icons.add_rounded, size: 18),
                      ),
                    ],
                  ),
                  if (node.hasBacksideNote || node.hasAnchor)
                    Padding(
                      padding: const EdgeInsets.only(left: 22, top: 2),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (node.hasBacksideNote)
                            Text(
                              node.backsideNote,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: paper.inkMuted,
                              ),
                            ),
                          if (node.hasAnchor)
                            GestureDetector(
                              onTap: () => _jumpToAnchor(node),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: paper.subtleFill,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  node.anchor!.pageNumber != null
                                      ? 'PDF · P.${node.anchor!.pageNumber}'
                                      : uiLabel(context, 'Open Source'),
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: scheme.primary,
                                  ),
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
        );
      },
    );
  }
}
