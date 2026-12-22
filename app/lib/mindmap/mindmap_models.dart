import 'dart:convert';

import '../util/hash.dart';

class UnsupportedMindMapVersionException extends FormatException {
  const UnsupportedMindMapVersionException(this.version)
    : super('Unsupported mind map version: $version');

  final int version;
}

enum MindMapTone {
  pine,
  amber,
  indigo,
  cinnabar;

  static MindMapTone fromName(String? value) {
    return switch (value) {
      'amber' => MindMapTone.amber,
      'indigo' => MindMapTone.indigo,
      'cinnabar' => MindMapTone.cinnabar,
      _ => MindMapTone.pine,
    };
  }
}

enum MindMapDropRelation { inside, before, after }

enum MindMapDirection {
  right,
  left,
  down,
  up;

  bool get isHorizontal => this == right || this == left;
  bool get isVertical => this == down || this == up;
  int get sign => (this == right || this == down) ? 1 : -1;

  static MindMapDirection? tryFromName(String? value) {
    return switch (value) {
      'right' => MindMapDirection.right,
      'left' => MindMapDirection.left,
      'down' => MindMapDirection.down,
      'up' => MindMapDirection.up,
      _ => null,
    };
  }
}

enum MindMapLayoutMode {
  right,
  left,
  down,
  up,
  balanced,
  radial;

  static bool isKnownName(String? value) {
    return switch (value) {
      'right' || 'left' || 'down' || 'up' || 'balanced' || 'radial' => true,
      _ => false,
    };
  }

  static MindMapLayoutMode fromName(String? value) {
    return switch (value) {
      'left' => MindMapLayoutMode.left,
      'down' => MindMapLayoutMode.down,
      'up' => MindMapLayoutMode.up,
      'balanced' => MindMapLayoutMode.balanced,
      'radial' => MindMapLayoutMode.radial,
      _ => MindMapLayoutMode.right,
    };
  }
}

class MindMapSourceAnchor {
  const MindMapSourceAnchor({
    this.noteId,
    this.notePath,
    this.audioId,
    this.audioPath,
    this.pdfPath,
    this.pageNumber,
    this.sourceTitle = '',
    this.excerpt = '',
    this.extra = const {},
  });

  final String? noteId;
  final String? notePath;
  final String? audioId;
  final String? audioPath;
  final String? pdfPath;
  final int? pageNumber;
  final String sourceTitle;
  final String excerpt;
  final Map<String, dynamic> extra;

  bool get hasNote => notePath != null && notePath!.isNotEmpty;
  bool get hasAudio =>
      (audioId != null && audioId!.isNotEmpty) ||
      (audioPath != null && audioPath!.isNotEmpty);
  bool get hasPdf => pdfPath != null && pdfPath!.isNotEmpty;
  bool get isEmpty =>
      !hasNote &&
      (noteId == null || noteId!.isEmpty) &&
      !hasAudio &&
      !hasPdf &&
      excerpt.trim().isEmpty;

  MindMapSourceAnchor copyWith({
    String? noteId,
    bool clearNoteId = false,
    String? notePath,
    bool clearNotePath = false,
    String? audioId,
    bool clearAudioId = false,
    String? audioPath,
    bool clearAudioPath = false,
    String? pdfPath,
    bool clearPdfPath = false,
    int? pageNumber,
    bool clearPageNumber = false,
    String? sourceTitle,
    String? excerpt,
    Map<String, dynamic>? extra,
  }) {
    return MindMapSourceAnchor(
      noteId: clearNoteId ? null : (noteId ?? this.noteId),
      notePath: clearNotePath ? null : (notePath ?? this.notePath),
      audioId: clearAudioId ? null : (audioId ?? this.audioId),
      audioPath: clearAudioPath ? null : (audioPath ?? this.audioPath),
      pdfPath: clearPdfPath ? null : (pdfPath ?? this.pdfPath),
      pageNumber: clearPageNumber ? null : (pageNumber ?? this.pageNumber),
      sourceTitle: sourceTitle ?? this.sourceTitle,
      excerpt: excerpt ?? this.excerpt,
      extra: extra ?? this.extra,
    );
  }

  MindMapSourceAnchor rebasePaths(
    String from,
    String to, {
    required bool isBook,
  }) {
    String? remap(String? path) {
      if (path == null || path.isEmpty) return path;
      if (path == from) return to;
      if (isBook && path.startsWith('$from/')) {
        return '$to${path.substring(from.length)}';
      }
      return path;
    }

    final nextNote = remap(notePath);
    final nextPdf = remap(pdfPath);
    if (nextNote == notePath && nextPdf == pdfPath) return this;
    return copyWith(notePath: nextNote, pdfPath: nextPdf);
  }

  Map<String, dynamic> toJson() => {
    ...extra,
    if (noteId != null && noteId!.isNotEmpty) 'noteId': noteId,
    if (notePath != null && notePath!.isNotEmpty) 'notePath': notePath,
    if (audioId != null && audioId!.isNotEmpty) 'audioId': audioId,
    if (audioPath != null && audioPath!.isNotEmpty) 'audioPath': audioPath,
    if (pdfPath != null && pdfPath!.isNotEmpty) 'pdfPath': pdfPath,
    if (pageNumber != null && pageNumber! > 0) 'pageNumber': pageNumber,
    if (sourceTitle.isNotEmpty) 'sourceTitle': sourceTitle,
    if (excerpt.isNotEmpty) 'excerpt': excerpt,
  };

  static MindMapSourceAnchor? fromJson(Object? raw) {
    if (raw is! Map) return null;
    const known = {
      'noteId',
      'notePath',
      'audioId',
      'audioPath',
      'pdfPath',
      'pageNumber',
      'sourceTitle',
      'excerpt',
    };
    final extra = <String, dynamic>{};
    for (final entry in raw.entries) {
      final key = '${entry.key}';
      if (!known.contains(key)) extra[key] = entry.value;
    }
    return MindMapSourceAnchor(
      noteId: raw['noteId'] is String ? raw['noteId'] as String : null,
      notePath: raw['notePath'] is String ? raw['notePath'] as String : null,
      audioId: raw['audioId'] is String ? raw['audioId'] as String : null,
      audioPath: raw['audioPath'] is String ? raw['audioPath'] as String : null,
      pdfPath: raw['pdfPath'] is String ? raw['pdfPath'] as String : null,
      pageNumber: raw['pageNumber'] is num
          ? (raw['pageNumber'] as num).toInt()
          : null,
      sourceTitle: raw['sourceTitle'] is String
          ? raw['sourceTitle'] as String
          : '',
      excerpt: raw['excerpt'] is String ? raw['excerpt'] as String : '',
      extra: extra,
    );
  }
}

class MindMapOutlineEntry {
  const MindMapOutlineEntry({
    required this.node,
    required this.depth,
    required this.parentId,
    required this.siblingIndex,
    required this.siblingCount,
  });

  final MindMapNode node;
  final int depth;
  final String? parentId;
  final int siblingIndex;
  final int siblingCount;
}

class MindMapNode {
  const MindMapNode({
    required this.id,
    required this.title,
    this.backsideNote = '',
    this.tone = MindMapTone.pine,
    this.direction,
    this.collapsed = false,
    this.offsetX = 0,
    this.offsetY = 0,
    this.anchor,
    this.children = const [],
    this.extra = const {},
  });

  final String id;
  final String title;
  final String backsideNote;
  final MindMapTone tone;
  final MindMapDirection? direction;
  final bool collapsed;
  final double offsetX;
  final double offsetY;
  final MindMapSourceAnchor? anchor;
  final List<MindMapNode> children;
  final Map<String, dynamic> extra;

  bool get hasBacksideNote => backsideNote.trim().isNotEmpty;
  bool get hasAnchor => anchor != null && !anchor!.isEmpty;

  int get totalNodeCount {
    var total = 1;
    for (final child in children) {
      total += child.totalNodeCount;
    }
    return total;
  }

  int get maxDepth {
    if (children.isEmpty) return 0;
    var deepest = 0;
    for (final child in children) {
      final d = child.maxDepth + 1;
      if (d > deepest) deepest = d;
    }
    return deepest;
  }

  MindMapNode copyWith({
    String? id,
    String? title,
    String? backsideNote,
    MindMapTone? tone,
    MindMapDirection? direction,
    bool clearDirection = false,
    bool? collapsed,
    double? offsetX,
    double? offsetY,
    MindMapSourceAnchor? anchor,
    bool clearAnchor = false,
    List<MindMapNode>? children,
    Map<String, dynamic>? extra,
  }) {
    var nextExtra = extra ?? this.extra;
    if ((direction != null || clearDirection) &&
        nextExtra.containsKey('direction')) {
      nextExtra = Map<String, dynamic>.from(nextExtra)..remove('direction');
    }
    return MindMapNode(
      id: id ?? this.id,
      title: title ?? this.title,
      backsideNote: backsideNote ?? this.backsideNote,
      tone: tone ?? this.tone,
      direction: clearDirection ? null : (direction ?? this.direction),
      collapsed: collapsed ?? this.collapsed,
      offsetX: offsetX ?? this.offsetX,
      offsetY: offsetY ?? this.offsetY,
      anchor: clearAnchor ? null : (anchor ?? this.anchor),
      children: children != null ? List.unmodifiable(children) : this.children,
      extra: nextExtra,
    );
  }

  Set<String> collectIds([Set<String>? target]) {
    final ids = target ?? <String>{};
    ids.add(id);
    for (final child in children) {
      child.collectIds(ids);
    }
    return ids;
  }

  bool containsNode(String targetId) {
    if (id == targetId) return true;
    for (final child in children) {
      if (child.containsNode(targetId)) return true;
    }
    return false;
  }

  MindMapNode? findNode(String targetId) {
    if (id == targetId) return this;
    for (final child in children) {
      final found = child.findNode(targetId);
      if (found != null) return found;
    }
    return null;
  }

  MindMapNode? findParent(String targetId) {
    for (final child in children) {
      if (child.id == targetId) return this;
      final found = child.findParent(targetId);
      if (found != null) return found;
    }
    return null;
  }

  MindMapNode? findTopLevelBranch(String targetId) {
    if (id == targetId) return null;
    for (final child in children) {
      if (child.containsNode(targetId)) return child;
    }
    return null;
  }

  List<MindMapOutlineEntry> flattenOutline({bool respectCollapsed = false}) {
    final list = <MindMapOutlineEntry>[];
    void walk(
      MindMapNode current,
      int depth,
      String? parentId,
      int index,
      int count,
    ) {
      list.add(
        MindMapOutlineEntry(
          node: current,
          depth: depth,
          parentId: parentId,
          siblingIndex: index,
          siblingCount: count,
        ),
      );
      if (respectCollapsed && current.collapsed) return;
      for (var i = 0; i < current.children.length; i++) {
        walk(
          current.children[i],
          depth + 1,
          current.id,
          i,
          current.children.length,
        );
      }
    }

    walk(this, 0, null, 0, 1);
    return list;
  }

  MindMapNode updateById(
    String targetId,
    MindMapNode Function(MindMapNode node) updater,
  ) {
    if (id == targetId) return updater(this);
    var changed = false;
    final nextChildren = <MindMapNode>[];
    for (final child in children) {
      final updated = child.updateById(targetId, updater);
      if (!identical(updated, child)) changed = true;
      nextChildren.add(updated);
    }
    return changed ? copyWith(children: nextChildren) : this;
  }

  MindMapNode addChildTo(String parentId, MindMapNode child, {int? index}) {
    return updateById(parentId, (parent) {
      final next = List<MindMapNode>.from(parent.children);
      final pos = index == null ? next.length : index.clamp(0, next.length);
      next.insert(pos, child);
      return parent.copyWith(collapsed: false, children: next);
    });
  }

  MindMapNode addSiblingNear(
    String siblingId,
    MindMapNode sibling, {
    bool before = false,
  }) {
    if (id == siblingId) {
      return addChildTo(id, sibling);
    }
    final parent = findParent(siblingId);
    if (parent == null) return this;
    final idx = parent.children.indexWhere((c) => c.id == siblingId);
    if (idx < 0) return this;
    return addChildTo(parent.id, sibling, index: before ? idx : idx + 1);
  }

  (MindMapNode, MindMapNode?) removeById(String targetId) {
    if (id == targetId) return (this, null);
    MindMapNode? removed;
    MindMapNode walk(MindMapNode current) {
      var changed = false;
      final next = <MindMapNode>[];
      for (final child in current.children) {
        if (child.id == targetId) {
          removed = child;
          changed = true;
          continue;
        }
        final updated = walk(child);
        if (!identical(updated, child)) changed = true;
        next.add(updated);
      }
      return changed ? current.copyWith(children: next) : current;
    }

    return (walk(this), removed);
  }

  MindMapNode moveNode({
    required String draggedId,
    required String targetId,
    required MindMapDropRelation relation,
  }) {
    if (draggedId == id || draggedId == targetId) return this;
    final dragged = findNode(draggedId);
    if (dragged == null || dragged.containsNode(targetId)) return this;
    final (withoutDragged, removed) = removeById(draggedId);
    if (removed == null) return this;
    final resetNode = removed.copyWith(offsetX: 0, offsetY: 0);
    return switch (relation) {
      MindMapDropRelation.inside => withoutDragged.addChildTo(
        targetId,
        resetNode,
      ),
      MindMapDropRelation.before =>
        targetId == withoutDragged.id
            ? withoutDragged.addChildTo(targetId, resetNode, index: 0)
            : withoutDragged.addSiblingNear(targetId, resetNode, before: true),
      MindMapDropRelation.after =>
        targetId == withoutDragged.id
            ? withoutDragged.addChildTo(targetId, resetNode)
            : withoutDragged.addSiblingNear(targetId, resetNode, before: false),
    };
  }

  MindMapNode moveNodeToIndex({
    required String draggedId,
    required String targetParentId,
    int? insertIndex,
    MindMapDirection? newDirection,
    bool clearDirection = false,
  }) {
    if (draggedId == id || draggedId == targetParentId) return this;
    final dragged = findNode(draggedId);
    if (dragged == null || dragged.containsNode(targetParentId)) return this;
    final (withoutDragged, removed) = removeById(draggedId);
    if (removed == null) return this;
    final resetNode = removed.copyWith(
      offsetX: 0,
      offsetY: 0,
      direction: newDirection,
      clearDirection: clearDirection,
    );
    return withoutDragged.addChildTo(
      targetParentId,
      resetNode,
      index: insertIndex,
    );
  }

  MindMapNode indentNode(String targetId) {
    if (id == targetId) return this;
    final parent = findParent(targetId);
    if (parent == null) return this;
    final idx = parent.children.indexWhere((c) => c.id == targetId);
    if (idx <= 0) return this;
    final prevSibling = parent.children[idx - 1];
    return moveNode(
      draggedId: targetId,
      targetId: prevSibling.id,
      relation: MindMapDropRelation.inside,
    );
  }

  MindMapNode outdentNode(String targetId) {
    if (id == targetId) return this;
    final parent = findParent(targetId);
    if (parent == null || parent.id == id) return this;
    return moveNode(
      draggedId: targetId,
      targetId: parent.id,
      relation: MindMapDropRelation.after,
    );
  }

  MindMapNode rebasePaths(String from, String to, {required bool isBook}) {
    final nextAnchor = anchor?.rebasePaths(from, to, isBook: isBook);
    var changed = !identical(nextAnchor, anchor);
    final nextChildren = <MindMapNode>[];
    for (final child in children) {
      final rebased = child.rebasePaths(from, to, isBook: isBook);
      if (!identical(rebased, child)) changed = true;
      nextChildren.add(rebased);
    }
    return changed
        ? copyWith(anchor: nextAnchor, children: nextChildren)
        : this;
  }

  Map<String, dynamic> toJson() {
    final rawTone = extra['tone'];
    return {
      ...extra,
      'id': id,
      'title': title,
      if (backsideNote.isNotEmpty) 'backsideNote': backsideNote,
      'tone': rawTone is String &&
              rawTone != 'pine' &&
              rawTone != 'amber' &&
              rawTone != 'indigo' &&
              rawTone != 'cinnabar' &&
              tone == MindMapTone.pine
          ? rawTone
          : tone.name,
      if (direction != null) 'direction': direction!.name,
      if (collapsed) 'collapsed': true,
      if (offsetX != 0) 'offsetX': offsetX,
      if (offsetY != 0) 'offsetY': offsetY,
      if (anchor != null && !anchor!.isEmpty) 'anchor': anchor!.toJson(),
      if (children.isNotEmpty)
        'children': [for (final c in children) c.toJson()],
    };
  }

  static MindMapNode fromJson(Object? raw) {
    if (raw is! Map) {
      throw const FormatException('Invalid mind map node');
    }
    final id = raw['id'];
    final title = raw['title'];
    if (id is! String || id.trim().isEmpty || title is! String) {
      throw const FormatException('Mind map node missing id or title');
    }
    const known = {
      'id',
      'title',
      'backsideNote',
      'tone',
      'direction',
      'collapsed',
      'offsetX',
      'offsetY',
      'anchor',
      'children',
    };
    final extra = <String, dynamic>{};
    for (final entry in raw.entries) {
      final key = '${entry.key}';
      if (!known.contains(key)) extra[key] = entry.value;
    }
    final toneStr = raw['tone'] is String ? raw['tone'] as String : null;
    if (toneStr != null &&
        toneStr != 'pine' &&
        toneStr != 'amber' &&
        toneStr != 'indigo' &&
        toneStr != 'cinnabar') {
      extra['tone'] = toneStr;
    }
    final dirStr = raw['direction'] is String
        ? raw['direction'] as String
        : null;
    final parsedDir = MindMapDirection.tryFromName(dirStr);
    if (dirStr != null && dirStr.isNotEmpty && parsedDir == null) {
      extra['direction'] = dirStr;
    }
    final rawChildren = raw['children'];
    final parsedChildren = <MindMapNode>[];
    if (rawChildren is List) {
      for (final item in rawChildren) {
        parsedChildren.add(MindMapNode.fromJson(item));
      }
    }
    return MindMapNode(
      id: id,
      title: title,
      backsideNote: raw['backsideNote'] is String
          ? raw['backsideNote'] as String
          : '',
      tone: MindMapTone.fromName(toneStr),
      direction: parsedDir,
      collapsed: raw['collapsed'] == true,
      offsetX: raw['offsetX'] is num ? (raw['offsetX'] as num).toDouble() : 0,
      offsetY: raw['offsetY'] is num ? (raw['offsetY'] as num).toDouble() : 0,
      anchor: MindMapSourceAnchor.fromJson(raw['anchor']),
      children: List.unmodifiable(parsedChildren),
      extra: extra,
    );
  }
}

class MindMapCrossLink {
  const MindMapCrossLink({
    required this.id,
    required this.fromNodeId,
    required this.toNodeId,
    this.label = '',
    this.extra = const {},
  });

  final String id;
  final String fromNodeId;
  final String toNodeId;
  final String label;
  final Map<String, dynamic> extra;

  MindMapCrossLink copyWith({
    String? id,
    String? fromNodeId,
    String? toNodeId,
    String? label,
    Map<String, dynamic>? extra,
  }) {
    return MindMapCrossLink(
      id: id ?? this.id,
      fromNodeId: fromNodeId ?? this.fromNodeId,
      toNodeId: toNodeId ?? this.toNodeId,
      label: label ?? this.label,
      extra: extra ?? this.extra,
    );
  }

  Map<String, dynamic> toJson() => {
    ...extra,
    'id': id,
    'fromNodeId': fromNodeId,
    'toNodeId': toNodeId,
    if (label.isNotEmpty) 'label': label,
  };

  static MindMapCrossLink? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final from = raw['fromNodeId'];
    final to = raw['toNodeId'];
    if (id is! String || from is! String || to is! String) return null;
    const known = {'id', 'fromNodeId', 'toNodeId', 'label'};
    final extra = <String, dynamic>{};
    for (final entry in raw.entries) {
      final key = '${entry.key}';
      if (!known.contains(key)) extra[key] = entry.value;
    }
    return MindMapCrossLink(
      id: id,
      fromNodeId: from,
      toNodeId: to,
      label: raw['label'] is String ? raw['label'] as String : '',
      extra: extra,
    );
  }
}

class MindMapSummaryGroup {
  const MindMapSummaryGroup({
    required this.id,
    required this.parentNodeId,
    required this.childNodeIds,
    required this.title,
    this.note = '',
    this.tone = MindMapTone.amber,
    this.extra = const {},
  });

  final String id;
  final String parentNodeId;
  final List<String> childNodeIds;
  final String title;
  final String note;
  final MindMapTone tone;
  final Map<String, dynamic> extra;

  MindMapSummaryGroup copyWith({
    String? id,
    String? parentNodeId,
    List<String>? childNodeIds,
    String? title,
    String? note,
    MindMapTone? tone,
    Map<String, dynamic>? extra,
  }) {
    return MindMapSummaryGroup(
      id: id ?? this.id,
      parentNodeId: parentNodeId ?? this.parentNodeId,
      childNodeIds: childNodeIds != null
          ? List.unmodifiable(childNodeIds)
          : this.childNodeIds,
      title: title ?? this.title,
      note: note ?? this.note,
      tone: tone ?? this.tone,
      extra: extra ?? this.extra,
    );
  }

  Map<String, dynamic> toJson() => {
    ...extra,
    'id': id,
    'parentNodeId': parentNodeId,
    'childNodeIds': childNodeIds,
    'title': title,
    if (note.isNotEmpty) 'note': note,
    'tone': tone.name,
  };

  static MindMapSummaryGroup? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final parentId = raw['parentNodeId'];
    final rawIds = raw['childNodeIds'];
    final title = raw['title'];
    if (id is! String ||
        parentId is! String ||
        rawIds is! List ||
        title is! String) {
      return null;
    }
    final childIds = rawIds.whereType<String>().toList();
    if (childIds.isEmpty) return null;
    const known = {
      'id',
      'parentNodeId',
      'childNodeIds',
      'title',
      'note',
      'tone',
    };
    final extra = <String, dynamic>{};
    for (final entry in raw.entries) {
      final key = '${entry.key}';
      if (!known.contains(key)) extra[key] = entry.value;
    }
    return MindMapSummaryGroup(
      id: id,
      parentNodeId: parentId,
      childNodeIds: List.unmodifiable(childIds),
      title: title,
      note: raw['note'] is String ? raw['note'] as String : '',
      tone: MindMapTone.fromName(
        raw['tone'] is String ? raw['tone'] as String : 'amber',
      ),
      extra: extra,
    );
  }
}

class MindMapDocument {
  const MindMapDocument({
    required this.id,
    required this.bookPath,
    this.bookId = '',
    required this.title,
    required this.root,
    this.layoutMode = MindMapLayoutMode.right,
    this.crossLinks = const [],
    this.summaries = const [],
    this.starred = false,
    this.trashedByTrashId,
    required this.createdAt,
    required this.updatedAt,
    this.version = currentVersion,
    this.revision,
    this.priorRevisions = const [],
    this.extra = const {},
  });

  static const currentVersion = 1;
  static final idPattern = RegExp(r'^[a-zA-Z0-9_-]{6,64}$');

  final int version;
  final String id;
  final String bookPath;
  final String bookId;
  final String title;
  final MindMapNode root;
  final MindMapLayoutMode layoutMode;
  final List<MindMapCrossLink> crossLinks;
  final List<MindMapSummaryGroup> summaries;
  final bool starred;
  final String? trashedByTrashId;
  final String createdAt;
  final String updatedAt;
  final String? revision;
  final List<String> priorRevisions;
  final Map<String, dynamic> extra;

  bool get isTrashed =>
      trashedByTrashId != null && trashedByTrashId!.isNotEmpty;
  int get nodeCount => root.totalNodeCount;

  MindMapDirection resolveBranchDirection(
    int topBranchIndex,
    MindMapNode topBranch,
  ) {
    if (topBranch.direction != null) return topBranch.direction!;
    return switch (layoutMode) {
      MindMapLayoutMode.right => MindMapDirection.right,
      MindMapLayoutMode.left => MindMapDirection.left,
      MindMapLayoutMode.down => MindMapDirection.down,
      MindMapLayoutMode.up => MindMapDirection.up,
      MindMapLayoutMode.balanced =>
        topBranchIndex.isEven ? MindMapDirection.right : MindMapDirection.left,
      MindMapLayoutMode.radial => const [
        MindMapDirection.right,
        MindMapDirection.left,
        MindMapDirection.down,
        MindMapDirection.up,
      ][topBranchIndex % 4],
    };
  }

  MindMapDirection resolveNodeDirection(String nodeId) {
    if (nodeId == root.id) {
      return switch (layoutMode) {
        MindMapLayoutMode.left => MindMapDirection.left,
        MindMapLayoutMode.down => MindMapDirection.down,
        MindMapLayoutMode.up => MindMapDirection.up,
        _ => MindMapDirection.right,
      };
    }
    for (var i = 0; i < root.children.length; i++) {
      final branch = root.children[i];
      if (branch.containsNode(nodeId)) {
        return resolveBranchDirection(i, branch);
      }
    }
    return MindMapDirection.right;
  }

  void validate() {
    if (!idPattern.hasMatch(id)) {
      throw const FormatException('Invalid mind map ID');
    }
    if (version > currentVersion) {
      throw UnsupportedMindMapVersionException(version);
    }
    if (title.trim().isEmpty) {
      throw const FormatException('Mind map title cannot be empty');
    }
  }

  MindMapDocument copyWith({
    String? id,
    String? bookPath,
    String? bookId,
    String? title,
    MindMapNode? root,
    MindMapLayoutMode? layoutMode,
    List<MindMapCrossLink>? crossLinks,
    List<MindMapSummaryGroup>? summaries,
    bool? starred,
    String? trashedByTrashId,
    bool clearTrashed = false,
    String? createdAt,
    String? updatedAt,
    String? revision,
    List<String>? priorRevisions,
    Map<String, dynamic>? extra,
  }) {
    var nextExtra = extra ?? this.extra;
    if (layoutMode != null && nextExtra.containsKey('layoutMode')) {
      nextExtra = Map<String, dynamic>.from(nextExtra)..remove('layoutMode');
    }
    return MindMapDocument(
      version: version,
      id: id ?? this.id,
      bookPath: bookPath ?? this.bookPath,
      bookId: bookId ?? this.bookId,
      title: title ?? this.title,
      root: root ?? this.root,
      layoutMode: layoutMode ?? this.layoutMode,
      crossLinks: crossLinks != null
          ? List.unmodifiable(crossLinks)
          : this.crossLinks,
      summaries: summaries != null
          ? List.unmodifiable(summaries)
          : this.summaries,
      starred: starred ?? this.starred,
      trashedByTrashId: clearTrashed
          ? null
          : (trashedByTrashId ?? this.trashedByTrashId),
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      revision: revision ?? this.revision,
      priorRevisions: priorRevisions != null
          ? List.unmodifiable(priorRevisions)
          : this.priorRevisions,
      extra: nextExtra,
    );
  }

  /// Removes cross-links and summary brackets referencing deleted nodes.
  MindMapDocument pruned() {
    final ids = root.collectIds();
    final validLinks = crossLinks
        .where(
          (l) =>
              l.fromNodeId != l.toNodeId &&
              ids.contains(l.fromNodeId) &&
              ids.contains(l.toNodeId),
        )
        .toList();
    final validSummaries = <MindMapSummaryGroup>[];
    for (final s in summaries) {
      final parent = root.findNode(s.parentNodeId);
      if (parent == null) continue;
      final directChildIds = parent.children.map((c) => c.id).toSet();
      final kept = s.childNodeIds.where(directChildIds.contains).toList();
      if (kept.isNotEmpty) {
        validSummaries.add(s.copyWith(childNodeIds: kept));
      }
    }
    return copyWith(crossLinks: validLinks, summaries: validSummaries);
  }

  String toMarkdown() {
    final buf = StringBuffer();
    buf.writeln('# ${title.trim()}');
    buf.writeln();

    void writeNode(MindMapNode node, int depth) {
      if (depth == 0) {
        if (node.title.trim() != title.trim()) {
          buf.writeln('## ${node.title.trim()}');
          buf.writeln();
        }
      } else if (depth == 1) {
        buf.writeln('## ${node.title.trim()}');
      } else {
        final indent = '  ' * (depth - 2);
        buf.writeln('$indent- **${node.title.trim()}**');
      }

      final prefix = depth <= 1 ? '' : '  ' * (depth - 1);
      if (node.hasBacksideNote) {
        for (final line in node.backsideNote.trim().split('\n')) {
          buf.writeln('$prefix> $line');
        }
      }
      final anchor = node.anchor;
      if (anchor != null && !anchor.isEmpty) {
        final citeParts = <String>[];
        if (anchor.sourceTitle.isNotEmpty) citeParts.add(anchor.sourceTitle);
        if (anchor.pageNumber != null && anchor.pageNumber! > 0) {
          citeParts.add('P.${anchor.pageNumber}');
        }
        if (anchor.notePath != null && anchor.notePath!.isNotEmpty) {
          citeParts.add(anchor.notePath!);
        }
        if (citeParts.isNotEmpty) {
          buf.writeln('$prefix> _来源：${citeParts.join(' · ')}_');
        }
        if (anchor.excerpt.trim().isNotEmpty) {
          buf.writeln('$prefix> 「${anchor.excerpt.trim()}」');
        }
      }
      if (depth == 1) buf.writeln();

      for (final child in node.children) {
        writeNode(child, depth + 1);
      }

      for (final summary in summaries.where((s) => s.parentNodeId == node.id)) {
        final childTitles = summary.childNodeIds
            .map((id) => node.children.where((c) => c.id == id).firstOrNull)
            .whereType<MindMapNode>()
            .map((c) => c.title.trim())
            .join('、');
        buf.writeln(
          '$prefix- **[概要总结 · $childTitles]**：${summary.title.trim()}'
          '${summary.note.trim().isNotEmpty ? ' — ${summary.note.trim()}' : ''}',
        );
      }
    }

    writeNode(root, 0);

    if (crossLinks.isNotEmpty) {
      buf.writeln();
      buf.writeln('---');
      buf.writeln('### 跨分支关联');
      for (final link in crossLinks) {
        final from = root.findNode(link.fromNodeId)?.title.trim() ?? link.fromNodeId;
        final to = root.findNode(link.toNodeId)?.title.trim() ?? link.toNodeId;
        final rel = link.label.trim().isEmpty ? '关联' : link.label.trim();
        buf.writeln('- **$from** — _${rel}_ → **$to**');
      }
    }

    return '${buf.toString().trimRight()}\n';
  }

  String encode() {
    validate();
    final map = <String, dynamic>{
      ...extra,
      'version': version,
      'id': id,
      'bookPath': bookPath,
      if (bookId.isNotEmpty) 'bookId': bookId,
      'title': title,
      if (layoutMode != MindMapLayoutMode.right) 'layoutMode': layoutMode.name,
      'root': root.toJson(),
      if (crossLinks.isNotEmpty)
        'crossLinks': [for (final l in crossLinks) l.toJson()],
      if (summaries.isNotEmpty)
        'summaries': [for (final s in summaries) s.toJson()],
      if (starred) 'starred': true,
      if (trashedByTrashId != null && trashedByTrashId!.isNotEmpty)
        'trashedByTrashId': trashedByTrashId,
      if (priorRevisions.isNotEmpty)
        'priorRevisions': priorRevisions.take(16).toList(),
      'createdAt': createdAt,
      'updatedAt': updatedAt,
    };
    return const JsonEncoder.withIndent('  ').convert(map);
  }

  static MindMapDocument decode(String text, {String? revision}) {
    final raw = jsonDecode(text);
    if (raw is! Map) {
      throw const FormatException('Invalid mind map JSON object');
    }
    final version = raw['version'] is int ? raw['version'] as int : 1;
    if (version > currentVersion) {
      throw UnsupportedMindMapVersionException(version);
    }
    final id = raw['id'];
    final title = raw['title'];
    if (id is! String || !idPattern.hasMatch(id) || title is! String) {
      throw const FormatException('Invalid mind map metadata');
    }
    const known = {
      'version',
      'id',
      'bookPath',
      'bookId',
      'title',
      'layoutMode',
      'root',
      'crossLinks',
      'summaries',
      'starred',
      'trashedByTrashId',
      'priorRevisions',
      'createdAt',
      'updatedAt',
    };
    final extra = <String, dynamic>{};
    for (final entry in raw.entries) {
      final key = '${entry.key}';
      if (!known.contains(key)) extra[key] = entry.value;
    }
    final rawMode = raw['layoutMode'] is String
        ? raw['layoutMode'] as String
        : null;
    if (rawMode != null &&
        rawMode.isNotEmpty &&
        !MindMapLayoutMode.isKnownName(rawMode)) {
      extra['layoutMode'] = rawMode;
    }
    final links = <MindMapCrossLink>[];
    if (raw['crossLinks'] is List) {
      for (final item in raw['crossLinks'] as List) {
        final parsed = MindMapCrossLink.fromJson(item);
        if (parsed != null) links.add(parsed);
      }
    }
    final summaries = <MindMapSummaryGroup>[];
    if (raw['summaries'] is List) {
      for (final item in raw['summaries'] as List) {
        final parsed = MindMapSummaryGroup.fromJson(item);
        if (parsed != null) summaries.add(parsed);
      }
    }
    final priorRevisions = <String>[];
    if (raw['priorRevisions'] is List) {
      for (final item in raw['priorRevisions'] as List) {
        if (item is String && item.trim().isNotEmpty) {
          final h = item.trim();
          if (!priorRevisions.contains(h)) priorRevisions.add(h);
          if (priorRevisions.length >= 16) break;
        }
      }
    }
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final doc = MindMapDocument(
      version: version,
      id: id,
      bookPath: raw['bookPath'] is String ? raw['bookPath'] as String : '',
      bookId: raw['bookId'] is String ? raw['bookId'] as String : '',
      title: title,
      layoutMode: MindMapLayoutMode.fromName(rawMode),
      root: MindMapNode.fromJson(raw['root']),
      crossLinks: List.unmodifiable(links),
      summaries: List.unmodifiable(summaries),
      starred: raw['starred'] == true,
      trashedByTrashId: raw['trashedByTrashId'] is String
          ? raw['trashedByTrashId'] as String
          : null,
      createdAt: raw['createdAt'] is String
          ? raw['createdAt'] as String
          : nowIso,
      updatedAt: raw['updatedAt'] is String
          ? raw['updatedAt'] as String
          : nowIso,
      revision: revision ?? sha256Text(text),
      priorRevisions: List.unmodifiable(priorRevisions),
      extra: extra,
    );
    doc.validate();
    return doc;
  }
}
