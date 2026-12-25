import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:win32/win32.dart' as win32;

import '../../secrets/secret_store.dart';
import '../../sync/tsnet_service.dart';
import '../local_llm/llm_model_registry.dart';
import 'agent_models.dart';
import 'cli_agent_adapter.dart';
import 'cli_stream_parsers.dart';
import 'desktop_agent_bridge_server.dart';
import 'remote_agent_bridge_client.dart';

/// Active interactive/OAuth login session shown inline in Settings.
@immutable
class AgentLoginSession {
  const AgentLoginSession({
    required this.accountId,
    required this.engine,
    this.authUrl = '',
    this.statusMessage = '正在等待浏览器完成官方登录…',
    this.requiresManualVerify = false,
  });

  final String accountId;
  final AgentEngineKind engine;
  final String authUrl;
  final String statusMessage;
  final bool requiresManualVerify;
}

/// Manages local desktop AGY & Codex multi-account profiles, remote desktop
/// Tailscale/LAN bridge discovery, silent startup connection, and pairing codes.
class AgentAccountManager extends ChangeNotifier {
  AgentAccountManager({
    this.appDataDirProvider,
    required this.secrets,
    CliProcessRunner? runner,
    RemoteAgentBridgeClient? bridgeClient,
    TsnetService? tsnet,
    this.workspaceRootProvider,
    this.allowWriteFilesProvider,
    this.silentAutoConnectProvider,
    this.isDesktopOverride,
    this.openUrlOverride,
  }) : runner = runner ?? const DefaultCliProcessRunner(),
       tsnet = tsnet ?? TsnetService.instance {
    this.bridgeClient =
        bridgeClient ?? RemoteAgentBridgeClient(tsnet: this.tsnet);
  }

  final Future<Directory> Function()? appDataDirProvider;
  final SecretStore secrets;
  final CliProcessRunner runner;
  final TsnetService tsnet;
  final String Function()? workspaceRootProvider;
  final bool Function()? allowWriteFilesProvider;
  final bool Function()? silentAutoConnectProvider;
  final bool? isDesktopOverride;
  final Future<void> Function(Uri uri)? openUrlOverride;

  Directory? _appDataDir;
  CliAgentAdapter? _adapter;
  DesktopAgentBridgeServer? _bridgeServer;
  late final RemoteAgentBridgeClient bridgeClient;

  static const String _bridgeServerTokenSlot = 'agent_bridge_server_token';

  final Map<AgentEngineKind, String?> _cliExecutables = {};
  List<AgentAccount> _localAccounts = const [];
  List<RemoteBridgeNode> _remoteNodes = const [];
  Set<String> _dismissedSystemEngines = <String>{};
  bool _loaded = false;
  bool _refreshing = false;
  bool _syncingTailnet = false;
  bool _tsnetListenerAttached = false;
  bool _disposed = false;

  AgentLoginSession? _activeLogin;
  CliRunningProcess? _activeLoginProcess;
  bool _loginCancelledByUser = false;
  final Map<String, String> _lastLoginErrors = {};

  bool get isDesktop =>
      isDesktopOverride ??
      (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS));

  bool get isLoaded => _loaded;
  bool get isRefreshing => _refreshing;
  AgentLoginSession? get activeLogin => _activeLogin;
  String? lastLoginErrorFor(String accountId) => _lastLoginErrors[accountId];
  DesktopAgentBridgeServer? get bridgeServer => _bridgeServer;

  List<AgentAccount> get localAccounts => List.unmodifiable(_localAccounts);
  List<RemoteBridgeNode> get remoteNodes => List.unmodifiable(_remoteNodes);

  bool isCliInstalled(AgentEngineKind engine) =>
      (_cliExecutables[engine] ?? '').isNotEmpty;

  /// All active accounts usable right now (local desktop accounts + online remote desktop accounts).
  List<AgentAccount> get allActiveAccounts {
    final out = <AgentAccount>[];
    if (isDesktop) {
      for (final a in _localAccounts) {
        if (a.isReady) out.add(a);
      }
    }
    for (final node in _remoteNodes) {
      if (!node.online) continue;
      for (final a in node.accounts) {
        if (a.isReady) out.add(a);
      }
    }
    return out;
  }

  /// True when at least one local or remote AGY/Codex account is ready for chat.
  bool get hasReadyAgent => allActiveAccounts.isNotEmpty;

  /// Ready accounts filtered by [engine].
  List<AgentAccount> readyAccountsFor(AgentEngineKind engine) =>
      allActiveAccounts.where((a) => a.engine == engine).toList(growable: false);

  /// Concise connection summary for Settings & Welcome view.
  String connectionSummary({required bool zh}) {
    final agyCount = readyAccountsFor(AgentEngineKind.agy).length;
    final codexCount = readyAccountsFor(AgentEngineKind.codex).length;
    final onlineNodes = _remoteNodes.where((n) => n.online).length;
    if (agyCount == 0 && codexCount == 0) {
      if (!isDesktop && _remoteNodes.isNotEmpty) {
        return zh ? '电脑当前离线' : 'Desktop offline';
      }
      return zh ? '未连接' : 'Not connected';
    }
    final parts = <String>[];
    if (agyCount > 0) {
      parts.add(agyCount > 1 ? 'AGY($agyCount)' : 'AGY');
    }
    if (codexCount > 0) {
      parts.add(codexCount > 1 ? 'Codex($codexCount)' : 'Codex');
    }
    if (!isDesktop && onlineNodes > 0) {
      return zh
          ? '已连电脑 · ${parts.join(' / ')}'
          : 'Desktop · ${parts.join(' / ')}';
    }
    return zh ? '已就绪 · ${parts.join(' / ')}' : 'Ready · ${parts.join(' / ')}';
  }

  CliAgentAdapter get adapter {
    final existing = _adapter;
    if (existing != null) return existing;
    final dir = _appDataDir ?? Directory.systemTemp;
    final created = CliAgentAdapter(
      appDataDir: dir,
      runner: runner,
      workspaceRootProvider: workspaceRootProvider,
    );
    _adapter = created;
    return created;
  }

  Future<Directory> _ensureAppDataDir() async {
    if (_appDataDir != null) return _appDataDir!;
    final dir = appDataDirProvider != null
        ? await appDataDirProvider!()
        : await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    _appDataDir = dir;
    _adapter ??= CliAgentAdapter(
      appDataDir: dir,
      runner: runner,
      workspaceRootProvider: workspaceRootProvider,
    );
    return dir;
  }

  Future<File> _accountsFile() async =>
      File(p.join((await _ensureAppDataDir()).path, 'agent_accounts.json'));

  Future<File> _nodesFile() async =>
      File(p.join((await _ensureAppDataDir()).path, 'agent_bridge_nodes.json'));

  Future<Directory> _homesRootDir() async =>
      Directory(p.join((await _ensureAppDataDir()).path, 'agent_homes'));

  /// Checks whether a path resides inside system temp (forbidden for isolated homes).
  static bool isUnderSystemTemp(String targetPath) {
    final normTarget = p.normalize(targetPath).toLowerCase();
    final temps = <String>{
      p.normalize(Directory.systemTemp.path).toLowerCase(),
      if ((Platform.environment['TEMP'] ?? '').trim().isNotEmpty)
        p.normalize(Platform.environment['TEMP']!.trim()).toLowerCase(),
      if ((Platform.environment['TMP'] ?? '').trim().isNotEmpty)
        p.normalize(Platform.environment['TMP']!.trim()).toLowerCase(),
    };
    for (final tmp in temps) {
      if (tmp.isNotEmpty &&
          (normTarget == tmp || normTarget.startsWith('$tmp${p.separator}'))) {
        return true;
      }
    }
    return false;
  }

  Future<Directory> allocateIsolatedHomeDir(
    AgentEngineKind engine,
    String accountId,
  ) async {
    final safeId = accountId.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
    final root = await _homesRootDir();
    final dir = Directory(p.join(root.path, engine.code, safeId));
    await dir.create(recursive: true);
    return dir;
  }

  void clearLoginError(String accountId) {
    if (_lastLoginErrors.remove(accountId) != null) {
      notifyListeners();
    }
  }

  /// Initializes persisted state and (when [silentConnect] is enabled)
  /// silently connects desktop CLIs / Tailscale bridge without UI spinners.
  Future<void> initialize({
    bool probeLocalClis = true,
    bool startSilentBridge = false,
  }) async {
    await _ensureAppDataDir();
    await _loadPersistedState();
    _attachTsnetListener();
    if (isDesktop && probeLocalClis) {
      await detectInstalledClis(notify: false);
      await _ensureDefaultDesktopAccountsSeeded();
    }
    _loaded = true;
    notifyListeners();

    if (startSilentBridge) {
      unawaited(startSilentConnection().catchError((Object _) {}));
    }
  }

  void _attachTsnetListener() {
    if (_tsnetListenerAttached) return;
    _tsnetListenerAttached = true;
    tsnet.addListener(_onTsnetChanged);
  }

  void _onTsnetChanged() {
    if (_disposed || !tsnet.isOnline) return;
    if (isDesktop) {
      _bridgeServer?.ensureTsnetExposed();
    } else if (silentAutoConnectProvider?.call() ?? true) {
      unawaited(syncTailnetPeersAutoBridge().catchError((Object _) {}));
    }
  }

  /// T3-style silent background startup connection:
  /// - Desktop: refreshes local AGY & Codex login states, prewarms Codex, starts the
  ///   local agent bridge server, and silently resumes Tailscale if already signed in.
  /// - Mobile: silently resumes Tailscale if already signed in, auto-discovers any online
  ///   PureNote desktop peer on the same Tailnet, and refreshes paired LAN/Tailscale hosts.
  Future<void> startSilentConnection() async {
    if (_disposed) return;
    if (!(silentAutoConnectProvider?.call() ?? true)) return;
    if (!_loaded) {
      await initialize(probeLocalClis: true, startSilentBridge: false);
    }

    if (isDesktop) {
      await ensureBridgeServerStarted();
      unawaited(refreshAllLocalAccounts().catchError((Object _) {}));
      if (await tsnet.hasPersistedState() && !tsnet.isOnline && !tsnet.isStarting) {
        unawaited(
          tsnet
              .start(hostname: 'PureNote-Desktop')
              .then((_) {
                if (!_disposed && tsnet.isOnline) {
                  _bridgeServer?.ensureTsnetExposed();
                }
              })
              .catchError((Object _) {}),
        );
      } else if (tsnet.isOnline) {
        _bridgeServer?.ensureTsnetExposed();
      }
      return;
    }

    // Mobile / secondary client silent connect:
    if (_remoteNodes.isNotEmpty) {
      unawaited(refreshAllRemoteNodes().catchError((Object _) {}));
    }
    if (await tsnet.hasPersistedState() && !tsnet.isOnline && !tsnet.isStarting) {
      unawaited(
        tsnet
            .start(hostname: 'PureNote-Mobile')
            .then((_) {
              if (!_disposed && tsnet.isOnline) {
                unawaited(syncTailnetPeersAutoBridge().catchError((Object _) {}));
              }
            })
            .catchError((Object _) {}),
      );
    } else if (tsnet.isOnline) {
      unawaited(syncTailnetPeersAutoBridge().catchError((Object _) {}));
    }
  }

  Future<bool> ensureBridgeServerStarted() async {
    if (!isDesktop) return false;
    await ensureBridgeServerToken();
    _bridgeServer ??= DesktopAgentBridgeServer(
      accountManager: this,
      isEnabledProvider: () => true,
      allowWriteFilesProvider: allowWriteFilesProvider,
    );
    final ok = await _bridgeServer!.start();
    if (ok && tsnet.isOnline) {
      _bridgeServer!.ensureTsnetExposed();
    }
    notifyListeners();
    return ok;
  }

  Future<void> detectInstalledClis({bool notify = true}) async {
    if (!isDesktop) return;
    for (final engine in const [AgentEngineKind.agy, AgentEngineKind.codex]) {
      _cliExecutables[engine] = await runner.resolveExecutable(engine);
    }
    if (notify) notifyListeners();
  }

  Future<void> _ensureDefaultDesktopAccountsSeeded() async {
    var mutated = false;
    final defaults = [
      (engine: AgentEngineKind.agy, id: 'agy_system', alias: '主账号'),
      (engine: AgentEngineKind.codex, id: 'codex_system', alias: '主账号'),
    ];
    final next = List<AgentAccount>.from(_localAccounts);
    for (final d in defaults) {
      if (!isCliInstalled(d.engine)) continue;
      if (_dismissedSystemEngines.contains(d.engine.code)) continue;
      final existsSystem = next.any(
        (a) => a.engine == d.engine && (a.useSystemHome || a.id == d.id),
      );
      if (!existsSystem) {
        final firstEngineIdx = next.indexWhere((a) => a.engine == d.engine);
        final seeded = AgentAccount(
          id: d.id,
          engine: d.engine,
          alias: d.alias,
          useSystemHome: true,
          status: AgentAuthStatus.unknown,
        );
        if (firstEngineIdx >= 0) {
          next.insert(firstEngineIdx, seeded);
        } else {
          next.add(seeded);
        }
        mutated = true;
      }
    }
    if (mutated) {
      _localAccounts = List<AgentAccount>.unmodifiable(next);
      await _saveAccounts();
    }
  }

  Future<void> refreshAllLocalAccounts() async {
    if (!isDesktop || _disposed) return;
    _refreshing = true;
    notifyListeners();
    try {
      await detectInstalledClis(notify: false);
      await _ensureDefaultDesktopAccountsSeeded();
      final snapshotIds = _localAccounts.map((a) => a.id).toList(growable: false);
      await Future.wait(
        snapshotIds.map(
          (id) => refreshLocalAccount(id, persist: false, notify: false),
        ),
      );
      await _saveAccounts();
    } finally {
      _refreshing = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<AgentAccount?> refreshLocalAccount(
    String accountId, {
    bool persist = true,
    bool notify = true,
  }) async {
    final idx = _localAccounts.indexWhere((a) => a.id == accountId);
    if (idx < 0) return null;
    final acc = _localAccounts[idx];
    final exe =
        _cliExecutables[acc.engine] ?? await runner.resolveExecutable(acc.engine);
    _cliExecutables[acc.engine] = exe;

    AgentAccount updated;
    final now = DateTime.now().toUtc();
    if (exe == null || exe.isEmpty) {
      updated = acc.copyWith(
        status: AgentAuthStatus.cliMissing,
        statusDetail: '未安装 CLI',
        lastRefreshedAt: now,
      );
    } else {
      updated = switch (acc.engine) {
        AgentEngineKind.agy => await _probeAgyAccount(acc, exe, now),
        AgentEngineKind.codex => await _probeCodexAccount(acc, exe, now),
        _ => acc,
      };
    }

    final latestIdx = _localAccounts.indexWhere((a) => a.id == accountId);
    if (latestIdx < 0) return null;
    final next = List<AgentAccount>.from(_localAccounts);
    next[latestIdx] = updated;
    _localAccounts = List<AgentAccount>.unmodifiable(next);
    if (updated.status == AgentAuthStatus.authenticated) {
      _lastLoginErrors.remove(accountId);
      if (_activeLogin?.accountId == accountId &&
          _activeLogin!.requiresManualVerify) {
        _activeLogin = null;
      }
      if (updated.engine == AgentEngineKind.codex) {
        unawaited(adapter.prewarmCodex(updated).catchError((Object _) {}));
      } else if (updated.engine == AgentEngineKind.agy) {
        unawaited(adapter.prewarmAgy(updated).catchError((Object _) {}));
      }
    }
    if (persist) {
      await _saveAccounts();
    }
    if (notify && !_disposed) notifyListeners();
    return updated;
  }

  Future<AgentAccount> _probeAgyAccount(
    AgentAccount acc,
    String exe,
    DateTime now,
  ) async {
    try {
      final sb = await adapter.ensureCleanSandboxDir();
      final env = await CliAgentAdapter.buildAccountEnvironment(acc);
      final envOrNull = env.isEmpty ? null : env;

      final loginStatusRes = await runner.run(
        exe,
        const ['login', '--status'],
        workingDirectory: sb.path,
        environment: envOrNull,
      );
      final loginCombined = '${loginStatusRes.stdout}\n${loginStatusRes.stderr}';
      final email = CliModelDiscoveryParser.parseAgyLoginEmail(loginCombined);
      final signedInByStatus = loginStatusRes.exitCode == 0;

      var models = <AgentModelOption>[];
      var quotaWindows = acc.quotaWindows;
      var ok = signedInByStatus;

      if (signedInByStatus || acc.useSystemHome) {
        final modelsRes = await runner.run(
          exe,
          const ['models'],
          workingDirectory: sb.path,
          environment: envOrNull,
        );
        models = CliModelDiscoveryParser.parseAgyModelsOutput(
          '${modelsRes.stdout}',
        );
        if (modelsRes.exitCode == 0 && models.isNotEmpty) {
          ok = true;
        }
        if (ok) {
          final usageRes = await runner.run(
            exe,
            const ['usage'],
            workingDirectory: sb.path,
            environment: envOrNull,
          );
          final parsedQuotas = CliModelDiscoveryParser.parseAgyUsageOutput(
            '${usageRes.stdout}',
          );
          if (parsedQuotas.isNotEmpty) {
            quotaWindows = parsedQuotas;
          }
          if (models.isEmpty) {
            models = acc.models.isNotEmpty
                ? acc.models
                : CliModelDiscoveryParser.fallbackAgyModels;
          }
        }
      }

      return acc.copyWith(
        accountEmail: email.isNotEmpty ? email : acc.accountEmail,
        status: ok
            ? AgentAuthStatus.authenticated
            : AgentAuthStatus.unauthenticated,
        statusDetail: ok ? (email.isNotEmpty ? email : '已连接') : '未登录',
        models: ok ? models : acc.models,
        quotaWindows: ok ? quotaWindows : const [],
        lastRefreshedAt: now,
      );
    } catch (_) {
      return acc.copyWith(
        status: AgentAuthStatus.error,
        statusDetail: '检测失败',
        lastRefreshedAt: now,
      );
    }
  }

  Future<AgentAccount> _probeCodexAccount(
    AgentAccount acc,
    String exe,
    DateTime now,
  ) async {
    final env = await CliAgentAdapter.buildAccountEnvironment(acc);
    final codexHomeDir = (!acc.useSystemHome && acc.homeDir.trim().isNotEmpty)
        ? acc.homeDir.trim()
        : p.join(Platform.environment['USERPROFILE'] ?? '', '.codex');

    try {
      final sb = await adapter.ensureCleanSandboxDir();
      final res = await runner.run(
        exe,
        const ['login', 'status'],
        workingDirectory: sb.path,
        environment: env.isEmpty ? null : env,
      );
      final combined = CliModelDiscoveryParser.stripAnsi(
        '${res.stdout}\n${res.stderr}',
      ).trim();
      final lower = combined.toLowerCase();
      final authJsonExists =
          await File(p.join(codexHomeDir, 'auth.json')).exists();
      final isAuth =
          (res.exitCode == 0 &&
              lower.contains('logged in') &&
              !lower.contains('not logged in')) ||
          (authJsonExists && !lower.contains('not logged in'));

      var models = <AgentModelOption>[];
      final ownCache = File(p.join(codexHomeDir, 'models_cache.json'));
      if (await ownCache.exists()) {
        models = CliModelDiscoveryParser.parseCodexModelsCache(
          await ownCache.readAsString(),
        );
      }
      if (models.isEmpty) {
        final sysCache = File(
          p.join(
            Platform.environment['USERPROFILE'] ?? '',
            '.codex',
            'models_cache.json',
          ),
        );
        if (await sysCache.exists()) {
          models = CliModelDiscoveryParser.parseCodexModelsCache(
            await sysCache.readAsString(),
          );
        }
      }
      if (models.isEmpty) {
        models = CliModelDiscoveryParser.fallbackCodexModels;
      }

      var quotaWindows = acc.quotaWindows;
      if (isAuth) {
        final fetchedLimits = await adapter.readCodexRateLimits(acc);
        if (fetchedLimits.isNotEmpty) {
          quotaWindows = fetchedLimits;
        }
      }

      return acc.copyWith(
        status: isAuth
            ? AgentAuthStatus.authenticated
            : AgentAuthStatus.unauthenticated,
        statusDetail: isAuth ? '已授权' : '未登录',
        models: isAuth ? models : acc.models,
        quotaWindows: isAuth ? quotaWindows : const [],
        lastRefreshedAt: now,
      );
    } catch (_) {
      return acc.copyWith(
        status: AgentAuthStatus.error,
        statusDetail: '检测失败',
        lastRefreshedAt: now,
      );
    }
  }

  /// Adds a new isolated official account profile for AGY or Codex (T3 Code style).
  Future<AgentAccount> addIsolatedAccount({
    required AgentEngineKind engine,
    required String alias,
  }) async {
    if (!engine.isCliEngine) {
      throw ArgumentError('仅 AGY 和 Codex 支持多账号隔离配置。');
    }
    final existingCount = _localAccounts.where((a) => a.engine == engine).length;
    final cleanAlias = alias.trim().isEmpty
        ? '${engine.label} 账号 ${existingCount + 1}'
        : alias.trim();
    final id = '${engine.code}_${DateTime.now().microsecondsSinceEpoch}';
    final homeDir = await allocateIsolatedHomeDir(engine, id);

    final account = AgentAccount(
      id: id,
      engine: engine,
      alias: cleanAlias,
      useSystemHome: false,
      homeDir: homeDir.path,
      status: AgentAuthStatus.unauthenticated,
      statusDetail: '未登录',
    );
    _localAccounts = List<AgentAccount>.unmodifiable([..._localAccounts, account]);
    await _saveAccounts();
    notifyListeners();
    return account;
  }

  Future<void> renameLocalAccount(String accountId, String newAlias) async {
    final clean = newAlias.trim();
    if (clean.isEmpty) return;
    final idx = _localAccounts.indexWhere((a) => a.id == accountId);
    if (idx < 0) return;
    final next = List<AgentAccount>.from(_localAccounts);
    next[idx] = next[idx].copyWith(alias: clean);
    _localAccounts = List<AgentAccount>.unmodifiable(next);
    await _saveAccounts();
    notifyListeners();
  }

  Future<void> deleteLocalAccount(String accountId) async {
    final acc = _localAccounts.where((a) => a.id == accountId).firstOrNull;
    if (acc == null) return;
    if (acc.useSystemHome) {
      _dismissedSystemEngines = {..._dismissedSystemEngines, acc.engine.code};
    }
    _localAccounts = List<AgentAccount>.unmodifiable(
      _localAccounts.where((a) => a.id != accountId),
    );
    if (!acc.useSystemHome && acc.homeDir.trim().isNotEmpty) {
      final root = await _homesRootDir();
      final normRoot = p.normalize(root.absolute.path).toLowerCase();
      final normHome =
          p.normalize(Directory(acc.homeDir).absolute.path).toLowerCase();
      if (normHome.startsWith(normRoot)) {
        try {
          final dir = Directory(acc.homeDir);
          if (await dir.exists()) await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    await _saveAccounts();
    notifyListeners();
  }

  /// Extracts a real remote OAuth authorization URL while filtering out local
  /// callback servers (`http://localhost:1455.`), error lines, and OIDC metadata URLs.
  static String? extractRemoteOAuthUrl(String rawText) {
    final clean = CliModelDiscoveryParser.stripAnsi(rawText);
    final lowerLine = clean.toLowerCase();
    if (lowerLine.contains('error sending request') ||
        lowerLine.contains('client error') ||
        lowerLine.contains('tls handshake') ||
        RegExp(r'^\s*error\s*:').hasMatch(lowerLine)) {
      return null;
    }
    for (final match in RegExp(r'https?://[^\s<>"\)\]]+').allMatches(clean)) {
      final candidate = match
          .group(0)!
          .trim()
          .replaceAll(RegExp(r'[.,;:\!\?]+$'), '');
      final uri = Uri.tryParse(candidate);
      if (uri == null || uri.host.isEmpty) continue;
      final host = uri.host.toLowerCase();
      if (host == 'localhost' ||
          host == '127.0.0.1' ||
          host == '0.0.0.0' ||
          host == '::1' ||
          host == '[::1]' ||
          host.endsWith('.localhost')) {
        continue;
      }
      if (uri.path.toLowerCase().contains('/.well-known/')) continue;
      return candidate;
    }
    return null;
  }

  Future<void> _openExternalBrowser(Uri uri) async {
    if (openUrlOverride != null) {
      await openUrlOverride!(uri);
      return;
    }
    var launched = false;
    try {
      launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      launched = false;
    }
    if (!launched && Platform.isWindows) {
      try {
        await Process.run('rundll32.exe', [
          'url.dll,FileProtocolHandler',
          uri.toString(),
        ]);
      } catch (_) {}
    }
  }

  static bool _shellExecuteVisibleWindows(
    String filePath, {
    String parameters = '',
    String? workingDirectory,
  }) {
    if (!Platform.isWindows || filePath.trim().isEmpty) return false;
    final verbPtr = 'open'.toNativeUtf16();
    final filePtr = filePath.toNativeUtf16();
    final paramsPtr =
        parameters.isEmpty ? ffi.nullptr : parameters.toNativeUtf16();
    final dirPtr = (workingDirectory == null || workingDirectory.trim().isEmpty)
        ? ffi.nullptr
        : workingDirectory.toNativeUtf16();
    try {
      final result = win32.ShellExecute(
        win32.NULL,
        verbPtr,
        filePtr,
        paramsPtr,
        dirPtr,
        win32.SW_SHOWNORMAL,
      );
      return result > 32;
    } catch (_) {
      return false;
    } finally {
      calloc.free(verbPtr);
      calloc.free(filePtr);
      if (paramsPtr != ffi.nullptr) calloc.free(paramsPtr);
      if (dirPtr != ffi.nullptr) calloc.free(dirPtr);
    }
  }

  /// Runs the official OAuth login flow for an AGY or Codex account (both
  /// system default and isolated multi-account profiles).
  Future<AgentAccount?> startOfficialOAuthLogin(
    String accountId, {
    bool forceRelogin = false,
  }) async {
    final acc = _localAccounts.where((a) => a.id == accountId).firstOrNull;
    if (acc == null) return null;
    _lastLoginErrors.remove(accountId);

    final exe =
        _cliExecutables[acc.engine] ?? await runner.resolveExecutable(acc.engine);
    _cliExecutables[acc.engine] = exe;
    if (exe == null || exe.isEmpty) {
      final hint = acc.engine == AgentEngineKind.agy
          ? '未检测到 AGY (agy) CLI，请先安装 Antigravity 后重试'
          : '未检测到 Codex (codex) CLI，请先安装后重试';
      _lastLoginErrors[accountId] = hint;
      notifyListeners();
      throw StateError(hint);
    }

    if (!forceRelogin && acc.useSystemHome) {
      final checked = await refreshLocalAccount(accountId);
      if (checked != null && checked.status == AgentAuthStatus.authenticated) {
        return checked;
      }
    }

    await cancelActiveLogin();
    _loginCancelledByUser = false;

    final env = await CliAgentAdapter.buildAccountEnvironment(acc);
    if (acc.engine == AgentEngineKind.codex) {
      env['BROWSER'] = 'none';
    }
    final args = const ['login'];

    _activeLogin = AgentLoginSession(
      accountId: accountId,
      engine: acc.engine,
      statusMessage: '正在打开 ${acc.engine.label} 官方浏览器登录…',
    );
    notifyListeners();

    final sb = await adapter.ensureCleanSandboxDir();
    final proc = await runner.start(
      exe,
      args,
      workingDirectory: sb.path,
      environment: env.isEmpty ? null : env,
    );
    _activeLoginProcess = proc;

    var openedBrowser = false;
    final pendingBuf = StringBuffer();
    final capturedOutput = StringBuffer();
    Timer? flushTimer;

    void processSegment(String segment) {
      final url = extractRemoteOAuthUrl(segment);
      if (url == null) return;
      _activeLogin = AgentLoginSession(
        accountId: accountId,
        engine: acc.engine,
        authUrl: url,
        statusMessage: '请在浏览器完成 ${acc.engine.label} 官方登录授权',
      );
      notifyListeners();
      if (!openedBrowser && acc.engine == AgentEngineKind.codex) {
        openedBrowser = true;
        final uri = Uri.tryParse(url);
        if (uri != null) {
          unawaited(_openExternalBrowser(uri));
        }
      }
    }

    void onChunk(String chunk) {
      if (capturedOutput.length < 8192) capturedOutput.write(chunk);
      pendingBuf.write(chunk);
      final current = pendingBuf.toString();
      final lastNl = current.lastIndexOf('\n');
      if (lastNl >= 0) {
        final lines = current.substring(0, lastNl + 1);
        final rem = current.substring(lastNl + 1);
        pendingBuf
          ..clear()
          ..write(rem);
        for (final line in const LineSplitter().convert(lines)) {
          processSegment(line);
        }
      }
      flushTimer?.cancel();
      if (pendingBuf.isNotEmpty) {
        flushTimer = Timer(const Duration(milliseconds: 220), () {
          if (pendingBuf.isNotEmpty) {
            final tail = pendingBuf.toString();
            pendingBuf.clear();
            processSegment(tail);
          }
        });
      }
    }

    final outSub = proc.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(onChunk);
    final errSub = proc.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(onChunk);

    int? exitCode;
    var timedOut = false;
    try {
      exitCode = await proc.exitCode.timeout(const Duration(minutes: 4));
      if (pendingBuf.isNotEmpty) {
        final tail = pendingBuf.toString();
        pendingBuf.clear();
        processSegment(tail);
      }
    } on TimeoutException {
      timedOut = true;
      proc.kill(ProcessSignal.sigkill);
    } catch (_) {
      proc.kill(ProcessSignal.sigkill);
    } finally {
      flushTimer?.cancel();
      await outSub.cancel();
      await errSub.cancel();
      if (_activeLoginProcess == proc) {
        _activeLoginProcess = null;
        _activeLogin = null;
      }
      if (!_disposed) notifyListeners();
    }

    if (_loginCancelledByUser) return findLocalAccount(accountId);
    if (timedOut) {
      final err = '${acc.engine.label} 登录超时，请重试';
      _lastLoginErrors[accountId] = err;
      notifyListeners();
      throw StateError(err);
    }
    if (exitCode != 0 && !openedBrowser) {
      // Fallback for system AGY when CLI login requires desktop UI window.
      if (acc.engine == AgentEngineKind.agy &&
          acc.useSystemHome &&
          Platform.isWindows) {
        final ok = _shellExecuteVisibleWindows(exe, parameters: 'login');
        if (ok) {
          _activeLogin = AgentLoginSession(
            accountId: accountId,
            engine: AgentEngineKind.agy,
            statusMessage: '已打开 AGY 登录窗口，完成授权后点击「刷新」',
            requiresManualVerify: true,
          );
          notifyListeners();
          return findLocalAccount(accountId);
        }
      }
      final raw = CliModelDiscoveryParser.stripAnsi(capturedOutput.toString())
          .trim();
      final err = raw.isNotEmpty
          ? '${acc.engine.label} 登录未完成：${raw.split('\n').first}'
          : '${acc.engine.label} 登录未完成 (code=$exitCode)';
      _lastLoginErrors[accountId] = err;
      notifyListeners();
      throw StateError(err);
    }

    return refreshLocalAccount(accountId);
  }

  Future<void> reopenActiveLoginUrl() async {
    final url = _activeLogin?.authUrl.trim() ?? '';
    if (url.isEmpty) return;
    final uri = Uri.tryParse(url);
    if (uri != null) {
      await _openExternalBrowser(uri);
    }
  }

  Future<void> cancelActiveLogin() async {
    final proc = _activeLoginProcess;
    _loginCancelledByUser = true;
    _activeLoginProcess = null;
    _activeLogin = null;
    if (proc != null) {
      try {
        proc.kill(ProcessSignal.sigkill);
      } catch (_) {}
    }
    if (!_disposed) notifyListeners();
  }

  // ---- Bridge server token & pairing bundle ----

  Future<String> ensureBridgeServerToken() async {
    final existing =
        (await secrets.readSlot(_bridgeServerTokenSlot))?.trim() ?? '';
    if (existing.length >= 16) return existing;
    return rotateBridgeServerToken();
  }

  Future<String?> readBridgeServerToken() async {
    final v = (await secrets.readSlot(_bridgeServerTokenSlot))?.trim();
    return (v == null || v.isEmpty) ? null : v;
  }

  Future<String> rotateBridgeServerToken() async {
    final rng = Random.secure();
    const chars =
        'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    final token =
        'pnb_${List.generate(32, (_) => chars[rng.nextInt(chars.length)]).join()}';
    await secrets.writeSlot(_bridgeServerTokenSlot, token);
    notifyListeners();
    return token;
  }

  Future<String?> detectPrimaryLanIp() async {
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );
      for (final iface in ifaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (addr.isLoopback) continue;
          if (TsnetService.isTailscaleHost(ip)) continue;
          if (ip.startsWith('192.168.') ||
              ip.startsWith('10.') ||
              ip.startsWith('172.')) {
            return ip;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  Future<AgentPairingBundle> buildDesktopPairingBundle() async {
    await ensureBridgeServerStarted();
    final token = await ensureBridgeServerToken();
    final tsIp = tsnet.isOnline ? tsnet.status.primaryIp.trim() : '';
    final lanIp = await detectPrimaryLanIp() ?? '';
    final srvPort = _bridgeServer?.port ?? DesktopAgentBridgeServer.defaultPort;
    final primaryEndpoint = tsIp.isNotEmpty
        ? 'http://$tsIp:${DesktopAgentBridgeServer.defaultPort}'
        : (lanIp.isNotEmpty
              ? 'http://$lanIp:$srvPort'
              : 'http://127.0.0.1:$srvPort');
    final lanEndpoint = lanIp.isNotEmpty ? 'http://$lanIp:$srvPort' : '';
    return AgentPairingBundle(
      name: Platform.localHostname,
      endpoint: primaryEndpoint,
      token: token,
      lanEndpoint: lanEndpoint,
      tailscaleIp: tsIp,
    );
  }

  Map<String, dynamic> buildPublicBridgeCatalog({
    bool allowWriteFiles = false,
  }) {
    final readyAccounts = _localAccounts
        .where((a) => a.engine.isCliEngine && a.isReady)
        .map((a) => a.toPublicCatalogJson())
        .toList(growable: false);
    return {
      'ok': true,
      'service': 'PureNote Agent Bridge',
      'version': '1.0.0',
      'hostname': Platform.localHostname,
      'allowWriteFiles': allowWriteFiles,
      'accounts': readyAccounts,
    };
  }

  // ---- Remote desktop nodes (mobile client) ----

  String _remoteNodeTokenSlot(String nodeId) => 'agent_bridge_node_$nodeId';

  Future<String?> readRemoteNodeToken(String nodeId) =>
      secrets.readSlot(_remoteNodeTokenSlot(nodeId));

  Future<RemoteBridgeNode> importPairingCode(String rawCode) async {
    final bundle = AgentPairingBundle.tryParse(rawCode);
    if (bundle == null) {
      throw ArgumentError('绑定码格式无效，请在电脑端复制完整的 PureNote 绑定码。');
    }
    return upsertRemoteNode(
      name: bundle.name,
      endpoint: bundle.endpoint,
      lanEndpoint: bundle.lanEndpoint,
      authToken: bundle.token,
      tailscaleIp: bundle.tailscaleIp,
      hostname: bundle.name,
    );
  }

  Future<RemoteBridgeNode> upsertRemoteNode({
    String? existingId,
    required String name,
    required String endpoint,
    String lanEndpoint = '',
    required String authToken,
    String tailscaleIp = '',
    String hostname = '',
  }) async {
    final cleanEndpoint = _normalizeEndpoint(endpoint);
    if (cleanEndpoint.isEmpty) {
      throw ArgumentError('请填写有效的电脑连接地址');
    }
    final cleanLan = lanEndpoint.trim().isEmpty
        ? ''
        : _normalizeEndpoint(lanEndpoint);
    final id = (existingId != null && existingId.trim().isNotEmpty)
        ? existingId.trim()
        : 'node_${DateTime.now().microsecondsSinceEpoch}';
    final cleanName = name.trim().isEmpty ? '我的电脑' : name.trim();
    if (authToken.trim().isNotEmpty) {
      await secrets.writeSlot(_remoteNodeTokenSlot(id), authToken.trim());
    }

    final node = RemoteBridgeNode(
      id: id,
      name: cleanName,
      endpoint: cleanEndpoint,
      lanEndpoint: cleanLan,
      tailscaleIp: tailscaleIp.trim(),
      hostname: hostname.trim(),
    );

    final next = List<RemoteBridgeNode>.from(_remoteNodes);
    final idx = next.indexWhere((n) => n.id == id || n.endpoint == cleanEndpoint);
    if (idx >= 0) {
      final keepId = next[idx].id;
      if (authToken.trim().isNotEmpty && keepId != id) {
        await secrets.writeSlot(_remoteNodeTokenSlot(keepId), authToken.trim());
      }
      next[idx] = RemoteBridgeNode(
        id: keepId,
        name: cleanName,
        endpoint: cleanEndpoint,
        lanEndpoint: cleanLan.isNotEmpty ? cleanLan : next[idx].lanEndpoint,
        tailscaleIp: tailscaleIp.trim().isNotEmpty
            ? tailscaleIp.trim()
            : next[idx].tailscaleIp,
        hostname: hostname.trim().isNotEmpty
            ? hostname.trim()
            : next[idx].hostname,
        accounts: next[idx].accounts,
      );
      _remoteNodes = List<RemoteBridgeNode>.unmodifiable(next);
      await _saveRemoteNodes();
      notifyListeners();
      return await refreshRemoteNode(keepId) ?? next[idx];
    }

    next.add(node);
    _remoteNodes = List<RemoteBridgeNode>.unmodifiable(next);
    await _saveRemoteNodes();
    notifyListeners();
    return await refreshRemoteNode(id) ?? node;
  }

  Future<void> deleteRemoteNode(String nodeId) async {
    _remoteNodes = List<RemoteBridgeNode>.unmodifiable(
      _remoteNodes.where((n) => n.id != nodeId),
    );
    await secrets.writeSlot(_remoteNodeTokenSlot(nodeId), '');
    await _saveRemoteNodes();
    notifyListeners();
  }

  Future<RemoteBridgeNode?> refreshRemoteNode(
    String nodeId, {
    bool persist = true,
    bool notify = true,
  }) async {
    final idx = _remoteNodes.indexWhere((n) => n.id == nodeId);
    if (idx < 0) return null;
    final node = _remoteNodes[idx];
    final token = (await readRemoteNodeToken(node.id)) ?? '';
    final now = DateTime.now().toUtc();

    RemoteBridgeNode updated;
    try {
      final result = await bridgeClient.fetchCatalog(
        node: node,
        authToken: token,
      );
      updated = node.copyWith(
        hostname: result.hostname.isNotEmpty ? result.hostname : node.hostname,
        online: true,
        allowWriteFiles: result.allowWriteFiles,
        lastSeenAt: now,
        lastError: '',
        accounts: result.accounts,
      );
    } catch (err) {
      final offlineAccounts = node.accounts
          .map(
            (a) => a.copyWith(
              status: AgentAuthStatus.offline,
              statusDetail: '电脑离线',
            ),
          )
          .toList(growable: false);
      updated = node.copyWith(
        online: false,
        lastError: '$err'.replaceFirst('Bad state: ', '').trim(),
        accounts: offlineAccounts,
      );
    }

    final latestIdx = _remoteNodes.indexWhere((n) => n.id == nodeId);
    if (latestIdx < 0) return null;
    final next = List<RemoteBridgeNode>.from(_remoteNodes);
    next[latestIdx] = updated;
    _remoteNodes = List<RemoteBridgeNode>.unmodifiable(next);
    if (persist) await _saveRemoteNodes();
    if (notify && !_disposed) notifyListeners();
    return updated;
  }

  Future<void> refreshAllRemoteNodes() async {
    if (_remoteNodes.isEmpty) return;
    await Future.wait(
      _remoteNodes
          .map((n) => n.id)
          .toList(growable: false)
          .map((id) => refreshRemoteNode(id, persist: false, notify: false)),
    );
    await _saveRemoteNodes();
    if (!_disposed) notifyListeners();
  }

  List<({String hostname, String ip, String endpoint, bool online})>
  discoverTsnetDesktopHosts({bool refresh = false}) {
    final status = refresh ? tsnet.refreshStatus() : tsnet.status;
    final selfIps = status.tailscaleIps.toSet();
    final result =
        <({String hostname, String ip, String endpoint, bool online})>[];
    for (final peer in status.peers) {
      if (peer.primaryIp.isNotEmpty && selfIps.contains(peer.primaryIp)) {
        continue;
      }
      final host = peer.primaryIp.isNotEmpty ? peer.primaryIp : peer.dnsName;
      if (host.isEmpty) continue;
      final lowerHost = peer.hostname.toLowerCase();
      final isCandidate =
          peer.isRecording ||
          lowerHost.contains('purenote') ||
          lowerHost.contains('desktop') ||
          peer.os.toLowerCase().contains('windows') ||
          peer.os.toLowerCase().contains('macos');
      if (!isCandidate) continue;
      result.add((
        hostname: peer.hostname.isNotEmpty ? peer.hostname : host,
        ip: peer.primaryIp,
        endpoint: 'http://$host:${DesktopAgentBridgeServer.defaultPort}',
        online: peer.online,
      ));
    }
    return result;
  }

  /// Automatically discovers and mounts online PureNote desktop peers on the
  /// same Tailscale network with zero manual token entry.
  Future<void> syncTailnetPeersAutoBridge() async {
    if (_syncingTailnet || !tsnet.isOnline) return;
    final candidates = discoverTsnetDesktopHosts();
    if (candidates.isEmpty) return;

    _syncingTailnet = true;
    var mutated = false;
    try {
      final next = List<RemoteBridgeNode>.from(_remoteNodes);
      final now = DateTime.now().toUtc();

      for (final cand in candidates) {
        final normEp = _normalizeEndpoint(cand.endpoint);
        if (normEp.isEmpty) continue;
        final autoId =
            'tsnet_${(cand.ip.isNotEmpty ? cand.ip : cand.hostname).replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_')}';
        final existingIdx = next.indexWhere(
          (n) =>
              n.id == autoId ||
              n.endpoint == normEp ||
              (cand.ip.isNotEmpty && n.tailscaleIp == cand.ip),
        );

        if (!cand.online) {
          if (existingIdx >= 0 && next[existingIdx].online) {
            next[existingIdx] = next[existingIdx].copyWith(
              online: false,
              lastError: '电脑离线',
              accounts: next[existingIdx].accounts
                  .map(
                    (a) => a.copyWith(
                      status: AgentAuthStatus.offline,
                      statusDetail: '离线',
                    ),
                  )
                  .toList(growable: false),
            );
            mutated = true;
          }
          continue;
        }

        final probeNode = existingIdx >= 0
            ? next[existingIdx].copyWith(endpoint: normEp, tailscaleIp: cand.ip)
            : RemoteBridgeNode(
                id: autoId,
                name: cand.hostname,
                endpoint: normEp,
                tailscaleIp: cand.ip,
                hostname: cand.hostname,
              );
        final savedToken = existingIdx >= 0
            ? ((await readRemoteNodeToken(probeNode.id)) ?? '')
            : '';

        try {
          final catalog = await bridgeClient.fetchCatalog(
            node: probeNode,
            authToken: savedToken,
          );
          if (catalog.accounts.isEmpty && existingIdx < 0) continue;
          final resolvedName =
              existingIdx >= 0 && next[existingIdx].name.isNotEmpty
                  ? next[existingIdx].name
                  : (catalog.hostname.isNotEmpty
                        ? catalog.hostname
                        : cand.hostname);
          final synced = probeNode.copyWith(
            name: resolvedName,
            hostname: catalog.hostname.isNotEmpty
                ? catalog.hostname
                : probeNode.hostname,
            online: true,
            allowWriteFiles: catalog.allowWriteFiles,
            lastSeenAt: now,
            lastError: '',
            accounts: catalog.accounts,
          );
          if (existingIdx >= 0) {
            next[existingIdx] = synced;
          } else {
            next.add(synced);
          }
          mutated = true;
        } catch (_) {
          if (existingIdx >= 0 && next[existingIdx].online) {
            next[existingIdx] = next[existingIdx].copyWith(
              online: false,
              lastError: '电脑未开启服务或离线',
            );
            mutated = true;
          }
        }
      }

      if (mutated) {
        _remoteNodes = List<RemoteBridgeNode>.unmodifiable(next);
        await _saveRemoteNodes();
        if (!_disposed) notifyListeners();
      }
    } finally {
      _syncingTailnet = false;
    }
  }

  AgentAccount? findLocalAccount(String accountId) {
    for (final a in _localAccounts) {
      if (a.id == accountId) return a;
    }
    return null;
  }

  RemoteBridgeNode? findRemoteNode(String nodeId) {
    for (final n in _remoteNodes) {
      if (n.id == nodeId) return n;
    }
    return null;
  }

  ({
    AgentAccount account,
    AgentModelOption model,
    RemoteBridgeNode? remoteNode,
  })?
  resolveAgentModel(String modelId) {
    final parsed = ParsedAgentModelRef.tryParse(modelId);
    if (parsed == null) return null;
    if (!parsed.isRemote) {
      final acc = findLocalAccount(parsed.accountId);
      if (acc == null) return null;
      final model = acc.models
          .where((m) => m.slug == parsed.modelSlug)
          .firstOrNull;
      if (model == null) return null;
      return (account: acc, model: model, remoteNode: null);
    }
    final node = findRemoteNode(parsed.nodeId);
    if (node == null) return null;
    final acc = node.accounts
        .where((a) => a.id == parsed.accountId)
        .firstOrNull;
    if (acc == null) return null;
    final model = acc.models
        .where((m) => m.slug == parsed.modelSlug)
        .firstOrNull;
    if (model == null) return null;
    return (account: acc, model: model, remoteNode: node);
  }

  /// Resolves all ready [ResolvedLlmModel] entries across local & remote AGY/Codex accounts.
  List<ResolvedLlmModel> availableAgentLlmModels() {
    final items = <ResolvedLlmModel>[];
    for (final acc in allActiveAccounts) {
      for (final opt in acc.models) {
        final id = acc.isRemote
            ? ParsedAgentModelRef.encodeRemote(
                nodeId: acc.remoteNodeId,
                engine: acc.engine,
                accountId: acc.id,
                modelSlug: opt.slug,
              )
            : ParsedAgentModelRef.encodeLocal(
                engine: acc.engine,
                accountId: acc.id,
                modelSlug: opt.slug,
              );
        final brand = opt.effectiveBrand(acc.engine);
        final providerKind = acc.engine == AgentEngineKind.agy
            ? LlmProviderKind.agentAgy
            : LlmProviderKind.agentCodex;
        final spec = LlmModelSpec(
          id: id,
          displayName: opt.displayName,
          compactName: opt.effectiveShortName,
          shortBadge: acc.engine.label,
          providerKind: providerKind,
          brand: brand,
          apiModelId: opt.slug,
          description: acc.isRemote
              ? '${acc.remoteNodeName} · ${acc.displayAlias}'
              : acc.displayAlias,
          supportedThinkingLevels: opt.supportedThinkingLevels,
          defaultThinkingLevel: opt.defaultThinkingLevel,
          supportsVision: opt.supportsVision,
        );
        items.add(
          ResolvedLlmModel(
            id: id,
            label: opt.displayName,
            spec: spec,
            cloudApiModelName: opt.slug,
            accountId: acc.id,
            accountAlias: acc.displayAlias,
            remoteNodeId: acc.remoteNodeId,
            remoteNodeName: acc.remoteNodeName,
          ),
        );
      }
    }
    return items;
  }

  static String _normalizeEndpoint(String raw) {
    var clean = raw.trim().replaceAll(RegExp(r'/+$'), '');
    if (clean.isEmpty) return '';
    if (!clean.contains('://')) {
      clean = 'http://$clean';
    }
    final uri = Uri.tryParse(clean);
    if (uri == null || uri.host.isEmpty) return '';
    if (!uri.hasPort) {
      return '${uri.scheme}://${uri.host}:${DesktopAgentBridgeServer.defaultPort}';
    }
    return clean;
  }

  Future<void> _loadPersistedState() async {
    final accFile = await _accountsFile();
    if (await accFile.exists()) {
      try {
        final decoded = jsonDecode(await accFile.readAsString());
        if (decoded is Map) {
          if (decoded['accounts'] is List) {
            _localAccounts = List<AgentAccount>.unmodifiable(
              (decoded['accounts'] as List)
                  .whereType<Map>()
                  .map(
                    (m) => AgentAccount.fromJson(Map<String, dynamic>.from(m)),
                  )
                  .where((a) => a.id.isNotEmpty),
            );
          }
          if (decoded['dismissedSystemEngines'] is List) {
            _dismissedSystemEngines = (decoded['dismissedSystemEngines'] as List)
                .map((e) => '$e'.trim())
                .where((e) => e.isNotEmpty)
                .toSet();
          }
        }
      } catch (_) {}
    }
    final nodesFile = await _nodesFile();
    if (await nodesFile.exists()) {
      try {
        final decoded = jsonDecode(await nodesFile.readAsString());
        if (decoded is Map && decoded['nodes'] is List) {
          _remoteNodes = List<RemoteBridgeNode>.unmodifiable(
            (decoded['nodes'] as List)
                .whereType<Map>()
                .map(
                  (m) => RemoteBridgeNode.fromJson(
                    Map<String, dynamic>.from(m),
                  ),
                )
                .where((n) => n.id.isNotEmpty),
          );
        }
      } catch (_) {}
    }
  }

  Future<void> _saveAccounts() async {
    final target = await _accountsFile();
    await _writeJsonAtomic(target, {
      'schema': 1,
      'accounts': [for (final a in _localAccounts) a.toJson()],
      if (_dismissedSystemEngines.isNotEmpty)
        'dismissedSystemEngines': _dismissedSystemEngines.toList(
          growable: false,
        ),
    });
  }

  Future<void> _saveRemoteNodes() async {
    final target = await _nodesFile();
    await _writeJsonAtomic(target, {
      'schema': 1,
      'nodes': [for (final n in _remoteNodes) n.toJson()],
    });
  }

  static Future<void> _writeJsonAtomic(File target, Object data) async {
    await target.parent.create(recursive: true);
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(jsonEncode(data), flush: true);
    if (await target.exists()) await target.delete();
    await tmp.rename(target.path);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_tsnetListenerAttached) {
      tsnet.removeListener(_onTsnetChanged);
      _tsnetListenerAttached = false;
    }
    unawaited(cancelActiveLogin());
    unawaited(_bridgeServer?.stop() ?? Future<void>.value());
    unawaited(_adapter?.dispose() ?? Future<void>.value());
    super.dispose();
  }
}
