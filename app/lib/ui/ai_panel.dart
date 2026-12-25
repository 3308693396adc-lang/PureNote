import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../scan/scan_service.dart';
import '../scan/ai_image.dart';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ai/deepseek_client.dart';
import '../ai/agent_tools.dart';
import '../ai/local_llm/llm_model_registry.dart';
import '../ai/phone_agent_bridge.dart';
import '../ai/sse.dart';
import '../ai/ai_usage.dart';
import 'ai_brand_icon.dart';
import 'ai_context_quota_pill.dart';
import 'compact_more_menu.dart';
import 'llm_model_switcher.dart';
import '../ai/ai_preferences.dart';
import '../docx/ooxml_codec.dart';
import '../markdown/markdown_codec.dart';
import '../markdown/html_codec.dart';
import '../projects/chat_store.dart';
import '../projects/folder_mentions.dart';
import '../projects/folder_progress.dart';
import '../projects/material_excerpt.dart';
import '../projects/project_models.dart';
import '../projects/project_store.dart';
import '../mindmap/mindmap_ai_codec.dart';
import '../model/document.dart';
import '../vault/note_images.dart';
import '../projects/start_scope.dart';
import '../state/app_host.dart';
import '../state/library_controller.dart';
import '../util/ids.dart';
import '../vault/vault_fs.dart';
import '../vault/vault_repository.dart';
import 'components.dart';
import 'library_transfer.dart';
import '../pdf/pdf_file_access.dart';
import '../pdf/pdf_import.dart';
import '../pdf/pdf_reader_page.dart';
import '../pdf/pdf_text_snippet.dart';
import 'mindmap_ai_sheet.dart';
import 'mindmap_page.dart';
import 'note_image_viewer.dart';
import 'scan_image_editor.dart';
import 'ai_markdown.dart';
import '../theme/app_theme.dart';
import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../theme/glass_surface.dart';

const int maxAiImageAttachments = 10;
const int maxAiFileAttachments = 10;

/// Derives a clean, cross-platform safe `.docx` file stem from an AI response.
String suggestAiWordFileName(
  String markdown, {
  String fallback = 'Recording-Response',
}) {
  final lines = markdown
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .split('\n');
  for (final raw in lines) {
    var line = raw.trim();
    if (line.isEmpty || line.startsWith('```') || line == '---' || line == '***') {
      continue;
    }
    line = line
        .replaceFirst(RegExp(r'^#{1,6}\s+'), '')
        .replaceFirst(RegExp(r'^(?:[-*+]|\d+[.)])\s+'), '')
        .replaceFirst(RegExp(r'^>\s*'), '')
        .replaceAll(RegExp(r'!\[([^\]]*)\]\([^)]*\)'), r'$1')
        .replaceAll(RegExp(r'\[([^\]]+)\]\([^)]*\)'), r'$1')
        .replaceAll(RegExp(r'[*_`~]+'), '')
        .replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .replaceFirst(RegExp(r'\.docx$', caseSensitive: false), '')
        .replaceAll(RegExp(r'[.\s]+$'), '');
    if (line.isEmpty) continue;
    final runes = line.runes.toList();
    if (runes.length > 36) {
      return String.fromCharCodes(runes.take(36)).trim();
    }
    return line;
  }
  return fallback;
}

String _preprocessAiMarkdownForDocx(String markdown) {
  final normalized = markdown.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final lines = normalized.split('\n');
  final out = <String>[];
  var inFence = false;
  var inMath = false;
  final mathLines = <String>[];

  for (final line in lines) {
    final trimmed = line.trim();
    if (trimmed.startsWith('```')) {
      inFence = !inFence;
      out.add(line);
      continue;
    }
    if (!inFence && trimmed == r'$$') {
      if (!inMath) {
        inMath = true;
        mathLines.clear();
      } else {
        inMath = false;
        if (mathLines.isNotEmpty) {
          out.add('```math');
          out.addAll(mathLines);
          out.add('```');
        }
      }
      continue;
    }
    if (inMath) {
      mathLines.add(line);
      continue;
    }
    if (!inFence &&
        trimmed.startsWith(r'$$') &&
        trimmed.endsWith(r'$$') &&
        trimmed.length > 4) {
      final expr = trimmed.substring(2, trimmed.length - 2).trim();
      out.add(expr);
      continue;
    }
    out.add(line);
  }
  if (inMath && mathLines.isNotEmpty) {
    out.add('```math');
    out.addAll(mathLines);
    out.add('```');
  }
  return out.join('\n');
}

/// Converts an AI Markdown response into a valid OOXML `.docx` byte payload
/// preserving headings, paragraphs, emphasis, lists, quotes, code blocks,
/// dividers, and tables without crashing on remote/unbundled image links.
Uint8List buildAiResponseDocxBytes(String markdown) {
  final prepared = _preprocessAiMarkdownForDocx(markdown);
  final parsedBlocks = parseMarkdown(prepared).blocks;
  final safeBlocks = <Block>[];

  for (final block in parsedBlocks) {
    if (block is ImageBlock) {
      final label = block.alt.trim().isNotEmpty
          ? '[图片：${block.alt.trim()}] ${block.src}'
          : '[图片] ${block.src}';
      safeBlocks.add(ParagraphBlock(inlines: [TextRun(label.trim())]));
    } else if (block is VideoBlock) {
      final label = block.title.trim().isNotEmpty
          ? '[视频：${block.title.trim()}] ${block.src}'
          : '[视频] ${block.src}';
      safeBlocks.add(ParagraphBlock(inlines: [TextRun(label.trim())]));
    } else {
      safeBlocks.add(block);
    }
  }

  if (safeBlocks.isEmpty && markdown.trim().isNotEmpty) {
    for (final line in markdown.replaceAll('\r\n', '\n').split('\n')) {
      final t = line.trim();
      if (t.isNotEmpty) {
        safeBlocks.add(ParagraphBlock(inlines: [TextRun(t)]));
      }
    }
  }
  if (safeBlocks.isEmpty) {
    safeBlocks.add(const ParagraphBlock(inlines: [TextRun('')]));
  }
  return writeDocx(safeBlocks, const {});
}

class _Turn {
  _Turn({
    required this.role,
    required this.content,
    this.reasoning = '',
    this.modelId,
    this.modelLabel,
    String? imageDataUrl,
    List<String> imageDataUrls = const [],
    String? id,
    Map<String, dynamic>? extra,
  }) : id = id ?? newId(),
       extra = extra ?? {},
       imageDataUrls = List.unmodifiable([
         if (imageDataUrl != null && imageDataUrl.isNotEmpty) imageDataUrl,
         for (final url in imageDataUrls)
           if (url.isNotEmpty && url != imageDataUrl) url,
       ]);

  final String id;
  final Map<String, dynamic> extra;
  final String role;
  String content;
  String reasoning;
  String? modelId;
  String? modelLabel;
  final List<String> imageDataUrls;

  String? get imageDataUrl =>
      imageDataUrls.isEmpty ? null : imageDataUrls.first;
  bool get hasImages => imageDataUrls.isNotEmpty;

  Map<String, dynamic> toJson() => {
    ...extra,
    'id': id,
    'role': role,
    'content': imageDataUrls.isEmpty
        ? content
        : imageDataUrls.length == 1
        ? "$content\n[Image attachments are available only in this session and are not stored in history]"
        : "$content\n[已附带 ${imageDataUrls.length} 张图片，仅本次会话可用，历史不保存图片]",
    'reasoning': reasoning,
    if (modelId != null && modelId!.isNotEmpty) 'modelId': modelId,
    if (modelLabel != null && modelLabel!.isNotEmpty) 'modelLabel': modelLabel,
  };
}

class _TempAttachment {
  const _TempAttachment({
    required this.name,
    required this.kind,
    required this.excerpt,
  });

  final String name;
  final String kind; // 'pdf' | 'markdown' | 'text' | 'docx'
  final String excerpt;
}

class _PendingConfirm {
  _PendingConfirm(this.request)
    : text = TextEditingController(text: request.editableText ?? '');

  final AgentConfirmRequest request;
  final TextEditingController text;
  final completer = Completer<AgentConfirmDecision>();
  int selected = 0;

  void resolve(AgentConfirmDecision decision) {
    if (!completer.isCompleted) completer.complete(decision);
  }
}

Map<String, dynamic>? _sumUsage(
  Map<String, dynamic>? a,
  Map<String, dynamic>? b,
) {
  if (a == null) return b;
  if (b == null) return a;
  int n(Map<String, dynamic> m, String k) => m[k] is int ? m[k] as int : 0;
  return {
    'input': n(a, 'input') + n(b, 'input'),
    'output': n(a, 'output') + n(b, 'output'),
    'total': n(a, 'total') + n(b, 'total'),
    if (a['cached'] is int && b['cached'] is int)
      'cached': n(a, 'cached') + n(b, 'cached'),
  };
}

class AiPanel extends StatefulWidget {
  const AiPanel({
    super.key,
    required this.host,
    required this.onClose,
    this.clientFactory,
    this.clock,
    this.phoneBridge,
    this.embeddedInStudioShell = false,
    this.shellIsMobile,
    this.onHeaderStateChanged,
    this.exportDocxOverride,
  });

  final AppHost host;
  final VoidCallback onClose;
  final DeepSeekClient Function()? clientFactory;
  final DateTime Function()? clock;
  final PhoneAgentBridge? phoneBridge;
  final bool embeddedInStudioShell;
  final bool? shellIsMobile;
  final VoidCallback? onHeaderStateChanged;
  @visibleForTesting
  final Future<String?> Function(String fileName, Uint8List bytes)?
  exportDocxOverride;

  @override
  State<AiPanel> createState() => AiPanelState();
}

class AiPanelState extends State<AiPanel> {
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  final _messages = ScrollController();
  final _turns = <_Turn>[];
  var _aiSection = 'chat';
  bool? _historyDrawerOpen;
  List<Map<String, dynamic>> _savedChats = const [];
  List<ScopedChatEntry> _otherScopeChats = const [];
  int _skippedChatCount = 0;
  bool _batchDeleteMode = false;
  final Set<String> _selectedChatKeys = {};
  DateTime? _lastQuotaRefreshAt;
  VaultFs? _boundFs;
  bool _boundRetainChats = true;
  int _restoreToken = 0;
  var _streaming = false;
  var _preparingSend = false;
  var _changingConversation = false;
  bool get _busySending =>
      _preparingImage ||
      _streaming ||
      _preparingSend ||
      _changingConversation ||
      _restoringChat;

  bool get hasTurns => _turns.isNotEmpty;
  bool get canChooseScope => !_busySending && !_loadingProjects;
  bool get canStartNewChat => !_busySending && !_restoringChat;

  bool isHistoryDrawerOpenForWidth(double width) {
    final autoOpenThreshold = widget.embeddedInStudioShell ? 760.0 : 860.0;
    return _aiSection == 'chat' &&
        width >= 680 &&
        (_historyDrawerOpen ?? (width >= autoOpenThreshold));
  }

  void toggleHistoryDrawer(double width) {
    final open = isHistoryDrawerOpenForWidth(width);
    setState(() => _historyDrawerOpen = !open);
  }

  String scopeTitle(BuildContext context) {
    final project = _project;
    if (project == null) {
      return uiLabel(context, AppText.generalChat);
    }
    if (_scope is FolderChatScope) {
      return '${project.title} / ${_localizedScopeTitle(context)}';
    }
    return project.title;
  }

  ({int contextTokens, int cachedTokens}) _latestContextAndCacheUsage() {
    for (var i = _turns.length - 1; i >= 0; i--) {
      final raw = _turns[i].extra['aiUsage'];
      final usage = AiUsage.fromJson(raw);
      if (usage != null && (usage.input > 0 || usage.cached > 0)) {
        return (contextTokens: usage.input, cachedTokens: usage.cached);
      }
    }
    return (contextTokens: 0, cachedTokens: 0);
  }

  void _maybeRefreshActiveAgentQuota(ResolvedLlmModel? resolved) {
    if (resolved == null || !resolved.isAgent) return;
    final now = DateTime.now();
    if (_lastQuotaRefreshAt != null &&
        now.difference(_lastQuotaRefreshAt!) < const Duration(seconds: 30)) {
      return;
    }
    _lastQuotaRefreshAt = now;
    if (resolved.isRemoteAgent && resolved.remoteNodeId.isNotEmpty) {
      unawaited(
        widget.host.agentAccounts
            .refreshRemoteNode(resolved.remoteNodeId)
            .catchError((Object _) => null),
      );
    } else if (resolved.accountId.isNotEmpty) {
      unawaited(
        widget.host.agentAccounts
            .refreshLocalAccount(resolved.accountId)
            .catchError((Object _) => null),
      );
    }
  }

  static String _batchChatKey(ChatScope scope, String id) => '${scope.key}::$id';

  List<({ChatScope scope, String id, bool isGeneral})> _allManageableChats() {
    final out = <({ChatScope scope, String id, bool isGeneral})>[];
    for (final chat in _savedChats) {
      final id = '${chat['id'] ?? ''}'.trim();
      if (id.isNotEmpty) {
        out.add((scope: _scope, id: id, isGeneral: _scope is LegacyChatScope));
      }
    }
    for (final entry in _otherScopeChats) {
      if (entry.id.isNotEmpty) {
        out.add((
          scope: entry.scope,
          id: entry.id,
          isGeneral: entry.scope is LegacyChatScope,
        ));
      }
    }
    return out;
  }

  void _toggleBatchDeleteMode() {
    setState(() {
      _batchDeleteMode = !_batchDeleteMode;
      _selectedChatKeys.clear();
    });
  }

  void _selectAllManageableChats({bool generalOnly = false}) {
    final all = _allManageableChats();
    final targets = generalOnly
        ? all.where((e) => e.isGeneral).toList()
        : all;
    setState(() {
      final keys = {for (final e in targets) _batchChatKey(e.scope, e.id)};
      final alreadyAll =
          keys.isNotEmpty && keys.every(_selectedChatKeys.contains);
      if (alreadyAll) {
        _selectedChatKeys.removeAll(keys);
      } else {
        _selectedChatKeys.addAll(keys);
      }
    });
  }

  Future<void> _batchDeleteSelectedChats() async {
    if (_selectedChatKeys.isEmpty || _busySending) return;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final count = _selectedChatKeys.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(zh ? '批量删除 $count 条对话？' : 'Delete $count chats?'),
        content: Text(
          zh
              ? '所选对话将移入记录库回收站，稍后可在回收站恢复。'
              : 'Selected chats will be moved to the vault Trash.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(zh ? '取消' : 'Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(zh ? '删除 ($count)' : 'Delete ($count)'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final targets = _allManageableChats()
        .where((e) => _selectedChatKeys.contains(_batchChatKey(e.scope, e.id)))
        .toList(growable: false);
    if (targets.isEmpty) return;

    try {
      _chatSaveTimer?.cancel();
      await widget.host.chatWriteQueue;
      var deletedCurrent = false;
      final deletedKeys = <String>{};
      for (final t in targets) {
        if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(t.id)) continue;
        await deleteScopedChat(widget.host.library.repo, t.scope, t.id);
        deletedKeys.add(_batchChatKey(t.scope, t.id));
        if (t.scope == _scope && t.id == _chatId) {
          deletedCurrent = true;
        }
      }
      if (deletedCurrent && _pointerWritable) {
        try {
          await writeNewChatPointer(
            widget.host.library.repo,
            _scope,
            _pointerExtra,
          );
        } catch (_) {
          /* chat files are already safely moved to trash */
        }
        final scope = _scope;
        if (_project != null) {
          try {
            if (scope is FolderChatScope) {
              await _store.rememberFolderChat(
                scope.projectId,
                scope.folderId,
                null,
              );
            } else if (scope is ProjectChatScope) {
              await _store.rememberProjectChat(scope.projectId, null);
            }
          } catch (_) {
            /* metadata can recover on next open */
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _savedChats = _savedChats
            .where((c) => !deletedKeys.contains(_batchChatKey(_scope, '${c['id']}')))
            .toList();
        _otherScopeChats = _otherScopeChats
            .where((e) => !deletedKeys.contains(_batchChatKey(e.scope, e.id)))
            .toList();
        _selectedChatKeys.clear();
        _batchDeleteMode = false;
        if (deletedCurrent) {
          _chatId = null;
          _chatExtra = {};
          _rememberedChatId = null;
          _turns.clear();
          _error = '';
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            zh ? '已批量删除 ${deletedKeys.length} 条对话' : 'Deleted ${deletedKeys.length} chat(s)',
          ),
        ),
      );
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = zh ? '部分对话删除未完成，请重试。' : 'Batch deletion failed.',
        );
      }
    }
  }

  Future<void> openScopePicker() async {
    if (!canChooseScope) return;
    await _chooseConversation();
  }

  Future<void> startNewChat() async {
    if (!canStartNewChat) return;
    await _newChat();
  }

  Future<void> openHistorySheet() async {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    try {
      await widget.host.chatWriteQueue;
    } catch (_) {
      /* read the latest persisted files even if an earlier write failed */
    }
    if (!mounted) return;
    final repo = widget.host.library.repo;
    final scope = _scope;
    ResilientChatLoadResult? currentLoaded;
    ResilientChatLoadResult? allLoaded;
    Object? loadError;
    try {
      currentLoaded = await loadScopedChatsResilient(repo, scope);
    } catch (error) {
      loadError = error;
    }
    try {
      allLoaded = await loadAllVaultChatsResilient(repo);
    } catch (error) {
      loadError ??= error;
    }
    if (!mounted) return;

    final currentEntries = (currentLoaded?.entries ?? const <ScopedChatEntry>[])
        .where((e) => _hasMessages(e.chat))
        .toList();
    final otherEntries = (allLoaded?.entries ?? const <ScopedChatEntry>[])
        .where((e) => e.scope != scope && _hasMessages(e.chat))
        .toList();
    final totalSkipped = math.max(
      currentLoaded?.skippedCount ?? 0,
      allLoaded?.skippedCount ?? 0,
    );

    setState(() {
      if (currentLoaded != null) {
        _savedChats = [for (final entry in currentEntries) entry.chat];
        _skippedChatCount = currentLoaded.skippedCount;
      }
      if (allLoaded != null) {
        _otherScopeChats = otherEntries;
      }
      if (loadError != null && currentEntries.isEmpty && otherEntries.isEmpty) {
        _error = chinese
            ? '部分历史对话读取失败，原文件已保留：$loadError'
            : 'Some chat histories could not be read safely. Original files are retained.';
      }
    });

    final paper = PaperPalette.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final sheetBorder = dark
        ? Colors.white.withValues(alpha: 0.10)
        : const Color(0xFFDCE5F5);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (sheetContext) {
        final maxH = MediaQuery.sizeOf(sheetContext).height * 0.74;
        final safeBottom = MediaQuery.paddingOf(sheetContext).bottom;
        final hasAny = currentEntries.isNotEmpty || otherEntries.isNotEmpty;
        return Padding(
          padding: EdgeInsets.fromLTRB(10, 0, 10, safeBottom + 10),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: dark
                    ? const [Color(0xFF1A2232), Color(0xFF151C28)]
                    : const [
                        Color(0xFFF6F9FF),
                        Color(0xFFFFFFFF),
                        Color(0xFFF5FBF9),
                      ],
              ),
              border: Border.all(color: sheetBorder, width: 1.0),
              boxShadow: dark
                  ? [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.48),
                        blurRadius: 28,
                        offset: const Offset(0, 12),
                      ),
                    ]
                  : const [
                      BoxShadow(
                        color: Color(0x0E1E2E5C),
                        blurRadius: 8,
                        offset: Offset(0, 2),
                      ),
                      BoxShadow(
                        color: Color(0x182B3B6B),
                        blurRadius: 30,
                        spreadRadius: -2,
                        offset: Offset(0, 12),
                      ),
                    ],
            ),
            child: Material(
              type: MaterialType.transparency,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxH),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(top: 10, bottom: 2),
                        decoration: BoxDecoration(
                          color: dark
                              ? Colors.white.withValues(alpha: 0.18)
                              : const Color(0xFFD2DCEB),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 10, 12, 10),
                      child: Row(
                        children: [
                          Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: dark
                                  ? const Color(0xFF23304A)
                                  : const Color(0xFFEBF0FC),
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: Icon(
                              Icons.history_rounded,
                              size: 16,
                              color: dark
                                  ? const Color(0xFFA5BFFF)
                                  : const Color(0xFF3A56C5),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _scope is FolderChatScope
                                  ? uiLabel(
                                      sheetContext,
                                      "Textbook Chat History",
                                    )
                                  : uiLabel(sheetContext, AppText.chatHistory),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: paper.ink,
                              ),
                            ),
                          ),
                          if (_allManageableChats().any((e) => e.isGeneral)) ...[
                            TextButton.icon(
                              key: const ValueKey('ai-sheet-clear-general-btn'),
                              style: TextButton.styleFrom(
                                foregroundColor: const Color(0xFFDC2626),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                visualDensity: VisualDensity.compact,
                              ),
                              onPressed: () {
                                Navigator.of(sheetContext).pop();
                                final generalKeys = _allManageableChats()
                                    .where((e) => e.isGeneral)
                                    .map((e) => _batchChatKey(e.scope, e.id))
                                    .toSet();
                                if (generalKeys.isEmpty) return;
                                setState(() {
                                  _selectedChatKeys
                                    ..clear()
                                    ..addAll(generalKeys);
                                });
                                unawaited(_batchDeleteSelectedChats());
                              },
                              icon: const Icon(
                                Icons.delete_sweep_outlined,
                                size: 16,
                              ),
                              label: Text(
                                chinese ? '清理普通对话' : 'Clear General',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                          ],
                          CloudGlassIconButton(
                            icon: Icons.close_rounded,
                            tooltip: uiLabel(sheetContext, AppText.close),
                            onTap: () => Navigator.of(sheetContext).pop(),
                          ),
                        ],
                      ),
                    ),
                    Divider(
                      height: 1,
                      thickness: 1,
                      color: paper.rowDivider,
                    ),
                    if (loadError != null && !hasAny)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 28,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.error_outline_rounded,
                              size: 28,
                              color: paper.inkMuted,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              chinese
                                  ? '无法读取历史对话（原文件未删除）：$loadError'
                                  : 'Unable to read chat history (original files retained): $loadError',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13.5,
                                color: paper.inkMuted,
                              ),
                            ),
                            const SizedBox(height: 14),
                            FilledButton.tonal(
                              onPressed: () {
                                Navigator.of(sheetContext).pop();
                                unawaited(openHistorySheet());
                              },
                              child: Text(chinese ? '重试' : 'Retry'),
                            ),
                          ],
                        ),
                      )
                    else if (!hasAny)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 34,
                        ),
                        child: Text(
                          chinese ? '暂无保存的对话' : 'No saved chats yet',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 13.5, color: paper.inkMuted),
                        ),
                      )
                    else
                      Flexible(
                        child: ListView(
                          shrinkWrap: true,
                          padding: const EdgeInsets.only(bottom: 12),
                          children: [
                            if (totalSkipped > 0 || loadError != null)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  10,
                                  16,
                                  4,
                                ),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: paper.subtleFill,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: paper.listDividerSoft,
                                    ),
                                  ),
                                  child: Text(
                                    chinese
                                        ? '已自动跳过 $totalSkipped 个异常或新版本文件，原始文件已完整保留。'
                                        : 'Skipped $totalSkipped unreadable or newer-version file(s); originals are retained.',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: paper.inkMuted,
                                    ),
                                  ),
                                ),
                              ),
                            if (currentEntries.isNotEmpty &&
                                otherEntries.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  18,
                                  12,
                                  18,
                                  4,
                                ),
                                child: Text(
                                  chinese ? '当前范围' : 'Current Scope',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: paper.inkMuted,
                                  ),
                                ),
                              ),
                            for (var i = 0; i < currentEntries.length; i++)
                              Builder(
                                builder: (_) {
                                  final entry = currentEntries[i];
                                  final chat = entry.chat;
                                  final id = entry.id;
                                  final active = id == _chatId;
                                  final title = _displayChatTitle(
                                    sheetContext,
                                    chat,
                                  );
                                  final whenStr = _chatWhen(chat);
                                  final sub = active
                                      ? (chinese
                                            ? '$whenStr · 当前会话'
                                            : '$whenStr · Active')
                                      : whenStr;
                                  return CloudGlassRowTile(
                                    key: ValueKey('mobile-history-row-$id'),
                                    title: title,
                                    subtitle: sub,
                                    icon: Icons.chat_bubble_outline_rounded,
                                    selected: active,
                                    showDivider: i < currentEntries.length - 1,
                                    showChevron: true,
                                    onTap: _busySending
                                        ? null
                                        : () {
                                            Navigator.of(sheetContext).pop();
                                            unawaited(
                                              _openScopedChatEntry(entry),
                                            );
                                          },
                                  );
                                },
                              ),
                            if (otherEntries.isNotEmpty) ...[
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  18,
                                  14,
                                  18,
                                  4,
                                ),
                                child: Text(
                                  chinese ? '其他范围对话' : 'Other Scopes',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: paper.inkMuted,
                                  ),
                                ),
                              ),
                              for (var i = 0; i < otherEntries.length; i++)
                                Builder(
                                  builder: (_) {
                                    final entry = otherEntries[i];
                                    final chat = entry.chat;
                                    final id = entry.id;
                                    final title = _displayChatTitle(
                                      sheetContext,
                                      chat,
                                    );
                                    final whenStr = _chatWhen(chat);
                                    final scopeText = _scopeBadgeLabel(
                                      sheetContext,
                                      entry.scope,
                                    );
                                    return CloudGlassRowTile(
                                      key: ValueKey(
                                        'mobile-history-other-${entry.scope.key}-$id',
                                      ),
                                      title: title,
                                      subtitle: '$whenStr · $scopeText',
                                      icon: Icons.chat_bubble_outline_rounded,
                                      showDivider: i < otherEntries.length - 1,
                                      showChevron: true,
                                      onTap: _busySending
                                          ? null
                                          : () {
                                              Navigator.of(sheetContext).pop();
                                              unawaited(
                                                _openScopedChatEntry(entry),
                                              );
                                            },
                                    );
                                  },
                                ),
                            ],
                          ],
                        ),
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

  Future<void> openMobileChatActionsSheet() async {
    if (_busySending) return;
    final action = await showRecordingActions<String>(
      context,
      title: 'Chat menu',
      localizeTitle: true,
      actions: [
        if (!_restoringChat)
          const RecordingAction(
            'new',
            Icons.add_comment_outlined,
            'New Chat',
            localizeTitle: true,
          ),
        const RecordingAction(
          'history',
          Icons.history,
          'Chat History',
          localizeTitle: true,
        ),
        if (_turns.isNotEmpty)
          const RecordingAction(
            'rename',
            Icons.drive_file_rename_outline,
            'Rename Chat',
            localizeTitle: true,
          ),
        if (_chatId != null)
          const RecordingAction(
            'delete',
            Icons.delete_outline,
            'Delete Chat',
            destructive: true,
            localizeTitle: true,
          ),
        const RecordingAction(
          'projects',
          Icons.folder_special_outlined,
          'Manage Projects',
          localizeTitle: true,
        ),
        if (_project != null)
          const RecordingAction(
            'textbook',
            Icons.create_new_folder_outlined,
            'Add Textbook',
            localizeTitle: true,
          ),
        if (_project != null)
          const RecordingAction(
            'transfer',
            Icons.import_export,
            'Import / Export',
            localizeTitle: true,
          ),
        if (_turns.isNotEmpty)
          const RecordingAction(
            'export',
            Icons.ios_share,
            'Export Chat to Word',
            localizeTitle: true,
          ),
      ],
    );
    if (!mounted || action == null) return;
    await _chatAction(action);
  }

  String _lastHeaderSig = '';

  void _syncHeaderState() {
    if (widget.onHeaderStateChanged == null) return;
    final scopeKey = _scope is FolderChatScope
        ? 'f:${(_scope as FolderChatScope).folderId}'
        : '${_scope.runtimeType}';
    final sig =
        '${hasTurns ? 1 : 0}|${canChooseScope ? 1 : 0}|${canStartNewChat ? 1 : 0}|${_historyDrawerOpen ?? 'a'}|${_project?.id ?? ''}|${_project?.title ?? ''}|$scopeKey|${_chatId ?? ''}';
    if (sig == _lastHeaderSig) return;
    _lastHeaderSig = sig;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onHeaderStateChanged?.call();
    });
  }

  DateTime _now() => (widget.clock?.call() ?? DateTime.now()).toUtc();
  var _error = '';
  var _useContext = false;
  var _pinNote = false;
  String? _pinnedNoteTitle;
  String? _chatId;
  Map<String, dynamic> _chatExtra = {};
  bool _restoringChat = true;
  bool _restoreFailed = false;
  Map<String, dynamic> _pointerExtra = {};
  bool _pointerWritable = true;
  Timer? _chatSaveTimer;
  int _generation = 0;
  DeepSeekClient? _client;
  final List<ScanAiDraft> _imageDrafts = [];
  bool _preparingImage = false;
  Timer? _renderTimer;
  _PendingConfirm? _pendingConfirm;
  String _agentStatus = '';
  late final PhoneAgentBridge _phone =
      widget.phoneBridge ?? PhoneAgentBridge();

  @visibleForTesting
  int get imageDraftCount => _imageDrafts.length;

  @visibleForTesting
  int get tempAttachmentCount => _tempAttachments.length;

  @visibleForTesting
  void addTestImageDrafts(List<ScanAiDraft> drafts) =>
      _addImageDrafts(drafts, prepareNow: false);

  @visibleForTesting
  void addTestAttachments(
    List<({String name, String kind, String excerpt})> items,
  ) => _addTempAttachments([
    for (final item in items)
      _TempAttachment(name: item.name, kind: item.kind, excerpt: item.excerpt),
  ]);

  void _showAttachmentHint(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger != null) {
      messenger.showSnackBar(SnackBar(content: Text(message)));
    } else {
      setState(() => _error = message);
    }
  }

  void _addImageDrafts(
    List<ScanAiDraft> incoming, {
    bool prepareNow = true,
  }) {
    if (incoming.isEmpty) return;
    final remaining = maxAiImageAttachments - _imageDrafts.length;
    if (remaining <= 0) {
      _showAttachmentHint(
        '图片最多引用 $maxAiImageAttachments 张，已达到上限。',
      );
      return;
    }
    final accepted = incoming.take(remaining).toList();
    setState(() {
      _imageDrafts.addAll(accepted);
      _error = '';
    });
    if (incoming.length > remaining) {
      _showAttachmentHint(
        '图片最多引用 $maxAiImageAttachments 张，已保留前 $maxAiImageAttachments 张，超出部分已忽略。',
      );
    }
    if (prepareNow) {
      unawaited(_prepareImage());
    }
  }

  void _addTempAttachments(List<_TempAttachment> incoming) {
    if (incoming.isEmpty) return;
    final remaining = maxAiFileAttachments - _tempAttachments.length;
    if (remaining <= 0) {
      _showAttachmentHint(
        '附件最多引用 $maxAiFileAttachments 个，已达到上限。',
      );
      return;
    }
    final accepted = incoming.take(remaining).toList();
    setState(() {
      _tempAttachments.addAll(accepted);
      _error = '';
    });
    if (incoming.length > remaining) {
      _showAttachmentHint(
        '附件最多引用 $maxAiFileAttachments 个，已保留前 $maxAiFileAttachments 个，超出部分已忽略。',
      );
    }
  }

  Future<void> _prepareImage() async {
    if (_preparingImage) return;
    final pending = _imageDrafts
        .where((d) => d.image != null && d.imageDataUrl == null)
        .toList();
    if (pending.isEmpty) return;
    setState(() {
      _preparingImage = true;
      _error = '';
    });
    try {
      for (final draft in pending) {
        if (!mounted) return;
        final idx = _imageDrafts.indexWhere((d) => identical(d, draft));
        if (idx < 0 || draft.image == null) continue;
        try {
          final prepared = await prepareAiImage(draft.image!);
          if (!mounted) return;
          final currentIdx = _imageDrafts.indexWhere((d) => identical(d, draft));
          if (currentIdx >= 0) {
            setState(() {
              _imageDrafts[currentIdx] = ScanAiDraft(
                image: prepared.bytes,
                imageDataUrl: prepared.dataUrl,
                text: draft.text,
                description: draft.description,
                noteTitle: draft.noteTitle,
              );
            });
          }
        } catch (_) {
          if (mounted) {
            setState(
              () => _error =
                  'Image preparation failed. Remove the attachment or retry.',
            );
          }
        }
      }
    } finally {
      if (mounted) setState(() => _preparingImage = false);
    }
  }

  ChatScope _scope = const LegacyChatScope();
  Project? _project;
  List<Project> _projects = [];
  String? _projectError;
  bool _loadingProjects = true;
  String? _rememberedChatId;
  final _tempRefs = <TempReference>[];
  var _showLatest = false;
  var _hasCloudApiKey = false;
  var _hasGeminiApiKey = false;
  var _hasOpenAiApiKey = false;
  var _hasClaudeApiKey = false;
  final List<_TempAttachment> _tempAttachments = [];

  ProjectStore get _store => widget.host.projects;

  Future<void> _refreshCloudKeyFlag() async {
    var hasDeepSeek = false;
    var hasGemini = false;
    var hasOpenAi = false;
    var hasClaude = false;
    try {
      final k = await widget.host.secrets.read();
      hasDeepSeek = k != null && k.trim().isNotEmpty;
    } catch (_) {
      hasDeepSeek = false;
    }
    try {
      final gk = await widget.host.secrets.readGeminiKey();
      hasGemini = gk != null && gk.trim().isNotEmpty;
    } catch (_) {
      hasGemini = false;
    }
    try {
      final ok = await widget.host.secrets.readOpenAiKey();
      hasOpenAi = ok != null && ok.trim().isNotEmpty;
    } catch (_) {
      hasOpenAi = false;
    }
    try {
      final ck = await widget.host.secrets.readClaudeKey();
      hasClaude = ck != null && ck.trim().isNotEmpty;
    } catch (_) {
      hasClaude = false;
    }
    if (mounted &&
        (hasDeepSeek != _hasCloudApiKey ||
            hasGemini != _hasGeminiApiKey ||
            hasOpenAi != _hasOpenAiApiKey ||
            hasClaude != _hasClaudeApiKey)) {
      setState(() {
        _hasCloudApiKey = hasDeepSeek;
        _hasGeminiApiKey = hasGemini;
        _hasOpenAiApiKey = hasOpenAi;
        _hasClaudeApiKey = hasClaude;
      });
    }
  }

  ResolvedLlmModel? _resolvedActiveChatModel() =>
      widget.host.llmRouter.resolveActive(
        preferredId: widget.host.settings.activeChatModelId,
        hasCloudApiKey: _hasCloudApiKey,
        hasGeminiApiKey: _hasGeminiApiKey,
        hasOpenAiApiKey: _hasOpenAiApiKey,
        hasClaudeApiKey: _hasClaudeApiKey,
        cloudModelName: widget.host.settings.aiModel,
        openAiModelName: widget.host.settings.openaiModel,
        claudeModelName: widget.host.settings.claudeModel,
      );

  bool _supportsVisionForResolved(ResolvedLlmModel? resolved) {
    if (resolved != null) {
      if (resolved.isLocal) return false;
      if (resolved.isGemini ||
          resolved.isOpenAiApi ||
          resolved.isClaudeApi ||
          resolved.isAgent) {
        return resolved.spec.supportsVision;
      }
      return scanSupportsVision(
        widget.host.settings.aiBaseUrl,
        widget.host.settings.aiModel,
      );
    }
    if (LlmModelRegistry.isGeminiId(widget.host.settings.activeChatModelId)) {
      return true;
    }
    return scanSupportsVision(
      widget.host.settings.aiBaseUrl,
      widget.host.settings.aiModel,
    );
  }

  Future<void> _selectChatModel(ResolvedLlmModel chosen) async {
    widget.host.settings.activeChatModelId = chosen.id;
    if (mounted) setState(() => _error = '');
    unawaited(
      widget.host.llmRouter.onModelSelected(chosen.id).catchError((Object _) {}),
    );
    try {
      await widget.host.settings.save();
    } catch (_) {}
  }

  Future<void> _selectChatThinkingLevel(
    String modelId,
    AiThinkingLevel level, {
    LlmModelSpec? dynamicSpec,
  }) async {
    widget.host.settings.setChatThinkingLevel(
      modelId,
      level,
      dynamicSpec: dynamicSpec,
    );
    if (mounted) setState(() => _error = '');
    try {
      await widget.host.settings.save();
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    _boundFs = widget.host.library.repo.fs;
    _boundRetainChats = widget.host.settings.retainChats;
    widget.host.library.addListener(_onLibraryChanged);
    widget.host.aiChatsRevision.addListener(_onExternalAiChatsSynced);
    unawaited(_refreshCloudKeyFlag());
    unawaited(widget.host.localModels.refresh().catchError((Object _) {}));
    _pinNote = widget.host.session.pinNote;
    _pinnedNoteTitle = widget.host.session.title;
    if (_pinNote) _useContext = true;
    unawaited(_restoreChat());
    final initialScan = widget.host.scanDraft;
    widget.host.scanDraft = null;
    if (initialScan != null) {
      _imageDrafts.add(initialScan);
      _input.text = initialScan.image != null
          ? "Please analyze the content of this image."
          : "Please answer using the recognized text.";
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _input.text = uiLabel(context, _input.text);
        unawaited(_prepareImage());
      });
    }
  }

  @override
  void didUpdateWidget(covariant AiPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.host.library, widget.host.library)) {
      oldWidget.host.library.removeListener(_onLibraryChanged);
      widget.host.library.addListener(_onLibraryChanged);
    }
    if (!identical(oldWidget.host, widget.host)) {
      oldWidget.host.aiChatsRevision.removeListener(_onExternalAiChatsSynced);
      widget.host.aiChatsRevision.addListener(_onExternalAiChatsSynced);
    }
    unawaited(_refreshCloudKeyFlag());
    _onLibraryChanged();
  }

  void _onExternalAiChatsSynced() {
    if (!mounted || _busySending) return;
    unawaited(_restoreChat());
  }

  void _onLibraryChanged() {
    if (!mounted) return;
    final currentFs = widget.host.library.repo.fs;
    final retainChats = widget.host.settings.retainChats;
    if (!identical(_boundFs, currentFs)) {
      _boundFs = currentFs;
      _boundRetainChats = retainChats;
      _restoreToken++;
      _chatSaveTimer?.cancel();
      _client?.stop();
      _client = null;
      setState(() {
        _chatId = null;
        _chatExtra = {};
        _rememberedChatId = null;
        _turns.clear();
        _savedChats = const [];
        _otherScopeChats = const [];
        _skippedChatCount = 0;
        _error = '';
        _restoreFailed = false;
        _pointerExtra = {};
        _pointerWritable = true;
        _restoringChat = true;
        _loadingProjects = true;
        _scope = const LegacyChatScope();
        _project = null;
        _projects = const [];
        _projectError = null;
      });
      unawaited(_restoreChat());
      return;
    }
    if (_restoreFailed &&
        widget.host.library.error == null &&
        !widget.host.library.loading &&
        !_restoringChat) {
      setState(() {
        _restoreFailed = false;
        _error = '';
        _restoringChat = true;
      });
      unawaited(_restoreChat());
      return;
    }
    if (_boundRetainChats != retainChats) {
      _boundRetainChats = retainChats;
      if (retainChats && !_restoringChat) {
        unawaited(_restoreScopeChat());
      }
    }
  }

  @override
  void dispose() {
    widget.host.library.removeListener(_onLibraryChanged);
    widget.host.aiChatsRevision.removeListener(_onExternalAiChatsSynced);
    _pendingConfirm?.resolve(const AgentConfirmDecision.rejected());
    _chatSaveTimer?.cancel();
    _renderTimer?.cancel();
    unawaited(_persistSafely());
    _generation++;
    _client?.stop();
    _inputFocus.dispose();
    _input.dispose();
    _messages.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final hasAnyAttachment =
        _imageDrafts.isNotEmpty || _tempAttachments.isNotEmpty;
    if (_busySending ||
        (_input.text.trim().isEmpty && !hasAnyAttachment) ||
        _preparingImage) {
      return;
    }
    if (_imageDrafts.any((d) => d.image != null && d.imageDataUrl == null)) {
      await _prepareImage();
      if (!mounted ||
          _imageDrafts.any((d) => d.image != null && d.imageDataUrl == null)) {
        return;
      }
    }
    setState(() => _preparingSend = true);
    try {
      await _sendPrepared();
    } finally {
      if (mounted) setState(() => _preparingSend = false);
    }
  }

  Future<void> _sendPrepared() async {
    var text = _input.text.trim();
    if (text.isEmpty &&
        (_imageDrafts.isNotEmpty || _tempAttachments.isNotEmpty)) {
      text = Localizations.localeOf(context).languageCode == 'zh'
          ? '请分析我附带的图片和文件内容。'
          : 'Please analyze the attached images and files.';
    }
    if (text.isEmpty || _streaming) return;
    // Snapshot before any await. A folder switch must not drop this send.
    final mention = parseFolderMention(text, _project?.folders ?? const []);
    if (mention != null) {
      final sameFolder =
          _scope is FolderChatScope &&
          (_scope as FolderChatScope).folderId == mention.folder.id;
      if (!sameFolder) {
        await _switchToFolder(
          mention.folder,
          prefill: mention.rest,
          fromSend: true,
        );
        return;
      }
      text = mention.rest;
      if (text.isEmpty) {
        _input.clear();
        return;
      }
    }
    if (_restoreFailed) {
      setState(
        () => _error = "Chat history could not be read safely. Check the vault or explicitly start a new chat.",
      );
      return;
    }
    if (!widget.host.settings.aiEnabled) {
      setState(() => _error = "AI is disabled in Settings.");
      return;
    }
    String? deepSeekKey;
    String? geminiKey;
    String? openAiKey;
    String? claudeKey;
    try {
      deepSeekKey = await widget.host.secrets.read();
    } catch (_) {
      deepSeekKey = null;
    }
    try {
      geminiKey = await widget.host.secrets.readGeminiKey();
    } catch (_) {
      geminiKey = null;
    }
    try {
      openAiKey = await widget.host.secrets.readOpenAiKey();
    } catch (_) {
      openAiKey = null;
    }
    try {
      claudeKey = await widget.host.secrets.readClaudeKey();
    } catch (_) {
      claudeKey = null;
    }
    if (!mounted) return;
    final hasDeepSeekKey = deepSeekKey != null && deepSeekKey.trim().isNotEmpty;
    final hasGeminiKey = geminiKey != null && geminiKey.trim().isNotEmpty;
    final hasOpenAiKey = openAiKey != null && openAiKey.trim().isNotEmpty;
    final hasClaudeKey = claudeKey != null && claudeKey.trim().isNotEmpty;
    if (hasDeepSeekKey != _hasCloudApiKey ||
        hasGeminiKey != _hasGeminiApiKey ||
        hasOpenAiKey != _hasOpenAiApiKey ||
        hasClaudeKey != _hasClaudeApiKey) {
      setState(() {
        _hasCloudApiKey = hasDeepSeekKey;
        _hasGeminiApiKey = hasGeminiKey;
        _hasOpenAiApiKey = hasOpenAiKey;
        _hasClaudeApiKey = hasClaudeKey;
      });
    }
    final resolvedActive = widget.host.llmRouter.resolveActive(
      preferredId: widget.host.settings.activeChatModelId,
      hasCloudApiKey: hasDeepSeekKey,
      hasGeminiApiKey: hasGeminiKey,
      hasOpenAiApiKey: hasOpenAiKey,
      hasClaudeApiKey: hasClaudeKey,
      cloudModelName: widget.host.settings.aiModel,
      openAiModelName: widget.host.settings.openaiModel,
      claudeModelName: widget.host.settings.claudeModel,
    );
    final vision = _supportsVisionForResolved(resolvedActive);
    if (_turns.any((turn) => turn.hasImages) && !vision) {
      setState(
        () => _error = 'This conversation contains images. Use a vision model or start a new chat.',
      );
      return;
    }
    final draftsSnapshot = List<ScanAiDraft>.of(_imageDrafts);
    var sendImages = false;
    if (draftsSnapshot.any((d) => d.image != null)) {
      sendImages = vision;
      if (!sendImages) {
        for (var i = 0; i < draftsSnapshot.length; i++) {
          final d = draftsSnapshot[i];
          if (d.image != null && d.text.trim().isEmpty) {
            try {
              final saved = await ScanService().saveEdited(d.image!);
              final recognized = await ScanService().recognize(saved);
              draftsSnapshot[i] = ScanAiDraft(
                image: d.image,
                text: recognized.text,
                description: d.description,
                noteTitle: d.noteTitle,
              );
              if (mounted && i < _imageDrafts.length) {
                setState(() => _imageDrafts[i] = draftsSnapshot[i]);
              }
            } catch (error) {
              if (mounted) {
                setState(
                  () => _error =
                      'This model does not declare image support. Text recognition failed: $error',
                );
              }
              return;
            }
          }
        }
      }
    }
    if (draftsSnapshot.isNotEmpty) {
      if (!mounted) return;
      final previewTexts = [
        for (var i = 0; i < draftsSnapshot.length; i++)
          if (draftsSnapshot[i].text.trim().isNotEmpty)
            draftsSnapshot.length > 1
                ? '图 ${i + 1}: ${draftsSnapshot[i].text.trim()}'
                : draftsSnapshot[i].text.trim(),
      ].join('\n\n');
      final noteTitles = {
        for (final d in draftsSnapshot)
          if (d.noteTitle.isNotEmpty) d.noteTitle,
      }.join(' · ');
      final imageCount = draftsSnapshot.where((d) => d.image != null).length;
      final allowed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const UiText("Confirm Scanned Content"),
          content: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 440,
              maxHeight: MediaQuery.sizeOf(context).height * .5,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  UiText(
                    "Send to ${Uri.tryParse(widget.host.settings.aiBaseUrl)?.host ?? 'Current AI Service'} · ${widget.host.settings.aiModel}",
                  ),
                  const SizedBox(height: 12),
                  UiText(
                    imageCount > 1
                        ? '已附带 $imageCount 张图片'
                        : draftsSnapshot.first.description,
                  ),
                  if (noteTitles.isNotEmpty) Text(noteTitles),
                  if (imageCount > 0) ...[
                    const SizedBox(height: 8),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final d in draftsSnapshot)
                            if (d.image != null)
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: Image.memory(
                                    d.image!,
                                    height: 130,
                                    fit: BoxFit.contain,
                                    cacheWidth: 480,
                                  ),
                                ),
                              ),
                        ],
                      ),
                    ),
                  ],
                  if (previewTexts.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    SelectableText(previewTexts),
                  ],
                  const Divider(),
                  Text(text),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const UiText(AppText.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const UiText("Confirm and Send"),
            ),
          ],
        ),
      );
      if (allowed != true || !mounted) return;
    }
    if (resolvedActive == null) {
      setState(
        () => _error = "No API key configured. Your Notes still work offline.",
      );
      return;
    }
    final useLocal = resolvedActive.isLocal;
    final useAgent = resolvedActive.isAgent;
    final useGemini = resolvedActive.isGemini;
    final useOpenAi = resolvedActive.isOpenAiApi;
    final useClaude = resolvedActive.isClaudeApi;
    final activeModelId = resolvedActive.id;
    final activeModelLabel = resolvedActive.label;
    final activeApiKey = (useLocal || useAgent)
        ? ''
        : (useGemini
              ? (geminiKey ?? '').trim()
              : useOpenAi
              ? (openAiKey ?? '').trim()
              : useClaude
              ? (claudeKey ?? '').trim()
              : (deepSeekKey ?? '').trim());
    final activeBaseUrl = useAgent
        ? ''
        : (useGemini
              ? geminiOfficialBaseUrl
              : useOpenAi
              ? widget.host.settings.openaiBaseUrl
              : useClaude
              ? widget.host.settings.claudeBaseUrl
              : widget.host.settings.aiBaseUrl);
    final activeApiModel = (useLocal || useAgent)
        ? activeModelId
        : (useOpenAi
              ? (widget.host.settings.openaiModel.trim().isNotEmpty
                    ? widget.host.settings.openaiModel.trim()
                    : openaiDefaultApiModel)
              : useClaude
              ? (widget.host.settings.claudeModel.trim().isNotEmpty
                    ? widget.host.settings.claudeModel.trim()
                    : claudeDefaultApiModel)
              : (resolvedActive.spec.apiModelId.isNotEmpty
                    ? resolvedActive.spec.apiModelId
                    : widget.host.settings.aiModel));
    final activeThinkingLevel = useLocal
        ? null
        : widget.host.settings.chatThinkingLevelFor(
            activeModelId,
            dynamicSpec: resolvedActive.spec,
          );
    if (_restoringChat) {
      setState(
        () => _error = "Restoring your last chat. Please wait and retry.",
      );
      return;
    }
    var contextText = '';
    final manualImageUrls = <String>[
      if (sendImages)
        for (final d in draftsSnapshot)
          if (d.imageDataUrl != null && d.imageDataUrl!.isNotEmpty)
            d.imageDataUrl!,
    ];
    final pinnedImageUrls = <String>[];
    if (_pinNote) {
      final session = widget.host.session;
      final title = session.title ?? _pinnedNoteTitle ?? '';
      final note = (await session.markdown?.call())?.trim() ?? '';
      final pdfs = RegExp(r'\]\(([^)\s]+\.pdf)\)', caseSensitive: false)
          .allMatches(note)
          .map((match) => Uri.decodeFull(match.group(1)!).split('/').last)
          .toList();
      final images = await session.noteImages?.call() ?? const <Uint8List>[];
      final remainingSlots = math.max(
        0,
        maxAiImageAttachments - manualImageUrls.length,
      );
      if (images.isNotEmpty && vision && remainingSlots > 0) {
        for (final img in images.take(remainingSlots)) {
          try {
            pinnedImageUrls.add((await prepareAiImage(img)).dataUrl);
          } catch (_) {}
        }
      }
      final omittedNoteImages = math.max(
        0,
        images.length - pinnedImageUrls.length,
      );
      contextText = [
        '当前对话来自记录「$title」。请优先围绕这篇记录回答，不要修改原记录。',
        if (note.isNotEmpty) note,
        if (pdfs.isNotEmpty)
          '记录提到 PDF 附件：${pdfs.join('、')}。本次没有解析这些 PDF 的正文。',
        if (images.isNotEmpty && pinnedImageUrls.isEmpty && !vision)
          '这篇记录有图片。当前模型不能直接看图，本次只发送了文字。',
        if (omittedNoteImages > 0 && pinnedImageUrls.isNotEmpty)
          '这篇记录还有 $omittedNoteImages 张图片超出单次 $maxAiImageAttachments 张上限未放入。',
      ].join('\n\n');
    } else if (_useContext) {
      final picked = await _confirmContext();
      if (picked == null) return;
      final session = widget.host.session;
      if (picked == 'selection') {
        contextText = (await session.selection?.call())?.trim() ?? '';
      }
      if (picked == 'note') {
        contextText = (await session.markdown?.call())?.trim() ?? '';
      }
      if (contextText.isEmpty) {
        setState(() => _error = "No reference content is available.");
        return;
      }
    }
    final sentAt = _now();
    _chatExtra['lastActiveAt'] = sentAt.toIso8601String();
    final ocrSections = <String>[
      for (var i = 0; i < draftsSnapshot.length; i++)
        if (draftsSnapshot[i].text.trim().isNotEmpty)
          draftsSnapshot.length > 1
              ? '图 ${i + 1}:\n${draftsSnapshot[i].text.trim()}'
              : draftsSnapshot[i].text.trim(),
    ];
    final question = ocrSections.isNotEmpty
        ? "$text\n\nLocal OCR text (not an image; may contain recognition errors):\n${ocrSections.join('\n\n')}"
        : text;
    if (!mounted) return;
    final refs = _tempRefs.map((ref) => ref.toPrompt()).join('\n\n');
    final tempFilesSnapshot = List<_TempAttachment>.of(_tempAttachments);
    final scanTitles = {
      for (final d in draftsSnapshot)
        if (d.noteTitle.isNotEmpty) d.noteTitle,
    }.join(' · ');
    final sentImages = <String>[
      ...manualImageUrls,
      ...pinnedImageUrls,
    ].take(maxAiImageAttachments).toList();
    final attachmentBlocks = <String>[];
    var attachmentBudget = 30000;
    for (final file in tempFilesSnapshot) {
      if (attachmentBudget <= 0) break;
      final excerpt = file.excerpt.length > attachmentBudget
          ? '${file.excerpt.substring(0, attachmentBudget)}…'
          : file.excerpt;
      attachmentBudget -= excerpt.length;
      attachmentBlocks.add(
        '临时附件「${file.name}」（仅本次对话）：\n$excerpt',
      );
    }
    final content = [
      question,
      if (scanTitles.isNotEmpty) 'Note: $scanTitles',
      if (contextText.isNotEmpty) "Referenced content:\n$contextText",
      if (refs.isNotEmpty) refs,
      ...attachmentBlocks,
    ].join('\n\n');
    _input.clear();
    setState(() {
      _chatId ??= newId();
      _error = '';
      _streaming = true;
      _turns.add(
        _Turn(
          role: 'user',
          content: content,
          imageDataUrls: sentImages,
          extra: {
            'createdAt': sentAt.toIso8601String(),
          },
        ),
      );
      _turns.add(
        _Turn(
          role: 'assistant',
          content: '',
          modelId: activeModelId,
          modelLabel: activeModelLabel,
        ),
      );
      _imageDrafts.clear();
      _tempRefs.clear();
      _tempAttachments.clear();
    });
    _anchorAnswerStart();
    try {
      await _persist();
    } catch (_) {
      if (mounted) {
        setState(() {
          _streaming = false;
          _error = "Message not saved. Check the vault folder and retry.";
        });
      }
      return;
    }
    if (!mounted) return;
    final generation = ++_generation;
    final client = widget.clientFactory?.call() ??
        widget.host.llmRouter.createClientFor(
          activeModelId,
          thinkingLevel: activeThinkingLevel,
          dynamicSpec: resolvedActive.spec,
        );
    _client = client;
    final assistant = _turns.last;
    final usageBase = activeBaseUrl;
    final usageModel = activeApiModel;
    if (!useLocal && !useAgent) {
      assistant.extra['aiUsage'] = const AiUsage(missing: 1).toJson();
    } else {
      assistant.extra.remove('aiUsage');
    }
    final currentProject = _project;
    final projectMaterialsContext = currentProject != null
        ? await _store.readProjectMaterialsContext(currentProject)
        : '';
    if (!mounted) return;
    final toolsOn =
        !useLocal &&
        !useAgent &&
        !useClaude &&
        !(currentProject?.sourceOnly == true) &&
        widget.host.settings.aiAgentTools;
    final tools = toolsOn
        ? agentToolDefinitions(phone: _phone.isSupported)
        : null;
    final executor = AgentToolExecutor(
      library: widget.host.library,
      focus: () => widget.host.focus,
      phone: _phone,
      confirm: (request) => _requestConfirmation(request, generation),
      now: () => (widget.clock?.call() ?? DateTime.now()).toLocal(),
    );
    final apiMessages = <AiMessage>[
      for (final turn in _turns)
        if (turn != assistant)
          AiMessage(
            role: turn.role,
            content: _apiContent(turn),
            imageDataUrls: useLocal ? const [] : turn.imageDataUrls,
          ),
    ];
    Map<String, dynamic>? usageTotal;
    var usageMissing = false;
    final maxRounds = (useLocal || useAgent || useClaude)
        ? 1
        : maxAgentToolRounds;
    try {
      for (var round = 0; round < maxRounds; round++) {
        final calls = ToolCallAccumulator();
        final roundText = StringBuffer();
        String? roundThoughtSignature;
        Map<String, dynamic>? roundUsage;
        await client.streamWithTools(
          baseUrl: activeBaseUrl,
          apiKey: activeApiKey,
          model: activeApiModel,
          systemPrompt: _systemPrompt(
            projectMaterials: projectMaterialsContext,
          ),
          messages: apiMessages,
          // The final round is text-only so the model always answers.
          tools: round < maxRounds - 1 ? tools : null,
          onDelta: (delta) {
            if (generation != _generation || !mounted) return;
            if (delta.usage != null) roundUsage = delta.usage;
            if (delta.thoughtSignature != null &&
                delta.thoughtSignature!.isNotEmpty) {
              roundThoughtSignature = delta.thoughtSignature;
            }
            if (delta.toolCalls.isNotEmpty) calls.addAll(delta.toolCalls);
            if (delta.done) return;
            assistant.content += delta.content;
            roundText.write(delta.content);
            assistant.reasoning += delta.reasoning;
            // Coalesce tokens: ~24fps smooth streaming cadence on 120Hz-185Hz
            // screens without per-token Markdown layout thrash.
            _renderTimer ??= Timer(const Duration(milliseconds: 42), () {
              _renderTimer = null;
              if (!mounted || generation != _generation) return;
              // New tokens extend the answer downward. Do not move the viewport.
              setState(() {});
            });
            _chatSaveTimer?.cancel();
            _chatSaveTimer = Timer(const Duration(seconds: 1), _persistSafely);
          },
        );
        if (!useLocal) {
          if (roundUsage == null) usageMissing = true;
          usageTotal = _sumUsage(usageTotal, roundUsage);
          assistant.extra['aiUsage'] = usageMissing && usageTotal == null
              ? const AiUsage(missing: 1).toJson()
              : AiUsage.request(
                  counts: usageTotal,
                  baseUrl: usageBase,
                  model: usageModel,
                ).toJson();
        }
        _bubbleCache.remove(assistant.id);
        if (generation != _generation || !mounted) break;
        final requested = calls.build();
        if (requested.isEmpty) break;
        apiMessages.add(
          AiMessage(
            role: 'assistant',
            content: roundText.toString(),
            toolCalls: requested,
            thoughtSignature: roundThoughtSignature,
          ),
        );
        for (final call in requested) {
          _bubbleCache.remove(assistant.id);
          if (mounted) setState(() => _agentStatus = call.name);
          final result = await executor.run(call);
          final actions = assistant.extra['agentActions'] is List
              ? List<dynamic>.of(assistant.extra['agentActions'] as List)
              : <dynamic>[];
          actions.add(result.toCard());
          assistant.extra['agentActions'] = actions;
          _bubbleCache.remove(assistant.id);
          apiMessages.add(
            AiMessage(
              role: 'tool',
              toolCallId: call.id,
              toolName: call.name,
              content: result.toolContent,
            ),
          );
          if (mounted) setState(() {});
          unawaited(_persistSafely());
        }
        if (mounted) {
          _bubbleCache.remove(assistant.id);
          setState(() => _agentStatus = '');
        }
        if (generation != _generation || !mounted) break;
        if (assistant.content.trim().isNotEmpty &&
            !assistant.content.endsWith('\n\n')) {
          assistant.content = '${assistant.content.trimRight()}\n\n';
        }
      }
      assistant.content = assistant.content.trimRight();
    } catch (error) {
      if (generation == _generation && mounted) {
        final message = publicAiFailure(error, apiKey: activeApiKey);
        setState(
          () => _error = message
              .replaceFirst('Bad state: ', '')
              .replaceFirst('StateError: ', ''),
        );
        if (draftsSnapshot.isNotEmpty && _imageDrafts.isEmpty) {
          setState(() => _imageDrafts.addAll(draftsSnapshot));
          _input.text = text;
        }
        if (tempFilesSnapshot.isNotEmpty && _tempAttachments.isEmpty) {
          setState(() => _tempAttachments.addAll(tempFilesSnapshot));
        }
      }
    } finally {
      _renderTimer?.cancel();
      _renderTimer = null;
      client.close();
      if (generation == _generation && mounted) {
        _bubbleCache.remove(assistant.id);
        setState(() {
          _streaming = false;
          _agentStatus = '';
        });
        await _persistSafely();
        _maybeRefreshActiveAgentQuota(resolvedActive);
      }
    }
  }

  void _stop() {
    _pendingConfirm?.resolve(const AgentConfirmDecision.rejected());
    _renderTimer?.cancel();
    _renderTimer = null;
    _generation++;
    _client?.stop();
    if (_turns.isNotEmpty) _bubbleCache.remove(_turns.last.id);
    setState(() {
      _streaming = false;
      _agentStatus = '';
    });
    unawaited(_persistSafely());
  }

  Future<AgentConfirmDecision> _requestConfirmation(
    AgentConfirmRequest request,
    int generation,
  ) async {
    if (!mounted || generation != _generation) {
      return const AgentConfirmDecision.rejected();
    }
    _pendingConfirm?.resolve(const AgentConfirmDecision.rejected());
    final pending = _PendingConfirm(request);
    setState(() => _pendingConfirm = pending);
    void reveal() {
      if (!mounted || !_messages.hasClients) return;
      if (!identical(_pendingConfirm, pending)) return;
      _messages.animateTo(
        _messages.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    }

    // Twice: the card's height is only final after its first layout.
    WidgetsBinding.instance.addPostFrameCallback((_) => reveal());
    Timer(const Duration(milliseconds: 320), reveal);
    try {
      return await pending.completer.future;
    } finally {
      if (mounted && identical(_pendingConfirm, pending)) {
        setState(() => _pendingConfirm = null);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) => pending.text.dispose());
    }
  }

  /// Older assistant turns only carry their visible text to later requests;
  /// executed actions are summarized so the model knows what already happened.
  String _apiContent(_Turn turn) {
    final actions = turn.extra['agentActions'];
    if (turn.role != 'assistant' || actions is! List || actions.isEmpty) {
      return turn.content;
    }
    final summary = actions
        .whereType<Map>()
        .map((a) => '${a['title'] ?? ''}（${a['status'] ?? ''}）')
        .join('；');
    return '${turn.content}\n\n[本轮已执行的操作：$summary]'.trim();
  }

  Future<bool> _persistSafely() async {
    try {
      await _persist();
      return true;
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = "Chat not saved. Check vault permissions or save the response manually.",
        );
      }
      return false;
    }
  }

  Future<String?> _confirmContext() {
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const UiText("Send Reference"),
        content: const UiText(
          "Only your confirmed Note or selected text is sent, not the whole vault. API usage is charged by your provider.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const UiText(AppText.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'selection'),
            child: const UiText("Selected Text"),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'note'),
            child: const UiText("Current Note"),
          ),
        ],
      ),
    );
  }

  Future<void> _persist() async {
    if (!widget.host.settings.retainChats ||
        _chatId == null ||
        _turns.isEmpty) {
      return;
    }
    final firstUser =
        _turns
            .where((turn) => turn.role == 'user')
            .map((turn) => turn.content)
            .firstOrNull ??
        '';
    final repo = widget.host.library.repo;
    final id = _chatId!;
    final scope = _scope;
    final snapshot = <String, dynamic>{
      ..._chatExtra,
      'id': _chatId,
      'title':
          _chatExtra['title'] is String &&
              (_chatExtra['title'] as String).trim().isNotEmpty
          ? _chatExtra['title']
          : chatTitle(firstUser),
      'updated': _now().toIso8601String(),
      'messages': _turns
          .where(
            (turn) =>
                turn.content.isNotEmpty ||
                turn.reasoning.isNotEmpty ||
                turn.extra['agentActions'] is List ||
                turn.role == 'user',
          )
          .map((turn) => turn.toJson())
          .toList(),
    };
    final pointerExtra = Map<String, dynamic>.from(_pointerExtra)
      ..remove('newChat');
    final pointerWritable = _pointerWritable;
    final previous = widget.host.chatWriteQueue;
    final next = () async {
      try {
        await previous;
      } catch (_) {
        /* retry with this complete snapshot */
      }
      await saveScopedChat(repo, scope, snapshot);
      if (pointerWritable) {
        await writeChatPointer(repo, scope, id, pointerExtra);
      }
    }();
    widget.host.chatWriteQueue = next;
    await next;
    if (mounted && _scope == scope && _chatId == id) {
      _pointerExtra = pointerExtra;
    }
    if (_rememberedChatId != id) {
      _rememberedChatId = id;
      unawaited(_rememberChat(id));
    }
    if (mounted && _scope == scope && widget.host.settings.retainChats) {
      final messages = snapshot['messages'];
      if (messages is List && messages.isNotEmpty) {
        setState(() {
          _savedChats = [
            snapshot,
            ..._savedChats.where((c) => '${c['id']}' != id),
          ];
        });
      }
    }
  }

  bool _hasMessages(Map<String, dynamic> chat) =>
      chat['id'] is String &&
      chat['messages'] is List &&
      (chat['messages'] as List).isNotEmpty;

  String _scopeBadgeLabel(BuildContext context, ChatScope scope) {
    if (scope is LegacyChatScope) {
      return uiLabel(context, AppText.generalChat);
    }
    if (scope is ProjectChatScope) {
      final project = _projects
          .where((p) => p.id == scope.projectId)
          .firstOrNull;
      return project?.title ?? scope.projectId;
    }
    if (scope is FolderChatScope) {
      final project = _projects
          .where((p) => p.id == scope.projectId)
          .firstOrNull;
      final folder = project?.folder(scope.folderId);
      if (project != null && folder != null) {
        return '${project.title} · ${folder.title}';
      }
      if (folder != null) return folder.title;
      return '${project?.title ?? scope.projectId} · ${scope.folderId}';
    }
    return uiLabel(context, AppText.generalChat);
  }

  Future<void> _openScopedChatEntry(ScopedChatEntry entry) async {
    if (entry.scope == _scope) {
      if (!entry.fromConflictCopy) {
        await _openSavedChat(entry.chat);
        return;
      }
      if (_busySending || entry.id == _chatId) return;
      setState(() => _changingConversation = true);
      try {
        await _persist();
        if (!mounted) return;
        setState(() {
          _selectChat(entry.chat);
          _restoreFailed = false;
          _error = '';
          _rememberedChatId = entry.id;
        });
        if (widget.host.settings.retainChats && _pointerWritable) {
          final repo = widget.host.library.repo;
          final scope = _scope;
          final pointerExtra = Map<String, dynamic>.from(_pointerExtra)
            ..remove('newChat');
          final previous = widget.host.chatWriteQueue;
          final next = () async {
            try {
              await previous;
            } catch (_) {}
            await writeChatPointer(repo, scope, entry.id, pointerExtra);
          }();
          widget.host.chatWriteQueue = next;
          await next;
        }
      } catch (error) {
        if (mounted) {
          setState(
            () => _error =
                'Unable to open this chat: $error. Original messages are retained.',
          );
        }
      } finally {
        if (mounted) {
          setState(() => _changingConversation = false);
          _syncHeaderState();
        }
      }
      return;
    }
    if (_busySending) return;
    setState(() => _changingConversation = true);
    try {
      _chatSaveTimer?.cancel();
      await _persist();
      if (!mounted) return;

      Project? targetProject;
      final targetScope = entry.scope;
      if (targetScope is ProjectChatScope) {
        targetProject = _projects
            .where((p) => p.id == targetScope.projectId)
            .firstOrNull;
        if (targetProject == null) {
          try {
            targetProject = await _store.readProject(targetScope.projectId);
          } catch (_) {
            targetProject = null;
          }
        }
      } else if (targetScope is FolderChatScope) {
        targetProject = _projects
            .where((p) => p.id == targetScope.projectId)
            .firstOrNull;
        if (targetProject == null) {
          try {
            targetProject = await _store.readProject(targetScope.projectId);
          } catch (_) {
            targetProject = null;
          }
        }
      }
      if (!mounted) return;

      final repo = widget.host.library.repo;
      final pointer = await readChatPointer(repo, targetScope);
      final currentLoaded = await loadScopedChatsResilient(repo, targetScope);
      ResilientChatLoadResult? allLoaded;
      try {
        allLoaded = await loadAllVaultChatsResilient(repo);
      } catch (_) {
        allLoaded = null;
      }
      if (!mounted || !identical(repo, widget.host.library.repo)) return;

      final nextSaved = currentLoaded.chats.where(_hasMessages).toList();
      final nextOther = (allLoaded?.entries ?? const <ScopedChatEntry>[])
          .where((e) => e.scope != targetScope && _hasMessages(e.chat))
          .toList();
      final pointerExtra = Map<String, dynamic>.from(pointer.extra)
        ..remove('newChat');

      setState(() {
        _scope = targetScope;
        _project = targetProject;
        _restoreFailed = false;
        _error = '';
        _tempRefs.clear();
        _tempAttachments.clear();
        _imageDrafts.clear();
        _pointerWritable = pointer.writable;
        _pointerExtra = pointerExtra;
        _savedChats = nextSaved;
        _skippedChatCount = currentLoaded.skippedCount;
        _otherScopeChats = nextOther;
        _selectChat(entry.chat);
        _rememberedChatId = entry.id;
      });

      if (!entry.fromConflictCopy &&
          widget.host.settings.retainChats &&
          pointer.writable) {
        final previous = widget.host.chatWriteQueue;
        final next = () async {
          try {
            await previous;
          } catch (_) {}
          await writeChatPointer(repo, targetScope, entry.id, pointerExtra);
        }();
        widget.host.chatWriteQueue = next;
        await next;
      }
      if (targetScope is LegacyChatScope || targetProject != null) {
        try {
          await _store.writeUiState(
            projectId: targetProject?.id,
            folderId: targetScope is FolderChatScope
                ? targetScope.folderId
                : null,
          );
        } catch (_) {}
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error =
              'Unable to open this chat: $error. Original messages are retained.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _changingConversation = false);
        _syncHeaderState();
      }
    }
  }

  Future<void> _openSavedChat(Map<String, dynamic> chat) async {
    if (_busySending || '${chat['id']}' == _chatId) return;
    setState(() => _changingConversation = true);
    try {
      await _persist();
      if (!mounted) return;
      setState(() {
        _selectChat(chat);
        _restoreFailed = false;
      });
      await _persistSafely();
    } catch (error) {
      if (mounted) {
        setState(
          () => _error =
              'Unable to open this chat: $error. Original messages are retained.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _changingConversation = false);
        _syncHeaderState();
      }
    }
  }

  Future<void> _rememberChat(String id) async {
    final project = _project;
    if (project == null) return;
    try {
      final scope = _scope;
      if (scope is FolderChatScope) {
        final updated = await _store.rememberFolderChat(
          scope.projectId,
          scope.folderId,
          id,
        );
        if (mounted) setState(() => _project = updated);
      } else if (scope is ProjectChatScope) {
        await _store.rememberProjectChat(scope.projectId, id);
      }
    } catch (_) {
      /* pointer is still written; project metadata can heal later */
    }
  }

  void _selectChat(Map<String, dynamic> chat) {
    final messages = chat['messages'];
    _chatId = '${chat['id']}';
    _chatExtra = Map<String, dynamic>.from(chat);
    _turns
      ..clear()
      ..addAll(
        messages is List
            ? messages.whereType<Map>().map((item) {
                final data = Map<String, dynamic>.from(item);
                return _Turn(
                  role: '${data['role']}',
                  content: '${data['content'] ?? ''}',
                  reasoning: '${data['reasoning'] ?? ''}',
                  modelId: data['modelId'] is String
                      ? data['modelId'] as String
                      : null,
                  modelLabel: data['modelLabel'] is String
                      ? data['modelLabel'] as String
                      : null,
                  id: data['id'] as String?,
                  extra: data,
                );
              })
            : const [],
      );
  }

  bool _isVisibleProject(Project project) =>
      !project.builtin && project.id != ProjectStore.defaultProjectId;

  Future<void> _restoreChat() async {
    final token = ++_restoreToken;
    final repo = widget.host.library.repo;
    bool alive() =>
        mounted &&
        token == _restoreToken &&
        identical(repo, widget.host.library.repo);
    try {
      try {
        await widget.host.chatWriteQueue;
      } catch (_) {
        /* retain readable history */
      }
      if (!alive()) return;
      final store = _store;
      try {
        final list = await store.listProjects(enabledOnly: true);
        if (!alive()) return;
        _projects = list.projects.where(_isVisibleProject).toList();
        _projectError = list.errors.firstOrNull;
        final uiState = await store.readUiState();
        if (!alive()) return;
        final start = resolveStartScope(_projects, uiState);
        _scope = start.scope;
        _project = start.project;
      } catch (error) {
        if (!alive()) return;
        _projects = const [];
        _projectError = '$error';
        _scope = const LegacyChatScope();
        _project = null;
      }
      await _restoreScopeChat(token: token);
    } catch (_) {
      if (!alive()) return;
      _restoreFailed = true;
      _pointerWritable = false;
      setState(
        () => _error = "Unable to read chat history. Check vault permissions.",
      );
    } finally {
      if (alive()) {
        setState(() {
          _restoringChat = false;
          _loadingProjects = false;
        });
      }
    }
  }

  Future<void> _restoreScopeChat({int? token}) async {
    final repo = widget.host.library.repo;
    final scope = _scope;
    bool alive() =>
        mounted &&
        (token == null || token == _restoreToken) &&
        identical(repo, widget.host.library.repo);
    final allTask = loadAllVaultChatsResilient(
      repo,
    ).then<ResilientChatLoadResult?>((value) => value, onError: (_, _) => null);
    if (!widget.host.settings.retainChats) {
      final allRes = await allTask;
      if (!alive()) return;
      if (allRes != null) {
        setState(() {
          _otherScopeChats = allRes.entries
              .where((e) => e.scope != scope && _hasMessages(e.chat))
              .toList();
        });
      }
      return;
    }
    final pointer = await readChatPointer(repo, scope);
    if (!alive()) return;
    final loaded = await loadScopedChatsResilient(repo, scope);
    if (!alive()) return;
    final allRes = await allTask;
    if (!alive()) return;
    _pointerWritable = pointer.writable;
    _pointerExtra = pointer.extra;
    final eligible = loaded.chats.where(_hasMessages).toList();
    _savedChats = eligible;
    _skippedChatCount = loaded.skippedCount;
    if (allRes != null) {
      _otherScopeChats = allRes.entries
          .where((e) => e.scope != scope && _hasMessages(e.chat))
          .toList();
    }
    _restoreFailed = false;
    if (pointer.extra['newChat'] == true) {
      if (mounted) setState(() {});
      return;
    }
    if (eligible.isEmpty) {
      if (mounted) setState(() {});
      return;
    }
    final chosen =
        eligible.where((c) => c['id'] == pointer.id).firstOrNull ??
        eligible.first;
    _rememberedChatId = '${chosen['id']}';
    setState(() => _selectChat(chosen));
  }

  Future<bool> _switchScope(
    ChatScope scope,
    Project? project, {
    bool allowPreparingSend = false,
  }) async {
    if (_changingConversation ||
        _restoringChat ||
        _streaming ||
        (_preparingSend && !allowPreparingSend)) {
      setState(
        () => _error =
            'Wait for the current chat operation before switching textbooks.',
      );
      return false;
    }
    setState(() => _changingConversation = true);
    var switched = false;
    try {
      _chatSaveTimer?.cancel();
      await _persist();
      if (!mounted) return false;
      setState(() {
        _scope = scope;
        _project = project;
        _chatId = null;
        _chatExtra = {};
        _turns.clear();
        _error = '';
        _restoreFailed = false;
        _pointerExtra = {};
        _pointerWritable = true;
        _rememberedChatId = null;
        _tempRefs.clear();
        _tempAttachments.clear();
        _imageDrafts.clear();
        _restoringChat = true;
      });
      switched = true;
      await _restoreScopeChat();
      await _store.writeUiState(
        projectId: project?.id,
        folderId: scope is FolderChatScope ? scope.folderId : null,
      );
      return true;
    } catch (error) {
      if (mounted) {
        setState(() {
          _error =
              'Unable to switch chats: $error. Original histories are retained.';
          if (switched) _restoreFailed = true;
        });
      }
      return false;
    } finally {
      if (mounted) {
        setState(() {
          _changingConversation = false;
          _restoringChat = false;
        });
      }
    }
  }

  Future<void> _switchProject(Project? project) async {
    final scope = project == null
        ? const LegacyChatScope()
        : ProjectChatScope(project.id);
    await _switchScope(scope, project);
  }

  Future<void> _switchToFolder(
    ProjectFolder folder, {
    String? prefill,
    bool fromSend = false,
  }) async {
    final project = _project;
    if (project == null) return;
    final scope = FolderChatScope(project.id, folder.id);
    if (_scope == scope) {
      if (prefill != null) {
        _input.text = prefill;
        _input.selection = TextSelection.collapsed(offset: prefill.length);
      }
      return;
    }
    final switched = await _switchScope(
      scope,
      project,
      allowPreparingSend: fromSend,
    );
    if (!switched) return;
    if (!mounted) return;
    if (prefill != null) {
      _input.text = prefill;
      _input.selection = TextSelection.collapsed(offset: prefill.length);
    }
  }

  Future<void> _newChat() async {
    if (_busySending) return;
    setState(() => _changingConversation = true);
    try {
      await _persist();
      if (!mounted) return;
      setState(() {
        _chatId = null;
        _restoreFailed = false;
        _chatExtra = {};
        _rememberedChatId = null;
        _turns.clear();
        _error = '';
        _pointerExtra = {..._pointerExtra, 'newChat': true};
      });
      if (widget.host.settings.retainChats && _pointerWritable) {
        final scope = _scope;
        final extra = Map<String, dynamic>.from(_pointerExtra);
        final previous = widget.host.chatWriteQueue;
        final next = () async {
          try {
            await previous;
          } catch (_) {}
          await writeNewChatPointer(widget.host.library.repo, scope, extra);
        }();
        widget.host.chatWriteQueue = next;
        await next;
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error =
              'Unable to start a new chat: $error. Previous chats are retained.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _changingConversation = false);
        _syncHeaderState();
      }
    }
  }

  Future<void> _deleteChat() async {
    final id = _chatId;
    if (id == null || !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const UiText("Delete This Chat?"),
        content: const UiText("The chat will be moved to the vault's Trash."),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const UiText(AppText.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const UiText(AppText.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      _chatSaveTimer?.cancel();
      await widget.host.chatWriteQueue;
      await deleteScopedChat(widget.host.library.repo, _scope, id);
      if (mounted) {
        setState(() {
          _chatId = null;
          _chatExtra = {};
          _rememberedChatId = null;
          _turns.clear();
          _error = '';
          _savedChats = _savedChats.where((c) => '${c['id']}' != id).toList();
        });
      }
      final project = _project;
      final scope = _scope;
      if (project != null) {
        try {
          if (scope is FolderChatScope) {
            await _store.rememberFolderChat(
              scope.projectId,
              scope.folderId,
              null,
            );
          } else if (scope is ProjectChatScope) {
            await _store.rememberProjectChat(scope.projectId, null);
          }
        } catch (_) {
          /* the chat is already archived; metadata can be repaired later */
        }
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = "Deletion failed. The original chat is retained.",
        );
      }
    }
  }

  String _chatWhen(Map<String, dynamic> chat) {
    final time = DateTime.tryParse('${chat['updated']}');
    return time == null
        ? uiLabel(context, 'Local Chat')
        : formatWhen(
            time,
            chinese: Localizations.localeOf(context).languageCode == 'zh',
          );
  }

  Future<void> _history() async {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    try {
      await widget.host.chatWriteQueue;
    } catch (_) {
      /* read latest files on disk */
    }
    if (!mounted) return;
    final repo = widget.host.library.repo;
    final scope = _scope;
    ResilientChatLoadResult? currentLoaded;
    ResilientChatLoadResult? allLoaded;
    Object? loadError;
    try {
      currentLoaded = await loadScopedChatsResilient(repo, scope);
    } catch (error) {
      loadError = error;
    }
    try {
      allLoaded = await loadAllVaultChatsResilient(repo);
    } catch (error) {
      loadError ??= error;
    }
    if (!mounted) return;

    final currentEntries = (currentLoaded?.entries ?? const <ScopedChatEntry>[])
        .where((e) => _hasMessages(e.chat))
        .toList();
    final otherEntries = (allLoaded?.entries ?? const <ScopedChatEntry>[])
        .where((e) => e.scope != scope && _hasMessages(e.chat))
        .toList();
    final totalSkipped = math.max(
      currentLoaded?.skippedCount ?? 0,
      allLoaded?.skippedCount ?? 0,
    );

    setState(() {
      if (currentLoaded != null) {
        _savedChats = [for (final entry in currentEntries) entry.chat];
        _skippedChatCount = currentLoaded.skippedCount;
      }
      if (allLoaded != null) {
        _otherScopeChats = otherEntries;
      }
      if (loadError != null && currentEntries.isEmpty && otherEntries.isEmpty) {
        _error = chinese
            ? '部分历史对话读取失败，原文件已保留：$loadError'
            : 'Some chat histories could not be read safely. Original files are retained.';
      }
    });

    final combined = <ScopedChatEntry>[...currentEntries, ...otherEntries];
    final String subtitle;
    if (loadError != null && combined.isEmpty) {
      subtitle = chinese
          ? '无法读取历史对话（原文件已保留）：$loadError'
          : 'Unable to read chat history (originals retained): $loadError';
    } else if (combined.isEmpty) {
      subtitle = 'No saved chats yet';
    } else if (totalSkipped > 0) {
      subtitle = chinese
          ? '已跳过 $totalSkipped 个异常或新版本文件（原文件已保留）'
          : 'Skipped $totalSkipped unreadable or newer file(s); originals retained';
    } else {
      subtitle = 'Choose a chat to view or continue';
    }

    final picked = await showRecordingActions<ScopedChatEntry>(
      context,
      title: _scope is FolderChatScope
          ? "Textbook Chat History"
          : AppText.chatHistory,
      subtitle: subtitle,
      actions: [
        for (final entry in combined)
          RecordingAction(
            entry,
            Icons.chat_bubble_outline_rounded,
            _displayChatTitle(context, entry.chat),
            description: entry.scope == _scope
                ? _chatWhen(entry.chat)
                : '${_chatWhen(entry.chat)} · ${_scopeBadgeLabel(context, entry.scope)}',
          ),
      ],
      localizeTitle: true,
      localizeSubtitle: combined.isEmpty && loadError == null,
    );
    if (picked == null || _busySending || !mounted) return;
    await _openScopedChatEntry(picked);
  }

  String _displayChatTitle(BuildContext context, Map<String, dynamic> chat) {
    final raw = '${chat['title'] ?? ''}'.trim();
    if (raw.isEmpty || raw == AppText.chat) {
      return uiLabel(context, AppText.chat);
    }
    return raw;
  }

  String get _currentTitle {
    final saved = _chatExtra['title'];
    if (saved is String && saved.trim().isNotEmpty) return saved.trim();
    final firstUser =
        _turns
            .where((turn) => turn.role == 'user')
            .map((turn) => turn.content)
            .firstOrNull ??
        '';
    return chatTitle(firstUser);
  }

  Future<void> _renameChat() async {
    final title = await showDialog<String>(
      context: context,
      builder: (_) => _TextPromptDialog(
        title: AppText.renameChat,
        initialText: _currentTitle,
        maxLength: 60,
        labelText: "Chat Name",
        confirmLabel: AppText.save,
      ),
    );
    if (!mounted || title == null || title.isEmpty) return;
    final id = _chatId;
    if (id == null) {
      setState(() => _chatExtra = {..._chatExtra, 'title': title});
      return;
    }
    try {
      _chatSaveTimer?.cancel();
      final repo = widget.host.library.repo;
      final scope = _scope;
      final previous = widget.host.chatWriteQueue;
      final next = () async {
        try {
          await previous;
        } catch (_) {
          /* serialize rename after any earlier write */
        }
        await renameScopedChat(repo, scope, id, title);
      }();
      widget.host.chatWriteQueue = next;
      await next;
      if (!mounted || !identical(repo, widget.host.library.repo)) return;
      if (_scope == scope) {
        setState(() {
          if (_chatId == id) {
            _chatExtra = {..._chatExtra, 'title': title};
          }
          _savedChats = [
            for (final c in _savedChats)
              if ('${c['id']}' == id) {...c, 'title': title} else c,
          ];
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = "Rename failed. The original chat is unchanged.",
        );
      }
    }
  }

  Future<void> _showProgress() async {
    final project = _project;
    if (project == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: UiText(
            "General Chat has no textbook progress. Choose or create a project first.",
          ),
        ),
      );
      return;
    }
    final scope = _scope;
    final folder = scope is FolderChatScope
        ? project.folder(scope.folderId)
        : null;
    final progress = await loadFolderProgress(
      widget.host.library.repo,
      scope,
      folderDirectory: scope is FolderChatScope
          ? await _store.folderDirectory(scope.projectId, scope.folderId)
          : null,
    );
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: UiText(
          folder == null
              ? "Project Progress · ${project.title}"
              : "Textbook Progress · ${folder.title}",
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                progress.chats == 0 && progress.tests == 0
                    ? uiLabel(context, progress.summary)
                    : [
                        uiLabel(context, 'Chats: ${progress.chats}'),
                        uiLabel(context, 'Messages: ${progress.messages}'),
                        if (progress.tests > 0)
                          uiLabel(context, 'Assessments: ${progress.tests}'),
                        progress.hasAnalytics && progress.masteryTotal > 0
                            ? uiLabel(
                                context,
                                'Assessed knowledge points: ${progress.masteryTotal}',
                              )
                            : uiLabel(
                                context,
                                'Learning analysis not generated',
                              ),
                      ].join(' · '),
              ),
              const SizedBox(height: 12),
              if (progress.masteryTotal > 0)
                UiText(
                  "Mastery: ${FolderProgress.masteryLabels.map((label) => '${uiLabel(context, label)} ${progress.mastery[label] ?? 0}').join(' · ')}",
                ),
              for (final item in progress.limitations)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '· ${uiLabel(context, item)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              const SizedBox(height: 12),
              UiText(
                "Progress uses actual chats, tests and your confirmations. Reading time is not evidence of mastery.",
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const UiText(AppText.close),
          ),
        ],
      ),
    );
  }

  String _localizedScopeTitle(BuildContext context) {
    final scope = _scope;
    if (scope is FolderChatScope) {
      final folder = _project?.folder(scope.folderId);
      return folder != null ? folder.title : uiLabel(context, AppText.textbook);
    }
    if (scope is ProjectChatScope) {
      return uiLabel(context, AppText.allTextbooks);
    }
    return uiLabel(context, AppText.generalChat);
  }

  String _systemPrompt({String projectMaterials = ''}) {
    final project = _project;
    final agent =
        widget.host.settings.aiAgentTools && !(project?.sourceOnly == true)
        ? agentSystemPrompt(
            widget.clock?.call() ?? DateTime.now(),
            phone: _phone.isSupported,
          )
        : '';
    final base = buildSystemPrompt(
      style: widget.host.settings.aiStyle,
      custom: widget.host.settings.aiCustomPrompt,
    ) + agent;
    if (project == null) return base;

    final buf = StringBuffer(base);
    final scope = _scope;
    final legacyFolder = scope is FolderChatScope
        ? project.folder(scope.folderId)
        : null;
    if (legacyFolder != null) {
      buf.writeln(
        '\n\n你正在项目「${project.title}」的「${legacyFolder.title}」中与用户对话。',
      );
    } else {
      buf.writeln('\n\n你正在项目「${project.title}」中与用户对话。');
    }
    if (project.instructions.trim().isNotEmpty) {
      buf.writeln('项目自定义指令：\n${project.instructions.trim()}');
    }
    if (project.sourceOnly) {
      buf.writeln(
        '【回答范围：仅根据项目资料】请严格只依据下方项目资料与本次对话附带内容作答，不要混入外部通用记忆或臆测；若资料中未提及，请直接如实说明。',
      );
    } else {
      buf.writeln(
        '【回答范围：项目资料 + 通用记忆】请优先参考下方项目资料，同时可结合你的通用知识与记忆提供完整、自然的解答。',
      );
    }
    if (projectMaterials.trim().isNotEmpty) {
      buf.writeln('\n--- 项目资料开始 ---\n$projectMaterials\n--- 项目资料结束 ---');
    } else if (project.sourceOnly) {
      buf.writeln('（当前项目尚未导入任何资料，请礼貌提示用户先导入项目资料。）');
    }
    return buf.toString();
  }

  Future<void> _chooseProject() async {
    final actions = <RecordingAction<String>>[
      const RecordingAction(
        'legacy',
        Icons.chat_bubble_outline_rounded,
        AppText.generalChat,
        description: AppText.noProject,
        localizeTitle: true,
        localizeDescription: true,
      ),
      for (final project in _projects)
        RecordingAction(
          'project:${project.id}',
          Icons.folder_special_outlined,
          project.title,
          description: project.builtin
              ? "Built-in · Learning Analysis"
              : "Textbook folders: ${project.folders.length}",
        ),
      const RecordingAction(
        'new',
        Icons.create_new_folder_outlined,
        AppText.newProject,
        localizeTitle: true,
      ),
      const RecordingAction(
        'manage',
        Icons.tune_rounded,
        AppText.manageProjects,
        localizeTitle: true,
      ),
    ];
    final choice = await showRecordingActions<String>(
      context,
      title: "Choose Project",
      subtitle:
          "Each project keeps its own resources, chats and learning records",
      actions: actions,
      localizeTitle: true,
      localizeSubtitle: true,
    );
    if (choice == null || !mounted) return;
    if (choice == 'legacy') {
      await _switchProject(null);
      return;
    }
    if (choice == 'new') {
      await _createProject();
      return;
    }
    if (choice == 'manage') {
      await _manageProjects();
      return;
    }
    final project = _projects
        .where((p) => 'project:${p.id}' == choice)
        .firstOrNull;
    if (project != null) await _switchProject(project);
  }

  Future<void> _createProject() async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    var name = '';
    var instructions = '';
    var sourceOnly = false;
    final createdSpec =
        await showDialog<({String name, String instructions, bool sourceOnly})>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) => AlertDialog(
          title: Text(zh ? '新建项目' : 'New Project'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextFormField(
                    key: const ValueKey('project-create-name-input'),
                    autofocus: true,
                    maxLength: 40,
                    onChanged: (v) => name = v,
                    decoration: InputDecoration(
                      labelText: zh ? '项目名称' : 'Project name',
                      hintText: zh ? '例如：论文写作 / 临床复习' : 'e.g. Research / Study',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextFormField(
                    key: const ValueKey('project-create-instructions-input'),
                    minLines: 2,
                    maxLines: 4,
                    onChanged: (v) => instructions = v,
                    decoration: InputDecoration(
                      labelText: zh ? '项目指令（选填）' : 'Instructions (optional)',
                      hintText: zh
                          ? '设定该项目的回答风格、角色或要求'
                          : 'How should the assistant behave in this project?',
                    ),
                  ),
                  const SizedBox(height: 12),
                  SwitchListTile(
                    key: const ValueKey('project-create-source-only-switch'),
                    contentPadding: EdgeInsets.zero,
                    value: sourceOnly,
                    onChanged: (v) => setDialogState(() => sourceOnly = v),
                    title: Text(
                      zh ? '仅根据项目资料回答' : 'Answer strictly from project materials',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    subtitle: Text(
                      sourceOnly
                          ? (zh
                                ? '开启：仅依据导入的资料作答，不混入外部记忆'
                                : 'On: relies only on imported project materials')
                          : (zh
                                ? '关闭（默认）：结合项目资料与通用记忆自由回答'
                                : 'Off (default): combines materials with general memory'),
                      style: Theme.of(dialogCtx).textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(zh ? '取消' : 'Cancel'),
            ),
            FilledButton(
              key: const ValueKey('project-create-confirm-btn'),
              onPressed: () {
                final clean = name.trim();
                if (clean.isEmpty) return;
                Navigator.pop(dialog, (
                  name: clean,
                  instructions: instructions.trim(),
                  sourceOnly: sourceOnly,
                ));
              },
              child: Text(zh ? '创建项目' : 'Create'),
            ),
          ],
        ),
      ),
    );
    if (createdSpec == null || !mounted) return;
    final created = await _store.createProject(
      createdSpec.name,
      instructions: createdSpec.instructions,
      sourceOnly: createdSpec.sourceOnly,
    );
    await _reloadProjects();
    if (!mounted) return;
    await _switchProject(created);
  }

  Future<void> _toggleProjectSourceOnly(Project project) async {
    if (_busySending) return;
    final updated = await _store.updateProjectConfig(
      project.id,
      sourceOnly: !project.sourceOnly,
    );
    if (!mounted) return;
    setState(() {
      _project = updated;
      _projects = _projects
          .map((p) => p.id == updated.id ? updated : p)
          .toList();
    });
  }

  Future<void> _importFilesToProject(Project project) async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pdf', 'md', 'markdown', 'txt', 'docx'],
      allowMultiple: true,
      withData: false,
      withReadStream: true,
    );
    if (result == null || result.files.isEmpty || !mounted) return;

    var latest = project;
    var imported = 0;
    for (final file in result.files) {
      try {
        final att = await _extractTemporaryAttachment(file);
        if (att == null || att.excerpt.trim().isEmpty) continue;
        latest = await _store.addProjectMaterial(
          projectId: latest.id,
          name: att.name,
          textContent: att.excerpt,
        );
        imported++;
      } catch (e) {
        if (mounted) setState(() => _error = '$e');
      }
    }
    if (!mounted || imported == 0) return;
    setState(() {
      _project = latest;
      _projects = _projects
          .map((p) => p.id == latest.id ? latest : p)
          .toList();
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          zh ? '已向项目导入 $imported 份资料' : 'Imported $imported material(s)',
        ),
      ),
    );
  }

  Future<void> _openProjectMaterialsDialog(Project initialProject) async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    var current = initialProject;
    await showDialog<void>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) {
          final paper = PaperPalette.of(dialogCtx);
          return AlertDialog(
            title: Row(
              children: [
                const Icon(Icons.folder_special_outlined, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    zh ? '${current.title} · 项目资料' : '${current.title} · Materials',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 460,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SwitchListTile(
                    key: const ValueKey('project-materials-source-only-switch'),
                    contentPadding: EdgeInsets.zero,
                    value: current.sourceOnly,
                    onChanged: (v) async {
                      final updated = await _store.updateProjectConfig(
                        current.id,
                        sourceOnly: v,
                      );
                      current = updated;
                      if (mounted) {
                        setState(() {
                          _project = updated;
                          _projects = _projects
                              .map((p) => p.id == updated.id ? updated : p)
                              .toList();
                        });
                      }
                      if (dialogCtx.mounted) setDialogState(() {});
                    },
                    title: Text(
                      zh ? '仅根据项目资料回答' : 'Strict project-materials only',
                      style: const TextStyle(
                        fontSize: 13.8,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    subtitle: Text(
                      current.sourceOnly
                          ? (zh ? '仅引用下方资料，不混用通用记忆' : 'Materials only')
                          : (zh ? '结合下方资料与通用记忆自由回答' : 'Materials + general memory'),
                      style: Theme.of(dialogCtx).textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          zh
                              ? '已导入资料（${current.materials.length}）'
                              : 'Imported Materials (${current.materials.length})',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: paper.inkMuted,
                          ),
                        ),
                      ),
                      FilledButton.tonalIcon(
                        key: const ValueKey('project-materials-import-btn'),
                        onPressed: () async {
                          await _importFilesToProject(current);
                          final refreshed = _project;
                          if (refreshed != null && refreshed.id == current.id) {
                            current = refreshed;
                            if (dialogCtx.mounted) setDialogState(() {});
                          }
                        },
                        icon: const Icon(Icons.upload_file_rounded, size: 16),
                        label: Text(zh ? '导入文件' : 'Import Files'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (current.materials.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Text(
                        zh
                            ? '暂未导入资料。支持导入 PDF、Word (.docx)、Markdown 和 TXT 文件作为项目专属知识源。'
                            : 'No materials yet. Import PDF, DOCX, Markdown, or TXT files.',
                        textAlign: TextAlign.center,
                        style: Theme.of(dialogCtx).textTheme.bodySmall?.copyWith(
                          color: paper.inkMuted,
                        ),
                      ),
                    )
                  else
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 240),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: current.materials.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 6),
                        itemBuilder: (_, idx) {
                          final mat = current.materials[idx];
                          final kb = (mat.sizeBytes / 1024).clamp(0.1, 99999);
                          return ListTile(
                            dense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 0,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            tileColor: paper.mistIce,
                            leading: Icon(
                              Icons.description_outlined,
                              size: 18,
                              color: paper.inkMuted,
                            ),
                            title: Text(
                              mat.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13.2,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              '${kb.toStringAsFixed(1)} KB',
                              style: TextStyle(
                                fontSize: 11,
                                color: paper.inkSubtle,
                              ),
                            ),
                            trailing: IconButton(
                              tooltip: zh ? '移除' : 'Remove',
                              icon: Icon(
                                Icons.delete_outline_rounded,
                                size: 17,
                                color: paper.inkSubtle,
                              ),
                              onPressed: () async {
                                final updated = await _store
                                    .removeProjectMaterial(
                                      projectId: current.id,
                                      materialId: mat.id,
                                    );
                                current = updated;
                                if (mounted) {
                                  setState(() {
                                    _project = updated;
                                    _projects = _projects
                                        .map((p) => p.id == updated.id ? updated : p)
                                        .toList();
                                  });
                                }
                                if (dialogCtx.mounted) setDialogState(() {});
                              },
                            ),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(dialog),
                child: Text(zh ? '完成' : 'Done'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _reloadProjects() async {
    final store = _store;
    try {
      final list = await store.listProjects(enabledOnly: true);
      final visible = list.projects.where(_isVisibleProject).toList();
      if (mounted) {
        setState(() {
          _projects = visible;
          _projectError = list.errors.firstOrNull;
          final current = _project;
          if (current != null) {
            final refreshed = _projects
                .where((p) => p.id == current.id)
                .firstOrNull;
            _project = refreshed;
            if (refreshed == null) {
              _scope = const LegacyChatScope();
            }
          }
        });
      }
    } catch (_) {
      /* the previous list stays usable */
    }
  }

  Future<void> _manageProjects() async {
    while (mounted) {
      final list = await _store.listProjects();
      if (!mounted) return;
      final userProjects = list.projects.where(_isVisibleProject).toList();
      final choice = await showRecordingActions<String>(
        context,
        title: AppText.manageProjects,
        subtitle: "Hiding a project retains its data.",
        actions: [
          const RecordingAction(
            'new',
            Icons.create_new_folder_outlined,
            AppText.newProject,
            localizeTitle: true,
          ),
          for (final project in userProjects)
            RecordingAction(
              'project:${project.id}',
              project.enabled
                  ? Icons.folder_special_outlined
                  : Icons.visibility_off_outlined,
              project.title,
              description:
                  "Textbook folders: ${project.folders.length}${project.enabled ? '' : ' · Hidden'}",
            ),
        ],
        localizeTitle: true,
        localizeSubtitle: true,
      );
      if (choice == null || !mounted) return;
      if (choice == 'new') {
        await _createProject();
        continue;
      }
      final project = userProjects
          .where((p) => 'project:${p.id}' == choice)
          .firstOrNull;
      if (project == null) continue;
      final action = await showRecordingActions<String>(
        context,
        title: project.title,
        actions: [
          const RecordingAction(
            'rename',
            Icons.edit_outlined,
            AppText.rename,
            localizeTitle: true,
          ),
          RecordingAction(
            'toggle',
            project.enabled
                ? Icons.visibility_off_outlined
                : Icons.visibility_outlined,
            project.enabled ? "Hide" : "Show",
            description: "Keep all data, chats and analysis",
            localizeTitle: true,
            localizeDescription: true,
          ),
          const RecordingAction(
            'folders',
            Icons.library_books_outlined,
            "Manage Textbook Folders",
            localizeTitle: true,
          ),
          if (!project.builtin)
            const RecordingAction(
              'delete',
              Icons.delete_outline,
              "Delete Project",
              description: "Archive the project in Trash without changing textbook originals",
              destructive: true,
              localizeTitle: true,
              localizeDescription: true,
            ),
        ],
      );
      if (action == null || !mounted) continue;
      try {
        if (action == 'rename') {
          final name = await showDialog<String>(
            context: context,
            builder: (_) => _TextPromptDialog(
              title: "Rename Project",
              initialText: project.title,
              maxLength: 40,
              confirmLabel: AppText.save,
            ),
          );
          if (name != null && name.isNotEmpty) {
            await _store.renameProject(project.id, name);
          }
        } else if (action == 'toggle') {
          await _store.setProjectEnabled(project.id, !project.enabled);
          if (!project.enabled && _project?.id == project.id) {
            await _switchProject(null);
          }
        } else if (action == 'folders') {
          await _manageFolders(project);
        } else if (action == 'delete') {
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: UiText("Delete Project \"${project.title}\"?"),
              content: const UiText(
                "The project's chats, progress and analysis move to Trash. Original textbooks are not deleted.",
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const UiText(AppText.cancel),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const UiText(AppText.delete),
                ),
              ],
            ),
          );
          if (confirmed == true) {
            await _store.deleteProject(project.id);
            if (_project?.id == project.id) await _switchProject(null);
          }
        }
      } catch (error) {
        if (mounted) {
          setState(() => _error = "Project action failed: $error");
        }
      }
      await _reloadProjects();
    }
  }

  Future<void> _manageFolders(Project project) async {
    if (!mounted) return;
    final choice = await showRecordingActions<String>(
      context,
      title: "Textbook Folders · ${project.title}",
      subtitle:
          "One folder per textbook; originals are linked without being copied",
      actions: [
        const RecordingAction(
          'add',
          Icons.add_rounded,
          "Add Textbook Folder",
          description: "Choose an existing Book or create one",
          localizeTitle: true,
          localizeDescription: true,
        ),
        for (final folder in project.folders)
          RecordingAction(
            'folder:${folder.id}',
            Icons.menu_book_outlined,
            folder.title,
            description: folder.bookPath,
          ),
      ],
      localizeSubtitle: true,
    );
    if (choice == null || !mounted) return;
    if (choice == 'add') {
      await _addFolder(project);
      return;
    }
    final folder = project.folders
        .where((f) => 'folder:${f.id}' == choice)
        .firstOrNull;
    if (folder == null) return;
    final action = await showRecordingActions<String>(
      context,
      title: folder.title,
      actions: const [
        RecordingAction(
          'chats',
          Icons.chat_bubble_outline_rounded,
          "Open Chat",
          localizeTitle: true,
        ),
        RecordingAction(
          'remove',
          Icons.remove_circle_outline,
          "Remove from Project",
          description:
              "Archive chats and progress without changing textbook originals",
          destructive: true,
          localizeTitle: true,
          localizeDescription: true,
        ),
      ],
    );
    if (!mounted) return;
    if (action == 'chats') {
      await _switchToFolder(folder);
    } else if (action == 'remove') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: UiText("Remove \"${folder.title}\" from This Project?"),
          content: const UiText(
            "Chats and learning records move to Trash. The textbook and its files are not deleted.",
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const UiText(AppText.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const UiText("Remove"),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        await _store.removeFolder(project.id, folder.id);
        if (_scope is FolderChatScope &&
            (_scope as FolderChatScope).folderId == folder.id) {
          await _switchProject(project.id == _project?.id ? _project : null);
        }
        await _reloadProjects();
      }
    }
  }

  Future<void> _addFolder(Project? project) async {
    project ??= _project;
    if (project == null) return;
    final books = widget.host.library.allBooks;
    final choice = await showRecordingActions<String>(
      context,
      title: "Choose Textbook Folder",
      subtitle: books.isEmpty
          ? "No Books in this vault. Create a textbook folder first."
          : "Notes, PDFs and images in a Book are its textbook materials",
      actions: [
        const RecordingAction(
          'new',
          Icons.create_new_folder_outlined,
          AppText.newTextbookFolder,
          localizeTitle: true,
        ),
        for (final book in books)
          RecordingAction(
            'book:${book.name}',
            Icons.menu_book_outlined,
            book.title,
            description: book.name,
          ),
      ],
      localizeTitle: true,
      localizeSubtitle: true,
    );
    if (choice == null || !mounted) return;
    if (choice == 'new') {
      final name = await showDialog<String>(
        context: context,
        builder: (_) => const _TextPromptDialog(
          title: AppText.newTextbookFolder,
          maxLength: 60,
          labelText: "Textbook Name",
          confirmLabel: AppText.create,
        ),
      );
      if (!mounted || name == null || name.isEmpty) return;
      final path = await widget.host.library.createNotebook(name);
      if (!mounted) return;
      await _addFolderPath(project, path);
      return;
    }
    await _addFolderPath(project, choice.substring(5));
  }

  Future<void> _addFolderPath(Project project, String path) async {
    try {
      final folder = await _store.addFolder(project.id, path);
      await _reloadProjects();
      if (!mounted) return;
      final refreshed = _projects.where((p) => p.id == project.id).firstOrNull;
      if (refreshed != null) {
        await _switchScope(FolderChatScope(refreshed.id, folder.id), refreshed);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = "Unable to add textbook folder: $error");
      }
    }
  }

  Future<void> _pickTempReference() async {
    final project = _project;
    if (project == null || project.folders.isEmpty) {
      setState(
        () => _error = "Choose a project and add textbook folders first.",
      );
      return;
    }
    final folderChoice = await showRecordingActions<ProjectFolder>(
      context,
      title: "Temporary Textbook Reference",
      subtitle: "Applies only to this request without switching folders or writing into another chat",
      actions: [
        for (final folder in project.folders)
          RecordingAction(
            folder,
            Icons.menu_book_outlined,
            folder.title,
            description: "Temporary reference; keeps the current folder",
            localizeDescription: true,
          ),
      ],
      localizeTitle: true,
      localizeSubtitle: true,
    );
    if (folderChoice == null || !mounted) return;
    final path = await _store.resolveBookPath(folderChoice);
    if (path == null) {
      setState(
        () => _error =
            "Textbook \"${folderChoice.title}\" was not found. Link it again.",
      );
      return;
    }
    List<EntryInfo> entries;
    try {
      entries = await widget.host.library.repo.entriesIn(path);
    } catch (_) {
      setState(() => _error = "Unable to read textbook materials.");
      return;
    }
    if (!mounted) return;
    final usable = entries
        .where(
          (entry) =>
              entry.kind == EntryKind.markdown ||
              entry.kind == EntryKind.text ||
              entry.kind == EntryKind.pdf,
        )
        .toList();
    if (usable.isEmpty) {
      setState(
        () => _error = "This textbook has no text available to reference.",
      );
      return;
    }
    final entry = await showRecordingActions<EntryInfo>(
      context,
      title: folderChoice.title,
      subtitle: "Choose Temporary Reference",
      actions: [
        for (final item in usable)
          RecordingAction(
            item,
            Icons.description_outlined,
            item.title,
            description: item.fileName,
          ),
      ],
      localizeSubtitle: true,
    );
    if (entry == null || !mounted) return;
    try {
      final excerpt = await readMaterialExcerpt(
        widget.host.library.repo,
        entry.relativePath,
      );
      if (!mounted) return;
      setState(
        () => _tempRefs.add(
          TempReference(
            folderId: folderChoice.id,
            folderTitle: folderChoice.title,
            fileName: entry.fileName,
            excerpt: excerpt,
          ),
        ),
      );
    } on MaterialExcerptException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              "Unable to read the reference. Original files are unchanged.",
        );
      }
    }
  }

  Future<void> _export(String markdown, String name) async {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final cleanStem = name
        .replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]+'), '_')
        .replaceFirst(RegExp(r'\.docx$', caseSensitive: false), '')
        .trim();
    final fileName =
        '${cleanStem.isEmpty ? 'PureNote-Response' : cleanStem}.docx';
    try {
      final bytes = buildAiResponseDocxBytes(markdown);
      final String? savedPath;
      if (widget.exportDocxOverride != null) {
        savedPath = await widget.exportDocxOverride!(fileName, bytes);
      } else {
        final picked = await FilePicker.platform.saveFile(
          dialogTitle: chinese ? '导出 Word 文档' : 'Export Word Document',
          fileName: fileName,
          type: FileType.custom,
          allowedExtensions: const ['docx'],
          bytes: bytes,
        );
        if (picked == null || picked.trim().isEmpty) return;
        if (!Platform.isAndroid) {
          final targetPath = picked.toLowerCase().endsWith('.docx')
              ? picked
              : '$picked.docx';
          await File(targetPath).writeAsBytes(bytes, flush: true);
          savedPath = targetPath;
        } else {
          savedPath = picked;
        }
      }
      if (savedPath == null || !mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            chinese ? '已导出 Word：$fileName' : 'Exported Word: $fileName',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            chinese ? '导出 Word 失败：$error' : 'Failed to export Word: $error',
          ),
        ),
      );
    }
  }

  Future<void> _convertAnswerToMindMap(_Turn turn) async {
    final created = await showCreateMindMapFromSourceSheet(
      context: context,
      host: widget.host,
      library: widget.host.library,
      initialBookPath: widget.host.library.activeNotebook,
      initialTab: 'import',
      initialText: turn.content,
    );
    if (created != null && mounted) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => MindMapPage(
            library: widget.host.library,
            host: widget.host,
            initialDocument: created,
          ),
        ),
      );
    }
  }

  Future<void> _saveAnswer(_Turn turn) async {
    final library = widget.host.library;
    final books = await library.repo.notebooks();
    if (!mounted) return;
    final book = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const UiText("Save Response to Book"),
        children: [
          for (final name
              in books.isEmpty ? ["Notes"] : books.map((book) => book.name))
            SimpleDialogOption(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              onPressed: () => Navigator.pop(context, name),
              child: Text(name),
            ),
        ],
      ),
    );
    if (book == null) return;
    try {
      final noteTitle = suggestAiWordFileName(
        turn.content,
        fallback: chatTitle(turn.content),
      );
      if (books.isEmpty) await library.repo.createNotebook(book);
      final note = await library.repo.createNote(
        book,
        title: noteTitle,
      );
      await library.repo.saveNote(
        relativePath: note.relativePath,
        expectedHash: (await library.repo.readNote(note.relativePath)).hash,
        title: noteTitle,
        html: blocksToHtml(parseMarkdown(turn.content).blocks),
        starred: false,
      );
      await library.refresh();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: UiText("Response saved as a Note")),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = "Unable to save the response. Check the vault folder. The response remains in this panel.",
        );
      }
    }
  }

  bool _tailScheduled = false;
  final _bubbleCache =
      <String, ({String content, String reasoning, Widget widget})>{};
  ThemeData? _messageTheme;
  Locale? _messageLocale;
  TextScaler? _messageScale;

  Widget _messageList(
    BuildContext context, {
    required double streamMaxWidth,
    required double horizontalPadding,
  }) {
    final media = MediaQuery.of(context);
    final theme = Theme.of(context), locale = Localizations.localeOf(context);
    final scale = MediaQuery.textScalerOf(context);
    if (_messageTheme != theme ||
        _messageLocale != locale ||
        _messageScale != scale) {
      _bubbleCache.clear();
      _messageTheme = theme;
      _messageLocale = locale;
      _messageScale = scale;
    }
    final ids = _turns.map((turn) => turn.id).toSet();
    _bubbleCache.removeWhere((id, _) => !ids.contains(id));
    return MediaQuery(
      data: media.copyWith(
        viewInsets: EdgeInsets.zero,
        padding: media.padding.copyWith(bottom: 0),
        viewPadding: media.viewPadding.copyWith(bottom: 0),
      ),
      child: ListView.builder(
        key: const ValueKey('ai-message-list'),
        controller: _messages,
        reverse: false,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(
          horizontalPadding,
          18,
          horizontalPadding,
          24,
        ),
        itemCount: _turns.isEmpty && _error.isEmpty
            ? 1
            : _turns.length +
                  (_pendingConfirm != null ? 1 : 0) +
                  (_error.isNotEmpty ? 1 : 0),
        itemBuilder: (context, index) {
          if (_turns.isEmpty && _error.isEmpty) {
            return _emptyInspirationView(context, streamMaxWidth: streamMaxWidth);
          }
          final pending = _pendingConfirm;
          if (pending != null && index == _turns.length) {
            return Center(
              key: const ValueKey('agent-confirm-item'),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: streamMaxWidth),
                child: SizedBox(
                  width: double.infinity,
                  child: _confirmCard(pending),
                ),
              ),
            );
          }
          if (_error.isNotEmpty &&
              index == _turns.length + (pending != null ? 1 : 0)) {
            return Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: streamMaxWidth),
                child: SizedBox(
                  width: double.infinity,
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: UiText(
                      _error,
                      style: TextStyle(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                ),
              ),
            );
          }
          final turn = _turns[index];
          final activelyStreaming = _streaming && identical(turn, _turns.last);
          final cached = activelyStreaming ? null : _bubbleCache[turn.id];
          Widget inner;
          if (cached != null &&
              cached.content == turn.content &&
              cached.reasoning == turn.reasoning) {
            inner = cached.widget;
          } else {
            inner = RepaintBoundary(child: _bubble(turn));
            if (!activelyStreaming) {
              _bubbleCache[turn.id] = (
                content: turn.content,
                reasoning: turn.reasoning,
                widget: inner,
              );
            }
          }
          return KeyedSubtree(
            key: ValueKey(turn.id),
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: streamMaxWidth),
                child: SizedBox(width: double.infinity, child: inner),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _emptyInspirationView(
    BuildContext context, {
    required double streamMaxWidth,
  }) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final now = (widget.clock?.call() ?? DateTime.now()).toLocal();
    final hour = now.hour;

    final String greeting;
    final String subtitle;

    if (hour >= 5 && hour < 9) {
      greeting = zh ? '早安，随时开始吧' : 'Good morning, ready when you are';
      subtitle = zh
          ? '新的一天开始了，有什么想聊的或要整理的资料？'
          : 'A fresh morning — share a thought or study material anytime.';
    } else if (hour >= 9 && hour < 12) {
      greeting = zh ? '上午好，有什么我能帮你的吗？' : 'Good morning, how can I help today?';
      subtitle = zh
          ? '欢迎回来，直接提问、润色或拖入学习资料就好。'
          : 'Welcome back — ask a question or drop in notes whenever you like.';
    } else if (hour >= 12 && hour < 14) {
      greeting = zh ? '午安，欢迎回来，随时开始吧' : 'Welcome back, ready to get started';
      subtitle = zh
          ? '你好，让我们轻松开始聊天吧。'
          : 'Hi there — let’s pick up right where you feel comfortable.';
    } else if (hour >= 14 && hour < 18) {
      greeting = zh ? '下午好，有什么我能帮你的吗？' : 'Good afternoon, what’s on your mind?';
      subtitle = zh
          ? '需要梳理思路、查资料，还是把材料整理成脑图？随时告诉我。'
          : 'Whether exploring ideas or turning notes into a mind map, I’m here.';
    } else if (hour >= 18 && hour < 22) {
      greeting = zh ? '晚上好，让我们开始聊天吧' : 'Good evening, let’s start chatting';
      subtitle = zh
          ? '欢迎回来，随时把问题或想法发给我就好。'
          : 'Welcome back — share whatever you’re working through tonight.';
    } else {
      greeting = zh ? '夜深了，欢迎回来，随时开始吧' : 'Still up? Whenever you’re ready';
      subtitle = zh
          ? '夜色温柔，慢慢聊，随时为你整理思路。'
          : 'Take your time — here whenever you want to think things through.';
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 42, horizontal: 16),
      child: Center(
        child: ConstrainedBox(
          key: const ValueKey('ai-welcome-view'),
          constraints: BoxConstraints(
            maxWidth: math.min(streamMaxWidth, 560.0),
          ),
          child: ListenableBuilder(
            listenable: Listenable.merge([
              widget.host.agentAccounts,
              widget.host.localModels,
            ]),
            builder: (context, _) {
              final resolved = _resolvedActiveChatModel();
              final agentReady = widget.host.agentAccounts.hasReadyAgent;
              final agentSummary = widget.host.agentAccounts.connectionSummary(
                zh: zh,
              );
              final permText = widget.host.settings.agentAllowFileEdits
                  ? (zh ? '允许改文件' : 'Read & Edit')
                  : (zh ? '只读' : 'Read-only');
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    key: const ValueKey('ai-welcome-badge'),
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: dark
                            ? [
                                paper.surfacePillWhiteTop,
                                paper.surfacePillWhiteBottom,
                              ]
                            : [
                                Colors.white.withValues(alpha: 0.98),
                                paper.surfacePillWhiteBottom,
                              ],
                      ),
                      boxShadow: paper.waterDropPillShadows,
                    ),
                    child: Center(
                      child: AiBrandIcon(
                        brand:
                            resolved?.brand ??
                            LlmModelRegistry.brandForModelId(
                              widget.host.settings.activeChatModelId,
                            ),
                        size: 28,
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    greeting,
                    textAlign: TextAlign.center,
                    style: EditorialStyle.mastheadTitle(context, size: 24)
                        .copyWith(
                          fontWeight: FontWeight.w700,
                          color: paper.ink,
                          height: 1.28,
                          letterSpacing: -0.35,
                        ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    subtitle,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: paper.inkMuted,
                      height: 1.58,
                      fontSize: 13.6,
                    ),
                  ),
                  if (agentReady) ...[
                    const SizedBox(height: 16),
                    Container(
                      key: const ValueKey('ai-welcome-agent-status'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: paper.surfacePillWhiteTop.withValues(
                          alpha: dark ? 0.72 : 0.86,
                        ),
                        borderRadius: BorderRadius.circular(999),
                        boxShadow: paper.waterDropPillShadows,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              color: Color(0xFF10B981),
                            ),
                          ),
                          const SizedBox(width: 7),
                          Text(
                            '$agentSummary · $permText',
                            style: TextStyle(
                              fontSize: 11.8,
                              fontWeight: FontWeight.w600,
                              color: paper.inkMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  void _anchorAnswerStart() {
    if (_tailScheduled) return;
    _tailScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _tailScheduled = false;
      if (!mounted || !_messages.hasClients) return;
      // One placement when the answer begins. Later growth stays below it.
      _messages.jumpTo(_messages.position.maxScrollExtent);
    });
  }

  void _jumpToEnd() {
    if (!_messages.hasClients) return;
    _messages.jumpTo(_messages.position.maxScrollExtent);
    setState(() => _showLatest = false);
  }

  Future<void> _copy(_Turn turn) async {
    await Clipboard.setData(ClipboardData(text: turn.content));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: UiText("Response copied")));
    }
  }

  Future<void> _chooseConversation() async {
    if (_busySending) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final paper = PaperPalette.of(context);
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final dark = Theme.of(context).brightness == Brightness.dark;
    final barrier = const Color(0xFF131D36).withValues(alpha: dark ? 0.52 : 0.14);
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      barrierColor: barrier,
      elevation: 0,
      builder: (sheet) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: GlassSurface(
          radius: 24,
          elevation: 1.35,
          crispSurface: true,
          child: SafeArea(
            top: false,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheet).height * .68,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 32,
                      height: 3.5,
                      margin: const EdgeInsets.only(top: 10, bottom: 4),
                      decoration: BoxDecoration(
                        color: paper.hairlineStrong.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 6, 10, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: UiText(
                            'Conversations',
                            style: Theme.of(sheet).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: uiLabel(context, 'Close'),
                          visualDensity: VisualDensity.compact,
                          onPressed: () => Navigator.pop(sheet),
                          icon: Icon(
                            Icons.close_rounded,
                            size: 20,
                            color: paper.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_projectError != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                      child: UiText(
                        'Some projects could not be read: $_projectError',
                        style: Theme.of(sheet).textTheme.bodySmall,
                      ),
                    ),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(10, 2, 10, 12),
                      children: [
                        ListTile(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          selectedTileColor: paper.menuActiveFill,
                          leading: Icon(
                            Icons.chat_bubble_outline_rounded,
                            size: 19,
                            color: _scope is LegacyChatScope
                                ? paper.menuActiveInk
                                : paper.inkMuted,
                          ),
                          title: const UiText('General Chat'),
                          selected: _scope is LegacyChatScope,
                          onTap: () {
                            Navigator.pop(sheet);
                            _switchProject(null);
                          },
                        ),
                        for (final project in _projects) ...[
                          ListTile(
                            key: ValueKey('chat-scope-project-${project.id}'),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            selectedTileColor: paper.menuActiveFill,
                            leading: Icon(
                              Icons.folder_outlined,
                              size: 19,
                              color: project.id == _project?.id &&
                                      _scope is ProjectChatScope
                                  ? paper.menuActiveInk
                                  : paper.inkMuted,
                            ),
                            title: Text(
                              project.title,
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: project.id == _project?.id
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: project.id == _project?.id
                                    ? paper.menuActiveInk
                                    : paper.ink,
                              ),
                            ),
                            subtitle: Text(
                              chinese
                                  ? '${project.materials.length} 份资料 · ${project.sourceOnly ? '仅根据资料' : '资料 + 记忆'}'
                                  : '${project.materials.length} file(s) · ${project.sourceOnly ? 'Materials only' : 'Materials + memory'}',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: paper.inkMuted,
                              ),
                            ),
                            selected: project.id == _project?.id &&
                                _scope is ProjectChatScope,
                            onTap: () {
                              Navigator.pop(sheet);
                              _switchProject(project);
                            },
                          ),
                          for (final folder in project.folders)
                            Padding(
                              padding: const EdgeInsets.only(left: 22),
                              child: ListTile(
                                dense: true,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                selectedTileColor: paper.menuActiveFill,
                                leading: Icon(
                                  Icons.subdirectory_arrow_right_rounded,
                                  size: 16,
                                  color: _scope ==
                                          FolderChatScope(project.id, folder.id)
                                      ? paper.menuActiveInk
                                      : paper.inkSubtle,
                                ),
                                title: Text(
                                  folder.title,
                                  style: TextStyle(
                                    fontSize: 13.2,
                                    color: _scope ==
                                            FolderChatScope(
                                              project.id,
                                              folder.id,
                                            )
                                        ? paper.menuActiveInk
                                        : paper.ink,
                                  ),
                                ),
                                selected: _scope ==
                                    FolderChatScope(project.id, folder.id),
                                onTap: () {
                                  Navigator.pop(sheet);
                                  _switchScope(
                                    FolderChatScope(project.id, folder.id),
                                    project,
                                  );
                                },
                              ),
                            ),
                        ],
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          child: Divider(height: 1, color: paper.rowDivider),
                        ),
                        ListTile(
                          key: const ValueKey('chat-scope-new-project'),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          leading: Icon(
                            Icons.create_new_folder_outlined,
                            size: 19,
                            color: paper.inkMuted,
                          ),
                          title: Text(
                            chinese ? '新建项目' : uiLabel(context, AppText.newProject),
                            style: TextStyle(
                              fontSize: 14.2,
                              fontWeight: FontWeight.w500,
                              color: paper.ink,
                            ),
                          ),
                          onTap: () => Navigator.pop(sheet, 'new_project'),
                        ),
                        if (_projects.isNotEmpty)
                          ListTile(
                            key: const ValueKey('chat-scope-manage-projects'),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            leading: Icon(
                              Icons.tune_rounded,
                              size: 19,
                              color: paper.inkMuted,
                            ),
                            title: Text(
                              chinese
                                  ? '管理项目'
                                  : uiLabel(context, AppText.manageProjects),
                              style: TextStyle(
                                fontSize: 14.2,
                                fontWeight: FontWeight.w500,
                                color: paper.ink,
                              ),
                            ),
                            onTap: () =>
                                Navigator.pop(sheet, 'manage_projects'),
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
    if (!mounted) return;
    if (action == 'new_project') {
      await _createProject();
    } else if (action == 'manage_projects') {
      await _manageProjects();
    }
  }

  Future<void> _chatAction(String action) async {
    if (_busySending) return;
    try {
      switch (action) {
        case 'new':
          await _newChat();
        case 'history':
          await _history();
        case 'rename':
          await _renameChat();
        case 'delete':
          await _deleteChat();
        case 'projects':
          await _manageProjects();
        case 'progress':
          await _showProgress();
        case 'transfer':
          await _projectTransfer();
        case 'textbook':
          if (_project != null) await _addFolder(_project!);
        case 'export':
          await _export(
            _turns
                .map((turn) => '## ${turn.role}\n\n${turn.content}')
                .join('\n\n'),
            'PureNote-Chat',
          );
      }
    } catch (error) {
      if (mounted) setState(() => _error = 'Chat action failed: $error');
    }
  }

  Widget _historyDrawer(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final project = _project;

    return Container(
      key: const ValueKey('ai-history-drawer'),
      width: 244,
      color: Colors.transparent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: UiText(
                          AppText.chatHistory,
                          style: EditorialStyle.eyebrow(
                            context,
                          ).copyWith(color: paper.inkMuted),
                        ),
                      ),
                    ),
                    if (_savedChats.isNotEmpty || _otherScopeChats.isNotEmpty)
                      Tooltip(
                        message: _batchDeleteMode
                            ? (zh ? '退出批量管理' : 'Done')
                            : (zh ? '批量管理 / 删除对话' : 'Batch delete chats'),
                        child: IconButton(
                          key: const ValueKey('ai-history-batch-toggle'),
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints.tightFor(
                            width: 30,
                            height: 30,
                          ),
                          padding: EdgeInsets.zero,
                          onPressed: _busySending
                              ? null
                              : _toggleBatchDeleteMode,
                          icon: Icon(
                            _batchDeleteMode
                                ? Icons.close_rounded
                                : Icons.checklist_rounded,
                            size: 16.5,
                            color: _batchDeleteMode
                                ? scheme.primary
                                : paper.inkMuted,
                          ),
                        ),
                      ),
                    Tooltip(
                      message: _aiSection == 'history'
                          ? (zh ? '返回当前对话' : 'Back to Chat')
                          : (zh ? '历史归档' : 'Chat Archive'),
                      child: IconButton(
                        key: const ValueKey('ai-tab-history'),
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints.tightFor(
                          width: 30,
                          height: 30,
                        ),
                        padding: EdgeInsets.zero,
                        onPressed: () => setState(
                          () => _aiSection =
                              _aiSection == 'history' ? 'chat' : 'history',
                        ),
                        icon: Icon(
                          _aiSection == 'history'
                              ? Icons.chat_bubble_outline_rounded
                              : Icons.inventory_2_outlined,
                          size: 16,
                          color: _aiSection == 'history'
                              ? scheme.primary
                              : paper.inkMuted,
                        ),
                      ),
                    ),
                  ],
                ),
                if (_batchDeleteMode) ...[
                  const SizedBox(height: 6),
                  PureCloudOpticalSurface(
                    key: const ValueKey('ai-history-batch-bar'),
                    radius: 13,
                    tier: PureCloudOpticalTier.flatCard,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: InkWell(
                                key: const ValueKey('ai-history-select-general'),
                                borderRadius: BorderRadius.circular(8),
                                onTap: () => _selectAllManageableChats(
                                  generalOnly: true,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 4,
                                  ),
                                  child: Text(
                                    zh ? '选普通对话' : 'General',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: paper.menuActiveInk,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            Expanded(
                              child: InkWell(
                                key: const ValueKey('ai-history-select-all'),
                                borderRadius: BorderRadius.circular(8),
                                onTap: () => _selectAllManageableChats(
                                  generalOnly: false,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 4,
                                  ),
                                  child: Text(
                                    zh ? '全选' : 'All',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: paper.inkMuted,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        SizedBox(
                          height: 30,
                          child: FilledButton.icon(
                            key: const ValueKey('ai-history-batch-delete'),
                            style: FilledButton.styleFrom(
                              backgroundColor: _selectedChatKeys.isEmpty
                                  ? paper.mistIce
                                  : const Color(0xFFDC2626),
                              foregroundColor: _selectedChatKeys.isEmpty
                                  ? paper.inkSubtle
                                  : Colors.white,
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              textStyle: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            onPressed: _selectedChatKeys.isEmpty || _busySending
                                ? null
                                : _batchDeleteSelectedChats,
                            icon: const Icon(Icons.delete_outline_rounded, size: 15),
                            label: Text(
                              zh
                                  ? '删除所选 (${_selectedChatKeys.length})'
                                  : 'Delete (${_selectedChatKeys.length})',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                SpringPressScale(
                  enabled: !(_busySending || _restoringChat),
                  pressedScale: 0.97,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          paper.surfacePillWhiteTop,
                          paper.surfacePillWhiteBottom,
                        ],
                      ),
                      boxShadow: paper.waterDropPillShadows,
                    ),
                    child: Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: _busySending || _restoringChat ? null : _newChat,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9.5,
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.add_rounded,
                                size: 17,
                                color: paper.tokens.accentText,
                              ),
                              const SizedBox(width: 6),
                              UiText(
                                'New Chat',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: paper.ink,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (!_loadingProjects && _projects.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 12, 8),
              child: PureCloudOpticalSurface(
                radius: 13,
                tier: PureCloudOpticalTier.flatCard,
                child: InkWell(
                  borderRadius: BorderRadius.circular(13),
                  onTap: _busySending ? null : _chooseConversation,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.folder_special_outlined,
                          size: 15.5,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            project?.title ??
                                uiLabel(context, AppText.generalChat),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: paper.ink,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.unfold_more_rounded,
                          size: 15,
                          color: paper.inkSubtle,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
          if (_skippedChatCount > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 12, 0),
              child: Text(
                zh
                    ? '已跳过 $_skippedChatCount 个异常/新版本文件（原文件已保留）'
                    : 'Skipped $_skippedChatCount unreadable/newer file(s)',
                style: TextStyle(fontSize: 11, color: paper.inkMuted),
              ),
            ),
          Expanded(
            child: _savedChats.isEmpty && _otherScopeChats.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: UiText(
                        'No saved chats yet',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: paper.inkSubtle,
                        ),
                      ),
                    ),
                  )
                : ListView(
                    padding: const EdgeInsets.fromLTRB(10, 4, 10, 14),
                    children: [
                      for (var i = 0; i < _savedChats.length; i++) ...[
                        Builder(
                          builder: (context) {
                            final chat = _savedChats[i];
                            final id = '${chat['id']}';
                            final batchKey = _batchChatKey(_scope, id);
                            final checked = _selectedChatKeys.contains(batchKey);
                            final active = !_batchDeleteMode && id == _chatId;
                            final title = _displayChatTitle(context, chat);
                            return DecoratedBox(
                              decoration: active || (_batchDeleteMode && checked)
                                  ? BoxDecoration(
                                      borderRadius: BorderRadius.circular(13),
                                      gradient: LinearGradient(
                                        begin: Alignment.topCenter,
                                        end: Alignment.bottomCenter,
                                        colors: [
                                          paper.surfacePillWhiteTop,
                                          paper.surfacePillWhiteBottom,
                                        ],
                                      ),
                                      boxShadow: paper.waterDropPillShadows,
                                    )
                                  : const BoxDecoration(),
                              child: Material(
                                type: MaterialType.transparency,
                                child: InkWell(
                                  key: ValueKey('ai-history-item-$id'),
                                  borderRadius: BorderRadius.circular(13),
                                  onTap: _busySending
                                      ? null
                                      : () {
                                          if (_batchDeleteMode) {
                                            setState(() {
                                              if (checked) {
                                                _selectedChatKeys.remove(batchKey);
                                              } else {
                                                _selectedChatKeys.add(batchKey);
                                              }
                                            });
                                            return;
                                          }
                                          if (_aiSection != 'chat') {
                                            setState(() => _aiSection = 'chat');
                                          }
                                          _openSavedChat(chat);
                                        },
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 8.5,
                                    ),
                                    child: Row(
                                      children: [
                                        if (_batchDeleteMode) ...[
                                          Icon(
                                            checked
                                                ? Icons.check_circle_rounded
                                                : Icons.radio_button_unchecked_rounded,
                                            size: 17,
                                            color: checked
                                                ? scheme.primary
                                                : paper.inkSubtle,
                                          ),
                                          const SizedBox(width: 8),
                                        ],
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: theme.textTheme.bodySmall
                                                    ?.copyWith(
                                                      fontWeight: active
                                                          ? FontWeight.w600
                                                          : FontWeight.w500,
                                                      color: active
                                                          ? paper.menuActiveInk
                                                          : paper.ink,
                                                    ),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                _chatWhen(chat),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color: paper.inkSubtle,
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
                            );
                          },
                        ),
                        if (i < _savedChats.length - 1)
                          const SizedBox(height: 3),
                      ],
                      if (_otherScopeChats.isNotEmpty) ...[
                        Padding(
                          padding: EdgeInsets.fromLTRB(
                            8,
                            _savedChats.isEmpty ? 2 : 12,
                            8,
                            4,
                          ),
                          child: Text(
                            Localizations.localeOf(context).languageCode == 'zh'
                                ? '其他范围'
                                : 'Other Scopes',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: paper.inkSubtle,
                            ),
                          ),
                        ),
                        for (var i = 0; i < _otherScopeChats.length; i++) ...[
                          Builder(
                            builder: (context) {
                              final entry = _otherScopeChats[i];
                              final batchKey = _batchChatKey(entry.scope, entry.id);
                              final checked = _selectedChatKeys.contains(batchKey);
                              final title = _displayChatTitle(
                                context,
                                entry.chat,
                              );
                              final scopeText = _scopeBadgeLabel(
                                context,
                                entry.scope,
                              );
                              return Material(
                                color: _batchDeleteMode && checked
                                    ? paper.menuActiveFill
                                    : Colors.transparent,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(11),
                                ),
                                child: InkWell(
                                  key: ValueKey('ai-history-other-${entry.id}'),
                                  borderRadius: BorderRadius.circular(11),
                                  onTap: _busySending
                                      ? null
                                      : () {
                                          if (_batchDeleteMode) {
                                            setState(() {
                                              if (checked) {
                                                _selectedChatKeys.remove(batchKey);
                                              } else {
                                                _selectedChatKeys.add(batchKey);
                                              }
                                            });
                                            return;
                                          }
                                          if (_aiSection != 'chat') {
                                            setState(() => _aiSection = 'chat');
                                          }
                                          unawaited(
                                            _openScopedChatEntry(entry),
                                          );
                                        },
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 8.5,
                                    ),
                                    child: Row(
                                      children: [
                                        if (_batchDeleteMode) ...[
                                          Icon(
                                            checked
                                                ? Icons.check_circle_rounded
                                                : Icons.radio_button_unchecked_rounded,
                                            size: 17,
                                            color: checked
                                                ? scheme.primary
                                                : paper.inkSubtle,
                                          ),
                                          const SizedBox(width: 8),
                                        ],
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: theme.textTheme.bodySmall
                                                    ?.copyWith(
                                                      fontWeight: FontWeight.w500,
                                                      color: paper.ink,
                                                    ),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                '${_chatWhen(entry.chat)} · $scopeText',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color: paper.inkSubtle,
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
                          ),
                          if (i < _otherScopeChats.length - 1)
                            const SizedBox(height: 2),
                        ],
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildHistoryArchiveView(
    BuildContext context, {
    required double maxWidth,
  }) {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final horizontalPad = maxWidth >= 640 ? 24.0 : 14.0;
    final project = _project;
    final useShrinkWrap =
        (_savedChats.length + _otherScopeChats.length) <= 24;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1180),
        child: Padding(
          padding: EdgeInsets.fromLTRB(horizontalPad, 4, horizontalPad, 12),
          child: LayoutBuilder(
            builder: (context, panelBox) {
              final maxPanelH = math.max(140.0, panelBox.maxHeight);
              return Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxPanelH),
                  child: CloudGlassPanel(
                    key: const ValueKey('ai-history-archive-panel'),
                    expandBody: !useShrinkWrap,
                    headerLeading: CloudGlassBreadcrumbs(
                      items: [
                        CloudGlassBreadcrumbItem(
                          label: chinese ? 'AI 助手' : 'AI Assistant',
                          onTap: () => setState(() => _aiSection = 'chat'),
                        ),
                        CloudGlassBreadcrumbItem(
                          label: project == null
                              ? (chinese ? '历史归档' : 'Chat Archive')
                              : (chinese
                                    ? '历史归档 · ${project.title}'
                                    : 'Archive · ${project.title}'),
                        ),
                      ],
                    ),
                    headerTrailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!_loadingProjects && _projects.isNotEmpty) ...[
                          CloudGlassCapsuleButton(
                            height: 28,
                            icon: Icons.folder_special_outlined,
                            label: panelBox.maxWidth < 460
                                ? null
                                : (project?.title ??
                                      uiLabel(context, AppText.generalChat)),
                            localizeLabel: false,
                            onTap: _busySending ? null : _chooseConversation,
                          ),
                          const SizedBox(width: 6),
                        ],
                        CloudGlassCapsuleButton(
                          height: 28,
                          icon: Icons.add_rounded,
                          label: panelBox.maxWidth < 360
                              ? null
                              : (chinese ? '新对话' : 'New Chat'),
                          localizeLabel: false,
                          onTap: _busySending || _restoringChat
                              ? null
                              : () async {
                                  await _newChat();
                                  if (mounted) {
                                    setState(() => _aiSection = 'chat');
                                  }
                                },
                        ),
                      ],
                    ),
                    child: _savedChats.isEmpty && _otherScopeChats.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 36,
                            ),
                            child: PaperEmptyState(
                              icon: Icons.history_rounded,
                              title: chinese ? '暂无归档对话' : 'No archived chats',
                              localizeTitle: false,
                              subtitle: chinese
                                  ? '你保存与新建的历史对话将归档在此，随时可继续接着聊。'
                                  : 'Saved conversations appear here so you can resume them anytime.',
                              localizeSubtitle: false,
                              action: CloudGlassCapsuleButton(
                                height: 30,
                                icon: Icons.add_rounded,
                                label: chinese ? '返回当前对话' : 'Back to Chat',
                                localizeLabel: false,
                                onTap: () => setState(() => _aiSection = 'chat'),
                              ),
                            ),
                          )
                        : ListView(
                            shrinkWrap: useShrinkWrap,
                            physics: const ClampingScrollPhysics(),
                            padding: EdgeInsets.zero,
                            children: [
                              for (var index = 0;
                                  index < _savedChats.length;
                                  index++)
                                Builder(
                                  builder: (context) {
                                    final chat = _savedChats[index];
                                    final id = '${chat['id']}';
                                    final active = id == _chatId;
                                    final title = _displayChatTitle(
                                      context,
                                      chat,
                                    );
                                    final whenStr = _chatWhen(chat);
                                    final sub = active
                                        ? (chinese
                                              ? '$whenStr · 当前会话'
                                              : '$whenStr · Active')
                                        : whenStr;
                                    return CloudGlassRowTile(
                                      key: ValueKey('ai-archive-row-$id'),
                                      title: title,
                                      subtitle: sub,
                                      icon: Icons.chat_bubble_outline_rounded,
                                      selected: active,
                                      showDivider:
                                          index < _savedChats.length - 1 ||
                                          _otherScopeChats.isNotEmpty,
                                      showChevron: true,
                                      onTap: _busySending
                                          ? null
                                          : () {
                                              setState(
                                                () => _aiSection = 'chat',
                                              );
                                              _openSavedChat(chat);
                                            },
                                    );
                                  },
                                ),
                              if (_otherScopeChats.isNotEmpty) ...[
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    12,
                                    16,
                                    4,
                                  ),
                                  child: Text(
                                    chinese ? '其他范围对话' : 'Other Scopes',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: PaperPalette.of(context).inkMuted,
                                    ),
                                  ),
                                ),
                                for (var index = 0;
                                    index < _otherScopeChats.length;
                                    index++)
                                  Builder(
                                    builder: (context) {
                                      final entry = _otherScopeChats[index];
                                      final chat = entry.chat;
                                      final id = entry.id;
                                      final title = _displayChatTitle(
                                        context,
                                        chat,
                                      );
                                      final whenStr = _chatWhen(chat);
                                      final scopeText = _scopeBadgeLabel(
                                        context,
                                        entry.scope,
                                      );
                                      return CloudGlassRowTile(
                                        key: ValueKey(
                                          'ai-archive-other-${entry.scope.key}-$id',
                                        ),
                                        title: title,
                                        subtitle: '$whenStr · $scopeText',
                                        icon: Icons.chat_bubble_outline_rounded,
                                        showDivider:
                                            index < _otherScopeChats.length - 1,
                                        showChevron: true,
                                        onTap: _busySending
                                            ? null
                                            : () {
                                                setState(
                                                  () => _aiSection = 'chat',
                                                );
                                                unawaited(
                                                  _openScopedChatEntry(entry),
                                                );
                                              },
                                      );
                                    },
                                  ),
                              ],
                            ],
                          ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _chatHeader({bool wideStudio = false, bool drawerOpen = false}) {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final contextTitle = _project == null
        ? uiLabel(context, AppText.generalChat)
        : '${_project!.title} / ${_localizedScopeTitle(context)}';
    PopupMenuItem<String> action(
      String value,
      String label,
      IconData icon, {
      bool enabled = true,
      bool destructive = false,
    }) => PopupMenuItem(
      value: value,
      enabled: enabled && !_busySending,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 19, color: destructive ? scheme.error : paper.ink),
          const SizedBox(width: 11),
          Flexible(
            child: UiText(
              label,
              style: TextStyle(color: destructive ? scheme.error : paper.ink),
            ),
          ),
        ],
      ),
    );
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          if (wideStudio) ...[
            IconButton(
              key: const ValueKey('ai-history-drawer-toggle'),
              visualDensity: VisualDensity.compact,
              tooltip: uiLabel(
                context,
                drawerOpen ? 'Hide History' : 'Show History',
              ),
              onPressed: () => setState(() => _historyDrawerOpen = !drawerOpen),
              icon: Icon(
                drawerOpen
                    ? Icons.view_sidebar_rounded
                    : Icons.view_sidebar_outlined,
                size: 19,
                color: drawerOpen ? paper.menuActiveInk : paper.inkMuted,
              ),
            ),
            const SizedBox(width: 4),
          ],
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('chat-scope-picker'),
                style: TextButton.styleFrom(
                  backgroundColor: paper.menuSurface,
                  foregroundColor: paper.ink,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(999),
                    side: BorderSide(color: paper.menuBorder),
                  ),
                ),
                onPressed: _busySending || _loadingProjects
                    ? null
                    : _chooseConversation,
                icon: Icon(
                  Icons.auto_stories_outlined,
                  size: 15.5,
                  color: scheme.primary,
                ),
                label: Text(
                  contextTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('chat-new-button'),
            tooltip: uiLabel(context, 'New Chat'),
            visualDensity: VisualDensity.compact,
            onPressed: _busySending || _restoringChat ? null : _newChat,
            icon: Icon(
              Icons.add_comment_outlined,
              size: 19.5,
              color: paper.inkMuted,
            ),
          ),
          CompactMoreMenu<String>(
            key: const ValueKey('chat-more-menu'),
            tooltip: uiLabel(context, 'Chat menu'),
            onSelected: _chatAction,
            itemBuilder: (_) => [
              action(
                'new',
                'New Chat',
                Icons.add_comment_outlined,
                enabled: !_restoringChat,
              ),
              action('history', 'Chat History', Icons.history_rounded),
              action(
                'rename',
                'Rename Chat',
                Icons.drive_file_rename_outline,
                enabled: _turns.isNotEmpty,
              ),
              action(
                'delete',
                'Delete Chat',
                Icons.delete_outline_rounded,
                enabled: _chatId != null,
                destructive: true,
              ),
              const PopupMenuDivider(),
              action(
                'projects',
                'Manage Projects',
                Icons.folder_special_outlined,
              ),
              action(
                'textbook',
                'Add Textbook',
                Icons.create_new_folder_outlined,
                enabled: _project != null,
              ),
              action(
                'transfer',
                'Import / Export',
                Icons.import_export_rounded,
                enabled: _project != null,
              ),
              action(
                'export',
                'Export Chat to Word',
                Icons.ios_share_rounded,
                enabled: _turns.isNotEmpty,
              ),
            ],
          ),
          if (!widget.embeddedInStudioShell)
            IconButton(
              tooltip: uiLabel(context, 'Close AI'),
              visualDensity: VisualDensity.compact,
              onPressed: () {
                if (_streaming) _stop();
                widget.onClose();
              },
              icon: Icon(Icons.close_rounded, size: 20, color: paper.inkMuted),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _syncHeaderState();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    final media = MediaQuery.of(context);
    final compact = media.size.height < 520;
    final ultraCompact = media.size.height < 360;
    final keyboardInset = media.viewInsets.bottom;
    final safeBottom = media.padding.bottom;
    final systemBottom = math.max(keyboardInset, safeBottom);
    final keyboardOpen =
        keyboardInset > 0 || (media.viewPadding.bottom > 0 && safeBottom == 0);
    final reducedCanvas =
        widget.host.settings.effectiveGlassEffects == 'reduced' ||
        media.disableAnimations;

    double? previousWidth;
    Widget? content;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (previousWidth == constraints.maxWidth && content != null) {
          return content!;
        }
        previousWidth = constraints.maxWidth;
        final dark = theme.brightness == Brightness.dark;
        final isMobileEmbedded =
            widget.embeddedInStudioShell &&
            (widget.shellIsMobile ?? (constraints.maxWidth < 768));
        final wideStudio = constraints.maxWidth >= 680 && !compact;
        final autoOpenThreshold = widget.embeddedInStudioShell ? 760.0 : 860.0;
        final drawerOpen =
            _aiSection == 'chat' &&
            wideStudio &&
            (_historyDrawerOpen ??
                (constraints.maxWidth >= autoOpenThreshold));
        final bodyWidth = drawerOpen
            ? math.max(0.0, constraints.maxWidth - 244.0)
            : constraints.maxWidth;
        final streamHorizontalPadding = compact
            ? 12.0
            : (bodyWidth < 400 ? 14.0 : (bodyWidth >= 960 ? 26.0 : 20.0));
        final streamMaxWidth = bodyWidth >= 880
            ? (bodyWidth - streamHorizontalPadding * 2).clamp(840.0, 1240.0)
            : 840.0;
        final isDesktopWidth = bodyWidth >= 768;
        final floatBottomGap = ultraCompact
            ? 4.0
            : (compact
                  ? 8.0
                  : (keyboardOpen ? 10.0 : (isDesktopWidth ? 16.0 : 14.0)));
        final composerBottomPad = systemBottom + floatBottomGap;

        final mainColumn = Column(
          children: [
            if (!widget.embeddedInStudioShell)
              _chatHeader(wideStudio: wideStudio, drawerOpen: drawerOpen),
            if (_pinNote && (_pinnedNoteTitle ?? '').isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 4.5,
                    ),
                    decoration: BoxDecoration(
                      color: paper.menuActiveFill,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: paper.menuActiveBorder),
                    ),
                    child: UiText(
                      'Focused on "$_pinnedNoteTitle"',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: paper.menuActiveInk,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            if (!widget.embeddedInStudioShell)
              Container(
                height: 1,
                color: paper.tokens.borderRgb.withValues(
                  alpha: dark ? 0.08 : 0.10,
                ),
              ),
            if (constraints.maxWidth >= 720 &&
                (!widget.embeddedInStudioShell || _project != null))
              _projectBar(),
            if (_imageDrafts.isNotEmpty) _buildImageDraftsStrip(paper, scheme),
            if (_preparingImage) const LinearProgressIndicator(minHeight: 2),
            if (!_preparingImage &&
                _imageDrafts.any(
                  (d) => d.image != null && d.imageDataUrl == null,
                ))
              TextButton.icon(
                onPressed: _prepareImage,
                icon: const Icon(Icons.refresh),
                label: const UiText('Retry Image Preparation'),
              ),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: NotificationListener<ScrollNotification>(
                      onNotification: (notification) {
                        if (notification is ScrollUpdateNotification ||
                            notification is ScrollEndNotification ||
                            notification is OverscrollNotification) {
                          if (notification.metrics.axis == Axis.vertical) {
                            final away = notification.metrics.extentAfter > 96;
                            if (away != _showLatest) {
                              setState(() => _showLatest = away);
                            }
                          }
                        }
                        return false;
                      },
                      child: _messageList(
                        context,
                        streamMaxWidth: streamMaxWidth,
                        horizontalPadding: streamHorizontalPadding,
                      ),
                    ),
                  ),
                  if (_showLatest)
                    Positioned(
                      right: 16,
                      bottom: 10,
                      child: RepaintBoundary(
                        child: Material(
                          color: Colors.transparent,
                          child: InkWell(
                            key: const ValueKey('ai-jump-latest'),
                            borderRadius: BorderRadius.circular(999),
                            onTap: _jumpToEnd,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: paper.menuSurface,
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: paper.menuBorder,
                                  width: 1.0,
                                ),
                                boxShadow: paper.menuShadows,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.keyboard_arrow_down_rounded,
                                      size: 16,
                                      color: scheme.primary,
                                    ),
                                    const SizedBox(width: 3),
                                    UiText(
                                      '回到最新',
                                      style: theme.textTheme.labelMedium
                                          ?.copyWith(
                                            color: scheme.primary,
                                            fontWeight: FontWeight.w600,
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
                ],
              ),
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _input,
              builder: (context, value, child) {
                final hasDraft =
                    value.text.trim().isNotEmpty ||
                    _imageDrafts.isNotEmpty ||
                    _tempAttachments.isNotEmpty ||
                    _tempRefs.isNotEmpty;
                final sendActive = _streaming || hasDraft;
                final sendBg = sendActive
                    ? (_streaming
                          ? (dark
                                ? const Color(0xFFE05252)
                                : const Color(0xFF1F2937))
                          : (dark
                                ? scheme.primary
                                : const Color(0xFF111827)))
                    : (dark ? const Color(0xFF1E2636) : paper.mistIce);
                final sendFg = sendActive
                    ? (_streaming
                          ? Colors.white
                          : (dark ? scheme.onPrimary : Colors.white))
                    : paper.inkSubtle;
                final sendButtonStyle = IconButton.styleFrom(
                  backgroundColor: sendBg,
                  foregroundColor: sendFg,
                  disabledBackgroundColor: sendBg,
                  disabledForegroundColor: sendFg,
                );

                final composerContent = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_tempRefs.isNotEmpty) _tempRefBar(),
                    if (_tempAttachments.isNotEmpty) _tempAttachmentsBar(),
                    _mentionBar(),
                    if (ultraCompact)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          _buildComposerPlusMenu(),
                          const SizedBox(width: 6),
                          Expanded(
                            child: TextField(
                              focusNode: _inputFocus,
                              controller: _input,
                              minLines: 1,
                              maxLines: 1,
                              style: TextStyle(
                                height: 1.3,
                                fontSize: 14.0,
                                color: paper.ink,
                              ),
                              textInputAction: TextInputAction.newline,
                              decoration: InputDecoration(
                                hintText: uiLabel(
                                  context,
                                  'Ask a question...',
                                ),
                                hintStyle: TextStyle(
                                  color: paper.inkSubtle,
                                  fontSize: 14.0,
                                ),
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                filled: false,
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 4,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          SizedBox(
                            width: 34,
                            height: 34,
                            child: IconButton.filled(
                              style: sendButtonStyle,
                              padding: EdgeInsets.zero,
                              iconSize: 18,
                              tooltip: uiLabel(
                                context,
                                _streaming
                                    ? AppText.stopGenerating
                                    : AppText.send,
                              ),
                              onPressed: _streaming
                                  ? _stop
                                  : _busySending
                                  ? null
                                  : _send,
                              icon: Icon(
                                _streaming
                                    ? Icons.stop_rounded
                                    : Icons.arrow_upward_rounded,
                              ),
                            ),
                          ),
                        ],
                      )
                    else ...[
                      TextField(
                        focusNode: _inputFocus,
                        controller: _input,
                        minLines: 1,
                        maxLines: compact ? 2 : 5,
                        style: TextStyle(
                          height: 1.45,
                          fontSize: compact ? 14.5 : 15.0,
                          color: paper.ink,
                        ),
                        textInputAction: TextInputAction.newline,
                        decoration: InputDecoration(
                          hintText: uiLabel(context, 'Ask a question...'),
                          hintStyle: TextStyle(
                            color: paper.inkSubtle,
                            fontSize: compact ? 14.5 : 15.0,
                            fontWeight: FontWeight.w400,
                          ),
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          filled: false,
                          isDense: true,
                          contentPadding: EdgeInsets.fromLTRB(
                            4,
                            compact ? 2 : 4,
                            4,
                            compact ? 4 : 8,
                          ),
                        ),
                      ),
                      SizedBox(height: compact ? 4 : 6),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          _buildComposerPlusMenu(),
                          const SizedBox(width: 6),
                          Expanded(
                            child: ListenableBuilder(
                              listenable: Listenable.merge([
                                widget.host.localModels,
                                widget.host.agentAccounts,
                              ]),
                              builder: (context, _) {
                                final activeResolved =
                                    _resolvedActiveChatModel();
                                final showThinking =
                                    activeResolved != null &&
                                    activeResolved.spec.supportsThinking;
                                final compactPills =
                                    bodyWidth < 430 || compact;
                                final usageSnap = _latestContextAndCacheUsage();
                                final textScaleNow =
                                    MediaQuery.textScalerOf(context).scale(14.0);
                                final showQuotaBadge =
                                    bodyWidth >= 360 &&
                                    textScaleNow <= 19.0 &&
                                    (activeResolved?.isAgent == true ||
                                        usageSnap.contextTokens > 0);
                                return Row(
                                  children: [
                                    Flexible(
                                      child: LlmModelQuickPill(
                                        key: const ValueKey(
                                          'ai-chat-model-switcher',
                                        ),
                                        host: widget.host,
                                        hasCloudApiKey: _hasCloudApiKey,
                                        hasGeminiApiKey: _hasGeminiApiKey,
                                        hasOpenAiApiKey: _hasOpenAiApiKey,
                                        hasClaudeApiKey: _hasClaudeApiKey,
                                        activeModelId: widget
                                            .host
                                            .settings
                                            .activeChatModelId,
                                        enabled: !_streaming && !_busySending,
                                        compact: compactPills,
                                        onSelected: _selectChatModel,
                                      ),
                                    ),
                                    AnimatedSize(
                                      duration: const Duration(
                                        milliseconds: 180,
                                      ),
                                      curve: Curves.easeOutCubic,
                                      alignment: Alignment.centerLeft,
                                      child: showThinking
                                          ? Padding(
                                              padding: const EdgeInsets.only(
                                                left: 6,
                                              ),
                                              child: LlmThinkingLevelPill(
                                                key: const ValueKey(
                                                  'ai-chat-thinking-switcher',
                                                ),
                                                modelId: activeResolved.id,
                                                dynamicSpec:
                                                    activeResolved.spec,
                                                selectedLevel: widget
                                                    .host
                                                    .settings
                                                    .chatThinkingLevelFor(
                                                      activeResolved.id,
                                                      dynamicSpec:
                                                          activeResolved.spec,
                                                    ),
                                                enabled:
                                                    !_streaming &&
                                                    !_busySending,
                                                compact: compactPills,
                                                onSelected: (level) =>
                                                    _selectChatThinkingLevel(
                                                      activeResolved.id,
                                                      level,
                                                      dynamicSpec:
                                                          activeResolved.spec,
                                                    ),
                                              ),
                                            )
                                          : const SizedBox.shrink(),
                                    ),
                                    if (widget.host.session.markdown != null &&
                                        bodyWidth >= 660)
                                      Padding(
                                        padding: const EdgeInsets.only(left: 8),
                                        child: FilterChip(
                                          visualDensity: VisualDensity.compact,
                                          avatar: const Icon(
                                            Icons.attach_file_rounded,
                                            size: 15,
                                          ),
                                          label: const UiText(
                                            AppText
                                                .confirmReferencesBeforeSending,
                                          ),
                                          selected: _useContext,
                                          onSelected: _streaming
                                              ? null
                                              : (v) => setState(
                                                  () => _useContext = v,
                                                ),
                                        ),
                                      ),
                                    if (showQuotaBadge) ...[
                                      const Spacer(),
                                      Padding(
                                        padding: const EdgeInsets.only(left: 6),
                                        child: AiContextQuotaPill(
                                          host: widget.host,
                                          activeModel: activeResolved,
                                          contextTokens:
                                              usageSnap.contextTokens,
                                          cachedTokens: usageSnap.cachedTokens,
                                          compact: bodyWidth < 520 || compact,
                                        ),
                                      ),
                                    ],
                                  ],
                                );
                              },
                            ),
                          ),
                          const SizedBox(width: 6),
                          SpringPressScale(
                            enabled: _streaming || !_busySending,
                            pressedScale: 0.92,
                            child: SizedBox(
                              width: 36,
                              height: 36,
                              child: IconButton.filled(
                                style: sendButtonStyle,
                                padding: EdgeInsets.zero,
                                iconSize: 19,
                                tooltip: uiLabel(
                                  context,
                                  _streaming
                                      ? AppText.stopGenerating
                                      : AppText.send,
                                ),
                                onPressed: _streaming
                                    ? _stop
                                    : _busySending
                                    ? null
                                    : _send,
                                icon: Icon(
                                  _streaming
                                      ? Icons.stop_rounded
                                      : Icons.arrow_upward_rounded,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                );

                final pod = PureCloudOpticalSurface(
                  key: const ValueKey('ai-floating-input-pod'),
                  radius: ultraCompact ? 18 : (compact ? 20 : 24),
                  tier: PureCloudOpticalTier.elevated,
                  hovered: hasDraft,
                  padding: EdgeInsets.fromLTRB(
                    ultraCompact ? 8 : (compact ? 12 : 14),
                    ultraCompact ? 4 : (compact ? 8 : 11),
                    ultraCompact ? 8 : (compact ? 10 : 12),
                    ultraCompact ? 4 : (compact ? 8 : 10),
                  ),
                  child: composerContent,
                );

                return Padding(
                  key: const ValueKey('ai-composer-dock'),
                  padding: EdgeInsets.fromLTRB(
                    streamHorizontalPadding,
                    4,
                    streamHorizontalPadding,
                    composerBottomPad,
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: streamMaxWidth),
                      child: SizedBox(width: double.infinity, child: pod),
                    ),
                  ),
                );
              },
            ),
          ],
        );

        final framedMainColumn = widget.embeddedInStudioShell && wideStudio
            ? Padding(
                padding: EdgeInsets.fromLTRB(drawerOpen ? 0 : 10, 4, 10, 10),
                child: PureCloudOpticalSurface(
                  radius: 26,
                  tier: PureCloudOpticalTier.stage,
                  child: mainColumn,
                ),
              )
            : mainColumn;

        final activeBody = !isMobileEmbedded && _aiSection == 'history'
            ? _buildHistoryArchiveView(context, maxWidth: constraints.maxWidth)
            : (drawerOpen
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _historyDrawer(context),
                        Expanded(child: framedMainColumn),
                      ],
                    )
                  : framedMainColumn);

        final bodyShell = Material(
          type: MaterialType.transparency,
          child: Padding(
            padding: EdgeInsets.only(
              top: isMobileEmbedded ? 0 : media.padding.top,
            ),
            child: activeBody,
          ),
        );

        return content = widget.embeddedInStudioShell
            ? bodyShell
            : LiquidAmbientCanvas(
                slot: 'assistant',
                reduced: reducedCanvas,
                child: bodyShell,
              );
      },
    );
  }

  Widget _buildComposerPlusMenu() {
    final paper = PaperPalette.of(context);
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return SizedBox(
      width: 34,
      height: 34,
      child: PopupMenuButton<String>(
        key: const ValueKey('ai-composer-plus-menu'),
        tooltip: uiLabel(context, 'More'),
        padding: EdgeInsets.zero,
        position: PopupMenuPosition.over,
        offset: const Offset(0, -196),
        color: paper.menuSurface,
        surfaceTintColor: Colors.transparent,
        elevation: dark ? 10 : 8,
        shadowColor: dark ? Colors.black : const Color(0x282B3B6B),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: paper.menuBorder, width: 1.0),
        ),
        icon: Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: dark ? const Color(0xFF1E2636) : paper.mistIce,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: paper.menuBorder),
          ),
          alignment: Alignment.center,
          child: Icon(Icons.add_rounded, size: 19, color: paper.ink),
        ),
        onSelected: (action) {
          switch (action) {
            case 'photo':
              _capturePhoto();
            case 'images':
              _pickImages();
            case 'file':
              _attachFile();
            case 'temp_ref':
              _pickTempReference();
            case 'mindmap_prompt':
              final zh = Localizations.localeOf(context).languageCode == 'zh';
              final template = buildExternalAiGeneratePrompt(
                _input.text.trim(),
                chinese: zh,
              );
              _input.text = template;
              _input.selection = TextSelection.collapsed(
                offset: template.length,
              );
              _inputFocus.requestFocus();
            case 'toggle_context':
              setState(() => _useContext = !_useContext);
          }
        },
        itemBuilder: (context) => [
          PopupMenuItem<String>(
            value: 'photo',
            enabled: !_busySending,
            child: Row(
              children: [
                Icon(Icons.photo_camera_outlined, size: 18, color: paper.ink),
                const SizedBox(width: 10),
                const Flexible(child: UiText('Take photo')),
              ],
            ),
          ),
          PopupMenuItem<String>(
            value: 'images',
            enabled: !_busySending,
            child: Row(
              children: [
                Icon(Icons.photo_library_outlined, size: 18, color: paper.ink),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    Localizations.localeOf(context).languageCode == 'zh'
                        ? '选择图片（最多 $maxAiImageAttachments 张）'
                        : 'Select images (up to $maxAiImageAttachments)',
                  ),
                ),
              ],
            ),
          ),
          PopupMenuItem<String>(
            value: 'file',
            enabled: !_busySending,
            child: Row(
              children: [
                Icon(Icons.attach_file_rounded, size: 18, color: paper.ink),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    Localizations.localeOf(context).languageCode == 'zh'
                        ? '添加附件（最多 $maxAiFileAttachments 个）'
                        : 'Attach files (up to $maxAiFileAttachments)',
                  ),
                ),
              ],
            ),
          ),
          PopupMenuItem<String>(
            value: 'mindmap_prompt',
            enabled: !_busySending,
            child: Row(
              children: [
                Icon(Icons.account_tree_outlined, size: 18, color: paper.ink),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    Localizations.localeOf(context).languageCode == 'zh'
                        ? '生成可编辑脑图大纲'
                        : 'Generate Editable Mind Map',
                  ),
                ),
              ],
            ),
          ),
          if (_project != null)
            PopupMenuItem<String>(
              value: 'temp_ref',
              enabled: !_streaming,
              child: Row(
                children: [
                  Icon(Icons.library_add_outlined, size: 18, color: paper.ink),
                  const SizedBox(width: 10),
                  const Flexible(
                    child: UiText(
                      "Reference Textbook Without Switching Folders",
                    ),
                  ),
                ],
              ),
            ),
          if (widget.host.session.markdown != null)
            PopupMenuItem<String>(
              value: 'toggle_context',
              enabled: !_streaming,
              child: Row(
                children: [
                  Icon(
                    _useContext
                        ? Icons.check_circle_rounded
                        : Icons.circle_outlined,
                    size: 18,
                    color: _useContext ? scheme.primary : paper.inkMuted,
                  ),
                  const SizedBox(width: 10),
                  const Flexible(
                    child: UiText(AppText.confirmReferencesBeforeSending),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _tempRefBar() {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final ref in _tempRefs)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: InputChip(
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  avatar: const Icon(Icons.link_rounded, size: 15),
                  label: UiText(
                    "Temporary · ${ref.label}",
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                  onDeleted: () => setState(() => _tempRefs.remove(ref)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _retrievalDiagnostics(Map data) {
    final sources = data['sources'] is List ? data['sources'] as List : const [];
    final truncated = data['truncated'] == true;
    final referenceOnly = data['referenceOnly'] == true;
    final summary =
        '检索诊断 · 候选 ${data['candidates'] ?? 0} · 采用 ${data['selected'] ?? 0}'
        ' · ${data['evidenceChars'] ?? 0} 字'
        '${truncated ? ' · 已按预算截断' : ''}'
        '${referenceOnly ? ' · 仅参考文献题录' : ''}';
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Material(
        type: MaterialType.transparency,
        child: ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(left: 4, bottom: 6),
          dense: true,
          title: UiText(summary, style: const TextStyle(fontSize: 12)),
          children: [
            for (final item in sources)
              if (item is Map)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Builder(
                    builder: (context) {
                      final zh =
                          Localizations.localeOf(context).languageCode == 'zh';
                      final text = zh
                          ? '${item['fileName'] ?? item['fileId'] ?? ''}'
                                ' · ${item['mode'] ?? ''}'
                                ' · 解析 ${item['parseState'] ?? ''}'
                                ' · 页 ${item['pagesRead'] ?? 0}/${item['totalPages'] ?? 0}'
                                ' · 候选 ${item['candidates'] ?? 0}'
                                ' · 采用 ${item['selected'] ?? 0}'
                                ' · ${item['chars'] ?? 0} 字'
                                '${item['referenceOnly'] == true ? ' · 仅题录' : ''}'
                                '${item['message'] is String && (item['message'] as String).isNotEmpty ? ' · ${item['message']}' : ''}'
                          : '${item['fileName'] ?? item['fileId'] ?? ''}'
                                ' · ${item['mode'] ?? ''}'
                                ' · parsed ${item['parseState'] ?? ''}'
                                ' · pages ${item['pagesRead'] ?? 0}/${item['totalPages'] ?? 0}'
                                ' · candidates ${item['candidates'] ?? 0}'
                                ' · selected ${item['selected'] ?? 0}'
                                ' · ${item['chars'] ?? 0} chars'
                                '${item['referenceOnly'] == true ? ' · metadata only' : ''}'
                                '${item['message'] is String && (item['message'] as String).isNotEmpty ? ' · ${item['message']}' : ''}';
                      return Text(text, style: const TextStyle(fontSize: 11));
                    },
                  ),
                ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => Clipboard.setData(
                  ClipboardData(text: const JsonEncoder.withIndent('  ').convert(data)),
                ),
                icon: const Icon(Icons.copy_rounded, size: 14),
                label: const UiText('复制检索诊断', style: TextStyle(fontSize: 11)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildImageDraftsStrip(PaperPalette paper, ColorScheme scheme) {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    return Padding(
      key: const ValueKey('ai-image-drafts-strip'),
      padding: const EdgeInsets.fromLTRB(14, 6, 8, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.photo_library_outlined, size: 14, color: scheme.primary),
              const SizedBox(width: 6),
              Text(
                chinese
                    ? '已引用图片 ${_imageDrafts.length}/$maxAiImageAttachments'
                    : 'Images ${_imageDrafts.length}/$maxAiImageAttachments',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: paper.inkMuted,
                ),
              ),
              const Spacer(),
              if (_imageDrafts.length > 1)
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: () => setState(() => _imageDrafts.clear()),
                  child: Text(
                    chinese ? '全部清除' : 'Clear all',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < _imageDrafts.length; i++)
                  _buildSingleImageThumb(i, _imageDrafts[i], paper, scheme),
                if (_imageDrafts.length < maxAiImageAttachments)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: _busySending ? null : _pickImages,
                      child: Container(
                        width: 56,
                        height: 56,
                        decoration: BoxDecoration(
                          color: paper.subtleFill,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: paper.listDividerSoft),
                        ),
                        child: Icon(
                          Icons.add_photo_alternate_outlined,
                          size: 20,
                          color: paper.inkMuted,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSingleImageThumb(
    int index,
    ScanAiDraft draft,
    PaperPalette paper,
    ColorScheme scheme,
  ) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _openImageDraftActions(index),
            child: Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: paper.subtleFill,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: paper.listDividerSoft),
              ),
              clipBehavior: Clip.antiAlias,
              child: draft.image != null
                  ? Image.memory(
                      draft.image!,
                      width: 56,
                      height: 56,
                      fit: BoxFit.cover,
                      cacheWidth: 160,
                    )
                  : Center(
                      child: Icon(
                        Icons.text_snippet_outlined,
                        size: 22,
                        color: scheme.primary,
                      ),
                    ),
            ),
          ),
          Positioned(
            right: -5,
            top: -5,
            child: GestureDetector(
              onTap: () => setState(() => _imageDrafts.removeAt(index)),
              child: Container(
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  color: paper.ink,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.close_rounded,
                  size: 12,
                  color: paper.surface,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openImageDraftActions(int index) async {
    if (index < 0 || index >= _imageDrafts.length) return;
    final draft = _imageDrafts[index];
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final action = await showRecordingActions<String>(
      context,
      title: chinese ? '图片 ${index + 1}' : 'Image ${index + 1}',
      subtitle: draft.text.isNotEmpty
          ? '已识别 ${draft.text.length} 字'
          : draft.description,
      actions: [
        if (draft.image != null)
          const RecordingAction(
            'view',
            Icons.zoom_in_rounded,
            'View Image',
            localizeTitle: true,
          ),
        if (draft.image != null)
          const RecordingAction(
            'crop',
            Icons.crop_rounded,
            'Crop image',
            localizeTitle: true,
          ),
        if (draft.image != null)
          const RecordingAction(
            'ocr',
            Icons.document_scanner_outlined,
            'Recognize text',
            localizeTitle: true,
          ),
        if (draft.text.isNotEmpty)
          const RecordingAction(
            'copy',
            Icons.copy_rounded,
            'Copy recognized text',
            localizeTitle: true,
          ),
        const RecordingAction(
          'save_note',
          Icons.note_add_outlined,
          'Save OCR to Notes',
          localizeTitle: true,
        ),
        RecordingAction(
          'remove',
          Icons.delete_outline_rounded,
          chinese ? '移除图片' : 'Remove Image',
          destructive: true,
          localizeTitle: false,
        ),
      ],
    );
    if (!mounted || action == null || index >= _imageDrafts.length) return;
    switch (action) {
      case 'view':
        if (draft.image != null) {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => NoteImageViewer(bytes: draft.image!),
            ),
          );
        }
      case 'crop':
        if (draft.image != null) {
          await _usePickedImage(draft.image!, replaceIndex: index);
        }
      case 'ocr':
        await _recognizeDraft(index);
      case 'copy':
        await _copyDraftText(index);
      case 'save_note':
        await _saveDraftToNotes(index);
      case 'remove':
        setState(() => _imageDrafts.removeAt(index));
    }
  }

  Widget _tempAttachmentsBar() {
    final chinese = Localizations.localeOf(context).languageCode == 'zh';
    final paper = PaperPalette.of(context);
    return Padding(
      key: const ValueKey('ai-temp-attachments-bar'),
      padding: const EdgeInsets.only(bottom: 4),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Text(
                chinese
                    ? '附件 ${_tempAttachments.length}/$maxAiFileAttachments'
                    : '${_tempAttachments.length}/$maxAiFileAttachments',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: paper.inkMuted,
                ),
              ),
            ),
            for (var i = 0; i < _tempAttachments.length; i++)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: InputChip(
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  avatar: Icon(
                    _tempAttachments[i].kind == 'pdf'
                        ? Icons.picture_as_pdf_outlined
                        : Icons.description_outlined,
                    size: 15,
                  ),
                  label: Text(
                    _tempAttachments[i].name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onDeleted: () =>
                      setState(() => _tempAttachments.removeAt(i)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _capturePhoto() async {
    try {
      final image = await ScanService().pick(camera: true);
      if (image == null || !mounted) return;
      await _usePickedImage(await File(image.path).readAsBytes());
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<Uint8List> _readPickedFileBytes(PlatformFile file) async {
    if (file.bytes != null) return file.bytes!;
    if (file.path != null && file.path!.isNotEmpty) {
      return File(file.path!).readAsBytes();
    }
    if (file.readStream != null) {
      final builder = BytesBuilder(copy: false);
      await for (final chunk in file.readStream!) {
        builder.add(chunk);
      }
      return builder.takeBytes();
    }
    throw StateError('无法读取文件：${file.name}');
  }

  Future<void> _pickImages() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.image,
      allowMultiple: true,
      allowCompression: false,
      withData: false,
      withReadStream: true,
    );
    if (result == null || result.files.isEmpty || !mounted) return;
    if (result.files.length == 1 && _imageDrafts.isEmpty) {
      try {
        final bytes = await _readPickedFileBytes(result.files.single);
        if (!mounted) return;
        await _usePickedImage(bytes);
      } catch (e) {
        if (mounted) setState(() => _error = '$e');
      }
      return;
    }

    final drafts = <ScanAiDraft>[];
    for (final file in result.files) {
      try {
        final bytes = await _readPickedFileBytes(file);
        drafts.add(
          ScanAiDraft(
            image: bytes,
            description: file.name,
            text: '',
          ),
        );
      } catch (e) {
        if (mounted) setState(() => _error = '$e');
      }
    }
    if (mounted && drafts.isNotEmpty) {
      _addImageDrafts(drafts);
    }
  }

  Future<void> _attachFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const [
        'pdf',
        'md',
        'markdown',
        'txt',
        'docx',
        'png',
        'jpg',
        'jpeg',
        'webp',
      ],
      allowMultiple: true,
      withData: false,
      withReadStream: true,
    );
    if (result == null || result.files.isEmpty || !mounted) return;

    final imageFiles = <PlatformFile>[];
    final docFiles = <PlatformFile>[];
    for (final file in result.files) {
      final name = file.name.toLowerCase();
      if (name.endsWith('.png') ||
          name.endsWith('.jpg') ||
          name.endsWith('.jpeg') ||
          name.endsWith('.webp')) {
        imageFiles.add(file);
      } else {
        docFiles.add(file);
      }
    }

    if (imageFiles.length == 1 && docFiles.isEmpty && _imageDrafts.isEmpty) {
      try {
        final bytes = await _readPickedFileBytes(imageFiles.single);
        if (mounted) await _usePickedImage(bytes);
      } catch (e) {
        if (mounted) setState(() => _error = '$e');
      }
    } else if (imageFiles.isNotEmpty) {
      final drafts = <ScanAiDraft>[];
      for (final file in imageFiles) {
        try {
          final bytes = await _readPickedFileBytes(file);
          drafts.add(
            ScanAiDraft(image: bytes, description: file.name, text: ''),
          );
        } catch (e) {
          if (mounted) setState(() => _error = '$e');
        }
      }
      if (mounted && drafts.isNotEmpty) _addImageDrafts(drafts);
    }

    if (docFiles.isEmpty || !mounted) return;
    final addedAttachments = <_TempAttachment>[];
    final remainingSlots = maxAiFileAttachments - _tempAttachments.length;
    if (remainingSlots <= 0) {
      _showAttachmentHint('附件最多引用 $maxAiFileAttachments 个，已达到上限。');
      return;
    }

    for (final file in docFiles.take(remainingSlots)) {
      try {
        final att = await _extractTemporaryAttachment(file);
        if (att != null) addedAttachments.add(att);
      } catch (e) {
        if (mounted) setState(() => _error = '$e');
      }
    }
    if (!mounted) return;
    if (addedAttachments.isNotEmpty) {
      _addTempAttachments(addedAttachments);
    }
    if (docFiles.length > remainingSlots) {
      _showAttachmentHint(
        '附件最多引用 $maxAiFileAttachments 个，已保留前 $maxAiFileAttachments 个，超出部分已忽略。',
      );
    }
  }

  Future<void> _usePickedImage(Uint8List bytes, {int? replaceIndex}) async {
    final edited = await Navigator.of(context).push<ScanImageEditResult>(
      MaterialPageRoute<ScanImageEditResult>(
        builder: (_) => ScanImageEditor(bytes: bytes),
      ),
    );
    if (!mounted) return;
    final image = edited?.bytes ?? bytes;
    if (replaceIndex != null &&
        replaceIndex >= 0 &&
        replaceIndex < _imageDrafts.length) {
      setState(() {
        _imageDrafts[replaceIndex] = ScanAiDraft(
          image: image,
          description: _imageDrafts[replaceIndex].description,
          text: _imageDrafts[replaceIndex].text,
          noteTitle: _imageDrafts[replaceIndex].noteTitle,
        );
        _error = '';
      });
      unawaited(_prepareImage());
      return;
    }
    _addImageDrafts([
      ScanAiDraft(
        image: image,
        description: 'Photo attached in the assistant',
        text: '',
      ),
    ]);
  }

  Future<_TempAttachment?> _extractTemporaryAttachment(
    PlatformFile file,
  ) async {
    final lower = file.name.toLowerCase();
    if (lower.endsWith('.pdf')) {
      if (file.path != null && file.path!.isNotEmpty) {
        return _extractPdfAttachment(File(file.path!), file.name);
      }
      LocalPdfFile? staged;
      try {
        final stream = await streamForPickedPdf(
          path: file.path,
          readStream: file.readStream,
          bytes: file.bytes,
        );
        final dir = await pdfTemporaryDirectory();
        final temp = File(
          '${dir.path}/import-${DateTime.now().microsecondsSinceEpoch}.pdf',
        );
        staged = LocalPdfFile(temp, temporary: true);
        final sink = temp.openWrite();
        try {
          await sink.addStream(stream);
          await sink.flush();
        } finally {
          await sink.close();
        }
        return await _extractPdfAttachment(temp, file.name);
      } finally {
        await staged?.dispose();
      }
    }

    final bytes = await _readPickedFileBytes(file);
    String excerpt;
    String kind;
    if (lower.endsWith('.docx')) {
      kind = 'docx';
      final doc = readDocx(bytes);
      final buf = StringBuffer();
      for (final block in doc.blocks) {
        if (block is ParagraphBlock) {
          final text = plainInlines(block.inlines).trim();
          if (text.isNotEmpty) buf.writeln(text);
        } else if (block is ListItemBlock) {
          final text = plainInlines(block.inlines).trim();
          if (text.isNotEmpty) buf.writeln('- $text');
        } else if (block is QuoteBlock) {
          final text = plainInlines(block.inlines).trim();
          if (text.isNotEmpty) buf.writeln('> $text');
        } else if (block is TableBlock) {
          for (final row in block.rows) {
            final cells = row
                .map((c) => plainInlines(c.inlines).trim())
                .toList();
            if (cells.any((c) => c.isNotEmpty)) {
              buf.writeln(cells.join(' | '));
            }
          }
        }
      }
      excerpt = buf.toString().trim();
      if (excerpt.isEmpty) excerpt = doc.preview.trim();
    } else {
      kind = lower.endsWith('.md') || lower.endsWith('.markdown')
          ? 'markdown'
          : 'text';
      excerpt = utf8.decode(bytes, allowMalformed: true).trim();
    }
    if (excerpt.isEmpty) {
      throw StateError('附件「${file.name}」未读取到可用文本内容');
    }
    return _TempAttachment(
      name: file.name,
      kind: kind,
      excerpt: excerpt.length > 6000
          ? '${excerpt.substring(0, 6000)}…'
          : excerpt,
    );
  }

  Future<_TempAttachment?> _extractPdfAttachment(File file, String name) async {
    final snippet = await extractPdfTextSnippetFromFile(
      file.path,
      maxPages: 12,
      maxChars: 6000,
    );
    if (snippet.text.isEmpty) {
      throw StateError(
        'PDF「$name」未提取到可直接读取的文字层（可能是扫描件），可使用扫描 OCR 识别后再提问。',
      );
    }
    return _TempAttachment(
      name: name,
      kind: 'pdf',
      excerpt: snippet.text,
    );
  }

  Future<void> _copyDraftText(int index) async {
    if (index < 0 || index >= _imageDrafts.length) return;
    final text = _imageDrafts[index].text;
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: UiText('Copy recognized text')),
      );
    }
  }

  Future<void> _recognizeDraft(int index) async {
    if (index < 0 || index >= _imageDrafts.length) return;
    final draft = _imageDrafts[index];
    if (draft.image == null) return;
    setState(() => _preparingImage = true);
    try {
      final saved = await ScanService().saveEdited(draft.image!);
      final recognized = await ScanService().recognize(saved);
      if (!mounted) return;
      final currentIdx = _imageDrafts.indexWhere((d) => identical(d, draft));
      if (currentIdx >= 0) {
        setState(() {
          _imageDrafts[currentIdx] = ScanAiDraft(
            image: draft.image,
            imageDataUrl: draft.imageDataUrl,
            text: recognized.text,
            description: draft.description,
            noteTitle: draft.noteTitle,
          );
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _preparingImage = false);
    }
  }

  Future<void> _saveDraftToNotes(int index) async {
    if (index < 0 || index >= _imageDrafts.length) return;
    final draft = _imageDrafts[index];
    final notebook = widget.host.library.notebook ?? '';
    try {
      final blocks = <Block>[
        if (draft.text.trim().isNotEmpty)
          ParagraphBlock(inlines: [TextRun(draft.text.trim())]),
      ];
      if (draft.image != null) {
        final src = await NoteImages(
          widget.host.library.repo.fs,
          notebook,
        ).add(draft.image!, original: draft.image);
        blocks.insert(0, ImageBlock(src: src, alt: 'scan'));
      }
      final entry = await widget.host.library.repo.createNote(
        notebook,
        title: 'AI image',
      );
      final parsed = parseNoteSource(
        await widget.host.library.repo.fs.readString(entry.relativePath),
      );
      final now = DateTime.now().toIso8601String();
      await widget.host.library.repo.fs.writeStringAtomic(
        entry.relativePath,
        writeNoteSource(
          fields: {...parsed.fields, 'title': 'AI image', 'updated': now},
          blocks: blocks,
        ),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: UiText('Save OCR to Notes')),
        );
      }
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Widget _mentionBar() {
    final folders = _project?.folders ?? const <ProjectFolder>[];
    final suggestions = folderMentionSuggestions(_input.text, folders);
    if (suggestions.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (final folder in suggestions)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ActionChip(
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  avatar: const Icon(Icons.menu_book_outlined, size: 15),
                  label: Text(
                    '@${folder.title}',
                    style: theme.textTheme.bodySmall,
                  ),
                  onPressed: () => _selectMention(folder),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _selectMention(ProjectFolder folder) async {
    final folders = _project?.folders ?? const <ProjectFolder>[];
    final completed = completeFolderMention(_input.text, folder, folders);
    _input.text = completed;
    _input.selection = TextSelection.collapsed(offset: completed.length);
    await _switchToFolder(folder);
  }

  Widget _projectBar() {
    // A determinate-free spinner here would animate forever in widget tests
    // (and any frame-time budget), so the loading state stays static.
    if (_loadingProjects) return const SizedBox(height: 2);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final project = _project;
    return Container(
      key: const ValueKey('ai-project-bar'),
      padding: const EdgeInsets.fromLTRB(10, 4, 8, 4),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: paper.listDividerSoft)),
      ),
      child: Row(
        children: [
          TextButton.icon(
            key: const ValueKey('ai-project-switcher'),
            onPressed: _chooseProject,
            icon: Icon(
              Icons.folder_special_outlined,
              size: 16.5,
              color: project != null ? scheme.primary : paper.inkMuted,
            ),
            label: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: project != null
                  ? Text(
                      project.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    )
                  : UiText(
                      AppText.manageProjects,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: paper.inkMuted,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  if (project == null)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: UiText(
                        AppText.noProject,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: paper.inkMuted,
                        ),
                      ),
                    )
                  else ...[
                    const SizedBox(width: 4),
                    ActionChip(
                      key: const ValueKey('ai-project-materials-btn'),
                      avatar: Icon(
                        Icons.description_outlined,
                        size: 15,
                        color: scheme.primary,
                      ),
                      label: Text(
                        project.materials.isEmpty
                            ? (zh ? '导入资料' : 'Import files')
                            : (zh
                                  ? '项目资料 (${project.materials.length})'
                                  : 'Files (${project.materials.length})'),
                      ),
                      visualDensity: VisualDensity.compact,
                      labelStyle: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: paper.ink,
                      ),
                      onPressed: _busySending
                          ? null
                          : () => _openProjectMaterialsDialog(project),
                    ),
                    const SizedBox(width: 6),
                    FilterChip(
                      key: const ValueKey('ai-project-source-only-toggle'),
                      visualDensity: VisualDensity.compact,
                      showCheckmark: false,
                      avatar: Icon(
                        project.sourceOnly
                            ? Icons.menu_book_outlined
                            : Icons.auto_awesome_outlined,
                        size: 14.5,
                        color: project.sourceOnly
                            ? scheme.primary
                            : paper.inkMuted,
                      ),
                      label: Text(
                        project.sourceOnly
                            ? (zh ? '仅根据资料' : 'Materials only')
                            : (zh ? '资料 + 记忆' : 'Materials + memory'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: project.sourceOnly
                              ? scheme.primary
                              : paper.inkMuted,
                        ),
                      ),
                      selected: project.sourceOnly,
                      onSelected: _busySending
                          ? null
                          : (_) => unawaited(_toggleProjectSourceOnly(project)),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (_projectError != null)
            IconButton(
              tooltip: uiLabel(
                context,
                "Some projects could not be read: $_projectError",
              ),
              visualDensity: VisualDensity.compact,
              onPressed: () => showDialog<void>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const UiText("Some Projects Could Not Be Read"),
                  content: Text(
                    "${uiLabel(context, _projectError!)}\n\n${uiLabel(context, 'Original files are unchanged. The data may require a newer version or may be damaged.')}",
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const UiText(AppText.ok),
                    ),
                  ],
                ),
              ),
              icon: Icon(
                Icons.error_outline_rounded,
                size: 20,
                color: scheme.error,
              ),
            ),
          if (project != null)
            IconButton(
              tooltip: uiLabel(context, AppText.importExport),
              visualDensity: VisualDensity.compact,
              onPressed: _projectTransfer,
              icon: Icon(
                Icons.import_export_rounded,
                size: 18,
                color: paper.inkMuted,
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _projectTransfer() async {
    final project = _project;
    if (project == null) return;
    final action = await showRecordingActions<String>(
      context,
      title: "Project: ${project.title}",
      subtitle: "Versioned ZIP archives include checksums and can be restored on another device",
      actions: const [
        RecordingAction(
          'export',
          Icons.archive_outlined,
          "Export Project ZIP",
          description: "Includes books, notes, chats and progress",
          localizeTitle: true,
          localizeDescription: true,
        ),
        RecordingAction(
          'import',
          Icons.unarchive_outlined,
          "Import ZIP",
          description: "Preview conflicts before restoring a Book, AI project or full vault",
          localizeTitle: true,
          localizeDescription: true,
        ),
      ],
      localizeSubtitle: true,
    );
    if (action == null || !mounted) return;
    final transfer = LibraryTransfer(widget.host.library);
    try {
      if (action == 'export') {
        await transfer.exportProject(context, project.id, project.title);
      } else {
        await transfer.restore(context);
        await _reloadProjects();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: UiText("Action failed: $error")));
      }
    }
  }

  List<Map<String, dynamic>> _citationsForBubble(_Turn turn) {
    final idx = _turns.indexOf(turn);
    if (turn.role == 'assistant') {
      final own = turn.extra['citations'];
      if (own is List && own.isNotEmpty) {
        return [
          for (final item in own)
            if (item is Map) Map<String, dynamic>.from(item),
        ];
      }
      if (idx > 0 && _turns[idx - 1].role == 'user') {
        final prev = _turns[idx - 1].extra['citations'];
        if (prev is List && prev.isNotEmpty) {
          return [
            for (final item in prev)
              if (item is Map) Map<String, dynamic>.from(item),
          ];
        }
      }
      return const [];
    }
    // User bubble: only render citations if there is no following assistant
    // turn hoisting them.
    if (idx >= 0 &&
        idx + 1 < _turns.length &&
        _turns[idx + 1].role == 'assistant') {
      return const [];
    }
    final own = turn.extra['citations'];
    if (own is List && own.isNotEmpty) {
      return [
        for (final item in own)
          if (item is Map) Map<String, dynamic>.from(item),
      ];
    }
    return const [];
  }

  String _formatCitationChipLabel(Map<String, dynamic> item) {
    final rawName = '${item['fileName'] ?? ''}'.trim();
    var displayName = rawName;
    if (rawName.runes.length > 20) {
      var stem = rawName.replaceFirst(RegExp(r'\.pdf$', caseSensitive: false), '');
      stem = stem.replaceFirst(RegExp(r'\s*[\(（]\d+[\)）]$'), '').trim();
      final chars = stem.runes.toList();
      displayName = chars.length > 13
          ? '${String.fromCharCodes(chars.take(13))}…'
          : stem;
    }
    final page = item['page'];
    final pageEnd = item['pageEnd'];
    final span = pageEnd is int && page is int && pageEnd > page
        ? '$page-$pageEnd'
        : '${page ?? ''}';
    final printed = item['printedPage'] is String &&
            (item['printedPage'] as String).isNotEmpty
        ? ' · ${item['printedPage']}'
        : '';
    return '$displayName p.$span$printed';
  }

  Widget _buildCitationSourceHeader(
    List<Map<String, dynamic>> citations,
    ThemeData theme,
    ColorScheme scheme,
    bool dark,
  ) {
    final paper = PaperPalette.of(context);
    final valid = [
      for (final item in citations)
        if (item['path'] is String && (item['path'] as String).isNotEmpty) item,
    ];
    if (valid.isEmpty) return const SizedBox.shrink();

    final headerText = valid.length == 1
        ? '引用源头 · 点击跳转对应页并荧光标记'
        : '引用源头 (${valid.length}) · 点击跳转对应页并荧光标记';

    return Container(
      key: const ValueKey('ai-top-citation-sources'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      decoration: BoxDecoration(
        color: paper.subtleFill,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: scheme.primary.withValues(alpha: dark ? 0.28 : 0.18),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.auto_fix_high_rounded,
                size: 14,
                color: scheme.primary,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  headerText,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: paper.inkMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < valid.length; i++)
                  Padding(
                    padding: EdgeInsets.only(
                      right: i == valid.length - 1 ? 0 : 6,
                    ),
                    child: ActionChip(
                      visualDensity: const VisualDensity(
                        horizontal: -2,
                        vertical: -3,
                      ),
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 0,
                      ),
                      labelStyle: const TextStyle(fontSize: 12),
                      backgroundColor: valid[i]['citedInAnswer'] == true
                          ? paper.sheet
                          : paper.subtleFill,
                      side: BorderSide(
                        color: valid[i]['citedInAnswer'] == true
                            ? scheme.primary.withValues(
                                alpha: dark ? 0.58 : 0.52,
                              )
                            : paper.hairline,
                      ),
                      avatar: Icon(
                        Icons.menu_book_outlined,
                        size: 14,
                        color: scheme.primary,
                      ),
                      label: Text(
                        _formatCitationChipLabel(valid[i]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onPressed: () {
                        final item = valid[i];
                        final path = item['path'] as String;
                        final page = item['page'];
                        final rawText = item['text'] is String
                            ? item['text'] as String
                            : null;
                        final focused = item['highlightText'] is String &&
                                (item['highlightText'] as String)
                                    .trim()
                                    .isNotEmpty
                            ? item['highlightText'] as String
                            : rawText;
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => PdfReaderPage(
                              library: widget.host.library,
                              host: widget.host,
                              relativePath: path,
                              title: '${item['fileName'] ?? 'PDF'}',
                              openAtPage: page is int ? page : null,
                              highlight: focused,
                              fallbackHighlight: rawText,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static const _agentToolLabels = {
    'calendar_list_events': '查询日程',
    'calendar_create_event': '添加日程',
    'calendar_update_event': '修改日程',
    'calendar_delete_event': '删除日程',
    'calendar_set_completed': '更新完成状态',
    'notes_list_books': '查看小册子',
    'notes_search': '搜索记录',
    'notes_read': '读取记录',
    'notes_create': '新建记录',
    'notes_append': '追加内容',
    'notes_replace_content': '改写记录',
    'notes_trash': '移入回收站',
    'books_create': '新建小册子',
    'focus_status': '查看专注',
    'focus_start': '开始专注',
    'focus_finish': '结束专注',
    'phone_set_alarm': '设置闹钟',
    'phone_set_timer': '设置倒计时',
    'phone_send_sms': '发送短信',
    'phone_call': '拨打电话',
  };

  static IconData _agentToolIcon(String tool) {
    if (tool.startsWith('calendar')) return Icons.event_note_rounded;
    if (tool.startsWith('notes') || tool.startsWith('books')) {
      return Icons.sticky_note_2_outlined;
    }
    if (tool.startsWith('focus')) return Icons.timer_outlined;
    if (tool == 'phone_set_alarm') return Icons.alarm_rounded;
    if (tool == 'phone_set_timer') return Icons.hourglass_bottom_rounded;
    if (tool == 'phone_send_sms') return Icons.sms_outlined;
    if (tool == 'phone_call') return Icons.call_outlined;
    return Icons.bolt_rounded;
  }

  Widget _agentRunningRow() {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    return Padding(
      key: const ValueKey('agent-running'),
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          SizedBox(
            width: 13,
            height: 13,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              '正在${_agentToolLabels[_agentStatus] ?? '执行操作'}…',
              style: theme.textTheme.bodySmall?.copyWith(color: paper.inkMuted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _agentActionCards(List actions) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final raw in actions.whereType<Map>())
            Builder(
              builder: (context) {
                final status = '${raw['status'] ?? ''}';
                final tool = '${raw['tool'] ?? ''}';
                final detail = '${raw['detail'] ?? ''}'.trim();
                final (IconData badge, Color tone) = switch (status) {
                  'done' => (Icons.check_circle_rounded, paper.sage),
                  'cancelled' => (Icons.remove_circle_outline, paper.inkMuted),
                  'error' => (Icons.error_outline_rounded, scheme.error),
                  _ => (Icons.info_outline_rounded, scheme.primary),
                };
                return Container(
                  key: const ValueKey('agent-action-card'),
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.fromLTRB(10, 8, 12, 8),
                  decoration: BoxDecoration(
                    color: paper.subtleFill,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: paper.listDividerSoft),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(_agentToolIcon(tool), size: 18, color: tone),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${raw['title'] ?? _agentToolLabels[tool] ?? tool}',
                              style: theme.textTheme.labelLarge?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (detail.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  detail,
                                  maxLines: 6,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: paper.inkMuted,
                                    height: 1.45,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(badge, size: 16, color: tone),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _confirmCard(_PendingConfirm pending) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    final request = pending.request;
    final isSms = request.kind == AgentConfirmKind.sms;
    final isCall = request.kind == AgentConfirmKind.call;
    final destructive =
        request.kind == AgentConfirmKind.noteTrash ||
        request.kind == AgentConfirmKind.calendarDelete;
    final approveLabel = switch (request.kind) {
      AgentConfirmKind.sms => '确认发送',
      AgentConfirmKind.call => '确认拨打',
      AgentConfirmKind.noteTrash ||
      AgentConfirmKind.calendarDelete => '确认删除',
      _ => '确认修改',
    };
    final icon = switch (request.kind) {
      AgentConfirmKind.sms => Icons.sms_outlined,
      AgentConfirmKind.call => Icons.call_outlined,
      AgentConfirmKind.noteTrash ||
      AgentConfirmKind.calendarDelete => Icons.delete_outline_rounded,
      AgentConfirmKind.calendarUpdate => Icons.event_note_rounded,
      AgentConfirmKind.noteReplace => Icons.edit_note_rounded,
    };
    void approve() {
      final candidates = request.candidates;
      final chosen = candidates.isEmpty
          ? null
          : candidates[pending.selected.clamp(0, candidates.length - 1)];
      if ((isSms || isCall) && chosen == null) return;
      if (isSms && pending.text.text.trim().isEmpty) return;
      pending.resolve(
        AgentConfirmDecision(
          approved: true,
          text: isSms ? pending.text.text : null,
          phone: chosen?.phone,
          contactName: chosen?.name,
        ),
      );
    }

    return Container(
      key: const ValueKey('agent-confirm-card'),
      margin: const EdgeInsets.only(bottom: 18),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          scheme.primary.withValues(alpha: 0.06),
          paper.elevated,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: (destructive ? scheme.error : scheme.primary).withValues(
            alpha: 0.45,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                icon,
                size: 20,
                color: destructive ? scheme.error : scheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  request.title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                '需要你确认',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: paper.inkMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (isSms || isCall) ...[
            if (request.candidates.length > 1)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '通讯录中匹配到 ${request.candidates.length} 个号码，请选择：',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: paper.inkMuted,
                  ),
                ),
              ),
            for (var i = 0; i < request.candidates.length; i++)
              InkWell(
                key: ValueKey('agent-contact-$i'),
                borderRadius: BorderRadius.circular(10),
                onTap: () => setState(() => pending.selected = i),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Icon(
                        pending.selected == i
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        size: 18,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          [
                            request.candidates[i].name,
                            request.candidates[i].phone,
                            if (request.candidates[i].type.isNotEmpty)
                              request.candidates[i].type,
                          ].join('  ·  '),
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
          if (isSms)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: TextField(
                key: const ValueKey('agent-sms-text'),
                controller: pending.text,
                minLines: 2,
                maxLines: 6,
                decoration: const InputDecoration(
                  labelText: '短信内容（可修改）',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
          for (final line in request.lines)
            if (line.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  line,
                  maxLines: 8,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
                ),
              ),
          const SizedBox(height: 8),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            children: [
              TextButton(
                key: const ValueKey('agent-confirm-cancel'),
                onPressed: () =>
                    pending.resolve(const AgentConfirmDecision.rejected()),
                child: const Text('取消'),
              ),
              FilledButton(
                key: const ValueKey('agent-confirm-approve'),
                style: destructive
                    ? FilledButton.styleFrom(backgroundColor: scheme.error)
                    : null,
                onPressed: approve,
                child: Text(approveLabel),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _bubble(_Turn turn) {
    final mine = turn.role == 'user';
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final bubbleCitations = _citationsForBubble(turn);

    if (mine) {
      // ChatGPT-style clean right-aligned soft pill bubble (no full-width box, no '● You' header).
      final userBubbleColor = dark
          ? Color.alphaBlend(
              paper.tokens.accent.withValues(alpha: 0.16),
              paper.surfacePillWhiteTop,
            )
          : Color.alphaBlend(
              paper.tokens.accent.withValues(alpha: 0.08),
              Colors.white.withValues(alpha: 0.90),
            );
      final zh = Localizations.localeOf(context).languageCode == 'zh';
      return SizedBox(
        key: const ValueKey('ai-editorial-prompt'),
        width: double.infinity,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 16, top: 6),
          child: LayoutBuilder(
            builder: (ctx, box) {
              final maxBubbleW = math.min(box.maxWidth * 0.76, 620.0);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxBubbleW),
                    child: Container(
                      key: ValueKey('ai-user-bubble-${turn.id}'),
                      decoration: BoxDecoration(
                        color: userBubbleColor,
                        borderRadius: BorderRadius.circular(20),
                        boxShadow: dark
                            ? null
                            : [
                                BoxShadow(
                                  color: paper.tokens.shadowRgb.withValues(
                                    alpha: 0.06,
                                  ),
                                  blurRadius: 12,
                                  spreadRadius: -3,
                                  offset: const Offset(0, 3),
                                ),
                              ],
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10.5,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AiMarkdown(turn.content),
                          if (turn.hasImages)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: paper.menuSurface,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.image_outlined,
                                      size: 13,
                                      color: scheme.primary,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      zh
                                          ? '已附带 ${turn.imageDataUrls.length} 张图片'
                                          : '${turn.imageDataUrls.length} image(s)',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: paper.inkMuted,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          if (bubbleCitations.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            _buildCitationSourceHeader(
                              bubbleCitations,
                              theme,
                              scheme,
                              dark,
                            ),
                          ],
                          if (turn.extra['retrieval'] is Map)
                            _retrievalDiagnostics(
                              turn.extra['retrieval'] as Map,
                            ),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 3, right: 2),
                    child: SizedBox(
                      width: 26,
                      height: 26,
                      child: IconButton(
                        padding: EdgeInsets.zero,
                        iconSize: 14.5,
                        tooltip: zh ? '复制' : 'Copy',
                        onPressed: () => unawaited(_copy(turn)),
                        icon: Icon(
                          Icons.content_copy_rounded,
                          color: paper.inkSubtle.withValues(alpha: 0.72),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
    }

    final responseReady =
        turn.content.isNotEmpty &&
        !(_streaming && identical(turn, _turns.last));
    final zh = Localizations.localeOf(context).languageCode == 'zh';

    // ChatGPT-style clean left-aligned response stream — borderless, distraction-free
    return Padding(
      key: const ValueKey('ai-magazine-response'),
      padding: const EdgeInsets.only(bottom: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AiBrandIcon.forModelId(
                turn.modelId,
                fallbackLabel: turn.modelLabel,
                size: 15.5,
              ),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  key: ValueKey('ai-turn-model-label-${turn.id}'),
                  (turn.modelLabel?.trim().isNotEmpty == true)
                      ? turn.modelLabel!.trim()
                      : LlmModelRegistry.displayLabelFor(
                          turn.modelId,
                          cloudModelName: widget.host.settings.aiModel,
                          fallbackLabel: uiLabel(context, AppText.aiAssistant),
                        ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: EditorialStyle.eyebrow(context).copyWith(
                    color: paper.inkMuted,
                    letterSpacing: 0.25,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (turn.reasoning.isNotEmpty)
            Theme(
              data: theme.copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 10),
                dense: true,
                visualDensity: VisualDensity.compact,
                controlAffinity: ListTileControlAffinity.trailing,
                title: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.auto_awesome_outlined,
                      size: 14.5,
                      color: paper.inkSubtle,
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: UiText(
                        "Reasoning",
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: paper.inkMuted,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
                children: [
                  Container(
                    padding: const EdgeInsets.only(left: 10),
                    decoration: BoxDecoration(
                      border: Border(
                        left: BorderSide(
                          color: paper.tokens.borderRgb.withValues(alpha: 0.16),
                          width: 2,
                        ),
                      ),
                    ),
                    child: SelectableText(
                      turn.reasoning,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: paper.inkMuted,
                        height: 1.62,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (bubbleCitations.isNotEmpty)
            _buildCitationSourceHeader(bubbleCitations, theme, scheme, dark),
          if (turn.extra['agentActions'] is List)
            _agentActionCards(turn.extra['agentActions'] as List),
          if (_agentStatus.isNotEmpty &&
              _streaming &&
              identical(turn, _turns.last))
            _agentRunningRow(),
          if (turn.content.isEmpty && _streaming && identical(turn, _turns.last))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: paper.tokens.accent,
                    ),
                  ),
                  const SizedBox(width: 8),
                  UiText(
                    '正在思考',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: paper.inkMuted,
                    ),
                  ),
                ],
              ),
            )
          else
            AiMarkdown(turn.content),
          if (turn.extra['retrieval'] is Map)
            _retrievalDiagnostics(turn.extra['retrieval'] as Map),
          if (responseReady)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 28,
                    height: 28,
                    child: IconButton(
                      key: ValueKey('ai-response-quick-copy-${turn.id}'),
                      padding: EdgeInsets.zero,
                      iconSize: 15.5,
                      tooltip: zh ? '复制' : 'Copy',
                      onPressed: () => unawaited(_copy(turn)),
                      icon: Icon(
                        Icons.content_copy_rounded,
                        color: paper.inkSubtle,
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  SizedBox(
                    width: 28,
                    height: 28,
                    child: IconButton(
                      key: ValueKey('ai-response-quick-save-${turn.id}'),
                      padding: EdgeInsets.zero,
                      iconSize: 16,
                      tooltip: zh ? '保存为笔记' : 'Save',
                      onPressed: () => unawaited(_saveAnswer(turn)),
                      icon: Icon(
                        Icons.bookmark_border_rounded,
                        color: paper.inkSubtle,
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  PopupMenuButton<String>(
                    key: ValueKey('ai-response-more-${turn.id}'),
                    tooltip: uiLabel(context, "Response Actions"),
                    padding: EdgeInsets.zero,
                    position: PopupMenuPosition.under,
                    offset: const Offset(0, 6),
                    color: paper.menuSurface,
                    surfaceTintColor: Colors.transparent,
                    elevation: dark ? 10 : 8,
                    shadowColor: dark ? Colors.black : const Color(0x242B3B6B),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: BorderSide(color: paper.menuBorder, width: 1.0),
                    ),
                    onSelected: (value) {
                      switch (value) {
                        case 'copy':
                          unawaited(_copy(turn));
                        case 'word':
                          unawaited(
                            _export(
                              turn.content,
                              suggestAiWordFileName(
                                turn.content,
                                fallback: 'PureNote-Response',
                              ),
                            ),
                          );
                        case 'mindmap':
                          unawaited(_convertAnswerToMindMap(turn));
                        case 'save':
                          unawaited(_saveAnswer(turn));
                      }
                    },
                    itemBuilder: (menuContext) {
                      final menuZh =
                          Localizations.localeOf(menuContext).languageCode ==
                          'zh';
                      PopupMenuItem<String> entry(
                        String value,
                        IconData icon,
                        String zhLabel,
                        String enLabel,
                      ) => PopupMenuItem<String>(
                        key: ValueKey('ai-response-action-$value'),
                        value: value,
                        height: 44,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(icon, size: 18, color: paper.ink),
                            const SizedBox(width: 10),
                            Text(
                              menuZh ? zhLabel : enLabel,
                              style: TextStyle(
                                fontSize: 13.8,
                                fontWeight: FontWeight.w500,
                                color: paper.ink,
                              ),
                            ),
                          ],
                        ),
                      );
                      return [
                        entry('copy', Icons.copy_rounded, '复制', 'Copy'),
                        entry(
                          'word',
                          Icons.description_outlined,
                          '导出 Word',
                          'Export Word',
                        ),
                        entry(
                          'mindmap',
                          Icons.account_tree_outlined,
                          '制作脑图',
                          'Create Mind Map',
                        ),
                        entry(
                          'save',
                          Icons.bookmark_border_rounded,
                          '保存',
                          'Save',
                        ),
                      ];
                    },
                    child: SizedBox(
                      width: 28,
                      height: 28,
                      child: Center(
                        child: Icon(
                          Icons.more_horiz_rounded,
                          size: 16.5,
                          color: paper.inkSubtle,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _TextPromptDialog extends StatefulWidget {
  const _TextPromptDialog({
    required this.title,
    required this.maxLength,
    required this.confirmLabel,
    this.initialText = '',
    this.labelText,
  });

  final String title;
  final String initialText;
  final int maxLength;
  final String confirmLabel;
  final String? labelText;

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final labelText = widget.labelText;
    return AlertDialog(
      title: UiText(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: widget.maxLength,
        decoration: labelText == null
            ? const InputDecoration()
            : InputDecoration(labelText: uiLabel(context, labelText)),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const UiText(AppText.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: UiText(widget.confirmLabel),
        ),
      ],
    );
  }
}
