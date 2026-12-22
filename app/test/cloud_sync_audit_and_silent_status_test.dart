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
import 'package:recording/cloud/direct/aliyun_direct_client.dart';
import 'package:recording/cloud/direct/direct_credentials_store.dart';
import 'package:recording/cloud/direct/google_drive_direct_backend.dart';
import 'package:recording/cloud/direct/webdav_direct_backend.dart';
import 'package:recording/cloud/google_drive_client.dart';
import 'package:recording/cloud/purecloud_realtime_sync.dart';
import 'package:recording/cloud/purenote_cloud_backend.dart';
import 'package:recording/cloud/purenote_mirror_service.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/model/visual_identity.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/calendar_page.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/util/hash.dart';
import 'package:recording/util/ids.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_fs.dart';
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

class _FastLibrary extends LibraryController {
  _FastLibrary(super.repo) {
    loading = false;
  }

  @override
  Future<void> refresh() async {
    notifyListeners();
  }
}

/// Pure in-memory [VaultFs] so `testWidgets` FakeAsync never blocks on `dart:io` disk syscalls.
class _MemVaultFs implements VaultFs {
  final Map<String, Uint8List> _files = {};
  final Set<String> _dirs = {};

  @override
  String get label => 'mem-vault';

  @override
  Future<bool> exists(String relative) async =>
      _files.containsKey(relative) || _dirs.contains(relative);

  @override
  Future<List<VaultNode>> list(String relative) async {
    final prefix = relative.isEmpty ? '' : '$relative/';
    final seenDirs = <String>{};
    final out = <VaultNode>[];
    final now = DateTime.utc(2026, 12, 1);
    for (final d in _dirs) {
      if (!d.startsWith(prefix) || d == relative) continue;
      final rest = d.substring(prefix.length);
      final seg = rest.split('/').first;
      if (seg.isNotEmpty && seenDirs.add(seg)) {
        out.add(VaultNode(name: seg, isDirectory: true, modified: now));
      }
    }
    for (final e in _files.entries) {
      if (!e.key.startsWith(prefix)) continue;
      final rest = e.key.substring(prefix.length);
      if (!rest.contains('/')) {
        out.add(
          VaultNode(
            name: rest,
            isDirectory: false,
            modified: now,
            size: e.value.length,
          ),
        );
      } else {
        final seg = rest.split('/').first;
        if (seg.isNotEmpty && seenDirs.add(seg)) {
          out.add(VaultNode(name: seg, isDirectory: true, modified: now));
        }
      }
    }
    return out;
  }

  @override
  Future<String> readString(String relative) async =>
      utf8.decode(_files[relative]!);

  @override
  Future<List<int>> readBytes(String relative) async => _files[relative]!;

  @override
  Future<void> writeStringAtomic(String relative, String data) async {
    _files[relative] = Uint8List.fromList(utf8.encode(data));
  }

  @override
  Future<void> writeBytesAtomic(String relative, List<int> data) async {
    _files[relative] = data is Uint8List ? data : Uint8List.fromList(data);
  }

  @override
  Future<void> delete(String relative) async {
    _files.remove(relative);
    _dirs.remove(relative);
  }

  @override
  Future<void> move(String from, String to) async {
    final b = _files.remove(from);
    if (b != null) _files[to] = b;
  }

  @override
  Future<void> ensureDir(String relative) async {
    if (relative.isNotEmpty) _dirs.add(relative);
  }

  @override
  Future<void> recoverInterruptedWrites() async {}
}

/// Shared cloud storage simulator backing BOTH a PureCloud `:5245` bridge
/// (`/gdrive/Pure Series/PureNote`) AND a direct backend (`google_drive:/Pure Note`).
class _SharedCloudDrive {
  final Map<String, Uint8List> files = {};
  final Set<String> dirs = {'Pure Series', 'Pure Series/PureNote'};
  bool failNextAuth = false;
  bool failNetwork = false;
  String? failReadOncePath;
  Future<void> Function(String relPath)? onBeforeWrite;

  String _norm(String rel) => rel
      .replaceAll('\\', '/')
      .split('/')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .join('/');

  void ensureDir(String rel) {
    final clean = _norm(rel);
    if (clean.isEmpty) return;
    final segs = clean.split('/');
    var cur = '';
    for (final s in segs) {
      cur = cur.isEmpty ? s : '$cur/$s';
      dirs.add(cur);
    }
  }

  Uint8List? readNote(String noteRel) {
    final full = _norm('Pure Series/PureNote/$noteRel');
    if (failReadOncePath == noteRel) {
      failReadOncePath = null;
      throw const HttpException('Simulated transient network drop');
    }
    return files[full];
  }

  Future<void> writeNote(String noteRel, List<int> bytes) async {
    if (onBeforeWrite != null) {
      await onBeforeWrite!(noteRel);
    }
    final full = _norm('Pure Series/PureNote/$noteRel');
    final slash = full.lastIndexOf('/');
    if (slash > 0) ensureDir(full.substring(0, slash));
    files[full] = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  }
}

class _DirectSharedBackend implements PureNoteCloudBackend {
  _DirectSharedBackend(
    this.drive, {
    this.mode = PureNoteSyncMode.googleDrive,
    this.hangCompleter,
  });

  final _SharedCloudDrive drive;
  @override
  final PureNoteSyncMode mode;
  final Completer<void>? hangCompleter;

  @override
  String get syncRootId => '${mode.storageValue}:$kPureNoteDisplayDirectPath';

  @override
  String get displaySyncPath => kPureNoteDisplayDirectPath;

  @override
  Future<PureNoteBackendStatus> probeAndEnsurePureSeriesTree({
    bool ensureTree = true,
  }) async {
    if (hangCompleter != null) {
      await hangCompleter!.future;
    }
    if (drive.failNextAuth) {
      throw const HttpException('夸克网盘登录已过期，请重新扫码或更新 Cookie');
    }
    if (drive.failNetwork) {
      return PureNoteBackendStatus(
        mode: mode,
        reachable: false,
        displayPath: displaySyncPath,
        message: '网络连接超时，请检查网络',
      );
    }
    if (ensureTree) {
      drive.ensureDir('Pure Series/PureView');
      drive.ensureDir('Pure Series/PureRead');
      drive.ensureDir('Pure Series/PureNote');
    }
    return PureNoteBackendStatus(
      mode: mode,
      reachable: true,
      displayPath: displaySyncPath,
      accountName: 'tester@example.com',
      message: '已连接',
    );
  }

  @override
  Future<Uint8List?> readNoteFileBytes(
    String relativePath, {
    bool Function()? isCancelled,
  }) async {
    if (hangCompleter != null) {
      await hangCompleter!.future;
    }
    if (drive.failNextAuth) {
      throw const HttpException('夸克网盘登录已过期，请重新扫码或更新 Cookie');
    }
    if (drive.failNetwork) {
      throw const SocketException('Network unreachable');
    }
    return drive.readNote(relativePath);
  }

  @override
  Future<void> writeNoteFileBytes(String relativePath, List<int> bytes) async {
    if (drive.failNextAuth) {
      throw const HttpException('夸克网盘登录已过期，请重新扫码或更新 Cookie');
    }
    if (drive.failNetwork) {
      throw const SocketException('Network unreachable');
    }
    await drive.writeNote(relativePath, bytes);
  }

  @override
  Future<void> deleteNoteFile(String relativePath) async {
    final full = 'Pure Series/PureNote/$relativePath';
    drive.files.remove(full);
  }

  @override
  Future<int?> notifyRemoteChanged({String? sourceDevice}) async => null;

  @override
  void close() {}
}

/// PureCloud `:5245` server backed by [_SharedCloudDrive].
/// Supports simulating stale directory cache that only clears when
/// `GET /v1/fs/list?refresh=1` is called!
class _MixedModePureCloudServer {
  _MixedModePureCloudServer(this.drive);

  final _SharedCloudDrive drive;
  HttpServer? _server;
  int purenoteRevision = 1;
  int refreshListCalls = 0;
  int transientBlobFailuresTriggered = 0;
  bool failHealthAndWatch = false;
  bool simulateStaleManifestCacheUntilRefreshed = false;
  Uint8List? cachedManifestSnapshot;
  final List<Completer<void>> _waiters = [];

  String get baseUrl => 'http://127.0.0.1:${_server!.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle);
  }

  void setOffline(bool offline) {
    failHealthAndWatch = offline;
    for (final w in List<Completer<void>>.of(_waiters)) {
      if (!w.isCompleted) w.complete();
    }
    _waiters.clear();
  }

  Future<void> close() async {
    for (final w in _waiters) {
      if (!w.isCompleted) w.complete();
    }
    _waiters.clear();
    await _server?.close(force: true);
  }

  String _stripMount(String raw) {
    final clean = CloudGlassBridgeClient.normalizeCloudPath(raw);
    if (clean == '/gdrive') return '';
    if (clean.startsWith('/gdrive/')) {
      return clean.substring('/gdrive/'.length);
    }
    return clean.startsWith('/') ? clean.substring(1) : clean;
  }

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    final q = req.uri.queryParameters;

    if (req.method == 'GET' && path == '/v1/health') {
      if (failHealthAndWatch) {
        _json(req, 503, {'ok': false, 'error': 'PureCloud offline'});
        return;
      }
      _json(req, 200, {
        'ok': true,
        'google_drive_reachable': true,
        'revisions': {'purenote': purenoteRevision},
        'bound_roots': {
          'sync_root': '/gdrive/Pure Series',
          'purenote_root': '/gdrive/Pure Series/PureNote',
        },
      });
      return;
    }

    if (req.method == 'GET' && path == '/v1/fs/list') {
      if (q['refresh'] == '1') {
        refreshListCalls++;
        cachedManifestSnapshot =
            drive.files['Pure Series/PureNote/_recording_sync_manifest.json'];
      }
      _json(req, 200, {'ok': true, 'items': const []});
      return;
    }

    if (req.method == 'POST' && path == '/v1/fs/mkdir') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      drive.ensureDir(_stripMount('${body['path'] ?? ''}'));
      _json(req, 200, {'ok': true});
      return;
    }

    if (req.method == 'GET' && path == '/v1/fs/file') {
      final rel = _stripMount(q['path'] ?? '');
      if (drive.failReadOncePath != null &&
          rel == 'Pure Series/PureNote/${drive.failReadOncePath}') {
        drive.failReadOncePath = null;
        transientBlobFailuresTriggered++;
        _json(req, 500, {
          'ok': false,
          'error': 'Simulated transient blob read error',
        });
        return;
      }
      Uint8List? data;
      if (simulateStaleManifestCacheUntilRefreshed &&
          rel == 'Pure Series/PureNote/_recording_sync_manifest.json') {
        data = cachedManifestSnapshot;
      } else {
        data = drive.files[rel];
      }
      if (data == null) {
        _json(req, 404, {'ok': false, 'error': 'Not found'});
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
      final rel = _stripMount(q['path'] ?? '');
      final builder = BytesBuilder(copy: false);
      await for (final chunk in req) {
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      final slash = rel.lastIndexOf('/');
      if (slash > 0) drive.ensureDir(rel.substring(0, slash));
      drive.files[rel] = bytes;
      if (rel == 'Pure Series/PureNote/_recording_sync_manifest.json') {
        cachedManifestSnapshot = bytes;
      }
      _json(req, 200, {'ok': true, 'revision': purenoteRevision});
      return;
    }

    if (req.method == 'DELETE' && path == '/v1/fs/file') {
      final rel = _stripMount(q['path'] ?? '');
      drive.files.remove(rel);
      _json(req, 200, {'ok': true});
      return;
    }

    if (req.method == 'POST' && path == '/v1/sync/notify') {
      await utf8.decoder.bind(req).join();
      purenoteRevision++;
      for (final w in List<Completer<void>>.of(_waiters)) {
        if (!w.isCompleted) w.complete();
      }
      _waiters.clear();
      _json(req, 200, {'ok': true, 'revision': purenoteRevision});
      return;
    }

    if (req.method == 'GET' && path == '/v1/sync/watch') {
      if (failHealthAndWatch) {
        _json(req, 503, {'ok': false, 'error': 'PureCloud offline'});
        return;
      }
      final since = int.tryParse(q['since_rev'] ?? '0') ?? 0;
      final timeoutMs = (int.tryParse(q['timeout_ms'] ?? '300') ?? 300).clamp(
        50,
        2000,
      );
      if (purenoteRevision > since) {
        _json(req, 200, {
          'ok': true,
          'changed': true,
          'revision': purenoteRevision,
        });
        return;
      }
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await Future.any([
        waiter.future,
        Future<void>.delayed(Duration(milliseconds: timeoutMs)),
      ]);
      _waiters.remove(waiter);
      if (failHealthAndWatch) {
        _json(req, 503, {'ok': false, 'error': 'PureCloud offline'});
        return;
      }
      _json(req, 200, {
        'ok': true,
        'changed': purenoteRevision > since,
        'revision': purenoteRevision,
      });
      return;
    }

    _json(req, 404, {'ok': false, 'error': 'Unknown $path'});
  }

  void _json(HttpRequest req, int code, Map<String, dynamic> body) {
    final encoded = utf8.encode(jsonEncode(body));
    req.response
      ..statusCode = code
      ..headers.contentType = ContentType.json
      ..contentLength = encoded.length
      ..add(encoded)
      ..close();
  }
}

/// Mock Google Drive v3 API server that intentionally holds duplicate
/// `_recording_sync_manifest.json` files to test duplicate manifest selection & cleanup.
class _DuplicateManifestDriveServer {
  HttpServer? _server;
  final Map<String, ({String parentId, String name, bool isFolder, Uint8List bytes})>
      items = {
    'folder_ps': (
      parentId: 'root',
      name: 'Pure Series',
      isFolder: true,
      bytes: Uint8List(0),
    ),
    'folder_pn': (
      parentId: 'root',
      name: 'Pure Note',
      isFolder: true,
      bytes: Uint8List(0),
    ),
    'folder_pv': (
      parentId: 'folder_ps',
      name: 'PureView',
      isFolder: true,
      bytes: Uint8List(0),
    ),
    'folder_pr': (
      parentId: 'folder_ps',
      name: 'PureRead',
      isFolder: true,
      bytes: Uint8List(0),
    ),
  };
  int _seq = 1;
  final Map<String, ({String? existingId, String parentId, String name})>
      _sessions = {};
  final List<String> deletedIds = [];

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

    if (req.method == 'GET' && path == '/drive/v3/about') {
      _json(req, 200, {
        'user': {'emailAddress': 'dup@test.dev'},
      });
      return;
    }

    if (req.method == 'GET' && path == '/drive/v3/files') {
      final query = q['q'] ?? '';
      final parentMatch = RegExp(r"'([^']+)' in parents").firstMatch(query);
      final nameMatch = RegExp(r"name = '([^']+)'").firstMatch(query);
      final wantFolder = query.contains(
        "mimeType = 'application/vnd.google-apps.folder'",
      );
      final wantNonFolder = query.contains(
        "mimeType != 'application/vnd.google-apps.folder'",
      );
      final parentId = parentMatch?.group(1) ?? '';
      final name = nameMatch?.group(1) ?? '';

      final matched = <Map<String, dynamic>>[];
      for (final e in items.entries) {
        if (parentId.isNotEmpty && e.value.parentId != parentId) continue;
        if (name.isNotEmpty && e.value.name != name) continue;
        if (wantFolder && !e.value.isFolder) continue;
        if (wantNonFolder && e.value.isFolder) continue;
        matched.add({
          'id': e.key,
          'name': e.value.name,
          'mimeType': e.value.isFolder
              ? 'application/vnd.google-apps.folder'
              : 'application/octet-stream',
        });
      }
      _json(req, 200, {'files': matched});
      return;
    }

    if (req.method == 'POST' && path == '/drive/v3/files') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final fid = 'dir_${_seq++}';
      final parents = (body['parents'] as List?) ?? const ['root'];
      items[fid] = (
        parentId: '${parents.first}',
        name: '${body['name']}',
        isFolder: true,
        bytes: Uint8List(0),
      );
      _json(req, 200, {'id': fid, 'name': body['name']});
      return;
    }

    if (req.method == 'GET' &&
        path.startsWith('/drive/v3/files/') &&
        q['alt'] == 'media') {
      final id = path.substring('/drive/v3/files/'.length);
      final item = items[id];
      if (item == null) {
        _json(req, 404, {'error': {'message': 'Not found'}});
        return;
      }
      req.response
        ..statusCode = 200
        ..contentLength = item.bytes.length
        ..add(item.bytes);
      await req.response.close();
      return;
    }

    if (req.method == 'DELETE' && path.startsWith('/drive/v3/files/')) {
      final id = path.substring('/drive/v3/files/'.length);
      items.remove(id);
      deletedIds.add(id);
      req.response
        ..statusCode = 204
        ..close();
      return;
    }

    if ((req.method == 'PATCH' || req.method == 'POST') &&
        path.startsWith('/upload/drive/v3/files')) {
      final bodyText = await utf8.decoder.bind(req).join();
      final metaJson = bodyText.trim().isEmpty
          ? const <String, dynamic>{}
          : jsonDecode(bodyText) as Map;
      String? existingId;
      String parentId = 'root';
      if (req.method == 'PATCH') {
        existingId = path.substring('/upload/drive/v3/files/'.length);
        parentId = items[existingId]!.parentId;
      } else {
        final parents = (metaJson['parents'] as List?) ?? const ['root'];
        parentId = '${parents.first}';
      }
      final sid = 's_${_seq++}';
      _sessions[sid] = (
        existingId: existingId,
        parentId: parentId,
        name: '${metaJson['name'] ?? items[existingId]?.name ?? 'file'}',
      );
      req.response
        ..statusCode = 200
        ..headers.set(HttpHeaders.locationHeader, '$baseUrl/resumable/$sid');
      await req.response.close();
      return;
    }

    if (req.method == 'PUT' && path.startsWith('/resumable/')) {
      final sid = path.substring('/resumable/'.length);
      final sess = _sessions[sid]!;
      final builder = BytesBuilder(copy: false);
      await for (final chunk in req) {
        builder.add(chunk);
      }
      final data = builder.takeBytes();
      final id = sess.existingId ?? 'f_${_seq++}';
      items[id] = (
        parentId: sess.parentId,
        name: sess.name,
        isFolder: false,
        bytes: data,
      );
      _json(req, 200, {'id': id, 'name': sess.name, 'size': '${data.length}'});
      return;
    }

    _json(req, 404, {'error': {'message': 'Unhandled $path'}});
  }

  void _json(HttpRequest req, int status, Map<String, dynamic> data) {
    final encoded = utf8.encode(jsonEncode(data));
    req.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..contentLength = encoded.length
      ..add(encoded)
      ..close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    HttpOverrides.global = null;
  });

  group('1. Mixed PureCloud + Direct Drive real-time pull & hot-refresh', () {
    late Directory phoneDir;
    late Directory pcDir;
    late Directory credsDir;
    late _SharedCloudDrive sharedDrive;
    late _MixedModePureCloudServer pureCloudServer;

    setUp(() async {
      phoneDir = await Directory.systemTemp.createTemp('pn_phone_vault_');
      pcDir = await Directory.systemTemp.createTemp('pn_pc_vault_');
      credsDir = await Directory.systemTemp.createTemp('pn_creds_');
      sharedDrive = _SharedCloudDrive();
      pureCloudServer = _MixedModePureCloudServer(sharedDrive);
      await pureCloudServer.start();
    });

    tearDown(() async {
      await pureCloudServer.close();
      for (final d in [phoneDir, pcDir, credsDir]) {
        if (d.existsSync()) {
          try {
            await d.delete(recursive: true);
          } catch (_) {}
        }
      }
    });

    test(
      'Desktop in PureCloud mode automatically detects & hot-refreshes notes + calendar pushed by Mobile in Direct mode without /v1/sync/notify',
      () async {
        final pcFs = DirectoryVaultFs(pcDir);
        final pcRepo = VaultRepository(pcFs);
        await pcRepo.init();
        final pcLib = LibraryController(pcRepo);
        await pcLib.refresh();

        final pcSettings = _MemSettings(pcDir.path);
        final pcSync = PureCloudRealtimeSyncService(
          libraryProvider: () => pcLib,
          settings: pcSettings,
          directCredentialsStore: DirectCredentialsStore(
            supportDirProvider: () async => credsDir,
            useDpapiOverride: false,
          ),
          configLoader: () async => CloudGlassBridgeConfig(
            baseUrl: pureCloudServer.baseUrl,
            useCompanionV1: true,
            vaultSyncRoot: '/gdrive/Pure Series/PureNote',
          ),
          debounceDuration: const Duration(milliseconds: 80),
          directPollInterval: const Duration(milliseconds: 160),
          watchTimeoutMs: 180,
        );
        addTearDown(() {
          pcSync.dispose();
          pcLib.dispose();
        });

        // Start desktop PureCloud sync (initial baseline on empty cloud).
        await pcSync.start(allowInTest: true);
        for (var i = 0;
            i < 30 && (pcSync.lastSyncedAt == null || pcSync.isSyncing);
            i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }

        // Simulate stale OpenList directory cache on desktop PureCloud until
        // `refreshDirectoryCacheBestEffort` (`GET /v1/fs/list?refresh=1`) runs!
        pureCloudServer.simulateStaleManifestCacheUntilRefreshed = true;
        final initialPureCloudRev = pureCloudServer.purenoteRevision;

        // Mobile writes a new book, note, and calendar event directly to the
        // cloud drive (Direct mode -> NEVER calls PureCloud `/v1/sync/notify`!).
        final phoneFs = DirectoryVaultFs(phoneDir);
        final phoneRepo = VaultRepository(phoneFs);
        await phoneRepo.init();
        await phoneRepo.createNotebook('内科学笔记');
        final createdNote = await phoneRepo.createNote(
          '内科学笔记',
          title: '手机直连同步测试',
        );
        await phoneRepo.saveNote(
          relativePath: createdNote.relativePath,
          expectedHash: (await phoneRepo.readNote(createdNote.relativePath)).hash,
          title: '手机直连同步测试',
          html: '<p>这行内容由手机直连网盘上传，未经过电脑 PureCloud 通知接口。</p>',
          starred: false,
        );
        final targetDay = CalendarDay(2026, 12, 2);
        final phoneCal = LibraryController(phoneRepo);
        await phoneCal.calendar.save(
          CalendarEvent(
            id: newId(),
            title: '明日专家门诊查房',
            date: targetDay,
            allDay: true,
          ),
        );
        phoneCal.dispose();

        final phoneSyncer = CloudGlassVaultSync(
          fs: phoneFs,
          backend: _DirectSharedBackend(sharedDrive),
        );
        final phoneReport = await phoneSyncer.sync();
        expect(phoneReport.uploaded, greaterThan(0));
        // Confirm PureCloud's own revision did NOT increment!
        expect(pureCloudServer.purenoteRevision, equals(initialPureCloudRev));

        // Wait briefly for desktop's mixed-mode fallback poll to refresh cache,
        // pull the updated manifest, and hot-refresh LibraryController + CalendarController!
        for (var i = 0; i < 30; i++) {
          if (pcLib.allBooks.any((b) => b.name == '内科学笔记') &&
              pcLib.calendar.on(targetDay).isNotEmpty) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }

        expect(pureCloudServer.refreshListCalls, greaterThan(0));
        expect(
          pcLib.allBooks.map((b) => b.name),
          contains('内科学笔记'),
        );
        final pulledEntries = await pcRepo.entriesIn('内科学笔记');
        expect(pulledEntries.map((e) => e.title), contains('手机直连同步测试'));
        expect(
          pcLib.calendar.on(targetDay).map((e) => e.title),
          contains('明日专家门诊查房'),
        );
      },
    );

    test(
      'probeConnection() does not prematurely advance _lastRemoteRevision before initial syncNow, and flushPendingLocalChanges pushes debounced edits without stopping watch loop',
      () async {
        // Pre-populate cloud via phone and bump PureCloud revision to 9.
        final phoneFs = DirectoryVaultFs(phoneDir);
        final phoneRepo = VaultRepository(phoneFs);
        await phoneRepo.init();
        await phoneRepo.createNotebook('冷启动测试');
        await CloudGlassVaultSync(
          fs: phoneFs,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();
        pureCloudServer.purenoteRevision = 9;

        final pcFs = DirectoryVaultFs(pcDir);
        final pcRepo = VaultRepository(pcFs);
        await pcRepo.init();
        final pcLib = LibraryController(pcRepo);
        final pcSettings = _MemSettings(pcDir.path);
        final pcSync = PureCloudRealtimeSyncService(
          libraryProvider: () => pcLib,
          settings: pcSettings,
          directCredentialsStore: DirectCredentialsStore(
            supportDirProvider: () async => credsDir,
            useDpapiOverride: false,
          ),
          configLoader: () async => CloudGlassBridgeConfig(
            baseUrl: pureCloudServer.baseUrl,
            useCompanionV1: true,
            vaultSyncRoot: '/gdrive/Pure Series/PureNote',
          ),
          debounceDuration: const Duration(seconds: 10),
          directPollInterval: const Duration(milliseconds: 200),
          watchTimeoutMs: 200,
        );
        addTearDown(() {
          pcSync.dispose();
          pcLib.dispose();
        });

        // Calling probeConnection() first must NOT swallow rev 9 before syncNow runs.
        await pcSync.probeConnection();
        await pcSync.start(allowInTest: true);

        for (var i = 0; i < 25; i++) {
          if (pcLib.allBooks.any((b) => b.name == '冷启动测试')) break;
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }
        expect(pcLib.allBooks.map((b) => b.name), contains('冷启动测试'));

        // Create a local note with a long 10s debounce, then simulate Windows
        // minimize via flushPendingLocalChanges() -> flushes immediately!
        await pcRepo.createNote('冷启动测试', title: '最小化立即冲刷');
        expect(pcSync.visualState, PureNoteSyncVisualState.silentSyncing);
        pcSync.flushPendingLocalChanges();

        for (var i = 0; i < 25; i++) {
          if (sharedDrive.files.keys.any((k) => k.endsWith('.blob')) &&
              !pcSync.hasPendingChanges &&
              !pcSync.isSyncing) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }
        expect(pcSync.visualState, PureNoteSyncVisualState.synced);
      },
    );
  });

  group('2. Duplicate manifest resolution, Direct auth expiry & offline recovery', () {
    test(
      'GoogleDriveDirectBackend picks highest-revision manifest when duplicate _recording_sync_manifest.json copies exist and cleans up stale duplicates on write',
      () async {
        final dupServer = _DuplicateManifestDriveServer();
        await dupServer.start();
        addTearDown(dupServer.close);

        final oldManifest = utf8.encode(
          jsonEncode({
            'version': 1,
            'revision': 2,
            'updatedAtMs': 1000,
            'emptyDirs': ['StaleBook'],
            'files': const <String, dynamic>{},
          }),
        );
        final latestManifest = utf8.encode(
          jsonEncode({
            'version': 1,
            'revision': 7,
            'updatedAtMs': 9000,
            'emptyDirs': ['LatestBook'],
            'files': const <String, dynamic>{},
          }),
        );
        // Put stale manifest FIRST in server map so naive `pageSize=1` would read rev 2!
        dupServer.items['dup_old'] = (
          parentId: 'folder_pn',
          name: '_recording_sync_manifest.json',
          isFolder: false,
          bytes: Uint8List.fromList(oldManifest),
        );
        dupServer.items['dup_new'] = (
          parentId: 'folder_pn',
          name: '_recording_sync_manifest.json',
          isFolder: false,
          bytes: Uint8List.fromList(latestManifest),
        );

        final gClient = GoogleDriveClient(
          apiBaseUrl: dupServer.baseUrl,
          uploadBaseUrl: dupServer.baseUrl,
        );
        final backend = GoogleDriveDirectBackend(
          client: gClient,
          credentials: const GoogleDirectCredentials(
            clientId: 'cid',
            token: GoogleOAuthToken(
              accessToken: 'valid_tok',
              refreshToken: 'rtok',
              expiresAtMs: 4102444800000,
            ),
          ),
        );
        addTearDown(backend.close);

        final vaultDir = await Directory.systemTemp.createTemp('pn_dup_manifest_');
        addTearDown(() => vaultDir.delete(recursive: true));
        final fs = DirectoryVaultFs(vaultDir);
        await fs.ensureDir('LocalBook');

        final report = await CloudGlassVaultSync(fs: fs, backend: backend).sync();
        // Must have read rev 7 (creating `LatestBook`, NOT `StaleBook`) and committed rev 8!
        expect(report.manifestRevision, equals(8));
        expect(await fs.exists('LatestBook'), isTrue);
        expect(await fs.exists('StaleBook'), isFalse);
        // Writing the new manifest must also purge the duplicate copy!
        expect(dupServer.deletedIds, isNotEmpty);
      },
    );

    test(
      'Direct mode polling surfaces expired Cookie/Token immediately instead of swallowing errors, and auto-pushes offline local edits once network recovers',
      () async {
        final dir = await Directory.systemTemp.createTemp('pn_direct_poll_');
        final credsDir = await Directory.systemTemp.createTemp('pn_direct_creds_');
        addTearDown(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
          if (credsDir.existsSync()) await credsDir.delete(recursive: true);
        });

        final sharedDrive = _SharedCloudDrive();
        final fs = DirectoryVaultFs(dir);
        final repo = VaultRepository(fs);
        await repo.init();
        final lib = LibraryController(repo);
        final settings = _MemSettings(dir.path)
          ..pureNoteSyncMode = PureNoteSyncMode.quark.storageValue;

        final credsStore = DirectCredentialsStore(
          supportDirProvider: () async => credsDir,
          useDpapiOverride: false,
        );
        await credsStore.updateQuark(
          const QuarkDirectCredentials(cookie: 'SID=valid', nickname: '测试账号'),
        );

        final syncSvc = PureCloudRealtimeSyncService(
          libraryProvider: () => lib,
          settings: settings,
          directCredentialsStore: credsStore,
          directBackendFactory: (mode, _) =>
              _DirectSharedBackend(sharedDrive, mode: mode),
          debounceDuration: const Duration(milliseconds: 60),
          directPollInterval: const Duration(milliseconds: 100),
        );
        addTearDown(() {
          syncSvc.dispose();
          lib.dispose();
        });

        await syncSvc.start(allowInTest: true);
        for (var i = 0;
            i < 30 && (syncSvc.lastSyncedAt == null || syncSvc.isSyncing);
            i++) {
          await Future<void>.delayed(const Duration(milliseconds: 60));
        }
        expect(syncSvc.visualState, PureNoteSyncVisualState.synced);

        // 1) Simulate Quark Cookie expiration during background polling:
        sharedDrive.failNextAuth = true;
        for (var i = 0; i < 20 && !syncSvc.isAuthError; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 60));
        }
        expect(syncSvc.isAuthError, isTrue);
        expect(syncSvc.visualState, PureNoteSyncVisualState.error);
        expect(syncSvc.compactStatusLabel(zh: true), equals('登录已过期'));
        expect(syncSvc.lastError, contains('登录已过期'));

        // 2) Simulate network outage while user creates a new note offline:
        sharedDrive.failNextAuth = false;
        sharedDrive.failNetwork = true;
        await repo.createNotebook('离线书本');
        await repo.createNote('离线书本', title: '断网期间记录');
        await Future<void>.delayed(const Duration(milliseconds: 220));
        expect(syncSvc.hasPendingChanges, isTrue);

        // 3) Network recovers (remote manifest did NOT change, so only local dirty flag can trigger upload):
        sharedDrive.failNetwork = false;
        for (var i = 0; i < 30; i++) {
          if (syncSvc.visualState == PureNoteSyncVisualState.synced &&
              !syncSvc.hasPendingChanges) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }
        expect(syncSvc.visualState, PureNoteSyncVisualState.synced);
        final manifestRaw =
            sharedDrive.files['Pure Series/PureNote/_recording_sync_manifest.json'];
        expect(manifestRaw, isNotNull);
        final manifestJson = jsonDecode(utf8.decode(manifestRaw!)) as Map;
        expect(
          (manifestJson['files'] as Map).keys.any((k) => '$k'.contains('离线书本/')),
          isTrue,
        );
      },
    );
  });

  group('3. Three-way baseline across channel switches & emptyDirs deletion propagation', () {
    test(
      'Switching same device between PureCloud (/gdrive/Pure Series/PureNote) and Direct Google Drive preserves 3-way baseline so deleted notes NEVER resurrect, while distinct vaultId safely unions',
      () async {
        final devDir = await Directory.systemTemp.createTemp('pn_switch_dev_');
        final peerDir = await Directory.systemTemp.createTemp('pn_switch_peer_');
        final sharedDrive = _SharedCloudDrive();
        final pcServer = _MixedModePureCloudServer(sharedDrive);
        await pcServer.start();
        addTearDown(() async {
          await pcServer.close();
          if (devDir.existsSync()) await devDir.delete(recursive: true);
          if (peerDir.existsSync()) await peerDir.delete(recursive: true);
        });

        final devFs = DirectoryVaultFs(devDir);
        final devRepo = VaultRepository(devFs);
        await devRepo.init();
        await devRepo.createNotebook('药理学');
        final noteA = await devRepo.createNote('药理学', title: '抗生素总论');
        final noteB = await devRepo.createNote('药理学', title: 'β受体阻滞剂');

        // Step 1: Sync device via PureCloud Hub (`/gdrive/Pure Series/PureNote`).
        final bridgeClient = CloudGlassBridgeClient(
          config: CloudGlassBridgeConfig(
            baseUrl: pcServer.baseUrl,
            useCompanionV1: true,
            vaultSyncRoot: '/gdrive/Pure Series/PureNote',
          ),
        );
        await CloudGlassVaultSync(fs: devFs, client: bridgeClient).sync();
        bridgeClient.close();

        // Simulate legacy manifest without `vaultId` to prove even pre-upgrade
        // manifests preserve baseline via canonical path key!
        final mKey = 'Pure Series/PureNote/_recording_sync_manifest.json';
        final legacyMap =
            jsonDecode(utf8.decode(sharedDrive.files[mKey]!)) as Map<String, dynamic>;
        legacyMap.remove('vaultId');
        sharedDrive.files[mKey] = Uint8List.fromList(utf8.encode(jsonEncode(legacyMap)));

        // Step 2: Peer deletes `noteB` on cloud; local user deletes `noteA` locally,
        // THEN switches the same device to Direct Google Drive (`google_drive:/Pure Note`)!
        final peerFs = DirectoryVaultFs(peerDir);
        await CloudGlassVaultSync(
          fs: peerFs,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();
        await peerFs.delete(noteB.relativePath);
        await CloudGlassVaultSync(
          fs: peerFs,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();

        await devFs.delete(noteA.relativePath);
        await CloudGlassVaultSync(
          fs: devFs,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();

        // Neither `noteA` nor `noteB` may resurrect!
        expect(await devFs.exists(noteA.relativePath), isFalse);
        expect(await devFs.exists(noteB.relativePath), isFalse);
        final afterManifest =
            jsonDecode(utf8.decode(sharedDrive.files[mKey]!)) as Map<String, dynamic>;
        expect((afterManifest['files'] as Map).containsKey(noteA.relativePath), isFalse);
        expect((afterManifest['files'] as Map).containsKey(noteB.relativePath), isFalse);

        // Step 3: Switching to a completely different cloud vault (different `vaultId`)
        // on a distinct foreign drive must safely reset baseline and union both vaults!
        final localKeep = await devRepo.createNote('药理学', title: '本地独有笔记');
        await CloudGlassVaultSync(
          fs: devFs,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();

        final foreignDrive = _SharedCloudDrive();
        final foreignPeerDir =
            await Directory.systemTemp.createTemp('pn_foreign_peer_');
        addTearDown(() async {
          if (foreignPeerDir.existsSync()) {
            await foreignPeerDir.delete(recursive: true);
          }
        });
        final foreignFs = DirectoryVaultFs(foreignPeerDir);
        await foreignFs.ensureDir('外院资料');
        await foreignFs.writeStringAtomic('外院资料/指南.md', '# 外院指南\n');
        await CloudGlassVaultSync(
          fs: foreignFs,
          backend: _DirectSharedBackend(foreignDrive),
        ).sync();

        await CloudGlassVaultSync(
          fs: devFs,
          backend: _DirectSharedBackend(foreignDrive),
        ).sync();
        expect(await devFs.exists(localKeep.relativePath), isTrue);
        expect(await devFs.exists('外院资料/指南.md'), isTrue);
      },
    );

    test(
      'Empty folders (emptyDirs) & deleted whole books propagate 3-way deletions cleanly without resurrecting, and Trash restore recreates missing parent book',
      () async {
        final dirA = await Directory.systemTemp.createTemp('pn_empty_a_');
        final dirB = await Directory.systemTemp.createTemp('pn_empty_b_');
        addTearDown(() async {
          if (dirA.existsSync()) await dirA.delete(recursive: true);
          if (dirB.existsSync()) await dirB.delete(recursive: true);
        });

        final sharedDrive = _SharedCloudDrive();
        final fsA = DirectoryVaultFs(dirA);
        final repoA = VaultRepository(fsA);
        await repoA.init();

        final fsB = DirectoryVaultFs(dirB);
        final repoB = VaultRepository(fsB);
        await repoB.init();
        final libB = LibraryController(repoB);
        addTearDown(libB.dispose);

        // Device A creates an empty book `待删空书本` and a populated book `整本删除测试/笔记1.md`.
        await repoA.createNotebook('待删空书本');
        await repoA.createNotebook('整本删除测试');
        final ch1 = await repoA.createNote('整本删除测试', title: '第一章');

        await CloudGlassVaultSync(
          fs: fsA,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();
        await CloudGlassVaultSync(
          fs: fsB,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();
        await libB.refreshExternal();
        await libB.openBook('整本删除测试');

        expect(await fsB.exists('待删空书本'), isTrue);
        expect(await fsB.exists('整本删除测试'), isTrue);
        expect(libB.activeNotebook, equals('整本删除测试'));

        // Device A deletes BOTH `待删空书本` and the entire `整本删除测试` book,
        // and creates a brand-new empty book `新增空书本`.
        await repoA.trashNotebook('待删空书本');
        await repoA.trashNotebook('整本删除测试');
        await repoA.createNotebook('新增空书本');

        await CloudGlassVaultSync(
          fs: fsA,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();

        // Device B syncs: both deleted books must vanish from disk & bookshelf,
        // `libB.activeNotebook` must gracefully fall back to null, and `新增空书本` appears!
        final repB = await CloudGlassVaultSync(
          fs: fsB,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();
        await PureCloudRealtimeSyncService.dispatchModuleHotRefresh(
          report: repB,
          library: libB,
        );

        expect(await fsB.exists('待删空书本'), isFalse);
        expect(await fsB.exists('整本删除测试'), isFalse);
        expect(await fsB.exists('新增空书本'), isTrue);
        expect(libB.activeNotebook, isNull);
        expect(libB.allBooks.map((b) => b.name), contains('新增空书本'));
        expect(libB.allBooks.map((b) => b.name), isNot(contains('待删空书本')));
        expect(libB.allBooks.map((b) => b.name), isNot(contains('整本删除测试')));

        // Syncing A again must NOT see `待删空书本` or `整本删除测试` resurrected!
        await CloudGlassVaultSync(
          fs: fsA,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();
        expect(await fsA.exists('待删空书本'), isFalse);
        expect(await fsA.exists('整本删除测试'), isFalse);

        // Restoring the archived note from B's Trash recreates `整本删除测试` parent dir cleanly!
        final trashItems = await repoB.trash();
        final archivedNote = trashItems.firstWhere(
          (t) => t.originalPath == ch1.relativePath,
        );
        await repoB.restoreTrash(archivedNote.id);
        expect(await fsB.exists(ch1.relativePath), isTrue);
      },
    );
  });

  group('4. Concurrent commit guard safety & clean Trash invariants', () {
    test(
      'Step 7 concurrent blob download failure preserves old baseline and defers retry instead of deleting peer file on next sync; internal .recording updates do not pollute Trash',
      () async {
        final dirA = await Directory.systemTemp.createTemp('pn_conc_a_');
        final dirB = await Directory.systemTemp.createTemp('pn_conc_b_');
        addTearDown(() async {
          if (dirA.existsSync()) await dirA.delete(recursive: true);
          if (dirB.existsSync()) await dirB.delete(recursive: true);
        });

        final sharedDrive = _SharedCloudDrive();
        final fsA = DirectoryVaultFs(dirA);
        final repoA = VaultRepository(fsA);
        await repoA.init();
        await repoA.createNotebook('并发测试');
        await repoA.createNote('并发测试', title: '初始笔记');

        final fsB = DirectoryVaultFs(dirB);
        final repoB = VaultRepository(fsB);
        await repoB.init();

        await CloudGlassVaultSync(
          fs: fsA,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();
        await CloudGlassVaultSync(
          fs: fsB,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();

        // Prepare a concurrent peer commit that lands mid-upload while A is uploading `a_new.md`,
        // AND inject a transient read failure when A tries to fetch `peer_mid.md`'s blob in Step 7!
        await fsA.writeStringAtomic('并发测试/a_new.md', '# A 新增\n');
        final peerBlobBytes = Uint8List.fromList(utf8.encode('# B 并发新增\n'));
        final peerSha = sha256Bytes(peerBlobBytes);

        var injectedMidCommit = false;
        sharedDrive.onBeforeWrite = (relPath) async {
          if (!injectedMidCommit && relPath.startsWith('objects/')) {
            injectedMidCommit = true;
            sharedDrive.files['Pure Series/PureNote/objects/$peerSha.blob'] =
                peerBlobBytes;
            final mKey = 'Pure Series/PureNote/_recording_sync_manifest.json';
            final cur =
                jsonDecode(utf8.decode(sharedDrive.files[mKey]!))
                    as Map<String, dynamic>;
            final files = Map<String, dynamic>.from(cur['files'] as Map);
            files['并发测试/peer_mid.md'] = {
              'sha256': peerSha,
              'size': peerBlobBytes.length,
              'modifiedMs': DateTime.now().millisecondsSinceEpoch,
            };
            cur['revision'] = ((cur['revision'] as num).toInt()) + 1;
            cur['files'] = files;
            sharedDrive.files[mKey] = Uint8List.fromList(
              utf8.encode(jsonEncode(cur)),
            );
            // Force transient blob download failure in Step 7!
            sharedDrive.failReadOncePath = 'objects/$peerSha.blob';
          }
        };

        final firstReport = await CloudGlassVaultSync(
          fs: fsA,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();
        sharedDrive.onBeforeWrite = null;

        expect(firstReport.hasDeferredChanges, isTrue);
        expect(
          firstReport.deferredModifiedFiles,
          contains('并发测试/peer_mid.md'),
        );
        expect(await fsA.exists('并发测试/peer_mid.md'), isFalse);

        // Next sync MUST pull `并发测试/peer_mid.md` safely instead of deleting it!
        await CloudGlassVaultSync(
          fs: fsA,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();
        expect(await fsA.exists('并发测试/peer_mid.md'), isTrue);
        expect(
          await fsA.readString('并发测试/peer_mid.md'),
          equals('# B 并发新增\n'),
        );

        // Confirm internal `.recording/hierarchy.json` updates did NOT create Trash clutter!
        final trashB = await repoB.trash();
        expect(
          trashB.where((t) => t.originalPath.startsWith('.recording/')),
          isEmpty,
        );
      },
    );
  });

  group('5. Silent zero-distraction sync status UI & legacy label cleanup', () {
    late Directory dir;
    late Directory credsDir;
    late _SharedCloudDrive sharedDrive;
    late VaultRepository repo;
    late _FastLibrary lib;
    late VaultServer server;
    late _MemSettings settings;
    late DirectCredentialsStore credsStore;
    late PureNoteMirrorService mirror;
    late PureCloudRealtimeSyncService syncSvc;
    late AppHost host;
    Completer<void>? hangReadCompleter;

    setUp(() async {
      hangReadCompleter = null;
      dir = await Directory.systemTemp.createTemp('pn_ui_status_');
      credsDir = await Directory.systemTemp.createTemp('pn_ui_creds_');
      sharedDrive = _SharedCloudDrive();
      final fs = _MemVaultFs();
      repo = VaultRepository(fs);
      lib = _FastLibrary(repo);
      server = VaultServer(fs);
      settings = _MemSettings(dir.path)
        ..pureNoteSyncMode = PureNoteSyncMode.quark.storageValue;

      credsStore = DirectCredentialsStore(
        supportDirProvider: () async => credsDir,
        useDpapiOverride: false,
      );
      await credsStore.updateQuark(
        const QuarkDirectCredentials(cookie: 'SID=ok', nickname: '静默测试'),
      );

      mirror = PureNoteMirrorService(
        repoProvider: () => repo,
        settings: settings,
        supportDirProvider: () async => credsDir,
        bridgeConfigLoader: () async => null,
        useDpapiOverride: false,
      );
      await mirror.ensureLoaded();

      syncSvc = PureCloudRealtimeSyncService(
        libraryProvider: () => lib,
        settings: settings,
        directCredentialsStore: credsStore,
        directBackendFactory: (mode, _) => _DirectSharedBackend(
          sharedDrive,
          mode: mode,
          hangCompleter: hangReadCompleter,
        ),
      );
      await syncSvc.syncNow(silent: true);

      host = AppHost(
        library: lib,
        settings: settings,
        server: server,
        secrets: _MemSecrets(),
        cloudMirror: mirror,
        pureCloudSync: syncSvc,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        onSettingsChanged: () async {},
      );
    });

    tearDown(() async {
      final pending = hangReadCompleter;
      if (pending != null && !pending.isCompleted) {
        pending.complete();
      }
      host.dispose();
      mirror.dispose();
      server.stop();
      lib.dispose();
      for (final d in [dir, credsDir]) {
        if (d.existsSync()) {
          try {
            await d.delete(recursive: true);
          } catch (_) {}
        }
      }
    });

    testWidgets(
      'Home (AppShell & HomePage) contains zero SyncStatusPill or flickering sync widgets, while SettingsPage surfaces full silent sync status, last synced time, auth expiry & retry without spinner spam',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(430, 920);
        await tester.binding.setSurfaceSize(const Size(430, 920));
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });

        Widget wrap(Widget child) => MaterialApp(
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: recordingTheme(Brightness.light),
          home: child,
        );

        // 1) Pure Home on AppShell must NOT show any SyncStatusPill, spinner, or sync text!
        await tester.pumpWidget(wrap(AppShell(library: lib, host: host)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        expect(find.byKey(const ValueKey('top-sync-status-pill')), findsNothing);
        expect(find.byKey(const ValueKey('home-sync-status-pill')), findsNothing);
        expect(find.textContaining('已同步'), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(find.textContaining('CloudGlass'), findsNothing);
        expect(find.textContaining('Recording'), findsNothing);

        // 2) Verify StudioBrandSeal renders `PureNote`, never `Recording`.
        await tester.pumpWidget(wrap(const Scaffold(body: StudioBrandSeal())));
        await tester.pumpAndSettle();
        expect(find.text('PureNote'), findsOneWidget);
        expect(find.text('Recording'), findsNothing);

        // 3) Mount SettingsPage during an in-flight SILENT background sync:
        // Must show calm `同步中` label AND top-level `最近同步：` meta WITHOUT opening advanced fold,
        // and WITHOUT CircularProgressIndicator or LinearProgressIndicator!
        final activeHang = Completer<void>();
        hangReadCompleter = activeHang;
        final silentFuture = syncSvc.syncNow(silent: true);
        await tester.pump();
        await tester.pumpWidget(wrap(SettingsPage(host: host)));
        await tester.pumpAndSettle();

        expect(syncSvc.isSilentSyncing, isTrue);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(find.textContaining('同步中'), findsWidgets);
        expect(
          find.byKey(const ValueKey('purecloud-sync-meta')),
          findsOneWidget,
        );
        expect(find.textContaining('最近同步：'), findsOneWidget);

        // Trigger auth expiration when releasing the silent sync -> prominent `登录已过期` + `重新登录` button + error detail in Settings!
        sharedDrive.failNextAuth = true;
        activeHang.complete();
        await silentFuture;
        hangReadCompleter = null;
        await tester.pumpAndSettle();

        expect(find.text('登录已过期'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('settings-sync-reauth-btn')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('settings-sync-error-banner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('purecloud-sync-now-btn')),
          findsOneWidget,
        );

        // 4) Even when auth is expired, Home (AppShell) remains 100% clean with zero sync pill clutter!
        await tester.pumpWidget(wrap(AppShell(library: lib, host: host)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byKey(const ValueKey('top-sync-status-pill')), findsNothing);
        expect(find.byKey(const ValueKey('home-sync-status-pill')), findsNothing);
        expect(find.text('登录已过期'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'English SettingsPage renders Remote Sync / Auto Sync cleanly with zero untranslated Chinese labels, and CalendarPage silent sync does not flash LinearProgressIndicator',
      (tester) async {
        settings.language = 'en';
        await lib.calendar.save(
          CalendarEvent(
            id: newId(),
            title: 'Morning Grand Rounds',
            date: CalendarDay(2026, 12, 1),
            allDay: true,
          ),
        );

        Widget wrapEn(Widget child) => MaterialApp(
          locale: const Locale('en'),
          supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: recordingTheme(Brightness.light),
          home: child,
        );

        await tester.pumpWidget(wrapEn(SettingsPage(host: host)));
        await tester.pumpAndSettle();

        expect(find.text('Drive sync'), findsOneWidget);
        expect(find.text('Auto Sync'), findsOneWidget);
        expect(find.text('远程同步'), findsNothing);
        expect(find.text('自动同步'), findsNothing);

        await tester.pumpWidget(
          wrapEn(
            CalendarPage(controller: lib.calendar, settings: settings),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(LinearProgressIndicator), findsNothing);

        // Background silent refresh must NOT flip `loading = true` or flash LinearProgressIndicator.
        var sawLoadingDuringSilentRefresh = false;
        void checkLoading() {
          if (lib.calendar.loading) sawLoadingDuringSilentRefresh = true;
        }

        lib.calendar.addListener(checkLoading);
        await lib.calendar.refresh(silent: true);
        lib.calendar.removeListener(checkLoading);
        expect(sawLoadingDuringSilentRefresh, isFalse);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });

  group('6. Deep review regressions: account-switch safety, atomic manifest recovery & nested .recording hygiene', () {
    test(
      'Same-transport switch to a different account (legacy vaultId-less manifest OR distinct vaultId with coincidental identical note) NEVER deletes local notes, and WebDAV server URLs isolate syncRootId while canonicalizing cleanly',
      () async {
        final localDir = await Directory.systemTemp.createTemp('pn_acct_local_');
        final otherLegacyDir =
            await Directory.systemTemp.createTemp('pn_acct_other_legacy_');
        final otherDistinctDir =
            await Directory.systemTemp.createTemp('pn_acct_other_distinct_');
        addTearDown(() async {
          for (final d in [localDir, otherLegacyDir, otherDistinctDir]) {
            if (d.existsSync()) await d.delete(recursive: true);
          }
        });

        // 1) WebDAV server URL scoping & canonicalization check:
        final davA = WebDavDirectBackend(
          credentials: const WebDavDirectCredentials(
            baseUrl: 'https://dav-a.example.com/dav',
          ),
        );
        final davB = WebDavDirectBackend(
          credentials: const WebDavDirectCredentials(
            baseUrl: 'https://dav-b.example.com/dav',
          ),
        );
        addTearDown(() {
          davA.close();
          davB.close();
        });
        expect(davA.syncRootId, isNot(equals(davB.syncRootId)));
        expect(
          canonicalizeSyncTargetKey(davA.syncRootId),
          equals(canonicalizeSyncTargetKey('/webdav/Pure Note')),
        );

        // 2) Sync 2 notes to Quark Account A (`quark:/Pure Note`).
        final driveAcctA = _SharedCloudDrive();
        final localFs = DirectoryVaultFs(localDir);
        final localRepo = VaultRepository(localFs);
        await localRepo.init();
        await localRepo.createNotebook('核心病历');
        final keep1 = await localRepo.createNote('核心病历', title: '患者甲随访');
        final keep2 = await localRepo.createNote('核心病历', title: '患者乙随访');
        await localFs.writeStringAtomic('欢迎.md', '# 欢迎使用 PureNote\n');

        await CloudGlassVaultSync(
          fs: localFs,
          backend: _DirectSharedBackend(
            driveAcctA,
            mode: PureNoteSyncMode.quark,
          ),
        ).sync();

        // 3) User switches to Quark Account B (SAME `quark:/Pure Note` syncRootId!)
        // where an older pre-vaultId client previously left a manifest with `他院笔记.md`.
        final driveAcctBLegacy = _SharedCloudDrive();
        final otherLegacyFs = DirectoryVaultFs(otherLegacyDir);
        await otherLegacyFs.writeStringAtomic('他院笔记.md', '# 旧版遗留库\n');
        await CloudGlassVaultSync(
          fs: otherLegacyFs,
          backend: _DirectSharedBackend(
            driveAcctBLegacy,
            mode: PureNoteSyncMode.quark,
          ),
        ).sync();
        const mKey = 'Pure Series/PureNote/_recording_sync_manifest.json';
        final legacyJson =
            jsonDecode(utf8.decode(driveAcctBLegacy.files[mKey]!))
                as Map<String, dynamic>;
        legacyJson.remove('vaultId');
        driveAcctBLegacy.files[mKey] = Uint8List.fromList(
          utf8.encode(jsonEncode(legacyJson)),
        );

        await CloudGlassVaultSync(
          fs: localFs,
          backend: _DirectSharedBackend(
            driveAcctBLegacy,
            mode: PureNoteSyncMode.quark,
          ),
        ).sync();

        // MUST union safely instead of deleting `keep1` & `keep2`!
        expect(await localFs.exists(keep1.relativePath), isTrue);
        expect(await localFs.exists(keep2.relativePath), isTrue);
        expect(await localFs.exists('他院笔记.md'), isTrue);
        // And the legacy manifest must now be stamped with a non-empty `vaultId`!
        final upgradedJson =
            jsonDecode(utf8.decode(driveAcctBLegacy.files[mKey]!))
                as Map<String, dynamic>;
        expect('${upgradedJson['vaultId'] ?? ''}'.isNotEmpty, isTrue);

        // 4) User switches to Quark Account C with a DISTINCT `vaultId`, even though
        // Account C coincidentally has an identical `欢迎.md` (`# 欢迎使用 PureNote\n`)!
        final driveAcctCDistinct = _SharedCloudDrive();
        final otherDistinctFs = DirectoryVaultFs(otherDistinctDir);
        await otherDistinctFs.writeStringAtomic('欢迎.md', '# 欢迎使用 PureNote\n');
        await otherDistinctFs.writeStringAtomic('账号C独有.md', '# 账号C\n');
        await CloudGlassVaultSync(
          fs: otherDistinctFs,
          backend: _DirectSharedBackend(
            driveAcctCDistinct,
            mode: PureNoteSyncMode.quark,
          ),
        ).sync();

        await CloudGlassVaultSync(
          fs: localFs,
          backend: _DirectSharedBackend(
            driveAcctCDistinct,
            mode: PureNoteSyncMode.quark,
          ),
        ).sync();

        expect(await localFs.exists(keep1.relativePath), isTrue);
        expect(await localFs.exists(keep2.relativePath), isTrue);
        expect(await localFs.exists('账号C独有.md'), isTrue);
      },
    );

    test(
      'AliyunDirectBackend recovers in-flight .purenote_tmp_* manifest during rename window and normalizes server auto_rename collisions back to canonical _recording_sync_manifest.json',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        final items = <String, ({String parentId, String name, bool isFolder, Uint8List bytes})>{
          'f_ps': (parentId: 'root', name: 'Pure Series', isFolder: true, bytes: Uint8List(0)),
          'f_pn': (parentId: 'root', name: 'Pure Note', isFolder: true, bytes: Uint8List(0)),
          'f_pv': (parentId: 'f_ps', name: 'PureView', isFolder: true, bytes: Uint8List(0)),
          'f_pr': (parentId: 'f_ps', name: 'PureRead', isFolder: true, bytes: Uint8List(0)),
          'f_obj': (parentId: 'f_pn', name: 'objects', isFolder: true, bytes: Uint8List(0)),
        };
        var seq = 1;
        var forceAutoRenameOnCreate = false;

        final tmpManifestBytes = Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'version': 1,
              'vaultId': 'vault-atomic-1',
              'revision': 5,
              'updatedAtMs': 5000,
              'emptyDirs': ['RecoveredBook'],
              'files': const <String, dynamic>{},
            }),
          ),
        );
        // Simulate mid-rename window: canonical `_recording_sync_manifest.json` is absent,
        // only `.purenote_tmp_999__recording_sync_manifest.json` is present!
        items['tmp_m'] = (
          parentId: 'f_pn',
          name: '.purenote_tmp_999__recording_sync_manifest.json',
          isFolder: false,
          bytes: tmpManifestBytes,
        );

        late final String baseUrl;
        server.listen((req) async {
          final path = req.uri.path;
          if (req.method == 'POST' && path == '/adrive/v1.0/user/getDriveInfo') {
            final enc = utf8.encode(jsonEncode({'resource_drive_id': 'drv1', 'nick_name': 'AliTester'}));
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..add(enc)
              ..close();
            return;
          }
          if (req.method == 'POST' && path == '/adrive/v1.0/openFile/list') {
            final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
            final pid = '${body['parent_file_id']}';
            final list = [
              for (final e in items.entries)
                if (e.value.parentId == pid)
                  {
                    'file_id': e.key,
                    'name': e.value.name,
                    'type': e.value.isFolder ? 'folder' : 'file',
                    'size': e.value.bytes.length,
                  },
            ];
            final enc = utf8.encode(jsonEncode({'items': list, 'next_marker': ''}));
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..add(enc)
              ..close();
            return;
          }
          if (req.method == 'POST' && path == '/adrive/v1.0/openFile/getDownloadUrl') {
            final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
            final fid = '${body['file_id']}';
            final enc = utf8.encode(jsonEncode({'url': '$baseUrl/dl/$fid'}));
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..add(enc)
              ..close();
            return;
          }
          if (req.method == 'GET' && path.startsWith('/dl/')) {
            final fid = path.substring('/dl/'.length);
            final data = items[fid]!.bytes;
            req.response
              ..statusCode = 200
              ..add(data)
              ..close();
            return;
          }
          if (req.method == 'POST' && path == '/adrive/v1.0/openFile/create') {
            final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
            final fid = 'new_${seq++}';
            final rawName = '${body['name']}';
            final finalName = forceAutoRenameOnCreate && rawName == '_recording_sync_manifest.json'
                ? '_recording_sync_manifest(1).json'
                : rawName;
            items[fid] = (
              parentId: '${body['parent_file_id']}',
              name: finalName,
              isFolder: '${body['type']}' == 'folder',
              bytes: Uint8List(0),
            );
            final enc = utf8.encode(
              jsonEncode({
                'file_id': fid,
                'upload_id': 'u_$fid',
                'file_name': finalName,
                'rapid_upload': false,
                'part_info_list': [
                  {'part_number': 1, 'upload_url': '$baseUrl/put/$fid'},
                ],
              }),
            );
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..add(enc)
              ..close();
            return;
          }
          if (req.method == 'PUT' && path.startsWith('/put/')) {
            final fid = path.substring('/put/'.length);
            final b = BytesBuilder(copy: false);
            await for (final chunk in req) {
              b.add(chunk);
            }
            final prev = items[fid]!;
            items[fid] = (
              parentId: prev.parentId,
              name: prev.name,
              isFolder: false,
              bytes: b.takeBytes(),
            );
            req.response
              ..statusCode = 200
              ..close();
            return;
          }
          if (req.method == 'POST' && path == '/adrive/v1.0/openFile/complete') {
            await utf8.decoder.bind(req).join();
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..add(utf8.encode('{}'))
              ..close();
            return;
          }
          if (req.method == 'POST' && path == '/adrive/v1.0/openFile/recyclebin/trash') {
            final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
            items.remove('${body['file_id']}');
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..add(utf8.encode('{}'))
              ..close();
            return;
          }
          if (req.method == 'POST' && path == '/adrive/v1.0/openFile/update') {
            final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
            final fid = '${body['file_id']}';
            final prev = items[fid]!;
            items[fid] = (
              parentId: prev.parentId,
              name: '${body['name']}',
              isFolder: prev.isFolder,
              bytes: prev.bytes,
            );
            req.response
              ..statusCode = 200
              ..headers.contentType = ContentType.json
              ..add(utf8.encode(jsonEncode({'file_id': fid, 'name': body['name']})))
              ..close();
            return;
          }
          req.response
            ..statusCode = 404
            ..close();
        });
        baseUrl = 'http://127.0.0.1:${server.port}';

        final client = AliyunDirectClient(
          apiBaseUrl: baseUrl,
          credentials: const AliyunDirectCredentials(
            accessToken: 'tok_ok',
            expiresAtMs: 4102444800000,
            driveId: 'drv1',
            nickname: 'AliTester',
          ),
        );
        final backend = AliyunDirectBackend(client);
        addTearDown(backend.close);

        // 1) Reading manifest during rename window recovers `.purenote_tmp_999__recording_sync_manifest.json`!
        final recovered = await backend.readNoteFileBytes(
          '_recording_sync_manifest.json',
        );
        expect(recovered, isNotNull);
        final recoveredMap = jsonDecode(utf8.decode(recovered!)) as Map;
        expect(recoveredMap['revision'], equals(5));

        // 2) First-time write that gets auto_renamed to `_recording_sync_manifest(1).json`
        // automatically cleans `.purenote_tmp_*` and renames back to `_recording_sync_manifest.json`!
        forceAutoRenameOnCreate = true;
        await backend.writeNoteFileBytes(
          '_recording_sync_manifest.json',
          utf8.encode(jsonEncode({'version': 1, 'revision': 6, 'files': {}})),
        );
        final namesInPn = [
          for (final v in items.values)
            if (v.parentId == 'f_pn' && !v.isFolder) v.name,
        ];
        expect(namesInPn, equals(['_recording_sync_manifest.json']));
      },
    );

    test(
      'Nested Book/.recording/appearance.json & Book/assets never leak into emptyDirs or Trash, clean up completely on book deletion, and Step 7 concurrent hierarchy.json preserves peer new books',
      () async {
        final dirA = await Directory.systemTemp.createTemp('pn_nested_rec_a_');
        final dirB = await Directory.systemTemp.createTemp('pn_nested_rec_b_');
        addTearDown(() async {
          if (dirA.existsSync()) await dirA.delete(recursive: true);
          if (dirB.existsSync()) await dirB.delete(recursive: true);
        });

        final sharedDrive = _SharedCloudDrive();
        final fsA = DirectoryVaultFs(dirA);
        final repoA = VaultRepository(fsA);
        await repoA.init();

        final fsB = DirectoryVaultFs(dirB);
        final repoB = VaultRepository(fsB);
        await repoB.init();

        // Create an empty book with custom icon (`外科总论/.recording/appearance.json`)
        // and an empty `外科总论/assets` folder.
        await repoA.createNotebook('外科总论');
        await repoA.appearances.saveBook(
          '外科总论',
          const VisualChoice(VisualIdentity(icon: 'book', color: 0xFF2563EB)),
        );
        await fsA.ensureDir('外科总论/assets');

        await CloudGlassVaultSync(
          fs: fsA,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();
        await CloudGlassVaultSync(
          fs: fsB,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();

        const mKey = 'Pure Series/PureNote/_recording_sync_manifest.json';
        final m1 =
            jsonDecode(utf8.decode(sharedDrive.files[mKey]!))
                as Map<String, dynamic>;
        final emptyDirs1 = (m1['emptyDirs'] as List).cast<String>();
        expect(
          emptyDirs1.any((d) => d.contains('.recording') || d.endsWith('/assets')),
          isFalse,
        );
        expect(emptyDirs1, contains('外科总论'));
        expect((await repoB.appearances.book('外科总论')).icon, equals('book'));

        // Update the book's icon on A and sync to B -> MUST NOT pollute B's Trash with `appearance.json`!
        await repoA.appearances.saveBook(
          '外科总论',
          const VisualChoice(VisualIdentity(icon: 'star', color: 0xFF16A34A)),
        );
        await CloudGlassVaultSync(
          fs: fsA,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();
        await CloudGlassVaultSync(
          fs: fsB,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();
        expect((await repoB.appearances.book('外科总论')).icon, equals('star'));
        expect(await repoB.trash(), isEmpty);

        // Also ensure empty `外科总论/assets` exists on B, then delete `外科总论` on A:
        // B must prune the empty `.recording` + `assets` auxiliary dirs and remove `外科总论` completely!
        await fsB.ensureDir('外科总论/assets');
        await repoA.trashNotebook('外科总论');
        await CloudGlassVaultSync(
          fs: fsA,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();
        await CloudGlassVaultSync(
          fs: fsB,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();
        expect(await fsB.exists('外科总论'), isFalse);
        expect(await repoB.trash(), isEmpty);

        // Step 7 concurrent `hierarchy.json` test: peer concurrently creates a starred book
        // `并发新书本/新笔记.md` while A uploads `本地书本/笔记A.md`.
        await repoA.createNotebook('本地书本');
        await repoA.createNote('本地书本', title: '笔记A');

        final peerNoteBytes = Uint8List.fromList(utf8.encode('# 同伴并发章节\n'));
        final peerNoteSha = sha256Bytes(peerNoteBytes);
        const peerBookId = '11111111-2222-4333-8444-555555555555';
        const peerNoteId = '66666666-7777-4888-8999-aaaaaaaaaaaa';
        final peerHierarchyBytes = Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'version': 1,
              'nodes': {
                '并发新书本': peerBookId,
                '并发新书本/新笔记.md': peerNoteId,
              },
              'order': {
                '': [peerBookId],
                '并发新书本': [peerNoteId],
              },
              'bookStars': [peerBookId],
            }),
          ),
        );
        final peerHierarchySha = sha256Bytes(peerHierarchyBytes);

        var injectedTreeCommit = false;
        sharedDrive.onBeforeWrite = (relPath) async {
          if (!injectedTreeCommit && relPath.startsWith('objects/')) {
            injectedTreeCommit = true;
            sharedDrive.files['Pure Series/PureNote/objects/$peerNoteSha.blob'] =
                peerNoteBytes;
            sharedDrive.files['Pure Series/PureNote/objects/$peerHierarchySha.blob'] =
                peerHierarchyBytes;
            final cur =
                jsonDecode(utf8.decode(sharedDrive.files[mKey]!))
                    as Map<String, dynamic>;
            final files = Map<String, dynamic>.from(cur['files'] as Map);
            files['并发新书本/新笔记.md'] = {
              'sha256': peerNoteSha,
              'size': peerNoteBytes.length,
              'modifiedMs': DateTime.now().millisecondsSinceEpoch,
            };
            files['.recording/hierarchy.json'] = {
              'sha256': peerHierarchySha,
              'size': peerHierarchyBytes.length,
              'modifiedMs': DateTime.now().millisecondsSinceEpoch,
            };
            cur['revision'] = ((cur['revision'] as num).toInt()) + 1;
            cur['files'] = files;
            sharedDrive.files[mKey] = Uint8List.fromList(
              utf8.encode(jsonEncode(cur)),
            );
          }
        };

        await CloudGlassVaultSync(
          fs: fsA,
          backend: _DirectSharedBackend(sharedDrive),
        ).sync();
        sharedDrive.onBeforeWrite = null;

        final mergedHierarchy =
            jsonDecode(await fsA.readString('.recording/hierarchy.json')) as Map;
        expect(
          (mergedHierarchy['nodes'] as Map)['并发新书本'],
          equals(peerBookId),
        );
        expect(
          (mergedHierarchy['bookStars'] as List),
          contains(peerBookId),
        );
      },
    );

    test(
      'PureCloud reconnect does NOT advance _lastRemoteRevision when syncNow fails transiently, retrying cleanly on the next cycle',
      () async {
        final phoneDir = await Directory.systemTemp.createTemp('pn_rev_phone_');
        final pcDir = await Directory.systemTemp.createTemp('pn_rev_pc_');
        final credsDir = await Directory.systemTemp.createTemp('pn_rev_creds_');
        final sharedDrive = _SharedCloudDrive();
        final pcServer = _MixedModePureCloudServer(sharedDrive);
        await pcServer.start();
        addTearDown(() async {
          await pcServer.close();
          for (final d in [phoneDir, pcDir, credsDir]) {
            if (d.existsSync()) await d.delete(recursive: true);
          }
        });

        final pcFs = DirectoryVaultFs(pcDir);
        final pcRepo = VaultRepository(pcFs);
        await pcRepo.init();
        final pcLib = LibraryController(pcRepo);
        await pcLib.refresh();
        final pcSettings = _MemSettings(pcDir.path);

        final pcSync = PureCloudRealtimeSyncService(
          libraryProvider: () => pcLib,
          settings: pcSettings,
          directCredentialsStore: DirectCredentialsStore(
            supportDirProvider: () async => credsDir,
            useDpapiOverride: false,
          ),
          configLoader: () async => CloudGlassBridgeConfig(
            baseUrl: pcServer.baseUrl,
            useCompanionV1: true,
            vaultSyncRoot: '/gdrive/Pure Series/PureNote',
          ),
          debounceDuration: const Duration(milliseconds: 60),
          directPollInterval: const Duration(seconds: 60),
          watchTimeoutMs: 200,
        );
        addTearDown(() {
          pcSync.dispose();
          pcLib.dispose();
        });

        await pcSync.start(allowInTest: true);
        for (var i = 0;
            i < 30 && (pcSync.lastSyncedAt == null || pcSync.isSyncing);
            i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }

        // 1) Force a disconnect on PC while Phone commits a new note & bumps PureCloud rev!
        pcServer.setOffline(true);
        for (var i = 0; i < 20 && pcSync.status?.reachable == true; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(pcSync.status?.reachable, isFalse);

        final phoneFs = DirectoryVaultFs(phoneDir);
        final phoneRepo = VaultRepository(phoneFs);
        await phoneRepo.init();
        await phoneRepo.createNotebook('断网重连防吞版本号');
        final phoneNote = await phoneRepo.createNote(
          '断网重连防吞版本号',
          title: '关键记录',
        );
        final phoneBridge = CloudGlassBridgeClient(
          config: CloudGlassBridgeConfig(
            baseUrl: pcServer.baseUrl,
            useCompanionV1: true,
            vaultSyncRoot: '/gdrive/Pure Series/PureNote',
          ),
        );
        await CloudGlassVaultSync(fs: phoneFs, client: phoneBridge).sync();
        phoneBridge.close();

        // Inject a one-time read failure on the note blob so the first reconnect `syncNow` fails!
        final mJson = jsonDecode(
          utf8.decode(
            sharedDrive.files['Pure Series/PureNote/_recording_sync_manifest.json']!,
          ),
        ) as Map;
        final noteSha =
            ((mJson['files'] as Map)[phoneNote.relativePath] as Map)['sha256']
                as String;
        sharedDrive.failReadOncePath = 'objects/$noteSha.blob';

        // Reconnect PureCloud: first `syncNow` fails transiently on `failReadOncePath`;
        // PC MUST retry automatically (even with 60s directPollInterval) because
        // `_lastRemoteRevision` was NOT prematurely advanced when `syncNow` returned null!
        pcServer.setOffline(false);
        pcSync.onAppResumed();

        for (var i = 0; i < 40; i++) {
          if (pcLib.allBooks.any((b) => b.name == '断网重连防吞版本号')) break;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(pcServer.transientBlobFailuresTriggered, equals(1));
        expect(pcLib.allBooks.map((b) => b.name), contains('断网重连防吞版本号'));
      },
    );

    test(
      '12. PureCloud /v1/health mount alignment: /quark & /aliyun do not false-alarm desktop VPN, unrelated drive warnings are isolated, and target mount auth/offline issues surface cleanly',
      () async {
        Map<String, Object?> healthJson = {};
        final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => srv.close(force: true));
        srv.listen((req) async {
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(healthJson));
          await req.response.close();
        });
        final baseUrl = 'http://127.0.0.1:${srv.port}';

        final memFs = _MemVaultFs();
        final repo = VaultRepository(memFs);
        await repo.init();
        final lib = _FastLibrary(repo);
        final settings = _MemSettings('/mem')
          ..pureCloudSyncRoot = '/quark/Pure Series/PureNote';

        final sync = PureCloudRealtimeSyncService(
          libraryProvider: () => lib,
          settings: settings,
          configLoader: () async => CloudGlassBridgeConfig(
            baseUrl: baseUrl,
            localFallbackUrl: baseUrl,
            token: 'cgb_health_align',
            vaultSyncRoot: settings.pureCloudSyncRoot,
            useCompanionV1: true,
            explicitCustomRoot: true,
          ),
          pairingSaver: (_) async {},
        );
        addTearDown(() {
          sync.dispose();
          lib.dispose();
        });

        // Case A: Sync root is /quark/Pure Series/PureNote, desktop has NO VPN (google_drive_reachable: false),
        // unrelated /aliyun is auth-expired in both drives & auth_warnings, while /quark is online (status: "work").
        healthJson = {
          'ok': true,
          'service': 'PureCloud Sync Hub',
          'google_drive_reachable': false,
          'standby_drives': ['/gdrive'],
          'revisions': {'purenote': 4},
          'bound_roots': {
            'sync_root': '/gdrive/Pure Series',
            'purenote_root': '/gdrive/Pure Series/PureNote',
          },
          'drives': [
            {
              'id': 1,
              'mount_path': '/quark',
              'driver': 'Quark',
              'kind': 'quark',
              'remark': '主力夸克盘',
              'status': 'work',
              'disabled': false,
              'auth_expired': false,
              'status_message': '已连接',
            },
            {
              'id': 2,
              'mount_path': '/aliyun',
              'driver': 'AliyundriveOpen',
              'kind': 'aliyun',
              'remark': '备用阿里盘',
              'status': 'invalid_grant',
              'disabled': false,
              'auth_expired': true,
              'status_message': '登录凭证已失效或过期（invalid_grant）',
            },
          ],
          'auth_warnings': [
            {
              'mount_path': '/aliyun',
              'kind': 'aliyun',
              'auth_expired': true,
              'message': '登录凭证已失效或过期（invalid_grant）',
            },
          ],
        };

        await sync.probeConnection();
        expect(sync.syncRoot, '/quark/Pure Series/PureNote');
        expect(sync.isStorageTargetReady, isTrue);
        expect(sync.visualState, PureNoteSyncVisualState.synced);
        expect(sync.isAuthError, isFalse);
        expect(sync.errorSummary(zh: true), isEmpty);
        expect(sync.compactStatusLabel(zh: true), '已同步');
        expect(sync.channelLabel(zh: true), contains('已在线'));
        expect(sync.channelLabel(zh: true), isNot(contains('VPN')));

        // Case B: Switching sync root to /gdrive/Pure Series/PureNote immediately reports desktop VPN needed.
        await sync.updateSyncRoot('/gdrive/Pure Series/PureNote');
        await sync.probeConnection();
        expect(sync.syncRoot, '/gdrive/Pure Series/PureNote');
        expect(sync.isStorageTargetReady, isFalse);
        expect(sync.visualState, PureNoteSyncVisualState.error);
        expect(sync.isAuthError, isFalse);
        expect(sync.compactStatusLabel(zh: true), '待开启电脑 VPN');
        expect(sync.errorSummary(zh: true), contains('开启 VPN'));

        // Case C: Switch back to /quark/Pure Series/PureNote and simulate /quark Cookie expiration.
        await sync.updateSyncRoot('/quark/Pure Series/PureNote');
        healthJson = {
          'ok': true,
          'google_drive_reachable': false,
          'revisions': {'purenote': 5},
          'drives': [
            {
              'id': 1,
              'mount_path': '/quark',
              'driver': 'Quark',
              'kind': 'quark',
              'remark': '主力夸克盘',
              'status': '403 cookie expired',
              'disabled': false,
              'auth_expired': true,
              'status_message': '登录凭证已失效或过期，请重新扫码或更新令牌（403 cookie expired）',
            },
          ],
          'auth_warnings': [
            {
              'mount_path': '/quark',
              'kind': 'quark',
              'auth_expired': true,
              'message': '登录凭证已失效或过期，请重新扫码或更新令牌（403 cookie expired）',
            },
          ],
        };
        await sync.probeConnection();
        expect(sync.visualState, PureNoteSyncVisualState.error);
        expect(sync.isAuthError, isTrue);
        expect(sync.compactStatusLabel(zh: true), '登录已过期');
        expect(sync.channelLabel(zh: true), '已连接 · 挂载盘登录已过期');
        expect(sync.errorSummary(zh: true), contains('主力夸克盘'));
        expect(sync.errorSummary(zh: true), contains('403 cookie expired'));
        expect(sync.errorSummary(zh: true), isNot(contains('{mount_path')));

        // Case D: Non-auth mount failure (status != "work", auth_expired: false).
        healthJson = {
          'ok': true,
          'google_drive_reachable': true,
          'revisions': {'purenote': 5},
          'drives': [
            {
              'id': 1,
              'mount_path': '/quark',
              'driver': 'Quark',
              'kind': 'quark',
              'remark': '主力夸克盘',
              'status': 'dial tcp timeout',
              'disabled': false,
              'auth_expired': false,
              'status_message': '挂载异常：dial tcp timeout',
            },
          ],
        };
        await sync.probeConnection();
        expect(sync.visualState, PureNoteSyncVisualState.error);
        expect(sync.isAuthError, isFalse);
        expect(sync.compactStatusLabel(zh: true), '挂载盘未就绪');
        expect(sync.errorSummary(zh: true), contains('dial tcp timeout'));

        // Case E: Real `pairWithString` with `purenote_root=/quark/Pure Series/PureNote`
        // MUST preserve `/quark/Pure Series/PureNote` even when server `bound_roots.purenote_root`
        // is `/gdrive/Pure Series/PureNote` and `google_drive_reachable: false`!
        CloudGlassBridgeConfig? persistedPairing;
        final pairSettings = _MemSettings('/mem_pair');
        final pairSync = PureCloudRealtimeSyncService(
          libraryProvider: () => lib,
          settings: pairSettings,
          configLoader: () async => persistedPairing,
          pairingSaver: (cfg) async {
            persistedPairing = CloudGlassBridgeConfig.fromJson(cfg.toJson());
          },
        );
        addTearDown(pairSync.dispose);

        healthJson = {
          'ok': true,
          'engine_state': 'running',
          'google_drive_reachable': false,
          'standby_drives': ['/gdrive'],
          'revisions': {'purenote': 6},
          'bound_roots': {
            'sync_root': '/gdrive/Pure Series',
            'purenote_root': '/gdrive/Pure Series/PureNote',
          },
          'drives': [
            {
              'id': 1,
              'mount_path': '/quark',
              'driver': 'Quark',
              'kind': 'quark',
              'remark': '主力夸克盘',
              'status': 'work',
              'disabled': false,
              'auth_expired': false,
              'status_message': '已连接',
            },
            {
              'id': 2,
              'mount_path': '/quark_old',
              'driver': 'Quark',
              'kind': 'quark',
              'remark': '过期旧夸克盘',
              'status': '401 expired',
              'disabled': false,
              'auth_expired': true,
              'status_message': '登录凭证已失效或过期',
            },
          ],
          'auth_warnings': [
            {
              'mount_path': '/quark_old',
              'kind': 'quark',
              'auth_expired': true,
              'message': '登录凭证已失效或过期',
            },
          ],
        };

        final quarkPairUri =
            'cgbridge://connect?endpoint=${Uri.encodeComponent(baseUrl)}'
            '&local_endpoint=${Uri.encodeComponent(baseUrl)}'
            '&token=cgb_health_align'
            '&purenote_root=${Uri.encodeComponent('/quark/Pure Series/PureNote')}';
        await pairSync.pairWithString(quarkPairUri, syncImmediately: false);
        expect(pairSync.syncRoot, '/quark/Pure Series/PureNote');
        expect(pairSettings.pureCloudSyncRoot, '/quark/Pure Series/PureNote');
        expect(pairSync.isStorageTargetReady, isTrue);
        expect(pairSync.visualState, PureNoteSyncVisualState.synced);
        expect(pairSync.errorSummary(zh: true), isEmpty);

        // Reload via persisted JSON (`fromJson` roundtrip) and re-probe: still `/quark/Pure Series/PureNote`!
        await pairSync.probeConnection();
        expect(pairSync.syncRoot, '/quark/Pure Series/PureNote');
        expect(pairSync.isStorageTargetReady, isTrue);
        expect(pairSync.channelLabel(zh: true), isNot(contains('VPN')));
      },
    );
  });
}
