import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/cloud/cloudglass_bridge.dart';
import 'package:recording/cloud/cloudglass_vault_sync.dart';
import 'package:recording/cloud/purecloud_realtime_sync.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/sync/tsnet_ffi.dart';
import 'package:recording/sync/tsnet_models.dart';
import 'package:recording/sync/tsnet_service.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/ui/home_page.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/library_tree.dart';
import 'package:recording/vault/vault_repository.dart';

class _MemSettings extends AppSettings {
  _MemSettings(String vaultPath) : super(vaultPath: vaultPath, language: 'zh');

  @override
  Future<void> save() async {}
}

class _MemSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String? next) async {}
}

class _MockPureCloudServer {
  HttpServer? _server;
  final Map<String, Uint8List> files = {};
  final Set<String> dirs = {'/gdrive-2', '/gdrive-2/Pure Series'};
  int purenoteRevision = 1;
  String boundPureNoteRoot = '/gdrive-2/Pure Series/PureNote';
  Completer<void>? holdFirstPutGate;
  bool holdPutTriggered = false;
  bool stallNextReadStream = false;

  String get baseUrl => 'http://127.0.0.1:${_server!.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle);
  }

  Future<void> close() async {
    await _server?.close(force: true);
  }

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    final q = req.uri.queryParameters;

    if (req.method == 'GET' && path == '/v1/health') {
      _json(req, 200, {
        'ok': true,
        'google_drive_reachable': true,
        'standby_drives': const <String>[],
        'revisions': {'purenote': purenoteRevision},
        'bound_roots': {
          'sync_root': '/gdrive-2/Pure Series',
          'purenote_root': boundPureNoteRoot,
        },
        'drives': [
          {
            'mount_path': '/gdrive-2',
            'kind': 'gdrive',
            'status': 'work',
            'disabled': false,
          },
        ],
      });
      return;
    }

    if (req.method == 'POST' && path == '/v1/fs/mkdir') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      dirs.add(CloudGlassBridgeClient.normalizeCloudPath('${body['path'] ?? ''}'));
      _json(req, 200, {'ok': true});
      return;
    }

    if (req.method == 'GET' && path == '/v1/fs/list') {
      _json(req, 200, {'ok': true, 'items': const <Object>[]});
      return;
    }

    if (req.method == 'GET' && path == '/v1/fs/file') {
      final cloudPath = CloudGlassBridgeClient.normalizeCloudPath(q['path'] ?? '');
      if (stallNextReadStream) {
        stallNextReadStream = false;
        req.response.statusCode = 200;
        req.response.bufferOutput = false;
        req.response.add(utf8.encode('{"partial":'));
        await req.response.flush();
        // Intentionally never close the stream to simulate stalled mobile/DERP socket.
        return;
      }
      final data = files[cloudPath];
      if (data == null) {
        _json(req, 404, {'ok': false, 'error': 'not found'});
        return;
      }
      req.response
        ..statusCode = 200
        ..contentLength = data.length
        ..add(data);
      await req.response.close();
      return;
    }

    if (req.method == 'PUT' && path == '/v1/fs/file') {
      final cloudPath = CloudGlassBridgeClient.normalizeCloudPath(q['path'] ?? '');
      final builder = BytesBuilder(copy: false);
      await for (final chunk in req) {
        builder.add(chunk);
      }
      if (holdFirstPutGate != null &&
          !holdPutTriggered &&
          cloudPath.endsWith(CloudGlassVaultSync.manifestFileName)) {
        holdPutTriggered = true;
        await holdFirstPutGate!.future;
      }
      files[cloudPath] = builder.takeBytes();
      purenoteRevision++;
      _json(req, 200, {'ok': true, 'revision': purenoteRevision});
      return;
    }

    if (req.method == 'POST' && path == '/v1/sync/notify') {
      await utf8.decoder.bind(req).join();
      purenoteRevision++;
      _json(req, 200, {'ok': true, 'revision': purenoteRevision});
      return;
    }

    _json(req, 404, {'ok': false});
  }

  void _json(HttpRequest req, int status, Map<String, dynamic> body) {
    final bytes = utf8.encode(jsonEncode(body));
    req.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..contentLength = bytes.length
      ..add(bytes)
      ..close();
  }
}

class _FakeTsnetBackend implements TsnetBridgeBackend {
  _FakeTsnetBackend(this.localPortsSequence);

  final List<int> localPortsSequence;
  int startProxyCalls = 0;
  final List<int> stoppedPorts = [];

  @override
  bool get isNativeAvailable => true;

  @override
  String get loadError => '';

  @override
  Map<String, dynamic> getVersion() => {'ok': true, 'version': 'test'};

  @override
  Map<String, dynamic> startNode({
    required String stateDir,
    required String hostname,
    String authKey = '',
  }) => {'ok': true};

  @override
  Map<String, dynamic> stopNode() => {'ok': true};

  @override
  TsnetNodeStatus getNodeStatus() => const TsnetNodeStatus(
        nativeAvailable: true,
        running: true,
        backendState: 'Running',
        tailscaleIps: ['100.64.0.10'],
        userspaceNoVpn: true,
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
    final idx = startProxyCalls < localPortsSequence.length
        ? startProxyCalls
        : localPortsSequence.length - 1;
    startProxyCalls++;
    final port = localPortsSequence[idx];
    return {
      'ok': true,
      'localPort': port,
      'localUrl': 'http://127.0.0.1:$port',
    };
  }

  @override
  Map<String, dynamic> stopLocalProxy(int localPort) {
    stoppedPorts.add(localPort);
    return {'ok': true};
  }

  @override
  TsnetDialProbe dialCheck(String remoteTailscaleAddr, {int timeoutMs = 5000}) =>
      const TsnetDialProbe(reachable: true, rttMs: 12);
}

void main() {
  setUp(() {
    HttpOverrides.global = null;
  });

  group('PN-BUG-013: Note creation external change resilience', () {
    test('createNote and createNotebook auto-reload external hierarchy changes without orphan files', () async {
      final dir = await Directory.systemTemp.createTemp('pn_bug_013_create_');
      addTearDown(() => dir.delete(recursive: true));

      final fs = DirectoryVaultFs(dir);
      final repo = VaultRepository(fs);
      await repo.init();
      await repo.createNotebook('大三上');
      await repo.createNotebook('专科护理学', parent: '大三上');

      // Simulate background sync updating `.recording/hierarchy.json` on disk
      // while VaultRepository already finished init() with an older _revision.
      final raw = jsonDecode(await fs.readString(LibraryTree.path)) as Map<String, dynamic>;
      final nodes = Map<String, dynamic>.from(raw['nodes'] as Map);
      nodes['远程同步书本'] = 'remote-book-id-123';
      raw['nodes'] = nodes;
      await fs.writeStringAtomic(LibraryTree.path, jsonEncode(raw));

      // Before fix: throws StateError("Books were changed externally. Reload and retry.")
      // and leaves behind an orphaned `.md` file.
      final created = await repo.createNote('大三上/专科护理学', title: '护理要点');
      expect(await fs.exists(created.relativePath), isTrue);
      expect(repo.tree.nodes['远程同步书本'], 'remote-book-id-123');
      expect(repo.tree.nodes[created.relativePath], created.id);

      // Subsequent mutation also works cleanly without dirty tree corruption.
      final subBook = await repo.createNotebook('第二章', parent: '大三上/专科护理学');
      expect(await fs.exists(subBook.name), isTrue);
    });
  });

  group('PN-BUG-013: Anti-resurrection tombstones, /gdrive-2 root & lastSyncedAt refresh', () {
    test('CloudGlassStatus.isGoogleDriveSyncRoot recognizes numbered /gdrive-2 mounts', () {
      expect(
        CloudGlassStatus.isGoogleDriveSyncRoot('/gdrive-2/Pure Series/PureNote'),
        isTrue,
      );
      expect(
        CloudGlassStatus.isGoogleDriveSyncRoot('/gdrive-3/Pure Series/PureNote'),
        isTrue,
      );
      expect(
        CloudGlassStatus.isGoogleDriveSyncRoot('/gdrive2/Pure Series/PureNote'),
        isTrue,
      );
    });

    test('deleted note and book never resurrect even when local sync baseline was stale/missing from 2026-12-08', () async {
      final server = _MockPureCloudServer();
      await server.start();
      addTearDown(() => server.close());

      final dir = await Directory.systemTemp.createTemp('pn_bug_013_del_');
      addTearDown(() => dir.delete(recursive: true));

      final fs = DirectoryVaultFs(dir);
      final repo = VaultRepository(fs);
      await repo.init();
      await repo.createNotebook('杂事');
      final keepNote = await repo.createNote('杂事', title: '保留笔记');
      final doomedNote = await repo.createNote('杂事', title: '要删除的笔记');
      await repo.createNotebook('要删除的书本');
      final doomedBookNote = await repo.createNote('要删除的书本', title: '书内笔记');

      final client = CloudGlassBridgeClient(
        config: CloudGlassBridgeConfig(
          baseUrl: server.baseUrl,
          token: 'tok',
          vaultSyncRoot: server.boundPureNoteRoot,
          useCompanionV1: true,
        ),
      );
      addTearDown(client.close);

      // Step 1: initial sync uploads everything to /gdrive-2/Pure Series/PureNote
      final syncer = CloudGlassVaultSync(fs: fs, client: client);
      final firstReport = await syncer.sync();
      expect(firstReport.totalFiles, greaterThanOrEqualTo(3));

      // Step 2: simulate stuck 2026-12-08 local baseline state (missing doomedNote
      // and doomedBookNote in baseline, exactly as happens when earlier manifest commits failed).
      await fs.writeStringAtomic(
        CloudGlassVaultSync.localBaseStatePath,
        jsonEncode({
          'version': 1,
          'revision': 0,
          'notesRoot': '/gdrive-2/Pure Series/PureNote',
          'lastSyncedAt': '2026-12-08T02:00:00.000Z',
          'dirs': <String>[],
          'files': <String, String>{},
        }),
      );

      // Step 3: user deletes doomedNote and doomedBook locally through VaultRepository
      await repo.trashEntry(doomedNote.relativePath);
      await repo.trashNotebook('要删除的书本');
      expect(await fs.exists(doomedNote.relativePath), isFalse);
      expect(await fs.exists(doomedBookNote.relativePath), isFalse);
      expect(await fs.exists('要删除的书本'), isFalse);

      // Step 4: sync again -> deleted note & book MUST NOT resurrect, AND lastSyncedAt updates!
      final secondReport = await syncer.sync();
      expect(secondReport.downloaded, 0);
      expect(await fs.exists(doomedNote.relativePath), isFalse);
      expect(await fs.exists(doomedBookNote.relativePath), isFalse);
      expect(await fs.exists('要删除的书本'), isFalse);
      expect(await fs.exists(keepNote.relativePath), isTrue);

      // Verify persisted lastSyncedAt moved past 2026-12-08
      final meta = await CloudGlassVaultSync.readPersistedSyncMeta(fs);
      expect(meta.lastSyncedAt, isNotNull);
      expect(meta.lastSyncedAt!.isAfter(DateTime.utc(2026, 12, 9)), isTrue);

      // Verify remote manifest actually dropped the deleted files
      final remoteManifestRaw =
          server.files['${server.boundPureNoteRoot}/${CloudGlassVaultSync.manifestFileName}']!;
      final remoteManifest = jsonDecode(utf8.decode(remoteManifestRaw)) as Map<String, dynamic>;
      final remoteFiles = remoteManifest['files'] as Map<String, dynamic>;
      expect(remoteFiles.containsKey(doomedNote.relativePath), isFalse);
      expect(remoteFiles.containsKey(doomedBookNote.relativePath), isFalse);
      expect(remoteFiles.containsKey(keepNote.relativePath), isTrue);
    });
  });

  group('PN-BUG-013: Manual sync join & stalled stream timeout', () {
    test('manual syncNow(silent: false) waits for in-flight silent sync and follow-up instead of returning stale report', () async {
      final server = _MockPureCloudServer();
      await server.start();
      addTearDown(() => server.close());

      final dir = await Directory.systemTemp.createTemp('pn_bug_013_join_');
      addTearDown(() => dir.delete(recursive: true));

      final fs = DirectoryVaultFs(dir);
      final repo = VaultRepository(fs);
      await repo.init();
      await repo.createNotebook('测试');
      await repo.createNote('测试', title: '初始');

      final library = LibraryController(repo);
      final settings = _MemSettings(dir.path)
        ..pureCloudRealtimeSync = true
        ..pureCloudSyncRoot = server.boundPureNoteRoot;

      final sync = PureCloudRealtimeSyncService(
        settings: settings,
        libraryProvider: () => library,
        configLoader: () async => CloudGlassBridgeConfig(
          baseUrl: server.baseUrl,
          token: 'tok',
          vaultSyncRoot: server.boundPureNoteRoot,
          useCompanionV1: true,
        ),
      );
      addTearDown(sync.dispose);

      // Gate the first manifest PUT so silent sync stays in flight.
      server.holdFirstPutGate = Completer<void>();
      final silentFuture = sync.syncNow(silent: true);

      // Wait until silent sync is actively in-flight at manifest upload.
      for (var i = 0; i < 40 && !server.holdPutTriggered; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(sync.isSyncing, isTrue);

      // User taps "立即同步" while silent sync is running.
      var manualDone = false;
      final manualFuture = sync.syncNow(silent: false).then((report) {
        manualDone = true;
        return report;
      });

      await Future<void>.delayed(const Duration(milliseconds: 80));
      // Before fix: manual sync immediately returns stale null `_lastReport`!
      expect(manualDone, isFalse);

      // Release in-flight sync.
      server.holdFirstPutGate!.complete();
      final silentReport = await silentFuture;
      final manualReport = await manualFuture;

      expect(silentReport, isNotNull);
      expect(manualReport, isNotNull);
      expect(sync.lastSyncedAt, isNotNull);
      expect(sync.isSyncing, isFalse);
      expect(sync.isManualSyncing, isFalse);
    });

    test('readBytes times out cleanly when upstream stream stalls instead of hanging forever', () async {
      final server = _MockPureCloudServer();
      await server.start();
      addTearDown(() => server.close());

      server.stallNextReadStream = true;
      final client = CloudGlassBridgeClient(
        config: CloudGlassBridgeConfig(
          baseUrl: server.baseUrl,
          token: 'tok',
          vaultSyncRoot: server.boundPureNoteRoot,
          useCompanionV1: true,
        ),
        streamIdleTimeout: const Duration(milliseconds: 350),
      );
      addTearDown(client.close);

      await expectLater(
        client.readBytes(
          '${server.boundPureNoteRoot}/${CloudGlassVaultSync.manifestFileName}',
        ),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('probeStatus invalidates stale Tailscale loopback proxy and recovers on retry', () async {
      final server = _MockPureCloudServer();
      await server.start();
      addTearDown(() => server.close());

      // First proxy port points to a closed port (stale proxy after VPN switch),
      // second proxy port points to our live mock PureCloud bridge!
      final deadServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = deadServer.port;
      await deadServer.close(force: true);
      final livePort = Uri.parse(server.baseUrl).port;

      final backend = _FakeTsnetBackend([deadPort, livePort]);
      final tsnet = TsnetService(backend: backend);
      addTearDown(tsnet.dispose);

      final client = CloudGlassBridgeClient(
        config: CloudGlassBridgeConfig(
          baseUrl: 'http://100.100.10.2:5245',
          tsEndpoint: 'http://100.100.10.2:5245',
          token: 'tok',
          vaultSyncRoot: server.boundPureNoteRoot,
          useCompanionV1: true,
        ),
        tsnetService: tsnet,
      );
      addTearDown(client.close);

      final st = await client.probeStatus(allowAutoStartTsnet: false);
      expect(st.reachable, isTrue);
      expect(st.activeChannel, 'tailscale');
      expect(backend.stoppedPorts, contains(deadPort));
      expect(backend.startProxyCalls, 2);
    });
  });

  group('PN-BUG-013: Borderless line-free Pure UI', () {
    testWidgets('Home book list, + create sheet, and Settings page have zero rigid Divider lines or harsh outlines', (tester) async {
      final setup = await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('pn_bug_013_ui_');
        final fs = DirectoryVaultFs(dir);
        final repo = VaultRepository(fs);
        await repo.init();
        await repo.createNotebook('AI学习视频');
        await repo.createNotebook('English');
        await repo.createNote('AI学习视频', title: '视频笔记');
        final library = LibraryController(repo);
        await library.refresh();
        return (dir: dir, fs: fs, library: library);
      });
      final dir = setup!.dir;
      final fs = setup.fs;
      final library = setup.library;
      addTearDown(() async {
        await tester.runAsync(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });
      });

      final settings = _MemSettings(dir.path);
      final host = AppHost(
        library: library,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        settings: settings,
        secrets: _MemSecrets(),
        server: VaultServer(fs),
        onSettingsChanged: () async {},
      );
      addTearDown(host.dispose);

      Widget wrap(Widget child) => MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('zh'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: recordingTheme(Brightness.light, accent: 'lavender'),
        home: child,
      );

      // 1. Home book list rows render zero Divider widgets.
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(wrap(HomePage(library: library, host: host)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.byType(CloudGlassRowTile), findsWidgets);
      expect(find.byType(Divider), findsNothing);

      // 1b. Open bottom `+` create sheet and verify borderless primary buttons & zero Divider lines.
      await tester.tap(find.byKey(const ValueKey('home-fab-add')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byKey(const ValueKey('fab-action-quick')), findsOneWidget);
      expect(find.byKey(const ValueKey('fab-action-book')), findsOneWidget);
      expect(find.byType(Divider), findsNothing);
      final quickMat = tester.widget<Material>(
        find.ancestor(
          of: find.byKey(const ValueKey('fab-action-quick')),
          matching: find.byType(Material),
        ).first,
      );
      expect((quickMat.shape as OutlinedBorder).side, BorderSide.none);
      Navigator.of(tester.element(find.byKey(const ValueKey('fab-action-quick')))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // 2. Settings page (including the drive dropdown) renders zero Divider widgets
      // and uses borderless ChoiceChips & OutlinedButtons.
      await tester.pumpWidget(wrap(SettingsPage(host: host)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      final advToggle = find.byKey(const ValueKey('drive-selector'));
      await tester.ensureVisible(advToggle);
      await tester.tap(advToggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.byType(Divider), findsNothing);

      final themeData = Theme.of(tester.element(find.byType(SettingsPage)));
      expect(themeData.chipTheme.side, BorderSide.none);
      final outlinedSide = themeData.outlinedButtonTheme.style?.side?.resolve(const <WidgetState>{});
      expect(outlinedSide, BorderSide.none);
    });
  });
}
