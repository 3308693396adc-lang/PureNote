import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/cloud/cloudglass_bridge.dart';
import 'package:recording/cloud/cloudglass_vault_sync.dart';
import 'package:recording/cloud/purecloud_realtime_sync.dart';
import 'package:recording/cloud/purenote_mirror_service.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/sync/tsnet_ffi.dart';
import 'package:recording/sync/tsnet_models.dart';
import 'package:recording/sync/tsnet_service.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _MemSettings extends AppSettings {
  _MemSettings(String path) : super(vaultPath: path, language: 'zh');

  @override
  Future<void> save() async {}
}

class _MemSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String? next) async {}
}

class _FastLibrary extends LibraryController {
  _FastLibrary(super.repo) {
    loading = false;
  }

  @override
  Future<void> refresh() async {
    notifyListeners();
  }
}

class _MockTsnetBackend implements TsnetBridgeBackend {
  _MockTsnetBackend({required this.proxyTargetPort, this.online = true});

  final int proxyTargetPort;
  bool online;
  final List<String> proxiedAddrs = [];

  @override
  bool get isNativeAvailable => true;

  @override
  String get loadError => '';

  @override
  Map<String, dynamic> getVersion() => {'ok': true, 'version': 'mock-1.0'};

  @override
  Map<String, dynamic> startNode({
    required String stateDir,
    required String hostname,
    String authKey = '',
  }) {
    online = true;
    return {'ok': true};
  }

  @override
  Map<String, dynamic> stopNode() {
    online = false;
    return {'ok': true};
  }

  @override
  TsnetNodeStatus getNodeStatus() => TsnetNodeStatus(
    nativeAvailable: true,
    running: online,
    backendState: online ? 'Running' : 'Stopped',
    hostname: 'PureNote-Android',
    loginName: online ? 'demo@example.com' : '',
    tailscaleIps: online ? const ['100.64.0.22'] : const [],
    peers: online
        ? const [
            TsnetPeer(
              id: 'p-1',
              hostname: 'nas-box',
              dnsName: 'nas-box.tail.ts.net',
              tailscaleIps: ['100.64.0.10'],
              online: true,
              os: 'linux',
              isPureRead: false,
              isRecording: false,
            ),
            TsnetPeer(
              id: 'p-2',
              hostname: 'purecloud-desktop',
              dnsName: 'purecloud-desktop.tail.ts.net',
              tailscaleIps: ['100.64.0.88'],
              online: true,
              os: 'windows',
              isPureRead: false,
              isRecording: false,
            ),
          ]
        : const [],
  );

  @override
  Map<String, dynamic> startForwardServer({
    required int tsPort,
    required String localTargetAddr,
  }) => {'ok': true};

  @override
  Map<String, dynamic> stopForwardServer(int tsPort) => {'ok': true};

  @override
  Map<String, dynamic> startLocalProxy(String remoteTailscaleAddr) {
    proxiedAddrs.add(remoteTailscaleAddr);
    if (remoteTailscaleAddr.startsWith('100.64.0.88:')) {
      return {
        'ok': true,
        'localPort': proxyTargetPort,
        'localUrl': 'http://127.0.0.1:$proxyTargetPort',
      };
    }
    return {'ok': false, 'error': 'peer unreachable'};
  }

  @override
  Map<String, dynamic> stopLocalProxy(int localPort) => {'ok': true};

  @override
  TsnetDialProbe dialCheck(String remoteTailscaleAddr, {int timeoutMs = 5000}) =>
      TsnetDialProbe(
        reachable: remoteTailscaleAddr.startsWith('100.64.0.88:'),
        rttMs: 12,
      );
}

/// Real loopback HTTP mock simulating PureCloud `:5245` behind Tailscale WhoIs trusted relay
/// (no `bridge_token` required when reached over trusted tailnet, supports `/v1/sync/select-root`
/// and full folder browsing `/v1/fs/list`).
class _MockTailscalePureCloudServer {
  late HttpServer _server;
  String boundPureNoteRoot = '/aliyun/Pure Series/PureNote';
  int revision = 1;
  final Map<String, List<int>> files = {};
  final Set<String> dirs = {
    '/aliyun',
    '/aliyun/Pure Series',
    '/aliyun/Pure Series/PureNote',
    '/quark',
    '/quark/MyVault',
    '/quark/MyVault/Study',
    '/gdrive',
  };
  final List<String> requestLog = [];

  int get port => _server.port;
  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> close() async {
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    requestLog.add('${req.method} $path');

    if (req.method == 'GET' && path == '/v1/health') {
      _json(req, 200, {
        'ok': true,
        'service': 'PureCloud Sync Hub',
        'engine_state': 'running',
        'google_drive_reachable': true,
        'revisions': {'pureview': 1, 'pureread': 1, 'purenote': revision},
        'bound_roots': {
          'sync_root': '/aliyun/Pure Series',
          'purenote_root': boundPureNoteRoot,
          'notes_root': boundPureNoteRoot,
          'media_root': '/aliyun/Pure Series/PureView',
        },
        'drives': [
          {
            'mount_path': '/aliyun',
            'driver': 'AliyundriveOpen',
            'kind': 'aliyun',
            'remark': '阿里云盘 · 资源库',
            'status': 'work',
            'disabled': false,
          },
          {
            'mount_path': '/quark',
            'driver': 'Quark',
            'kind': 'quark',
            'remark': '夸克网盘 · 陌雪',
            'status': 'work',
            'disabled': false,
          },
        ],
        'auth_warnings': <dynamic>[],
      });
      return;
    }

    if (req.method == 'POST' && path == '/v1/sync/select-root') {
      final raw = await utf8.decoder.bind(req).join();
      final body = jsonDecode(raw) as Map<String, dynamic>;
      final nextRoot = '${body['purenote_root'] ?? ''}'.trim();
      if (nextRoot.startsWith('/local') || nextRoot.split('/').where((s) => s.isNotEmpty).length < 2) {
        _json(req, 400, {'ok': false, 'error': '非法同步目录'});
        return;
      }
      boundPureNoteRoot = nextRoot;
      dirs.add(nextRoot);
      _json(req, 200, {'ok': true, 'purenote_root': boundPureNoteRoot});
      return;
    }

    if (req.method == 'GET' && path == '/v1/fs/list') {
      final target = CloudGlassBridgeClient.normalizeCloudPath(
        req.uri.queryParameters['path'] ?? '/',
      );
      final prefix = target == '/' ? '/' : '$target/';
      final children = <Map<String, dynamic>>[];
      final seen = <String>{};
      for (final d in dirs) {
        if (d == target || !d.startsWith(prefix)) continue;
        final rest = d.substring(prefix.length);
        if (rest.isEmpty || rest.contains('/')) continue;
        if (seen.add('d:$rest')) {
          children.add({
            'name': rest,
            'full_path': d,
            'size': 0,
            'is_dir': true,
            'modified': '2026-12-15T08:00:00Z',
          });
        }
      }
      for (final entry in files.entries) {
        if (!entry.key.startsWith(prefix)) continue;
        final rest = entry.key.substring(prefix.length);
        if (rest.isEmpty || rest.contains('/')) continue;
        if (seen.add('f:$rest')) {
          children.add({
            'name': rest,
            'full_path': entry.key,
            'size': entry.value.length,
            'is_dir': false,
            'modified': '2026-12-15T08:00:00Z',
          });
        }
      }
      _json(req, 200, {'ok': true, 'path': target, 'items': children});
      return;
    }

    if (req.method == 'POST' && path == '/v1/fs/mkdir') {
      final raw = await utf8.decoder.bind(req).join();
      final body = jsonDecode(raw) as Map<String, dynamic>;
      final target = CloudGlassBridgeClient.normalizeCloudPath(
        '${body['path'] ?? ''}',
      );
      final parts = target.split('/').where((s) => s.isNotEmpty).toList();
      var acc = '';
      for (final part in parts) {
        acc = '$acc/$part';
        dirs.add(acc);
      }
      _json(req, 200, {'ok': true, 'path': target});
      return;
    }

    if ((req.method == 'PUT' && path == '/v1/fs/file') ||
        (req.method == 'POST' && path == '/v1/fs/upload')) {
      final target = CloudGlassBridgeClient.normalizeCloudPath(
        req.uri.queryParameters['path'] ?? '',
      );
      if (!(target == boundPureNoteRoot ||
          target.startsWith('$boundPureNoteRoot/') ||
          target.contains('/Pure Series/'))) {
        _json(req, 403, {'ok': false, 'error': '路径越界拒绝访问'});
        return;
      }
      final bytes = <int>[];
      await for (final chunk in req) {
        bytes.addAll(chunk);
      }
      files[target] = bytes;
      revision++;
      _json(req, 200, {'ok': true, 'path': target, 'size': bytes.length});
      return;
    }

    if (req.method == 'GET' && path == '/v1/fs/file') {
      final target = CloudGlassBridgeClient.normalizeCloudPath(
        req.uri.queryParameters['path'] ?? '',
      );
      final data = files[target];
      if (data == null) {
        _json(req, 404, {'ok': false, 'error': 'not found'});
        return;
      }
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType.binary;
      req.response.contentLength = data.length;
      req.response.add(data);
      await req.response.close();
      return;
    }

    if (req.method == 'POST' && path == '/v1/fs/move') {
      final raw = await utf8.decoder.bind(req).join();
      final body = jsonDecode(raw) as Map<String, dynamic>;
      final src = CloudGlassBridgeClient.normalizeCloudPath(
        '${body['src'] ?? body['from'] ?? ''}',
      );
      final dst = CloudGlassBridgeClient.normalizeCloudPath(
        '${body['dst'] ?? body['to'] ?? ''}',
      );
      final data = files.remove(src);
      if (data == null) {
        _json(req, 404, {'ok': false, 'error': 'src not found'});
        return;
      }
      files[dst] = data;
      revision++;
      _json(req, 200, {'ok': true, 'src': src, 'dst': dst});
      return;
    }

    if (req.method == 'POST' && path == '/v1/sync/notify') {
      revision++;
      _json(req, 200, {'ok': true, 'app': 'purenote', 'revision': revision});
      return;
    }

    _json(req, 404, {'ok': false, 'error': 'unknown route $path'});
  }

  void _json(HttpRequest req, int status, Map<String, dynamic> data) {
    final encoded = utf8.encode(jsonEncode(data));
    req.response.statusCode = status;
    req.response.headers.contentType = ContentType.json;
    req.response.contentLength = encoded.length;
    req.response.add(encoded);
    unawaited(req.response.close());
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PS-BUG-002: PureNote three-step Tailscale sync, TUN filter & folder picker', () {
    test('filters 172.19.0.1 TUN virtual IP and produces readable Chinese errors instead of raw SocketException', () {
      expect(CloudGlassBridgeClient.isLikelyTunVirtualHost('http://172.19.0.1:5245'), isTrue);
      expect(CloudGlassBridgeClient.isLikelyTunVirtualHost('172.19.0.2'), isTrue);
      expect(CloudGlassBridgeClient.isLikelyTunVirtualHost('198.18.0.1'), isTrue);
      expect(CloudGlassBridgeClient.isLikelyTunVirtualHost('http://192.168.1.50:5245'), isFalse);
      expect(CloudGlassBridgeClient.isLikelyTunVirtualHost('http://100.64.0.88:5245'), isFalse);

      final formatted = CloudGlassBridgeClient.formatReadableBridgeError(
        const SocketException(
          'Connection refused',
          osError: OSError('Connection refused', 111),
          address: null,
          port: 41908,
        ),
        zh: true,
      );
      expect(formatted, isNot(contains('SocketException')));
      expect(formatted, isNot(contains('errno = 111')));
      expect(formatted, contains('Tailscale'));

      final tunFormatted = CloudGlassBridgeClient.formatReadableBridgeError(
        'SocketException: Connection refused (OS Error: Connection refused, errno = 111), address = 172.19.0.1, port = 41908',
        zh: true,
      );
      expect(tunFormatted, isNot(contains('SocketException')));
      expect(tunFormatted, contains('虚拟网卡'));
    });

    test('Step 1+2+3 E2E over loopback HTTP: auto-discovers PureCloud via Tailscale, heals 172.19.0.1, selects custom folder, and syncs notes', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      final server = _MockTailscalePureCloudServer();
      await server.start();
      addTearDown(server.close);

      final vaultDir = await Directory.systemTemp.createTemp('ps002-vault-');
      final tsStateDir = await Directory.systemTemp.createTemp('ps002-tsnet-');
      addTearDown(() async {
        for (final d in [vaultDir, tsStateDir]) {
          if (d.existsSync()) await d.delete(recursive: true);
        }
      });

      final fs = DirectoryVaultFs(vaultDir);
      final repo = VaultRepository(fs);
      await repo.init();
      await repo.createNotebook('随笔');
      await repo.createNote('随笔', title: '三步同步测试笔记');
      final library = _FastLibrary(repo);
      addTearDown(library.dispose);

      final settings = _MemSettings(vaultDir.path)
        ..pureNoteSyncMode = 'purecloud'
        ..pureCloudRealtimeSync = true;

      final mockBackend = _MockTsnetBackend(proxyTargetPort: server.port);
      final tsnet = TsnetService(
        backend: mockBackend,
        stateDirProvider: () async => tsStateDir,
      );
      addTearDown(tsnet.dispose);
      expect(tsnet.isOnline, isTrue);

      CloudGlassBridgeConfig? persisted;
      // Simulate broken legacy config pointing to TUN 172.19.0.1:5245 with no valid token!
      persisted = const CloudGlassBridgeConfig(
        baseUrl: 'http://172.19.0.1:5245',
        lanEndpoint: 'http://172.19.0.1:5245',
        vaultSyncRoot: '/gdrive/Pure Series/PureNote',
        useCompanionV1: true,
      );

      final sync = PureCloudRealtimeSyncService(
        libraryProvider: () => library,
        settings: settings,
        tsnetService: tsnet,
        configLoader: () async => persisted,
        pairingSaver: (cfg) async => persisted = cfg,
      );
      addTearDown(sync.dispose);

      // Step 1: Probe automatically skips 172.19.0.1 and discovers purecloud-desktop via Tailscale (no bridge_token needed!)
      final probed = await sync.probeConnection();
      expect(probed, isNotNull);
      expect(probed!.reachable, isTrue);
      expect(sync.discoveredPeerHostname, 'purecloud-desktop');
      expect(persisted!.baseUrl, 'http://100.64.0.88:5245');
      expect(persisted!.lanEndpoint, isEmpty);
      expect(mockBackend.proxiedAddrs, contains('100.64.0.88:5245'));
      expect(server.requestLog, contains('GET /v1/health'));

      // Step 2: Browse folders inside PureCloud /quark drive and pick custom folder /quark/MyVault/Study
      final quarkEntries = await sync.listPureCloudFolders('/quark');
      expect(quarkEntries.map((e) => e.fullPath), contains('/quark/MyVault'));
      final subEntries = await sync.listPureCloudFolders('/quark/MyVault');
      expect(subEntries.map((e) => e.fullPath), contains('/quark/MyVault/Study'));

      await sync.updateSyncRoot('/quark/MyVault/Study');
      expect(server.requestLog, contains('POST /v1/sync/select-root'));
      expect(server.boundPureNoteRoot, '/quark/MyVault/Study');
      expect(sync.syncRoot, '/quark/MyVault/Study');

      // Step 3: Click Sync -> uploads notes and manifest into the chosen custom folder
      final report = await sync.syncNow(silent: false);
      expect(report, isNotNull);
      expect(report!.uploaded, greaterThanOrEqualTo(1));
      expect(
        server.files.containsKey(
          '/quark/MyVault/Study/${CloudGlassVaultSync.manifestFileName}',
        ),
        isTrue,
      );
      expect(sync.lastError, isNull);
      expect(sync.lastSyncedAt, isNotNull);
    });

    testWidgets(
      'SettingsPage drive menu fits 320x680 at 1.4x (zh & en)',
      (tester) async {
        late Directory vaultDir;
        late Directory supportDir;
        late Directory tsStateDir;
        late VaultRepository repo;
        late _FastLibrary library;
        late VaultServer server;
        late _MemSettings settings;
        late _MemSecrets secrets;
        late PureNoteMirrorService mirror;
        late TsnetService tsnet;
        late AppHost host;

        await tester.runAsync(() async {
          vaultDir = await Directory.systemTemp.createTemp('ps002-ui-v-');
          supportDir = await Directory.systemTemp.createTemp('ps002-ui-s-');
          tsStateDir = await Directory.systemTemp.createTemp('ps002-ui-t-');
          final fs = DirectoryVaultFs(vaultDir);
          repo = VaultRepository(fs);
          await repo.init();
          library = _FastLibrary(repo);
          server = VaultServer(fs);
          settings = _MemSettings(vaultDir.path);
          secrets = _MemSecrets();
          mirror = PureNoteMirrorService(
            repoProvider: () => repo,
            settings: settings,
            supportDirProvider: () async => supportDir,
            bridgeConfigLoader: () async => null,
            useDpapiOverride: false,
          );
          tsnet = TsnetService(
            backend: _MockTsnetBackend(proxyTargetPort: 5245, online: false),
            stateDirProvider: () async => tsStateDir,
          );
          host = AppHost(
            library: library,
            settings: settings,
            server: server,
            secrets: secrets,
            cloudMirror: mirror,
            tsnet: tsnet,
            openAi: () {},
            themeMode: ThemeMode.light,
            setThemeMode: (_) {},
            onSettingsChanged: () async {},
          );
        });
        addTearDown(() async {
          host.dispose();
          mirror.dispose();
          tsnet.dispose();
          server.stop();
          library.dispose();
          await tester.runAsync(() async {
            for (final d in [vaultDir, supportDir, tsStateDir]) {
              if (d.existsSync()) await d.delete(recursive: true);
            }
          });
        });

        for (final locale in const [Locale('zh', 'CN'), Locale('en')]) {
          tester.view.devicePixelRatio = 1.0;
          tester.view.physicalSize = const Size(320, 680);
          await tester.binding.setSurfaceSize(const Size(320, 680));

          await tester.pumpWidget(
            MaterialApp(
              locale: locale,
              supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              theme: recordingTheme(Brightness.light, accent: settings.accent),
              builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx).copyWith(
                  textScaler: const TextScaler.linear(1.4),
                ),
                child: child!,
              ),
              home: SettingsPage(host: host, mobileCloudControlsOverride: true),
            ),
          );
          await tester.pumpAndSettle();

          final selector = find.byKey(const ValueKey('drive-selector'));
          await tester.scrollUntilVisible(selector,120,scrollable:find.byType(Scrollable).first);
          await tester.pumpAndSettle();
          expect(selector,findsOneWidget);
          expect(find.textContaining('PureCloud'),findsNothing);
          await tester.tap(selector);
          await tester.pumpAndSettle();
          for (final provider in ['quark','aliyun','google_drive','webdav']) {
            expect(find.byKey(ValueKey('sync-mode-$provider')),findsOneWidget);
          }
          expect(find.byKey(const ValueKey('sync-mode-purecloud')), findsNothing);
          await tester.tap(find.text('WebDAV').last);
          await tester.pumpAndSettle();
          expect(find.text('/Pure Note'), findsOneWidget);
          expect(find.byKey(const ValueKey('direct-cloud-login-btn')),findsOneWidget);

          // Zero rigid Divider lines
          expect(find.byType(Divider), findsNothing);
          // Zero overflow / layout exceptions
          expect(tester.takeException(), isNull);

          // English locale must not leak untranslated Chinese step labels
          if (locale.languageCode == 'en') {
            expect(find.textContaining('选择 PureCloud'), findsNothing);
            expect(find.textContaining('内置 Tailscale'), findsNothing);
          }

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        }

        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        await tester.binding.setSurfaceSize(null);
      },
    );
  });
}
