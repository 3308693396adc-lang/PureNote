import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../mindmap/mindmap_models.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import 'mindmap_deck_sheet.dart';

/// Extracts the actual 2D canvas scale from a [Matrix4] without being skewed by
/// a mismatched Z-axis scale component (such as `scaleZ == 1.0`).
double mindMapMatrixScale(Matrix4 matrix) {
  final s = matrix.storage;
  final scaleX = math.sqrt(s[0] * s[0] + s[1] * s[1]);
  final scaleY = math.sqrt(s[4] * s[4] + s[5] * s[5]);
  final avg = (scaleX + scaleY) * 0.5;
  return avg > 1e-6 ? avg : 1.0;
}

/// Builds a uniform-scale 2D translation+scale matrix (`scaleX == scaleY == scaleZ`)
/// so Flutter's [InteractiveViewer] (`getMaxScaleOnAxis`) always agrees with
/// the rendered 2D scale even when zoomed below 1.0.
Matrix4 mindMapTransformMatrix({
  required double tx,
  required double ty,
  required double scale,
}) {
  return Matrix4.identity()
    ..translateByDouble(tx, ty, 0.0, 1.0)
    ..scaleByDouble(scale, scale, scale, 1.0);
}

/// Computes the next transform after scaling around a viewport [focalPoint],
/// keeping the scene coordinate underneath [focalPoint] strictly stationary.
Matrix4 mindMapZoomAroundPoint(
  Matrix4 current, {
  required double factor,
  required Offset focalPoint,
  double minScale = 0.25,
  double maxScale = 2.5,
}) {
  final scale = mindMapMatrixScale(current);
  final nextScale = (scale * factor).clamp(minScale, maxScale);
  final ratio = nextScale / scale;
  final translation = current.getTranslation();
  final nx = focalPoint.dx - (focalPoint.dx - translation.x) * ratio;
  final ny = focalPoint.dy - (focalPoint.dy - translation.y) * ratio;
  return mindMapTransformMatrix(tx: nx, ty: ny, scale: nextScale);
}

Color mindMapToneColor(MindMapTone tone, PaperPalette paper) {
  final isDark = paper.canvas.computeLuminance() < 0.2;
  return switch (tone) {
    MindMapTone.pine => paper.jade,
    MindMapTone.amber => paper.amberGlow,
    MindMapTone.indigo =>
      isDark ? const Color(0xFFA3A3A3) : const Color(0xFF525252),
    MindMapTone.cinnabar => paper.cinnabar,
  };
}

class MindMapPlacedNode {
  const MindMapPlacedNode({
    required this.node,
    required this.depth,
    required this.parentId,
    required this.rect,
    this.direction = MindMapDirection.right,
  });

  final MindMapNode node;
  final int depth;
  final String? parentId;
  final Rect rect;
  final MindMapDirection direction;
}

class MindMapEdgeItem {
  const MindMapEdgeItem({
    required this.fromNodeId,
    required this.toNodeId,
    required this.from,
    required this.to,
    required this.tone,
    required this.bounds,
    this.direction = MindMapDirection.right,
  });

  final String fromNodeId;
  final String toNodeId;
  final Offset from;
  final Offset to;
  final MindMapTone tone;
  final Rect bounds;
  final MindMapDirection direction;
}

class MindMapSummaryLayout {
  const MindMapSummaryLayout({
    required this.group,
    required this.direction,
    required this.spanStart,
    required this.spanEnd,
    required this.bracketPos,
    required this.armTip,
    required this.labelRect,
    required this.bounds,
  });

  final MindMapSummaryGroup group;
  final MindMapDirection direction;
  final double spanStart;
  final double spanEnd;
  final double bracketPos;
  final Offset armTip;
  final Rect labelRect;
  final Rect bounds;

  double get bracketTop => direction.isHorizontal ? spanStart : bracketPos;
  double get bracketBottom => direction.isHorizontal ? spanEnd : armTip.dy;
  double get bracketX =>
      direction.isHorizontal ? bracketPos : (spanStart + spanEnd) / 2;
}

class MindMapCrossLinkLayout {
  const MindMapCrossLinkLayout({
    required this.link,
    required this.start,
    required this.control1,
    required this.control2,
    required this.end,
    required this.midPoint,
    required this.bounds,
  });

  final MindMapCrossLink link;
  final Offset start;
  final Offset control1;
  final Offset control2;
  final Offset end;
  final Offset midPoint;
  final Rect bounds;
}

enum MindMapDropIntentKind { nestInside, insertAtSlot, switchRootQuadrant }

class MindMapDropPreview {
  const MindMapDropPreview({
    required this.kind,
    required this.targetParentId,
    required this.direction,
    this.insertIndex,
    this.anchorTargetId,
    this.indicatorRect = Rect.zero,
    this.shiftSiblingIds = const [],
    this.shiftBeforeCount = 0,
  });

  final MindMapDropIntentKind kind;
  final String targetParentId;
  final MindMapDirection direction;
  final int? insertIndex;
  final String? anchorTargetId;
  final Rect indicatorRect;
  final List<String> shiftSiblingIds;
  final int shiftBeforeCount;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! MindMapDropPreview) return false;
    if (kind != other.kind ||
        targetParentId != other.targetParentId ||
        direction != other.direction ||
        insertIndex != other.insertIndex ||
        anchorTargetId != other.anchorTargetId ||
        indicatorRect != other.indicatorRect ||
        shiftBeforeCount != other.shiftBeforeCount ||
        shiftSiblingIds.length != other.shiftSiblingIds.length) {
      return false;
    }
    for (var i = 0; i < shiftSiblingIds.length; i++) {
      if (shiftSiblingIds[i] != other.shiftSiblingIds[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    kind,
    targetParentId,
    direction,
    insertIndex,
    anchorTargetId,
    indicatorRect,
    shiftBeforeCount,
    Object.hashAll(shiftSiblingIds),
  );
}

class MindMapDropAction {
  const MindMapDropAction({
    required this.draggedId,
    required this.targetParentId,
    this.insertIndex,
    this.newDirection,
    this.clearDirection = false,
  });

  final String draggedId;
  final String targetParentId;
  final int? insertIndex;
  final MindMapDirection? newDirection;
  final bool clearDirection;
}

class _SummarySpec {
  const _SummarySpec({
    required this.group,
    required this.direction,
    required this.targetChildIds,
    required this.labelSize,
  });

  final MindMapSummaryGroup group;
  final MindMapDirection direction;
  final List<String> targetChildIds;
  final Size labelSize;
}

class _SubtreeMeasure {
  const _SubtreeMeasure({
    required this.breadth,
    required this.extraBefore,
    required this.extraAfter,
  });

  final double breadth;
  final List<double> extraBefore;
  final List<double> extraAfter;
}

class MindMapTreeLayout {
  const MindMapTreeLayout({
    required this.nodes,
    required this.byId,
    required this.edges,
    required this.summaries,
    required this.crossLinks,
    required this.contentBounds,
  });

  final List<MindMapPlacedNode> nodes;
  final Map<String, MindMapPlacedNode> byId;
  final List<MindMapEdgeItem> edges;
  final List<MindMapSummaryLayout> summaries;
  final List<MindMapCrossLinkLayout> crossLinks;
  final Rect contentBounds;

  static const double horizontalGap = 72.0;
  static const double verticalLevelGap = 64.0;
  static const double verticalGap = 20.0;
  static const double horizontalSiblingGap = 24.0;
  static const double summaryGapFromSubtree = 32.0;
  static const double summaryWingDepth = 10.0;
  static const double summaryPeakDepth = 10.0;
  static const double summaryArmLength = 26.0;
  static const double summarySafetyPadding = 16.0;
  static const double quadrantClearance = 36.0;

  static Size estimateNodeSize(MindMapNode node, {required int depth}) {
    final isRoot = depth == 0;
    final clean = node.title.trim().isEmpty ? '…' : node.title.trim();
    final asciiCharW = isRoot ? 15.2 : 13.4;
    final cjkCharW = isRoot ? 17.0 : 15.0;
    var textWidth = 0.0;
    for (final rune in clean.runes) {
      textWidth += rune > 127 ? cjkCharW : asciiCharW;
    }
    final chromeWidth = isRoot ? 56.0 : 48.0;
    final rawWidth = textWidth + chromeWidth;
    final maxWidth = isRoot ? 276.0 : 244.0;
    final minWidth = isRoot ? 140.0 : 114.0;
    final width = rawWidth.clamp(minWidth, maxWidth);

    final innerTextWidth = math.max(48.0, width - chromeWidth);
    final lines = (textWidth / innerTextWidth).ceil().clamp(1, 3);
    final lineHeight = isRoot ? 23.5 : 21.0;
    var height = (isRoot ? 26.0 : 22.0) + lines * lineHeight;
    if (node.hasBacksideNote || node.hasAnchor) {
      height += 24.0;
    }
    return Size(width, height);
  }

  static Size estimateSummaryLabelSize(MindMapSummaryGroup group) {
    final clean = group.title.trim().isEmpty ? '概要' : group.title.trim();
    var textWidth = 0.0;
    for (final rune in clean.runes) {
      textWidth += rune > 127 ? 14.0 : 12.2;
    }
    final width = (textWidth + 32.0).clamp(84.0, 220.0);
    final innerW = math.max(48.0, width - 26.0);
    final lines = (textWidth / innerW).ceil().clamp(1, 2);
    final height = lines > 1 ? 48.0 : 34.0;
    return Size(width, height);
  }

  static MindMapTreeLayout compute(MindMapDocument doc) {
    final sizes = <String, Size>{};
    final measures = <String, _SubtreeMeasure>{};
    final nodeDirections = <String, MindMapDirection>{};

    // Index summary specs per (parentNodeId, direction)
    final summariesByParentDir = <String, Map<MindMapDirection, List<_SummarySpec>>>{};
    final rootDirById = <String, MindMapDirection>{};
    for (var i = 0; i < doc.root.children.length; i++) {
      final branch = doc.root.children[i];
      rootDirById[branch.id] = doc.resolveBranchDirection(i, branch);
    }

    for (final group in doc.summaries) {
      final parent = doc.root.findNode(group.parentNodeId);
      if (parent == null || parent.collapsed || parent.children.isEmpty) {
        continue;
      }
      final labelSize = estimateSummaryLabelSize(group);
      if (parent.id == doc.root.id) {
        final byDir = <MindMapDirection, List<String>>{};
        for (final cid in group.childNodeIds) {
          final dir = rootDirById[cid];
          if (dir == null) continue;
          byDir.putIfAbsent(dir, () => []).add(cid);
        }
        for (final entry in byDir.entries) {
          summariesByParentDir
              .putIfAbsent(parent.id, () => {})
              .putIfAbsent(entry.key, () => [])
              .add(
                _SummarySpec(
                  group: group,
                  direction: entry.key,
                  targetChildIds: entry.value,
                  labelSize: labelSize,
                ),
              );
        }
      } else {
        final dir = doc.resolveNodeDirection(parent.id);
        final validIds = [
          for (final c in parent.children)
            if (group.childNodeIds.contains(c.id)) c.id,
        ];
        if (validIds.isNotEmpty) {
          summariesByParentDir
              .putIfAbsent(parent.id, () => {})
              .putIfAbsent(dir, () => [])
              .add(
                _SummarySpec(
                  group: group,
                  direction: dir,
                  targetChildIds: validIds,
                  labelSize: labelSize,
                ),
              );
        }
      }
    }

    _SubtreeMeasure measureGroup(
      String parentId,
      List<MindMapNode> children,
      int childrenDepth,
      MindMapDirection dir,
    ) {
      final siblingGap = dir.isHorizontal ? verticalGap : horizontalSiblingGap;
      final childMeasures = <double>[];
      for (final child in children) {
        final m = _measureNode(
          child,
          childrenDepth,
          dir,
          sizes,
          measures,
          nodeDirections,
          summariesByParentDir,
          measureGroup,
        );
        childMeasures.add(m);
      }

      final extraBefore = List<double>.filled(children.length, 0.0);
      final extraAfter = List<double>.filled(children.length, 0.0);
      final specs = summariesByParentDir[parentId]?[dir] ?? const [];
      if (specs.isNotEmpty && children.isNotEmpty) {
        final idToIdx = {
          for (var i = 0; i < children.length; i++) children[i].id: i,
        };
        for (final spec in specs) {
          var minIdx = children.length;
          var maxIdx = -1;
          for (final cid in spec.targetChildIds) {
            final idx = idToIdx[cid];
            if (idx != null) {
              if (idx < minIdx) minIdx = idx;
              if (idx > maxIdx) maxIdx = idx;
            }
          }
          if (maxIdx < minIdx) continue;
          var naturalSpan = 0.0;
          for (var i = minIdx; i <= maxIdx; i++) {
            naturalSpan += childMeasures[i];
            if (i > minIdx) {
              naturalSpan += siblingGap + extraAfter[i - 1] + extraBefore[i];
            }
          }
          final labelBreadth =
              dir.isHorizontal ? spec.labelSize.height : spec.labelSize.width;
          final neededSpan = labelBreadth + summarySafetyPadding;
          if (neededSpan > naturalSpan) {
            final pad = (neededSpan - naturalSpan) / 2;
            extraBefore[minIdx] += pad;
            extraAfter[maxIdx] += pad;
          }
          if (minIdx > 0) extraBefore[minIdx] += 10.0;
          if (maxIdx < children.length - 1) extraAfter[maxIdx] += 10.0;
        }
      }

      var total = 0.0;
      for (var i = 0; i < children.length; i++) {
        if (i > 0) total += siblingGap;
        total += extraBefore[i] + childMeasures[i] + extraAfter[i];
      }
      return _SubtreeMeasure(
        breadth: total,
        extraBefore: extraBefore,
        extraAfter: extraAfter,
      );
    }

    sizes[doc.root.id] = estimateNodeSize(doc.root, depth: 0);
    nodeDirections[doc.root.id] = doc.resolveNodeDirection(doc.root.id);

    final byDirBranches = <MindMapDirection, List<MindMapNode>>{
      MindMapDirection.right: [],
      MindMapDirection.left: [],
      MindMapDirection.down: [],
      MindMapDirection.up: [],
    };
    if (!doc.root.collapsed) {
      for (final branch in doc.root.children) {
        final dir = rootDirById[branch.id] ?? MindMapDirection.right;
        byDirBranches[dir]!.add(branch);
      }
    }

    final rootGroupMeasures = <MindMapDirection, _SubtreeMeasure>{};
    for (final entry in byDirBranches.entries) {
      if (entry.value.isNotEmpty) {
        rootGroupMeasures[entry.key] = measureGroup(
          doc.root.id,
          entry.value,
          1,
          entry.key,
        );
      }
    }

    final placed = <MindMapPlacedNode>[];
    final byId = <String, MindMapPlacedNode>{};

    final rootSz = sizes[doc.root.id]!;
    final rootRect = Rect.fromLTWH(
      doc.root.offsetX,
      doc.root.offsetY - rootSz.height / 2,
      rootSz.width,
      rootSz.height,
    );
    final rootPlaced = MindMapPlacedNode(
      node: doc.root,
      depth: 0,
      parentId: null,
      rect: rootRect,
      direction: nodeDirections[doc.root.id]!,
    );
    placed.add(rootPlaced);
    byId[doc.root.id] = rootPlaced;

    void placeSubtree(
      MindMapNode node,
      int depth,
      String parentId,
      MindMapDirection dir,
      double depthCoord,
      double centerBreadth,
    ) {
      final sz = sizes[node.id]!;
      final Rect rect;
      final double nextDepth;
      switch (dir) {
        case MindMapDirection.right:
          final dx = depthCoord + node.offsetX;
          final dy = centerBreadth - sz.height / 2 + node.offsetY;
          rect = Rect.fromLTWH(dx, dy, sz.width, sz.height);
          nextDepth = rect.right + horizontalGap;
        case MindMapDirection.left:
          final dx = depthCoord - sz.width + node.offsetX;
          final dy = centerBreadth - sz.height / 2 + node.offsetY;
          rect = Rect.fromLTWH(dx, dy, sz.width, sz.height);
          nextDepth = rect.left - horizontalGap;
        case MindMapDirection.down:
          final dx = centerBreadth - sz.width / 2 + node.offsetX;
          final dy = depthCoord + node.offsetY;
          rect = Rect.fromLTWH(dx, dy, sz.width, sz.height);
          nextDepth = rect.bottom + verticalLevelGap;
        case MindMapDirection.up:
          final dx = centerBreadth - sz.width / 2 + node.offsetX;
          final dy = depthCoord - sz.height + node.offsetY;
          rect = Rect.fromLTWH(dx, dy, sz.width, sz.height);
          nextDepth = rect.top - verticalLevelGap;
      }

      final item = MindMapPlacedNode(
        node: node,
        depth: depth,
        parentId: parentId,
        rect: rect,
        direction: dir,
      );
      placed.add(item);
      byId[node.id] = item;

      if (node.collapsed || node.children.isEmpty) return;

      final gm = measures[node.id]!;
      final siblingGap = dir.isHorizontal ? verticalGap : horizontalSiblingGap;
      final parentCenterBreadth = dir.isHorizontal
          ? rect.center.dy
          : rect.center.dx;
      var cursor = parentCenterBreadth - gm.breadth / 2;
      for (var i = 0; i < node.children.length; i++) {
        final child = node.children[i];
        final childSpan = measures.containsKey(child.id)
            ? math.max(
                dir.isHorizontal
                    ? sizes[child.id]!.height
                    : sizes[child.id]!.width,
                measures[child.id]!.breadth,
              )
            : (dir.isHorizontal
                  ? sizes[child.id]!.height
                  : sizes[child.id]!.width);
        final childCenter = cursor + gm.extraBefore[i] + childSpan / 2;
        placeSubtree(
          child,
          depth + 1,
          node.id,
          dir,
          nextDepth,
          childCenter,
        );
        cursor += gm.extraBefore[i] + childSpan + gm.extraAfter[i] + siblingGap;
      }
    }

    void placeRootGroup(
      MindMapDirection dir,
      double startDepth,
      double groupCenterBreadth,
    ) {
      final branches = byDirBranches[dir]!;
      if (branches.isEmpty) return;
      final gm = rootGroupMeasures[dir]!;
      final siblingGap = dir.isHorizontal ? verticalGap : horizontalSiblingGap;
      var cursor = groupCenterBreadth - gm.breadth / 2;
      for (var i = 0; i < branches.length; i++) {
        final child = branches[i];
        final childBreadth = measures.containsKey(child.id)
            ? math.max(
                dir.isHorizontal
                    ? sizes[child.id]!.height
                    : sizes[child.id]!.width,
                measures[child.id]!.breadth,
              )
            : (dir.isHorizontal
                  ? sizes[child.id]!.height
                  : sizes[child.id]!.width);
        final childCenter = cursor + gm.extraBefore[i] + childBreadth / 2;
        placeSubtree(child, 1, doc.root.id, dir, startDepth, childCenter);
        cursor +=
            gm.extraBefore[i] + childBreadth + gm.extraAfter[i] + siblingGap;
      }
    }

    // 1. Place horizontal quadrants (Right & Left) first.
    if (byDirBranches[MindMapDirection.right]!.isNotEmpty) {
      placeRootGroup(
        MindMapDirection.right,
        rootRect.right + horizontalGap + 12,
        rootRect.center.dy,
      );
    }
    if (byDirBranches[MindMapDirection.left]!.isNotEmpty) {
      placeRootGroup(
        MindMapDirection.left,
        rootRect.left - horizontalGap - 12,
        rootRect.center.dy,
      );
    }

    // Compute summaries for horizontal nodes (excluding root-level vertical summaries)
    // so Up & Down quadrants accurately avoid horizontal summaries too.
    final summaries = <MindMapSummaryLayout>[];
    final subtreeBounds = <String, Rect>{
      for (final p in placed) p.node.id: p.rect,
    };

    void finalizeSummariesForDirections(Set<MindMapDirection> targetDirs) {
      final placedByDepthDesc = [
        for (final p in placed)
          if (targetDirs.contains(p.direction) || p.depth == 0) p,
      ]..sort((a, b) => b.depth.compareTo(a.depth));

      for (final p in placedByDepthDesc) {
        if (p.parentId != null && targetDirs.contains(p.direction)) {
          final existing = subtreeBounds[p.parentId!];
          final childBox = subtreeBounds[p.node.id]!;
          if (existing != null) {
            subtreeBounds[p.parentId!] = existing.expandToInclude(childBox);
          }
        }
        final dirMap = summariesByParentDir[p.node.id];
        if (dirMap == null) continue;
        for (final entry in dirMap.entries) {
          final dir = entry.key;
          if (!targetDirs.contains(dir)) continue;
          final specs = List<_SummarySpec>.from(entry.value)
            ..sort((a, b) =>
                a.targetChildIds.length.compareTo(b.targetChildIds.length));

          for (final spec in specs) {
            Rect? unionBox;
            for (final cid in spec.targetChildIds) {
              final b = subtreeBounds[cid];
              if (b != null) {
                unionBox = unionBox == null ? b : unionBox.expandToInclude(b);
              }
            }
            if (unionBox == null) continue;

            // Also include any already placed inner summary in the same parent+dir whose breadth overlaps.
            for (final existingSum in summaries) {
              if (existingSum.group.parentNodeId == p.node.id &&
                  existingSum.direction == dir) {
                final overlapsBreadth = dir.isHorizontal
                    ? (existingSum.bounds.top <= unionBox!.bottom &&
                          existingSum.bounds.bottom >= unionBox.top)
                    : (existingSum.bounds.left <= unionBox!.right &&
                          existingSum.bounds.right >= unionBox.left);
                if (overlapsBreadth) {
                  unionBox = unionBox.expandToInclude(existingSum.bounds);
                }
              }
            }

            final layout = _layoutSingleSummary(
              spec: spec,
              unionBox: unionBox!,
              placedNodes: placed,
              existingSummaries: summaries,
            );
            summaries.add(layout);
            final parentBox = subtreeBounds[p.node.id];
            if (parentBox != null) {
              subtreeBounds[p.node.id] = parentBox.expandToInclude(layout.bounds);
            }
          }
        }
      }
    }

    finalizeSummariesForDirections({
      MindMapDirection.right,
      MindMapDirection.left,
    });

    // Compute real outer bounds of Left and Right groups (nodes + summaries).
    Rect? branchSetBounds(List<MindMapNode> roots) {
      if (roots.isEmpty) return null;
      Rect? box;
      for (final b in roots) {
        final sb = subtreeBounds[b.id];
        if (sb != null) {
          box = box == null ? sb : box.expandToInclude(sb);
        }
      }
      return box;
    }

    final leftBounds = branchSetBounds(byDirBranches[MindMapDirection.left]!);
    final rightBounds = branchSetBounds(byDirBranches[MindMapDirection.right]!);

    // 2. Place vertical quadrants (Up & Down) with strict quadrant clearance.
    if (byDirBranches[MindMapDirection.up]!.isNotEmpty) {
      final upHalfW = rootGroupMeasures[MindMapDirection.up]!.breadth / 2;
      final upMinX = rootRect.center.dx - upHalfW;
      final upMaxX = rootRect.center.dx + upHalfW;
      var upStartY = rootRect.top - verticalLevelGap - 12;
      if (leftBounds != null && upMinX < leftBounds.right + quadrantClearance) {
        upStartY = math.min(upStartY, leftBounds.top - quadrantClearance);
      }
      if (rightBounds != null && upMaxX > rightBounds.left - quadrantClearance) {
        upStartY = math.min(upStartY, rightBounds.top - quadrantClearance);
      }
      placeRootGroup(MindMapDirection.up, upStartY, rootRect.center.dx);
    }

    if (byDirBranches[MindMapDirection.down]!.isNotEmpty) {
      final downHalfW = rootGroupMeasures[MindMapDirection.down]!.breadth / 2;
      final downMinX = rootRect.center.dx - downHalfW;
      final downMaxX = rootRect.center.dx + downHalfW;
      var downStartY = rootRect.bottom + verticalLevelGap + 12;
      if (leftBounds != null &&
          downMinX < leftBounds.right + quadrantClearance) {
        downStartY = math.max(
          downStartY,
          leftBounds.bottom + quadrantClearance,
        );
      }
      if (rightBounds != null &&
          downMaxX > rightBounds.left - quadrantClearance) {
        downStartY = math.max(
          downStartY,
          rightBounds.bottom + quadrantClearance,
        );
      }
      placeRootGroup(MindMapDirection.down, downStartY, rootRect.center.dx);
    }

    // Populate subtreeBounds for newly placed vertical nodes, then finalize vertical summaries.
    for (final p in placed) {
      subtreeBounds.putIfAbsent(p.node.id, () => p.rect);
    }
    finalizeSummariesForDirections({
      MindMapDirection.down,
      MindMapDirection.up,
    });

    // Build directional edges.
    final edges = <MindMapEdgeItem>[];
    for (final item in placed) {
      if (item.parentId == null) continue;
      final parent = byId[item.parentId!];
      if (parent == null) continue;
      final (from, to) = switch (item.direction) {
        MindMapDirection.right => (
          Offset(parent.rect.right, parent.rect.center.dy),
          Offset(item.rect.left, item.rect.center.dy),
        ),
        MindMapDirection.left => (
          Offset(parent.rect.left, parent.rect.center.dy),
          Offset(item.rect.right, item.rect.center.dy),
        ),
        MindMapDirection.down => (
          Offset(parent.rect.center.dx, parent.rect.bottom),
          Offset(item.rect.center.dx, item.rect.top),
        ),
        MindMapDirection.up => (
          Offset(parent.rect.center.dx, parent.rect.top),
          Offset(item.rect.center.dx, item.rect.bottom),
        ),
      };
      final edgeBounds = Rect.fromPoints(from, to).inflate(24);
      edges.add(
        MindMapEdgeItem(
          fromNodeId: parent.node.id,
          toNodeId: item.node.id,
          from: from,
          to: to,
          tone: item.node.tone,
          bounds: edgeBounds,
          direction: item.direction,
        ),
      );
    }

    // Build cross-links.
    final crossLinks = <MindMapCrossLinkLayout>[];
    for (final link in doc.crossLinks) {
      final fromNode = byId[link.fromNodeId];
      final toNode = byId[link.toNodeId];
      if (fromNode == null || toNode == null) continue;
      final delta = toNode.rect.center - fromNode.rect.center;
      final bool preferVertical = delta.dy.abs() >= delta.dx.abs() * 0.55;
      final Offset start;
      final Offset end;
      final Offset c1;
      final Offset c2;
      if (preferVertical) {
        start = delta.dy >= 0
            ? Offset(fromNode.rect.center.dx, fromNode.rect.bottom)
            : Offset(fromNode.rect.center.dx, fromNode.rect.top);
        end = delta.dy >= 0
            ? Offset(toNode.rect.center.dx, toNode.rect.top)
            : Offset(toNode.rect.center.dx, toNode.rect.bottom);
        final span = (end - start).distance;
        final arcOffset = (span * 0.28).clamp(36.0, 130.0);
        final sideSign = delta.dx >= 0 ? 1.0 : -1.0;
        c1 = Offset(
          start.dx + sideSign * arcOffset,
          start.dy + (end.dy - start.dy) * 0.25,
        );
        c2 = Offset(
          end.dx + sideSign * arcOffset,
          start.dy + (end.dy - start.dy) * 0.75,
        );
      } else {
        start = delta.dx >= 0
            ? Offset(fromNode.rect.right, fromNode.rect.center.dy)
            : Offset(fromNode.rect.left, fromNode.rect.center.dy);
        end = delta.dx >= 0
            ? Offset(toNode.rect.left, toNode.rect.center.dy)
            : Offset(toNode.rect.right, toNode.rect.center.dy);
        final span = (end - start).distance;
        final arcOffset = (span * 0.28).clamp(36.0, 130.0);
        c1 = Offset(
          start.dx + (end.dx - start.dx) * 0.25,
          start.dy - arcOffset,
        );
        c2 = Offset(
          start.dx + (end.dx - start.dx) * 0.75,
          end.dy - arcOffset,
        );
      }
      final mid = _cubicAt(start, c1, c2, end, 0.5);
      final bounds = Rect.fromPoints(start, end)
          .expandToInclude(Rect.fromCircle(center: mid, radius: 60))
          .inflate(32);
      crossLinks.add(
        MindMapCrossLinkLayout(
          link: link,
          start: start,
          control1: c1,
          control2: c2,
          end: end,
          midPoint: mid,
          bounds: bounds,
        ),
      );
    }

    var minX = 0.0, minY = 0.0, maxX = 200.0, maxY = 120.0;
    if (placed.isNotEmpty) {
      minX = placed.first.rect.left;
      minY = placed.first.rect.top;
      maxX = placed.first.rect.right;
      maxY = placed.first.rect.bottom;
      for (final p in placed) {
        if (p.rect.left < minX) minX = p.rect.left;
        if (p.rect.top < minY) minY = p.rect.top;
        if (p.rect.right > maxX) maxX = p.rect.right;
        if (p.rect.bottom > maxY) maxY = p.rect.bottom;
      }
      for (final s in summaries) {
        if (s.bounds.left < minX) minX = s.bounds.left;
        if (s.bounds.top < minY) minY = s.bounds.top;
        if (s.bounds.right > maxX) maxX = s.bounds.right;
        if (s.bounds.bottom > maxY) maxY = s.bounds.bottom;
      }
      for (final c in crossLinks) {
        if (c.bounds.left < minX) minX = c.bounds.left;
        if (c.bounds.top < minY) minY = c.bounds.top;
        if (c.bounds.right > maxX) maxX = c.bounds.right;
        if (c.bounds.bottom > maxY) maxY = c.bounds.bottom;
      }
    }

    return MindMapTreeLayout(
      nodes: placed,
      byId: byId,
      edges: edges,
      summaries: summaries,
      crossLinks: crossLinks,
      contentBounds: Rect.fromLTRB(minX, minY, maxX, maxY),
    );
  }

  static double _measureNode(
    MindMapNode node,
    int depth,
    MindMapDirection dir,
    Map<String, Size> sizes,
    Map<String, _SubtreeMeasure> measures,
    Map<String, MindMapDirection> nodeDirections,
    Map<String, Map<MindMapDirection, List<_SummarySpec>>> summariesByParentDir,
    _SubtreeMeasure Function(
      String parentId,
      List<MindMapNode> children,
      int childrenDepth,
      MindMapDirection dir,
    ) measureGroup,
  ) {
    final sz = estimateNodeSize(node, depth: depth);
    sizes[node.id] = sz;
    nodeDirections[node.id] = dir;
    final nodeBreadth = dir.isHorizontal ? sz.height : sz.width;
    if (node.collapsed || node.children.isEmpty) {
      measures[node.id] = const _SubtreeMeasure(
        breadth: 0,
        extraBefore: [],
        extraAfter: [],
      );
      return nodeBreadth;
    }
    final gm = measureGroup(node.id, node.children, depth + 1, dir);
    measures[node.id] = gm;
    return math.max(nodeBreadth, gm.breadth);
  }

  static MindMapSummaryLayout _layoutSingleSummary({
    required _SummarySpec spec,
    required Rect unionBox,
    required List<MindMapPlacedNode> placedNodes,
    required List<MindMapSummaryLayout> existingSummaries,
  }) {
    final dir = spec.direction;
    final sign = dir.sign.toDouble();
    final labelSz = spec.labelSize;
    final rawSpanStart = dir.isHorizontal ? unionBox.top + 4 : unionBox.left + 4;
    final rawSpanEnd =
        dir.isHorizontal ? unionBox.bottom - 4 : unionBox.right - 4;
    final spanMid = (rawSpanStart + rawSpanEnd) / 2;
    final halfSpan = math.max(14.0, (rawSpanEnd - rawSpanStart) / 2);
    final spanStart = spanMid - halfSpan;
    final spanEnd = spanMid + halfSpan;

    final baseWingEdge = switch (dir) {
      MindMapDirection.right => unionBox.right + summaryGapFromSubtree,
      MindMapDirection.left => unionBox.left - summaryGapFromSubtree,
      MindMapDirection.down => unionBox.bottom + summaryGapFromSubtree,
      MindMapDirection.up => unionBox.top - summaryGapFromSubtree,
    };

    const totalReach =
        summaryWingDepth + summaryPeakDepth + summaryArmLength;

    MindMapSummaryLayout buildAt(double wingEdge) {
      if (dir.isHorizontal) {
        final armTipX = wingEdge + sign * totalReach;
        final armTip = Offset(armTipX, spanMid);
        final labelLeft =
            dir == MindMapDirection.right ? armTipX : armTipX - labelSz.width;
        final labelRect = Rect.fromLTWH(
          labelLeft,
          spanMid - labelSz.height / 2,
          labelSz.width,
          labelSz.height,
        );
        final bounds = Rect.fromLTRB(
          math.min(wingEdge, labelRect.left),
          math.min(spanStart, labelRect.top),
          math.max(wingEdge, labelRect.right),
          math.max(spanEnd, labelRect.bottom),
        );
        return MindMapSummaryLayout(
          group: spec.group,
          direction: dir,
          spanStart: spanStart,
          spanEnd: spanEnd,
          bracketPos: wingEdge,
          armTip: armTip,
          labelRect: labelRect,
          bounds: bounds,
        );
      } else {
        final armTipY = wingEdge + sign * totalReach;
        final armTip = Offset(spanMid, armTipY);
        final labelTop =
            dir == MindMapDirection.down ? armTipY : armTipY - labelSz.height;
        final labelRect = Rect.fromLTWH(
          spanMid - labelSz.width / 2,
          labelTop,
          labelSz.width,
          labelSz.height,
        );
        final bounds = Rect.fromLTRB(
          math.min(spanStart, labelRect.left),
          math.min(wingEdge, labelRect.top),
          math.max(spanEnd, labelRect.right),
          math.max(wingEdge, labelRect.bottom),
        );
        return MindMapSummaryLayout(
          group: spec.group,
          direction: dir,
          spanStart: spanStart,
          spanEnd: spanEnd,
          bracketPos: wingEdge,
          armTip: armTip,
          labelRect: labelRect,
          bounds: bounds,
        );
      }
    }

    var wingEdge = baseWingEdge;
    var candidate = buildAt(wingEdge);

    // Zero-overlap safety loop: push outward along growth axis if any node or label collides.
    for (var step = 0; step < 24; step++) {
      final probe = candidate.labelRect.inflate(4.0);
      final hitsNode = placedNodes.any((p) => p.rect.overlaps(probe));
      final hitsSummary = existingSummaries.any(
        (s) => s.labelRect.inflate(4.0).overlaps(probe),
      );
      if (!hitsNode && !hitsSummary) break;
      wingEdge += sign * 24.0;
      candidate = buildAt(wingEdge);
    }
    return candidate;
  }

  /// Resolves the exact drop intent (nest inside, exact sibling slot index, or root quadrant switch).
  static MindMapDropPreview? resolveDropPreview(
    MindMapDocument doc,
    MindMapTreeLayout layout,
    String draggedId,
    Offset logical,
  ) {
    final draggedNode = doc.root.findNode(draggedId);
    if (draggedNode == null || draggedId == doc.root.id) return null;
    final excludedIds = draggedNode.collectIds();

    // 1. Check core "nest inside" zone on non-root nodes.
    String? bestNestId;
    MindMapDirection? bestNestDir;
    var bestNestDist = double.infinity;
    for (final item in layout.nodes) {
      if (item.depth == 0 || excludedIds.contains(item.node.id)) continue;
      final r = item.rect;
      final coreZone = switch (item.direction) {
        MindMapDirection.right => Rect.fromLTRB(
          r.left + r.width * 0.35,
          r.top + r.height * 0.22,
          r.right + 42,
          r.bottom - r.height * 0.22,
        ),
        MindMapDirection.left => Rect.fromLTRB(
          r.left - 42,
          r.top + r.height * 0.22,
          r.right - r.width * 0.35,
          r.bottom - r.height * 0.22,
        ),
        MindMapDirection.down => Rect.fromLTRB(
          r.left + r.width * 0.22,
          r.top + r.height * 0.35,
          r.right - r.width * 0.22,
          r.bottom + 42,
        ),
        MindMapDirection.up => Rect.fromLTRB(
          r.left + r.width * 0.22,
          r.top - 42,
          r.right - r.width * 0.22,
          r.bottom - r.height * 0.35,
        ),
      };
      if (!coreZone.contains(logical)) continue;
      final dist = (r.center - logical).distance;
      if (dist < bestNestDist) {
        bestNestDist = dist;
        bestNestId = item.node.id;
        bestNestDir = item.direction;
      }
    }
    if (bestNestId != null && bestNestDir != null) {
      final targetRect = layout.byId[bestNestId]!.rect;
      final previewRect = switch (bestNestDir) {
        MindMapDirection.right => Rect.fromLTWH(
          targetRect.right + 24,
          targetRect.center.dy - 16,
          88,
          32,
        ),
        MindMapDirection.left => Rect.fromLTWH(
          targetRect.left - 112,
          targetRect.center.dy - 16,
          88,
          32,
        ),
        MindMapDirection.down => Rect.fromLTWH(
          targetRect.center.dx - 44,
          targetRect.bottom + 24,
          88,
          32,
        ),
        MindMapDirection.up => Rect.fromLTWH(
          targetRect.center.dx - 44,
          targetRect.top - 56,
          88,
          32,
        ),
      };
      return MindMapDropPreview(
        kind: MindMapDropIntentKind.nestInside,
        targetParentId: bestNestId,
        direction: bestNestDir,
        anchorTargetId: bestNestId,
        indicatorRect: previewRect,
      );
    }

    // 2. Check sibling insertion slot bands across all valid (parent, direction) groups.
    MindMapDropPreview? bestSlot;
    var bestSlotDist = double.infinity;

    void considerSiblingGroup(
      String parentId,
      MindMapDirection dir,
      List<MindMapNode> rawChildren, {
      bool requireBand = true,
    }) {
      final remaining = <MindMapPlacedNode>[];
      for (final c in rawChildren) {
        if (excludedIds.contains(c.id)) continue;
        final p = layout.byId[c.id];
        if (p != null) remaining.add(p);
      }
      if (remaining.isEmpty) return;

      var minL = remaining.first.rect.left;
      var minT = remaining.first.rect.top;
      var maxR = remaining.first.rect.right;
      var maxB = remaining.first.rect.bottom;
      for (final r in remaining) {
        if (r.rect.left < minL) minL = r.rect.left;
        if (r.rect.top < minT) minT = r.rect.top;
        if (r.rect.right > maxR) maxR = r.rect.right;
        if (r.rect.bottom > maxB) maxB = r.rect.bottom;
      }
      final band = dir.isHorizontal
          ? Rect.fromLTRB(minL - 44, minT - 38, maxR + 44, maxB + 38)
          : Rect.fromLTRB(minL - 38, minT - 44, maxR + 38, maxB + 44);
      if (requireBand && !band.contains(logical)) return;

      var slotIndex = 0;
      if (dir.isHorizontal) {
        for (var i = 0; i < remaining.length; i++) {
          if (logical.dy > remaining[i].rect.center.dy) {
            slotIndex = i + 1;
          } else {
            break;
          }
        }
      } else {
        for (var i = 0; i < remaining.length; i++) {
          if (logical.dx > remaining[i].rect.center.dx) {
            slotIndex = i + 1;
          } else {
            break;
          }
        }
      }

      final Rect indicator;
      final Offset refPoint;
      if (dir.isHorizontal) {
        final double y;
        final Rect refRect;
        if (slotIndex == 0) {
          refRect = remaining.first.rect;
          y = refRect.top - 14;
        } else if (slotIndex >= remaining.length) {
          refRect = remaining.last.rect;
          y = refRect.bottom + 6;
        } else {
          final prev = remaining[slotIndex - 1].rect;
          final next = remaining[slotIndex].rect;
          refRect = next;
          y = (prev.bottom + next.top) / 2 - 4;
        }
        indicator = Rect.fromLTWH(refRect.left, y, refRect.width, 8);
        refPoint = indicator.center;
      } else {
        final double x;
        final Rect refRect;
        if (slotIndex == 0) {
          refRect = remaining.first.rect;
          x = refRect.left - 14;
        } else if (slotIndex >= remaining.length) {
          refRect = remaining.last.rect;
          x = refRect.right + 6;
        } else {
          final prev = remaining[slotIndex - 1].rect;
          final next = remaining[slotIndex].rect;
          refRect = next;
          x = (prev.right + next.left) / 2 - 4;
        }
        indicator = Rect.fromLTWH(x, refRect.top, 8, refRect.height);
        refPoint = indicator.center;
      }

      final dist = (refPoint - logical).distance;
      if (dist < bestSlotDist) {
        bestSlotDist = dist;
        bestSlot = MindMapDropPreview(
          kind: MindMapDropIntentKind.insertAtSlot,
          targetParentId: parentId,
          direction: dir,
          insertIndex: slotIndex,
          indicatorRect: indicator,
          shiftSiblingIds: [for (final r in remaining) r.node.id],
          shiftBeforeCount: slotIndex,
        );
      }
    }

    for (final parentItem in layout.nodes) {
      if (excludedIds.contains(parentItem.node.id)) continue;
      if (parentItem.node.collapsed || parentItem.node.children.isEmpty) {
        continue;
      }
      if (parentItem.depth == 0) {
        final byDir = <MindMapDirection, List<MindMapNode>>{};
        for (var i = 0; i < parentItem.node.children.length; i++) {
          final branch = parentItem.node.children[i];
          final dir = doc.resolveBranchDirection(i, branch);
          byDir.putIfAbsent(dir, () => []).add(branch);
        }
        for (final entry in byDir.entries) {
          considerSiblingGroup(doc.root.id, entry.key, entry.value);
        }
      } else {
        considerSiblingGroup(
          parentItem.node.id,
          parentItem.direction,
          parentItem.node.children,
        );
      }
    }

    if (bestSlot != null) return bestSlot;

    // 3. Root quadrant sector switching: drag across Up/Down/Left/Right sectors around root.
    final rootItem = layout.byId[doc.root.id];
    if (rootItem == null) return null;
    final delta = logical - rootItem.rect.center;
    final isTopBranch = doc.root.children.any((c) => c.id == draggedId);
    final maxReach = isTopBranch ? 440.0 : 280.0;
    if (delta.distance > maxReach) return null;

    final MindMapDirection sectorDir;
    final normX = delta.dx / math.max(1.0, rootItem.rect.width * 0.55);
    final normY = delta.dy / math.max(1.0, rootItem.rect.height * 0.65);
    if (normX.abs() >= normY.abs()) {
      sectorDir = delta.dx >= 0 ? MindMapDirection.right : MindMapDirection.left;
    } else {
      sectorDir = delta.dy >= 0 ? MindMapDirection.down : MindMapDirection.up;
    }

    final sectorBranches = <MindMapNode>[];
    for (var i = 0; i < doc.root.children.length; i++) {
      final branch = doc.root.children[i];
      if (branch.id != draggedId &&
          doc.resolveBranchDirection(i, branch) == sectorDir) {
        sectorBranches.add(branch);
      }
    }
    if (sectorBranches.isNotEmpty) {
      considerSiblingGroup(
        doc.root.id,
        sectorDir,
        sectorBranches,
        requireBand: false,
      );
      if (bestSlot != null) return bestSlot;
    }

    final previewRect = switch (sectorDir) {
      MindMapDirection.right => Rect.fromLTWH(
        rootItem.rect.right + 36,
        rootItem.rect.center.dy - 17,
        96,
        34,
      ),
      MindMapDirection.left => Rect.fromLTWH(
        rootItem.rect.left - 132,
        rootItem.rect.center.dy - 17,
        96,
        34,
      ),
      MindMapDirection.down => Rect.fromLTWH(
        rootItem.rect.center.dx - 48,
        rootItem.rect.bottom + 36,
        96,
        34,
      ),
      MindMapDirection.up => Rect.fromLTWH(
        rootItem.rect.center.dx - 48,
        rootItem.rect.top - 70,
        96,
        34,
      ),
    };
    return MindMapDropPreview(
      kind: MindMapDropIntentKind.switchRootQuadrant,
      targetParentId: doc.root.id,
      direction: sectorDir,
      insertIndex: doc.root.children.where((c) => c.id != draggedId).length,
      indicatorRect: previewRect,
    );
  }

  /// Translates a [MindMapDropPreview] into a model-level [MindMapDropAction] with exact index.
  static MindMapDropAction dropActionFromPreview(
    MindMapDocument doc,
    String draggedId,
    MindMapDropPreview preview,
  ) {
    if (preview.kind == MindMapDropIntentKind.nestInside) {
      return MindMapDropAction(
        draggedId: draggedId,
        targetParentId: preview.targetParentId,
        clearDirection: true,
      );
    }

    if (preview.targetParentId == doc.root.id) {
      final remainingAll = [
        for (final c in doc.root.children)
          if (c.id != draggedId) c,
      ];
      final remainingInDir = <MindMapNode>[];
      for (var i = 0; i < doc.root.children.length; i++) {
        final c = doc.root.children[i];
        if (c.id == draggedId) continue;
        if (doc.resolveBranchDirection(i, c) == preview.direction) {
          remainingInDir.add(c);
        }
      }
      final int globalIndex;
      final localSlot = preview.insertIndex ?? remainingInDir.length;
      if (remainingInDir.isEmpty) {
        globalIndex = remainingAll.length;
      } else if (localSlot <= 0) {
        final idx = remainingAll.indexWhere(
          (c) => c.id == remainingInDir.first.id,
        );
        globalIndex = idx < 0 ? 0 : idx;
      } else if (localSlot >= remainingInDir.length) {
        final idx = remainingAll.indexWhere(
          (c) => c.id == remainingInDir.last.id,
        );
        globalIndex = idx < 0 ? remainingAll.length : idx + 1;
      } else {
        final idx = remainingAll.indexWhere(
          (c) => c.id == remainingInDir[localSlot].id,
        );
        globalIndex = idx < 0 ? remainingAll.length : idx;
      }
      return MindMapDropAction(
        draggedId: draggedId,
        targetParentId: doc.root.id,
        insertIndex: globalIndex,
        newDirection: preview.direction,
      );
    }

    return MindMapDropAction(
      draggedId: draggedId,
      targetParentId: preview.targetParentId,
      insertIndex: preview.insertIndex,
      clearDirection: true,
    );
  }

  static Offset _cubicAt(
    Offset p0,
    Offset p1,
    Offset p2,
    Offset p3,
    double t,
  ) {
    final u = 1 - t;
    final tt = t * t;
    final uu = u * u;
    final uuu = uu * u;
    final ttt = tt * t;
    return p0 * uuu + p1 * (3 * uu * t) + p2 * (3 * u * tt) + p3 * ttt;
  }
}

/// Self-drawn zero-border miniature branch preview for Book detail cards.
class MindMapMiniPreview extends StatelessWidget {
  const MindMapMiniPreview({
    super.key,
    required this.document,
    this.height = 68,
  });

  final MindMapDocument document;
  final double height;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    return SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(
        painter: _MindMapMiniPreviewPainter(
          root: document.root,
          paper: paper,
        ),
      ),
    );
  }
}

class _MindMapMiniPreviewPainter extends CustomPainter {
  const _MindMapMiniPreviewPainter({
    required this.root,
    required this.paper,
  });

  final MindMapNode root;
  final PaperPalette paper;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rootRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(28, size.height / 2),
        width: 38,
        height: 18,
      ),
      const Radius.circular(9),
    );
    final rootPaint = Paint()
      ..color = mindMapToneColor(root.tone, paper).withValues(alpha: 0.22);
    canvas.drawRRect(rootRect, rootPaint);

    final firstLevel = root.children.take(4).toList();
    if (firstLevel.isEmpty) return;

    final linePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;

    final step = size.height / (firstLevel.length + 1);
    for (var i = 0; i < firstLevel.length; i++) {
      final child = firstLevel[i];
      final cy = step * (i + 1);
      final toneColor = mindMapToneColor(child.tone, paper);
      linePaint.color = toneColor.withValues(alpha: 0.42);

      final path = Path()
        ..moveTo(rootRect.right, size.height / 2)
        ..cubicTo(
          rootRect.right + 18,
          size.height / 2,
          76 - 18,
          cy,
          76,
          cy,
        );
      canvas.drawPath(path, linePaint);

      final childRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(76, cy - 6, 40, 12),
        const Radius.circular(6),
      );
      canvas.drawRRect(
        childRect,
        Paint()..color = toneColor.withValues(alpha: 0.18),
      );

      final grand = child.children.take(2).toList();
      for (var j = 0; j < grand.length; j++) {
        final gy = cy + (j == 0 ? -5.0 : 5.0) * (grand.length > 1 ? 1 : 0);
        final gPath = Path()
          ..moveTo(childRect.right, cy)
          ..cubicTo(
            childRect.right + 12,
            cy,
            134 - 12,
            gy,
            134,
            gy,
          );
        canvas.drawPath(gPath, linePaint);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(134, gy - 4, 28, 8),
            const Radius.circular(4),
          ),
          Paint()..color = toneColor.withValues(alpha: 0.13),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _MindMapMiniPreviewPainter oldDelegate) =>
      oldDelegate.root != root || oldDelegate.paper != paper;
}

/// Offscreen full-resolution PNG renderer for any MindMapDocument.
Future<Uint8List> exportMindMapPng(
  MindMapDocument doc, {
  required PaperPalette paper,
  double pixelRatio = 2.0,
}) async {
  final layout = MindMapTreeLayout.compute(doc);
  const pad = 64.0;
  final bounds = layout.contentBounds;
  final logicalWidth = (bounds.width + pad * 2).clamp(480.0, 4800.0);
  final logicalHeight = (bounds.height + pad * 2 + 44).clamp(320.0, 4800.0);
  // Clamp output raster dimension to <= 4096px per edge so mobile GPU texture
  // limits (GL_MAX_TEXTURE_SIZE) and RAM never OOM on large mind maps.
  const maxRasterEdge = 4096.0;
  final maxLogicalEdge = math.max(logicalWidth, logicalHeight);
  final safeRatio = math.min(
    pixelRatio.clamp(0.5, 2.0),
    maxRasterEdge / maxLogicalEdge,
  );

  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.scale(safeRatio, safeRatio);

  // Warm archival paper background
  canvas.drawRect(
    Rect.fromLTWH(0, 0, logicalWidth, logicalHeight),
    Paint()..color = paper.canvas,
  );

  // Header caption
  final headerTp = TextPainter(
    text: TextSpan(
      text: doc.title,
      style: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        color: paper.ink,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: logicalWidth - pad * 2);
  headerTp.paint(canvas, const Offset(pad, 24));

  canvas.save();
  canvas.translate(pad - bounds.left, pad + 36 - bounds.top);

  final edgesPainter = _MindMapEdgesPainter(
    layout: layout,
    cache: _MindMapEdgePathCache.build(layout),
    paper: paper,
    dropPreview: null,
  );
  edgesPainter.paint(canvas, Size(bounds.width, bounds.height));

  for (final item in layout.nodes) {
    final isRoot = item.depth == 0;
    final tone = mindMapToneColor(item.node.tone, paper);
    final fill = isRoot
        ? Color.alphaBlend(tone.withValues(alpha: 0.06), paper.sheet)
        : paper.sheet;
    final rrect = RRect.fromRectAndRadius(
      item.rect,
      Radius.circular(isRoot ? 20 : 16),
    );
    canvas.drawRRect(
      rrect.shift(const Offset(0, 2)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.04)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );
    canvas.drawRRect(rrect, Paint()..color = fill);
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = isRoot ? tone.withValues(alpha: 0.30) : paper.hairline,
    );
    canvas.drawCircle(
      Offset(item.rect.left + 16, item.rect.center.dy),
      4.2,
      Paint()..color = tone,
    );

    final tp = TextPainter(
      text: TextSpan(
        text: item.node.title,
        style: TextStyle(
          fontSize: isRoot ? 15.5 : 13.5,
          fontWeight: isRoot ? FontWeight.w700 : FontWeight.w600,
          color: paper.ink,
          height: 1.3,
        ),
      ),
      maxLines: 3,
      ellipsis: '…',
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: item.rect.width - 38);
    tp.paint(
      canvas,
      Offset(
        item.rect.left + 28,
        item.rect.center.dy - tp.height / 2,
      ),
    );
  }

  for (final s in layout.summaries) {
    final rrect = RRect.fromRectAndRadius(
      s.labelRect,
      const Radius.circular(14),
    );
    final tone = mindMapToneColor(s.group.tone, paper);
    canvas.drawRRect(
      rrect,
      Paint()..color = tone.withValues(alpha: 0.15),
    );
    final tp = TextPainter(
      text: TextSpan(
        text: s.group.title,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: paper.ink,
        ),
      ),
      maxLines: 2,
      ellipsis: '…',
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: s.labelRect.width - 20);
    tp.paint(
      canvas,
      Offset(
        s.labelRect.center.dx - tp.width / 2,
        s.labelRect.center.dy - tp.height / 2,
      ),
    );
  }

  canvas.restore();
  final picture = recorder.endRecording();
  ui.Image? image;
  try {
    image = await picture.toImage(
      (logicalWidth * safeRatio).round().clamp(1, 4096),
      (logicalHeight * safeRatio).round().clamp(1, 4096),
    );
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    if (byteData == null) {
      throw StateError('Unable to encode mind map PNG image.');
    }
    return byteData.buffer.asUint8List();
  } finally {
    image?.dispose();
    picture.dispose();
  }
}

class MindMapCanvasView extends StatefulWidget {
  const MindMapCanvasView({
    super.key,
    required this.document,
    required this.layout,
    required this.selectedNodeId,
    required this.multiSelectedSiblingIds,
    required this.linkingFromNodeId,
    required this.onSelectNode,
    required this.onToggleMultiSelectNode,
    required this.onRenameNode,
    this.onEditingChanged,
    required this.onToggleCollapse,
    required this.onMoveNode,
    required this.onDropDeckMaterial,
    required this.onTapAnchor,
    required this.onTapCrossLink,
    required this.onTapSummaryGroup,
    required this.transformationController,
    required this.onViewportChanged,
  });

  final MindMapDocument document;
  final MindMapTreeLayout layout;
  final String? selectedNodeId;
  final Set<String> multiSelectedSiblingIds;
  final String? linkingFromNodeId;
  final ValueChanged<String?> onSelectNode;
  final ValueChanged<String> onToggleMultiSelectNode;
  final void Function(String nodeId, String nextTitle) onRenameNode;
  final ValueChanged<bool>? onEditingChanged;
  final ValueChanged<String> onToggleCollapse;
  final ValueChanged<MindMapDropAction> onMoveNode;
  final void Function(MindMapDeckMaterial material, String? targetParentId)
  onDropDeckMaterial;
  final ValueChanged<MindMapNode> onTapAnchor;
  final ValueChanged<MindMapCrossLink> onTapCrossLink;
  final ValueChanged<MindMapSummaryGroup> onTapSummaryGroup;
  final TransformationController transformationController;
  final VoidCallback onViewportChanged;

  @override
  State<MindMapCanvasView> createState() => MindMapCanvasViewState();
}

class MindMapCanvasViewState extends State<MindMapCanvasView>
    with SingleTickerProviderStateMixin {
  static const double _worldOrigin = 2400.0;
  static const double _worldExtent = 5600.0;
  // Below this node count, mount the full scene inside a GPU-cached
  // RepaintBoundary so pan & pinch-zoom run at 0 Dart rebuilds / 0 repaints.
  static const int _fullMountThreshold = 160;
  static const double _cullBufferPx = 560.0;

  String? _editingNodeId;
  final _inlineEditController = TextEditingController();
  final _inlineFocusNode = FocusNode();

  String? _draggingNodeId;
  MindMapDropPreview? _dropPreview;

  late final AnimationController _motionController;
  Map<String, Offset> _startNodeOffsets = const {};
  Map<String, Offset> _targetNodeOffsets = const {};
  Map<String, Offset> _currentNodeOffsets = const {};

  late _MindMapEdgePathCache _edgeCache;
  Size _lastViewportSize = Size.zero;
  Rect? _mountedLogicalRect;

  @override
  void initState() {
    super.initState();
    _edgeCache = _MindMapEdgePathCache.build(widget.layout);
    _motionController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )
      ..addListener(_onMotionTick)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() {
            _startNodeOffsets = _targetNodeOffsets;
            _currentNodeOffsets = _targetNodeOffsets;
          });
        }
      });
    widget.transformationController.addListener(_onMatrixChanged);
    _inlineFocusNode.addListener(() {
      if (!_inlineFocusNode.hasFocus && _editingNodeId != null) {
        commitInlineEdit();
      }
    });
  }

  @override
  void didUpdateWidget(covariant MindMapCanvasView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transformationController != widget.transformationController) {
      oldWidget.transformationController.removeListener(_onMatrixChanged);
      widget.transformationController.addListener(_onMatrixChanged);
    }
    if (!identical(oldWidget.layout, widget.layout)) {
      _edgeCache = _MindMapEdgePathCache.build(widget.layout);
      _mountedLogicalRect = null;
      if (oldWidget.layout.nodes.isNotEmpty) {
        _animateLayoutMorph(oldWidget.layout, widget.layout);
      }
    }
  }

  @override
  void dispose() {
    _motionController.dispose();
    widget.transformationController.removeListener(_onMatrixChanged);
    _inlineEditController.dispose();
    _inlineFocusNode.dispose();
    super.dispose();
  }

  void _onMotionTick() {
    if (!mounted) return;
    final t = Curves.easeOutCubic.transform(_motionController.value);
    final keys = <String>{
      ..._startNodeOffsets.keys,
      ..._targetNodeOffsets.keys,
    };
    final next = <String, Offset>{};
    for (final k in keys) {
      final a = _startNodeOffsets[k] ?? Offset.zero;
      final b = _targetNodeOffsets[k] ?? Offset.zero;
      final lerped = Offset.lerp(a, b, t) ?? Offset.zero;
      if (lerped.dx.abs() > 0.25 || lerped.dy.abs() > 0.25) {
        next[k] = lerped;
      }
    }
    setState(() => _currentNodeOffsets = next);
  }

  void _animateLayoutMorph(
    MindMapTreeLayout oldLayout,
    MindMapTreeLayout newLayout,
  ) {
    final start = <String, Offset>{};
    for (final item in newLayout.nodes) {
      final oldItem = oldLayout.byId[item.node.id];
      if (oldItem == null) continue;
      final prevOffset = _currentNodeOffsets[item.node.id] ?? Offset.zero;
      final delta = (oldItem.rect.center + prevOffset) - item.rect.center;
      if ((delta.dx.abs() > 0.8 || delta.dy.abs() > 0.8) &&
          delta.distance < 1600.0) {
        start[item.node.id] = delta;
      }
    }
    if (start.isEmpty) {
      if (_currentNodeOffsets.isNotEmpty) {
        _startNodeOffsets = const {};
        _targetNodeOffsets = const {};
        _currentNodeOffsets = const {};
      }
      return;
    }
    _startNodeOffsets = start;
    _targetNodeOffsets = const {};
    _currentNodeOffsets = start;
    _motionController.forward(from: 0.0);
  }

  void _updateDropPreviewOffsets(MindMapDropPreview? preview) {
    final target = <String, Offset>{};
    if (preview != null &&
        preview.kind == MindMapDropIntentKind.insertAtSlot &&
        preview.shiftSiblingIds.isNotEmpty) {
      for (var i = 0; i < preview.shiftSiblingIds.length; i++) {
        final sibId = preview.shiftSiblingIds[i];
        final delta = i < preview.shiftBeforeCount ? -18.0 : 18.0;
        final shift = preview.direction.isHorizontal
            ? Offset(0, delta)
            : Offset(delta, 0);
        final sibNode = widget.document.root.findNode(sibId);
        if (sibNode != null) {
          for (final descId in sibNode.collectIds()) {
            target[descId] = shift;
          }
        } else {
          target[sibId] = shift;
        }
      }
    }
    _startNodeOffsets = Map.of(_currentNodeOffsets);
    _targetNodeOffsets = target;
    if (_startNodeOffsets.isEmpty && _targetNodeOffsets.isEmpty) return;
    _motionController.forward(from: 0.0);
  }

  void _onMatrixChanged() {
    if (!mounted) return;
    // For typical maps (<= _fullMountThreshold nodes), all widgets stay mounted
    // inside the InteractiveViewer GPU layer — zero Dart rebuilds during pan/zoom!
    if (widget.layout.nodes.length > _fullMountThreshold &&
        !_lastViewportSize.isEmpty) {
      final rawVisible = _rawVisibleLogicalRect(_lastViewportSize);
      final mounted = _mountedLogicalRect;
      if (mounted == null ||
          rawVisible.left < mounted.left + 80 ||
          rawVisible.right > mounted.right - 80 ||
          rawVisible.top < mounted.top + 80 ||
          rawVisible.bottom > mounted.bottom - 80) {
        setState(() {
          _mountedLogicalRect = rawVisible.inflate(_cullBufferPx);
        });
      }
    }
    widget.onViewportChanged();
  }

  void centerContent(Size viewportSize, {double scale = 1.0}) {
    final bounds = widget.layout.contentBounds;
    final worldCenter = Offset(
      _worldOrigin + bounds.center.dx,
      _worldOrigin + bounds.center.dy,
    );
    final clampedScale = scale.clamp(0.25, 2.5);
    final tx = viewportSize.width / 2 - worldCenter.dx * clampedScale;
    final ty = viewportSize.height / 2 - worldCenter.dy * clampedScale;
    widget.transformationController.value = mindMapTransformMatrix(
      tx: tx,
      ty: ty,
      scale: clampedScale,
    );
  }

  // The keyboard, material tray and orientation can all resize this viewport.
  // Use the final layout coordinates, keeping the user's current zoom.
  void _revealNode(String id) {
    final viewport = _lastViewportSize;
    final rect = widget.layout.byId[id]?.rect;
    if (viewport.isEmpty || rect == null) return;
    final matrix = widget.transformationController.value;
    final scale = matrix.getMaxScaleOnAxis();
    final center = rect.center + const Offset(_worldOrigin, _worldOrigin);
    if (viewport.width >= 720 &&
        (Offset.zero & viewport).deflate(32).contains(
          MatrixUtils.transformPoint(matrix, center))) {
      return;
    }
    widget.transformationController.value = mindMapTransformMatrix(
      tx: viewport.width / 2 - center.dx * scale,
      ty: viewport.height * 0.43 - center.dy * scale,
      scale: scale,
    );
  }

  void beginInlineEdit(MindMapNode node) {
    if (_editingNodeId == node.id) return;
    commitInlineEdit();
    if (widget.selectedNodeId != node.id) widget.onSelectNode(node.id);
    widget.onEditingChanged?.call(true);
    setState(() {
      _editingNodeId = node.id;
      _inlineEditController.text = node.title;
      _inlineEditController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: node.title.length,
      );
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _editingNodeId != node.id) return;
      _inlineFocusNode.requestFocus();
      _revealNode(node.id);
    });
  }

  void commitInlineEdit() {
    final id = _editingNodeId;
    if (id == null) return;
    final next = _inlineEditController.text.trim();
    setState(() => _editingNodeId = null);
    widget.onEditingChanged?.call(false);
    if (next.isNotEmpty && widget.document.root.findNode(id)?.title != next) {
      widget.onRenameNode(id, next);
    }
  }

  Rect _rawVisibleLogicalRect(Size viewportSize) {
    final matrix = widget.transformationController.value;
    final scale = mindMapMatrixScale(matrix).clamp(0.25, 2.5);
    final translation = matrix.getTranslation();
    final worldLeft = -translation.x / scale;
    final worldTop = -translation.y / scale;
    final worldRight = (viewportSize.width - translation.x) / scale;
    final worldBottom = (viewportSize.height - translation.y) / scale;
    return Rect.fromLTRB(
      worldLeft - _worldOrigin,
      worldTop - _worldOrigin,
      worldRight - _worldOrigin,
      worldBottom - _worldOrigin,
    );
  }

  void _updateNodeDrag(Offset globalPosition, BuildContext canvasContext) {
    final box = canvasContext.findRenderObject() as RenderBox?;
    if (box == null || _draggingNodeId == null) return;
    final viewportOffset = box.globalToLocal(globalPosition);
    final scenePoint = widget.transformationController.toScene(viewportOffset);
    final logical = Offset(
      scenePoint.dx - _worldOrigin,
      scenePoint.dy - _worldOrigin,
    );

    final nextPreview = MindMapTreeLayout.resolveDropPreview(
      widget.document,
      widget.layout,
      _draggingNodeId!,
      logical,
    );

    if (nextPreview != _dropPreview) {
      setState(() => _dropPreview = nextPreview);
      _updateDropPreviewOffsets(nextPreview);
    }
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportSize = Size(constraints.maxWidth, constraints.maxHeight);
        if (_lastViewportSize != viewportSize && _editingNodeId != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _editingNodeId != null) _revealNode(_editingNodeId!);
          });
        }
        _lastViewportSize = viewportSize;

        final useCulling = widget.layout.nodes.length > _fullMountThreshold;
        final Rect? cullRect = useCulling
            ? (_mountedLogicalRect ??= _rawVisibleLogicalRect(
                viewportSize,
              ).inflate(_cullBufferPx))
            : null;

        final visibleNodes = cullRect == null
            ? widget.layout.nodes
            : widget.layout.nodes.where((n) {
                final offset = _currentNodeOffsets[n.node.id] ?? Offset.zero;
                return n.node.id == widget.selectedNodeId ||
                    n.node.id == _editingNodeId ||
                    n.rect.shift(offset).overlaps(cullRect);
              }).toList();

        return DragTarget<MindMapDeckMaterial>(
          onAcceptWithDetails: (details) {
            widget.onDropDeckMaterial(details.data, widget.selectedNodeId);
          },
          builder: (context, deckCandidate, _) {
            return GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () {
                if (_editingNodeId != null) commitInlineEdit();
                widget.onSelectNode(null);
              },
              child: Stack(
                children: [
                  Positioned.fill(
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: _MindMapDotGridPainter(
                          paper: paper,
                          controller: widget.transformationController,
                        ),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: InteractiveViewer(
                      transformationController: widget.transformationController,
                      constrained: false,
                      minScale: 0.25,
                      maxScale: 2.5,
                      scaleFactor: 640.0,
                      boundaryMargin: const EdgeInsets.all(double.infinity),
                      child: SizedBox(
                        width: _worldExtent,
                        height: _worldExtent,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Positioned.fill(
                              child: RepaintBoundary(
                                child: CustomPaint(
                                  painter: _MindMapEdgesPainter(
                                    layout: widget.layout,
                                    cache: _edgeCache,
                                    paper: paper,
                                    worldOrigin: _worldOrigin,
                                    dropPreview: _dropPreview,
                                    animatedNodeOffsets: _currentNodeOffsets,
                                  ),
                                ),
                              ),
                            ),
                            for (final s in widget.layout.summaries)
                              if (cullRect == null ||
                                  s.labelRect.overlaps(cullRect))
                                Positioned(
                                  key: ValueKey('mindmap-sum-pos-${s.group.id}'),
                                  left: _worldOrigin + s.labelRect.left,
                                  top: _worldOrigin + s.labelRect.top,
                                  width: s.labelRect.width,
                                  height: s.labelRect.height,
                                  child: _buildSummaryChip(s, paper),
                                ),
                            for (final c in widget.layout.crossLinks)
                              if (cullRect == null || c.bounds.overlaps(cullRect))
                                Positioned(
                                  key: ValueKey('mindmap-link-pos-${c.link.id}'),
                                  left: _worldOrigin + c.midPoint.dx - 54,
                                  top: _worldOrigin + c.midPoint.dy - 14,
                                  width: 108,
                                  height: 28,
                                  child: Center(
                                    child: _buildCrossLinkLabel(c.link, paper),
                                  ),
                                ),
                            for (final placed in visibleNodes)
                              () {
                                final shift =
                                    _currentNodeOffsets[placed.node.id] ??
                                        Offset.zero;
                                return Positioned(
                                  key: ValueKey('mindmap-pos-${placed.node.id}'),
                                  left: _worldOrigin +
                                      placed.rect.left +
                                      shift.dx,
                                  top: _worldOrigin +
                                      placed.rect.top +
                                      shift.dy,
                                  width: placed.rect.width,
                                  height: placed.rect.height,
                                  child: _buildNodeWidget(
                                    context,
                                    placed,
                                    paper,
                                    scheme,
                                  ),
                                );
                              }(),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildSummaryChip(MindMapSummaryLayout item, PaperPalette paper) {
    final tone = mindMapToneColor(item.group.tone, paper);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: BorderSide(color: tone.withValues(alpha: 0.28)),
    );
    return Material(
      key: ValueKey('mindmap-summary-${item.group.id}'),
      color: Color.alphaBlend(tone.withValues(alpha: 0.09), paper.sheet),
      shape: shape,
      child: InkWell(
        customBorder: shape,
        onTap: () => widget.onTapSummaryGroup(item.group),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: Center(
            child: Text(
              item.group.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: paper.ink,
                height: 1.2,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCrossLinkLabel(MindMapCrossLink link, PaperPalette paper) {
    final text = link.label.trim().isEmpty ? '关联' : link.label.trim();
    final shape = StadiumBorder(
      side: BorderSide(color: paper.specularTopColor.withValues(alpha: 0.65)),
    );
    return Material(
      color: paper.elevated,
      shape: shape,
      child: InkWell(
        customBorder: shape,
        onTap: () => widget.onTapCrossLink(link),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: paper.inkMuted,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEdgeCollapseDot(
    MindMapPlacedNode placed,
    Color tone,
    PaperPalette paper,
  ) {
    final node = placed.node;
    final collapsed = node.collapsed;
    final badge = GestureDetector(
      key: ValueKey('mindmap-collapse-dot-${node.id}'),
      onTap: () => widget.onToggleCollapse(node.id),
      child: Container(
        padding: collapsed
            ? const EdgeInsets.symmetric(horizontal: 6, vertical: 2)
            : EdgeInsets.zero,
        width: collapsed ? null : 18,
        height: 18,
        decoration: BoxDecoration(
          color: collapsed
              ? Color.alphaBlend(tone.withValues(alpha: 0.16), paper.sheet)
              : paper.sheet,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: tone.withValues(alpha: 0.55), width: 1.2),
          boxShadow: paper.cardShadows,
        ),
        child: Center(
          child: collapsed
              ? Text(
                  '+${node.children.length}',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: tone,
                    height: 1.1,
                  ),
                )
              : Icon(Icons.remove_rounded, size: 11, color: tone),
        ),
      ),
    );

    return switch (placed.direction) {
      MindMapDirection.right => Positioned(
        right: -9,
        top: 0,
        bottom: 0,
        child: Center(child: badge),
      ),
      MindMapDirection.left => Positioned(
        left: -9,
        top: 0,
        bottom: 0,
        child: Center(child: badge),
      ),
      MindMapDirection.down => Positioned(
        left: 0,
        right: 0,
        bottom: -9,
        child: Center(child: badge),
      ),
      MindMapDirection.up => Positioned(
        left: 0,
        right: 0,
        top: -9,
        child: Center(child: badge),
      ),
    };
  }

  Widget _buildNodeWidget(
    BuildContext canvasContext,
    MindMapPlacedNode placed,
    PaperPalette paper,
    ColorScheme scheme,
  ) {
    final node = placed.node;
    final isRoot = placed.depth == 0;
    final selected = widget.selectedNodeId == node.id;
    final multiSelected = widget.multiSelectedSiblingIds.contains(node.id);
    final linkingSource = widget.linkingFromNodeId == node.id;
    final editing = _editingNodeId == node.id;
    final tone = mindMapToneColor(node.tone, paper);
    final active = selected || multiSelected || linkingSource;

    final fillColor = active
        ? Color.alphaBlend(tone.withValues(alpha: 0.10), paper.sheet)
        : isRoot
        ? Color.alphaBlend(tone.withValues(alpha: 0.05), paper.sheet)
        : paper.sheet;

    final radius = isRoot ? 14.0 : 11.0;
    final borderRadius = BorderRadius.circular(radius);
    final borderShape = RoundedRectangleBorder(
      borderRadius: borderRadius,
      side: BorderSide(
        color: active
            ? tone.withValues(alpha: 0.72)
            : (isRoot
                  ? tone.withValues(alpha: 0.34)
                  : paper.specularTopColor.withValues(alpha: 0.65)),
        width: active ? 1.5 : 1.0,
      ),
    );
    final nodeShadow = selected
        ? paper.cardShadows
        : const <BoxShadow>[
            BoxShadow(
              color: Color(0x0A1C1917),
              blurRadius: 4,
              offset: Offset(0, 1.5),
            ),
          ];

    final cardCore = DragTarget<MindMapDeckMaterial>(
      onAcceptWithDetails: (details) {
        widget.onDropDeckMaterial(details.data, node.id);
      },
      builder: (context, deckHover, _) {
        final highlightFill = deckHover.isNotEmpty
            ? Color.alphaBlend(scheme.primary.withValues(alpha: 0.14), fillColor)
            : fillColor;
        return DecoratedBox(
          decoration: ShapeDecoration(
            color: highlightFill,
            shape: borderShape,
            shadows: nodeShadow,
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: borderRadius,
            child: InkWell(
              key: ValueKey('mindmap-node-${node.id}'),
              borderRadius: borderRadius,
              onTap: () {
                if (HardwareKeyboard.instance.isShiftPressed) {
                  commitInlineEdit();
                  widget.onToggleMultiSelectNode(node.id);
                } else if (_editingNodeId != null && !editing) {
                  beginInlineEdit(node);
                } else {
                  widget.onSelectNode(node.id);
                  if (!editing && _lastViewportSize.width < 720) {
                    _revealNode(node.id);
                  }
                }
              },
              onDoubleTap: () => beginInlineEdit(node),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: isRoot ? 16 : 13,
                  vertical: isRoot ? 10 : 8,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: isRoot ? 8.5 : 7.0,
                          height: isRoot ? 8.5 : 7.0,
                          decoration: BoxDecoration(
                            color: tone,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: editing
                              ? TextField(
                                  controller: _inlineEditController,
                                  focusNode: _inlineFocusNode,
                                  onSubmitted: (_) => commitInlineEdit(),
                                  style: TextStyle(
                                    fontSize: isRoot ? 15.0 : 13.2,
                                    fontWeight: FontWeight.w700,
                                    color: paper.ink,
                                  ),
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    contentPadding: EdgeInsets.zero,
                                    filled: false,
                                    border: InputBorder.none,
                                  ),
                                )
                              : Text(
                                  node.title,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: isRoot ? 15.0 : 13.2,
                                    fontWeight: isRoot
                                        ? FontWeight.w700
                                        : FontWeight.w600,
                                    color: paper.ink,
                                    height: 1.25,
                                  ),
                                ),
                        ),
                      ],
                    ),
                    if (node.hasBacksideNote || node.hasAnchor) ...[
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          if (node.hasBacksideNote)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: Icon(
                                Icons.sticky_note_2_outlined,
                                size: 12.5,
                                color: paper.inkSubtle,
                              ),
                            ),
                          if (node.hasAnchor)
                            Flexible(
                              child: GestureDetector(
                                onTap: () => widget.onTapAnchor(node),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: paper.subtleFill,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    node.anchor!.pageNumber != null
                                        ? 'P.${node.anchor!.pageNumber}'
                                        : (node.anchor!.hasNote ? '信笺' : '摘录'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10.2,
                                      fontWeight: FontWeight.w600,
                                      color: scheme.primary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );

    final cardBody = (!isRoot && node.children.isNotEmpty && !editing)
        ? Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(child: cardCore),
              _buildEdgeCollapseDot(placed, tone, paper),
            ],
          )
        : cardCore;

    if (isRoot || editing) return cardBody;

    return LongPressDraggable<String>(
      data: node.id,
      onDragStarted: () {
        HapticFeedback.selectionClick();
        setState(() {
          _draggingNodeId = node.id;
          _dropPreview = null;
        });
      },
      onDragUpdate: (details) =>
          _updateNodeDrag(details.globalPosition, canvasContext),
      onDragEnd: (_) {
        final dragged = _draggingNodeId;
        final preview = _dropPreview;
        setState(() {
          _draggingNodeId = null;
          _dropPreview = null;
        });
        _updateDropPreviewOffsets(null);
        if (dragged != null && preview != null) {
          HapticFeedback.lightImpact();
          widget.onMoveNode(
            MindMapTreeLayout.dropActionFromPreview(
              widget.document,
              dragged,
              preview,
            ),
          );
        }
      },
      feedback: Material(
        color: Colors.transparent,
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
            child: Opacity(
              opacity: 0.94,
              child: SizedBox(
                width: placed.rect.width,
                height: placed.rect.height,
                child: cardCore,
              ),
            ),
          ),
        ),
      ),
      childWhenDragging: Opacity(opacity: 0.35, child: cardBody),
      child: cardBody,
    );
  }
}

/// Pre-built GPU-friendly geometry cache per [MindMapTreeLayout] so edges,
/// summary braces, and dashed cross-links avoid per-frame Path / computeMetrics
/// allocation during pan & zoom.
class _MindMapEdgePathCache {
  const _MindMapEdgePathCache({
    required this.edgesByTone,
    required this.bracesByTone,
    required this.crossLinksPath,
  });

  final Map<MindMapTone, Path> edgesByTone;
  final Map<MindMapTone, Path> bracesByTone;
  final Path crossLinksPath;

  static _MindMapEdgePathCache build(MindMapTreeLayout layout) {
    final edgesByTone = <MindMapTone, Path>{};
    for (final edge in layout.edges) {
      final path = edgesByTone.putIfAbsent(edge.tone, Path.new);
      _appendEdgeCurve(path, edge.from, edge.to, edge.direction);
    }

    final bracesByTone = <MindMapTone, Path>{};
    for (final s in layout.summaries) {
      final path = bracesByTone.putIfAbsent(s.group.tone, Path.new);
      _appendSummaryBrace(path, s);
    }

    final crossLinksPath = Path();
    for (final c in layout.crossLinks) {
      final curve = Path()
        ..moveTo(c.start.dx, c.start.dy)
        ..cubicTo(
          c.control1.dx,
          c.control1.dy,
          c.control2.dx,
          c.control2.dy,
          c.end.dx,
          c.end.dy,
        );
      for (final metric in curve.computeMetrics()) {
        var distance = 0.0;
        while (distance < metric.length) {
          crossLinksPath.addPath(
            metric.extractPath(
              distance,
              math.min(distance + 6.0, metric.length),
            ),
            Offset.zero,
          );
          distance += 11.0;
        }
      }
      final dir = (c.end - c.control2);
      final angle = math.atan2(dir.dy, dir.dx);
      const arrowLen = 8.5;
      final p1 = Offset(
        c.end.dx - arrowLen * math.cos(angle - 0.45),
        c.end.dy - arrowLen * math.sin(angle - 0.45),
      );
      final p2 = Offset(
        c.end.dx - arrowLen * math.cos(angle + 0.45),
        c.end.dy - arrowLen * math.sin(angle + 0.45),
      );
      crossLinksPath
        ..moveTo(p1.dx, p1.dy)
        ..lineTo(c.end.dx, c.end.dy)
        ..lineTo(p2.dx, p2.dy);
    }

    return _MindMapEdgePathCache(
      edgesByTone: edgesByTone,
      bracesByTone: bracesByTone,
      crossLinksPath: crossLinksPath,
    );
  }

  static void _appendEdgeCurve(
    Path path,
    Offset from,
    Offset to,
    MindMapDirection direction,
  ) {
    path.moveTo(from.dx, from.dy);
    if (direction.isHorizontal) {
      final ctrlDx = (to.dx - from.dx).abs() * 0.5;
      final sign = direction.sign.toDouble();
      path.cubicTo(
        from.dx + sign * ctrlDx,
        from.dy,
        to.dx - sign * ctrlDx,
        to.dy,
        to.dx,
        to.dy,
      );
    } else {
      final ctrlDy = (to.dy - from.dy).abs() * 0.5;
      final sign = direction.sign.toDouble();
      path.cubicTo(
        from.dx,
        from.dy + sign * ctrlDy,
        to.dx,
        to.dy - sign * ctrlDy,
        to.dx,
        to.dy,
      );
    }
  }

  static void _appendSummaryBrace(Path path, MindMapSummaryLayout s) {
    final spanLen = (s.spanEnd - s.spanStart).abs();
    final r = math.min(10.0, math.max(2.5, spanLen / 4));
    final sign = s.direction.sign.toDouble();
    final wingEdge = s.bracketPos;
    final spine = wingEdge + sign * MindMapTreeLayout.summaryWingDepth;
    final peak = spine + sign * MindMapTreeLayout.summaryPeakDepth;
    final mid = (s.spanStart + s.spanEnd) / 2;

    if (s.direction.isHorizontal) {
      path
        ..moveTo(wingEdge, s.spanStart)
        ..quadraticBezierTo(spine, s.spanStart, spine, s.spanStart + r)
        ..lineTo(spine, mid - r)
        ..quadraticBezierTo(spine, mid, peak, mid)
        ..quadraticBezierTo(spine, mid, spine, mid + r)
        ..lineTo(spine, s.spanEnd - r)
        ..quadraticBezierTo(spine, s.spanEnd, wingEdge, s.spanEnd)
        ..moveTo(peak, mid)
        ..lineTo(s.armTip.dx, s.armTip.dy);
    } else {
      path
        ..moveTo(s.spanStart, wingEdge)
        ..quadraticBezierTo(s.spanStart, spine, s.spanStart + r, spine)
        ..lineTo(mid - r, spine)
        ..quadraticBezierTo(mid, spine, mid, peak)
        ..quadraticBezierTo(mid, spine, mid + r, spine)
        ..lineTo(s.spanEnd - r, spine)
        ..quadraticBezierTo(s.spanEnd, spine, s.spanEnd, wingEdge)
        ..moveTo(mid, peak)
        ..lineTo(s.armTip.dx, s.armTip.dy);
    }
  }
}

class _MindMapDotGridPainter extends CustomPainter {
  _MindMapDotGridPainter({
    required this.paper,
    required this.controller,
  }) : super(repaint: controller);

  final PaperPalette paper;
  final TransformationController controller;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final matrix = controller.value;
    final scale = mindMapMatrixScale(matrix).clamp(0.25, 2.5);
    final rawStep = 28.0 * scale;
    final step = rawStep < 14.0 ? rawStep * 2 : rawStep;
    if (step < 8.0) return;

    final tx = matrix.getTranslation().x % step;
    final ty = matrix.getTranslation().y % step;
    final cols = ((size.width - tx) / step).ceil().clamp(0, 220);
    final rows = ((size.height - ty) / step).ceil().clamp(0, 220);
    final count = cols * rows;
    if (count == 0) return;

    final coords = Float32List(count * 2);
    var idx = 0;
    for (var c = 0; c < cols; c++) {
      final x = tx + c * step;
      if (x >= size.width) break;
      for (var r = 0; r < rows; r++) {
        final y = ty + r * step;
        if (y >= size.height) break;
        coords[idx++] = x;
        coords[idx++] = y;
      }
    }
    if (idx == 0) return;

    final dotPaint = Paint()
      ..color = paper.inkSubtle.withValues(alpha: 0.16)
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round;

    canvas.drawRawPoints(
      ui.PointMode.points,
      idx == coords.length ? coords : Float32List.sublistView(coords, 0, idx),
      dotPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _MindMapDotGridPainter oldDelegate) =>
      oldDelegate.paper != paper || oldDelegate.controller != controller;
}

class _MindMapEdgesPainter extends CustomPainter {
  const _MindMapEdgesPainter({
    required this.layout,
    required this.cache,
    required this.paper,
    required this.dropPreview,
    this.animatedNodeOffsets = const {},
    this.worldOrigin = 0.0,
  });

  final MindMapTreeLayout layout;
  final _MindMapEdgePathCache cache;
  final PaperPalette paper;
  final double worldOrigin;
  final MindMapDropPreview? dropPreview;
  final Map<String, Offset> animatedNodeOffsets;

  @override
  void paint(Canvas canvas, Size size) {
    if (worldOrigin != 0) {
      canvas.save();
      canvas.translate(worldOrigin, worldOrigin);
    }

    final edgePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.1
      ..strokeCap = StrokeCap.round;

    if (animatedNodeOffsets.isEmpty) {
      // Fast batched path: 1 drawPath call per color tone.
      for (final entry in cache.edgesByTone.entries) {
        edgePaint.color = mindMapToneColor(entry.key, paper).withValues(
          alpha: 0.45,
        );
        canvas.drawPath(entry.value, edgePaint);
      }
    } else {
      final dynamicByTone = <MindMapTone, Path>{};
      for (final edge in layout.edges) {
        final fromShift = animatedNodeOffsets[edge.fromNodeId] ?? Offset.zero;
        final toShift = animatedNodeOffsets[edge.toNodeId] ?? Offset.zero;
        final path = dynamicByTone.putIfAbsent(edge.tone, Path.new);
        _MindMapEdgePathCache._appendEdgeCurve(
          path,
          edge.from + fromShift,
          edge.to + toShift,
          edge.direction,
        );
      }
      for (final entry in dynamicByTone.entries) {
        edgePaint.color = mindMapToneColor(entry.key, paper).withValues(
          alpha: 0.45,
        );
        canvas.drawPath(entry.value, edgePaint);
      }
    }

    // Pre-cached 4-way expanded summary curly braces
    final bracePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;
    for (final entry in cache.bracesByTone.entries) {
      bracePaint.color = mindMapToneColor(entry.key, paper).withValues(
        alpha: 0.70,
      );
      canvas.drawPath(entry.value, bracePaint);
    }

    // Pre-cached cross-branch dashed Bezier links + arrowheads
    if (layout.crossLinks.isNotEmpty) {
      final linkPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round
        ..color = paper.cinnabar.withValues(alpha: 0.62);
      canvas.drawPath(cache.crossLinksPath, linkPaint);
    }

    // Drag drop slot / quadrant / nest indicator
    final preview = dropPreview;
    if (preview != null && preview.indicatorRect != Rect.zero) {
      final r = preview.indicatorRect;
      final rrect = RRect.fromRectAndRadius(r, const Radius.circular(999));
      if (preview.kind == MindMapDropIntentKind.insertAtSlot) {
        canvas.drawRRect(
          rrect,
          Paint()..color = paper.jade.withValues(alpha: 0.24),
        );
        final linePaint = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4
          ..strokeCap = StrokeCap.round
          ..color = paper.jade;
        final Offset a;
        final Offset b;
        if (preview.direction.isHorizontal) {
          a = Offset(r.left + 4, r.center.dy);
          b = Offset(r.right - 4, r.center.dy);
        } else {
          a = Offset(r.center.dx, r.top + 4);
          b = Offset(r.center.dx, r.bottom - 4);
        }
        canvas.drawLine(a, b, linePaint);
        canvas.drawCircle(a, 4.0, Paint()..color = paper.jade);
        canvas.drawCircle(b, 4.0, Paint()..color = paper.jade);
      } else {
        if (preview.anchorTargetId != null) {
          final target = layout.byId[preview.anchorTargetId!];
          if (target != null) {
            canvas.drawRRect(
              RRect.fromRectAndRadius(
                target.rect.inflate(3),
                const Radius.circular(14),
              ),
              Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 2.0
                ..color = paper.jade.withValues(alpha: 0.72),
            );
          }
        }
        canvas.drawRRect(
          rrect,
          Paint()..color = paper.jade.withValues(alpha: 0.22),
        );
        canvas.drawRRect(
          rrect,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6
            ..color = paper.jade.withValues(alpha: 0.72),
        );
      }
    }

    if (worldOrigin != 0) {
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _MindMapEdgesPainter oldDelegate) =>
      !identical(oldDelegate.cache, cache) ||
      oldDelegate.dropPreview != dropPreview ||
      !identical(
        oldDelegate.animatedNodeOffsets,
        animatedNodeOffsets,
      ) ||
      oldDelegate.paper != paper;
}
