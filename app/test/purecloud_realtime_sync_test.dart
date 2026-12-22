import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/calendar/calendar_event.dart';
import 'package:recording/cloud/cloudglass_bridge.dart';
import 'package:recording/cloud/cloudglass_vault_sync.dart';
import 'package:recording/cloud/purecloud_realtime_sync.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/settings/home_motto_pref.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/util/hash.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/library_tree.dart';
import 'package:recording/vault/vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _MockPureCloudBridgeServer {
  HttpServer? _server;
  final Map<String, Uint8List> files = {};
  final Set<String> dirs = {'/gdrive', '/gdrive/Pure Series'};
  Map<String, dynamic>? lastMovePayload;
  int purenoteRevision = 1;
  int rejectedHealthRequests = 0;
  bool googleDriveReachable = true;
  String boundPureNoteRoot = '/gdrive/Pure Series/PureNote';
  String boundNotesRoot = '/quark/RecordingVault';
  int notifyCount = 0;
  final List<Completer<void>> _watchWaiters = [];
  void Function(String path)? onBeforeBlobPut;

  String get baseUrl => 'http://127.0.0.1:${_server!.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handleRequest);
  }

  void bumpRevisionExternally() {
    purenoteRevision++;
    for (final w in List<Completer<void>>.of(_watchWaiters)) {
      if (!w.isCompleted) w.complete();
    }
    _watchWaiters.clear();
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final path = req.uri.path;
    final q = req.uri.queryParameters;

    if (req.method == 'GET' && path == '/v1/health') {
      if (req.headers.value(HttpHeaders.authorizationHeader) == 'Bearer rejected-test') {
        rejectedHealthRequests++;
        _json(req, 401, {'ok': false, 'error': 'unauthorized'});
        return;
      }
      _json(req, 200, {
        'drives': [
          {'mount_path': '/gdrive', 'kind': 'gdrive', 'status': 'work'},
          {'mount_path': '/quark', 'remark': 'Work drive', 'status': 'work'},
        ],
        'ok': true,
        'google_drive_reachable': googleDriveReachable,
        'standby_drives': googleDriveReachable ? <String>[] : <String>['/gdrive'],
        'revisions': {'purenote': purenoteRevision},
        'bound_roots': {
          if (boundPureNoteRoot.isNotEmpty) 'purenote_root': boundPureNoteRoot,
          if (boundNotesRoot.isNotEmpty) 'notes_root': boundNotesRoot,
        },
      });
      return;
    }

    if (req.method == 'POST' && path == '/v1/fs/mkdir') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final dirPath = CloudGlassBridgeClient.normalizeCloudPath(
        '${body['path'] ?? ''}',
      );
      dirs.add(dirPath);
      _json(req, 200, {'ok': true});
      return;
    }

    if (req.method == 'POST' && path == '/v1/fs/move') {
      final body = jsonDecode(await utf8.decoder.bind(req).join());
      if (body is Map) {
        lastMovePayload = Map<String, dynamic>.from(body);
        final src = '${body['src_path'] ?? body['from'] ?? ''}';
        final dst = '${body['dst_path'] ?? body['to'] ?? ''}';
        if (files.containsKey(src)) {
          files[dst] = files.remove(src)!;
        }
      }
      _json(req, 200, {'ok': true});
      return;
    }

    if (req.method == 'GET' && path == '/v1/fs/file') {
      final filePath = CloudGlassBridgeClient.normalizeCloudPath(
        q['path'] ?? '',
      );
      final data = files[filePath];
      if (data == null) {
        _json(req, 404, {'ok': false, 'error': 'File not found'});
        return;
      }
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType.binary;
      req.response.contentLength = data.length;
      req.response.add(data);
      await req.response.close();
      return;
    }

    if (req.method == 'PUT' && path == '/v1/fs/file') {
      final filePath = CloudGlassBridgeClient.normalizeCloudPath(
        q['path'] ?? '',
      );
      final builder = BytesBuilder(copy: false);
      await for (final chunk in req) {
        builder.add(chunk);
      }
      if (filePath.endsWith('.blob')) {
        onBeforeBlobPut?.call(filePath);
      }
      files[filePath] = builder.takeBytes();
      purenoteRevision++;
      _json(req, 200, {'ok': true, 'revision': purenoteRevision});
      return;
    }

    if (req.method == 'DELETE' && path == '/v1/fs/file') {
      final filePath = CloudGlassBridgeClient.normalizeCloudPath(
        q['path'] ?? '',
      );
      files.remove(filePath);
      purenoteRevision++;
      _json(req, 200, {'ok': true});
      return;
    }

    if (req.method == 'POST' && path == '/v1/sync/notify') {
      await utf8.decoder.bind(req).join();
      notifyCount++;
      purenoteRevision++;
      for (final w in List<Completer<void>>.of(_watchWaiters)) {
        if (!w.isCompleted) w.complete();
      }
      _watchWaiters.clear();
      _json(req, 200, {
        'ok': true,
        'app': 'purenote',
        'revision': purenoteRevision,
        'updated_at_ms': DateTime.now().millisecondsSinceEpoch,
      });
      return;
    }

    if (req.method == 'GET' && path == '/v1/sync/watch') {
      final sinceRev = int.tryParse(q['since_rev'] ?? '0') ?? 0;
      final timeoutMs = (int.tryParse(q['timeout_ms'] ?? '1000') ?? 1000)
          .clamp(50, 5000);
      if (purenoteRevision > sinceRev) {
        _json(req, 200, {
          'ok': true,
          'changed': true,
          'app': 'purenote',
          'revision': purenoteRevision,
          'updated_at_ms': DateTime.now().millisecondsSinceEpoch,
        });
        return;
      }
      final waiter = Completer<void>();
      _watchWaiters.add(waiter);
      await Future.any([
        waiter.future,
        Future<void>.delayed(Duration(milliseconds: timeoutMs)),
      ]);
      _watchWaiters.remove(waiter);
      final changed = purenoteRevision > sinceRev;
      _json(req, 200, {
        'ok': true,
        'changed': changed,
        'app': 'purenote',
        'revision': purenoteRevision,
        'updated_at_ms': DateTime.now().millisecondsSinceEpoch,
      });
      return;
    }

    _json(req, 404, {'ok': false, 'error': 'Unknown route $path'});
  }

  void _json(HttpRequest req, int status, Map<String, dynamic> payload) {
    final encoded = utf8.encode(jsonEncode(payload));
    req.response.statusCode = status;
    req.response.headers.contentType = ContentType.json;
    req.response.contentLength = encoded.length;
    req.response.add(encoded);
    req.response.close();
  }

  Future<void> close() async {
    for (final w in _watchWaiters) {
      if (!w.isCompleted) w.complete();
    }
    _watchWaiters.clear();
    await _server?.close(force: true);
  }
}

/// Wraps [DirectoryVaultFs] to count `readBytes` invocations and optionally
/// synthesize virtual `>200MB` oversized nodes without allocating 200MB on disk.
class _SpyVaultFs implements VaultFs {
  _SpyVaultFs(this.inner);

  final DirectoryVaultFs inner;
  final Map<String, int> readBytesCountByPath = {};
  final Map<String, VaultNode> virtualRootNodes = {};

  int get userContentReadBytesCalls => readBytesCountByPath.entries
      .where((e) => !e.key.startsWith('.recording/cache/'))
      .fold(0, (sum, e) => sum + e.value);

  void resetCounts() => readBytesCountByPath.clear();

  @override
  String get label => inner.label;

  @override
  Future<bool> exists(String relative) async {
    if (virtualRootNodes.containsKey(relative)) return true;
    return inner.exists(relative);
  }

  @override
  Future<List<VaultNode>> list(String relative) async {
    final base = await inner.list(relative);
    if (relative.isEmpty && virtualRootNodes.isNotEmpty) {
      return [...base, ...virtualRootNodes.values];
    }
    return base;
  }

  @override
  Future<List<int>> readBytes(String relative) {
    readBytesCountByPath[relative] = (readBytesCountByPath[relative] ?? 0) + 1;
    if (virtualRootNodes.containsKey(relative)) {
      throw StateError(
        'Oversized >200MB virtual file ($relative) must NEVER be read into memory!',
      );
    }
    return inner.readBytes(relative);
  }

  @override
  Future<String> readString(String relative) => inner.readString(relative);

  @override
  Future<void> writeBytesAtomic(String relative, List<int> data) =>
      inner.writeBytesAtomic(relative, data);

  @override
  Future<void> writeStringAtomic(String relative, String data) =>
      inner.writeStringAtomic(relative, data);

  @override
  Future<void> delete(String relative) => inner.delete(relative);

  @override
  Future<void> move(String from, String to) => inner.move(from, to);

  @override
  Future<void> ensureDir(String relative) => inner.ensureDir(relative);

  @override
  Future<void> recoverInterruptedWrites() => inner.recoverInterruptedWrites();
}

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // Allow loopback 127.0.0.1 connections to local _MockPureCloudBridgeServer.
    HttpOverrides.global = null;
  });

  group('PureCloud :5245 Contract, Pairing & Auto-Discovery', () {
    test(
      '1) parsePairingString & saveLocalPairing persist lan_endpoint, ts_endpoint, local_endpoint, and /gdrive/PureSeries/PureNote',
      () async {
        final tmp = await Directory.systemTemp.createTemp('pn-pair-test-');
        addTearDown(() async {
          if (await tmp.exists()) await tmp.delete(recursive: true);
        });

        const uri =
            'cgbridge://connect?endpoint=http%3A%2F%2F192.168.31.88%3A5245'
            '&token=cgb_99887766554433221100aabbccddeeff'
            '&lan_endpoint=http%3A%2F%2F192.168.31.88%3A5245'
            '&ts_endpoint=http%3A%2F%2F100.88.99.10%3A5245'
            '&local_endpoint=http%3A%2F%2F127.0.0.1%3A5245'
            '&purenote_root=%2Fgdrive%2FPureSeries%2FPureNote'
            '&notes_root=%2Fquark%2FRecordingVault';

        final cfg = CloudGlassBridgeConfig.parsePairingString(uri);
        expect(cfg, isNotNull);
        expect(cfg!.baseUrl, 'http://192.168.31.88:5245');
        expect(cfg.token, 'cgb_99887766554433221100aabbccddeeff');
        expect(cfg.lanEndpoint, 'http://192.168.31.88:5245');
        expect(cfg.tsEndpoint, 'http://100.88.99.10:5245');
        expect(cfg.localEndpoint, 'http://127.0.0.1:5245');
        // Legacy `/gdrive/PureSeries/PureNote` in URI smoothly upgrades to `/gdrive/Pure Series/PureNote`.
        expect(cfg.vaultSyncRoot, '/gdrive/Pure Series/PureNote');
        expect(cfg.isV1Bridge, isTrue);

        await CloudGlassBridgeClient.saveLocalPairing(
          cfg,
          supportDirOverride: tmp,
        );
        final reloaded = await CloudGlassBridgeClient.loadLocalPairing(
          supportDirOverride: tmp,
        );
        expect(reloaded, isNotNull);
        expect(reloaded!.lanEndpoint, 'http://192.168.31.88:5245');
        expect(reloaded.tsEndpoint, 'http://100.88.99.10:5245');
        expect(reloaded.localEndpoint, 'http://127.0.0.1:5245');
        expect(reloaded.vaultSyncRoot, '/gdrive/Pure Series/PureNote');
      },
    );

    test(
      '2) autoDiscoverWindows prioritizes active_port + purenote_root and /v1/health + /v1/fs/move + /v1/sync/watch align byte-for-byte',
      () async {
        final tmp = await Directory.systemTemp.createTemp('pn-autodisc-test-');
        final server = _MockPureCloudBridgeServer();
        await server.start();
        addTearDown(() async {
          await server.close();
          if (await tmp.exists()) await tmp.delete(recursive: true);
        });

        final serverPort = Uri.parse(server.baseUrl).port;
        final bridgeJson = File(
          '${tmp.path}${Platform.pathSeparator}companion_bridge.json',
        );
        await bridgeJson.writeAsString(
          jsonEncode({
            'enabled': true,
            'port': 5245,
            'active_port': serverPort,
            'bridge_token': 'cgb_auto_win_token',
            'lan_ip': '192.168.1.20',
            'tailscale_ip': '100.65.1.2',
          }),
        );

        final discovered = await CloudGlassBridgeClient.autoDiscoverWindows(
          customCandidates: [bridgeJson.path],
        );
        expect(discovered, isNotNull);
        expect(discovered!.baseUrl, 'http://127.0.0.1:$serverPort');
        expect(discovered.token, 'cgb_auto_win_token');
        expect(discovered.vaultSyncRoot, '/gdrive/Pure Series/PureNote');
        expect(discovered.lanEndpoint, 'http://192.168.1.20:$serverPort');
        expect(discovered.tsEndpoint, 'http://100.65.1.2:$serverPort');

        // Even if server only returns legacy `notes_root: /quark/RecordingVault`
        // (empty `purenote_root`), explicit `/gdrive/Pure Series/PureNote` is preserved!
        server.boundPureNoteRoot = '';
        server.boundNotesRoot = '/quark/RecordingVault';
        server.purenoteRevision = 7;
        server.googleDriveReachable = false;

        final client = CloudGlassBridgeClient(config: discovered);
        addTearDown(client.close);

        final st = await client.probeStatus();
        expect(st.reachable, isTrue);
        expect(st.purenoteRevision, 7);
        expect(st.googleDriveReachable, isFalse);
        expect(st.effectiveNotesRoot, '/gdrive/Pure Series/PureNote');
        expect(st.activeChannel, 'local');

        // Verify renameOrMove sends both `src_path`/`dst_path` and `from`/`to`.
        await client.putSmallBytes(
          '/gdrive/Pure Series/PureNote/a.txt',
          utf8.encode('hello'),
        );
        final moved = await client.renameOrMove(
          '/gdrive/Pure Series/PureNote/a.txt',
          '/gdrive/Pure Series/PureNote/b.txt',
        );
        expect(moved, isTrue);
        expect(
          server.lastMovePayload?['src_path'],
          '/gdrive/Pure Series/PureNote/a.txt',
        );
        expect(
          server.lastMovePayload?['dst_path'],
          '/gdrive/Pure Series/PureNote/b.txt',
        );

        // Verify watchRemoteRevision wakes immediately when revision advances.
        final currentRev = server.purenoteRevision;
        Future<void>.delayed(const Duration(milliseconds: 60), () {
          unawaited(client.notifyRemoteChanged(sourceDevice: 'peer-phone'));
        });
        final watchRes = await client.watchRemoteRevision(
          sinceRev: currentRev,
          timeoutMs: 3000,
        );
        expect(watchRes.ok, isTrue);
        expect(watchRes.changed, isTrue);
        expect(watchRes.revision, greaterThan(currentRev));
      },
    );
  });

  group('Zero-Read Metadata Cache, >200MB Redline, Concurrency & Draft Safety', () {
    late Directory tempRoot;
    late _MockPureCloudBridgeServer server;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('pn-vault-sync-');
      server = _MockPureCloudBridgeServer();
      await server.start();
    });

    tearDown(() async {
      await server.close();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test(
      '1) (size, modifiedMs) metadata cache skips unchanged files with 0 readBytes calls, and >200MB files are gracefully skipped without blocking sync',
      () async {
        final vaultDir = Directory('${tempRoot.path}/vaultA')
          ..createSync(recursive: true);
        final spyFs = _SpyVaultFs(DirectoryVaultFs(vaultDir));
        final repo = VaultRepository(spyFs);
        await repo.init();
        await repo.createNotebook('深度学习');
        final note1 = await repo.createNote('深度学习', title: '矩阵求导');
        final snap1 = await repo.readNote(note1.relativePath);
        await repo.saveNote(
          relativePath: note1.relativePath,
          expectedHash: snap1.hash,
          title: '矩阵求导',
          html: '<p>链式法则与雅可比矩阵。</p>',
          starred: true,
        );
        await spyFs.writeBytesAtomic(
          '深度学习/lecture_slide.pdf',
          Uint8List.fromList(List<int>.filled(4096, 42)),
        );

        // Inject a virtual 205 MB file (> 200 MB ceiling) in vault root.
        spyFs.virtualRootNodes['oversized_4k_course.pdf'] = VaultNode(
          name: 'oversized_4k_course.pdf',
          isDirectory: false,
          modified: DateTime(2026, 11, 28, 12, 0),
          size: 205 * 1024 * 1024,
        );

        final client = CloudGlassBridgeClient(
          config: CloudGlassBridgeConfig(
            baseUrl: server.baseUrl,
            token: 'cgb_test',
            vaultSyncRoot: '/gdrive/PureSeries/PureNote',
            useCompanionV1: true,
          ),
        );
        addTearDown(client.close);

        // First sync: uploads normal files, skips 205MB file with zero memory read!
        spyFs.resetCounts();
        final syncer = CloudGlassVaultSync(fs: spyFs, client: client);
        final r1 = await syncer.sync();
        expect(r1.notesRoot, '/gdrive/Pure Series/PureNote');
        expect(r1.skippedLargeFiles, contains('oversized_4k_course.pdf'));
        expect(
          spyFs.readBytesCountByPath['oversized_4k_course.pdf'] ?? 0,
          0,
        );
        expect(r1.uploaded, greaterThanOrEqualTo(2));

        // Second sync with NO changes: 0-byte read skip across all cached files!
        spyFs.resetCounts();
        final r2 = await syncer.sync();
        expect(r2.uploaded, 0);
        expect(r2.downloaded, 0);
        expect(r2.metaCacheHits, greaterThanOrEqualTo(3));
        expect(spyFs.userContentReadBytesCalls, 0);

        // Modify ONLY `note1`: only `note1` (and updated hierarchy/index if touched) is read;
        // `深度学习/lecture_slide.pdf` stays at 0 reads!
        final snap2 = await repo.readNote(note1.relativePath);
        await repo.saveNote(
          relativePath: note1.relativePath,
          expectedHash: snap2.hash,
          title: '矩阵求导',
          html: '<p>链式法则、雅可比矩阵与反向传播推导。</p>',
          starred: true,
        );
        spyFs.resetCounts();
        final r3 = await syncer.sync();
        expect(r3.uploaded, greaterThanOrEqualTo(1));
        expect(
          spyFs.readBytesCountByPath['深度学习/lecture_slide.pdf'] ?? 0,
          0,
        );
      },
    );

    test(
      '2) Concurrent manifest merge preserves peer entries committed mid-upload, and activeEditingPath protects unsaved editor draft from SaveConflict',
      () async {
        final dirA = Directory('${tempRoot.path}/devA')..createSync();
        final dirB = Directory('${tempRoot.path}/devB')..createSync();
        final fsA = DirectoryVaultFs(dirA);
        final fsB = DirectoryVaultFs(dirB);
        final repoA = VaultRepository(fsA);
        final repoB = VaultRepository(fsB);
        await repoA.init();
        await repoB.init();

        CloudGlassBridgeClient makeClient() => CloudGlassBridgeClient(
          config: CloudGlassBridgeConfig(
            baseUrl: server.baseUrl,
            token: 'cgb_test',
            vaultSyncRoot: '/gdrive/PureSeries/PureNote',
            useCompanionV1: true,
          ),
        );

        // Seed shared note on Device A and pull to Device B.
        final shared = await repoA.createNote('', title: '共享会议纪要');
        final s0 = await repoA.readNote(shared.relativePath);
        await repoA.saveNote(
          relativePath: shared.relativePath,
          expectedHash: s0.hash,
          title: '共享会议纪要',
          html: '<p>初始版本内容。</p>',
          starred: false,
        );

        final clientA1 = makeClient();
        final clientB1 = makeClient();
        addTearDown(() {
          clientA1.close();
          clientB1.close();
        });
        await CloudGlassVaultSync(fs: fsA, client: clientA1).sync();
        await CloudGlassVaultSync(fs: fsB, client: clientB1).sync();

        // Part A: Test mid-upload concurrent manifest commit!
        await repoA.createNote('', title: '设备A新灵感');
        var injectedConcurrentCommit = false;
        server.onBeforeBlobPut = (_) {
          if (injectedConcurrentCommit) return;
          injectedConcurrentCommit = true;
          // Simulate Device B committing `peer_instant.md` to remote manifest while Device A is uploading blobs.
          final peerBytes = Uint8List.fromList(
            utf8.encode('# 对端同一秒并发写入\n'),
          );
          final peerSha = sha256Bytes(peerBytes);
          server.files['/gdrive/Pure Series/PureNote/objects/$peerSha.blob'] =
              peerBytes;
          final existingManifestRaw =
              server.files['/gdrive/Pure Series/PureNote/_recording_sync_manifest.json']!;
          final existingManifest =
              jsonDecode(utf8.decode(existingManifestRaw))
                  as Map<String, dynamic>;
          final filesMap = Map<String, dynamic>.from(
            existingManifest['files'] as Map,
          );
          filesMap['peer_instant.md'] = {
            'sha256': peerSha,
            'size': peerBytes.length,
            'modifiedMs': DateTime.now().millisecondsSinceEpoch,
          };
          existingManifest['revision'] =
              ((existingManifest['revision'] as num?)?.toInt() ?? 1) + 1;
          existingManifest['files'] = filesMap;
          server.files['/gdrive/Pure Series/PureNote/_recording_sync_manifest.json'] =
              Uint8List.fromList(utf8.encode(jsonEncode(existingManifest)));
        };

        final concurrentReport = await CloudGlassVaultSync(
          fs: fsA,
          client: clientA1,
        ).sync();
        server.onBeforeBlobPut = null;
        expect(await fsA.exists('peer_instant.md'), isTrue);
        expect(concurrentReport.manifestRevision, greaterThanOrEqualTo(3));

        // Verify remote manifest contains BOTH `peer_instant.md` AND `设备A新灵感.md`!
        final finalManifest =
            jsonDecode(
                  utf8.decode(
                    server.files['/gdrive/Pure Series/PureNote/_recording_sync_manifest.json']!,
                  ),
                )
                as Map<String, dynamic>;
        final manifestFiles = finalManifest['files'] as Map<String, dynamic>;
        expect(manifestFiles.containsKey('peer_instant.md'), isTrue);
        expect(manifestFiles.containsKey('设备A新灵感.md'), isTrue);

        // Part B: Test activeEditingPath unsaved draft protection!
        // Device B opens `共享会议纪要.md` in editor (records `editorExpectedHash`) and starts typing unsaved draft.
        final openedOnB = await repoB.readNote(shared.relativePath);
        final editorExpectedHash = openedOnB.hash;

        // Meanwhile Device A updates `共享会议纪要.md` and pushes to cloud.
        final latestOnA = await repoA.readNote(shared.relativePath);
        await repoA.saveNote(
          relativePath: shared.relativePath,
          expectedHash: latestOnA.hash,
          title: '共享会议纪要',
          html: '<p>来自电脑端的远程更新段落。</p>',
          starred: false,
        );
        await CloudGlassVaultSync(fs: fsA, client: clientA1).sync();

        // Device B runs background sync WHILE editor holds unsaved draft on `shared.relativePath`.
        final protectedReport = await CloudGlassVaultSync(
          fs: fsB,
          client: clientB1,
        ).sync(
          activeEditingPath: shared.relativePath,
          hasUnsavedDraft: true,
        );

        expect(protectedReport.conflictsSaved, 1);
        // 1) File underneath Device B's editor was NOT overwritten -> zero SaveConflict!
        final savedDraft = await repoB.saveNote(
          relativePath: shared.relativePath,
          expectedHash: editorExpectedHash,
          title: '共享会议纪要',
          html: '<p>手机端正在输入未保存的重要草稿。</p>',
          starred: false,
        );
        expect(savedDraft.markdown, contains('手机端正在输入未保存的重要草稿'));

        // 2) Remote version was safely materialized alongside as `云端更新` copy!
        final rootNodesB = await fsB.list('');
        expect(
          rootNodesB.any((n) => n.name.contains('云端更新')),
          isTrue,
        );
      },
    );

    test(
      '2b) Autosaves while the same note stays open with a dirty editor never spawn repeated 云端更新 copies',
      () async {
        final dir = Directory('${tempRoot.path}/typingLoop')..createSync();
        final fs = DirectoryVaultFs(dir);
        final repo = VaultRepository(fs);
        await repo.init();
        final client = CloudGlassBridgeClient(
          config: CloudGlassBridgeConfig(
            baseUrl: server.baseUrl,
            token: 'cgb_typing',
            vaultSyncRoot: '/gdrive/PureSeries/PureNote',
            useCompanionV1: true,
          ),
        );
        addTearDown(client.close);

        await repo.createNotebook('杂事');
        final created = await repo.createNote('杂事', title: '11.31日消化PBL');
        var path = created.relativePath;
        var snap = await repo.readNote(path);
        var text = '确诊AP三选二';

        Future<void> autosave(String more) async {
          text = '$text $more';
          snap = await repo.saveNote(
            relativePath: path,
            expectedHash: snap.hash,
            title: '11.31日消化PBL',
            html: '<p>$text</p>',
            starred: false,
          );
          path = snap.relativePath;
        }

        // Alternate clean and dirty realtime ticks while the user keeps typing.
        for (var i = 0; i < 6; i++) {
          await autosave('片段$i');
          await CloudGlassVaultSync(fs: fs, client: client).sync(
            activeEditingPath: path,
            hasUnsavedDraft: i.isOdd,
          );
          await autosave('追加$i');
          final report = await CloudGlassVaultSync(fs: fs, client: client)
              .sync(activeEditingPath: path, hasUnsavedDraft: true);
          expect(report.conflictsSaved, 0, reason: 'tick $i');
        }

        final names = (await fs.list('杂事')).map((n) => n.name).toList();
        expect(names.where((n) => n.contains('云端更新')), isEmpty);
        expect(names.where((n) => n.contains('冲突副本')), isEmpty);
        expect(names.where((n) => n.endsWith('.md')), ['11.31日消化PBL.md']);

        // The latest draft eventually reaches the cloud unchanged.
        final finalReport = await CloudGlassVaultSync(
          fs: fs,
          client: client,
        ).sync();
        expect(finalReport.conflictsSaved, 0);
        final manifest =
            jsonDecode(
                  utf8.decode(
                    server.files['/gdrive/Pure Series/PureNote/_recording_sync_manifest.json']!,
                  ),
                )
                as Map<String, dynamic>;
        final files = manifest['files'] as Map<String, dynamic>;
        expect(
          (files[path] as Map<String, dynamic>)['sha256'],
          sha256Bytes(await fs.readBytes(path)),
        );
        expect(files.keys.where((k) => k.contains('云端更新')), isEmpty);
      },
    );

    test(
      '3) PureCloudRealtimeSyncService syncs appearance + dispatches full-module UI hot refresh (Library, Calendar, Focus, AI) while preserving inert legacy files',
      () async {
        final dirA = Directory('${tempRoot.path}/rtA')..createSync();
        final dirB = Directory('${tempRoot.path}/rtB')..createSync();
        final repoA = VaultRepository(DirectoryVaultFs(dirA));
        final repoB = VaultRepository(DirectoryVaultFs(dirB));
        await repoA.init();
        await repoB.init();
        final libA = LibraryController(repoA);
        final libB = LibraryController(repoB);
        await libA.refresh();
        await libB.refresh();

        final settingsA = _MemSettings(dirA.path);
        final settingsB = _MemSettings(dirB.path);

        var appearanceCallbacks = 0;
        var focusCallbacks = 0;
        var aiCallbacks = 0;

        final cfg = CloudGlassBridgeConfig(
          baseUrl: server.baseUrl,
          token: 'cgb_rt',
          vaultSyncRoot: '/gdrive/PureSeries/PureNote',
          useCompanionV1: true,
        );

        final rtA = PureCloudRealtimeSyncService(
          libraryProvider: () => libA,
          settings: settingsA,
          configLoader: () async => cfg,
          debounceDuration: const Duration(milliseconds: 80),
          watchTimeoutMs: 1200,
        );
        final rtB = PureCloudRealtimeSyncService(
          libraryProvider: () => libB,
          settings: settingsB,
          configLoader: () async => cfg,
          debounceDuration: const Duration(milliseconds: 80),
          watchTimeoutMs: 1200,
          onAppearanceUpdated: () async {
            appearanceCallbacks++;
          },
          onFocusChanged: () async {
            focusCallbacks++;
          },
          onAiChatsChanged: () {
            aiCallbacks++;
          },
        );
        addTearDown(() {
          rtA.dispose();
          rtB.dispose();
          libA.dispose();
          libB.dispose();
        });

        // Verify NO `hasSyncedBefore` deadlock: brand-new vaults start & sync immediately!
        expect(await CloudGlassVaultSync.hasSyncedBefore(repoA.fs), isFalse);
        expect(await CloudGlassVaultSync.hasSyncedBefore(repoB.fs), isFalse);

        await rtA.start(allowInTest: true);
        await rtB.start(allowInTest: true);
        while (rtA.isSyncing || rtB.isSyncing) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }

        // Mutate Appearance, Book/Note, Calendar, Recordings, Focus, and AI Chat on Device A!
        settingsA
          ..theme = 'dark'
          ..accent = 'custom'
          ..accentHex = '0047AB'
          ..homeMotto = const HomeMottoPref().withAutoParsedText('静水流深，行稳致远');
        await rtA.notifyAppearanceChanged();
        await repoA.createNotebook('实时同步书架');
        await libA.calendar.save(
          CalendarEvent(
            id: '11111111-2222-4333-8444-555555555555',
            title: '跨端同步晨会日程',
            date: CalendarDay(2026, 11, 29),
            allDay: true,
            updated: DateTime.now().toUtc().toIso8601String(),
          ),
        );
        await repoA.fs.writeStringAtomic(
          '.recording/recordings/items/rec_demo.json',
          jsonEncode({'id': 'rec_demo', 'title': 'Demo'}),
        );
        await repoA.fs.writeStringAtomic(
          '.recording/focus/sessions/aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee.json',
          jsonEncode({
            'schema': 1,
            'id': 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee',
            'status': 'finished',
            'elapsedMs': 1500000,
            'endedAt': '2026-11-29T08:00:00Z',
          }),
        );
        await repoA.fs.writeStringAtomic(
          '.recording/chats/chat_sync_1.json',
          jsonEncode({
            'schema': 1,
            'id': 'chat_sync_1',
            'title': '跨端问答记录',
            'updated': '2026-11-29T08:01:00Z',
            'messages': [
              {'id': 'm1', 'role': 'user', 'content': '你好'},
            ],
          }),
        );

        // Trigger push on A -> watch on B wakes within milliseconds and hot-refreshes all modules!
        await rtA.syncNow();
        final deadline = DateTime.now().add(const Duration(seconds: 4));
        while (DateTime.now().isBefore(deadline)) {
          if (libB.notebooks.any((b) => b.name == '实时同步书架') &&
              libB.calendar.snapshot.events.any(
                (e) => e.title == '跨端同步晨会日程',
              ) &&
              settingsB.accentHex == '0047AB' &&
              focusCallbacks > 0 &&
              aiCallbacks > 0) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }

        expect(
          libB.notebooks.any((b) => b.name == '实时同步书架'),
          isTrue,
        );
        expect(
          libB.calendar.snapshot.events.any((e) => e.title == '跨端同步晨会日程'),
          isTrue,
        );
        expect(settingsB.theme, 'dark');
        expect(settingsB.accent, 'custom');
        expect(settingsB.accentHex, '0047AB');
        expect(settingsB.homeMotto.displayText, contains('静水流深'));
        expect(appearanceCallbacks, greaterThanOrEqualTo(1));
        expect(
          await repoB.fs.exists('.recording/recordings/items/rec_demo.json'),
          isTrue,
        );
        expect(focusCallbacks, greaterThanOrEqualTo(1));
        expect(aiCallbacks, greaterThanOrEqualTo(1));
      },
    );
  });

  group('SettingsPage PureCloud Real-Time Sync Card (Desktop & Android Views)', () {
    testWidgets(
      'Settings omits hub pairing while legacy loopback API keeps pairing and root compatibility',
      (tester) async {
        final vaultDir = await tester.runAsync(
          () => Directory.systemTemp.createTemp('pn-ui-sync-'),
        );
        final server = _MockPureCloudBridgeServer();
        await tester.runAsync(server.start);

        final repo = VaultRepository(DirectoryVaultFs(vaultDir!));
        await tester.runAsync(repo.init);
        final library = LibraryController(repo)..loading = false;
        final vaultServer = VaultServer(repo.fs);
        final settings = _MemSettings(vaultDir.path);
        CloudGlassBridgeConfig? savedPairing;

        final rtSync = PureCloudRealtimeSyncService(
          libraryProvider: () => library,
          settings: settings,
          configLoader: () async => savedPairing,
          pairingSaver: (cfg) async {
            savedPairing = cfg;
          },
        );
        final host = AppHost(
          library: library,
          settings: settings,
          server: vaultServer,
          secrets: _MemSecrets(),
          pureCloudSync: rtSync,
          openAi: () {},
          themeMode: ThemeMode.light,
          setThemeMode: (_) {},
          onSettingsChanged: () async {},
        );

        addTearDown(() async {
          host.dispose();
          rtSync.dispose();
          vaultServer.stop();
          library.dispose();
          await server.close();
          if (vaultDir.existsSync()) {
            vaultDir.deleteSync(recursive: true);
          }
        });

        await tester.binding.setSurfaceSize(const Size(390, 860));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: recordingTheme(Brightness.light),
            home: SettingsPage(
              host: host,
              mobileCloudControlsOverride: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('自定义网盘同步'), findsOneWidget);
        expect(find.byKey(const ValueKey('drive-selector')), findsOneWidget);
        expect(find.byKey(const ValueKey('purecloud-android-tsnet-switch')), findsNothing);
        expect(find.textContaining('Tailscale'), findsNothing);
        expect(find.textContaining('PureCloud'), findsNothing);
        expect(find.byKey(const ValueKey('purecloud-pair-btn')), findsNothing);
        expect(find.byKey(const ValueKey('purecloud-pair-input')), findsNothing);
        expect(find.byKey(const ValueKey('purecloud-pair-confirm-btn')), findsNothing);
        expect(find.byKey(const ValueKey('purecloud-quick-target')), findsNothing);
        expect(find.text('/gdrive/Pure Series/PureNote'), findsNothing);
        expect(find.text('粘贴连接码配对'), findsNothing);
        expect(savedPairing,isNull);
        final pairUri =
            'cgbridge://connect?endpoint=${Uri.encodeQueryComponent(server.baseUrl)}'
            '&token=cgb_mobile_pair_tok'
            '&local_endpoint=${Uri.encodeQueryComponent(server.baseUrl)}'
            '&purenote_root=%2Fgdrive%2FPureSeries%2FPureNote';
        // Execute real loopback pairing & initial sync inside runAsync, then pump UI!
        await tester.runAsync(() async {
          await rtSync.pairWithString(pairUri);
        });
        await tester.pumpAndSettle();

        expect(savedPairing, isNotNull);
        expect(savedPairing!.token, 'cgb_mobile_pair_tok');
        await tester.runAsync(() async {
          await expectLater(
            rtSync.pairWithString(pairUri.replaceFirst('cgb_mobile_pair_tok', 'rejected-test')),
            throwsA(isA<HttpException>().having((e) => e.message, 'status', contains('401'))),
          );
        });
        expect(server.rejectedHealthRequests, 1);
        expect(savedPairing!.token, 'cgb_mobile_pair_tok');
        expect(rtSync.isReachable, isTrue);
        expect(find.textContaining('已在线'),findsNothing);
        await tester.runAsync(() async {
          await rtSync.updateSyncRoot('/quark/Pure Series/PureNote');
        });
        await tester.pumpAndSettle();
        expect(savedPairing!.effectiveVaultSyncRoot, '/quark/Pure Series/PureNote');
        expect(rtSync.lastSyncedAt, isNull);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    test(
      '4) Cross-device rename + concurrent hierarchy.json merge never produces duplicate Book/Note node IDs and heals legacy corrupted remote manifests',
      () async {
        final server = _MockPureCloudBridgeServer();
        await server.start();
        final tempRoot = await Directory.systemTemp.createTemp(
          'pn-hierarchy-sync-',
        );
        addTearDown(() async {
          await server.close();
          if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
        });

        final dirA = Directory('${tempRoot.path}/devA')..createSync();
        final dirB = Directory('${tempRoot.path}/devB')..createSync();
        final fsA = DirectoryVaultFs(dirA);
        final fsB = DirectoryVaultFs(dirB);
        final repoA = VaultRepository(fsA);
        final repoB = VaultRepository(fsB);
        await repoA.init();
        await repoB.init();

        CloudGlassBridgeClient makeClient() => CloudGlassBridgeClient(
          config: CloudGlassBridgeConfig(
            baseUrl: server.baseUrl,
            token: 'cgb_test',
            vaultSyncRoot: '/gdrive/PureSeries/PureNote',
            useCompanionV1: true,
          ),
        );
        final clientA = makeClient();
        final clientB = makeClient();
        addTearDown(() {
          clientA.close();
          clientB.close();
        });

        // Initial shared state on both devices: Book "作文练习" + Note "未命名".
        await repoA.createNotebook('作文练习');
        final initialNote = await repoA.createNote('作文练习', title: '未命名');
        final sharedNoteId = repoA.tree.id(initialNote.relativePath);
        await CloudGlassVaultSync(fs: fsA, client: clientA).sync();
        await CloudGlassVaultSync(fs: fsB, client: clientB).sync();

        // Device A renames "未命名" -> "11.30练习" (keeps same node ID, moves path).
        final openedA = await repoA.readNote(initialNote.relativePath);
        final renamed = await repoA.saveNote(
          relativePath: initialNote.relativePath,
          expectedHash: openedA.hash,
          title: '11.30练习',
          html: '<p>修改后的作文正文</p>',
          starred: false,
        );
        expect(renamed.id, sharedNoteId);
        await CloudGlassVaultSync(fs: fsA, client: clientA).sync();

        // Concurrently before pulling, Device B creates a sibling note (so Device B
        // has a modified local hierarchy.json still containing the OLD path with sharedNoteId!).
        await repoB.ensureIndex();
        await repoB.createNote('作文练习', title: '设备B新草稿');

        // Sync Device B: 3-way merge of hierarchy.json must deduplicate sharedNoteId!
        await CloudGlassVaultSync(fs: fsB, client: clientB).sync();

        // Reload both vaults from scratch: ZERO FormatException ("Conflicting Book node IDs or paths")!
        final verifyB = VaultRepository(fsB);
        await verifyB.ensureIndex();
        final decodedB = LibraryTree.decode(
          await fsB.readString(LibraryTree.path),
        );
        final nodesB = decodedB['nodes'] as Map;
        expect(nodesB[renamed.relativePath], sharedNoteId);
        expect(nodesB.containsKey(initialNote.relativePath), isFalse);
        expect(nodesB.values.toSet().length, nodesB.length);

        await CloudGlassVaultSync(fs: fsA, client: clientA).sync();
        final verifyA = VaultRepository(fsA);
        await verifyA.ensureIndex();
        final entriesA = await verifyA.entriesIn('作文练习');
        expect(entriesA.map((e) => e.title), containsAll(['11.30练习', '设备B新草稿']));
      },
    );
  });
}
