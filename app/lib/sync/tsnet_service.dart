import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'tsnet_ffi.dart';
import 'tsnet_models.dart';

({bool available, String loadError, Map<String, dynamic> res, TsnetNodeStatus? status})
_isolateStartNativeTsnet(
  String? explicitLibraryPath,
  String stateDir,
  String hostname,
  String authKey,
) {
  final bridge = NativeTsnetBridge(
    explicitLibraryPath: explicitLibraryPath,
    eager: true,
  );
  if (!bridge.isNativeAvailable) {
    return (
      available: false,
      loadError: bridge.loadError,
      res: {'ok': false, 'error': bridge.loadError},
      status: null,
    );
  }
  final res = bridge.startNode(
    stateDir: stateDir,
    hostname: hostname,
    authKey: authKey,
  );
  final status = res['ok'] == true ? bridge.getNodeStatus() : null;
  return (available: true, loadError: '', res: res, status: status);
}

TsnetNodeStatus _isolateStopNativeTsnet(String? explicitLibraryPath) {
  final bridge = NativeTsnetBridge(
    explicitLibraryPath: explicitLibraryPath,
    eager: true,
  );
  if (!bridge.isNativeAvailable) {
    return TsnetNodeStatus(
      nativeAvailable: false,
      running: false,
      backendState: 'Stopped',
      error: bridge.loadError,
    );
  }
  bridge.stopNode();
  return bridge.getNodeStatus();
}

TsnetNodeStatus _isolateGetNativeStatus(String? explicitLibraryPath) {
  final bridge = NativeTsnetBridge(
    explicitLibraryPath: explicitLibraryPath,
    eager: true,
  );
  return bridge.getNodeStatus();
}

/// App-level controller for the embedded userspace Tailscale (`tsnet`) engine.
///
/// Key guarantees:
/// - Strictly lazy native loading: NEVER opens the ~22 MB Go `libtsnet_bridge.so`
///   during app cold start (avoids UI stall and Go `SIGURG` runtime overhead
///   unless the user explicitly starts the embedded tsnet node).
/// - Zero Android `VpnService` usage (coexists cleanly with any active proxy VPN).
/// - Persistent state stored strictly inside `supportDir/tsnet_state`.
/// - Exposes local loopback HTTP tunnel (`127.0.0.1:<port>`) for standard Dart
///   `HttpClient` Range requests (`206 Partial Content`) over the tailnet.
/// - Graceful LAN / direct HTTP fallback whenever a direct host URL is used or
///   native tsnet is not active.
class TsnetService extends ChangeNotifier {
  TsnetService({
    TsnetBridgeBackend? backend,
    this.stateDirProvider,
    this.defaultHostnamePrefix = 'PureNote',
  }) : _backend = backend ?? NativeTsnetBridge(eager: false) {
    final current = _backend;
    if (current is NativeTsnetBridge && !current.isLoaded) {
      _status = const TsnetNodeStatus(
        nativeAvailable: false,
        running: false,
        backendState: 'Stopped',
        userspaceNoVpn: true,
      );
    } else {
      _status = current.getNodeStatus();
    }
  }

  static final TsnetService instance = TsnetService();

  final TsnetBridgeBackend _backend;
  final Future<Directory> Function()? stateDirProvider;
  final String defaultHostnamePrefix;

  TsnetNodeStatus _status = const TsnetNodeStatus();
  Timer? _pollTimer;
  bool _starting = false;
  bool _refreshingAsync = false;
  bool _everStarted = false;
  bool _nativeConfirmedAvailable = false;
  bool _disposed = false;
  final Map<String, TsnetLocalProxyHandle> _activeProxies = {};

  TsnetNodeStatus get status => _status;
  bool get isNativeAvailable {
    final current = _backend;
    if (current is NativeTsnetBridge) {
      return _nativeConfirmedAvailable || current.isLoaded;
    }
    return current.isNativeAvailable;
  }

  bool get isNativeLoaded {
    final current = _backend;
    if (current is NativeTsnetBridge) {
      return _nativeConfirmedAvailable || current.isLoaded;
    }
    return current.isNativeAvailable;
  }

  bool get isStarting => _starting;
  bool get isOnline => _status.isOnline;

  /// Returns true when the persisted `tsnet_state` directory already contains
  /// saved Tailscale node credentials from a previous authorization.
  Future<bool> hasPersistedState() async {
    try {
      final Directory dir;
      if (stateDirProvider != null) {
        dir = await stateDirProvider!();
      } else {
        final support = await getApplicationSupportDirectory();
        dir = Directory(p.join(support.path, 'tsnet_state'));
      }
      if (!await dir.exists()) return false;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File) {
          final len = await entity.length();
          if (len > 0) return true;
        }
      }
    } catch (_) {}
    return false;
  }

  /// Lazily resumes an already-authorized embedded Tailscale node when
  /// connecting to a Tailscale endpoint (`100.x.y.z` / `*.ts.net`), so mobile
  /// clients paired with a desktop PureCloud bridge reconnect automatically
  /// without ever loading the native library for non-Tailscale users.
  Future<bool> ensureStartedForEndpoint(
    String rawEndpoint, {
    Duration waitOnline = const Duration(seconds: 4),
  }) async {
    final trimmed = rawEndpoint.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty || !isTailscaleHost(uri.host)) {
      return false;
    }
    if (isOnline) return true;
    if (!await hasPersistedState()) return false;

    if (!_status.running && !_starting) {
      await start();
    }
    if (isOnline) return true;

    final deadline = DateTime.now().add(waitOnline);
    while (!_disposed && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (isOnline) return true;
      final snap = await refreshStatusAsync();
      if (snap.isOnline) return true;
      if (!snap.running && !_starting) break;
    }
    return isOnline;
  }

  Future<Directory> _resolveStateDir() async {
    if (stateDirProvider != null) {
      final dir = await stateDirProvider!();
      await dir.create(recursive: true);
      return dir;
    }
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'tsnet_state'));
    await dir.create(recursive: true);
    return dir;
  }

  String _defaultHostname() {
    final platformTag = Platform.isWindows
        ? 'Desktop'
        : (Platform.isAndroid ? 'Android' : Platform.operatingSystem);
    return '$defaultHostnamePrefix-$platformTag';
  }

  /// Starts the embedded userspace Tailscale node.
  /// Pass an optional Tailscale `authKey` for headless zero-click login, or
  /// leave empty to obtain an interactive `status.authUrl` once (persisted on disk).
  Future<TsnetNodeStatus> start({
    String? hostname,
    String authKey = '',
    Duration waitForReady = const Duration(seconds: 4),
  }) async {
    if (_starting) return _status;
    _starting = true;
    notifyListeners();
    try {
      final dir = await _resolveStateDir();
      final name = (hostname != null && hostname.trim().isNotEmpty)
          ? hostname.trim()
          : _defaultHostname();
      final current = _backend;
      if (current is NativeTsnetBridge) {
        final explicitPath = current.explicitLibraryPath;
        final result = await Isolate.run(
          () => _isolateStartNativeTsnet(
            explicitPath,
            dir.path,
            name,
            authKey.trim(),
          ),
        );
        if (_disposed) return _status;
        if (result.available) {
          _nativeConfirmedAvailable = true;
        }
        if (result.res['ok'] != true) {
          _status = TsnetNodeStatus(
            nativeAvailable: result.available,
            running: false,
            backendState: 'Error',
            hostname: name,
            stateDir: dir.path,
            error: '${result.res['error'] ?? '启动内嵌 Tailscale 节点失败'}',
          );
          notifyListeners();
          return _status;
        }
        _everStarted = true;
        _status = result.status ?? _status;
        notifyListeners();
        _ensurePolling();
        if (waitForReady > Duration.zero &&
            _status.running &&
            !_status.isOnline &&
            _status.authUrl.isEmpty &&
            _status.error.isEmpty) {
          final deadline = DateTime.now().add(waitForReady);
          while (!_disposed && DateTime.now().isBefore(deadline)) {
            await Future<void>.delayed(const Duration(milliseconds: 250));
            final snap = await refreshStatusAsync();
            if (snap.isOnline ||
                snap.authUrl.isNotEmpty ||
                snap.error.isNotEmpty ||
                !snap.running) {
              break;
            }
          }
        }
        return _status;
      }

      final res = current.startNode(
        stateDir: dir.path,
        hostname: name,
        authKey: authKey.trim(),
      );
      if (res['ok'] != true) {
        _status = TsnetNodeStatus(
          nativeAvailable: current.isNativeAvailable,
          running: false,
          backendState: 'Error',
          hostname: name,
          stateDir: dir.path,
          error: '${res['error'] ?? '启动内嵌 Tailscale 节点失败'}',
        );
        notifyListeners();
        return _status;
      }
      _everStarted = true;
      refreshStatus();
      _ensurePolling();
      return _status;
    } finally {
      _starting = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// Stops the embedded Tailscale node and clears persisted login credentials
  /// so the user can sign in with a different Tailscale account.
  Future<void> logoutAndReset() async {
    await stop();
    try {
      final dir = await _resolveStateDir();
      if (await dir.exists()) {
        await for (final entity in dir.list(followLinks: false)) {
          try {
            await entity.delete(recursive: true);
          } catch (_) {}
        }
      }
    } catch (_) {}
    _status = const TsnetNodeStatus(
      nativeAvailable: true,
      running: false,
      backendState: 'Stopped',
      userspaceNoVpn: true,
    );
    if (!_disposed) notifyListeners();
  }

  /// Stops the embedded userspace Tailscale node and closes all tunnels.
  Future<void> stop() async {
    _stopPolling();
    _activeProxies.clear();
    final current = _backend;
    if (current is NativeTsnetBridge) {
      if (!_everStarted && !_status.running && !current.isLoaded) {
        _status = const TsnetNodeStatus(
          nativeAvailable: false,
          running: false,
          backendState: 'Stopped',
          userspaceNoVpn: true,
        );
        if (!_disposed) notifyListeners();
        return;
      }
      final explicitPath = current.explicitLibraryPath;
      _status = await Isolate.run(() => _isolateStopNativeTsnet(explicitPath));
      if (!_disposed) notifyListeners();
      return;
    }
    current.stopNode();
    _status = current.getNodeStatus();
    if (!_disposed) notifyListeners();
  }

  TsnetNodeStatus refreshStatus() {
    final current = _backend;
    if (current is NativeTsnetBridge) {
      if (!_everStarted && !_status.running && !current.isLoaded) {
        return _status;
      }
      unawaited(refreshStatusAsync().catchError((Object _) => _status));
      return _status;
    }
    _status = current.getNodeStatus();
    if (!_disposed) notifyListeners();
    return _status;
  }

  /// Non-blocking status refresh (offloads blocking Go FFI status calls to an
  /// isolate and avoids loading the native library when tsnet has never started).
  Future<TsnetNodeStatus> refreshStatusAsync() async {
    final current = _backend;
    if (current is NativeTsnetBridge) {
      if (!_everStarted && !_status.running && !current.isLoaded) {
        return _status;
      }
      if (_refreshingAsync) return _status;
      _refreshingAsync = true;
      try {
        final explicitPath = current.explicitLibraryPath;
        final snap = await Isolate.run(
          () => _isolateGetNativeStatus(explicitPath),
        );
        if (_disposed) return _status;
        if (snap.nativeAvailable) {
          _nativeConfirmedAvailable = true;
        }
        _status = snap;
        notifyListeners();
        return _status;
      } finally {
        _refreshingAsync = false;
      }
    }
    _status = current.getNodeStatus();
    if (!_disposed) notifyListeners();
    return _status;
  }

  /// Desktop host helper: exposes a local HTTP server (`127.0.0.1:<localPort>`)
  /// inside the Tailscale userspace network on `tsPort`.
  bool exposeLocalHttpServer({
    required int tsPort,
    required int localHttpPort,
  }) {
    final res = _backend.startForwardServer(
      tsPort: tsPort,
      localTargetAddr: '127.0.0.1:$localHttpPort',
    );
    refreshStatus();
    return res['ok'] == true;
  }

  void stopExposedServer(int tsPort) {
    _backend.stopForwardServer(tsPort);
    refreshStatus();
  }

  /// Mobile / client helper: opens a local loopback tunnel (`http://127.0.0.1:<port>`)
  /// backed by `tsnet.Server.Dial(remoteTailscaleIp:remotePort)`.
  /// Standard Dart `HttpClient` requests (including HTTP Range 206) flow
  /// directly through userspace WireGuard without touching Android VpnService.
  TsnetLocalProxyHandle? openTunnelToPeer({
    required String tailscaleIp,
    required int remotePort,
  }) {
    final ip = tailscaleIp.trim();
    if (ip.isEmpty || remotePort <= 0) return null;
    final addr = ip.contains(':') ? '[$ip]:$remotePort' : '$ip:$remotePort';
    final cached = _activeProxies[addr];
    if (cached != null) return cached;

    final res = _backend.startLocalProxy(addr);
    if (res['ok'] != true) return null;
    final port = (res['localPort'] as num?)?.toInt() ?? 0;
    final url = '${res['localUrl'] ?? ''}'.trim();
    if (port <= 0 || url.isEmpty) return null;

    final handle = TsnetLocalProxyHandle(
      localPort: port,
      localUrl: url,
      remoteAddr: addr,
    );
    _activeProxies[addr] = handle;
    refreshStatus();
    return handle;
  }

  /// Drops and closes any cached loopback proxy for [rawEndpoint] so subsequent
  /// requests dial a fresh userspace WireGuard tunnel after VPN/network switches.
  void invalidateTunnelForEndpoint(String rawEndpoint) {
    final trimmed = rawEndpoint.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) return;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) return;
    final port = uri.hasPort
        ? uri.port
        : (uri.scheme == 'https' ? 443 : 80);
    final ip = uri.host.trim();
    final addr = ip.contains(':') ? '[$ip]:$port' : '$ip:$port';
    final removed = _activeProxies.remove(addr);
    if (removed != null) {
      try {
        _backend.stopLocalProxy(removed.localPort);
      } catch (_) {}
    }
  }

  /// Resolves a target URL for a remote peer or direct LAN endpoint:
  /// - If `rawEndpoint` points to a Tailscale `100.64.0.0/10` IP or `*.ts.net`
  ///   and native `tsnet` is online, automatically routes it through an
  ///   in-process userspace loopback proxy (bypassing Android VPN conflict).
  /// - Otherwise returns `rawEndpoint` directly (LAN / direct HTTP fallback).
  String resolveEndpointUrl(String rawEndpoint) {
    final trimmed = rawEndpoint.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) return '';
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) return trimmed;

    if (isTailscaleHost(uri.host) && isOnline) {
      final port = uri.hasPort
          ? uri.port
          : (uri.scheme == 'https' ? 443 : 80);
      final tunnel = openTunnelToPeer(tailscaleIp: uri.host, remotePort: port);
      if (tunnel != null) {
        final suffix = uri.path.isEmpty || uri.path == '/' ? '' : uri.path;
        return '${tunnel.localUrl}$suffix';
      }
    }
    return trimmed;
  }

  static bool isTailscaleHost(String host) {
    final lower = host.trim().toLowerCase();
    if (lower.endsWith('.ts.net')) return true;
    final parts = lower.split('.');
    if (parts.length == 4) {
      final a = int.tryParse(parts[0]);
      final b = int.tryParse(parts[1]);
      if (a == 100 && b != null && b >= 64 && b <= 127) {
        return true;
      }
    }
    return false;
  }

  TsnetDialProbe probePeer({
    required String tailscaleIp,
    required int remotePort,
    int timeoutMs = 4500,
  }) {
    final ip = tailscaleIp.trim();
    final addr = ip.contains(':') ? '[$ip]:$remotePort' : '$ip:$remotePort';
    return _backend.dialCheck(addr, timeoutMs: timeoutMs);
  }

  void _ensurePolling() {
    _pollTimer ??= Timer.periodic(const Duration(seconds: 3), (_) {
      unawaited(
        refreshStatusAsync()
            .then((snap) {
              if (!snap.running) {
                _stopPolling();
              }
            })
            .catchError((Object _) {}),
      );
    });
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _stopPolling();
    super.dispose();
  }
}
