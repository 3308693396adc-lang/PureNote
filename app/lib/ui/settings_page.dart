import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../ai/local_llm/llm_model_registry.dart';
import '../cloud/cloudglass_bridge.dart';
import '../cloud/purenote_cloud_backend.dart';
import '../l10n/ui_text.dart';
import '../services/display_refresh_service.dart';
import '../state/app_host.dart';
import '../theme/accent.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import 'ai_brand_icon.dart';
import 'components.dart';
import 'developer_settings_page.dart';
import 'direct_cloud_login_dialogs.dart';
import 'library_transfer.dart';
import 'llm_model_switcher.dart';
import 'local_llm_models_page.dart';
import 'remote_agents_settings_page.dart';
import 'trash_page.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.host,
    this.mobileCloudControlsOverride,
    this.refreshService,
  });

  final AppHost host;

  /// Optional test override to inspect Android pairing & embedded Tailscale controls on desktop hosts.
  final bool? mobileCloudControlsOverride;

  /// Optional refresh service override for deterministic unit/widget tests.
  final DisplayRefreshService? refreshService;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  var _configured = false;
  var _geminiConfigured = false;
  var _openaiConfigured = false;
  var _claudeConfigured = false;
  var _busy = false;
  var _keyUnavailable = false;
  var _geminiKeyUnavailable = false;
  var _openaiKeyUnavailable = false;
  var _claudeKeyUnavailable = false;
  late double _fontScale;

  AppHost get host => widget.host;
  DisplayRefreshService get _refreshService =>
      widget.refreshService ?? DisplayRefreshService.instance;
  LibraryTransfer get transfer => LibraryTransfer(host.library);

  @override
  void initState() {
    super.initState();
    _fontScale = host.settings.fontScale.clamp(0.8, 1.4);
    _refreshService.acquireLiveSampling(
      registerSchedulerCallback:
          !Platform.environment.containsKey('FLUTTER_TEST') ||
          widget.refreshService != null,
    );
    unawaited(_readKeyStatus());
    final sync = host.pureCloudSync;
    if (!sync.isPureCloudMode && !sync.isSyncing) {
      unawaited(sync.probeConnection());
    }
  }

  @override
  void dispose() {
    _refreshService.releaseLiveSampling();
    super.dispose();
  }

  Future<void> _readKeyStatus() async {
    var deepSeekConfigured = false;
    var deepSeekUnavailable = false;
    var geminiConfigured = false;
    var geminiUnavailable = false;
    var openaiConfigured = false;
    var openaiUnavailable = false;
    var claudeConfigured = false;
    var claudeUnavailable = false;
    try {
      final value = await host.secrets.read();
      deepSeekConfigured = value != null && value.isNotEmpty;
    } catch (_) {
      deepSeekUnavailable = true;
    }
    try {
      final value = await host.secrets.readGeminiKey();
      geminiConfigured = value != null && value.isNotEmpty;
    } catch (_) {
      geminiUnavailable = true;
    }
    try {
      final value = await host.secrets.readOpenAiKey();
      openaiConfigured = value != null && value.isNotEmpty;
    } catch (_) {
      openaiUnavailable = true;
    }
    try {
      final value = await host.secrets.readClaudeKey();
      claudeConfigured = value != null && value.isNotEmpty;
    } catch (_) {
      claudeUnavailable = true;
    }
    if (mounted) {
      setState(() {
        _configured = deepSeekConfigured;
        _keyUnavailable = deepSeekUnavailable;
        _geminiConfigured = geminiConfigured;
        _geminiKeyUnavailable = geminiUnavailable;
        _openaiConfigured = openaiConfigured;
        _openaiKeyUnavailable = openaiUnavailable;
        _claudeConfigured = claudeConfigured;
        _claudeKeyUnavailable = claudeUnavailable;
      });
    }
  }

  void _toast(String text, {bool localize = true}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: localize ? UiText(text) : Text(text)));
  }

  String _cleanErrorText(Object error) {
    final zh = mounted && Localizations.localeOf(context).languageCode == 'zh';
    return CloudGlassBridgeClient.formatReadableBridgeError(error, zh: zh);
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      final raw = _cleanErrorText(error);
      _toast(
        raw.isNotEmpty ? raw : '操作未完成，请检查文件、目录权限或系统安全存储后重试',
        localize: raw.isEmpty,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _persist() async {
    await host.settings.save();
    await host.onSettingsChanged();
  }

  Future<void> _openDeveloperOptions({
    DeveloperSectionFocus focus = DeveloperSectionFocus.none,
  }) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            DeveloperSettingsPage(host: host, initialFocusSection: focus),
      ),
    );
    if (!mounted) return;
    await _readKeyStatus();
    setState(() {
      _fontScale = host.settings.fontScale.clamp(0.8, 1.4);
    });
  }

  Future<void> _selectFullSyncMode(PureNoteSyncMode mode) async {
    if (host.pureCloudSync.syncMode == mode) return;
    await _run(() async {
      await host.pureCloudSync.selectSyncMode(mode, syncImmediately: true);
      await _persist();
      if (mounted) setState(() {});
    });
  }

  Future<void> _openDirectCloudLogin() async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final connected = await showDirectCloudLoginDialog(
      context,
      sync: host.pureCloudSync,
      zh: zh,
    );
    if (!connected || !mounted) return;
    await _run(_persist);
    if (mounted) {
      _startPureCloudSyncInBackground();
    }
  }

  Future<void> _openDirectCloudShareCode() async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final imported = await showDirectShareCodeDialog(
      context,
      sync: host.pureCloudSync,
      zh: zh,
    );
    if (!imported || !mounted) return;
    await _run(_persist);
    if (mounted) {
      _startPureCloudSyncInBackground();
    }
  }

  Future<void> _restoreMissingFiles(bool zh) async {
    final sync = host.pureCloudSync;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(zh ? '找回云端文件' : 'Recover cloud files'),
        content: Text(zh
            ? '从当前账号的 /Pure Note 补回本机缺少的文件，可能包含之前删除的内容。保留本机同名文件，不上传。完成后暂停自动同步，核对书架后可点「立即同步」恢复。'
            : 'Download missing files from /Pure Note, including any previously deleted files still in the cloud. Keep existing files and pause sync until you choose Sync now.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(zh ? '取消' : 'Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text(zh ? '只找回缺失文件' : 'Restore missing files')),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    try {
      final report = await sync.restoreMissingCloudFiles();
      if (mounted && report != null) {
        _toast(zh ? '已补回 ${report.downloaded} 个文件，同名文件已保留' : 'Restored ${report.downloaded} files. Existing files kept.', localize: false);
      }
    } catch (_) {
      if (mounted) _toast(zh ? '找回中断，已补回的文件仍保留' : 'Recovery stopped. Restored files kept.', localize: false);
    }
  }

  Future<void> _resolveSyncProtectionKeepLocal(bool zh) async {
    final sync = host.pureCloudSync;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(zh ? '保留本地并合并同步' : 'Keep local & merge sync'),
        content: Text(
          zh
              ? '将以无损双向并集方式重新合并同步：保留本机与云端的所有现有笔记和文件（不删除任何一端的文件，同名异版本自动保留冲突副本），并重新对齐同步基线后恢复自动同步。'
              : 'Perform a lossless two-way union merge: keep every existing file on both this device and the cloud (never deleting from either side, preserving conflict copies), reset the local sync baseline, and resume automatic sync.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(zh ? '取消' : 'Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(zh ? '合并并恢复同步' : 'Merge & resume'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    try {
      final report = await sync.resolveProtectionKeepLocal();
      if (mounted && report != null) {
        _toast(
          zh
              ? '合并同步完成：上传 ${report.uploaded} · 拉取 ${report.downloaded} · 共 ${report.totalFiles} 份文件'
              : 'Merged sync complete: ↑${report.uploaded} ↓${report.downloaded} (${report.totalFiles} files)',
          localize: false,
        );
      }
    } catch (_) {
      if (mounted) {
        _toast(
          zh ? '合并同步未完成，请稍后重试' : 'Merge sync did not finish. Please retry.',
          localize: false,
        );
      }
    }
  }

  void _startPureCloudSyncInBackground() {
    if (_busy || host.pureCloudSync.isManualSyncing) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    unawaited(_runPureCloudSyncInBackground(zh: zh));
  }

  Future<void> _runPureCloudSyncInBackground({required bool zh}) async {
    try {
      final report = await host.pureCloudSync.syncNow(silent: false);
      if (!mounted || report == null) return;
      if (report.hasDeferredChanges) {
        _toast(zh ? '仍有更改待同步' : 'Changes pending sync', localize: false);
        return;
      }
      final conflictNote = report.conflictsSaved > 0
          ? (zh
                ? ' · 保留冲突副本 ${report.conflictsSaved} 项'
                : ' · ${report.conflictsSaved} conflict copies kept')
          : '';
      final skipNote = report.skippedLargeFiles.isNotEmpty
          ? (zh
                ? ' · 已跳过 ${report.skippedLargeFiles.length} 个 >200MB 大文件'
                : ' · ${report.skippedLargeFiles.length} >200MB files skipped')
          : '';
      _toast(
        zh
            ? '实时同步完成：上传 ${report.uploaded} · 拉取 ${report.downloaded} · 共 ${report.totalFiles} 份文件$conflictNote$skipNote'
            : 'Sync complete: ↑${report.uploaded} ↓${report.downloaded} (${report.totalFiles} files)$conflictNote$skipNote',
        localize: false,
      );
    } catch (_) {
      if (mounted) {
        _toast(
          host.pureCloudSync.lastError?.contains('同步保护') == true
              ? (zh ? '已暂停同步以保护笔记，请查看设置' : 'Sync paused to protect notes')
              : (zh ? '同步未完成，请查看网盘状态' : 'Sync failed. Check drive status.'),
          localize: false,
        );
      }
    }
  }

  String _currentDefaultModelSummary(BuildContext context) {
    final settings = host.settings;
    final downloaded = host.localModels.downloadedModelIds;
    final spec = LlmModelRegistry.byId(settings.defaultAiModelId);
    if (spec != null &&
        (!spec.isLocal || downloaded.contains(spec.id))) {
      return LlmModelRegistry.displayLabelFor(
        spec.id,
        cloudModelName: settings.aiModel,
      );
    }
    return LlmModelRegistry.geminiHelium.displayName;
  }

  String _currentDefaultThinkingSummary(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final settings = host.settings;
    final spec = LlmModelRegistry.byId(settings.defaultAiModelId);
    if (spec == null || !spec.supportsThinking) {
      return zh ? '非思考模式（本地 Qwen）' : 'Non-thinking (Local Qwen)';
    }
    final level = settings.effectiveDefaultAiThinkingLevel;
    return level?.label(zh: zh) ?? (zh ? '最低' : 'Minimal');
  }

  Future<void> _chooseDefaultModel(BuildContext anchorContext) async {
    final settings = host.settings;
    final downloaded = host.localModels.downloadedModelIds;
    final options = LlmModelRegistry.selectableForSettings(
      downloadedLocalIds: downloaded,
      cloudModelName: settings.aiModel,
    );
    final currentId = settings.defaultAiModelId;

    final picked = await showLiquidGlassPopoverMenu<ResolvedLlmModel>(
      anchorContext: anchorContext,
      menuKey: const ValueKey('settings-default-model-menu'),
      minWidth: 210,
      maxWidth: 270,
      items: [
        for (final option in options)
          FloatingGlassMenuItem<ResolvedLlmModel>(
            value: option,
            itemKey: ValueKey('settings-model-option-${option.id}'),
            label: option.label,
            selected: option.id == currentId,
            leading: AiBrandIcon(brand: option.brand, size: 17),
          ),
      ],
    );
    if (picked == null || !mounted) return;

    final prevModelId = settings.defaultAiModelId;
    final prevThinking = settings.defaultAiThinkingLevel;
    final prevExplicit = settings.defaultAiModelExplicit;
    await _run(() async {
      try {
        settings.defaultAiModelId = picked.id;
        settings.defaultAiModelExplicit = true;
        final nextLevel = LlmModelRegistry.clampThinkingLevel(
          picked.id,
          AiThinkingLevel.parse(settings.defaultAiThinkingLevel),
        );
        settings.defaultAiThinkingLevel = nextLevel?.wireValue ?? '';
        await _persist();
        if (mounted) setState(() {});
      } catch (_) {
        settings.defaultAiModelId = prevModelId;
        settings.defaultAiThinkingLevel = prevThinking;
        settings.defaultAiModelExplicit = prevExplicit;
        rethrow;
      }
    });
  }

  Future<void> _chooseDefaultThinkingLevel(BuildContext anchorContext) async {
    final settings = host.settings;
    final levels = LlmModelRegistry.supportedThinkingLevelsFor(
      settings.defaultAiModelId,
    );
    if (levels.isEmpty) return;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final current = settings.effectiveDefaultAiThinkingLevel ?? levels.first;

    final picked = await showLiquidGlassPopoverMenu<AiThinkingLevel>(
      anchorContext: anchorContext,
      menuKey: const ValueKey('settings-default-thinking-menu'),
      minWidth: 156,
      maxWidth: 210,
      items: [
        for (final level in levels)
          FloatingGlassMenuItem<AiThinkingLevel>(
            value: level,
            itemKey: ValueKey('settings-thinking-option-${level.wireValue}'),
            label: level.label(zh: zh),
            selected: level == current,
          ),
      ],
    );
    if (picked == null || !mounted) return;

    final prevThinking = settings.defaultAiThinkingLevel;
    await _run(() async {
      try {
        settings.defaultAiThinkingLevel = picked.wireValue;
        await _persist();
        if (mounted) setState(() {});
      } catch (_) {
        settings.defaultAiThinkingLevel = prevThinking;
        rethrow;
      }
    });
  }

  Future<void> _openGeminiApiKeyDialog() async {
    var entered = '';
    final action = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Row(
          children: [
            AiBrandIcon(brand: AiBrand.gemini, size: 20),
            SizedBox(width: 9),
            Expanded(child: UiText('Gemini API Key')),
          ],
        ),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFormField(
                key: const ValueKey('settings-gemini-api-key-input'),
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (value) => entered = value,
                decoration: InputDecoration(
                  labelText: uiLabel(dialog, 'Gemini API Key'),
                  hintText: uiLabel(
                    dialog,
                    _geminiConfigured ? '留空保留已有密钥' : '仅在此输入密钥',
                  ),
                ),
              ),
              const SizedBox(height: 10),
              UiText(
                '密钥仅保存在本机安全存储，禁止同步、备份与写入日志。',
                style: Theme.of(dialog).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          if (_geminiConfigured || _geminiKeyUnavailable)
            TextButton(
              onPressed: () => Navigator.pop(dialog, 'clear'),
              child: const UiText('清除密钥'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const UiText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, 'save'),
            child: const UiText('保存密钥'),
          ),
        ],
      ),
    );
    entered = entered.trim();
    if (action == null || !mounted) return;
    if (action == 'clear') {
      await _clearGeminiKey();
      return;
    }
    if (entered.isEmpty) {
      _toast('留空会保留已有密钥');
      return;
    }
    await _run(() async {
      await host.secrets.writeGeminiKey(entered);
      await _readKeyStatus();
      _toast('密钥已安全保存');
    });
  }

  Future<void> _clearGeminiKey() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const UiText('清除 Gemini API Key？'),
        content: const UiText('之后使用 Gemini 需要重新配置密钥，现有记录和对话不会删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const UiText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const UiText('清除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(() async {
      await host.secrets.writeGeminiKey(null);
      if (mounted) {
        setState(() {
          _geminiConfigured = false;
          _geminiKeyUnavailable = false;
        });
      }
      _toast('已清除密钥');
    });
  }

  Future<void> _openOpenAiApiKeyDialog() async {
    var entered = '';
    var modelName = host.settings.openaiModel;
    var baseUrl = host.settings.openaiBaseUrl;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final action = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Row(
          children: [
            AiBrandIcon(brand: AiBrand.openai, size: 20),
            SizedBox(width: 9),
            Expanded(child: UiText('GPT (OpenAI) API Key')),
          ],
        ),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFormField(
                key: const ValueKey('settings-openai-api-key-input'),
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (value) => entered = value,
                decoration: InputDecoration(
                  labelText: 'OpenAI API Key',
                  hintText: uiLabel(
                    dialog,
                    _openaiConfigured ? '留空保留已有密钥' : '仅在此输入密钥',
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextFormField(
                initialValue: modelName,
                autocorrect: false,
                onChanged: (v) => modelName = v,
                decoration: InputDecoration(
                  labelText: zh ? '模型名称（选填）' : 'Model (optional)',
                  hintText: 'gpt-5.4',
                ),
              ),
              const SizedBox(height: 10),
              TextFormField(
                initialValue: baseUrl,
                autocorrect: false,
                onChanged: (v) => baseUrl = v,
                decoration: InputDecoration(
                  labelText: zh ? '接口地址（选填）' : 'Base URL (optional)',
                  hintText: 'https://api.openai.com/v1',
                ),
              ),
              const SizedBox(height: 10),
              UiText(
                '密钥仅保存在本机安全存储，禁止同步、备份与写入日志。',
                style: Theme.of(dialog).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          if (_openaiConfigured || _openaiKeyUnavailable)
            TextButton(
              onPressed: () => Navigator.pop(dialog, 'clear'),
              child: const UiText('清除密钥'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const UiText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, 'save'),
            child: const UiText('保存密钥'),
          ),
        ],
      ),
    );
    entered = entered.trim();
    if (action == null || !mounted) return;
    if (action == 'clear') {
      await _run(() async {
        await host.secrets.writeOpenAiKey(null);
        if (mounted) {
          setState(() {
            _openaiConfigured = false;
            _openaiKeyUnavailable = false;
          });
        }
        _toast('已清除密钥');
      });
      return;
    }
    await _run(() async {
      if (entered.isNotEmpty) {
        await host.secrets.writeOpenAiKey(entered);
      }
      final nextModel = modelName.trim().isEmpty ? 'gpt-5.4' : modelName.trim();
      final nextUrl = baseUrl.trim().isEmpty
          ? 'https://api.openai.com/v1'
          : baseUrl.trim();
      host.settings.openaiModel = nextModel;
      host.settings.openaiBaseUrl = nextUrl;
      await _persist();
      await _readKeyStatus();
      _toast(entered.isNotEmpty ? '密钥已安全保存' : '已更新配置');
    });
  }

  Future<void> _openClaudeApiKeyDialog() async {
    var entered = '';
    var modelName = host.settings.claudeModel;
    var baseUrl = host.settings.claudeBaseUrl;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final action = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Row(
          children: [
            AiBrandIcon(brand: AiBrand.claude, size: 20),
            SizedBox(width: 9),
            Expanded(child: UiText('Claude API Key')),
          ],
        ),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFormField(
                key: const ValueKey('settings-claude-api-key-input'),
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (value) => entered = value,
                decoration: InputDecoration(
                  labelText: 'Claude API Key',
                  hintText: uiLabel(
                    dialog,
                    _claudeConfigured ? '留空保留已有密钥' : '仅在此输入密钥',
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextFormField(
                initialValue: modelName,
                autocorrect: false,
                onChanged: (v) => modelName = v,
                decoration: InputDecoration(
                  labelText: zh ? '模型名称（选填）' : 'Model (optional)',
                  hintText: 'claude-sonnet-4-5',
                ),
              ),
              const SizedBox(height: 10),
              TextFormField(
                initialValue: baseUrl,
                autocorrect: false,
                onChanged: (v) => baseUrl = v,
                decoration: InputDecoration(
                  labelText: zh ? '接口地址（选填）' : 'Base URL (optional)',
                  hintText: 'https://api.anthropic.com',
                ),
              ),
              const SizedBox(height: 10),
              UiText(
                '密钥仅保存在本机安全存储，禁止同步、备份与写入日志。',
                style: Theme.of(dialog).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          if (_claudeConfigured || _claudeKeyUnavailable)
            TextButton(
              onPressed: () => Navigator.pop(dialog, 'clear'),
              child: const UiText('清除密钥'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const UiText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, 'save'),
            child: const UiText('保存密钥'),
          ),
        ],
      ),
    );
    entered = entered.trim();
    if (action == null || !mounted) return;
    if (action == 'clear') {
      await _run(() async {
        await host.secrets.writeClaudeKey(null);
        if (mounted) {
          setState(() {
            _claudeConfigured = false;
            _claudeKeyUnavailable = false;
          });
        }
        _toast('已清除密钥');
      });
      return;
    }
    await _run(() async {
      if (entered.isNotEmpty) {
        await host.secrets.writeClaudeKey(entered);
      }
      final nextModel = modelName.trim().isEmpty
          ? 'claude-sonnet-4-5'
          : modelName.trim();
      final nextUrl = baseUrl.trim().isEmpty
          ? 'https://api.anthropic.com'
          : baseUrl.trim();
      host.settings.claudeModel = nextModel;
      host.settings.claudeBaseUrl = nextUrl;
      await _persist();
      await _readKeyStatus();
      _toast(entered.isNotEmpty ? '密钥已安全保存' : '已更新配置');
    });
  }

  Future<void> _openApiKeyDialog() async {
    var entered = '';
    final action = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Row(
          children: [
            AiBrandIcon(brand: AiBrand.deepseek, size: 20),
            SizedBox(width: 9),
            Expanded(child: UiText('DeepSeek API Key')),
          ],
        ),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFormField(
                key: const ValueKey('settings-api-key-input'),
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (value) => entered = value,
                decoration: InputDecoration(
                  labelText: uiLabel(dialog, 'DeepSeek API Key'),
                  hintText: uiLabel(
                    dialog,
                    _configured ? '留空保留已有密钥' : '仅在此输入密钥',
                  ),
                ),
              ),
              const SizedBox(height: 10),
              UiText(
                '密钥仅保存在本机安全存储，禁止同步、备份与写入日志。',
                style: Theme.of(dialog).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          if (_configured || _keyUnavailable)
            TextButton(
              onPressed: () => Navigator.pop(dialog, 'clear'),
              child: const UiText('清除密钥'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const UiText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, 'save'),
            child: const UiText('保存密钥'),
          ),
        ],
      ),
    );
    entered = entered.trim();
    if (action == null || !mounted) return;
    if (action == 'clear') {
      await _clearKey();
      return;
    }
    if (entered.isEmpty) {
      _toast('留空会保留已有密钥');
      return;
    }
    await _run(() async {
      await host.secrets.write(entered);
      await _readKeyStatus();
      _toast('密钥已安全保存');
    });
  }

  Future<void> _clearKey() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const UiText('清除 API Key？'),
        content: const UiText('之后使用 AI 需要重新配置密钥，现有记录和对话不会删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const UiText('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const UiText('清除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run(() async {
      await host.secrets.write(null);
      if (mounted) {
        setState(() {
          _configured = false;
          _keyUnavailable = false;
        });
      }
      _toast('已清除密钥');
    });
  }

  // --- Group 3: Appearance actions (zero-jank synchronous UI, async persistence) ---

  void _applyAppearanceMutation({
    required VoidCallback apply,
    required VoidCallback rollback,
  }) {
    apply();
    host.notifyAppearanceImmediate();
    if (mounted) setState(() {});
    unawaited(
      host.persistAppearanceInBackground().catchError((Object error) {
        rollback();
        host.notifyAppearanceImmediate();
        if (mounted) {
          setState(() {});
          _toast('设置保存未完成，已恢复原外观配置');
        }
      }),
    );
  }

  Future<void> _selectThemeMode(String mode) async {
    if (host.settings.theme == mode) return;
    final previous = host.settings.theme;
    _applyAppearanceMutation(
      apply: () => host.settings.theme = mode,
      rollback: () => host.settings.theme = previous,
    );
  }

  Future<void> _selectAccentPreset(String presetId) async {
    final normalized = normalizeAccentId(presetId);
    if (normalizeAccentId(host.settings.accent, hex: host.settings.accentHex) ==
            normalized &&
        host.settings.accentHex.isEmpty) {
      return;
    }
    final previousId = host.settings.accent;
    final previousHex = host.settings.accentHex;
    final previousRecent = List<String>.from(host.settings.recentAccents);
    _applyAppearanceMutation(
      apply: () {
        host.settings.accent = normalized;
        host.settings.accentHex = '';
        host.settings.recentAccents = recordRecentAccent(
          host.settings.recentAccents,
          id: normalized,
        );
      },
      rollback: () {
        host.settings.accent = previousId;
        host.settings.accentHex = previousHex;
        host.settings.recentAccents = previousRecent;
      },
    );
  }

  Future<void> _selectAccentCustomHex(String rawHex) async {
    final clean = normalizeAccentHex(rawHex);
    if (clean == null) return;
    final matchedPreset = presetIdForHex(clean);
    if (matchedPreset != null) {
      await _selectAccentPreset(matchedPreset);
      return;
    }
    if (isCustomAccentActive(host.settings.accent, host.settings.accentHex) &&
        normalizeAccentHex(host.settings.accentHex) == clean) {
      return;
    }
    final previousId = host.settings.accent;
    final previousHex = host.settings.accentHex;
    final previousRecent = List<String>.from(host.settings.recentAccents);
    _applyAppearanceMutation(
      apply: () {
        host.settings.accent = 'custom';
        host.settings.accentHex = clean;
        host.settings.recentAccents = recordRecentAccent(
          host.settings.recentAccents,
          id: 'custom',
          hex: clean,
        );
      },
      rollback: () {
        host.settings.accent = previousId;
        host.settings.accentHex = previousHex;
        host.settings.recentAccents = previousRecent;
      },
    );
  }

  Future<void> _chooseCustomAccent() async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final initialColor = accentColor(
      host.settings.accent,
      host.settings.accentHex,
    );
    final initialHex =
        normalizeAccentHex(host.settings.accentHex) ??
        PureThemeTokens.formatHexColor(initialColor).substring(1);
    final pickedHex = await showDialog<String>(
      context: context,
      builder: (_) => _CustomAccentDialog(initialHex: initialHex, zh: zh),
    );
    if (pickedHex == null || !mounted) return;
    final clean = normalizeAccentHex(pickedHex);
    if (clean == null) {
      _toast(
        zh
            ? '请输入 6 位十六进制颜色值，例如 EC4899'
            : 'Enter a 6-digit hex color, e.g. EC4899',
        localize: false,
      );
      return;
    }
    final matchedPreset = presetIdForHex(clean);
    final nextId = matchedPreset ?? 'custom';
    final nextHex = matchedPreset == null ? clean : '';
    final previousId = host.settings.accent;
    final previousHex = host.settings.accentHex;
    final previousRecent = List<String>.from(host.settings.recentAccents);
    _applyAppearanceMutation(
      apply: () {
        host.settings.accent = nextId;
        host.settings.accentHex = nextHex;
        host.settings.recentAccents = recordRecentAccent(
          host.settings.recentAccents,
          id: nextId,
          hex: nextHex.isEmpty ? null : nextHex,
        );
      },
      rollback: () {
        host.settings.accent = previousId;
        host.settings.accentHex = previousHex;
        host.settings.recentAccents = previousRecent;
      },
    );
  }

  Future<void> _chooseLanguage() async {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final choice = await showRecordingActions<String>(
      context,
      title: zh ? '语言' : 'Language',
      actions: [
        RecordingAction(
          'system',
          Icons.brightness_auto_outlined,
          zh ? '跟随系统' : 'Follow System',
          localizeTitle: true,
        ),
        const RecordingAction('zh', Icons.language, '简体中文'),
        const RecordingAction('en', Icons.language, 'English'),
      ],
      localizeTitle: true,
    );
    if (choice == null || !mounted || host.settings.language == choice) return;
    final previous = host.settings.language;
    _applyAppearanceMutation(
      apply: () => host.settings.language = choice,
      rollback: () => host.settings.language = previous,
    );
  }

  // --- Shared tile builder ---

  Widget _tile(
    IconData icon,
    String title,
    String subtitle,
    VoidCallback onTap, {
    Key? tileKey,
    bool rawSubtitle = false,
    Widget? trailing,
  }) => ListTile(
    key: tileKey,
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
    leading: IconBadge(icon),
    title: UiText(title),
    subtitle:
        rawSubtitle ||
            (title == '语言' && (subtitle == 'English' || subtitle == '简体中文'))
        ? Text(subtitle, style: Theme.of(context).textTheme.bodySmall)
        : UiText(subtitle, style: Theme.of(context).textTheme.bodySmall),
    trailing: trailing ?? const Icon(Icons.chevron_right_rounded, size: 20),
    onTap: _busy ? null : onTap,
  );

  Widget _cloudSyncSection() {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final sync = host.pureCloudSync;
    final scheme = Theme.of(context).colorScheme;
    return SettingsSection(
      title: zh ? '自定义网盘同步' : 'Drive sync',
      children: [
        ListenableBuilder(
          listenable: sync,
          builder: (context, _) {
            final drives = PureNoteSyncMode.values.where(
              (mode) => mode != PureNoteSyncMode.pureCloud,
            );
            final selected = !sync.isPureCloudMode;
            final ready = selected && sync.isConfigured;
            final locked = _busy;
            final last = sync.lastSyncedAt;
            final report = sync.lastReport;
            final status = RegExp(r'HTTP (\d{3})')
                .firstMatch(sync.lastError ?? '')
                ?.group(1);
            final failed = sync.lastError != null && !sync.isSyncing;
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.cloud_outlined,
                        size: 21,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<PureNoteSyncMode>(
                            key: const ValueKey('drive-selector'),
                            isExpanded: true,
                            borderRadius: BorderRadius.circular(18),
                            icon: const Icon(Icons.keyboard_arrow_down_rounded),
                            hint: Text(zh ? '选择网盘' : 'Choose a drive'),
                            value: selected ? sync.syncMode : null,
                            selectedItemBuilder: (context) => [
                              for (final mode in drives)
                                Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: Text(
                                    mode.label(zh: zh),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            items: [
                              for (final mode in drives)
                                DropdownMenuItem(
                                  key: ValueKey(
                                    'sync-mode-${mode.storageValue}',
                                  ),
                                  value: mode,
                                  child: Text(mode.label(zh: zh)),
                                ),
                            ],
                            onChanged: locked
                                ? null
                                : (mode) {
                                    if (mode != null) {
                                      unawaited(_selectFullSyncMode(mode));
                                    }
                                  },
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (selected) ...[
                    Row(
                      children: [
                        Icon(
                          Icons.folder_outlined,
                          size: 19,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            kPureNoteDisplayDirectPath,
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        ),
                        if (sync.syncMode == PureNoteSyncMode.aliyun && ready)
                          Text(
                            sync.directCredentials.aliyun.driveScope == 'backup'
                                ? (zh ? '备份盘' : 'Backup')
                                : (zh ? '资源库' : 'Resource'),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (ready)
                      Text(
                        '${zh ? "账号" : "Account"} · ${sync.accountLabel.isEmpty ? (zh ? "网盘未提供账号名" : "Name unavailable") : sync.accountLabel}',
                        key: const ValueKey('drive-account'),
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    Wrap(
                      spacing: 8,
                      children: [
                        TextButton.icon(
                          key: ValueKey(
                            sync.isAuthError
                                ? 'settings-sync-reauth-btn'
                                : 'direct-cloud-login-btn',
                          ),
                          onPressed: locked ? null : _openDirectCloudLogin,
                          icon: Icon(
                            ready
                                ? Icons.manage_accounts_outlined
                                : Icons.login_rounded,
                            size: 18,
                          ),
                          label: Text(
                            sync.isAuthError
                                ? (zh ? '重新登录' : 'Sign in again')
                                : ready
                                ? (zh ? '更换账号' : 'Change account')
                                : (zh ? '连接网盘' : 'Connect'),
                          ),
                        ),
                        TextButton(
                          key: const ValueKey('direct-cloud-sharecode-btn'),
                          onPressed: locked ? null : _openDirectCloudShareCode,
                          child: Text(zh ? '绑定码' : 'Link code'),
                        ),
                      ],
                    ),
                  ],
                  if (ready) ...[
                    if (report != null && last != null && !sync.isSyncing && !failed)
                      Text(
                        zh
                            ? '清单 v${report.manifestRevision} · ${report.totalFiles} 个文件 · 上传 ${report.uploaded} · 拉取 ${report.downloaded}'
                            : 'v${report.manifestRevision} · ${report.totalFiles} files · ↑${report.uploaded} ↓${report.downloaded}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    if (sync.isSyncing)
                      StreamBuilder<int>(
                        stream: Stream.periodic(const Duration(seconds: 1), (i) => i),
                        builder: (context, _) {
                          final stage = sync.syncProgress.split('：').first;
                          final count = RegExp(r'\((\d+)/(\d+)\)').firstMatch(stage);
                          final total = int.tryParse(count?.group(2) ?? '') ?? 0;
                          final current = int.tryParse(count?.group(1) ?? '') ?? 0;
                          final seconds = DateTime.now().difference(sync.syncStartedAt ?? DateTime.now()).inSeconds;
                          final step = switch (stage) {
                            String v when v.contains('提交') => 5,
                            String v when v.contains('上传') => 4,
                            String v when v.contains('拉取') || v.contains('更新') || v.contains('合并') => 3,
                            String v when v.contains('扫描') => 2,
                            String v when v.contains('读取') => 1,
                            _ => 0,
                          };
                          const labels = ['Connecting', 'Reading manifest', 'Scanning', 'Merging', 'Uploading', 'Committing'];
                          final description = zh ? stage : '${labels[step]} ${count?.group(0) ?? ""}';
                          final progress = total > 0 ? (current - 1).clamp(0, total) / total : null;
                          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('$description · ${seconds}s', style: Theme.of(context).textTheme.bodySmall),
                            const SizedBox(height: 6),
                            if (sync.isManualSyncing)
                              LinearProgressIndicator(minHeight: 4, value: progress)
                            else
                              Row(
                                key: const ValueKey('drive-stage-progress'),
                                children: [
                                  for (var index = 0; index < labels.length; index++)
                                    Expanded(child: Container(
                                      margin: const EdgeInsets.symmetric(horizontal: 1),
                                      height: 5,
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(3),
                                        color: index <= step ? scheme.primary : scheme.surfaceContainerHighest,
                                      ),
                                    )),
                                ],
                              ),
                          ]);
                        },
                      ),
                    SwitchListTile.adaptive(
                      key: const ValueKey('drive-auto-sync'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(zh ? '自动同步' : 'Auto Sync'),
                      value: sync.isRealtimeEnabled,
                      onChanged: _busy
                          ? null
                          : (value) => _run(() async {
                              await sync.setRealtimeEnabled(value);
                              await _persist();
                            }),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            sync.isSyncing
                                ? (zh ? '同步中…' : 'Syncing…')
                                : failed
                                ? (sync.isAuthError
                                      ? (zh ? '登录已过期' : 'Sign in again')
                                      : switch (status) {
                                          '429' =>
                                            zh
                                                ? '请求过于频繁，稍后重试'
                                                : 'Rate limited, retry later',
                                          '403' =>
                                            zh
                                                ? '网盘拒绝访问 (403)'
                                                : 'Access denied (403)',
                                          null when sync.lastError!.contains('同步保护') =>
                                            zh ? sync.lastError!.substring(sync.lastError!.indexOf('同步保护')) : 'Sync paused to protect your files',
                                          null when sync.lastError!.contains('超时') || sync.lastError!.contains('Timeout') =>
                                            zh ? '请求超时，请重试' : 'Timed out. Retry',
                                          null when sync.lastError!.contains('未确认同步清单') =>
                                            zh ? '云端未确认，请重试' : 'Sync unconfirmed',
                                          null =>
                                            zh
                                                ? '连接失败，请重试'
                                                : 'Connection failed',
                                          _ =>
                                            zh
                                                ? '同步失败 (HTTP $status)'
                                                : 'Sync failed (HTTP $status)',
                                        })
                                : sync.syncPaused
                                ? (zh ? '已暂停，点立即同步恢复' : 'Paused. Sync now to resume')
                                : sync.hasPendingChanges || (sync.lastReport?.hasDeferredChanges ?? false)
                                ? (zh ? '待同步' : 'Pending')
                                : last == null
                                ? (sync.isReachable
                                      ? (zh ? '已连接' : 'Connected')
                                      : (zh ? '等待连接' : 'Waiting'))
                                : (zh ? '已同步' : 'Synced'),
                            key: ValueKey(
                              failed
                                  ? 'settings-sync-error-banner'
                                  : sync.isSyncing
                                  ? 'settings-sync-progress-text'
                                  : 'settings-sync-state-label',
                            ),
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: failed ? scheme.error : null),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonalIcon(
                          key: const ValueKey('purecloud-sync-now-btn'),
                          onPressed: sync.isSyncing
                              ? sync.cancelDirectSync
                              : _busy ? null : _startPureCloudSyncInBackground,
                          icon: Icon(sync.isSyncing ? Icons.stop_rounded : Icons.sync_rounded, size: 18),
                          label: Text(sync.isSyncing
                              ? (zh ? '取消同步' : 'Cancel sync')
                              : (zh ? '立即同步' : 'Sync now')),
                        ),
                      ],
                    ),
                    if (!sync.isSyncing)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            TextButton.icon(
                              key: const ValueKey('restore-missing-drive-files'),
                              onPressed: () => _restoreMissingFiles(zh),
                              icon: const Icon(Icons.cloud_download_outlined, size: 18),
                              label: Text(zh ? '找回云端文件' : 'Recover cloud files'),
                            ),
                            if (failed && (sync.lastError?.contains('同步保护') ?? false))
                              TextButton.icon(
                                key: const ValueKey('resolve-sync-protection-keep-local'),
                                onPressed: () => _resolveSyncProtectionKeepLocal(zh),
                                icon: const Icon(Icons.merge_rounded, size: 18),
                                label: Text(zh ? '保留本地并合并同步' : 'Keep local & merge'),
                              ),
                          ],
                        ),
                      ),
                    if (last != null)
                      Text(
                        '${zh ? "最近同步：" : "Last sync: "}${formatWhen(last, chinese: zh)}',
                        key: const ValueKey('purecloud-sync-meta'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    const SizedBox(height: 8),
                  ],
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _customLeadingTile({
    required Widget leading,
    required String title,
    required String subtitle,
    required VoidCallback? onTap,
    Key? tileKey,
    bool rawSubtitle = false,
    Widget? trailing,
  }) => ListTile(
    key: tileKey,
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
    leading: leading,
    title: UiText(title),
    subtitle: rawSubtitle
        ? Text(subtitle, style: Theme.of(context).textTheme.bodySmall)
        : UiText(subtitle, style: Theme.of(context).textTheme.bodySmall),
    trailing:
        trailing ??
        Icon(
          Icons.chevron_right_rounded,
          size: 20,
          color: onTap == null ? Theme.of(context).disabledColor : null,
        ),
    onTap: _busy ? null : onTap,
  );

  Widget _aiSection() {
    final settings = host.settings;
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final defaultSupportsThinking = LlmModelRegistry.supportsThinkingFor(
      settings.defaultAiModelId,
    );
    return SettingsSection(
      title: 'AI',
      children: [
        ListenableBuilder(
          listenable: Listenable.merge([
            host.localModels,
            host.agentAccounts,
          ]),
          builder: (context, _) {
            final readyCount = host.localModels.downloadedModelIds.length;
            final zh = Localizations.localeOf(context).languageCode == 'zh';
            final localSummary = readyCount == 0
                ? (zh ? '按需下载 Qwen 离线模型' : 'Download offline Qwen models')
                : (zh
                      ? '已下载 $readyCount 个本地模型'
                      : '$readyCount local model(s) ready');
            final agentSummary = host.agentAccounts.connectionSummary(zh: zh);
            final permLabel = settings.agentAllowFileEdits
                ? (zh ? '可改文件' : 'Read/Write')
                : (zh ? '只读电脑文件' : 'Read-only');
            final extraConfigured = <String>[
              if (_geminiConfigured) 'Gemini',
              if (_openaiConfigured) 'GPT',
              if (_claudeConfigured) 'Claude',
              if (readyCount > 0) (zh ? '本地($readyCount)' : 'Local($readyCount)'),
            ];
            final moreSubtitle = extraConfigured.isEmpty
                ? (zh
                      ? 'Gemini / GPT / Claude API · 本地模型 · 默认偏好'
                      : 'Gemini / GPT / Claude APIs, local models & defaults')
                : (zh
                      ? '已配置：${extraConfigured.join(' · ')}'
                      : 'Configured: ${extraConfigured.join(' · ')}');

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _customLeadingTile(
                  tileKey: const ValueKey('settings-remote-agents-tile'),
                  leading: const AiBrandBadge(brand: AiBrand.gemini),
                  title: zh ? '桌面智能体（AGY · Codex）' : 'Desktop Agents (AGY · Codex)',
                  subtitle: '$agentSummary · $permLabel',
                  rawSubtitle: true,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => RemoteAgentsSettingsPage(host: host),
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                _customLeadingTile(
                  tileKey: const ValueKey('settings-api-key-tile'),
                  leading: const AiBrandBadge(brand: AiBrand.deepseek),
                  title: 'DeepSeek API Key',
                  subtitle: _keyUnavailable
                      ? '安全存储暂不可用'
                      : _configured
                      ? '已安全配置'
                      : '尚未配置',
                  onTap: _openApiKeyDialog,
                ),
                const SizedBox(height: 2),
                Theme(
                  data: theme.copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    key: const ValueKey('settings-more-ai-expansion'),
                    initiallyExpanded: false,
                    tilePadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 2,
                    ),
                    childrenPadding: EdgeInsets.zero,
                    leading: const IconBadge(Icons.auto_awesome_outlined),
                    title: Text(
                      zh ? '更多模型与 API' : 'More Models & APIs',
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: paper.ink,
                      ),
                    ),
                    subtitle: Text(
                      moreSubtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: paper.inkMuted,
                      ),
                    ),
                    children: [
                      _customLeadingTile(
                        tileKey: const ValueKey('settings-gemini-api-key-tile'),
                        leading: const AiBrandBadge(brand: AiBrand.gemini),
                        title: 'Gemini API Key',
                        subtitle: _geminiKeyUnavailable
                            ? '安全存储暂不可用'
                            : _geminiConfigured
                            ? '已安全配置'
                            : '尚未配置',
                        onTap: _openGeminiApiKeyDialog,
                      ),
                      const SizedBox(height: 2),
                      _customLeadingTile(
                        tileKey: const ValueKey('settings-openai-api-key-tile'),
                        leading: const AiBrandBadge(brand: AiBrand.openai),
                        title: 'GPT (OpenAI) API Key',
                        subtitle: _openaiKeyUnavailable
                            ? '安全存储暂不可用'
                            : _openaiConfigured
                            ? '已安全配置'
                            : '尚未配置',
                        onTap: _openOpenAiApiKeyDialog,
                      ),
                      const SizedBox(height: 2),
                      _customLeadingTile(
                        tileKey: const ValueKey('settings-claude-api-key-tile'),
                        leading: const AiBrandBadge(brand: AiBrand.claude),
                        title: 'Claude API Key',
                        subtitle: _claudeKeyUnavailable
                            ? '安全存储暂不可用'
                            : _claudeConfigured
                            ? '已安全配置'
                            : '尚未配置',
                        onTap: _openClaudeApiKeyDialog,
                      ),
                      const SizedBox(height: 2),
                      _customLeadingTile(
                        tileKey: const ValueKey('settings-local-models-tile'),
                        leading: const AiBrandBadge(brand: AiBrand.qwen),
                        title: '本地模型管理',
                        subtitle: localSummary,
                        rawSubtitle: true,
                        onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute<void>(
                            builder: (_) => LocalLlmModelsPage(host: host),
                          ),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Builder(
                        builder: (tileCtx) => _customLeadingTile(
                          tileKey: const ValueKey('settings-default-model-tile'),
                          leading: AiBrandBadge.forModelId(
                            settings.defaultAiModelId,
                          ),
                          title: '默认模型',
                          subtitle: _currentDefaultModelSummary(tileCtx),
                          rawSubtitle: true,
                          onTap: () => unawaited(_chooseDefaultModel(tileCtx)),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Builder(
                        builder: (tileCtx) => _customLeadingTile(
                          tileKey: const ValueKey(
                            'settings-default-thinking-tile',
                          ),
                          leading: const IconBadge(
                            Icons.psychology_alt_outlined,
                          ),
                          title: '默认思考程度',
                          subtitle: _currentDefaultThinkingSummary(tileCtx),
                          rawSubtitle: true,
                          onTap: defaultSupportsThinking
                              ? () => unawaited(
                                  _chooseDefaultThinkingLevel(tileCtx),
                                )
                              : null,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _appearanceSection() {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final settings = host.settings;
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final activeId = normalizeAccentId(
      settings.accent,
      hex: settings.accentHex,
    );
    final customActive = isCustomAccentActive(
      settings.accent,
      settings.accentHex,
    );
    final customHex = normalizeAccentHex(settings.accentHex);
    final customColor = customActive && customHex != null
        ? accentColor('custom', customHex)
        : tokens.accent;

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Column(
                key: const ValueKey('settings-accent-tile'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: UiText(
                            '外观',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: paper.inkMuted,
                              letterSpacing: 0.4,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        ValueListenableBuilder<DisplayRefreshSnapshot>(
                          valueListenable: _refreshService.listenable,
                          builder: (context, snap, _) => Text(
                            snap.subtleHzLabel,
                            key: const ValueKey('settings-refresh-rate-label'),
                            style: EditorialStyle.tabular(
                              theme.textTheme.labelSmall?.copyWith(
                                fontSize: 11.0,
                                fontWeight: FontWeight.w400,
                                letterSpacing: 0.15,
                                color: paper.inkSubtle.withValues(alpha: 0.70),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        _CustomAccentTrigger(
                          key: const ValueKey('settings-accent-custom-btn'),
                          zh: zh,
                          narrow: constraints.maxWidth < 400,
                          customActive: customActive,
                          customHex: customHex,
                          customColor: customColor,
                          enabled: !_busy,
                          onTap: _chooseCustomAccent,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  LiquidCard(
                    key: const ValueKey('settings-accent-palette-card'),
                    radius: 22,
                    elevation: 0.85,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var row = 0; row < 2; row++) ...[
                          if (row > 0) const SizedBox(height: 8),
                          Row(
                            children: [
                              for (var col = 0; col < 3; col++)
                                Expanded(
                                  child: Builder(
                                    builder: (ctx) {
                                      final visibleSlots =
                                          resolveRecentAccentSlots(
                                            settings.recentAccents,
                                          );
                                      final slot = visibleSlots[row * 3 + col];
                                      final isCustomSlot = slot.id.startsWith(
                                        'custom:',
                                      );
                                      final slotHex = slot.hex.substring(1);
                                      final selected = isCustomSlot
                                          ? (customActive &&
                                                customHex == slotHex)
                                          : (!customActive &&
                                                activeId == slot.id);
                                      return _AccentPaletteSwatch(
                                        key: ValueKey(
                                          isCustomSlot
                                              ? 'settings-accent-dot-hex-$slotHex'
                                              : 'settings-accent-dot-${slot.id}',
                                        ),
                                        preset: slot,
                                        label: zh ? slot.zhLabel : slot.enLabel,
                                        selected: selected,
                                        onTap: _busy
                                            ? null
                                            : () => unawaited(
                                                isCustomSlot
                                                    ? _selectAccentCustomHex(
                                                        slotHex,
                                                      )
                                                    : _selectAccentPreset(
                                                        slot.id,
                                                      ),
                                              ),
                                      );
                                    },
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 10),
              Padding(
                key: const ValueKey('settings-theme-tile'),
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    CloudGlassSegmentedBar<String>(
                      soft: true,
                      selected: settings.theme,
                      onChanged: (value) {
                        if (!_busy) unawaited(_selectThemeMode(value));
                      },
                      items: [
                        SpringSegmentItem<String>(
                          value: 'system',
                          itemKey: const ValueKey('settings-theme-mode-system'),
                          label: zh ? '跟随系统' : 'System',
                        ),
                        SpringSegmentItem<String>(
                          value: 'light',
                          itemKey: const ValueKey('settings-theme-mode-light'),
                          label: zh ? '浅色' : 'Light',
                        ),
                        SpringSegmentItem<String>(
                          value: 'dark',
                          itemKey: const ValueKey('settings-theme-mode-dark'),
                          label: zh ? '深色' : 'Dark',
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 18),

              LiquidCard(
                radius: 22,
                elevation: 0.75,
                child: ListTile(
                  key: const ValueKey('settings-language-tile'),
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 2,
                  ),
                  leading: const IconBadge(Icons.language_rounded, size: 34),
                  title: const UiText('语言'),
                  subtitle: Text(switch (settings.language) {
                    'zh' => '简体中文',
                    'en' => 'English',
                    _ => uiLabel(context, '跟随系统'),
                  }, style: theme.textTheme.bodySmall),
                  trailing: const Icon(Icons.chevron_right_rounded, size: 20),
                  onTap: _busy ? null : _chooseLanguage,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _moreAdvancedSection() {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: LiquidCard(
        radius: 22,
        elevation: 0.75,
        child: Theme(
          data: theme.copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            key: const ValueKey('settings-more-advanced-expansion'),
            initiallyExpanded: false,
            tilePadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 4,
            ),
            childrenPadding: EdgeInsets.zero,
            leading: const IconBadge(Icons.tune_rounded),
            title: Text(
              zh ? '更多高级设置' : 'More Advanced Settings',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            subtitle: Text(
              zh
                  ? '字体缩放、整库备份恢复与底层高级参数'
                  : 'Font scale, vault backup/restore & low-level options',
              style: theme.textTheme.bodySmall?.copyWith(color: paper.inkMuted),
            ),
            children: [
              const SizedBox(height: 4),
              Padding(
                key: const ValueKey('settings-font-scale-row'),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const IconBadge(Icons.format_size_rounded),
                        const SizedBox(width: 16),
                        Expanded(
                          child: UiText(
                            '字体大小',
                            style: theme.textTheme.bodyLarge?.copyWith(
                              fontSize: 15,
                            ),
                          ),
                        ),
                        Text(
                          '${(_fontScale * 100).round()}%',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: paper.inkMuted,
                          ),
                        ),
                      ],
                    ),
                    Slider(
                      key: const ValueKey('settings-font-scale-slider'),
                      value: _fontScale,
                      min: 0.8,
                      max: 1.4,
                      divisions: 12,
                      onChanged: _busy
                          ? null
                          : (v) => setState(() => _fontScale = v),
                      onChangeEnd: _busy
                          ? null
                          : (v) {
                              final previous = host.settings.fontScale;
                              _applyAppearanceMutation(
                                apply: () => host.settings.fontScale = v,
                                rollback: () {
                                  host.settings.fontScale = previous;
                                  _fontScale = previous;
                                },
                              );
                            },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              _tile(
                Icons.inventory_2_outlined,
                '备份整个记录库',
                '导出全部 Books与附件为 ZIP',
                () => _run(() => transfer.export(context, entireVault: true)),
                tileKey: const ValueKey('settings-backup-tile'),
              ),
              const SizedBox(height: 4),
              _tile(
                Icons.restore_rounded,
                '从备份恢复',
                '预览 ZIP，选择跳过、另存或覆盖',
                () => _run(() => transfer.restore(context)),
                tileKey: const ValueKey('settings-restore-tile'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dataAndSafetySection() => SettingsSection(
    title: '数据与安全',
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Row(children: [
          const Icon(Icons.folder_open_rounded, size: 20),
          const SizedBox(width: 12),
          Expanded(child: SelectableText(
            '${Localizations.localeOf(context).languageCode == "zh" ? "当前笔记目录" : "Current notes folder"}\n${host.library.repo.fs.label}',
            key: const ValueKey('current-notes-folder'),
            style: Theme.of(context).textTheme.bodySmall,
          )),
        ]),
      ),
      _tile(
        Icons.delete_outline_rounded,
        '回收站',
        '查看和恢复移除的内容',
        () => Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => TrashPage(library: host.library),
          ),
        ),
        tileKey: const ValueKey('settings-trash-tile'),
      ),
    ],
  );

  Widget _developerEntryFooter() {
    final paper = PaperPalette.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 12),
      child: Center(
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: const ValueKey('settings-developer-entry'),
            borderRadius: BorderRadius.circular(12),
            hoverColor: paper.mistIce,
            onTap: _busy ? null : () => _openDeveloperOptions(),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.tune_rounded, size: 15, color: paper.inkSubtle),
                  const SizedBox(width: 6),
                  Flexible(
                    child: UiText(
                      '开发者选项与说明',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: paper.inkMuted,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 16,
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

  @override
  Widget build(BuildContext context) {
    final reduced = host.settings.effectiveGlassEffects == 'reduced';

    return PopScope(
      canPop: !_busy,
      child: LiquidAmbientCanvas(
        slot: 'records',
        reduced: reduced,
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            flexibleSpace: const DesktopTitleBarDragRegion(),
            title: const UiText('设置'),
            actions: const [DesktopWindowControls(inAppBar: true)],
          ),
          body: AbsorbPointer(
            absorbing: _busy,
            child: PureCenteredBody(
              maxWidth: RecordingStyle.innerPageMaxWidth,
              child: ListView(
                key: const ValueKey('settings-main-list'),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 32),
                children: [
                  _appearanceSection(),
                  _cloudSyncSection(),
                  _aiSection(),
                  _dataAndSafetySection(),
                  _moreAdvancedSection(),
                  _developerEntryFooter(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CustomAccentTrigger extends StatelessWidget {
  const _CustomAccentTrigger({
    super.key,
    required this.zh,
    required this.narrow,
    required this.customActive,
    required this.customHex,
    required this.customColor,
    required this.enabled,
    required this.onTap,
  });

  final bool zh;
  final bool narrow;
  final bool customActive;
  final String? customHex;
  final Color customColor;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final tokens = paper.tokens;
    final label = customActive
        ? (narrow || customHex == null
              ? (zh ? '自定义' : 'Custom')
              : (zh ? '自定义 · #$customHex' : 'Custom · #$customHex'))
        : (zh ? '自定义' : 'Custom');

    return SpringPressScale(
      enabled: enabled,
      pressedScale: 0.97,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: enabled ? onTap : null,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: EdgeInsets.symmetric(
              horizontal: customActive ? 10 : 6,
              vertical: customActive ? 5 : 4,
            ),
            decoration: customActive
                ? BoxDecoration(
                    color: paper.accentSoft,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: tokens.accent, width: 1.5),
                  )
                : null,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (customActive) ...[
                  Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      color: customColor,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.45),
                        width: 1.0,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.0,
                    fontWeight: customActive
                        ? FontWeight.w600
                        : FontWeight.w500,
                    color: customActive ? tokens.accentText : paper.inkMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AccentPaletteSwatch extends StatelessWidget {
  const _AccentPaletteSwatch({
    super.key,
    required this.preset,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final PureAccentPreset preset;
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;
    final isObsidian = preset.id == 'obsidian';
    final outerRingColor = selected
        ? (dark && isObsidian ? const Color(0xFFF1F5FF) : preset.color)
        : Colors.transparent;
    final innerBorderColor = dark && isObsidian && !selected
        ? const Color(0x57F1F5FF)
        : Colors.white.withValues(alpha: dark ? 0.16 : 0.45);

    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: SpringPressScale(
          enabled: onTap != null,
          pressedScale: 0.92,
          child: MouseRegion(
            cursor: onTap != null
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 4),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      width: 44,
                      height: 44,
                      padding: const EdgeInsets.all(2.5),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: selected
                            ? paper.tokens.surfaceCardTopSolid
                            : Colors.transparent,
                        border: Border.all(color: outerRingColor, width: 2.0),
                      ),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: preset.color,
                          border: Border.all(
                            color: innerBorderColor,
                            width: dark && isObsidian && !selected ? 1.5 : 0.8,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: preset.color.withValues(
                                alpha: dark ? 0.34 : 0.24,
                              ),
                              blurRadius: 10,
                              spreadRadius: -2,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child: selected
                            ? Center(
                                child: Icon(
                                  Icons.check_rounded,
                                  size: 16,
                                  color: PureThemeTokens.contrastRatio(
                                            Colors.white,
                                            preset.color,
                                          ) >=
                                          3.2
                                      ? Colors.white
                                      : const Color(0xFF182032),
                                ),
                              )
                            : null,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12.0,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: selected ? paper.ink : paper.inkMuted,
                        height: 1.2,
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
  }
}

class _CustomAccentDialog extends StatefulWidget {
  const _CustomAccentDialog({required this.initialHex, required this.zh});

  final String initialHex;
  final bool zh;

  @override
  State<_CustomAccentDialog> createState() => _CustomAccentDialogState();
}

class _CustomAccentDialogState extends State<_CustomAccentDialog> {
  late final TextEditingController _controller;
  late HSVColor _hsv;

  @override
  void initState() {
    super.initState();
    final clean = normalizeAccentHex(widget.initialHex) ?? '09090B';
    _controller = TextEditingController(text: '#$clean');
    _hsv = HSVColor.fromColor(Color(int.parse('FF$clean', radix: 16)));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String? get _cleanHex => normalizeAccentHex(_controller.text);

  void _applyColor(Color color) {
    final hex = PureThemeTokens.formatHexColor(color);
    _hsv = HSVColor.fromColor(color);
    _controller.value = TextEditingValue(
      text: hex,
      selection: TextSelection.collapsed(offset: hex.length),
    );
    setState(() {});
  }

  void _applyHsv(HSVColor next) {
    _hsv = next;
    final hex = PureThemeTokens.formatHexColor(next.toColor());
    _controller.value = TextEditingValue(
      text: hex,
      selection: TextSelection.collapsed(offset: hex.length),
    );
    setState(() {});
  }

  Widget _gradientSlider({
    required Key key,
    required double value,
    required Gradient gradient,
    required Color thumbColor,
    required ValueChanged<double> onChanged,
  }) {
    return SizedBox(
      height: 22,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            height: 10,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              gradient: gradient,
              border: Border.all(
                color: Colors.black.withValues(alpha: 0.12),
                width: 0.8,
              ),
            ),
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 10,
              activeTrackColor: Colors.transparent,
              inactiveTrackColor: Colors.transparent,
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7.5),
              thumbColor: thumbColor,
            ),
            child: Slider(
              key: key,
              value: value.clamp(0.0, 1.0),
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    final theme = Theme.of(context);
    final clean = _cleanHex;
    final previewColor = clean != null
        ? Color(int.parse('FF$clean', radix: 16))
        : paper.tokens.accent;
    final activePreset = clean != null ? lookupAccentByHex(clean) : null;
    final showLightOptimizeTip =
        clean != null &&
        PureThemeTokens.needsLightContrastAdjustment(previewColor);
    final dialogWidth = math.min(420.0, MediaQuery.sizeOf(context).width - 40);
    final maxPaletteHeight = math.max(
      180.0,
      math.min(300.0, MediaQuery.sizeOf(context).height * 0.42),
    );
    final hueColor = HSVColor.fromAHSV(1, _hsv.hue, 1, 1).toColor();

    return AlertDialog(
      title: Text(widget.zh ? '自定义主题色' : 'Custom Accent Color'),
      content: SizedBox(
        width: dialogWidth,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: previewColor,
                      shape: BoxShape.circle,
                      border: Border.all(color: paper.hairlineStrong),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      key: const ValueKey('settings-custom-hex-input'),
                      controller: _controller,
                      autocorrect: false,
                      enableSuggestions: false,
                      style: EditorialStyle.tabular(
                        theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      decoration: InputDecoration(
                        labelText: '#RRGGBB',
                        hintText: '#EC4899',
                        isDense: true,
                        suffixText: activePreset != null
                            ? (widget.zh
                                  ? activePreset.zhLabel
                                  : activePreset.enLabel)
                            : null,
                        errorText:
                            _controller.text.trim().isNotEmpty && clean == null
                            ? (widget.zh ? '请输入 6 位颜色值' : 'Invalid hex color')
                            : null,
                      ),
                      onChanged: (_) {
                        final parsed = _cleanHex;
                        if (parsed != null) {
                          _hsv = HSVColor.fromColor(
                            Color(int.parse('FF$parsed', radix: 16)),
                          );
                        }
                        setState(() {});
                      },
                      onSubmitted: (_) {
                        if (_cleanHex != null) {
                          Navigator.pop(context, _cleanHex);
                        }
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _gradientSlider(
                key: const ValueKey('settings-custom-hue-slider'),
                value: _hsv.hue / 360.0,
                thumbColor: hueColor,
                gradient: const LinearGradient(
                  colors: [
                    Color(0xFFFF0000),
                    Color(0xFFFFFF00),
                    Color(0xFF00FF00),
                    Color(0xFF00FFFF),
                    Color(0xFF0000FF),
                    Color(0xFFFF00FF),
                    Color(0xFFFF0000),
                  ],
                ),
                onChanged: (v) => _applyHsv(_hsv.withHue((v * 360.0).clamp(0.0, 359.9))),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: _gradientSlider(
                      key: const ValueKey('settings-custom-sat-slider'),
                      value: _hsv.saturation,
                      thumbColor: HSVColor.fromAHSV(1, _hsv.hue, _hsv.saturation, 1).toColor(),
                      gradient: LinearGradient(
                        colors: [Colors.white, hueColor],
                      ),
                      onChanged: (v) => _applyHsv(_hsv.withSaturation(v)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _gradientSlider(
                      key: const ValueKey('settings-custom-val-slider'),
                      value: _hsv.value,
                      thumbColor: previewColor,
                      gradient: LinearGradient(
                        colors: [
                          Colors.black,
                          HSVColor.fromAHSV(1, _hsv.hue, _hsv.saturation, 1).toColor(),
                        ],
                      ),
                      onChanged: (v) => _applyHsv(_hsv.withValue(v)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxPaletteHeight),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var gi = 0; gi < kExtendedAccentGroups.length; gi++) ...[
                        if (gi > 0) const SizedBox(height: 9),
                        Padding(
                          padding: const EdgeInsets.only(left: 2, bottom: 5),
                          child: Text(
                            widget.zh
                                ? kExtendedAccentGroups[gi].zhTitle
                                : kExtendedAccentGroups[gi].enTitle,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: paper.inkMuted,
                              fontWeight: FontWeight.w600,
                              fontSize: 11,
                            ),
                          ),
                        ),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final swatch in kExtendedAccentGroups[gi].colors)
                              Builder(
                                builder: (ctx) {
                                  final hexNoHash = swatch.hex.substring(1);
                                  final isSelected = clean == hexNoHash;
                                  final label = widget.zh
                                      ? swatch.zhLabel
                                      : swatch.enLabel;
                                  return Tooltip(
                                    message: '$label (${swatch.hex})',
                                    child: GestureDetector(
                                      key: ValueKey(
                                        'settings-custom-swatch-$hexNoHash',
                                      ),
                                      onTap: () => _applyColor(swatch.color),
                                      child: Container(
                                        width: 28,
                                        height: 28,
                                        decoration: BoxDecoration(
                                          color: swatch.color,
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: isSelected
                                                ? paper.ink
                                                : Colors.white.withValues(
                                                    alpha: 0.48,
                                                  ),
                                            width: isSelected ? 2.2 : 1.0,
                                          ),
                                          boxShadow: isSelected
                                              ? [
                                                  BoxShadow(
                                                    color: swatch.color
                                                        .withValues(alpha: 0.45),
                                                    blurRadius: 8,
                                                    spreadRadius: -1,
                                                  ),
                                                ]
                                              : null,
                                        ),
                                        child: isSelected
                                            ? Center(
                                                child: Icon(
                                                  Icons.check_rounded,
                                                  size: 13,
                                                  color:
                                                      PureThemeTokens.contrastRatio(
                                                            Colors.white,
                                                            swatch.color,
                                                          ) >=
                                                          3.2
                                                      ? Colors.white
                                                      : const Color(0xFF182032),
                                                ),
                                              )
                                            : null,
                                      ),
                                    ),
                                  );
                                },
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (showLightOptimizeTip) ...[
                const SizedBox(height: 10),
                Text(
                  widget.zh ? '已自动优化明度以保证文字清晰' : 'Brightness will be auto-adjusted for clear readability',
                  key: const ValueKey('settings-custom-lum-tip'),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: paper.inkMuted,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(widget.zh ? '取消' : 'Cancel'),
        ),
        FilledButton(
          key: const ValueKey('settings-custom-hex-apply'),
          onPressed: clean == null ? null : () => Navigator.pop(context, clean),
          child: Text(widget.zh ? '应用' : 'Apply'),
        ),
      ],
    );
  }
}
