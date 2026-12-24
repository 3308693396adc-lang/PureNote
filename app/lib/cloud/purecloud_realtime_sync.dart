import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../settings/app_settings.dart';
import '../state/library_controller.dart';
import '../sync/tsnet_service.dart';
import '../vault/vault_changes.dart';
import '../vault/vault_fs.dart';
import '../vault/directory_vault_fs.dart';
import 'cloudglass_bridge.dart';
import 'cloudglass_vault_sync.dart';
import 'direct/aliyun_direct_client.dart';
import 'direct/direct_credentials_store.dart';
import 'direct/google_drive_direct_backend.dart';
import 'direct/quark_direct_client.dart';
import 'direct/webdav_direct_backend.dart';
import 'google_drive_client.dart';
import 'purenote_cloud_backend.dart';
import 'direct/direct_sync_session.dart';

enum PureNoteSyncVisualState {
  synced,
  silentSyncing,
  manualSyncing,
  error,
  unconfigured,
  disabled,
}

/// Unified real-time bidirectional synchronization scheduler for PureNote across:
/// 1. **PureCloud Hub (`:5245`)**: sub-second `/v1/sync/watch` long-poll + 1.5s local debounce.
/// 2. **Standalone Cloud Drives (`Quark` / `Aliyun` / `Google Drive` / `WebDAV`)**:
///    automatic creation of `/Pure Note`, 1.5s local
///    debounce push, and lightweight 18s foreground manifest revision polling +
///    instant resume check, storing identical manifest & blobs in `/Pure Note`.
class PureCloudRealtimeSyncService extends ChangeNotifier {
  PureCloudRealtimeSyncService({
    required this.libraryProvider,
    required this.settings,
    this.onAppearanceUpdated,
    this.onFocusChanged,
    this.onAiChatsChanged,
    this.activeEditQuery,
    this.reloadCleanEditorCallback,
    this.directOnly = false,
    this.configLoader,
    this.pairingSaver,
    this.clientFactory,
    TsnetService? tsnetService,
    DirectCredentialsStore? directCredentialsStore,
    this.directBackendFactory,
    this.quarkClientFactory,
    this.aliyunClientFactory,
    this.googleClientFactory,
    this.debounceDuration = const Duration(milliseconds: 1500),
    this.directPollInterval = const Duration(seconds: 18),
    this.watchTimeoutMs = 25000,
  }) : _tsnet = tsnetService ?? TsnetService.instance,
       directCredsStore = directCredentialsStore ?? DirectCredentialsStore();

  final LibraryController Function() libraryProvider;
  final AppSettings settings;
  // A saved legacy hub value represents an unselected drive in the app.
  final bool directOnly;
  bool get _awaitingDrive => directOnly && isPureCloudMode;
  final Future<void> Function()? onAppearanceUpdated;
  final Future<void> Function()? onFocusChanged;
  final VoidCallback? onAiChatsChanged;
  final ({String? path, bool hasUnsavedDraft}) Function()? activeEditQuery;
  final Future<void> Function(List<String> changedPaths)?
      reloadCleanEditorCallback;
  final Future<CloudGlassBridgeConfig?> Function()? configLoader;
  final Future<void> Function(CloudGlassBridgeConfig)? pairingSaver;
  final CloudGlassBridgeClient Function(CloudGlassBridgeConfig)? clientFactory;
  final TsnetService _tsnet;

  final DirectCredentialsStore directCredsStore;
  final PureNoteCloudBackend Function(
    PureNoteSyncMode mode,
    DirectCloudCredentialsBundle creds,
  )? directBackendFactory;
  final QuarkDirectClient Function(
    QuarkDirectCredentials creds,
    Future<void> Function(QuarkDirectCredentials) onUpdated,
  )? quarkClientFactory;
  final AliyunDirectClient Function(
    AliyunDirectCredentials creds,
    Future<void> Function(AliyunDirectCredentials) onUpdated,
  )? aliyunClientFactory;
  final GoogleDriveClient Function()? googleClientFactory;

  final Duration debounceDuration;
  final Duration directPollInterval;
  final int watchTimeoutMs;

  CloudGlassBridgeConfig? _config;
  CloudGlassStatus? _status;
  String? _discoveredPeerHostname;
  PureNoteBackendStatus? _directStatus;
  DirectCloudCredentialsBundle _directCreds =
      const DirectCloudCredentialsBundle();
  bool _directCredsLoaded = false;

  CloudGlassSyncReport? _lastReport;
  DateTime? _lastSyncedAt;
  String? _lastError;
  String _syncProgress = '';
  DirectSyncSession? _session;
  int _accountEpoch = 0;
  bool _pausedByUser = false;
  bool get syncPaused => _pausedByUser;
  DateTime? syncStartedAt;

  Future<void> cancelDirectSync() async {
    final session = _session;
    if (session == null) return;
    _pausedByUser = true;
    _watchEpoch++;
    _debounceTimer?.cancel();
    _queuedFollowUpSync = false;
    final done = _activeSyncDone;
    session.cancel();
    await done?.future;
  }

  Future<void> _beginAccountChange() async {
    _accountEpoch++;
    _watchEpoch++;
    _probing = false;
    await cancelDirectSync();
    _pausedByUser = false;
    _lastSyncedAt = null;
    _lastReport = null;
    _directStatus = null;
    _hasSyncedThisSession = false;
    _lastDirectManifestRevision = 0;
    _lastDirectManifestUpdatedAtMs = 0;
  }

  String get accountLabel {
    final name = switch (syncMode) {
      PureNoteSyncMode.aliyun => _directCreds.aliyun.nickname,
      PureNoteSyncMode.quark => _directCreds.quark.nickname,
      PureNoteSyncMode.googleDrive => _directCreds.google.accountEmail,
      PureNoteSyncMode.webdav => _directCreds.webdav.username,
      PureNoteSyncMode.pureCloud => '',
    };
    final fallback = _directStatus?.mode == syncMode ? _directStatus!.accountName : '';
    final label = name.trim().isEmpty ? fallback.trim() : name.trim();
    if (syncMode != PureNoteSyncMode.aliyun) return label;
    final id = _directCreds.aliyun.driveId;
    if (id.length < 5) return label;
    return '$label · ID ••••${id.substring(id.length - 4)}';
  }

  Completer<void>? _activeSyncDone;
  Object? _activeSyncError;

  String? _pendingGooglePkceVerifier;
  String? _pendingGoogleOAuthState;
  String _pendingGoogleClientId = '';
  String _pendingGoogleClientSecret = '';

  VaultFs? _boundFs;
  VoidCallback? _vaultUnsubscribe;
  Timer? _debounceTimer;

  bool _started = false;
  bool _hasSyncedThisSession = false;
  bool _appPaused = false;
  bool _disposed = false;
  bool _probing = false;
  bool _syncing = false;
  bool _dispatchingHotRefresh = false;
  bool _manualSyncInProgress = false;
  bool _hasPendingLocalDebounce = false;
  bool _hasUnsyncedLocalMutations = false;
  bool _isAuthExpired = false;
  bool _queuedFollowUpSync = false;
  int _localMutationEpoch = 0;
  int _watchEpoch = 0;
  int _lastRemoteRevision = 0;
  int _lastDirectManifestRevision = 0;
  int _lastDirectManifestUpdatedAtMs = 0;

  PureNoteSyncMode get syncMode =>
      PureNoteSyncMode.fromStorage(settings.pureNoteSyncMode);
  bool get isPureCloudMode => syncMode == PureNoteSyncMode.pureCloud;

  CloudGlassBridgeConfig? get config => _config;
  CloudGlassStatus? get status => _status;
  String? get discoveredPeerHostname => _discoveredPeerHostname;
  PureNoteBackendStatus? get directStatus => _directStatus;
  DirectCloudCredentialsBundle get directCredentials => _directCreds;

  CloudGlassSyncReport? get lastReport => _lastReport;
  DateTime? get lastSyncedAt => _lastSyncedAt;
  String? get lastError => _lastError;
  String get syncProgress => _syncProgress;
  bool get isProbing => _probing;
  bool get isSyncing => _syncing;
  bool get isManualSyncing => _syncing && _manualSyncInProgress;
  bool get isSilentSyncing => _syncing && !_manualSyncInProgress;
  bool get hasPendingChanges =>
      _hasPendingLocalDebounce || _hasUnsyncedLocalMutations;
  bool get isAuthError =>
      _isAuthExpired ||
      (isPureCloudMode &&
          _status != null &&
          _status!.reachable &&
          _targetMountDiag(zh: true).authExpired);
  bool get isRealtimeEnabled => !_awaitingDrive && settings.pureCloudRealtimeSync;

  ({bool hasIssue, bool needsVpn, bool authExpired, String message})
      _targetMountDiag({required bool zh}) {
    if (!isPureCloudMode || _status == null || !_status!.reachable) {
      return (
        hasIssue: false,
        needsVpn: false,
        authExpired: false,
        message: '',
      );
    }
    return _status!.evaluateStorageForRoot(syncRoot, zh: zh);
  }

  bool get isStorageTargetReady {
    if (isPureCloudMode) {
      return isReachable && !_targetMountDiag(zh: true).hasIssue;
    }
    return isReachable;
  }

  PureNoteSyncVisualState get visualState {
    if (_syncing && _manualSyncInProgress) {
      return PureNoteSyncVisualState.manualSyncing;
    }
    if (_syncing || _hasPendingLocalDebounce) {
      return PureNoteSyncVisualState.silentSyncing;
    }
    if (_lastError != null && _lastError!.trim().isNotEmpty) {
      return PureNoteSyncVisualState.error;
    }
    if (isPureCloudMode) {
      if (_status != null && !_status!.reachable) {
        return PureNoteSyncVisualState.error;
      }
      if (_status != null && _targetMountDiag(zh: true).hasIssue) {
        return PureNoteSyncVisualState.error;
      }
      if (!isConfigured && _lastSyncedAt == null && _status == null) {
        return PureNoteSyncVisualState.unconfigured;
      }
    } else {
      if (!isConfigured) {
        return PureNoteSyncVisualState.unconfigured;
      }
      if (_directStatus != null &&
          _directStatus!.mode == syncMode &&
          !_directStatus!.reachable) {
        return PureNoteSyncVisualState.error;
      }
    }
    if (!isRealtimeEnabled && _lastSyncedAt == null) {
      return PureNoteSyncVisualState.disabled;
    }
    if (_lastSyncedAt != null || isReachable) {
      return PureNoteSyncVisualState.synced;
    }
    return PureNoteSyncVisualState.unconfigured;
  }

  String formatSyncedTime({required bool zh, DateTime? now}) {
    final dt = _lastSyncedAt;
    if (dt == null) return '';
    final ref = now ?? DateTime.now();
    final diff = ref.difference(dt);
    if (diff.inSeconds < 60) {
      return zh ? '刚刚' : 'Just now';
    }
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    if (ref.year == dt.year && ref.month == dt.month && ref.day == dt.day) {
      return '$hh:$mm';
    }
    final mo = dt.month.toString().padLeft(2, '0');
    final dd = dt.day.toString().padLeft(2, '0');
    return '$mo-$dd $hh:$mm';
  }

  String compactStatusLabel({required bool zh, DateTime? now}) {
    switch (visualState) {
      case PureNoteSyncVisualState.manualSyncing:
        return zh ? '正在同步…' : 'Syncing…';
      case PureNoteSyncVisualState.silentSyncing:
        return _syncing
            ? (zh ? '同步中' : 'Syncing')
            : (zh ? '待同步' : 'Pending');
      case PureNoteSyncVisualState.error:
        if (isAuthError) {
          return zh ? '登录已过期' : 'Auth expired';
        }
        if (isPureCloudMode) {
          if (_status != null && !_status!.reachable) {
            return zh ? '未连接 PureCloud' : 'PureCloud offline';
          }
          final diag = _targetMountDiag(zh: zh);
          if (diag.needsVpn) {
            return zh ? '待开启电脑 VPN' : 'VPN needed';
          }
          if (diag.hasIssue) {
            return zh ? '挂载盘未就绪' : 'Drive unavailable';
          }
        } else if (_directStatus != null && !_directStatus!.reachable) {
          final short = syncMode.shortLabel(zh: zh);
          return zh ? '$short未连接' : '$short offline';
        }
        return zh ? '同步异常' : 'Sync issue';
      case PureNoteSyncVisualState.synced:
        final ts = formatSyncedTime(zh: zh, now: now);
        if (ts.isNotEmpty) {
          return zh ? '已同步 · $ts' : 'Synced · $ts';
        }
        return zh ? '已同步' : 'Synced';
      case PureNoteSyncVisualState.disabled:
        return zh ? '同步已暂停' : 'Sync paused';
      case PureNoteSyncVisualState.unconfigured:
        return zh ? '云同步未配置' : 'Sync not set';
    }
  }

  String errorSummary({required bool zh}) {
    if (_lastError != null && _lastError!.trim().isNotEmpty) {
      return _lastError!.trim();
    }
    if (isPureCloudMode) {
      if (_status != null && !_status!.reachable) {
        return _status!.message.isNotEmpty
            ? _status!.message
            : (zh
                  ? '未连接 PureCloud 服务，请确认电脑端已启动或前往设置配对'
                  : 'PureCloud is unreachable.');
      }
      final diag = _targetMountDiag(zh: zh);
      if (diag.hasIssue) {
        return diag.message;
      }
    } else if (_directStatus != null && !_directStatus!.reachable) {
      return _directStatus!.message.isNotEmpty
          ? _directStatus!.message
          : (zh
                ? '无法连接 ${syncMode.label(zh: zh)}'
                : 'Cannot reach ${syncMode.label(zh: zh)}');
    }
    return '';
  }

  bool get isConfigured {
    return switch (syncMode) {
      PureNoteSyncMode.pureCloud => _config?.usable == true,
      PureNoteSyncMode.quark => _directCreds.quark.isUsable,
      PureNoteSyncMode.aliyun => _directCreds.aliyun.isUsable,
      PureNoteSyncMode.googleDrive => _directCreds.google.isUsable,
      PureNoteSyncMode.webdav => _directCreds.webdav.isUsable,
    };
  }

  bool get isReachable => isPureCloudMode
      ? (_status?.reachable == true)
      : (_directStatus?.reachable == true &&
            _directStatus?.mode == syncMode);

  bool get googleDriveReachable =>
      isPureCloudMode ? (_status?.googleDriveReachable ?? true) : true;

  String get activeChannel => isPureCloudMode
      ? (_status?.activeChannel ?? 'direct')
      : syncMode.storageValue;

  String get syncRoot {
    if (!isPureCloudMode) {
      return kPureNoteDisplayDirectPath;
    }
    if (_config != null &&
        _config!.explicitCustomRoot &&
        _config!.vaultSyncRoot.trim().isNotEmpty) {
      return CloudGlassBridgeClient.migrateLegacyPureSeriesPath(
        CloudGlassBridgeClient.normalizeCloudPath(_config!.vaultSyncRoot),
      );
    }
    final fromSettings = settings.pureCloudSyncRoot.trim();
    if (fromSettings.isNotEmpty) {
      final migratedSetting = CloudGlassBridgeClient.migrateLegacyPureSeriesPath(
        CloudGlassBridgeClient.normalizeCloudPath(fromSettings),
      );
      if (migratedSetting != defaultPureNoteSyncRoot) {
        return migratedSetting;
      }
    }
    final fromStatus = _status?.effectiveNotesRoot ?? '';
    if (fromStatus.isNotEmpty) {
      return CloudGlassBridgeClient.migrateLegacyPureSeriesPath(fromStatus);
    }
    final fromCfg = _config?.vaultSyncRoot ?? '';
    if (fromCfg.isNotEmpty) {
      return CloudGlassBridgeClient.migrateLegacyPureSeriesPath(
        CloudGlassBridgeClient.normalizeCloudPath(fromCfg),
      );
    }
    if (fromSettings.isNotEmpty) {
      return CloudGlassBridgeClient.migrateLegacyPureSeriesPath(
        CloudGlassBridgeClient.normalizeCloudPath(fromSettings),
      );
    }
    return defaultPureNoteSyncRoot;
  }

  String channelLabel({required bool zh}) {
    if (isPureCloudMode) {
      if (!isReachable) {
        return zh ? '待连接 PureCloud' : 'Waiting for PureCloud';
      }
      final diag = _targetMountDiag(zh: zh);
      if (diag.needsVpn) {
        return zh ? 'PureCloud 已连接' : 'PureCloud connected';
      }
      if (diag.authExpired) {
        return zh ? '已连接 · 挂载盘登录已过期' : 'Connected · Drive auth expired';
      }
      if (diag.hasIssue) {
        return zh ? '已连接 · 挂载盘未就绪' : 'Connected · Drive unavailable';
      }
      return switch (activeChannel) {
        'local' => zh ? '已在线 · 本机直连' : 'Online · Localhost',
        'lan' => zh ? '已在线 · 局域网 Wi-Fi' : 'Online · LAN Wi-Fi',
        'tailscale' => zh ? '已在线 · Tailscale 跨网' : 'Online · Tailscale',
        _ => zh ? '已在线 · 直连通道' : 'Online · Direct',
      };
    }

    final modeLabel = syncMode.label(zh: zh);
    if (!isConfigured) {
      return zh ? '待登录 $modeLabel' : 'Sign in to $modeLabel';
    }
    if (!isReachable) {
      return zh ? '$modeLabel · 已配置（点击刷新验证）' : '$modeLabel · Configured';
    }
    final acct = (_directStatus?.accountName ?? '').trim();
    if (acct.isNotEmpty) {
      return zh ? '已在线 · $acct' : 'Online · $acct';
    }
    return zh ? '已在线 · $modeLabel 直连' : 'Online · $modeLabel Direct';
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<DirectCloudCredentialsBundle> ensureDirectCredentialsLoaded({
    bool forceReload = false,
  }) async {
    if (!_directCredsLoaded || forceReload) {
      _directCreds = await directCredsStore.load(forceReload: forceReload);
      _directCredsLoaded = true;
    }
    return _directCreds;
  }

  void rebindVaultIfNeeded() {
    if (_disposed) return;
    final currentFs = libraryProvider().repo.fs;
    if (identical(_boundFs, currentFs)) return;
    _vaultUnsubscribe?.call();
    _boundFs = currentFs;
    _vaultUnsubscribe = VaultChanges.listen(currentFs, ({
      required bool fromRemoteSync,
    }) {
      if (fromRemoteSync || _dispatchingHotRefresh || _disposed) return;
      _localMutationEpoch++;
      _hasUnsyncedLocalMutations = true;
      _scheduleDebouncedLocalPush();
    });
  }

  /// Starts background auto-discovery, initial sync, local debounce listener,
  /// and `/v1/sync/watch` or direct manifest polling loop.
  Future<void> start({bool allowInTest = false}) async {
    if (_disposed || _awaitingDrive) return;
    try {
      rebindVaultIfNeeded();
      await ensureDirectCredentialsLoaded();
      if (!allowInTest && Platform.environment.containsKey('FLUTTER_TEST')) {
        return;
      }
      if (directOnly && !isConfigured) return;
      if (_lastSyncedAt == null && _boundFs != null) {
        final mode = syncMode;
        final backend = isPureCloudMode ? null : _buildActiveDirectBackend();
        final root = backend?.syncRootId ?? syncRoot;
        backend?.close();
        final persisted = await CloudGlassVaultSync.readPersistedSyncMeta(
          _boundFs!,
          expectedRoot: root,
        );
        if (syncMode == mode && persisted.lastSyncedAt != null && _lastSyncedAt == null) {
          _lastSyncedAt = persisted.lastSyncedAt;
          _notify();
        }
      }
      if (_started) {
        await probeConnection();
        return;
      }
      _started = true;
      await probeConnection();
      if (_disposed) return;
      if (isRealtimeEnabled) {
        _restartWatchLoop();
      }
    } catch (error) {
      if (!_disposed) {
        _lastError = _cleanError(error);
        _notify();
      }
    }
  }

  /// Switches the active synchronization transport mode (`PureCloud` vs standalone drives).
  Future<void> selectSyncMode(
    PureNoteSyncMode nextMode, {
    bool syncImmediately = true,
    bool allowWatchInTest = false,
  }) async {
    if (directOnly && nextMode == PureNoteSyncMode.pureCloud) return;
    if (!isPureCloudMode) await _beginAccountChange();
    if (_syncing || _probing) throw StateError('同步中，请稍后切换网盘');
    await ensureDirectCredentialsLoaded();
    _watchEpoch++;
    _debounceTimer?.cancel();
    _lastSyncedAt = null;
    _lastReport = null;
    _lastDirectManifestRevision = 0;
    _lastDirectManifestUpdatedAtMs = 0;
    settings.pureNoteSyncMode = nextMode.storageValue;
    _lastError = null;
    _isAuthExpired = false;
    _directStatus = null;
    _hasSyncedThisSession = false;
    _notify();
    if (!isPureCloudMode && !isConfigured) return;
    await probeConnection(ensureTree: !isPureCloudMode);
    if (isRealtimeEnabled &&
        (allowWatchInTest ||
            !Platform.environment.containsKey('FLUTTER_TEST'))) {
      _started = true;
      _restartWatchLoop();
    }
    if (syncImmediately && isReachable) {
      unawaited(syncNow(silent: true).catchError((Object _) => null));
    }
  }

  Future<CloudGlassBridgeConfig?> _loadEffectiveConfig() async {
    final loaded = configLoader != null
        ? await configLoader!()
        : await CloudGlassBridgeClient.loadSavedOrAutoDiscover();
    if (loaded == null || !loaded.usable) return null;
    final customSettingRoot = CloudGlassBridgeClient.migrateLegacyPureSeriesPath(
      settings.pureCloudSyncRoot.trim(),
    );
    if (customSettingRoot.isNotEmpty &&
        customSettingRoot != defaultPureNoteSyncRoot) {
      return loaded.copyWith(
        vaultSyncRoot: CloudGlassBridgeClient.normalizeCloudPath(
          customSettingRoot,
        ),
        explicitCustomRoot: true,
      );
    }
    if (loaded.vaultSyncRoot.trim().isEmpty) {
      return loaded.copyWith(vaultSyncRoot: defaultPureNoteSyncRoot);
    }
    return loaded.copyWith(
      vaultSyncRoot: CloudGlassBridgeClient.migrateLegacyPureSeriesPath(
        loaded.vaultSyncRoot,
      ),
    );
  }

  CloudGlassBridgeClient _buildBridgeClient(CloudGlassBridgeConfig cfg) {
    if (clientFactory != null) return clientFactory!(cfg);
    return CloudGlassBridgeClient(config: cfg, tsnetService: _tsnet);
  }

  /// 通过内置 Tailscale 自动发现同账号在线的电脑端 PureCloud `:5245` 节点（免连接码、免填 IP），
  /// 并在发现后自动清理损坏的 TUN 虚拟网卡地址、持久化连接信息。
  Future<CloudGlassStatus?> discoverViaTailscale({bool persist = true}) async {
    if (_disposed || !isPureCloudMode) return null;
    if (!_tsnet.isOnline) return null;
    final existingCfg = _config ?? await _loadEffectiveConfig();
    final preferredRoot = settings.pureCloudSyncRoot.trim().isNotEmpty
        ? CloudGlassBridgeClient.migrateLegacyPureSeriesPath(
            CloudGlassBridgeClient.normalizeCloudPath(
              settings.pureCloudSyncRoot,
            ),
          )
        : (existingCfg?.vaultSyncRoot ?? '');
    final found = await CloudGlassBridgeClient.discoverViaTailscale(
      tsnetService: _tsnet,
      existingVaultSyncRoot: preferredRoot,
      explicitCustomRoot:
          existingCfg?.explicitCustomRoot == true ||
          (preferredRoot.isNotEmpty && preferredRoot != defaultPureNoteSyncRoot),
      existingToken: existingCfg?.token ?? '',
    );
    if (found == null || !found.status.reachable) return null;

    var resolvedRoot = found.config.effectiveVaultSyncRoot;
    final currentDiag = found.status.evaluateStorageForRoot(resolvedRoot, zh: true);
    if (currentDiag.hasIssue &&
        !found.config.explicitCustomRoot &&
        found.status.noteDrives.isNotEmpty) {
      final firstOnline = found.status.noteDrives.where((d) => d.online).toList();
      if (firstOnline.isNotEmpty) {
        resolvedRoot = firstOnline.first.noteRoot;
      }
    }

    final cleanLan = (existingCfg != null &&
            existingCfg.lanEndpoint.isNotEmpty &&
            !CloudGlassBridgeClient.isLikelyTunVirtualHost(
              existingCfg.lanEndpoint,
            ))
        ? existingCfg.lanEndpoint
        : '';
    final cleanCfg = found.config.copyWith(
      vaultSyncRoot: resolvedRoot,
      lanEndpoint: cleanLan,
      localFallbackUrl: existingCfg?.localFallbackUrl ?? '',
      useCompanionV1: true,
    );
    if (persist) {
      if (pairingSaver != null) {
        await pairingSaver!(cleanCfg);
      } else {
        await CloudGlassBridgeClient.saveLocalPairing(cleanCfg);
      }
    }
    _config = cleanCfg;
    _status = found.status;
    _discoveredPeerHostname = found.peerHostname;
    if (settings.pureCloudSyncRoot.trim().isEmpty ||
        (!cleanCfg.explicitCustomRoot && currentDiag.hasIssue)) {
      settings.pureCloudSyncRoot = resolvedRoot;
    }
    final finalDiag = found.status.evaluateStorageForRoot(syncRoot, zh: true);
    if (finalDiag.hasIssue) {
      _lastError = finalDiag.needsVpn ? null : finalDiag.message;
      _isAuthExpired = finalDiag.authExpired;
    } else {
      _lastError = null;
      _isAuthExpired = false;
    }
    _notify();
    if (_started && isRealtimeEnabled) {
      _restartWatchLoop();
    }
    return found.status;
  }

  /// 列出 PureCloud 网盘中指定目录的子文件夹与文件（用于第 2 步「选择 PureCloud 网盘文件夹」）。
  Future<List<CloudGlassEntry>> listPureCloudFolders(String dirPath) async {
    var cfg = _config ?? await _loadEffectiveConfig();
    if (cfg == null || !cfg.usable) {
      await discoverViaTailscale(persist: true);
      cfg = _config;
    }
    if (cfg == null || !cfg.usable) {
      throw StateError('尚未连接 PureCloud，请先在第 1 步登录同一 Tailscale 账号');
    }
    final client = _buildBridgeClient(cfg);
    try {
      final items = await client.listDirectory(dirPath, refresh: true);
      items.sort((a, b) {
        if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
      return items;
    } finally {
      client.close();
    }
  }

  QuarkDirectClient _buildQuarkClient(QuarkDirectCredentials creds) {
    final epoch = _accountEpoch;
    Future<void> onUpdated(QuarkDirectCredentials updated) async {
      if (_disposed || epoch != _accountEpoch) return;
      _directCreds = _directCreds.copyWith(quark: updated);
      await directCredsStore.updateQuark(updated);
      _notify();
    }

    if (quarkClientFactory != null) {
      return quarkClientFactory!(creds, onUpdated);
    }
    return QuarkDirectClient(
      credentials: creds,
      onCredentialsUpdated: onUpdated,
    );
  }

  AliyunDirectClient _buildAliyunClient(AliyunDirectCredentials creds) {
    final epoch = _accountEpoch;
    Future<void> onUpdated(AliyunDirectCredentials updated) async {
      if (_disposed || epoch != _accountEpoch) return;
      _directCreds = _directCreds.copyWith(aliyun: updated);
      await directCredsStore.updateAliyun(updated);
      _notify();
    }

    if (aliyunClientFactory != null) {
      return aliyunClientFactory!(creds, onUpdated);
    }
    return AliyunDirectClient(
      credentials: creds,
      onCredentialsUpdated: onUpdated,
    );
  }

  PureNoteCloudBackend? _buildActiveDirectBackend() {
    final mode = syncMode;
    if (mode == PureNoteSyncMode.pureCloud) return null;
    if (directBackendFactory != null) {
      return directBackendFactory!(mode, _directCreds);
    }
    switch (mode) {
      case PureNoteSyncMode.quark:
        if (!_directCreds.quark.isUsable) return null;
        return QuarkDirectBackend(_buildQuarkClient(_directCreds.quark));
      case PureNoteSyncMode.aliyun:
        if (!_directCreds.aliyun.isUsable) return null;
        return AliyunDirectBackend(_buildAliyunClient(_directCreds.aliyun));
      case PureNoteSyncMode.googleDrive:
        if (!_directCreds.google.isUsable) return null;
        final epoch = _accountEpoch;
        final gClient = googleClientFactory?.call();
        return GoogleDriveDirectBackend(
          credentials: _directCreds.google,
          client: gClient,
          onCredentialsUpdated: (updated) async {
            if (_disposed || epoch != _accountEpoch) return;
            _directCreds = _directCreds.copyWith(google: updated);
            await directCredsStore.updateGoogle(updated);
            _notify();
          },
        );
      case PureNoteSyncMode.webdav:
        if (!_directCreds.webdav.isUsable) return null;
        return WebDavDirectBackend(credentials: _directCreds.webdav);
      case PureNoteSyncMode.pureCloud:
        return null;
    }
  }

  /// Probes the currently selected sync mode and ensures `/Pure Note` exists.
  Future<CloudGlassStatus?> probeConnection({bool ensureTree = false}) async {
    if (_awaitingDrive) return null;
    if (_disposed || _probing || (_syncing && !ensureTree)) return _status;
    final probeEpoch = _accountEpoch;
    _probing = true;
    _notify();
    try {
      rebindVaultIfNeeded();
      await ensureDirectCredentialsLoaded();
      if (!isPureCloudMode) {
        final backend = _buildActiveDirectBackend();
        if (backend == null) {
          _directStatus = null;
          return null;
        }
        try {
          final st = await backend.probeAndEnsurePureSeriesTree(
            ensureTree: ensureTree,
          ).timeout(const Duration(seconds: 45));
          if (_disposed || probeEpoch != _accountEpoch || _syncing) return null;
          _directStatus = st;
          if (st.reachable) {
            _lastError = null;
            _isAuthExpired = false;
          } else if (st.message.isNotEmpty) {
            _lastError = st.message;
            _isAuthExpired = _isAuthenticationFailure(st.message, st.message);
          }
          return null;
        } finally {
          backend.close();
        }
      }

      var cfg = await _loadEffectiveConfig();
      if (cfg == null || !cfg.usable) {
        final discovered = await discoverViaTailscale(persist: true);
        if (discovered != null && discovered.reachable) {
          return discovered;
        }
        _config = null;
        _status = null;
        return null;
      }
      final client = _buildBridgeClient(cfg);
      try {
        final st = await client.probeStatus();
        if (!st.reachable && _tsnet.isOnline) {
          final discovered = await discoverViaTailscale(persist: true);
          if (discovered != null && discovered.reachable) {
            return discovered;
          }
        }
        _config = client.config;
        _status = st;
        if (st.peerHostname.isNotEmpty) {
          _discoveredPeerHostname = st.peerHostname;
        }
        if (st.reachable) {
          if (CloudGlassBridgeClient.isLikelyTunVirtualHost(cfg.baseUrl) ||
              CloudGlassBridgeClient.isLikelyTunVirtualHost(cfg.lanEndpoint)) {
            final sanitized = client.config.copyWith(
              lanEndpoint: CloudGlassBridgeClient.isLikelyTunVirtualHost(
                client.config.lanEndpoint,
              )
                  ? ''
                  : client.config.lanEndpoint,
            );
            _config = sanitized;
            if (pairingSaver != null) {
              await pairingSaver!(sanitized);
            } else {
              await CloudGlassBridgeClient.saveLocalPairing(sanitized);
            }
          }
          final diag = st.evaluateStorageForRoot(syncRoot, zh: true);
          if (diag.hasIssue) {
            _lastError = diag.needsVpn ? null : diag.message;
            _isAuthExpired = diag.authExpired;
          } else {
            _lastError = null;
            _isAuthExpired = false;
          }
          // Do NOT advance `_lastRemoteRevision` before this session has run
          // `syncNow`; otherwise `/v1/sync/watch` would wait at the elevated
          // revision and miss changes committed while this device was offline!
          if (_hasSyncedThisSession &&
              st.purenoteRevision > _lastRemoteRevision) {
            _lastRemoteRevision = st.purenoteRevision;
          }
          if (ensureTree && !diag.hasIssue) {
            try {
              await client.ensurePureSeriesTreeForNotesRoot(
                client.config.effectiveVaultSyncRoot,
              );
            } catch (_) {}
          }
        }
        return st;
      } finally {
        client.close();
      }
    } catch (error) {
      if (probeEpoch != _accountEpoch || _syncing) return null;
      final msg = _cleanError(error);
      _lastError = msg;
      _isAuthExpired = _isAuthenticationFailure(error, msg);
      return _status;
    } finally {
      if (probeEpoch == _accountEpoch) _probing = false;
      _notify();
    }
  }

  // --- Standalone Direct Drive Sign-In & Auto-Tree Provisioning ---

  Future<QuarkQrSession> startQuarkQrSession() async {
    await ensureDirectCredentialsLoaded();
    final client = _buildQuarkClient(_directCreds.quark);
    try {
      return await client.startQrSession();
    } finally {
      client.close();
    }
  }

  Future<QuarkQrPollResult> pollQuarkQrSession(
    String qrToken, {
    bool syncImmediately = true,
    bool allowWatchInTest = false,
  }) async {
    await ensureDirectCredentialsLoaded();
    final client = _buildQuarkClient(_directCreds.quark);
    try {
      final res = await client.pollQrSession(qrToken);
      if (res.state == QuarkQrPollState.confirmed &&
          res.cookie != null &&
          res.cookie!.isNotEmpty) {
        final creds = QuarkDirectCredentials(
          cookie: res.cookie!,
          nickname: res.nickname ?? '',
        );
        await _beginAccountChange();
        _directCreds = _directCreds.copyWith(quark: creds);
        await directCredsStore.updateQuark(creds);
        settings.pureNoteSyncMode = PureNoteSyncMode.quark.storageValue;
        await _verifyDirectAndActivate(
          syncImmediately: syncImmediately,
          allowWatchInTest: allowWatchInTest,
        );
      }
      return res;
    } finally {
      client.close();
    }
  }

  Future<PureNoteBackendStatus> connectQuarkWithCookie(
    String rawCookie, {
    bool syncImmediately = true,
    bool allowWatchInTest = false,
  }) async {
    await ensureDirectCredentialsLoaded();
    final clean = QuarkDirectClient.normalizeCookie(rawCookie);
    if (clean.isEmpty) {
      throw const FormatException('请粘贴有效的夸克网盘 Cookie');
    }
    final creds = QuarkDirectCredentials(cookie: clean);
    await _beginAccountChange();
    _directCreds = _directCreds.copyWith(quark: creds);
    await directCredsStore.updateQuark(creds);
    settings.pureNoteSyncMode = PureNoteSyncMode.quark.storageValue;
    return _verifyDirectAndActivate(
      syncImmediately: syncImmediately,
      allowWatchInTest: allowWatchInTest,
    );
  }

  Future<PureNoteBackendStatus> connectAliyun({
    required String refreshToken,
    String driveScope = 'resource',
    String clientId = '',
    String clientSecret = '',
    String oauthTokenUrl = '',
    bool syncImmediately = true,
    bool allowWatchInTest = false,
  }) async {
    await ensureDirectCredentialsLoaded();
    final cleanRt = refreshToken.trim();
    if (cleanRt.isEmpty) {
      throw const FormatException('请填写阿里云盘 Refresh Token');
    }
    final creds = AliyunDirectCredentials(
      refreshToken: cleanRt,
      driveScope: driveScope == 'backup' ? 'backup' : 'resource',
      clientId: clientId.trim(),
      clientSecret: clientSecret.trim(),
      oauthTokenUrl: oauthTokenUrl.trim(),
    );
    _lastSyncedAt = null;
    _lastReport = null;
    _hasSyncedThisSession = false;
    _lastDirectManifestRevision = 0;
    _lastDirectManifestUpdatedAtMs = 0;
    await _beginAccountChange();
    _directCreds = _directCreds.copyWith(aliyun: creds);
    await directCredsStore.updateAliyun(creds);
    settings.pureNoteSyncMode = PureNoteSyncMode.aliyun.storageValue;
    return _verifyDirectAndActivate(
      syncImmediately: syncImmediately,
      allowWatchInTest: allowWatchInTest,
    );
  }

  Future<PureNoteBackendStatus> connectGoogleLoopback({
    required String clientId,
    String clientSecret = '',
    required Future<void> Function(Uri authUrl) openBrowser,
    bool syncImmediately = true,
    bool allowWatchInTest = false,
  }) async {
    await ensureDirectCredentialsLoaded();
    final cleanId = clientId.trim();
    if (cleanId.isEmpty) {
      throw const FormatException('请填写 Google 客户端 ID，或直接粘贴电脑端生成的跨端绑定码');
    }
    final gClient = googleClientFactory?.call() ?? GoogleDriveClient();
    try {
      final token = await gClient.startLoopbackSignIn(
        clientId: cleanId,
        clientSecret: clientSecret.trim(),
        openBrowser: openBrowser,
        scope: GoogleDriveClient.fullDriveScope,
      );
      final creds = GoogleDirectCredentials(
        clientId: cleanId,
        clientSecret: clientSecret.trim(),
        token: token,
      );
      await _beginAccountChange();
      _directCreds = _directCreds.copyWith(google: creds);
      await directCredsStore.updateGoogle(creds);
      settings.googleDriveClientId = cleanId;
      settings.pureNoteSyncMode = PureNoteSyncMode.googleDrive.storageValue;
      return await _verifyDirectAndActivate(
        syncImmediately: syncImmediately,
        allowWatchInTest: allowWatchInTest,
      );
    } finally {
      gClient.close();
    }
  }

  Uri buildGoogleManualAuthorizeUrl({
    required String clientId,
    String clientSecret = '',
  }) {
    final cleanId = clientId.trim();
    if (cleanId.isEmpty) {
      throw const FormatException('请先填写客户端 ID');
    }
    final verifier = GoogleDriveClient.generateCodeVerifier();
    final challenge = GoogleDriveClient.computeCodeChallenge(verifier);
    final state = GoogleDriveClient.generateState();
    _pendingGooglePkceVerifier = verifier;
    _pendingGoogleOAuthState = state;
    _pendingGoogleClientId = cleanId;
    _pendingGoogleClientSecret = clientSecret.trim();

    final gClient = googleClientFactory?.call() ?? GoogleDriveClient();
    try {
      return gClient.buildAuthorizeUrl(
        clientId: cleanId,
        redirectUri: GoogleDriveClient.manualRedirectUri,
        codeChallenge: challenge,
        state: state,
        scope: GoogleDriveClient.fullDriveScope,
      );
    } finally {
      gClient.close();
    }
  }

  Future<PureNoteBackendStatus> completeGoogleManualAuthCode({
    required String rawCodeOrRedirectUrl,
    String? clientId,
    String? clientSecret,
    bool syncImmediately = true,
    bool allowWatchInTest = false,
  }) async {
    await ensureDirectCredentialsLoaded();
    final resolvedId = (clientId ?? _pendingGoogleClientId).trim();
    final resolvedSecret = (clientSecret ?? _pendingGoogleClientSecret).trim();
    if (resolvedId.isEmpty) {
      throw const FormatException('请先填写客户端 ID 并生成授权链接');
    }
    final extracted = _extractAuthCode(
      rawCodeOrRedirectUrl,
      expectedState: _pendingGoogleOAuthState,
    );
    if (extracted.isEmpty) {
      throw const FormatException('未识别到有效的 Google 授权码');
    }
    final gClient = googleClientFactory?.call() ?? GoogleDriveClient();
    try {
      final token = await gClient.exchangeCode(
        clientId: resolvedId,
        clientSecret: resolvedSecret,
        code: extracted,
        redirectUri: GoogleDriveClient.manualRedirectUri,
        codeVerifier: _pendingGooglePkceVerifier,
      );
      _pendingGooglePkceVerifier = null;
      _pendingGoogleOAuthState = null;
      final creds = GoogleDirectCredentials(
        clientId: resolvedId,
        clientSecret: resolvedSecret,
        token: token,
      );
      await _beginAccountChange();
      _directCreds = _directCreds.copyWith(google: creds);
      await directCredsStore.updateGoogle(creds);
      settings.googleDriveClientId = resolvedId;
      settings.pureNoteSyncMode = PureNoteSyncMode.googleDrive.storageValue;
      return await _verifyDirectAndActivate(
        syncImmediately: syncImmediately,
        allowWatchInTest: allowWatchInTest,
      );
    } finally {
      gClient.close();
    }
  }

  Future<PureNoteBackendStatus> connectWebDav({
    required String baseUrl,
    String username = '',
    String password = '',
    bool syncImmediately = true,
    bool allowWatchInTest = false,
  }) async {
    await ensureDirectCredentialsLoaded();
    final cleanUrl = baseUrl.trim();
    final parsed = Uri.tryParse(cleanUrl);
    if (parsed == null ||
        (parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty) {
      throw const FormatException('请输入以 http:// 或 https:// 开头的 WebDAV 地址');
    }
    final creds = WebDavDirectCredentials(
      baseUrl: cleanUrl,
      username: username.trim(),
      password: password,
    );
    await _beginAccountChange();
    _directCreds = _directCreds.copyWith(webdav: creds);
    await directCredsStore.updateWebDav(creds);
    settings.pureNoteSyncMode = PureNoteSyncMode.webdav.storageValue;
    return _verifyDirectAndActivate(
      syncImmediately: syncImmediately,
      allowWatchInTest: allowWatchInTest,
    );
  }

  Future<String> exportDirectShareCode([PureNoteSyncMode? targetMode]) async {
    await ensureDirectCredentialsLoaded();
    return DirectCredentialsStore.exportShareCode(
      mode: targetMode ?? syncMode,
      bundle: _directCreds,
    );
  }

  Future<PureNoteBackendStatus> importDirectShareCode(
    String rawCode, {
    bool syncImmediately = true,
    bool allowWatchInTest = false,
  }) async {
    await ensureDirectCredentialsLoaded();
    final imported = DirectCredentialsStore.importShareCode(
      rawCode,
      current: _directCreds,
    );
    await _beginAccountChange();
    _directCreds = imported.updatedBundle;
    await directCredsStore.save(_directCreds);
    if (imported.mode == PureNoteSyncMode.googleDrive &&
        _directCreds.google.clientId.isNotEmpty) {
      settings.googleDriveClientId = _directCreds.google.clientId;
    }
    settings.pureNoteSyncMode = imported.mode.storageValue;
    return _verifyDirectAndActivate(
      syncImmediately: syncImmediately,
      allowWatchInTest: allowWatchInTest,
    );
  }

  Future<PureNoteBackendStatus> _verifyDirectAndActivate({
    required bool syncImmediately,
    required bool allowWatchInTest,
  }) async {
    final backend = _buildActiveDirectBackend();
    if (backend == null) {
      throw StateError('尚未完成当前网盘凭证配置');
    }
    PureNoteBackendStatus st;
    try {
      st = await backend.probeAndEnsurePureSeriesTree(ensureTree: true);
    } finally {
      backend.close();
    }
    _directStatus = st;
    if (!st.reachable) {
      _lastError = st.message.isNotEmpty ? st.message : '网盘连接验证失败';
      _notify();
      throw HttpException(_lastError!);
    }
    _lastError = null;
    _notify();
    if (isRealtimeEnabled &&
        (allowWatchInTest ||
            !Platform.environment.containsKey('FLUTTER_TEST'))) {
      _started = true;
      _restartWatchLoop();
    }
    if (syncImmediately) {
      await syncNow(silent: false);
    }
    return st;
  }

  /// Pairs with a `cgbridge://connect?...` URI, JSON config, or HTTP URL,
  /// saves to `<supportDir>/cloudglass_bridge_pairing.json`, creates
  /// `/Pure Note`, and syncs immediately.
  Future<CloudGlassStatus> pairWithString(
    String rawInput, {
    bool syncImmediately = true,
    bool allowWatchInTest = false,
  }) async {
    final parsed = CloudGlassBridgeConfig.parsePairingString(rawInput);
    if (parsed == null || !parsed.usable) {
      throw const FormatException('连接码格式无效，请粘贴完整的 cgbridge:// 连接码');
    }
    final merged =
        (!rawInput.trim().startsWith('cgbridge://') &&
            !rawInput.trim().startsWith('{') &&
            _config != null &&
            parsed.token.isEmpty)
        ? _config!.copyWith(baseUrl: parsed.baseUrl)
        : parsed;
    final client = _buildBridgeClient(merged);
    try {
      final st = await client.probeStatus();
      if (!st.reachable && st.message.contains('401')) {
        throw HttpException(st.message);
      }
      final resolvedCfg = client.config.vaultSyncRoot.trim().isEmpty
          ? client.config.copyWith(vaultSyncRoot: defaultPureNoteSyncRoot)
          : client.config.copyWith(
              vaultSyncRoot: CloudGlassBridgeClient.migrateLegacyPureSeriesPath(
                client.config.vaultSyncRoot,
              ),
            );
      if (pairingSaver != null) {
        await pairingSaver!(resolvedCfg);
      } else {
        await CloudGlassBridgeClient.saveLocalPairing(resolvedCfg);
      }
      settings.pureNoteSyncMode = PureNoteSyncMode.pureCloud.storageValue;
      settings.pureCloudSyncRoot = resolvedCfg.effectiveVaultSyncRoot;
      _config = resolvedCfg;
      _status = st;
      _lastError = null;
      _isAuthExpired = false;
      _lastRemoteRevision = 0;
      _hasSyncedThisSession = false;
      _lastReport = null;
      _lastSyncedAt = null;
      _notify();
      if (isRealtimeEnabled &&
          (allowWatchInTest ||
              !Platform.environment.containsKey('FLUTTER_TEST'))) {
        _started = true;
        _restartWatchLoop();
      }
      if (syncImmediately && st.reachable && isStorageTargetReady) {
        await syncNow(silent: false);
      }
      return st;
    } finally {
      client.close();
    }
  }

  Future<void> updateSyncRoot(String nextRoot) async {
    final normalized = CloudGlassBridgeClient.migrateLegacyPureSeriesPath(
      CloudGlassBridgeClient.normalizeCloudPath(
        nextRoot.trim().isEmpty ? defaultPureNoteSyncRoot : nextRoot,
      ),
    );
    if (normalized == '/') {
      throw ArgumentError('同步目录不能设为根目录 /');
    }
    if (_syncing) throw StateError('同步进行中，请稍后更换同步盘');
    final baseCfg = _config ?? await _loadEffectiveConfig();
    if (baseCfg != null) {
      final isStandardPureSeries =
          normalized.toLowerCase().contains('/pure series/');
      if (!isStandardPureSeries) {
        final client = _buildBridgeClient(baseCfg);
        try {
          await client.selectPureNoteRootOnBridge(normalized);
        } finally {
          client.close();
        }
      }
      final updated = baseCfg.copyWith(
        vaultSyncRoot: normalized,
        explicitCustomRoot: true,
      );
      if (pairingSaver != null) {
        await pairingSaver!(updated);
      } else {
        await CloudGlassBridgeClient.saveLocalPairing(updated);
      }
      _config = updated;
    }
    if (normalized != settings.pureCloudSyncRoot) {
      _lastSyncedAt = null;
      _lastReport = null;
    }
    settings.pureCloudSyncRoot = normalized;
    _lastError = null;
    _isAuthExpired = false;
    _hasSyncedThisSession = false;
    _lastRemoteRevision = 0;
    if (_status != null) {
      _status = CloudGlassStatus(
        reachable: _status!.reachable,
        baseUrl: _status!.baseUrl,
        isCompanionV1: _status!.isCompanionV1,
        notesRoot: normalized,
        purenoteRoot: normalized,
        mediaRoot: _status!.mediaRoot,
        googleDriveReachable: _status!.googleDriveReachable,
        purenoteRevision: _status!.purenoteRevision,
        activeChannel: _status!.activeChannel,
        standbyDrives: _status!.standbyDrives,
        mountedDrives: _status!.mountedDrives,
        authWarnings: _status!.authWarnings,
        message: _status!.message,
      );
    }
    _notify();
    if (_started && isRealtimeEnabled) _restartWatchLoop();
  }

  Future<void> setRealtimeEnabled(
    bool enabled, {
    bool allowInTest = false,
  }) async {
    if (settings.pureCloudRealtimeSync == enabled) return;
    if (enabled) _pausedByUser = false;
    settings.pureCloudRealtimeSync = enabled;
    _notify();
    if (enabled) {
      if (allowInTest || !Platform.environment.containsKey('FLUTTER_TEST')) {
        _started = true;
        _restartWatchLoop();
        unawaited(syncNow(silent: true).catchError((Object _) => null));
      }
    } else {
      _debounceTimer?.cancel();
      _debounceTimer = null;
      _watchEpoch++;
    }
  }

  /// Called when user changes theme, accent color, font scale, or motto in Settings.
  Future<bool> notifyAppearanceChanged() async {
    if (_disposed) return false;
    rebindVaultIfNeeded();
    final fs = libraryProvider().repo.fs;
    return VaultAppearanceSync.exportFromSettings(
      fs,
      settings,
      forceCreate: true,
      bumpVaultChange: true,
    );
  }

  void onAppResumed() {
    if (_disposed) return;
    _appPaused = false;
    if (!_started) return;
    if (isRealtimeEnabled) {
      _restartWatchLoop();
      unawaited(syncNow(silent: true).catchError((Object _) => null));
    }
  }

  /// Flushes any debounced local edits immediately without stopping background watch/poll.
  void flushPendingLocalChanges() {
    if (_disposed || !_started || !isRealtimeEnabled) return;
    if (_debounceTimer?.isActive == true) {
      _debounceTimer?.cancel();
      _debounceTimer = null;
      _hasPendingLocalDebounce = false;
      unawaited(syncNow(silent: true).catchError((Object _) => null));
    }
  }

  void onAppPaused() {
    if (_disposed) return;
    _appPaused = true;
    _watchEpoch++;
    if (_started && isRealtimeEnabled) {
      if (_debounceTimer?.isActive == true) {
        _debounceTimer?.cancel();
        _debounceTimer = null;
        _hasPendingLocalDebounce = false;
        unawaited(syncNow(silent: true).catchError((Object _) => null));
      }
    }
  }

  void _scheduleDebouncedLocalPush() {
    if (_disposed || !isRealtimeEnabled || !_started) {
      if (!_hasPendingLocalDebounce && _hasUnsyncedLocalMutations) {
        _notify();
      }
      return;
    }
    final shouldNotifyPending = !_hasPendingLocalDebounce;
    _hasPendingLocalDebounce = true;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounceDuration, () {
      _debounceTimer = null;
      _hasPendingLocalDebounce = false;
      if (_disposed || !isRealtimeEnabled) {
        _notify();
        return;
      }
      unawaited(syncNow(silent: true).catchError((Object _) => null));
    });
    if (shouldNotifyPending) {
      _notify();
    }
  }

  /// Executes an incremental 3-way sync over either PureCloud `:5245` or the
  /// active standalone cloud drive (`Quark` / `Aliyun` / `Google Drive` / `WebDAV`)
  /// and dispatches hot-refresh across all UI modules.
  Future<CloudGlassSyncReport?> syncNow({bool silent = false}) =>
      _runSync(silent: silent);

  Future<CloudGlassSyncReport?> restoreMissingCloudFiles() async {
    if (isPureCloudMode) throw StateError('请先连接网盘');
    await cancelDirectSync();
    return _runSync(silent: false, restoreOnly: true);
  }

  /// Resolves a sync-protection pause by performing a lossless two-way union
  /// merge: resets the stale local 3-way baseline so neither local nor cloud
  /// files are deleted, uploads local-only notes, downloads cloud-only notes,
  /// and resumes normal realtime syncing.
  Future<CloudGlassSyncReport?> resolveProtectionKeepLocal() async {
    if (isPureCloudMode) throw StateError('请先连接网盘');
    await cancelDirectSync();
    _pausedByUser = false;
    return _runSync(silent: false, keepBothOnBaselineReset: true);
  }

  RandomAccessFile? _lockVault(VaultFs fs) {
    if (!Platform.isWindows || fs is! DirectoryVaultFs) return null;
    final file = File('${fs.root.path}/.recording/locks/drive.lock');
    file.parent.createSync(recursive: true);
    final handle = file.openSync(mode: FileMode.append);
    try {
      handle.lockSync(FileLock.exclusive);
      return handle;
    } on FileSystemException {
      handle.closeSync();
      throw StateError('同步保护：另一个窗口正在同步');
    }
  }

  Future<CloudGlassSyncReport?> _runSync({
    required bool silent,
    bool restoreOnly = false,
    bool keepBothOnBaselineReset = false,
  }) async {
    if (_disposed || _awaitingDrive) return null;
    final epoch = _accountEpoch;
    rebindVaultIfNeeded();
    try {
      await ensureDirectCredentialsLoaded();
    } catch (error) {
      if (!silent) rethrow;
      _lastError = _cleanError(error);
      _notify();
      return null;
    }
    if (_disposed || epoch != _accountEpoch || (_pausedByUser && silent)) return null;
    if (_syncing) {
      if (restoreOnly) throw StateError('请先取消当前同步');
      if (isPureCloudMode || _hasUnsyncedLocalMutations) _queuedFollowUpSync = true;
      if (!silent) {
        if (!_manualSyncInProgress) {
          _manualSyncInProgress = true;
          _notify();
        }
        final active = _activeSyncDone;
        if (active != null) {
          await active.future;
        }
        if (_disposed || _pausedByUser || epoch != _accountEpoch) return null;
        if (!_syncing &&
            (_queuedFollowUpSync ||
                _hasUnsyncedLocalMutations ||
                _activeSyncError != null)) {
          _queuedFollowUpSync = false;
          return syncNow(silent: false);
        }
        if (_activeSyncError != null) {
          throw _activeSyncError!;
        }
      }
      return _lastReport;
    }

    if (_debounceTimer?.isActive == true) {
      _debounceTimer?.cancel();
      _debounceTimer = null;
    }
    _hasPendingLocalDebounce = false;
    final mutationEpochAtStart = _localMutationEpoch;

    if (!isPureCloudMode) {
      final backend = _buildActiveDirectBackend();
      if (backend == null) {
        if (!silent) {
          _lastError = '请先登录并配置 ${syncMode.label(zh: true)}';
          _notify();
          throw StateError(_lastError!);
        }
        return null;
      }

      final session = DirectSyncSession(backend);
      _session = session;
      syncStartedAt = DateTime.now();
      _syncing = true;
      if (_pausedByUser) {
        _pausedByUser = false;
        if (_started) _restartWatchLoop();
      }
      _manualSyncInProgress = !silent;
      _activeSyncDone = Completer<void>();
      _activeSyncError = null;
      _lastError = null;
      _syncProgress = '正在连接 ${syncMode.label(zh: true)}…';
      _notify();

      RandomAccessFile? vaultLock;
      try {
        final library = libraryProvider();
        vaultLock = _lockVault(library.repo.fs);
        if (session.cancelled || _disposed) return null;
        final editState = activeEditQuery?.call();
        final syncer = CloudGlassVaultSync(
          fs: library.repo.fs,
          backend: session,
          appSettings: settings,
        );
        if (restoreOnly) {
          _watchEpoch++;
          _syncProgress = '正在核对云端清单…';
          final count = await syncer.restoreMissing(
            cancelled: () => session.cancelled || _disposed,
            progress: (stage) { _syncProgress = stage; },
          );
          return CloudGlassSyncReport(
            notesRoot: session.displaySyncPath, uploaded: 0, downloaded: count,
            conflictsSaved: 0, archivedToTrash: 0, emptyDirsSynced: 0, totalFiles: count,
          );
        }
        final report = await syncer.sync(
          activeEditingPath: editState?.path,
          hasUnsavedDraft: editState?.hasUnsavedDraft ?? false,
          keepBothOnBaselineReset: keepBothOnBaselineReset,
          isCancelled: () => session.cancelled || _disposed,
          onProgress: (msg) {
            if (!_disposed) {
              _syncProgress = msg;
              if (_manualSyncInProgress) _notify();
            }
          },
        );
        if (session.cancelled || _disposed) return null;
        _directStatus = session.status;
        if (report.manifestRevision > 0) {
          _lastDirectManifestRevision = report.manifestRevision;
        }
        if (report.manifestUpdatedAtMs > 0) {
          _lastDirectManifestUpdatedAtMs = report.manifestUpdatedAtMs;
        }
        _lastReport = report;
        _lastSyncedAt = DateTime.now();
        _hasSyncedThisSession = true;
        _lastError = null;
        _isAuthExpired = false;
        if (report.hasDeferredChanges) {
          _hasUnsyncedLocalMutations = true;
          _queuedFollowUpSync = _localMutationEpoch != mutationEpochAtStart;
        } else if (_localMutationEpoch == mutationEpochAtStart) {
          _hasUnsyncedLocalMutations = false;
        }

        _dispatchingHotRefresh = true;
        try {
          await dispatchModuleHotRefresh(
            report: report,
            library: library,
            onAppearanceUpdated: onAppearanceUpdated,
            onFocusChanged: onFocusChanged,
            onAiChatsChanged: onAiChatsChanged,
            reloadCleanEditorCallback: reloadCleanEditorCallback,
          );
        } finally {
          _dispatchingHotRefresh = false;
        }
        return report;
      } catch (error) {
        if (session.cancelled || _disposed) return null;
        _activeSyncError = error;
        final msg = _cleanError(error);
        _lastError = msg;
        if (msg.contains('同步保护')) {
          _pausedByUser = true;
          _watchEpoch++;
          _queuedFollowUpSync = false;
        }
        _isAuthExpired = _isAuthenticationFailure(error, msg);
        if (_isAuthExpired || _directStatus?.reachable == true) {
          _directStatus = PureNoteBackendStatus(
            mode: syncMode,
            reachable: false,
            displayPath: kPureNoteDisplayDirectPath,
            accountName: _directStatus?.accountName ?? '',
            message: msg,
          );
        }
        if (!silent) rethrow;
        return null;
      } finally {
        if (restoreOnly) {
          _pausedByUser = true;
          _queuedFollowUpSync = false;
          if (!_disposed) {
            try {
              await libraryProvider().refreshExternal();
            } catch (_) {
              _lastError ??= '请重新打开书架';
            }
          }
        }
        try {
          vaultLock?.closeSync();
        } on FileSystemException {
          _lastError ??= '同步保护：无法释放笔记目录锁';
        }
        session.close();
        _session = null;
        syncStartedAt = null;
        _syncing = false;
        _manualSyncInProgress = false;
        _syncProgress = '';
        final done = _activeSyncDone;
        _activeSyncDone = null;
        if (done != null && !done.isCompleted) {
          done.complete();
        }
        _notify();
        if (_queuedFollowUpSync && !_disposed && isRealtimeEnabled) {
          _queuedFollowUpSync = false;
          Future<void>.delayed(const Duration(milliseconds: 40), () {
            if (!_disposed && epoch == _accountEpoch && isRealtimeEnabled && !_appPaused) {
              unawaited(syncNow(silent: true).catchError((Object _) => null));
            }
          });
        }
      }
    }

    CloudGlassBridgeConfig? cfg;
    try {
      cfg = await _loadEffectiveConfig();
    } catch (error) {
      if (!silent) rethrow;
      _lastError = _cleanError(error);
      _notify();
      return null;
    }
    if ((cfg == null ||
            !cfg.usable ||
            CloudGlassBridgeClient.isLikelyTunVirtualHost(cfg.baseUrl) ||
            (_status != null && !_status!.reachable)) &&
        _tsnet.isOnline) {
      final discovered = await discoverViaTailscale(persist: true);
      if (discovered != null && discovered.reachable && _config != null) {
        cfg = _config;
      }
    }
    if (cfg == null || !cfg.usable) {
      if (!silent) {
        _lastError = _tsnet.isOnline
            ? '内置 Tailscale 已在线，但未发现运行中的同账号电脑端 PureCloud，请确认电脑已打开 PureCloud 并登录同一 Tailscale 账号'
            : '请先在第 1 步登录同一 Tailscale 账号，自动发现电脑端 PureCloud 后即可同步';
        _notify();
        throw StateError(_lastError!);
      }
      return null;
    }
    // 同步前若当前主地址是旧 TUN 虚拟网卡且尚未验证可用通道，先自动探测并切换到可达通道（如 Tailscale）
    if (CloudGlassBridgeClient.isLikelyTunVirtualHost(cfg.baseUrl) &&
        cfg.tsEndpoint.isNotEmpty) {
      cfg = cfg.copyWith(
        baseUrl: cfg.tsEndpoint,
        lanEndpoint: CloudGlassBridgeClient.isLikelyTunVirtualHost(
          cfg.lanEndpoint,
        )
            ? ''
            : cfg.lanEndpoint,
      );
      _config = cfg;
    }

    _syncing = true;
    _manualSyncInProgress = !silent;
    _activeSyncDone = Completer<void>();
    _activeSyncError = null;
    _lastError = null;
    _syncProgress = '正在连接 PureCloud…';
    _notify();

    final client = _buildBridgeClient(cfg);
    try {
      final library = libraryProvider();
      final editState = activeEditQuery?.call();
      final syncer = CloudGlassVaultSync(
        fs: library.repo.fs,
        client: client,
        appSettings: settings,
      );
      final report = await syncer.sync(
        activeEditingPath: editState?.path,
        hasUnsavedDraft: editState?.hasUnsavedDraft ?? false,
        onProgress: (msg) {
          if (!_disposed) {
            _syncProgress = msg;
            if (_manualSyncInProgress) {
              _notify();
            }
          }
        },
      );

      _config = client.config;
      _status = await client.probeStatus(allowAutoStartTsnet: false);
      if (_status != null && _status!.purenoteRevision > _lastRemoteRevision) {
        _lastRemoteRevision = _status!.purenoteRevision;
      }
      if (report.manifestRevision > 0) {
        _lastDirectManifestRevision = report.manifestRevision;
      }
      if (report.manifestUpdatedAtMs > 0) {
        _lastDirectManifestUpdatedAtMs = report.manifestUpdatedAtMs;
      }
      _lastReport = report;
      _lastSyncedAt = DateTime.now();
      _hasSyncedThisSession = true;
      _lastError = null;
      _isAuthExpired = false;
      if (report.hasDeferredChanges) {
        _hasUnsyncedLocalMutations = true;
        _queuedFollowUpSync = true;
      } else if (_localMutationEpoch == mutationEpochAtStart) {
        _hasUnsyncedLocalMutations = false;
      }

      _dispatchingHotRefresh = true;
      try {
        await dispatchModuleHotRefresh(
          report: report,
          library: library,
          onAppearanceUpdated: onAppearanceUpdated,
          onFocusChanged: onFocusChanged,
          onAiChatsChanged: onAiChatsChanged,
          reloadCleanEditorCallback: reloadCleanEditorCallback,
        );
      } finally {
        _dispatchingHotRefresh = false;
      }
      return report;
    } catch (error) {
      _activeSyncError = error;
      try {
        final latestSt = await client.probeStatus(allowAutoStartTsnet: false);
        _status = latestSt;
      } catch (_) {}
      final diag = _targetMountDiag(zh: true);
      final msg = diag.hasIssue ? diag.message : _cleanError(error);
      _lastError = msg;
      _isAuthExpired = diag.authExpired || _isAuthenticationFailure(error, msg);
      if (!silent) {
        if (diag.hasIssue) {
          throw HttpException(msg);
        }
        rethrow;
      }
      return null;
    } finally {
      client.close();
      _syncing = false;
      _manualSyncInProgress = false;
      _syncProgress = '';
      final done = _activeSyncDone;
      _activeSyncDone = null;
      if (done != null && !done.isCompleted) {
        done.complete();
      }
      _notify();
      if (_queuedFollowUpSync && !_disposed && isRealtimeEnabled) {
        _queuedFollowUpSync = false;
        Future<void>.delayed(const Duration(milliseconds: 40), () {
          if (!_disposed && isRealtimeEnabled && !_appPaused) {
            unawaited(syncNow(silent: true).catchError((Object _) => null));
          }
        });
      }
    }
  }

  /// Reads the remote manifest `(revision, updatedAtMs)` without swallowing
  /// auth/network errors. Returns `null` only when the manifest does not exist yet.
  Future<({int revision, int updatedAtMs})?> _peekRemoteManifestStampOrThrow(
    PureNoteCloudBackend backend, {
    bool refreshDirectoryCache = false,
  }) async {
    if (refreshDirectoryCache) {
      await backend.refreshManifestDirectoryCache();
    }
    final raw = await backend.readNoteFileBytes(
      CloudGlassVaultSync.manifestFileName,
    );
    if (raw == null || raw.isEmpty) return null;
    final decoded = jsonDecode(utf8.decode(raw));
    if (decoded is! Map) return null;
    return (
      revision: (decoded['revision'] as num?)?.toInt() ?? 0,
      updatedAtMs: (decoded['updatedAtMs'] as num?)?.toInt() ?? 0,
    );
  }

  static bool _isAuthenticationFailure(Object error, String cleanMsg) {
    if (error is GoogleDriveApiException &&
        (error.statusCode == 401 || error.statusCode == 403)) {
      return true;
    }
    final lower = cleanMsg.toLowerCase();
    return cleanMsg.contains('已过期') ||
        cleanMsg.contains('重新登录') ||
        cleanMsg.contains('重新扫码') ||
        cleanMsg.contains('重新配置') ||
        cleanMsg.contains('未登录') ||
        cleanMsg.contains('认证失败') ||
        cleanMsg.contains('授权失败') ||
        lower.contains('invalid_grant') ||
        lower.contains('http 401') ||
        lower.contains('http 403') ||
        lower.contains('unauthorized');
  }

  /// Precisely routes local file mutations from a sync report to every affected UI controller.
  static Future<void> dispatchModuleHotRefresh({
    required CloudGlassSyncReport report,
    required LibraryController library,
    Future<void> Function()? onAppearanceUpdated,
    Future<void> Function()? onFocusChanged,
    VoidCallback? onAiChatsChanged,
    Future<void> Function(List<String> changedPaths)? reloadCleanEditorCallback,
  }) async {
    if (!report.hasLocalMutations && report.emptyDirsSynced == 0) return;

    if (report.affectsAppAppearance && onAppearanceUpdated != null) {
      await onAppearanceUpdated();
    }
    if (report.affectsLibrary) {
      await library.refreshExternal();
      if (reloadCleanEditorCallback != null && report.changedPaths.isNotEmpty) {
        await reloadCleanEditorCallback(report.changedPaths);
      }
    }
    if (report.affectsCalendar) {
      await library.calendar.refresh(silent: true);
    }
    if (report.affectsFocus && onFocusChanged != null) {
      await onFocusChanged();
    }
    if (report.affectsAiChatsOrProjects && onAiChatsChanged != null) {
      onAiChatsChanged();
    }
  }

  void _restartWatchLoop() {
    final epoch = ++_watchEpoch;
    if (_disposed || _pausedByUser || !isRealtimeEnabled || _appPaused) return;
    unawaited(_runWatchLoop(epoch).catchError((Object _) {}));
  }

  Future<void> _runWatchLoop(int epoch) async {
    var failureStreak = 0;
    var lastBridgeManifestPollAt = DateTime.fromMillisecondsSinceEpoch(0);
    while (!_disposed &&
        epoch == _watchEpoch &&
        isRealtimeEnabled &&
        !_appPaused) {
      try {
        await ensureDirectCredentialsLoaded();
      } catch (_) {
        await Future<void>.delayed(const Duration(seconds: 6));
        continue;
      }
      if (_disposed || epoch != _watchEpoch || _pausedByUser) break;
      if (syncMode == PureNoteSyncMode.aliyun) {
        final delay = AliyunDirectClient.retryDelay();
        if (delay > Duration.zero) {
          await Future<void>.delayed(delay);
          continue;
        }
      }
      if (!isPureCloudMode && _syncing) {
        await _activeSyncDone?.future;
        await Future<void>.delayed(directPollInterval);
        continue;
      }
      if (!isPureCloudMode) {
        final backend = _buildActiveDirectBackend();
        if (backend == null) {
          await Future<void>.delayed(const Duration(seconds: 6));
          continue;
        }
        try {
          final hadPendingError = _lastError != null;
          if (_directStatus == null || !_directStatus!.reachable) {
            final st = await backend.probeAndEnsurePureSeriesTree(
              ensureTree: true,
            );
            if (_disposed || epoch != _watchEpoch || _appPaused) break;
            _directStatus = st;
            if (!st.reachable) {
              failureStreak++;
              final msg = st.message.isNotEmpty
                  ? st.message
                  : '无法连接 ${syncMode.label(zh: true)}';
              final authErr = _isAuthenticationFailure(msg, msg);
              if (authErr || failureStreak >= 2 || _lastError != null) {
                _lastError = msg;
                _isAuthExpired = authErr;
              }
              _notify();
              final probeRetryMs = math.min(
                10000,
                math.max(120, directPollInterval.inMilliseconds * 2),
              );
              await Future<void>.delayed(Duration(milliseconds: probeRetryMs));
              continue;
            }
            if (!hadPendingError && failureStreak == 0) {
              _lastError = null;
              _isAuthExpired = false;
              _notify();
            }
          }
          if (_disposed || epoch != _watchEpoch || _syncing) continue;
          final hadRecoverableDisconnect =
              failureStreak > 0 || hadPendingError;
          if (!_hasSyncedThisSession ||
              _hasUnsyncedLocalMutations ||
              hadRecoverableDisconnect ||
              _lastError != null) {
            final rep = await syncNow(silent: true);
            if (rep == null) {
              failureStreak++;
              final waitMs = math.min(
                6000,
                math.max(120, directPollInterval.inMilliseconds * 2),
              );
              await Future<void>.delayed(Duration(milliseconds: waitMs));
              continue;
            }
            failureStreak = 0;
          } else {
            final stamp = await _peekRemoteManifestStampOrThrow(backend);
            if (_disposed || epoch != _watchEpoch || _appPaused) break;
            failureStreak = 0;
            if (stamp != null &&
                (stamp.revision != _lastDirectManifestRevision ||
                    (stamp.updatedAtMs > 0 &&
                        stamp.updatedAtMs != _lastDirectManifestUpdatedAtMs))) {
              if (_syncing) continue;
              final rep = await syncNow(silent: true);
              if (rep == null) {
                failureStreak++;
                final waitMs = math.min(
                  6000,
                  math.max(120, directPollInterval.inMilliseconds * 2),
                );
                await Future<void>.delayed(Duration(milliseconds: waitMs));
                continue;
              }
            }
          }
        } catch (error) {
          if (_disposed || epoch != _watchEpoch || _appPaused) break;
          failureStreak++;
          final msg = _cleanError(error);
          final authErr = _isAuthenticationFailure(error, msg);
          if (authErr || failureStreak >= 2) {
            _lastError = msg;
            _isAuthExpired = authErr;
            _directStatus = PureNoteBackendStatus(
              mode: syncMode,
              reachable: false,
              displayPath: kPureNoteDisplayDirectPath,
              accountName: _directStatus?.accountName ?? '',
              message: msg,
            );
            _notify();
          }
          final waitSec = (3 * (1 << (failureStreak - 1).clamp(0, 2))).clamp(
            3,
            15,
          );
          final waitMs = math.min(
            waitSec * 1000,
            math.max(120, directPollInterval.inMilliseconds * 2),
          );
          await Future<void>.delayed(Duration(milliseconds: waitMs));
          continue;
        } finally {
          backend.close();
        }
        await Future<void>.delayed(directPollInterval);
        continue;
      }

      CloudGlassBridgeConfig? cfg;
      try {
        cfg = await _loadEffectiveConfig();
      } catch (_) {
        await Future<void>.delayed(const Duration(seconds: 6));
        continue;
      }
      if (_disposed || epoch != _watchEpoch) break;
      if (cfg == null || !cfg.usable) {
        await Future<void>.delayed(const Duration(seconds: 6));
        continue;
      }

      final client = _buildBridgeClient(cfg);
      try {
        if (!isReachable || !_hasSyncedThisSession || _lastError != null) {
          final st = await client.probeStatus();
          if (_disposed || epoch != _watchEpoch) return;
          _config = client.config;
          _status = st;
          _notify();
          if (!st.reachable) {
            failureStreak++;
            final waitSec = (3 * (1 << (failureStreak - 1).clamp(0, 2))).clamp(
              3,
              15,
            );
            final waitMs = math.min(
              waitSec * 1000,
              math.max(150, watchTimeoutMs * 2),
            );
            await Future<void>.delayed(Duration(milliseconds: waitMs));
            continue;
          }
          final mountDiag = st.evaluateStorageForRoot(syncRoot, zh: true);
          if (mountDiag.hasIssue) {
            failureStreak++;
            _lastError = mountDiag.needsVpn ? null : mountDiag.message;
            _isAuthExpired = mountDiag.authExpired;
            _notify();
            final waitSec = (3 * (1 << (failureStreak - 1).clamp(0, 2))).clamp(
              3,
              15,
            );
            final waitMs = math.min(
              waitSec * 1000,
              math.max(150, watchTimeoutMs * 2),
            );
            await Future<void>.delayed(Duration(milliseconds: waitMs));
            continue;
          }
          final hadOfflineDisconnect = failureStreak > 0 || _lastError != null;
          if (!_hasSyncedThisSession ||
              hadOfflineDisconnect ||
              _hasUnsyncedLocalMutations) {
            final rep = await syncNow(silent: true);
            if (rep == null) {
              failureStreak++;
              final waitSec = (3 * (1 << (failureStreak - 1).clamp(0, 2))).clamp(
                3,
                15,
              );
              final waitMs = math.min(
                waitSec * 1000,
                math.max(150, watchTimeoutMs * 2),
              );
              await Future<void>.delayed(Duration(milliseconds: waitMs));
              continue;
            }
            lastBridgeManifestPollAt = DateTime.now();
          }
          failureStreak = 0;
          if (_hasSyncedThisSession &&
              st.purenoteRevision > _lastRemoteRevision) {
            _lastRemoteRevision = st.purenoteRevision;
          }
        }

        if (!client.config.isV1Bridge) {
          await Future<void>.delayed(directPollInterval);
          await syncNow(silent: true);
          continue;
        }

        final effectiveWatchMs = math.min(
          watchTimeoutMs,
          math.max(150, directPollInterval.inMilliseconds),
        );
        final watchRes = await client.watchRemoteRevision(
          sinceRev: _lastRemoteRevision,
          timeoutMs: effectiveWatchMs,
          isCancelled: () => _disposed || epoch != _watchEpoch || _appPaused,
        );
        failureStreak = 0;
        if (_disposed || epoch != _watchEpoch || _appPaused) break;

        if (watchRes.changed) {
          final rep = await syncNow(silent: true);
          if (rep != null) {
            if (watchRes.revision > 0) {
              _lastRemoteRevision = watchRes.revision;
            }
            lastBridgeManifestPollAt = DateTime.now();
          } else {
            failureStreak++;
            final waitMs = math.min(3000, math.max(150, watchTimeoutMs));
            await Future<void>.delayed(Duration(milliseconds: waitMs));
          }
        } else {
          if (watchRes.revision > 0) {
            _lastRemoteRevision = watchRes.revision;
          }
          // Mixed-mode fallback: when another device (e.g. phone in direct
          // cloud drive mode) updated `_recording_sync_manifest.json` directly
          // on the drive without notifying PureCloud `/v1/sync/notify`, refresh
          // the bridge directory cache and verify remote manifest revision!
          final now = DateTime.now();
          if (_hasUnsyncedLocalMutations ||
              now.difference(lastBridgeManifestPollAt) >= directPollInterval) {
            lastBridgeManifestPollAt = now;
            final bridgeBackend = PureCloudBridgeBackend(client);
            final stamp = await _peekRemoteManifestStampOrThrow(
              bridgeBackend,
              refreshDirectoryCache: true,
            );
            if (_hasUnsyncedLocalMutations ||
                (stamp != null &&
                    (stamp.revision != _lastDirectManifestRevision ||
                        (stamp.updatedAtMs > 0 &&
                            stamp.updatedAtMs !=
                                _lastDirectManifestUpdatedAtMs)))) {
              await syncNow(silent: true);
            }
          }
        }
      } catch (error) {
        if (_disposed || epoch != _watchEpoch || _appPaused) break;
        failureStreak++;
        final msg = _cleanError(error);
        final authErr = _isAuthenticationFailure(error, msg);
        if (authErr || (_status?.reachable == true && failureStreak >= 2)) {
          _lastError = msg;
          _isAuthExpired = authErr;
          _status = CloudGlassStatus(
            reachable: false,
            baseUrl: cfg.baseUrl,
            message: authErr ? msg : 'PureCloud 连接已断开，等待自动重连',
          );
          _notify();
        }
        final waitSec = (3 * (1 << (failureStreak - 1).clamp(0, 2))).clamp(
          3,
          15,
        );
        final waitMs = math.min(
          waitSec * 1000,
          math.max(150, watchTimeoutMs * 2),
        );
        await Future<void>.delayed(Duration(milliseconds: waitMs));
      } finally {
        client.close();
      }
    }
  }

  static String _extractAuthCode(String rawInput, {String? expectedState}) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.contains('://') || trimmed.contains('code=')) {
      final parsed = Uri.tryParse(trimmed);
      if (parsed != null &&
          expectedState != null &&
          expectedState.isNotEmpty &&
          parsed.queryParameters.containsKey('state') &&
          parsed.queryParameters['state'] != expectedState) {
        throw const FormatException('OAuth state 校验不匹配，请重新生成授权链接');
      }
      final fromUri = parsed?.queryParameters['code'];
      if (fromUri != null && fromUri.trim().isNotEmpty) {
        return fromUri.trim();
      }
      final match = RegExp(r'[?&]code=([^&\s]+)').firstMatch(trimmed);
      if (match != null) {
        return Uri.decodeQueryComponent(match.group(1)!).trim();
      }
    }
    return trimmed;
  }

  static String _cleanError(Object error) {
    if (error is GoogleDriveApiException) return error.message;
    return CloudGlassBridgeClient.formatReadableBridgeError(error, zh: true);
  }

  @override
  void dispose() {
    _session?.cancel();
    _disposed = true;
    _watchEpoch++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _vaultUnsubscribe?.call();
    _vaultUnsubscribe = null;
    super.dispose();
  }
}
