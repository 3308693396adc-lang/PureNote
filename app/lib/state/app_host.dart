import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../ai/agents/agent_account_manager.dart';
import '../ai/local_llm/llm_model_registry.dart';
import '../ai/local_llm/llm_provider_router.dart';
import '../ai/local_llm/local_llm_runtime_manager.dart';
import '../ai/local_llm/local_model_manager.dart';
import '../cloud/purecloud_realtime_sync.dart';
import '../cloud/purenote_mirror_service.dart';
import '../editor/vault_server.dart';
import '../focus/focus_controller.dart';
import '../projects/project_store.dart';
import '../scan/scan_service.dart';
import '../secrets/secret_store.dart';
import '../settings/app_settings.dart';
import '../sync/tsnet_service.dart';
import '../vault/vault_fs.dart';
import 'library_controller.dart';

class AppHost {
  AppHost({
    required this.library,
    required this.openAi,
    required this.themeMode,
    required this.setThemeMode,
    required this.settings,
    required this.secrets,
    required this.server,
    required this.onSettingsChanged,
    this.onAppearanceChangedImmediate,
    LocalModelManager? localModels,
    LocalLlmRuntimeManager? localLlmRuntime,
    LlmProviderRouter? llmRouter,
    AgentAccountManager? agentAccounts,
    TsnetService? tsnet,
    PureNoteMirrorService? cloudMirror,
    PureCloudRealtimeSyncService? pureCloudSync,
  }) : localModels = localModels ?? LocalModelManager.instance,
       localLlmRuntime = localLlmRuntime ?? LocalLlmRuntimeManager.instance,
       tsnet = tsnet ?? TsnetService.instance,
       _ownsAgentAccounts = agentAccounts == null,
       _cloudMirror = cloudMirror,
       _ownsCloudMirror = cloudMirror == null,
       _pureCloudSync = pureCloudSync,
       _ownsPureCloudSync = pureCloudSync == null {
    this.localModels.onBeforeDeleteModel = (modelId) =>
        this.localLlmRuntime.unload(onlyIfModelId: modelId);
    this.agentAccounts =
        agentAccounts ??
        AgentAccountManager(
          secrets: secrets,
          tsnet: this.tsnet,
          workspaceRootProvider: () => settings.vaultPath,
          allowWriteFilesProvider: () => settings.agentAllowFileEdits,
          silentAutoConnectProvider: () =>
              settings.silentAutoConnectDesktopAgents,
        );
    this.llmRouter =
        llmRouter ??
        LlmProviderRouter(
          modelManager: this.localModels,
          runtimeManager: this.localLlmRuntime,
          agentAccounts: this.agentAccounts,
          allowWriteFilesProvider: () => settings.agentAllowFileEdits,
        );
  }

  final LibraryController library;
  final VoidCallback openAi;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> setThemeMode;
  final AppSettings settings;
  final SecretStore secrets;
  final VaultServer server;
  final Future<void> Function() onSettingsChanged;
  final VoidCallback? onAppearanceChangedImmediate;
  final LocalModelManager localModels;
  final LocalLlmRuntimeManager localLlmRuntime;
  final TsnetService tsnet;
  final bool _ownsAgentAccounts;
  late final AgentAccountManager agentAccounts;
  late final LlmProviderRouter llmRouter;

  /// Resolves the active model, thinking level, API key, and endpoint for quick
  /// actions (translation, OCR polish, vision recognition, mind-map review),
  /// strictly governed by Settings -> AI defaults (default: Gemini Helium at
  /// `minimal` thinking) and decoupled from AI Assistant chat selections.
  Future<({
    ResolvedQuickAiTarget target,
    String apiKey,
    String baseUrl,
    String deepSeekApiKey,
    String geminiApiKey,
    String openAiApiKey,
    String claudeApiKey,
  })> resolveQuickAiRequest() async {
    var deepSeekKey = '';
    var geminiKey = '';
    var openAiKey = '';
    var claudeKey = '';
    try {
      deepSeekKey = (await secrets.read() ?? '').trim();
    } catch (_) {}
    try {
      geminiKey = (await secrets.readGeminiKey() ?? '').trim();
    } catch (_) {}
    try {
      openAiKey = (await secrets.readOpenAiKey() ?? '').trim();
    } catch (_) {}
    try {
      claudeKey = (await secrets.readClaudeKey() ?? '').trim();
    } catch (_) {}

    final target = LlmModelRegistry.resolveQuickActionTarget(
      defaultModelId: settings.defaultAiModelId,
      defaultThinkingLevel: settings.defaultAiThinkingLevel,
      explicitlyConfigured: settings.defaultAiModelExplicit,
      hasGeminiApiKey: geminiKey.isNotEmpty,
      hasDeepSeekApiKey: deepSeekKey.isNotEmpty,
      hasOpenAiApiKey: openAiKey.isNotEmpty,
      hasClaudeApiKey: claudeKey.isNotEmpty,
      downloadedLocalIds: localModels.downloadedModelIds,
      deepSeekModelName: settings.aiModel,
      openAiModelName: settings.openaiModel,
      claudeModelName: settings.claudeModel,
    );
    final isGemini = target.model.isGemini;
    final isOpenAi = target.model.isOpenAiApi;
    final isClaude = target.model.isClaudeApi;
    final isLocal = target.model.isLocal;
    final apiKey = isLocal
        ? ''
        : (isGemini
              ? geminiKey
              : isOpenAi
              ? openAiKey
              : isClaude
              ? claudeKey
              : deepSeekKey);
    final baseUrl = isGemini
        ? geminiOfficialBaseUrl
        : isOpenAi
        ? settings.openaiBaseUrl
        : isClaude
        ? settings.claudeBaseUrl
        : settings.aiBaseUrl;
    return (
      target: target,
      apiKey: apiKey,
      baseUrl: baseUrl,
      deepSeekApiKey: deepSeekKey,
      geminiApiKey: geminiKey,
      openAiApiKey: openAiKey,
      claudeApiKey: claudeKey,
    );
  }
  final session = SessionBridge();
  Future<void> chatWriteQueue = Future.value();
  FocusController? _focus;
  VaultFs? _focusFs;
  final ValueNotifier<FocusController?> focusNotifier =
      ValueNotifier<FocusController?>(null);
  FocusController? get focusIfInitialized => _focus;
  FocusController get focus => initializeFocus();

  FocusController initializeFocus() {
    final fs = library.repo.fs;
    if (_focus == null || !identical(_focusFs, fs)) {
      _focus?.dispose();
      _focusFs = fs;
      _focus = FocusController(() => fs)..initialize();
      if (!_disposed) {
        focusNotifier.value = _focus;
      }
    }
    return _focus!;
  }

  ProjectStore? _projects;
  VaultFs? _projectsFs;
  ProjectStore get projects {
    final fs = library.repo.fs;
    if (_projects == null || !identical(_projectsFs, fs)) {
      _projectsFs = fs;
      _projects = ProjectStore(library.repo);
    }
    return _projects!;
  }

  PureNoteMirrorService? _cloudMirror;
  VaultFs? _cloudMirrorFs;
  final bool _ownsCloudMirror;

  PureNoteMirrorService? get cloudMirrorIfInitialized => _cloudMirror;

  PureNoteMirrorService get cloudMirror {
    final fs = library.repo.fs;
    if (_cloudMirror == null ||
        (_ownsCloudMirror && !identical(_cloudMirrorFs, fs))) {
      if (_ownsCloudMirror) {
        _cloudMirror?.dispose();
      }
      _cloudMirrorFs = fs;
      _cloudMirror = PureNoteMirrorService(
        bridgeConfigLoader: () async => null,
        repoProvider: () => library.repo,
        settings: settings,
      );
    }
    return _cloudMirror!;
  }

  final ValueNotifier<int> aiChatsRevision = ValueNotifier<int>(0);
  Future<void>? _appearancePersistQueue;

  /// Applies appearance/theme mutations synchronously on the current UI frame
  /// without waiting on disk or cloud mirror I/O.
  void notifyAppearanceImmediate() {
    final mode = switch (settings.theme) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    if (onAppearanceChangedImmediate != null) {
      onAppearanceChangedImmediate!();
    } else {
      setThemeMode(mode);
    }
  }

  /// Serializes background persistence of appearance settings so rapid theme
  /// taps never block UI frames or race on disk writes.
  Future<void> persistAppearanceInBackground() {
    final prev = _appearancePersistQueue;
    late final Future<void> tracked;
    final current = () async {
      if (prev != null) {
        try {
          await prev;
        } catch (_) {}
      }
      await settings.save();
      if (onAppearanceChangedImmediate == null) {
        await onSettingsChanged();
      } else {
        cloudMirrorIfInitialized?.notifySettingsChanged();
        final sync = pureCloudSyncIfInitialized;
        if (sync != null) {
          sync.notifyAppearanceChanged().catchError((Object _) => false);
        }
      }
    }();
    tracked = current.catchError((Object _) {}).whenComplete(() {
      if (identical(_appearancePersistQueue, tracked)) {
        _appearancePersistQueue = null;
      }
    });
    _appearancePersistQueue = tracked;
    return current;
  }

  PureCloudRealtimeSyncService? _pureCloudSync;
  final bool _ownsPureCloudSync;

  PureCloudRealtimeSyncService? get pureCloudSyncIfInitialized =>
      _pureCloudSync;

  PureCloudRealtimeSyncService get pureCloudSync {
    if (_pureCloudSync == null) {
      _pureCloudSync = PureCloudRealtimeSyncService(
        libraryProvider: () => library,
        settings: settings,
        directOnly: true,
        onAppearanceUpdated: () async {
          setThemeMode(switch (settings.theme) {
            'light' => ThemeMode.light,
            'dark' => ThemeMode.dark,
            _ => ThemeMode.system,
          });
          await onSettingsChanged();
        },
        onFocusChanged: () async {
          await _focus?.reloadExternal();
        },
        onAiChatsChanged: () {
          aiChatsRevision.value++;
        },
        activeEditQuery: () => (
          path: session.activeEditingPath,
          hasUnsavedDraft: session.hasUnsavedChanges?.call() ?? false,
        ),
        reloadCleanEditorCallback: (changedPaths) async {
          await session.reloadFromDiskIfClean?.call(changedPaths);
        },
      );
    } else {
      _pureCloudSync!.rebindVaultIfNeeded();
    }
    return _pureCloudSync!;
  }

  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _focus?.dispose();
    _focus = null;
    focusNotifier.value = null;
    focusNotifier.dispose();
    if (_ownsCloudMirror) {
      _cloudMirror?.dispose();
    }
    _cloudMirror = null;
    if (_ownsPureCloudSync) {
      _pureCloudSync?.dispose();
    }
    _pureCloudSync = null;
    if (_ownsAgentAccounts) {
      agentAccounts.dispose();
    }
    aiChatsRevision.dispose();
  }

  ScanAiDraft? scanDraft;
}

class SessionBridge {
  String? title;
  String? activeEditingPath;
  bool pinNote = false;
  bool Function()? hasUnsavedChanges;
  Future<void> Function(List<String> changedPaths)? reloadFromDiskIfClean;
  Future<String?> Function()? markdown;
  Future<String?> Function()? selection;
  Future<void> Function(String markdown)? insertMarkdown;
  Future<List<Uint8List>> Function()? noteImages;

  void clear() {
    title = null;
    activeEditingPath = null;
    pinNote = false;
    hasUnsavedChanges = null;
    reloadFromDiskIfClean = null;
    markdown = null;
    selection = null;
    insertMarkdown = null;
    noteImages = null;
  }
}
