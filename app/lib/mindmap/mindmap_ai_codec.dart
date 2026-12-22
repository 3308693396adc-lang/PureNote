import 'dart:convert';
import 'dart:typed_data';

import '../docx/ooxml_codec.dart';
import '../model/document.dart';
import '../util/ids.dart';
import 'mindmap_models.dart';

class MindMapImportResult {
  const MindMapImportResult({
    required this.title,
    required this.root,
    this.layoutMode,
    this.crossLinks = const [],
    this.summaries = const [],
    required this.nodeCount,
    this.preservedAnchorCount = 0,
    this.sourceFormat = 'markdown',
  });

  final String title;
  final MindMapNode root;
  final MindMapLayoutMode? layoutMode;
  final List<MindMapCrossLink> crossLinks;
  final List<MindMapSummaryGroup> summaries;
  final int nodeCount;
  final int preservedAnchorCount;
  final String sourceFormat;
}

class AiMindMapReviewSections {
  const AiMindMapReviewSections({
    required this.critique,
    required this.mindMapMarkdown,
  });

  final String critique;
  final String mindMapMarkdown;
}

class _MutableNode {
  _MutableNode({
    required this.id,
    required this.title,
    this.tone = MindMapTone.pine,
    this.hasExplicitTone = false,
    this.direction,
    this.metaId,
  });

  String id;
  String title;
  final List<String> notes = [];
  MindMapTone tone;
  bool hasExplicitTone;
  MindMapDirection? direction;
  String? metaId;
  MindMapSourceAnchor? anchor;
  final List<_MutableNode> children = [];
}

class _PendingSummary {
  const _PendingSummary({
    required this.parent,
    required this.childTitles,
    required this.title,
    required this.note,
  });

  final _MutableNode parent;
  final List<String> childTitles;
  final String title;
  final String note;
}

class _PendingCrossLink {
  const _PendingCrossLink({
    required this.fromTitle,
    required this.toTitle,
    required this.label,
  });

  final String fromTitle;
  final String toTitle;
  final String label;
}

final _metaCommentRegex = RegExp(
  r'\s*<!--\s*mm:([^>]+?)\s*-->\s*$',
  caseSensitive: false,
);
final _toneTagRegex = RegExp(
  r'\s*\[(pine|amber|indigo|cinnabar)\]\s*$',
  caseSensitive: false,
);
final _headingRegex = RegExp(r'^(#{1,6})\s+(.+?)\s*$');
final _listRegex = RegExp(
  r'^([ \t]*)(?:[-*+•▪▸◦]|\d+[.)、])\s+(.+?)\s*$',
);
final _taskPrefixRegex = RegExp(r'^\[([ xX])\]\s+(.+)$');
final _fenceOpenRegex = RegExp(r'^(?:```|~~~)([^\s`~]*)');
final _fenceCloseRegex = RegExp(r'^(?:```|~~~)\s*$');
final _dividerRegex = RegExp(r'^\s*(?:[-*_]\s*){3,}$');
final _tableSepRegex = RegExp(
  r'^\s*(?:\|\s*:?-{1,}:?\s*(?:\|\s*:?-{1,}:?\s*)*\|?|(?:\s*:?-{1,}:?\s*\|)+\s*:?-{1,}:?\s*)\s*$',
);
final _treeBranchRegex = RegExp(
  r'^([\s│┃|]*?)(├──|├─|├—|└──|└─|└—|╰──|╰─|╭──|╭─|\|--|\|-|\+--|\+-|`--|`-)\s*(.+)$',
);
final _summaryPattern = RegExp(
  r'^(?:\*\*)?\[(?:概要总结|Summary)\s*[·:：]\s*([^\]]+)\](?:\*\*)?\s*[:：]\s*(.+)$',
  caseSensitive: false,
);
final _altSummaryPattern = RegExp(
  r'^\[(?:概要|Summary)\s*[:：]\s*([^\]]+)\]\s*(.+)$',
  caseSensitive: false,
);
final _crossSectionHeadingRegex = RegExp(
  r'^#{2,4}\s+(?:跨分支关联|Cross-Branch(?:\s+Links?)?)\s*$',
  caseSensitive: false,
);
final _crossLinkLineRegex = RegExp(
  r'^\*{0,2}(.+?)\*{0,2}\s*[—\-–]{1,2}\s*_?(.+?)_?\s*(?:→|->)\s*\*{0,2}(.+?)\*{0,2}$',
);
final _simpleArrowRegex = RegExp(
  r'^\*{0,2}(.+?)\*{0,2}\s*(?:→|->)\s*\*{0,2}(.+?)\*{0,2}$',
);

/// Exports a [MindMapDocument] to AI-readable & round-trip friendly Markdown.
String exportMindMapForAiMarkdown(
  MindMapDocument doc, {
  bool includeNodeMeta = true,
}) {
  final buf = StringBuffer();
  String metaSuffix(MindMapNode node, {int depth = -1}) {
    if (!includeNodeMeta) return '';
    final attrs = <String>['id=${node.id}', 'tone=${node.tone.name}'];
    if (depth == 0 && doc.layoutMode != MindMapLayoutMode.right) {
      attrs.add('layout=${doc.layoutMode.name}');
    }
    if (depth == 1 && node.direction != null) {
      attrs.add('dir=${node.direction!.name}');
    }
    return ' <!-- mm:${attrs.join(' ')} -->';
  }

  buf.writeln('# ${doc.title.trim()}${metaSuffix(doc.root, depth: 0)}');
  buf.writeln();

  void writeNode(MindMapNode node, int depth) {
    if (depth == 0) {
      if (node.title.trim() != doc.title.trim()) {
        buf.writeln('## ${node.title.trim()}${metaSuffix(node, depth: 0)}');
        buf.writeln();
      }
    } else if (depth == 1) {
      buf.writeln('## ${node.title.trim()}${metaSuffix(node, depth: 1)}');
    } else {
      final indent = '  ' * (depth - 2);
      buf.writeln('$indent- **${node.title.trim()}**${metaSuffix(node, depth: depth)}');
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

    for (final summary in doc.summaries.where((s) => s.parentNodeId == node.id)) {
      final childTitles = summary.childNodeIds
          .map((id) => node.children.where((c) => c.id == id).firstOrNull)
          .whereType<MindMapNode>()
          .map((c) => c.title.trim())
          .join('、');
      if (childTitles.isEmpty) continue;
      final sumPrefix = depth == 0 ? '' : '  ' * (depth - 1);
      buf.writeln(
        '$sumPrefix- **[概要总结 · $childTitles]**：${summary.title.trim()}'
        '${summary.note.trim().isNotEmpty ? ' — ${summary.note.trim()}' : ''}',
      );
    }
  }

  writeNode(doc.root, 0);

  if (doc.crossLinks.isNotEmpty) {
    buf.writeln();
    buf.writeln('---');
    buf.writeln('### 跨分支关联');
    for (final link in doc.crossLinks) {
      final from =
          doc.root.findNode(link.fromNodeId)?.title.trim() ?? link.fromNodeId;
      final to =
          doc.root.findNode(link.toNodeId)?.title.trim() ?? link.toNodeId;
      final rel = link.label.trim().isEmpty ? '关联' : link.label.trim();
      buf.writeln('- **$from** — _${rel}_ → **$to**');
    }
  }

  return '${buf.toString().trimRight()}\n';
}

/// Exports a [MindMapDocument] as a structured Word (`.docx`) binary.
Uint8List exportMindMapToDocx(MindMapDocument doc) {
  final blocks = <Block>[
    ParagraphBlock(level: 1, inlines: [TextRun(doc.title.trim())]),
  ];

  void emitNode(MindMapNode node, int depth) {
    if (depth == 0) {
      if (node.title.trim() != doc.title.trim()) {
        blocks.add(
          ParagraphBlock(level: 2, inlines: [TextRun(node.title.trim())]),
        );
      }
    } else if (depth == 1) {
      blocks.add(
        ParagraphBlock(level: 2, inlines: [TextRun(node.title.trim())]),
      );
    } else {
      final indent = (depth - 2).clamp(0, 5);
      blocks.add(
        ListItemBlock(
          kind: ListKind.bullet,
          indent: indent,
          inlines: [TextRun(node.title.trim(), marks: const {Mark.bold})],
        ),
      );
    }

    if (node.hasBacksideNote) {
      blocks.add(
        QuoteBlock(inlines: [TextRun(node.backsideNote.trim())]),
      );
    }
    final anchor = node.anchor;
    if (anchor != null && !anchor.isEmpty) {
      final citeParts = <String>[];
      if (anchor.sourceTitle.isNotEmpty) citeParts.add(anchor.sourceTitle);
      if (anchor.pageNumber != null && anchor.pageNumber! > 0) {
        citeParts.add('P.${anchor.pageNumber}');
      }
      if (citeParts.isNotEmpty) {
        blocks.add(
          QuoteBlock(
            inlines: [
              TextRun(
                '来源：${citeParts.join(' · ')}',
                marks: const {Mark.italic},
              ),
            ],
          ),
        );
      }
    }

    for (final child in node.children) {
      emitNode(child, depth + 1);
    }

    for (final summary in doc.summaries.where((s) => s.parentNodeId == node.id)) {
      final childTitles = summary.childNodeIds
          .map((id) => node.children.where((c) => c.id == id).firstOrNull)
          .whereType<MindMapNode>()
          .map((c) => c.title.trim())
          .join('、');
      if (childTitles.isEmpty) continue;
      final indent = depth == 0 ? 0 : (depth - 1).clamp(0, 5);
      blocks.add(
        ListItemBlock(
          kind: ListKind.bullet,
          indent: indent,
          inlines: [
            TextRun(
              '[概要总结 · $childTitles]：${summary.title.trim()}'
              '${summary.note.trim().isNotEmpty ? ' — ${summary.note.trim()}' : ''}',
            ),
          ],
        ),
      );
    }
  }

  emitNode(doc.root, 0);

  if (doc.crossLinks.isNotEmpty) {
    blocks.add(const DividerBlock());
    blocks.add(
      const ParagraphBlock(level: 3, inlines: [TextRun('跨分支关联')]),
    );
    for (final link in doc.crossLinks) {
      final from =
          doc.root.findNode(link.fromNodeId)?.title.trim() ?? link.fromNodeId;
      final to =
          doc.root.findNode(link.toNodeId)?.title.trim() ?? link.toNodeId;
      final rel = link.label.trim().isEmpty ? '关联' : link.label.trim();
      blocks.add(
        ListItemBlock(
          kind: ListKind.bullet,
          indent: 0,
          inlines: [TextRun('$from — $rel → $to')],
        ),
      );
    }
  }

  return writeDocx(blocks, const {});
}

String buildExternalAiReviewPrompt(
  MindMapDocument doc, {
  String customFocus = '',
  bool chinese = true,
}) {
  final outline = exportMindMapForAiMarkdown(doc, includeNodeMeta: true);
  final focus = customFocus.trim();
  if (!chinese) {
    return '''Please review and improve my MarginNote-style mind map below.

Requirements:
1. First, briefly evaluate the structure, highlight missing concepts, logical gaps, or weak hierarchies.
2. Then provide an updated, directly importable mind map inside a ```markdown code block using the exact structure below:
   - `# Title` for the central topic
   - `## Branch` for level-1 branches
   - `- **Sub-node**` (indented by 2 spaces per deeper level) for sub-nodes
   - `> Note` right below a node for backside card notes
   - Keep `<!-- mm:id=... tone=... -->` comments on untouched/edited existing nodes so source anchors stay intact
   - Optionally include `- **[Summary · Child A, Child B]**: Summary Title` and `### Cross-Branch Links` (`- **Node A** — _relation_ → **Node B**`)
${focus.isNotEmpty ? '\nSpecific focus: $focus\n' : ''}
Current Mind Map:
```markdown
$outline```''';
  }
  return '''请你作为知识结构与学习方法专家，帮我诊断并优化下面这份思维导图：

【输出要求】
1. 先用简明要点指出当前导图的优点、知识盲区、层级逻辑问题及改进建议；
2. 随后在一个独立的 ```markdown 代码块中输出完整修订后的脑图（方便我一键导回软件继续编辑），请严格遵循以下格式：
   - `# 中心主题`
   - `## 一级分支`
   - `- **二级节点**`（更深层级每次增加 2 个空格缩进，如 `  - **三级节点**`）
   - 节点卡片背面批注写在节点正下方，使用 `> 批注内容`
   - 已有节点尽量保留末尾 `<!-- mm:id=... tone=... -->` 标记，这样我的原文档/PDF 页码锚点会自动保留
   - 如需补充跨分支关联，请在末尾 `---` 下写 `### 跨分支关联`，每行 `- **节点A** — _关联说明_ → **节点B**`
   - 如需对同级子节点做概要括号总结，可写 `- **[概要总结 · 节点A、节点B]**：总结结论`
${focus.isNotEmpty ? '\n【本次重点关注】$focus\n' : ''}
【当前导图内容】
```markdown
$outline```''';
}

String buildExternalAiGeneratePrompt(
  String material, {
  String customFocus = '',
  bool chinese = true,
}) {
  final clean = material.trim();
  final focus = customFocus.trim();
  if (!chinese) {
    return '''Convert the material below into a clear, structured MarginNote-style mind map.

Output a clean ```markdown code block following this format:
- `# Central Topic`
- `## Level-1 Branch`
- `- **Level-2 Node**` (indent by 2 spaces per deeper level)
- `> Card backside note` under any node that needs explanation, formulas, or examples
- Optional `### Cross-Branch Links` at the end (`- **Node A** — _relation_ → **Node B**`)
${focus.isNotEmpty ? '\nFocus: $focus\n' : ''}
Material:
$clean''';
  }
  return '''请将下面这段学习材料整理为结构清晰、可直接导入思维导图软件的树状大纲。

请在一个 ```markdown 代码块中输出，格式要求：
- `# 中心主题`
- `## 一级核心分支`
- `- **二级分支**`（更深层级每次增加 2 个空格缩进，如 `  - **三级细节**`）
- 需要重点解释、例子或记忆口诀的节点，在节点下方用 `> 批注内容` 写入卡片背面笔记
- 如果存在强关联的跨分支概念，可在末尾用 `### 跨分支关联` 列出 `- **概念A** — _关系_ → **概念B**`
${focus.isNotEmpty ? '\n【整理偏好】$focus\n' : ''}
【待整理材料】
$clean''';
}

({String body, String? frontmatterTitle}) _stripFrontmatter(String rawText) {
  final normalized = rawText.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final text = normalized.startsWith('\uFEFF')
      ? normalized.substring(1)
      : normalized;
  if (!text.startsWith('---\n')) {
    return (body: text, frontmatterTitle: null);
  }
  final end = text.indexOf('\n---\n', 4);
  if (end < 0) return (body: text, frontmatterTitle: null);
  final header = text.substring(4, end);
  String? fmTitle;
  for (final line in header.split('\n')) {
    final m = RegExp(r'^title\s*:\s*(.+)$', caseSensitive: false)
        .firstMatch(line.trim());
    if (m != null) {
      var val = m.group(1)!.trim();
      if ((val.startsWith('"') && val.endsWith('"')) ||
          (val.startsWith("'") && val.endsWith("'"))) {
        if (val.length >= 2) val = val.substring(1, val.length - 1);
      }
      if (val.isNotEmpty) fmTitle = val;
    }
  }
  return (body: text.substring(end + 5), frontmatterTitle: fmTitle);
}

AiMindMapReviewSections extractAiReviewSections(String response) {
  final clean = _stripFrontmatter(response).body;
  final lines = clean.split('\n');
  final blocks = <({int start, int end, String body, String lang, int score})>[];
  var inFence = false;
  var fenceLang = '';
  var startLine = -1;
  final current = <String>[];
  var outsideScore = 0;
  var outsideHeadings = 0;

  for (var i = 0; i < lines.length; i++) {
    final trimmed = lines[i].trim();
    if (!inFence) {
      final m = _fenceOpenRegex.firstMatch(trimmed);
      if (m != null) {
        inFence = true;
        fenceLang = (m.group(1) ?? '').toLowerCase();
        startLine = i;
        current.clear();
      } else {
        if (_headingRegex.hasMatch(trimmed)) {
          outsideHeadings++;
          outsideScore += 3;
        }
        if (_listRegex.hasMatch(lines[i])) outsideScore += 2;
        if (_tableSepRegex.hasMatch(trimmed)) outsideScore += 3;
        if (_treeBranchRegex.hasMatch(lines[i])) outsideScore += 2;
      }
    } else if (_fenceCloseRegex.hasMatch(trimmed)) {
      final body = current.join('\n').trim();
      final score = _structureScore(body, lang: fenceLang);
      blocks.add((
        start: startLine,
        end: i,
        body: body,
        lang: fenceLang,
        score: score,
      ));
      inFence = false;
    } else {
      current.add(lines[i]);
    }
  }
  if (inFence && current.isNotEmpty) {
    final body = current.join('\n').trim();
    blocks.add((
      start: startLine,
      end: lines.length - 1,
      body: body,
      lang: fenceLang,
      score: _structureScore(body, lang: fenceLang),
    ));
  }

  final structuredBlocks = blocks.where((b) => b.score > 0).toList();
  if (structuredBlocks.isNotEmpty) {
    structuredBlocks.sort((a, b) => b.score.compareTo(a.score));
    final best = structuredBlocks.first;
    final isWrappedAiReply =
        outsideHeadings == 0 && outsideScore < 6 ||
        ((best.lang == 'markdown' || best.lang == 'md') &&
            best.score > outsideScore * 2 &&
            outsideHeadings <= 1);
    if (isWrappedAiReply) {
      final critiqueLines = <String>[];
      for (var i = 0; i < lines.length; i++) {
        if (i < best.start || i > best.end) {
          critiqueLines.add(lines[i]);
        }
      }
      return AiMindMapReviewSections(
        critique: critiqueLines.join('\n').trim(),
        mindMapMarkdown: best.body,
      );
    }
  }

  // Fallback: detect where structured outline begins without fences.
  final firstOutlineIdx = lines.indexWhere(
    (l) =>
        _headingRegex.hasMatch(l.trim()) ||
        _listRegex.hasMatch(l) ||
        _treeBranchRegex.hasMatch(l),
  );
  if (firstOutlineIdx > 0 && outsideHeadings == 0) {
    final isBareTreeWithRoot =
        _treeBranchRegex.hasMatch(lines[firstOutlineIdx]) &&
        lines[firstOutlineIdx - 1].trim().isNotEmpty;
    final sliceStart =
        isBareTreeWithRoot ? firstOutlineIdx - 1 : firstOutlineIdx;
    if (sliceStart > 0) {
      return AiMindMapReviewSections(
        critique: lines.take(sliceStart).join('\n').trim(),
        mindMapMarkdown: lines.skip(sliceStart).join('\n').trim(),
      );
    }
  }

  return AiMindMapReviewSections(
    critique: '',
    mindMapMarkdown: clean.trim(),
  );
}

int _structureScore(String text, {String lang = ''}) {
  if (text.isEmpty) return 0;
  var score = 0;
  if (lang == 'markdown' || lang == 'md') score += 4;
  for (final line in text.split('\n')) {
    final t = line.trim();
    if (_headingRegex.hasMatch(t)) score += 3;
    if (_listRegex.hasMatch(line)) score += 2;
    if (_tableSepRegex.hasMatch(t)) score += 3;
    if (_treeBranchRegex.hasMatch(line)) score += 2;
    if (t.startsWith('>')) score += 1;
  }
  return score;
}

MindMapImportResult parseMarkdownToMindMap(
  String rawText, {
  String? fallbackTitle,
  MindMapDocument? baseDocument,
}) {
  final fm = _stripFrontmatter(rawText);
  final sections = extractAiReviewSections(fm.body);
  final source = sections.mindMapMarkdown.isNotEmpty
      ? sections.mindMapMarkdown
      : fm.body.trim();
  final lines = source.replaceAll('\r\n', '\n').split('\n');

  final usedIds = <String>{};
  String claimId([String? preferred]) {
    if (preferred != null &&
        MindMapDocument.idPattern.hasMatch(preferred) &&
        !usedIds.contains(preferred)) {
      usedIds.add(preferred);
      return preferred;
    }
    var generated = newId();
    while (usedIds.contains(generated)) {
      generated = newId();
    }
    usedIds.add(generated);
    return generated;
  }

  var inFencePre = false;
  var hasOutsideStructure = false;
  for (final line in lines) {
    final t = line.trim();
    if (!inFencePre) {
      if (_fenceOpenRegex.hasMatch(t)) {
        inFencePre = true;
        continue;
      }
      if (_headingRegex.hasMatch(t) ||
          _listRegex.hasMatch(line) ||
          _tableSepRegex.hasMatch(t) ||
          _treeBranchRegex.hasMatch(line)) {
        hasOutsideStructure = true;
      }
    } else if (_fenceCloseRegex.hasMatch(t)) {
      inFencePre = false;
    }
  }

  final hasStructure = lines.any((l) {
    final t = l.trim();
    return _headingRegex.hasMatch(t) ||
        _listRegex.hasMatch(l) ||
        _tableSepRegex.hasMatch(t) ||
        _treeBranchRegex.hasMatch(l);
  });

  if (!hasStructure) {
    return _parsePlainLinesFallback(
      lines,
      fallbackTitle: fallbackTitle ?? fm.frontmatterTitle,
      baseDocument: baseDocument,
      claimId: claimId,
    );
  }

  final rootTitleCandidate = (fallbackTitle?.trim().isNotEmpty == true)
      ? fallbackTitle!.trim()
      : (fm.frontmatterTitle?.trim().isNotEmpty == true
            ? fm.frontmatterTitle!.trim()
            : (baseDocument?.title.trim().isNotEmpty == true
                  ? baseDocument!.title.trim()
                  : '思维导图'));

  _MutableNode? explicitRoot;
  var maxHeadingDepth = 0;
  final stack = <({int level, _MutableNode node})>[];
  _MutableNode? lastNode;
  var inCrossLinkSection = false;
  MindMapLayoutMode? parsedLayoutMode;
  int? activeBacksideLevel;
  _MutableNode? activeBacksideTarget;
  final pendingSummaries = <_PendingSummary>[];
  final pendingLinks = <_PendingCrossLink>[];
  final topLevelHeadingRoots = <_MutableNode>[];

  void ensureVirtualRoot() {
    if (explicitRoot != null) return;
    explicitRoot = _MutableNode(
      id: claimId(baseDocument?.root.id),
      title: rootTitleCandidate,
      tone: baseDocument?.root.tone ?? MindMapTone.pine,
    );
    stack.add((level: 0, node: explicitRoot!));
  }

  int? listIndentUnit;

  bool isTableStartAt(int index) {
    if (index + 1 >= lines.length) return false;
    if (!lines[index].contains('|')) return false;
    return _tableSepRegex.hasMatch(lines[index + 1]);
  }

  for (var idx = 0; idx < lines.length; idx++) {
    final rawLine = lines[idx];
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty) continue;

    if (_dividerRegex.hasMatch(trimmed) || _tableSepRegex.hasMatch(trimmed)) {
      continue;
    }

    // Fenced blocks: skip top-level ASCII/character diagrams;
    // keep code blocks under a specific feature node verbatim in backsideNote.
    final fenceMatch = _fenceOpenRegex.firstMatch(trimmed);
    if (fenceMatch != null) {
      final fenceLang = (fenceMatch.group(1) ?? '').trim();
      final blockLines = <String>[];
      idx++;
      while (idx < lines.length && !_fenceCloseRegex.hasMatch(lines[idx].trim())) {
        blockLines.add(lines[idx]);
        idx++;
      }
      final atTopLevel = lastNode == null || identical(lastNode, explicitRoot);
      if (atTopLevel) {
        if (!hasOutsideStructure && blockLines.any(_treeBranchRegex.hasMatch)) {
          ensureVirtualRoot();
          _parseAsciiTreeIntoParent(blockLines, explicitRoot!, claimId);
        }
        continue;
      }
      final isPlainTextFence =
          fenceLang.isEmpty ||
          const {'text', 'txt', 'tree', 'plaintext'}
              .contains(fenceLang.toLowerCase());
      final nonEmptyBlockLines = [
        for (final l in blockLines)
          if (l.trim().isNotEmpty) l,
      ];
      final treeLineCount =
          nonEmptyBlockLines.where(_treeBranchRegex.hasMatch).length;
      if (isPlainTextFence &&
          treeLineCount >= 2 &&
          treeLineCount * 10 >= (nonEmptyBlockLines.length - 1) * 7) {
        _parseAsciiTreeIntoParent(blockLines, lastNode, claimId);
        continue;
      }
      final codeContent = blockLines.join('\n').trimRight();
      if (codeContent.isNotEmpty) {
        final target = activeBacksideTarget ?? lastNode;
        target.notes.add(
          fenceLang.isEmpty
              ? '```\n$codeContent\n```'
              : '```$fenceLang\n$codeContent\n```',
        );
      }
      continue;
    }

    if (_crossSectionHeadingRegex.hasMatch(trimmed)) {
      inCrossLinkSection = true;
      activeBacksideLevel = null;
      activeBacksideTarget = null;
      continue;
    }

    final headingMatch = _headingRegex.firstMatch(trimmed);
    if (headingMatch != null) {
      inCrossLinkSection = false;
      activeBacksideLevel = null;
      activeBacksideTarget = null;
      final level = headingMatch.group(1)!.length;
      final parsed = _parseNodeLabel(headingMatch.group(2)!);
      if (parsed.title.isEmpty) continue;

      if (level == 1 && explicitRoot == null && topLevelHeadingRoots.isEmpty) {
        parsedLayoutMode ??= parsed.layoutMode;
        final node = _MutableNode(
          id: claimId(parsed.metaId ?? baseDocument?.root.id),
          title: parsed.title,
          tone: parsed.tone ?? baseDocument?.root.tone ?? MindMapTone.pine,
          hasExplicitTone: parsed.tone != null,
          metaId: parsed.metaId,
        );
        explicitRoot = node;
        topLevelHeadingRoots.add(node);
        stack
          ..clear()
          ..add((level: 1, node: node));
        maxHeadingDepth = 1;
        lastNode = node;
        continue;
      }

      if (level == 1 && explicitRoot != null) {
        // Multiple `#` headings: demote first `#` under a synthetic root if needed.
        if (topLevelHeadingRoots.length == 1 &&
            topLevelHeadingRoots.first == explicitRoot) {
          final synthetic = _MutableNode(
            id: claimId(baseDocument?.root.id),
            title: rootTitleCandidate,
            tone: baseDocument?.root.tone ?? MindMapTone.pine,
          );
          synthetic.children.add(explicitRoot!);
          explicitRoot = synthetic;
        }
        final node = _MutableNode(
          id: claimId(parsed.metaId),
          title: parsed.title,
          tone: parsed.tone ?? MindMapTone.pine,
          hasExplicitTone: parsed.tone != null,
          direction: parsed.direction,
          metaId: parsed.metaId,
        );
        explicitRoot!.children.add(node);
        topLevelHeadingRoots.add(node);
        stack
          ..clear()
          ..add((level: 0, node: explicitRoot!))
          ..add((level: 1, node: node));
        maxHeadingDepth = 1;
        lastNode = node;
        continue;
      }

      ensureVirtualRoot();
      while (stack.isNotEmpty && stack.last.level >= level) {
        stack.removeLast();
      }
      final parent = stack.isEmpty ? explicitRoot! : stack.last.node;
      final node = _MutableNode(
        id: claimId(parsed.metaId),
        title: parsed.title,
        tone: parsed.tone ??
            (parent == explicitRoot ? MindMapTone.pine : parent.tone),
        hasExplicitTone: parsed.tone != null,
        direction: parent == explicitRoot ? parsed.direction : null,
        metaId: parsed.metaId,
      );
      parent.children.add(node);
      stack.add((level: level, node: node));
      maxHeadingDepth = level;
      lastNode = node;
      continue;
    }

    // Markdown table: either cross-link relation table -> real cross-links,
    // or regular comparison table -> row node + formatted backside columns.
    if (isTableStartAt(idx)) {
      activeBacksideLevel = null;
      activeBacksideTarget = null;
      final headers = _splitMarkdownTableRow(lines[idx])
          .map((h) => _parseNodeLabel(h).title)
          .toList();
      final linkCols = _detectCrossLinkTableColumns(
        headers,
        inCrossLinkSection: inCrossLinkSection,
      );
      final tableParent = linkCols == null
          ? () {
              ensureVirtualRoot();
              return lastNode ?? explicitRoot!;
            }()
          : null;
      idx += 2;
      while (idx < lines.length) {
        final rowLine = lines[idx];
        final rowTrim = rowLine.trim();
        if (rowTrim.isEmpty ||
            !rowLine.contains('|') ||
            _dividerRegex.hasMatch(rowTrim) ||
            _headingRegex.hasMatch(rowTrim) ||
            _listRegex.hasMatch(rowLine) ||
            _fenceOpenRegex.hasMatch(rowTrim) ||
            _treeBranchRegex.hasMatch(rowLine)) {
          idx--;
          break;
        }
        if (_tableSepRegex.hasMatch(rowTrim)) {
          idx++;
          continue;
        }
        final rawCells = _splitMarkdownTableRow(rowLine);
        final cleanCells = [
          for (final c in rawCells) _parseNodeLabel(c).title,
        ];
        if (linkCols != null) {
          final fromVal = linkCols.fromCol < cleanCells.length
              ? cleanCells[linkCols.fromCol].trim()
              : '';
          final toVal = linkCols.toCol < cleanCells.length
              ? cleanCells[linkCols.toCol].trim()
              : '';
          final labelVal = linkCols.labelCol != null &&
                  linkCols.labelCol! < cleanCells.length
              ? cleanCells[linkCols.labelCol!].trim()
              : '';
          if (fromVal.isNotEmpty && toVal.isNotEmpty) {
            pendingLinks.add(
              _PendingCrossLink(
                fromTitle: fromVal,
                toTitle: toVal,
                label: labelVal.isEmpty ? '关联' : labelVal,
              ),
            );
          }
          idx++;
          continue;
        }

        final firstNonEmptyIdx = cleanCells.indexWhere((c) => c.isNotEmpty);
        if (firstNonEmptyIdx >= 0 && tableParent != null) {
          final rowTitle = cleanCells[firstNonEmptyIdx];
          final rowNode = _MutableNode(
            id: claimId(),
            title: rowTitle,
            tone: tableParent == explicitRoot
                ? MindMapTone.pine
                : tableParent.tone,
          );
          tableParent.children.add(rowNode);
          for (var c = 0; c < cleanCells.length; c++) {
            if (c == firstNonEmptyIdx) continue;
            final val = cleanCells[c];
            if (val.isEmpty) continue;
            final colHeader = c < headers.length ? headers[c].trim() : '';
            rowNode.notes.add(
              colHeader.isNotEmpty ? '【$colHeader】：$val' : val,
            );
          }
        }
        idx++;
      }
      if (tableParent != null) {
        lastNode = tableParent;
      }
      continue;
    }

    // Bare (unfenced) ASCII/Unicode tree diagram.
    if (!inCrossLinkSection &&
        (_treeBranchRegex.hasMatch(rawLine) ||
            (idx + 1 < lines.length &&
                _treeBranchRegex.hasMatch(lines[idx + 1])))) {
      activeBacksideLevel = null;
      activeBacksideTarget = null;
      final treeLines = <String>[rawLine];
      idx++;
      while (idx < lines.length) {
        final next = lines[idx];
        final nextTrim = next.trim();
        if (nextTrim.isEmpty ||
            _headingRegex.hasMatch(nextTrim) ||
            _fenceOpenRegex.hasMatch(nextTrim) ||
            isTableStartAt(idx) ||
            !_treeBranchRegex.hasMatch(next)) {
          idx--;
          break;
        }
        treeLines.add(next);
        idx++;
      }
      ensureVirtualRoot();
      final targetParent = lastNode ?? explicitRoot!;
      _parseAsciiTreeIntoParent(treeLines, targetParent, claimId);
      continue;
    }

    final listMatch = _listRegex.firstMatch(rawLine);
    if (listMatch != null) {
      final rawIndent = listMatch.group(1)!;
      final spaces = rawIndent.replaceAll('\t', '  ').length;
      final rawText = listMatch.group(2)!.trim();

      if (inCrossLinkSection) {
        final link = _parseCrossLinkLine(rawText);
        if (link != null) pendingLinks.add(link);
        continue;
      }

      if (spaces > 0 && (listIndentUnit == null || spaces < listIndentUnit)) {
        listIndentUnit = spaces;
      }
      final unit = listIndentUnit ?? 2;
      final listDepth = spaces == 0 ? 0 : ((spaces + unit - 1) ~/ unit);
      final baseHeading = maxHeadingDepth > 0 ? maxHeadingDepth : 0;
      final effectiveLevel = baseHeading + 10 + listDepth;

      // Nested bullets inside a backside directive block belong to that card's backside.
      if (activeBacksideLevel != null &&
          activeBacksideTarget != null &&
          effectiveLevel > activeBacksideLevel) {
        final subText = _parseNodeLabel(rawText).title;
        if (subText.isNotEmpty) {
          activeBacksideTarget.notes.add('· $subText');
        }
        continue;
      }
      activeBacksideLevel = null;
      activeBacksideTarget = null;

      // Explicit backside directives inside bullets merge into parent's backsideNote.
      final backside = _extractBacksideDirective(rawText);
      if (backside.isBackside) {
        ensureVirtualRoot();
        _MutableNode target = lastNode ?? explicitRoot!;
        for (var i = stack.length - 1; i >= 0; i--) {
          if (stack[i].level < effectiveLevel) {
            target = stack[i].node;
            break;
          }
        }
        if (backside.cleanedText.isNotEmpty) {
          target.notes.add(backside.cleanedText);
        }
        activeBacksideLevel = effectiveLevel;
        activeBacksideTarget = target;
        continue;
      }

      // Check for summary group bullet.
      final summaryParsed = _parseSummaryBullet(rawText);
      if (summaryParsed != null) {
        ensureVirtualRoot();
        while (stack.isNotEmpty && stack.last.level >= effectiveLevel) {
          stack.removeLast();
        }
        final parent = stack.isEmpty ? explicitRoot! : stack.last.node;
        pendingSummaries.add(
          _PendingSummary(
            parent: parent,
            childTitles: summaryParsed.childTitles,
            title: summaryParsed.title,
            note: summaryParsed.note,
          ),
        );
        continue;
      }

      ensureVirtualRoot();
      while (stack.isNotEmpty && stack.last.level >= effectiveLevel) {
        stack.removeLast();
      }
      final parent = stack.isEmpty ? explicitRoot! : stack.last.node;
      final parsed = _parseNodeLabel(rawText);
      if (parsed.title.isEmpty) continue;

      final node = _MutableNode(
        id: claimId(parsed.metaId),
        title: parsed.title,
        tone: parsed.tone ??
            (parent == explicitRoot ? MindMapTone.pine : parent.tone),
        hasExplicitTone: parsed.tone != null,
        direction: parent == explicitRoot ? parsed.direction : null,
        metaId: parsed.metaId,
      );
      parent.children.add(node);
      stack.add((level: effectiveLevel, node: node));
      lastNode = node;
      continue;
    }

    if (trimmed.startsWith('>')) {
      final noteLine = trimmed.replaceFirst(RegExp(r'^>+\s*'), '').trim();
      if (noteLine.isEmpty) continue;
      if (_isExportedSourceLine(noteLine)) {
        // Ignore decorative source citation lines produced on export;
        // actual MindMapSourceAnchor objects are preserved from baseDocument.
        continue;
      }
      final quoteSummary = _parseQuoteSummary(noteLine);
      if (quoteSummary != null && lastNode != null) {
        final parent = _findParentOf(explicitRoot, lastNode) ?? explicitRoot!;
        pendingSummaries.add(
          _PendingSummary(
            parent: parent,
            childTitles: quoteSummary.childTitles,
            title: quoteSummary.title,
            note: quoteSummary.note,
          ),
        );
        continue;
      }
      ensureVirtualRoot();
      final target = activeBacksideTarget ?? lastNode ?? explicitRoot!;
      final stripped = _stripOuterQuotes(noteLine);
      final directive = _extractBacksideDirective(stripped);
      final cleanNote = directive.isBackside
          ? directive.cleanedText
          : cleanMindMapLatexInline(_stripInlineMarkdownKeepReadable(stripped));
      if (cleanNote.isNotEmpty) {
        target.notes.add(cleanNote);
      }
      continue;
    }

    if (inCrossLinkSection) {
      final link = _parseCrossLinkLine(trimmed);
      if (link != null) pendingLinks.add(link);
      continue;
    }

    // Plain prose / indented explanation paragraph under an existing node becomes backside note.
    if (lastNode != null) {
      final target = activeBacksideTarget ?? lastNode;
      final directive = _extractBacksideDirective(trimmed);
      final cleanLine = directive.isBackside
          ? directive.cleanedText
          : cleanMindMapLatexInline(_stripInlineMarkdownKeepReadable(trimmed));
      if (cleanLine.isNotEmpty) {
        target.notes.add(cleanLine);
      }
    }
  }

  ensureVirtualRoot();
  final rootMut = explicitRoot!;

  var preservedAnchors = 0;
  if (baseDocument != null) {
    preservedAnchors = _mergeAnchorsFromBase(
      rootMut,
      baseDocument.root,
      usedIds: usedIds,
    );
  }

  MindMapNode freeze(_MutableNode mut) {
    return MindMapNode(
      id: mut.id,
      title: mut.title,
      backsideNote: mut.notes.join('\n').trim(),
      tone: mut.tone,
      direction: mut.direction,
      anchor: mut.anchor,
      children: List.unmodifiable([for (final c in mut.children) freeze(c)]),
    );
  }

  final frozenRoot = freeze(rootMut);

  // Build lookup tables for cross-links & summaries.
  final exactTitleToId = <String, String>{};
  final normTitleToId = <String, String>{};
  final allEntries = frozenRoot.flattenOutline();
  for (final entry in allEntries) {
    final t = entry.node.title.trim();
    exactTitleToId.putIfAbsent(t, () => entry.node.id);
    normTitleToId.putIfAbsent(_normalizeTitleKey(t), () => entry.node.id);
  }

  String? resolveTitleId(String rawTitle) {
    final clean = cleanMindMapLatexInline(rawTitle.trim());
    if (clean.isEmpty) return null;
    final exact = exactTitleToId[clean];
    if (exact != null) return exact;
    final norm = _normalizeTitleKey(clean);
    final byNorm = normTitleToId[norm];
    if (byNorm != null) return byNorm;
    if (norm.length >= 2) {
      final matches = <String>{};
      for (final entry in allEntries) {
        final key = _normalizeTitleKey(entry.node.title);
        if (key.isEmpty) continue;
        if (key.contains(norm) || norm.contains(key)) {
          matches.add(entry.node.id);
          if (matches.length > 1) break;
        }
      }
      if (matches.length == 1) return matches.first;
    }
    return null;
  }

  final links = <MindMapCrossLink>[];
  for (final p in pendingLinks) {
    final fromId = resolveTitleId(p.fromTitle);
    final toId = resolveTitleId(p.toTitle);
    if (fromId != null && toId != null && fromId != toId) {
      links.add(
        MindMapCrossLink(
          id: newId(),
          fromNodeId: fromId,
          toNodeId: toId,
          label: p.label,
        ),
      );
    }
  }

  final summaries = <MindMapSummaryGroup>[];
  for (final ps in pendingSummaries) {
    final parentFrozen = frozenRoot.findNode(ps.parent.id);
    if (parentFrozen == null || parentFrozen.children.isEmpty) continue;
    final childIds = <String>[];
    for (final childTitle in ps.childTitles) {
      final norm = _normalizeTitleKey(childTitle);
      final match = parentFrozen.children
          .where((c) => _normalizeTitleKey(c.title) == norm)
          .firstOrNull;
      if (match != null && !childIds.contains(match.id)) {
        childIds.add(match.id);
      }
    }
    if (childIds.isNotEmpty) {
      summaries.add(
        MindMapSummaryGroup(
          id: newId(),
          parentNodeId: parentFrozen.id,
          childNodeIds: childIds,
          title: ps.title,
          note: ps.note,
        ),
      );
    }
  }

  final docTitle = (fallbackTitle?.trim().isNotEmpty == true)
      ? fallbackTitle!.trim()
      : frozenRoot.title;

  return MindMapImportResult(
    title: docTitle,
    root: frozenRoot,
    layoutMode: parsedLayoutMode,
    crossLinks: List.unmodifiable(links),
    summaries: List.unmodifiable(summaries),
    nodeCount: frozenRoot.totalNodeCount,
    preservedAnchorCount: preservedAnchors,
    sourceFormat: 'markdown',
  );
}

MindMapImportResult parseDocxToMindMap(
  Uint8List bytes, {
  String? fallbackTitle,
  MindMapDocument? baseDocument,
}) {
  final docx = readDocx(bytes);
  final buf = StringBuffer();
  var inCrossSection = false;
  var sawStructure = false;

  for (final block in docx.blocks) {
    if (block is DividerBlock) {
      buf.writeln('---');
      continue;
    }
    if (block is ParagraphBlock) {
      final text = plainInlines(block.inlines).trim();
      if (text.isEmpty) continue;
      if (block.level >= 1 && block.level <= 3) {
        sawStructure = true;
        inCrossSection = _crossSectionHeadingRegex.hasMatch(
          '${'#' * block.level} $text',
        );
        buf.writeln('${'#' * block.level} $text');
        buf.writeln();
      } else {
        if (inCrossSection &&
            (_crossLinkLineRegex.hasMatch(text) ||
                _simpleArrowRegex.hasMatch(text))) {
          buf.writeln('- $text');
        } else if (sawStructure) {
          if (_summaryPattern.hasMatch(text) || _altSummaryPattern.hasMatch(text)) {
            buf.writeln('- $text');
          } else {
            buf.writeln('> $text');
          }
        } else {
          buf.writeln(text);
        }
      }
      continue;
    }
    if (block is ListItemBlock) {
      sawStructure = true;
      final text = plainInlines(block.inlines).trim();
      if (text.isEmpty) continue;
      final indent = '  ' * block.indent.clamp(0, 6);
      buf.writeln('$indent- $text');
      continue;
    }
    if (block is QuoteBlock) {
      final text = plainInlines(block.inlines).trim();
      if (text.isEmpty) continue;
      for (final line in text.split('\n')) {
        if (line.trim().isNotEmpty) buf.writeln('> ${line.trim()}');
      }
      continue;
    }
    if (block is TableBlock && block.rows.isNotEmpty) {
      if (block.rows.length >= 2) {
        String cellText(TableCell c) => plainInlines(c.inlines)
            .replaceAll('\n', '<br>')
            .replaceAll('|', r'\|')
            .trim();
        final cols = block.rows.first.length;
        buf.writeln('| ${block.rows.first.map(cellText).join(' | ')} |');
        buf.writeln('| ${List.filled(cols, '---').join(' | ')} |');
        for (final row in block.rows.skip(1)) {
          buf.writeln('| ${row.map(cellText).join(' | ')} |');
        }
        buf.writeln();
      } else {
        for (final row in block.rows) {
          final cells = row
              .map((c) => plainInlines(c.inlines).trim())
              .where((t) => t.isNotEmpty)
              .toList();
          if (cells.isNotEmpty) {
            buf.writeln(sawStructure ? '- ${cells.join(' · ')}' : cells.join(' · '));
          }
        }
      }
    }
  }

  final rawMd = buf.toString().trim().isEmpty ? docx.preview : buf.toString();
  final parsed = parseMarkdownToMindMap(
    rawMd,
    fallbackTitle: fallbackTitle,
    baseDocument: baseDocument,
  );
  return MindMapImportResult(
    title: parsed.title,
    root: parsed.root,
    layoutMode: parsed.layoutMode,
    crossLinks: parsed.crossLinks,
    summaries: parsed.summaries,
    nodeCount: parsed.nodeCount,
    preservedAnchorCount: parsed.preservedAnchorCount,
    sourceFormat: 'docx',
  );
}

MindMapImportResult parseFileToMindMap({
  required String fileName,
  required Uint8List bytes,
  String? fallbackTitle,
  MindMapDocument? baseDocument,
}) {
  final lower = fileName.toLowerCase();
  final stem = fileName.replaceFirst(RegExp(r'\.[^.]+$'), '').trim();
  final effectiveFallback =
      (fallbackTitle?.trim().isNotEmpty == true) ? fallbackTitle : stem;

  if (lower.endsWith('.docx')) {
    return parseDocxToMindMap(
      bytes,
      fallbackTitle: effectiveFallback,
      baseDocument: baseDocument,
    );
  }
  final text = utf8.decode(bytes, allowMalformed: true);
  if (lower.endsWith('.json')) {
    final doc = MindMapDocument.decode(text);
    return MindMapImportResult(
      title: fallbackTitle?.trim().isNotEmpty == true
          ? fallbackTitle!.trim()
          : doc.title,
      root: doc.root,
      layoutMode: doc.layoutMode,
      crossLinks: doc.crossLinks,
      summaries: doc.summaries,
      nodeCount: doc.nodeCount,
      preservedAnchorCount: 0,
      sourceFormat: 'json',
    );
  }
  return parseMarkdownToMindMap(
    text,
    fallbackTitle: effectiveFallback,
    baseDocument: baseDocument,
  );
}

MindMapImportResult _parsePlainLinesFallback(
  List<String> rawLines, {
  required String? fallbackTitle,
  required MindMapDocument? baseDocument,
  required String Function([String? preferred]) claimId,
}) {
  final nonEmpty = [
    for (final line in rawLines)
      if (line.trim().isNotEmpty && !_dividerRegex.hasMatch(line.trim()))
        cleanMindMapLatexInline(line.trim()),
  ];
  final cleanTitle = (fallbackTitle?.trim().isNotEmpty == true)
      ? cleanMindMapLatexInline(fallbackTitle!.trim())
      : (nonEmpty.isNotEmpty
            ? _truncateTitle(nonEmpty.first)
            : (baseDocument?.title ?? '思维导图'));

  final root = _MutableNode(
    id: claimId(baseDocument?.root.id),
    title: cleanTitle,
    tone: baseDocument?.root.tone ?? MindMapTone.pine,
  );

  final startIdx = (fallbackTitle?.trim().isEmpty ?? true) && nonEmpty.length > 1
      ? 1
      : 0;
  for (var i = startIdx; i < nonEmpty.length; i++) {
    final item = nonEmpty[i]
        .replaceFirst(RegExp(r'^[(（]?\d+[)）.、]\s*'), '')
        .trim();
    if (item.isEmpty) continue;
    final directive = _extractBacksideDirective(item);
    if (directive.isBackside) {
      final target = root.children.isNotEmpty ? root.children.last : root;
      if (directive.cleanedText.isNotEmpty) {
        target.notes.add(directive.cleanedText);
      }
      continue;
    }
    root.children.add(_MutableNode(id: claimId(), title: item));
  }

  var preserved = 0;
  if (baseDocument != null) {
    preserved = _mergeAnchorsFromBase(
      root,
      baseDocument.root,
      usedIds: {root.id, for (final c in root.children) c.id},
    );
  }

  MindMapNode freeze(_MutableNode m) => MindMapNode(
    id: m.id,
    title: m.title,
    backsideNote: m.notes.join('\n').trim(),
    tone: m.tone,
    anchor: m.anchor,
    children: List.unmodifiable([for (final c in m.children) freeze(c)]),
  );
  final frozen = freeze(root);
  return MindMapImportResult(
    title: cleanTitle,
    root: frozen,
    nodeCount: frozen.totalNodeCount,
    preservedAnchorCount: preserved,
    sourceFormat: 'text',
  );
}

String _truncateTitle(String raw) {
  final clean = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (clean.length <= 28) return clean;
  return '${clean.substring(0, 28).trimRight()}…';
}

List<String> _splitMarkdownTableRow(String line) {
  var row = line.trim();
  if (row.startsWith('|')) row = row.substring(1);
  if (row.endsWith('|')) {
    var backslashes = 0;
    for (var i = row.length - 2; i >= 0 && row[i] == r'\'; i--) {
      backslashes++;
    }
    if (backslashes.isEven) row = row.substring(0, row.length - 1);
  }
  final cells = <String>[];
  final out = StringBuffer();
  var codeTicks = 0;
  for (var i = 0; i < row.length; i++) {
    final c = row[i];
    if (c == r'\' &&
        i + 1 < row.length &&
        (row[i + 1] == '|' || row[i + 1] == r'\')) {
      out.write(row[++i]);
    } else if (c == '`') {
      var count = 1;
      while (i + 1 < row.length && row[i + 1] == '`') {
        count++;
        i++;
      }
      if (codeTicks == 0) {
        codeTicks = count;
      } else if (codeTicks == count) {
        codeTicks = 0;
      }
      out.write('`' * count);
    } else if (c == '|' && codeTicks == 0) {
      cells.add(
        out.toString().trim().replaceAll(
          RegExp(r'<br\s*/?>', caseSensitive: false),
          ' ',
        ),
      );
      out.clear();
    } else {
      out.write(c);
    }
  }
  cells.add(
    out.toString().trim().replaceAll(
      RegExp(r'<br\s*/?>', caseSensitive: false),
      ' ',
    ),
  );
  return cells;
}

void _parseAsciiTreeIntoParent(
  List<String> rawLines,
  _MutableNode contextParent,
  String Function([String? preferred]) claimId,
) {
  final nonEmpty = [
    for (final l in rawLines)
      if (l.trim().isNotEmpty) l.replaceAll('\t', '  '),
  ];
  if (nonEmpty.isEmpty) return;

  final stack = <({int col, _MutableNode node})>[];
  var startIdx = 0;

  if (!_treeBranchRegex.hasMatch(nonEmpty.first) &&
      nonEmpty.skip(1).any(_treeBranchRegex.hasMatch)) {
    final rootTitle = _parseNodeLabel(nonEmpty.first.trim()).title;
    if (rootTitle.isNotEmpty) {
      final localRoot = _MutableNode(
        id: claimId(),
        title: rootTitle,
        tone: contextParent.tone,
      );
      contextParent.children.add(localRoot);
      stack.add((col: -1, node: localRoot));
      startIdx = 1;
    }
  }
  if (stack.isEmpty) {
    stack.add((col: -1, node: contextParent));
  }

  for (var i = startIdx; i < nonEmpty.length; i++) {
    final line = nonEmpty[i];
    final m = _treeBranchRegex.firstMatch(line);
    if (m == null) continue;
    final branchCol = m.group(1)!.length;
    final cleanTitle = _parseNodeLabel(m.group(3)!.trim()).title;
    if (cleanTitle.isEmpty) continue;

    while (stack.length > 1 && stack.last.col >= branchCol) {
      stack.removeLast();
    }
    final parent = stack.last.node;
    final node = _MutableNode(
      id: claimId(),
      title: cleanTitle,
      tone: parent.tone,
    );
    parent.children.add(node);
    stack.add((col: branchCol, node: node));
  }
}

({
  String title,
  String? metaId,
  MindMapTone? tone,
  MindMapLayoutMode? layoutMode,
  MindMapDirection? direction,
}) _parseNodeLabel(String raw) {
  var text = raw.trim();
  String? metaId;
  MindMapTone? tone;
  MindMapLayoutMode? layoutMode;
  MindMapDirection? direction;

  final metaMatch = _metaCommentRegex.firstMatch(text);
  if (metaMatch != null) {
    final attrs = metaMatch.group(1)!;
    final idMatch = RegExp(r'id=([a-zA-Z0-9_-]{6,64})').firstMatch(attrs);
    if (idMatch != null) metaId = idMatch.group(1);
    final toneMatch =
        RegExp(r'tone=(pine|amber|indigo|cinnabar)', caseSensitive: false)
            .firstMatch(attrs);
    if (toneMatch != null) {
      tone = MindMapTone.fromName(toneMatch.group(1)!.toLowerCase());
    }
    final layoutMatch = RegExp(
      r'layout=(right|left|down|up|balanced|radial)',
      caseSensitive: false,
    ).firstMatch(attrs);
    if (layoutMatch != null) {
      layoutMode = MindMapLayoutMode.fromName(
        layoutMatch.group(1)!.toLowerCase(),
      );
    }
    final dirMatch = RegExp(
      r'dir=(right|left|down|up)',
      caseSensitive: false,
    ).firstMatch(attrs);
    if (dirMatch != null) {
      direction = MindMapDirection.tryFromName(
        dirMatch.group(1)!.toLowerCase(),
      );
    }
    text = text.substring(0, metaMatch.start).trim();
  }

  final tagMatch = _toneTagRegex.firstMatch(text);
  if (tagMatch != null) {
    tone ??= MindMapTone.fromName(tagMatch.group(1)!.toLowerCase());
    text = text.substring(0, tagMatch.start).trim();
  }

  final taskMatch = _taskPrefixRegex.firstMatch(text);
  if (taskMatch != null) {
    final checked = taskMatch.group(1)!.toLowerCase() == 'x';
    text = '${checked ? '☑' : '☐'} ${taskMatch.group(2)!.trim()}';
  }

  text = _stripInlineMarkdownKeepReadable(text);
  text = cleanMindMapLatexInline(text);

  return (
    title: text.trim(),
    metaId: metaId,
    tone: tone,
    layoutMode: layoutMode,
    direction: direction,
  );
}

String _stripInlineMarkdownKeepReadable(String input) {
  var text = input.trim();
  // Strip surrounding **bold** or __bold__ wrappers safely.
  if (text.length >= 4 &&
      ((text.startsWith('**') && text.endsWith('**')) ||
          (text.startsWith('__') && text.endsWith('__')))) {
    final inner = text.substring(2, text.length - 2).trim();
    if (!inner.contains('**') && !inner.contains('__')) {
      text = inner;
    }
  }
  return text
      .replaceAllMapped(
        RegExp(r'\[([^\]]+)\]\((?:https?:|mailto:)[^)\s]+\)'),
        (m) => m.group(1)!,
      )
      .replaceAllMapped(RegExp(r'\*\*(.+?)\*\*'), (m) => m.group(1)!)
      .replaceAllMapped(RegExp(r'__(.+?)__'), (m) => m.group(1)!)
      .replaceAllMapped(RegExp(r'`([^`]+)`'), (m) => m.group(1)!)
      .trim();
}

const _escapedDollarPlaceholder = '\uE000MM_DOLLAR\uE000';

const List<(String, String)> _latexControlReplacements = [
  (r'\Longleftrightarrow', '⇔'),
  (r'\Leftrightarrow', '⇔'),
  (r'\longleftrightarrow', '↔'),
  (r'\leftrightarrow', '↔'),
  (r'\longrightarrow', '→'),
  (r'\rightarrow', '→'),
  (r'\longleftarrow', '←'),
  (r'\leftarrow', '←'),
  (r'\Longrightarrow', '⇒'),
  (r'\Rightarrow', '⇒'),
  (r'\Longleftarrow', '⇐'),
  (r'\Leftarrow', '⇐'),
  (r'\geqslant', '≥'),
  (r'\geq', '≥'),
  (r'\ge', '≥'),
  (r'\leqslant', '≤'),
  (r'\leq', '≤'),
  (r'\le', '≤'),
  (r'\neq', '≠'),
  (r'\ne', '≠'),
  (r'\approx', '≈'),
  (r'\equiv', '≡'),
  (r'\propto', '∝'),
  (r'\times', '×'),
  (r'\cdot', '·'),
  (r'\div', '÷'),
  (r'\pm', '±'),
  (r'\mp', '∓'),
  (r'\infty', '∞'),
  (r'\notin', '∉'),
  (r'\subseteq', '⊆'),
  (r'\subset', '⊂'),
  (r'\in', '∈'),
  (r'\cup', '∪'),
  (r'\cap', '∩'),
  (r'\to', '→'),
  (r'\Delta', 'Δ'),
  (r'\Sigma', 'Σ'),
  (r'\Omega', 'Ω'),
  (r'\alpha', 'α'),
  (r'\beta', 'β'),
  (r'\gamma', 'γ'),
  (r'\delta', 'δ'),
  (r'\epsilon', 'ε'),
  (r'\theta', 'θ'),
  (r'\lambda', 'λ'),
  (r'\mu', 'μ'),
  (r'\pi', 'π'),
  (r'\rho', 'ρ'),
  (r'\sigma', 'σ'),
  (r'\tau', 'τ'),
  (r'\phi', 'φ'),
  (r'\omega', 'ω'),
];

String _replaceLatexSymbols(String raw, {required bool insideMath}) {
  var text = raw;
  for (final (cmd, sym) in _latexControlReplacements) {
    text = text.replaceAll(
      RegExp('${RegExp.escape(cmd)}(?![a-zA-Z])'),
      sym,
    );
  }
  if (insideMath) {
    text = text
        .replaceAllMapped(
          RegExp(r'\\(?:text|mathrm|mathbf|textbf|textit|mathit)\{([^{}]*)\}'),
          (m) => m.group(1)!,
        )
        .replaceAllMapped(
          RegExp(r'\\frac\{([^{}]+)\}\{([^{}]+)\}'),
          (m) {
            final numStr = m.group(1)!.trim();
            final denStr = m.group(2)!.trim();
            final simpleNum = !numStr.contains(' ') && !numStr.contains('+');
            final simpleDen = !denStr.contains(' ') && !denStr.contains('+');
            final a = simpleNum ? numStr : '($numStr)';
            final b = simpleDen ? denStr : '($denStr)';
            return '$a/$b';
          },
        )
        .replaceAllMapped(
          RegExp(r'\\sqrt\{([^{}]+)\}'),
          (m) {
            final inner = m.group(1)!.trim();
            return inner.length == 1 ? '√$inner' : '√($inner)';
          },
        )
        .replaceAllMapped(
          RegExp(r'\\(log|ln|lg|max|min|lim|sin|cos|tan|sup|inf)(?![a-zA-Z])'),
          (m) => m.group(1)!,
        )
        .replaceAll(r'\%', '%')
        .replaceAll(r'\{', '{')
        .replaceAll(r'\}', '}')
        .replaceAll(RegExp(r'\\[,;:!]'), ' ')
        .replaceAllMapped(
          RegExp(r'\^\{([a-zA-Z0-9+\-]+)\}'),
          (m) => '^${m.group(1)!}',
        )
        .replaceAllMapped(
          RegExp(r'_\{([a-zA-Z0-9+\-]+)\}'),
          (m) => '_${m.group(1)!}',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
  return text;
}

/// Cleans inline LaTeX control sequences and simple `$...$` wrappers for clean canvas display.
String cleanMindMapLatexInline(String input) {
  if (!input.contains(r'$') && !input.contains(r'\')) {
    return input;
  }
  var text = input.replaceAll(r'\$', _escapedDollarPlaceholder);
  text = text.replaceAllMapped(
    RegExp(r'(?<!\\)\$(?!\$)([^$\n]{1,120}?)(?<!\\)\$'),
    (m) {
      final rawInner = m.group(1)!;
      final trimmed = rawInner.trim();
      if (trimmed.isEmpty) return m.group(0)!;
      final hasCommand = trimmed.contains(r'\');
      final hasMathOps = RegExp(r'[=<>^_{}+\-*/×÷≥≤≠≈→←↔⇒⇐]').hasMatch(trimmed);
      final hasCjk = RegExp(r'[\u4e00-\u9fff]').hasMatch(trimmed);
      // Avoid stripping currency pairs like "$10 到 $20" unless actual math/commands appear.
      if (!hasCommand &&
          !hasMathOps &&
          hasCjk &&
          (rawInner.startsWith(' ') || rawInner.endsWith(' '))) {
        return m.group(0)!;
      }
      return _replaceLatexSymbols(trimmed, insideMath: true);
    },
  );
  text = _replaceLatexSymbols(text, insideMath: false);
  return text.replaceAll(_escapedDollarPlaceholder, r'$');
}

({bool isBackside, String cleanedText}) _extractBacksideDirective(
  String rawText,
) {
  final stripped = _stripInlineMarkdownKeepReadable(
    rawText.replaceFirst(_metaCommentRegex, '').trim(),
  );
  if (stripped.isEmpty) {
    return (isBackside: false, cleanedText: '');
  }

  final subMatch = RegExp(
    r'^(?:【\s*背面\s*[·•:\-：]\s*([^】]+?)\s*】|\[\s*背面\s*[·•:\-：]\s*([^\]]+?)\s*\])\s*[:：]?\s*(.*)$',
  ).firstMatch(stripped);
  if (subMatch != null) {
    final label = (subMatch.group(1) ?? subMatch.group(2) ?? '').trim();
    final body = cleanMindMapLatexInline(
      _stripInlineMarkdownKeepReadable(subMatch.group(3) ?? ''),
    );
    final formatted = body.isEmpty ? '【$label】：' : '【$label】：$body';
    return (isBackside: true, cleanedText: formatted);
  }

  final plainTagMatch = RegExp(
    r'^(?:【\s*背面\s*】|\[\s*背面\s*\])\s*[:：]?\s*(.*)$',
  ).firstMatch(stripped);
  if (plainTagMatch != null) {
    final body = cleanMindMapLatexInline(
      _stripInlineMarkdownKeepReadable(plainTagMatch.group(1) ?? ''),
    );
    return (isBackside: true, cleanedText: body);
  }

  final colonMatch = RegExp(
    r'^(背面|备注|批注|详情|解析|Note|Back)\s*[:：]\s*(.*)$',
    caseSensitive: false,
  ).firstMatch(stripped);
  if (colonMatch != null) {
    final tag = colonMatch.group(1)!.trim();
    final lowerTag = tag.toLowerCase();
    final body = cleanMindMapLatexInline(
      _stripInlineMarkdownKeepReadable(colonMatch.group(2) ?? ''),
    );
    if (lowerTag == '背面' || lowerTag == 'back') {
      return (isBackside: true, cleanedText: body);
    }
    final formatted = body.isEmpty ? '【$tag】：' : '【$tag】：$body';
    return (isBackside: true, cleanedText: formatted);
  }

  return (isBackside: false, cleanedText: cleanMindMapLatexInline(stripped));
}

({int fromCol, int toCol, int? labelCol})? _detectCrossLinkTableColumns(
  List<String> headers, {
  required bool inCrossLinkSection,
}) {
  if (headers.length < 2) return null;
  int fromCol = -1;
  int toCol = -1;
  int? labelCol;

  bool matchesAny(String text, List<String> keywords) {
    final lower = text.toLowerCase().replaceAll(RegExp(r'[\s_\-·：:]'), '');
    for (final k in keywords) {
      if (lower == k || lower.contains(k)) return true;
    }
    return false;
  }

  const fromKeys = [
    '起点',
    '源节点',
    '起始节点',
    '源概念',
    '起始',
    'fromnode',
    'from',
    'source',
    'origin',
    '节点a',
    '概念a',
  ];
  const toKeys = [
    '终点',
    '目标节点',
    '结束节点',
    '目标概念',
    '目标',
    'tonode',
    'to',
    'target',
    'destination',
    'dest',
    '节点b',
    '概念b',
  ];
  const labelKeys = [
    '关联词',
    '关系',
    '关联',
    '说明',
    '连接词',
    '连线',
    '语义',
    'label',
    'relation',
    'link',
    'edge',
    'description',
    'desc',
  ];

  for (var i = 0; i < headers.length; i++) {
    final h = headers[i].trim();
    if (h.isEmpty) continue;
    if (fromCol < 0 && matchesAny(h, fromKeys)) {
      fromCol = i;
    } else if (toCol < 0 && matchesAny(h, toKeys)) {
      toCol = i;
    } else if (labelCol == null && matchesAny(h, labelKeys)) {
      labelCol = i;
    }
  }

  if (fromCol >= 0 && toCol >= 0 && fromCol != toCol) {
    return (fromCol: fromCol, toCol: toCol, labelCol: labelCol);
  }
  if (inCrossLinkSection && headers.length >= 2) {
    return (
      fromCol: 0,
      toCol: 1,
      labelCol: headers.length >= 3 ? 2 : null,
    );
  }
  return null;
}

({List<String> childTitles, String title, String note})? _parseSummaryBullet(
  String rawText,
) {
  final m = _summaryPattern.firstMatch(rawText.trim());
  if (m == null) return null;
  final rawChildren = m.group(1)!;
  final rest = m.group(2)!.trim();
  final childTitles = rawChildren
      .split(RegExp(r'[、,，]'))
      .map((s) => cleanMindMapLatexInline(s.trim()))
      .where((s) => s.isNotEmpty)
      .toList();
  final dashParts = rest.split(RegExp(r'\s+[—\-]{1,2}\s+'));
  final title = cleanMindMapLatexInline(dashParts.first.trim());
  final note = dashParts.length > 1
      ? cleanMindMapLatexInline(dashParts.sublist(1).join(' — ').trim())
      : '';
  return (childTitles: childTitles, title: title, note: note);
}

({List<String> childTitles, String title, String note})? _parseQuoteSummary(
  String noteLine,
) {
  final m = _altSummaryPattern.firstMatch(noteLine.trim());
  if (m == null) return null;
  final childTitles = m
      .group(1)!
      .split(RegExp(r'[、,，]'))
      .map((s) => cleanMindMapLatexInline(s.trim()))
      .where((s) => s.isNotEmpty)
      .toList();
  return (
    childTitles: childTitles,
    title: cleanMindMapLatexInline(m.group(2)!.trim()),
    note: '',
  );
}

_PendingCrossLink? _parseCrossLinkLine(String rawText) {
  final clean = rawText.trim();
  final full = _crossLinkLineRegex.firstMatch(clean);
  if (full != null) {
    final from = cleanMindMapLatexInline(
      _stripInlineMarkdownKeepReadable(full.group(1)!),
    );
    final rel = cleanMindMapLatexInline(
      _stripInlineMarkdownKeepReadable(full.group(2)!),
    );
    final to = cleanMindMapLatexInline(
      _stripInlineMarkdownKeepReadable(full.group(3)!),
    );
    if (from.isNotEmpty && to.isNotEmpty) {
      return _PendingCrossLink(fromTitle: from, toTitle: to, label: rel);
    }
  }
  final simple = _simpleArrowRegex.firstMatch(clean);
  if (simple != null) {
    final from = cleanMindMapLatexInline(
      _stripInlineMarkdownKeepReadable(simple.group(1)!),
    );
    final to = cleanMindMapLatexInline(
      _stripInlineMarkdownKeepReadable(simple.group(2)!),
    );
    if (from.isNotEmpty && to.isNotEmpty) {
      return _PendingCrossLink(fromTitle: from, toTitle: to, label: '关联');
    }
  }
  return null;
}

bool _isExportedSourceLine(String line) {
  return RegExp(r'^_?(?:来源|Source)\s*[：:]').hasMatch(line);
}

String _stripOuterQuotes(String line) {
  final t = line.trim();
  if (t.length >= 2 &&
      ((t.startsWith('「') && t.endsWith('」')) ||
          (t.startsWith('“') && t.endsWith('”')))) {
    return t.substring(1, t.length - 1).trim();
  }
  return t;
}

_MutableNode? _findParentOf(_MutableNode? root, _MutableNode target) {
  if (root == null) return null;
  for (final child in root.children) {
    if (identical(child, target)) return root;
    final deeper = _findParentOf(child, target);
    if (deeper != null) return deeper;
  }
  return null;
}

String _normalizeTitleKey(String title) {
  return title
      .toLowerCase()
      .replaceAll(RegExp(r'[*_`#\[\]()（）\s·,，。.:：;；!！?？—\-]'), '');
}

int _mergeAnchorsFromBase(
  _MutableNode targetRoot,
  MindMapNode baseRoot, {
  required Set<String> usedIds,
}) {
  final byId = <String, MindMapNode>{};
  final byNormTitle = <String, List<MindMapNode>>{};
  for (final entry in baseRoot.flattenOutline()) {
    byId[entry.node.id] = entry.node;
    final norm = _normalizeTitleKey(entry.node.title);
    if (norm.isNotEmpty) {
      byNormTitle.putIfAbsent(norm, () => []).add(entry.node);
    }
  }

  final consumedBaseIds = <String>{};
  var preserved = 0;

  void walk(_MutableNode node) {
    MindMapNode? matched;
    if (node.metaId != null && byId.containsKey(node.metaId)) {
      final candidate = byId[node.metaId]!;
      if (consumedBaseIds.add(candidate.id)) {
        matched = candidate;
      }
    }
    if (matched == null) {
      final norm = _normalizeTitleKey(node.title);
      final list = byNormTitle[norm];
      if (list != null) {
        for (final candidate in list) {
          if (consumedBaseIds.add(candidate.id)) {
            matched = candidate;
            break;
          }
        }
      }
    }
    if (matched != null) {
      if (!node.hasExplicitTone) {
        node.tone = matched.tone;
      }
      if (matched.hasAnchor) {
        node.anchor = matched.anchor;
        preserved++;
        final excerptTrim = matched.anchor!.excerpt.trim();
        if (excerptTrim.isNotEmpty &&
            node.notes.isNotEmpty &&
            node.notes.last == excerptTrim &&
            !matched.backsideNote.contains(excerptTrim)) {
          node.notes.removeLast();
        }
      }
      if (!usedIds.contains(matched.id) &&
          MindMapDocument.idPattern.hasMatch(matched.id)) {
        usedIds.remove(node.id);
        node.id = matched.id;
        usedIds.add(matched.id);
      }
    }
    for (final child in node.children) {
      walk(child);
    }
  }

  walk(targetRoot);
  return preserved;
}
