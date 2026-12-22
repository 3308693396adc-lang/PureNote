import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:recording/sync/tsnet_ffi.dart';
import 'package:recording/sync/tsnet_models.dart';
import 'package:recording/sync/tsnet_service.dart';

class _FakeTsnetBackend implements TsnetBridgeBackend {
  bool running = false;
  String hostname = '';
  String stateDir = '';
  final Map<int, String> forwards = {};
  final Map<String, int> proxies = {};
  int _nextProxyPort = 45001;

  @override
  bool get isNativeAvailable => true;

  @override
  String get loadError => '';

  @override
  Map<String, dynamic> getVersion() => {
    'ok': true,
    'bridgeVersion': 'test-mock',
    'userspaceNoVpn': true,
  };

  @override
  Map<String, dynamic> startNode({
    required String stateDir,
    required String hostname,
    String authKey = '',
  }) {
    this.stateDir = stateDir;
    this.hostname = hostname;
    running = true;
    return {'ok': true, 'hostname': hostname};
  }

  @override
  Map<String, dynamic> stopNode() {
    running = false;
    forwards.clear();
    proxies.clear();
    return {'ok': true, 'stopped': true};
  }

  @override
  TsnetNodeStatus getNodeStatus() => TsnetNodeStatus(
    nativeAvailable: true,
    running: running,
    backendState: running ? 'Running' : 'Stopped',
    hostname: hostname,
    stateDir: stateDir,
    tailscaleIps: running ? const ['100.88.1.10'] : const [],
    peers: running
        ? const [
            TsnetPeer(
              id: 'peer-1',
              hostname: 'PureRead-Desktop',
              dnsName: 'pureread-desktop.tail.ts.net',
              tailscaleIps: ['100.88.1.2'],
              online: true,
              os: 'windows',
              isPureRead: true,
              isRecording: false,
            ),
            TsnetPeer(
              id: 'peer-2',
              hostname: 'Recording-PC',
              dnsName: 'recording-pc.tail.ts.net',
              tailscaleIps: ['100.88.1.3'],
              online: true,
              os: 'windows',
              isPureRead: false,
              isRecording: true,
            ),
          ]
        : const [],
    activeForwards: forwards.keys.toList(),
    activeProxies: proxies.values.toList(),
    userspaceNoVpn: true,
  );

  @override
  Map<String, dynamic> startForwardServer({
    required int tsPort,
    required String localTargetAddr,
  }) {
    forwards[tsPort] = localTargetAddr;
    return {'ok': true, 'tsPort': tsPort, 'localTarget': localTargetAddr};
  }

  @override
  Map<String, dynamic> stopForwardServer(int tsPort) {
    forwards.remove(tsPort);
    return {'ok': true};
  }

  @override
  Map<String, dynamic> startLocalProxy(String remoteTailscaleAddr) {
    final port = proxies.putIfAbsent(remoteTailscaleAddr, () => _nextProxyPort++);
    return {
      'ok': true,
      'localPort': port,
      'localUrl': 'http://127.0.0.1:$port',
      'remoteAddr': remoteTailscaleAddr,
    };
  }

  @override
  Map<String, dynamic> stopLocalProxy(int localPort) {
    proxies.removeWhere((_, v) => v == localPort);
    return {'ok': true};
  }

  @override
  TsnetDialProbe dialCheck(String remoteTailscaleAddr, {int timeoutMs = 5000}) {
    return const TsnetDialProbe(reachable: true, rttMs: 12);
  }
}

void main() {
  test('TsnetService routes 100.x and .ts.net via userspace loopback and falls back cleanly on LAN', () async {
    final tmp = await Directory.systemTemp.createTemp('tsnet_svc_test_');
    addTearDown(() => tmp.delete(recursive: true));
    final backend = _FakeTsnetBackend();
    final svc = TsnetService(
      backend: backend,
      stateDirProvider: () async => tmp,
      defaultHostnamePrefix: 'Recording',
    );
    addTearDown(svc.dispose);

    expect(TsnetService.isTailscaleHost('100.64.0.1'), isTrue);
    expect(TsnetService.isTailscaleHost('100.127.255.254'), isTrue);
    expect(TsnetService.isTailscaleHost('pureread-pc.tailnet.ts.net'), isTrue);
    expect(TsnetService.isTailscaleHost('192.168.1.20'), isFalse);
    expect(TsnetService.isTailscaleHost('127.0.0.1'), isFalse);

    final status = await svc.start(hostname: 'Recording-Android');
    expect(status.isOnline, isTrue);
    expect(status.userspaceNoVpn, isTrue);
    expect(status.onlinePureReadPeers.length, 1);
    expect(status.onlineRecordingPeers.length, 1);

    final routed = svc.resolveEndpointUrl('http://100.88.1.3:5245/v1/health');
    expect(routed, 'http://127.0.0.1:45001/v1/health');
    // Reuses existing proxy for same peer
    final routedAgain = svc.resolveEndpointUrl('http://100.88.1.3:5245/v1/fs/list');
    expect(routedAgain, 'http://127.0.0.1:45001/v1/fs/list');
    // Direct LAN address bypasses tsnet proxy cleanly
    expect(
      svc.resolveEndpointUrl('http://192.168.1.50:5245'),
      'http://192.168.1.50:5245',
    );

    expect(svc.exposeLocalHttpServer(tsPort: 8421, localHttpPort: 5245), isTrue);
    expect(backend.forwards[8421], '127.0.0.1:5245');

    await svc.stop();
    expect(svc.isOnline, isFalse);
  });

  test('Native Windows tsnet_bridge.dll loads via dart:ffi and reports userspaceNoVpn=true', () {
    if (!Platform.isWindows) return;
    final dllPath = p.normalize(
      p.join(
        Directory.current.path,
        '..',
        'native',
        'tsnet_bridge',
        'prebuilt',
        'windows-x64',
        'tsnet_bridge.dll',
      ),
    );
    expect(File(dllPath).existsSync(), isTrue, reason: 'Expected prebuilt DLL at $dllPath');
    final bridge = NativeTsnetBridge(explicitLibraryPath: dllPath);
    expect(bridge.isNativeAvailable, isTrue, reason: bridge.loadError);
    final ver = bridge.getVersion();
    expect(ver['ok'], isTrue);
    expect(ver['userspaceNoVpn'], isTrue);
    final st = bridge.getNodeStatus();
    expect(st.nativeAvailable, isTrue);
    expect(st.running, isFalse);
    expect(st.userspaceNoVpn, isTrue);
  });
}
