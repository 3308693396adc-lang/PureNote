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
import 'package:recording/cloud/direct/qr_matrix_painter.dart';
import 'package:recording/cloud/direct/quark_direct_client.dart';
import 'package:recording/cloud/direct/webdav_direct_backend.dart';
import 'package:recording/cloud/google_drive_client.dart';
import 'package:recording/cloud/purecloud_realtime_sync.dart';
import 'package:recording/cloud/purenote_cloud_backend.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/settings_page.dart';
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

/// Shared in-memory cloud tree simulator backing BOTH a mock PureCloud `:5245`
/// bridge (`/gdrive/...`) AND a mock Google Drive REST API v3 server (`root/...`),
/// proving 100% byte-identical cross-channel interoperability!
class _SharedCloudTree {
  final Map<String, Set<String>> foldersByParent = {
    '': {'Pure Series'},
  };
  final Map<String, Uint8List> filesByRelPath = {};
  final Set<String> createdDirs = {};

  void ensureDir(String relDir) {
    final clean = relDir
        .replaceAll('\\', '/')
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .join('/');
    if (clean.isEmpty) return;
    createdDirs.add(clean);
    final segs = clean.split('/');
    var cur = '';
    for (final s in segs) {
      foldersByParent.putIfAbsent(cur, () => <String>{}).add(s);
      cur = cur.isEmpty ? s : '$cur/$s';
    }
  }
}

class _MockPureCloudSpaceServer {
  _MockPureCloudSpaceServer(this.sharedTree);

  final _SharedCloudTree sharedTree;
  HttpServer? _server;
  final List<String> rawRequestUris = [];

  String get baseUrl => 'http://127.0.0.1:${_server!.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle);
  }

  Future<void> close() async {
    await _server?.close(force: true);
  }

  String _stripMount(String cloudPath) {
    final clean = CloudGlassBridgeClient.normalizeCloudPath(cloudPath);
    if (clean == '/gdrive') return '';
    if (clean.startsWith('/gdrive/')) {
      return clean.substring('/gdrive/'.length);
    }
    return clean.startsWith('/') ? clean.substring(1) : clean;
  }

  Future<void> _handle(HttpRequest req) async {
    rawRequestUris.add(req.uri.toString());
    final path = req.uri.path;
    final q = req.uri.queryParameters;

    if (req.method == 'GET' && path == '/v1/health') {
      _json(req, 200, {
        'ok': true,
        'google_drive_reachable': true,
        'revisions': {'purenote': 1},
        'bound_roots': {
          'sync_root': '/gdrive/Pure Series',
          'purenote_root': '/gdrive/Pure Series/PureNote',
        },
      });
      return;
    }

    if (req.method == 'POST' && path == '/v1/fs/mkdir') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      sharedTree.ensureDir(_stripMount('${body['path'] ?? ''}'));
      _json(req, 200, {'ok': true});
      return;
    }

    if (req.method == 'GET' && path == '/v1/fs/file') {
      final rel = _stripMount(q['path'] ?? '');
      final data = sharedTree.filesByRelPath[rel];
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
      sharedTree.filesByRelPath[rel] = builder.takeBytes();
      _json(req, 200, {'ok': true, 'revision': 2});
      return;
    }

    if (req.method == 'DELETE' && path == '/v1/fs/file') {
      final rel = _stripMount(q['path'] ?? '');
      sharedTree.filesByRelPath.remove(rel);
      _json(req, 200, {'ok': true});
      return;
    }

    if (req.method == 'POST' && path == '/v1/sync/notify') {
      await utf8.decoder.bind(req).join();
      _json(req, 200, {'ok': true, 'revision': 2});
      return;
    }

    _json(req, 404, {'ok': false});
  }

  void _json(HttpRequest req, int code, Map<String, dynamic> body) {
    final bytes = utf8.encode(jsonEncode(body));
    req.response
      ..statusCode = code
      ..headers.contentType = ContentType.json
      ..contentLength = bytes.length
      ..add(bytes)
      ..close();
  }
}

/// Mock Google Drive REST API v3 server operating on the exact same [_SharedCloudTree].
class _MockGoogleDriveV3Server {
  _MockGoogleDriveV3Server(this.sharedTree);

  final _SharedCloudTree sharedTree;
  HttpServer? _server;
  int _idSeq = 100;
  final Map<String, ({String name, String parentId, bool isFolder, String mimeType})>
      _entriesById = {};
  final Map<String, ({String? existingId, String parentId, String name, String mimeType})>
      _uploadSessions = {};
  final List<String> uploadedMimeTypes = [];

  String get baseUrl => 'http://127.0.0.1:${_server!.port}';

  Future<void> start() async {
    // Pre-populate folders already in sharedTree if any.
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle);
  }

  Future<void> close() async {
    await _server?.close(force: true);
  }

  String _relPathOfId(String id) {
    if (id == 'root') return '';
    final info = _entriesById[id];
    if (info == null) return '';
    final parentPath = _relPathOfId(info.parentId);
    return parentPath.isEmpty ? info.name : '$parentPath/${info.name}';
  }

  void _syncFromSharedTree() {
    String ensureFolderChain(String relDir) {
      if (relDir.isEmpty) return 'root';
      var parentId = 'root';
      for (final seg in relDir.split('/')) {
        String? found;
        for (final e in _entriesById.entries) {
          if (e.value.isFolder &&
              e.value.parentId == parentId &&
              e.value.name == seg) {
            found = e.key;
            break;
          }
        }
        if (found != null) {
          parentId = found;
        } else {
          final nid = 'gd_dir_${++_idSeq}';
          _entriesById[nid] = (
            name: seg,
            parentId: parentId,
            isFolder: true,
            mimeType: GoogleDriveClient.googleFolderMimeType,
          );
          parentId = nid;
        }
      }
      return parentId;
    }

    for (final d in sharedTree.createdDirs) {
      ensureFolderChain(d);
    }
    for (final fileRel in sharedTree.filesByRelPath.keys) {
      final slash = fileRel.lastIndexOf('/');
      final dirRel = slash < 0 ? '' : fileRel.substring(0, slash);
      final name = slash < 0 ? fileRel : fileRel.substring(slash + 1);
      final pId = ensureFolderChain(dirRel);
      final exists = _entriesById.entries.any(
        (e) =>
            !e.value.isFolder &&
            e.value.parentId == pId &&
            e.value.name == name,
      );
      if (!exists) {
        final fid = 'gd_file_${++_idSeq}';
        _entriesById[fid] = (
          name: name,
          parentId: pId,
          isFolder: false,
          mimeType: 'application/octet-stream',
        );
      }
    }
  }

  Future<void> _handle(HttpRequest req) async {
    _syncFromSharedTree();
    final path = req.uri.path;
    final q = req.uri.queryParameters;

    if (req.method == 'POST' && path == '/token') {
      await utf8.decoder.bind(req).join();
      _json(req, 200, {
        'access_token': 'gd_fresh_access_tok',
        'refresh_token': 'gd_fresh_refresh_tok',
        'expires_in': 3600,
        'token_type': 'Bearer',
      });
      return;
    }

    if (req.method == 'GET' && path == '/drive/v3/about') {
      _json(req, 200, {
        'user': {
          'emailAddress': 'purenote@example.com',
          'displayName': 'PureNote User',
        },
      });
      return;
    }

    if (req.method == 'GET' && path == '/drive/v3/files') {
      final query = q['q'] ?? '';
      final nameMatch = RegExp(r"name = '([^']+)'").firstMatch(query);
      final parentMatch = RegExp(r"'([^']+)' in parents").firstMatch(query);
      final wantFolder = query.contains(
        "mimeType = '${GoogleDriveClient.googleFolderMimeType}'",
      );
      final targetName = nameMatch?.group(1) ?? '';
      final targetParent = parentMatch?.group(1) ?? 'root';

      final matched = <Map<String, dynamic>>[];
      for (final e in _entriesById.entries) {
        if (e.value.parentId == targetParent &&
            e.value.name == targetName &&
            e.value.isFolder == wantFolder) {
          final rel = _relPathOfId(e.key);
          final size = e.value.isFolder
              ? 0
              : (sharedTree.filesByRelPath[rel]?.length ?? 0);
          matched.add({
            'id': e.key,
            'name': e.value.name,
            'mimeType': e.value.mimeType,
            'size': '$size',
          });
        }
      }
      _json(req, 200, {'files': matched});
      return;
    }

    if (req.method == 'POST' && path == '/drive/v3/files') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final name = '${body['name']}';
      final parentId = ((body['parents'] as List?)?.first ?? 'root').toString();
      final id = 'gd_dir_${++_idSeq}';
      _entriesById[id] = (
        name: name,
        parentId: parentId,
        isFolder: true,
        mimeType: GoogleDriveClient.googleFolderMimeType,
      );
      sharedTree.ensureDir(_relPathOfId(id));
      _json(req, 200, {'id': id, 'name': name});
      return;
    }

    if (req.method == 'GET' && path.startsWith('/drive/v3/files/')) {
      final id = Uri.decodeComponent(path.substring('/drive/v3/files/'.length));
      final rel = _relPathOfId(id);
      final bytes = sharedTree.filesByRelPath[rel];
      if (bytes == null) {
        _json(req, 404, {'error': {'message': 'Not found'}});
        return;
      }
      req.response
        ..statusCode = 200
        ..contentLength = bytes.length
        ..add(bytes);
      await req.response.close();
      return;
    }

    if ((req.method == 'POST' || req.method == 'PATCH') &&
        path.startsWith('/upload/drive/v3/files')) {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final mime = req.headers.value('X-Upload-Content-Type') ??
          'application/octet-stream';
      String? existingId;
      String parentId = 'root';
      if (req.method == 'PATCH') {
        existingId = Uri.decodeComponent(
          path.substring('/upload/drive/v3/files/'.length),
        );
        parentId = _entriesById[existingId]?.parentId ?? 'root';
      } else {
        parentId = ((body['parents'] as List?)?.first ?? 'root').toString();
      }
      final sid = 'sess_${++_idSeq}';
      _uploadSessions[sid] = (
        existingId: existingId,
        parentId: parentId,
        name: '${body['name']}',
        mimeType: mime,
      );
      uploadedMimeTypes.add('${body['mimeType'] ?? mime}');
      req.response
        ..statusCode = 200
        ..headers.set(HttpHeaders.locationHeader, '$baseUrl/resumable/$sid');
      await req.response.close();
      return;
    }

    if (req.method == 'PUT' && path.startsWith('/resumable/')) {
      final sid = path.substring('/resumable/'.length);
      final session = _uploadSessions[sid]!;
      final builder = BytesBuilder(copy: false);
      await for (final chunk in req) {
        builder.add(chunk);
      }
      final data = builder.takeBytes();
      final id = session.existingId ?? 'gd_file_${++_idSeq}';
      _entriesById[id] = (
        name: session.name,
        parentId: session.parentId,
        isFolder: false,
        mimeType: session.mimeType,
      );
      final rel = _relPathOfId(id);
      sharedTree.filesByRelPath[rel] = data;
      _json(req, 200, {'id': id, 'name': session.name, 'size': '${data.length}'});
      return;
    }

    if (req.method == 'DELETE' && path.startsWith('/drive/v3/files/')) {
      final id = Uri.decodeComponent(path.substring('/drive/v3/files/'.length));
      final rel = _relPathOfId(id);
      sharedTree.filesByRelPath.remove(rel);
      _entriesById.remove(id);
      req.response.statusCode = 204;
      await req.response.close();
      return;
    }

    _json(req, 404, {'error': {'message': 'Unknown $path'}});
  }

  void _json(HttpRequest req, int code, Map<String, dynamic> body) {
    final bytes = utf8.encode(jsonEncode(body));
    req.response
      ..statusCode = code
      ..headers.contentType = ContentType.json
      ..contentLength = bytes.length
      ..add(bytes)
      ..close();
  }
}

/// Mock Quark Drive server verifying QR login, rolling `__puus` Set-Cookie,
/// `Pure Note` folder creation, and 5-step OSS upload.
class _MockQuarkServer {
  HttpServer? _server;
  int _seq = 1;
  final Map<String, ({String name, String parentFid, bool isDir, Uint8List? data})>
      entries = {};
  final Map<String, ({String parentFid, String name, BytesBuilder buf})>
      tasks = {};

  String get baseUrl => 'http://127.0.0.1:${_server!.port}';

  Set<String> get createdFolderPaths {
    String pathOf(String fid) {
      if (fid == '0') return '';
      final e = entries[fid]!;
      final p = pathOf(e.parentFid);
      return p.isEmpty ? e.name : '$p/${e.name}';
    }

    return {
      for (final e in entries.entries)
        if (e.value.isDir) pathOf(e.key),
    };
  }

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle);
  }

  Future<void> close() async => _server?.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    final q = req.uri.queryParameters;

    // Issue rolling `__puus` cookie on drive endpoints.
    if (path.startsWith('/1/clouddrive')) {
      req.response.headers.add(
        HttpHeaders.setCookieHeader,
        '__puus=rolled_puus_v2; Path=/; HttpOnly',
      );
    }

    if (path == '/cas/ajax/getTokenForQrcodeLogin') {
      _json(req, 200, {
        'status': 2000000,
        'data': {
          'members': {'token': 'qr_tok_demo_123'},
        },
      });
      return;
    }

    if (path == '/cas/ajax/getServiceTicketByQrcodeToken') {
      req.response.headers.add(
        HttpHeaders.setCookieHeader,
        '__pus=base_pus_1; Path=/',
      );
      _json(req, 200, {
        'status': 2000000,
        'data': {
          'members': {'service_ticket': 'st_demo_456'},
        },
      });
      return;
    }

    if (path == '/account/info') {
      _json(req, 200, {
        'code': 0,
        'data': {'nickname': '夸克测试用户'},
      });
      return;
    }

    if (path == '/1/clouddrive/config') {
      req.response.headers.add(
        HttpHeaders.setCookieHeader,
        '__puus=initial_puus_v1; Path=/',
      );
      _json(req, 200, {'status': 200, 'code': 0, 'data': {}});
      return;
    }

    if (path == '/1/clouddrive/member') {
      _json(req, 200, {
        'status': 200,
        'code': 0,
        'data': {'nickname': '夸克测试用户', 'total_capacity': 1000},
      });
      return;
    }

    if (path == '/1/clouddrive/file/sort') {
      final pdir = q['pdir_fid'] ?? '0';
      final list = <Map<String, dynamic>>[];
      for (final e in entries.entries) {
        if (e.value.parentFid == pdir) {
          list.add({
            'fid': e.key,
            'file_name': e.value.name,
            'dir': e.value.isDir,
            'file': !e.value.isDir,
            'size': e.value.data?.length ?? 0,
          });
        }
      }
      _json(req, 200, {
        'status': 200,
        'code': 0,
        'data': {'list': list},
        'metadata': {'_total': list.length},
      });
      return;
    }

    if (req.method == 'POST' && path == '/1/clouddrive/file') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final fid = 'qk_dir_${++_seq}';
      entries[fid] = (
        name: '${body['file_name']}',
        parentFid: '${body['pdir_fid']}',
        isDir: true,
        data: null,
      );
      _json(req, 200, {
        'status': 200,
        'code': 0,
        'data': {'fid': fid},
      });
      return;
    }

    if (req.method == 'POST' && path == '/1/clouddrive/file/upload/pre') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final tid = 'task_${++_seq}';
      tasks[tid] = (
        parentFid: '${body['pdir_fid']}',
        name: '${body['file_name']}',
        buf: BytesBuilder(copy: false),
      );
      _json(req, 200, {
        'status': 200,
        'code': 0,
        'data': {
          'fid': 'qk_file_$tid',
          'task_id': tid,
          'obj_key': 'obj_$tid',
          'upload_id': 'up_$tid',
          'auth_info': 'ainfo',
          'bucket': 'bkt',
          'upload_url': 'https://oss.local',
          'callback': {'cb': 1},
          'finish': false,
        },
        'metadata': {'part_size': 4 * 1024 * 1024},
      });
      return;
    }

    if (req.method == 'POST' && path == '/1/clouddrive/file/update/hash') {
      await utf8.decoder.bind(req).join();
      _json(req, 200, {
        'status': 200,
        'code': 0,
        'data': {'finish': false},
      });
      return;
    }

    if (req.method == 'POST' && path == '/1/clouddrive/file/upload/auth') {
      await utf8.decoder.bind(req).join();
      _json(req, 200, {
        'status': 200,
        'code': 0,
        'data': {'auth_key': 'OSS mock:sig'},
      });
      return;
    }

    if (req.method == 'PUT' && path.startsWith('/oss/obj_')) {
      final tid = path.substring('/oss/obj_'.length);
      await for (final chunk in req) {
        tasks[tid]!.buf.add(chunk);
      }
      req.response
        ..statusCode = 200
        ..headers.set(HttpHeaders.etagHeader, '"etag1"');
      await req.response.close();
      return;
    }

    if (req.method == 'POST' && path.startsWith('/oss/obj_')) {
      await req.drain<void>();
      req.response.statusCode = 200;
      await req.response.close();
      return;
    }

    if (req.method == 'POST' && path == '/1/clouddrive/file/upload/finish') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final tid = '${body['task_id']}';
      final t = tasks.remove(tid)!;
      final fid = 'qk_file_$tid';
      entries[fid] = (
        name: t.name,
        parentFid: t.parentFid,
        isDir: false,
        data: t.buf.takeBytes(),
      );
      _json(req, 200, {
        'status': 200,
        'code': 0,
        'data': {'fid': fid},
      });
      return;
    }

    if (req.method == 'POST' && path == '/1/clouddrive/file/rename') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final fid = '${body['fid']}';
      final cur = entries[fid];
      if (cur != null) {
        entries[fid] = (
          name: '${body['file_name']}',
          parentFid: cur.parentFid,
          isDir: cur.isDir,
          data: cur.data,
        );
      }
      _json(req, 200, {'status': 200, 'code': 0, 'data': {}});
      return;
    }

    if (req.method == 'POST' && path == '/1/clouddrive/file/delete') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      for (final f in (body['filelist'] as List? ?? const [])) {
        entries.remove('$f');
      }
      _json(req, 200, {'status': 200, 'code': 0, 'data': {}});
      return;
    }

    if (req.method == 'POST' && path == '/1/clouddrive/file/download') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final fid = '${(body['fids'] as List).first}';
      _json(req, 200, {
        'status': 200,
        'code': 0,
        'data': [
          {'fid': fid, 'download_url': '$baseUrl/dl/$fid'},
        ],
      });
      return;
    }

    if (req.method == 'GET' && path.startsWith('/dl/')) {
      final fid = path.substring('/dl/'.length);
      final data = entries[fid]?.data;
      if (data == null) {
        req.response.statusCode = 404;
        await req.response.close();
        return;
      }
      req.response
        ..statusCode = 200
        ..contentLength = data.length
        ..add(data);
      await req.response.close();
      return;
    }

    _json(req, 404, {'status': 404, 'code': 404});
  }

  void _json(HttpRequest req, int code, Map<String, dynamic> body) {
    final bytes = utf8.encode(jsonEncode(body));
    req.response
      ..statusCode = code
      ..headers.contentType = ContentType.json
      ..contentLength = bytes.length
      ..add(bytes)
      ..close();
  }
}

/// Mock Aliyun OpenAPI server verifying Refresh Token renewal, `Pure Note`
/// 3-app folder creation, chunked upload, atomic rename, and download.
class _UnreadableBookFs extends DirectoryVaultFs {
  _UnreadableBookFs(super.root);
  @override
  Future<List<VaultNode>> list(String relative) {
    if (relative == 'Phone') throw VaultAccessException('unreadable');
    return super.list(relative);
  }
}

class _MockAliyunServer {
  bool hideManifest = false;
  int manifestLists = 0;

  HttpServer? _server;
  int _seq = 1;
  int renewCount = 0;
  final Map<String, ({String name, String parentId, bool isDir, Uint8List? data})>
      entries = {};

  String get baseUrl => 'http://127.0.0.1:${_server!.port}';

  Set<String> get createdFolderPaths {
    String pathOf(String id) {
      if (id == 'root') return '';
      final e = entries[id]!;
      final p = pathOf(e.parentId);
      return p.isEmpty ? e.name : '$p/${e.name}';
    }

    return {
      for (final e in entries.entries)
        if (e.value.isDir) pathOf(e.key),
    };
  }

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle);
  }

  Future<void> close() async => _server?.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;

    if (req.method == 'GET' && path == '/renew') {
      expect(req.uri.queryParameters['driver_txt'], 'alicloud_qr');
      expect(req.uri.queryParameters['server_use'], 'true');
      expect(req.uri.queryParameters['refresh_ui'], isNotEmpty);
      await utf8.decoder.bind(req).join();
      renewCount++;
      _json(req, 200, {
        'access_token': 'ali_access_tok_$renewCount',
        'refresh_token': 'ali_refresh_tok_$renewCount',
        'expires_in': 7200,
      });
      return;
    }

    if (req.method == 'POST' && path == '/adrive/v1.0/user/getDriveInfo') {
      await utf8.decoder.bind(req).join();
      _json(req, 200, {
        'resource_drive_id': 'res_drive_01',
        'backup_drive_id': 'bak_drive_01',
        'nick_name': '阿里测试用户',
      });
      return;
    }

    if (req.method == 'POST' && path == '/adrive/v1.0/openFile/list') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final parentId = '${body['parent_file_id']}';
      final items = <Map<String, dynamic>>[];
      for (final e in entries.entries) {
        if (e.value.parentId == parentId) {
          if (e.value.name == CloudGlassVaultSync.manifestFileName) {
            manifestLists++;
            if (hideManifest) continue;
          }
          items.add({
            'file_id': e.key,
            'name': e.value.name,
            'type': e.value.isDir ? 'folder' : 'file',
            'size': e.value.data?.length ?? 0,
          });
        }
      }
      _json(req, 200, {'items': items, 'next_marker': ''});
      return;
    }

    if (req.method == 'POST' && path == '/adrive/v1.0/openFile/create') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final id = 'ali_${++_seq}';
      final isFolder = body['type'] == 'folder';
      entries[id] = (
        name: '${body['name']}',
        parentId: '${body['parent_file_id']}',
        isDir: isFolder,
        data: isFolder ? null : Uint8List(0),
      );
      if (isFolder) {
        _json(req, 200, {'file_id': id, 'file_name': body['name']});
      } else {
        _json(req, 200, {
          'file_id': id,
          'upload_id': 'up_$id',
          'rapid_upload': false,
          'part_info_list': [
            {'part_number': 1, 'upload_url': '$baseUrl/put/$id'},
          ],
        });
      }
      return;
    }

    if (req.method == 'PUT' && path.startsWith('/put/')) {
      final id = path.substring('/put/'.length);
      final builder = BytesBuilder(copy: false);
      await for (final chunk in req) {
        builder.add(chunk);
      }
      final cur = entries[id]!;
      entries[id] = (
        name: cur.name,
        parentId: cur.parentId,
        isDir: false,
        data: builder.takeBytes(),
      );
      req.response.statusCode = 200;
      await req.response.close();
      return;
    }

    if (req.method == 'POST' && path == '/adrive/v1.0/openFile/complete') {
      await utf8.decoder.bind(req).join();
      _json(req, 200, {'status': 'available'});
      return;
    }

    if (req.method == 'POST' && path == '/adrive/v1.0/openFile/update') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final id = '${body['file_id']}';
      final cur = entries[id];
      if (cur != null) {
        entries[id] = (
          name: '${body['name']}',
          parentId: cur.parentId,
          isDir: cur.isDir,
          data: cur.data,
        );
      }
      _json(req, 200, {'file_id': id});
      return;
    }

    if (req.method == 'POST' &&
        path == '/adrive/v1.0/openFile/recyclebin/trash') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      entries.remove('${body['file_id']}');
      _json(req, 200, {'ok': true});
      return;
    }

    if (req.method == 'POST' &&
        path == '/adrive/v1.0/openFile/getDownloadUrl') {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final id = '${body['file_id']}';
      _json(req, 200, {'url': '$baseUrl/dl/$id'});
      return;
    }

    if (req.method == 'GET' && path.startsWith('/dl/')) {
      final id = path.substring('/dl/'.length);
      final data = entries[id]?.data;
      if (data == null) {
        req.response.statusCode = 404;
        await req.response.close();
        return;
      }
      req.response
        ..statusCode = 200
        ..contentLength = data.length
        ..add(data);
      await req.response.close();
      return;
    }

    _json(req, 404, {'message': 'Unknown'});
  }

  void _json(HttpRequest req, int code, Map<String, dynamic> body) {
    final bytes = utf8.encode(jsonEncode(body));
    req.response
      ..statusCode = code
      ..headers.contentType = ContentType.json
      ..contentLength = bytes.length
      ..add(bytes)
      ..close();
  }
}

/// Mock WebDAV server verifying `%20`-encoded `MKCOL` for `Pure Note`.
class _MockWebDavServer {
  HttpServer? _server;
  final List<String> mkcolRawPaths = [];
  final Map<String, Uint8List> files = {};

  String get baseUrl => 'http://127.0.0.1:${_server!.port}/dav';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle);
  }

  Future<void> close() async => _server?.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final rawUri = req.uri.toString();
    final decodedPath = req.uri.path;
    if (req.method == 'OPTIONS') {
      req.response.statusCode = 200;
      await req.response.close();
      return;
    }
    if (req.method == 'MKCOL') {
      mkcolRawPaths.add(rawUri);
      req.response.statusCode = 201;
      await req.response.close();
      return;
    }
    if (req.method == 'GET') {
      final data = files[decodedPath];
      if (data == null) {
        req.response.statusCode = 404;
        await req.response.close();
        return;
      }
      req.response
        ..statusCode = 200
        ..contentLength = data.length
        ..add(data);
      await req.response.close();
      return;
    }
    if (req.method == 'PUT') {
      final b = BytesBuilder(copy: false);
      await for (final chunk in req) {
        b.add(chunk);
      }
      files[decodedPath] = b.takeBytes();
      req.response.statusCode = 201;
      await req.response.close();
      return;
    }
    if (req.method == 'DELETE') {
      files.remove(decodedPath);
      req.response.statusCode = 204;
      await req.response.close();
      return;
    }
    req.response.statusCode = 405;
    await req.response.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    HttpOverrides.global = null;
  });

  group('Pure Series Space-Bearing Path, %20 Encoding & Auto-Tree Creation', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('pn-pureseries-test-');
    });

    tearDown(() async {
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test(
      '1) Migrate legacy Google Drive to Pure Note, encode spaces, skip >200MB and interoperate with the bridge',
      () async {
        final sharedTree = _SharedCloudTree();
        final pcServer = _MockPureCloudSpaceServer(sharedTree);
        final gdServer = _MockGoogleDriveV3Server(sharedTree);
        await pcServer.start();
        await gdServer.start();
        addTearDown(() async {
          await pcServer.close();
          await gdServer.close();
        });

        // Verify AppSettings smoothly upgrades legacy `/gdrive/PureSeries/PureNote` -> `/gdrive/Pure Series/PureNote`.
        final migrated = AppSettings.fromJson({
          'pureCloudSyncRoot': '/gdrive/PureSeries/PureNote',
        });
        expect(migrated.pureCloudSyncRoot, '/gdrive/Pure Series/PureNote');

        // Device A (Desktop) syncs via PureCloud `:5245` to `/gdrive/Pure Series/PureNote`.
        final dirDesktop = Directory('${tempRoot.path}/desktop')..createSync();
        final repoDesktop = VaultRepository(DirectoryVaultFs(dirDesktop));
        await repoDesktop.init();
        await repoDesktop.createNotebook('跨通道互通书本');
        final createdNote = await repoDesktop.createNote(
          '跨通道互通书本',
          title: '桌面端手稿',
        );
        final snap = await repoDesktop.readNote(createdNote.relativePath);
        await repoDesktop.saveNote(
          relativePath: createdNote.relativePath,
          expectedHash: snap.hash,
          title: '桌面端手稿',
          html: '<p>通过电脑 PureCloud 写入 Pure Series/PureNote。</p>',
          starred: true,
        );

        final pcClient = CloudGlassBridgeClient(
          config: CloudGlassBridgeConfig(
            baseUrl: pcServer.baseUrl,
            token: 'cgb_tok',
            vaultSyncRoot: '/gdrive/Pure Series/PureNote',
            useCompanionV1: true,
          ),
        );
        addTearDown(pcClient.close);

        final repDesktop = await CloudGlassVaultSync(
          fs: repoDesktop.fs,
          client: pcClient,
        ).sync();
        expect(repDesktop.notesRoot, '/gdrive/Pure Series/PureNote');

        // 1) An explicitly bound legacy bridge must not provision companion apps.
        expect(
          sharedTree.createdDirs,
          containsAll(<String>[
            'Pure Series',
            'Pure Series/PureNote',
            'Pure Series/PureNote/objects',
          ]),
        );

        expect(sharedTree.createdDirs, isNot(contains('Pure Series/PureRead')));
        expect(sharedTree.createdDirs, isNot(contains('Pure Series/PureView')));
        // 2) Verify every HTTP query with `Pure Series` encoded spaces as `%20` (zero `+` signs!).
        final fileQueries = pcServer.rawRequestUris
            .where((u) => u.contains('/v1/fs/file'))
            .toList();
        expect(fileQueries, isNotEmpty);
        for (final u in fileQueries) {
          expect(u, contains('Pure%20Series'));
          expect(u.contains('Pure+Series'), isFalse);
        }

        // Device B (Mobile) connects STANDALONE to Google Drive (no PureCloud!)
        // and pulls the exact same vault from `/Pure Series/PureNote`, then adds a Calendar event + >200MB virtual file!
        final dirMobile = Directory('${tempRoot.path}/mobile')..createSync();
        final mobileInnerFs = DirectoryVaultFs(dirMobile);
        final repoMobile = VaultRepository(mobileInnerFs);
        await repoMobile.init();

        final gdClient = GoogleDriveClient(
          apiBaseUrl: gdServer.baseUrl,
          uploadBaseUrl: gdServer.baseUrl,
          oauthTokenUrl: '${gdServer.baseUrl}/token',
        );
        final gdBackend = GoogleDriveDirectBackend(
          credentials: const GoogleDirectCredentials(
            clientId: 'demo-client-id',
            token: GoogleOAuthToken(
              accessToken: 'expired_tok',
              refreshToken: 'valid_refresh',
              expiresAtMs: 1, // Forces automatic token refresh!
            ),
          ),
          client: gdClient,
        );
        addTearDown(gdBackend.close);

        final repMobilePull = await CloudGlassVaultSync(
          fs: repoMobile.fs,
          backend: gdBackend,
        ).sync();
        expect(repMobilePull.notesRoot, '/Pure Note');
        expect(sharedTree.createdDirs, containsAll(['Pure Note', 'Pure Note/objects']));
        expect(repMobilePull.downloaded, greaterThanOrEqualTo(2));
        repoMobile.invalidate();
        await repoMobile.notebooks();
        expect(await repoMobile.fs.exists(createdNote.relativePath), isTrue);
        final pulledSnap = await repoMobile.readNote(createdNote.relativePath);
        expect(pulledSnap.markdown, contains('通过电脑 PureCloud 写入'));

        // Mobile adds a new note + >200MB oversized file (via custom VaultFs wrapper) and syncs back via Google Drive Direct!
        final mobileReply = await repoMobile.createNote(
          '跨通道互通书本',
          title: '手机直连回传笔记',
        );
        final replySnap = await repoMobile.readNote(mobileReply.relativePath);
        await repoMobile.saveNote(
          relativePath: mobileReply.relativePath,
          expectedHash: replySnap.hash,
          title: '手机直连回传笔记',
          html: '<p>手机单独直连 Google Drive 写入。</p>',
          starred: false,
        );

        final wrappedMobileFs = _OversizeInjectingFs(
          mobileInnerFs,
          oversizedName: '4k_raw_lecture.wav',
          oversizedBytes: 210 * 1024 * 1024,
        );
        final repMobilePush = await CloudGlassVaultSync(
          fs: wrappedMobileFs,
          backend: gdBackend,
        ).sync();
        expect(repMobilePush.uploaded, greaterThanOrEqualTo(1));
        expect(repMobilePush.skippedLargeFiles, contains('4k_raw_lecture.wav'));

        // Confirm Google Drive direct uploads NEVER used `application/vnd.google-apps.document`!
        expect(
          gdServer.uploadedMimeTypes.any(
            (m) => m == GoogleDriveClient.googleDocsMimeType,
          ),
          isFalse,
        );

        // Desktop pulls via PureCloud `:5245` and sees Mobile's direct Google Drive note seamlessly!
        final standaloneBridge = CloudGlassBridgeClient(
          config: CloudGlassBridgeConfig(
            baseUrl: pcServer.baseUrl,
            token: 'cgb_tok',
            vaultSyncRoot: '/gdrive/Pure Note',
            explicitCustomRoot: true,
            useCompanionV1: true,
          ),
        );
        addTearDown(standaloneBridge.close);
        final repDesktopPull = await CloudGlassVaultSync(
          fs: repoDesktop.fs,
          client: standaloneBridge,
        ).sync();
        expect(repDesktopPull.downloaded, greaterThanOrEqualTo(1));
        expect(await repoDesktop.fs.exists(mobileReply.relativePath), isTrue);
      },
    );

    test(
      '2) QuarkDirectBackend: QR login + rolling __puus Set-Cookie persistence + Pure Note creation + full vault sync',
      () async {
        final qkServer = _MockQuarkServer();
        await qkServer.start();
        addTearDown(qkServer.close);

        final supportDir = Directory('${tempRoot.path}/sup_qk')..createSync();
        final store = DirectCredentialsStore(
          supportDirProvider: () async => supportDir,
          useDpapiOverride: false,
        );

        QuarkDirectClient makeClient(
          QuarkDirectCredentials creds,
          Future<void> Function(QuarkDirectCredentials) onUpdated,
        ) {
          return QuarkDirectClient(
            credentials: creds,
            onCredentialsUpdated: onUpdated,
            driveBaseUrl: '${qkServer.baseUrl}/1/clouddrive',
            accountBaseUrl: qkServer.baseUrl,
            qrAuthBaseUrl: qkServer.baseUrl,
            ossUrlRewriter: (orig) => Uri.parse(
              '${qkServer.baseUrl}/oss${orig.path}'
              '${orig.hasQuery ? '?${orig.query}' : ''}',
            ),
          );
        }

        final dirA = Directory('${tempRoot.path}/qk_a')..createSync();
        final dirB = Directory('${tempRoot.path}/qk_b')..createSync();
        final repoA = VaultRepository(DirectoryVaultFs(dirA));
        final repoB = VaultRepository(DirectoryVaultFs(dirB));
        await repoA.init();
        await repoB.init();
        final libA = LibraryController(repoA);
        final libB = LibraryController(repoB);
        addTearDown(() {
          libA.dispose();
          libB.dispose();
        });

        await repoA.createNotebook('夸克直连笔记本');
        await libA.calendar.save(
          CalendarEvent(
            id: '22222222-3333-4444-8555-666666666666',
            title: '夸克直连日程提醒',
            date: CalendarDay(2026, 11, 30),
            allDay: true,
            updated: DateTime.now().toUtc().toIso8601String(),
          ),
        );

        final rtA = PureCloudRealtimeSyncService(
          libraryProvider: () => libA,
          settings: _MemSettings(dirA.path),
          directCredentialsStore: store,
          quarkClientFactory: makeClient,
        );
        addTearDown(rtA.dispose);

        // Execute QR session + poll -> automatically signs in, creates Pure Note, and syncs!
        final qr = await rtA.startQuarkQrSession();
        expect(qr.qrToken, 'qr_tok_demo_123');
        // Verify pure-Dart QrMatrix encodes Quark QR URL cleanly.
        final matrix = QrMatrix.encode(qr.qrUrl);
        expect(matrix.size, greaterThanOrEqualTo(29));

        final pollRes = await rtA.pollQuarkQrSession(qr.qrToken);
        expect(pollRes.state, QuarkQrPollState.confirmed);
        expect(rtA.syncMode, PureNoteSyncMode.quark);
        expect(rtA.isReachable, isTrue);
        expect(rtA.syncRoot, '/Pure Note');

        // Check rolling `__puus=rolled_puus_v2` was absorbed and persisted into DirectCredentialsStore!
        final persisted = await store.load(forceReload: true);
        expect(persisted.quark.cookie, contains('__puus=rolled_puus_v2'));
        expect(persisted.quark.nickname, '夸克测试用户');

        // Verify the exact Quark folder set.
        expect(
          qkServer.createdFolderPaths,
          unorderedEquals(['Pure Note', 'Pure Note/objects']),
        );

        // Export PNCLOUD1 share code from Device A -> import on Device B and pull!
        final shareCode = await rtA.exportDirectShareCode();
        expect(shareCode, startsWith('PNCLOUD1:'));

        final storeB = DirectCredentialsStore(
          supportDirProvider: () async =>
              Directory('${tempRoot.path}/sup_qk_b')..createSync(),
          useDpapiOverride: false,
        );
        final rtB = PureCloudRealtimeSyncService(
          libraryProvider: () => libB,
          settings: _MemSettings(dirB.path),
          directCredentialsStore: storeB,
          quarkClientFactory: makeClient,
        );
        addTearDown(rtB.dispose);

        await rtB.importDirectShareCode(shareCode, syncImmediately: true);
        expect(
          libB.notebooks.any((b) => b.name == '夸克直连笔记本'),
          isTrue,
        );
        expect(
          libB.calendar.snapshot.events.any((e) => e.title == '夸克直连日程提醒'),
          isTrue,
        );
      },
    );

    test('PN-018 stale desktop write preserves a newly published phone manifest', () async {
      final server = _MockAliyunServer();
      await server.start();
      addTearDown(server.close);
      AliyunDirectBackend device() => AliyunDirectBackend(AliyunDirectClient(
        credentials: const AliyunDirectCredentials(accessToken:'test',driveId:'res_drive_01',nickname:'A'),
        apiBaseUrl:server.baseUrl,
      ));
      final phone = device();
      final desktop = device();
      addTearDown(phone.close);
      addTearDown(desktop.close);
      const manifest = CloudGlassVaultSync.manifestFileName;
      expect(await desktop.readNoteFileBytes(manifest),isNull);
      final mobile = utf8.encode(jsonEncode({'revision': 1, 'files': {}, 'emptyDirs':['Mobile']}));
      await phone.writeNoteFileBytes(manifest, mobile);
      await expectLater(desktop.writeNoteFileBytes(manifest,utf8.encode('{}')),
          throwsA(isA<HttpException>().having((e)=>e.message,'reason',contains('另一台设备'))));
      expect(await desktop.readNoteFileBytes(manifest),orderedEquals(mobile));
      expect(server.manifestLists, greaterThanOrEqualTo(3));
    });

    for (final failScan in [false, true]) {
      test('PN-018 missing manifest or inaccessible phone book cannot mark synced $failScan', () async {
        final server = _MockAliyunServer()..hideManifest = !failScan;
        await server.start();
        addTearDown(server.close);
        final backend = AliyunDirectBackend(AliyunDirectClient(
          credentials: const AliyunDirectCredentials(accessToken:'test',driveId:'res_drive_01',nickname:'A'),
          apiBaseUrl:server.baseUrl,
        ));
        addTearDown(backend.close);
        final dir = await Directory('${tempRoot.path}/phone').create();
        final fs = failScan ? _UnreadableBookFs(dir) : DirectoryVaultFs(dir);
        await fs.ensureDir('Phone');
        await fs.writeStringAtomic('Phone/note.md','mobile');
        await expectLater(CloudGlassVaultSync(fs:fs,backend:backend).sync(),
            throwsA(failScan ? isA<VaultAccessException>() : isA<HttpException>()));
        expect(await fs.exists(CloudGlassVaultSync.localBaseStatePath),isFalse);
        expect(await fs.readString('Phone/note.md'),'mobile');
        expect(server.createdFolderPaths,contains('Pure Note'));
        if (!failScan) {
          expect(server.manifestLists,greaterThan(0));
          final stored=server.entries.values.singleWhere((e)=>e.name==CloudGlassVaultSync.manifestFileName);
          expect(jsonDecode(utf8.decode(stored.data!))['files'],contains('Phone/note.md'));
        }
      });
    }

    test('PN-017 WebDAV refuses damaged legacy blobs and preserves both roots', () async {
      final server = _MockWebDavServer();
      await server.start();
      addTearDown(server.close);
      final drive = WebDavDirectBackend(
        credentials: WebDavDirectCredentials(baseUrl: server.baseUrl, username: 'u', password: 'p'),
      );
      addTearDown(drive.close);
      final dir = await Directory('${tempRoot.path}/bad-legacy').create();
      final fs = DirectoryVaultFs(dir);
      const old = '/dav/Pure%20Series/PureNote';
      const name = CloudGlassVaultSync.manifestFileName;
      final hash = 'a' * 64;
      final original = Uint8List.fromList(utf8.encode(jsonEncode({
        'version': 1,
        'files': {'book/file.md': {'sha256': hash, 'size': 3, 'modifiedMs': 1}},
      })));
      server.files['$old/$name'] = original;
      server.files['$old/objects/$hash.blob'] = Uint8List.fromList([1, 2, 3]);
      await expectLater(CloudGlassVaultSync(fs: fs, backend: drive).sync(),
          throwsA(isA<FormatException>().having((e) => e.message, 'integrity', contains('损坏'))));
      expect(server.files.keys, unorderedEquals(['$old/$name', '$old/objects/$hash.blob']));
      expect(server.files['$old/$name'], orderedEquals(original));
      expect(server.mkcolRawPaths, unorderedEquals(['/dav/Pure%20Note/', '/dav/Pure%20Note/objects/']));
      expect(await fs.exists('book/file.md'), isFalse);
    });

    test(
      '3) AliyunDirectBackend & WebDavDirectBackend: RefreshToken auto-renewal + Pure Note creation + bidirectional sync',
      () async {
        final aliServer = _MockAliyunServer();
        final davServer = _MockWebDavServer();
        await aliServer.start();
        await davServer.start();
        addTearDown(() async {
          await aliServer.close();
          await davServer.close();
        });

        // --- Part A: Aliyun Drive Direct ---
        final dirAliA = Directory('${tempRoot.path}/ali_a')..createSync();
        final dirAliB = Directory('${tempRoot.path}/ali_b')..createSync();
        final repoAliA = VaultRepository(DirectoryVaultFs(dirAliA));
        final repoAliB = VaultRepository(DirectoryVaultFs(dirAliB));
        await repoAliA.init();
        await repoAliB.init();
        await repoAliA.createNotebook('阿里云盘直连书架');
        final mobileNote = await repoAliA.createNote('阿里云盘直连书架', title: '来自手机');

        AliyunDirectCredentials savedAli = const AliyunDirectCredentials(
          refreshToken: 'rt_init_token_123456',
        );
        final aliClientA = AliyunDirectClient(
          credentials: savedAli,
          apiBaseUrl: aliServer.baseUrl,
          openListRenewUrl: '${aliServer.baseUrl}/renew',
          onCredentialsUpdated: (u) async => savedAli = u,
        );
        final aliBackendA = AliyunDirectBackend(aliClientA);
        addTearDown(aliBackendA.close);

        final rAliPush = await CloudGlassVaultSync(
          fs: repoAliA.fs,
          backend: aliBackendA,
        ).sync();
        expect(rAliPush.notesRoot, '/Pure Note');
        expect(rAliPush.uploaded, greaterThanOrEqualTo(1));
        expect(aliServer.renewCount, 1);
        expect(savedAli.accessToken, 'ali_access_tok_1');
        expect(savedAli.driveId, 'res_drive_01');
        expect(
          aliServer.createdFolderPaths,
          unorderedEquals(['Pure Note', 'Pure Note/objects']),
        );

        final aliBackendB = AliyunDirectBackend(
          AliyunDirectClient(
            credentials: savedAli,
            apiBaseUrl: aliServer.baseUrl,
            openListRenewUrl: '${aliServer.baseUrl}/renew',
          ),
        );
        addTearDown(aliBackendB.close);
        await CloudGlassVaultSync(fs: repoAliB.fs, backend: aliBackendB).sync();
        expect(await repoAliB.fs.exists('阿里云盘直连书架'), isTrue);
        expect(await repoAliB.fs.readBytes(mobileNote.relativePath),
            orderedEquals(await repoAliA.fs.readBytes(mobileNote.relativePath)));

        // Exercise the upgrade from a populated old drive with a fresh device.
        final originalRoot = aliServer.entries.entries.singleWhere(
          (e) => e.value.parentId == 'root' && e.value.name == 'Pure Note',
        ).key;
        aliServer.entries['old'] = (name: 'Pure Series', parentId: 'root', isDir: true, data: null);
        aliServer.entries[originalRoot] = (name: 'PureNote', parentId: 'old', isDir: true, data: null);
        final oldManifest = aliServer.entries.values.singleWhere(
          (e) => e.parentId == originalRoot && e.name == CloudGlassVaultSync.manifestFileName,
        ).data!;
        final upgradeBackend = AliyunDirectBackend(AliyunDirectClient(
          credentials: savedAli,
          apiBaseUrl: aliServer.baseUrl,
          openListRenewUrl: '${aliServer.baseUrl}/renew',
        ));
        addTearDown(upgradeBackend.close);
        final upgradeDir = await Directory('${tempRoot.path}/upgrade').create();
        final upgraded = DirectoryVaultFs(upgradeDir);
        final report = await CloudGlassVaultSync(fs: upgraded, backend: upgradeBackend).sync();
        expect(report.notesRoot, '/Pure Note');
        expect(await upgraded.exists('阿里云盘直连书架'), isTrue);
        expect(aliServer.createdFolderPaths, unorderedEquals([
          'Pure Series', 'Pure Series/PureNote', 'Pure Series/PureNote/objects',
          'Pure Note', 'Pure Note/objects',
        ]));
        expect(aliServer.entries.values.singleWhere(
          (e) => e.parentId == originalRoot && e.name == CloudGlassVaultSync.manifestFileName,
        ).data, orderedEquals(oldManifest));

        // --- Part B: WebDAV Direct (%20 space encoding) ---
        final dirDav = Directory('${tempRoot.path}/dav_a')..createSync();
        final repoDav = VaultRepository(DirectoryVaultFs(dirDav));
        await repoDav.init();
        await repoDav.createNote('', title: 'WebDAV笔记');

        final davBackend = WebDavDirectBackend(
          credentials: WebDavDirectCredentials(
            baseUrl: davServer.baseUrl,
            username: 'u',
            password: 'p',
          ),
        );
        addTearDown(davBackend.close);
        final rDav = await CloudGlassVaultSync(
          fs: repoDav.fs,
          backend: davBackend,
        ).sync();
        expect(rDav.uploaded, greaterThanOrEqualTo(1));
        expect(davServer.mkcolRawPaths, isNotEmpty);
        expect(davServer.mkcolRawPaths.where((u) => u.contains('Series') || u.contains('PureRead') || u.contains('PureView')), isEmpty);
        expect(davServer.mkcolRawPaths, contains('/dav/Pure%20Note/'));
        expect(davServer.mkcolRawPaths, contains('/dav/Pure%20Note/objects/'));
      },
    );

    testWidgets(
      '4) SettingsPage exposes only Quark | Aliyun | Google Drive | WebDAV mode selector and updates path to /Pure Note cleanly',
      (tester) async {
        final vaultDir = await tester.runAsync(
          () => Directory.systemTemp.createTemp('pn-modes-ui-'),
        );
        final supportDir = await tester.runAsync(
          () => Directory.systemTemp.createTemp('pn-modes-sup-'),
        );
        final repo = VaultRepository(DirectoryVaultFs(vaultDir!));
        await tester.runAsync(repo.init);
        final library = LibraryController(repo)..loading = false;
        final vaultServer = VaultServer(repo.fs);
        final settings = _MemSettings(vaultDir.path);
        final store = DirectCredentialsStore(
          supportDirProvider: () async => supportDir!,
          useDpapiOverride: false,
        );
        final rtSync = PureCloudRealtimeSyncService(
          libraryProvider: () => library,
          settings: settings,
          directCredentialsStore: store,
          configLoader: () async => null,
        );
        await tester.runAsync(() => rtSync.ensureDirectCredentialsLoaded());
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
          if (vaultDir.existsSync()) vaultDir.deleteSync(recursive: true);
          if (supportDir!.existsSync()) supportDir.deleteSync(recursive: true);
        });

        await tester.binding.setSurfaceSize(const Size(410, 880));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: recordingTheme(Brightness.light),
            home: SettingsPage(host: host),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Tailscale'), findsNothing);
        expect(find.text('选择网盘'), findsOneWidget);
        expect(find.text('夸克网盘'), findsNothing);
        final selector = find.byKey(const ValueKey('drive-selector'));
        await tester.ensureVisible(selector);
        await tester.tap(selector);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('sync-mode-purecloud')), findsNothing);
        expect(find.byKey(const ValueKey('sync-mode-quark')), findsOneWidget);
        expect(find.byKey(const ValueKey('sync-mode-aliyun')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('sync-mode-google_drive')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('sync-mode-webdav')), findsOneWidget);
        expect(find.text('/gdrive/Pure Note'), findsNothing);

        // Switch to Quark Drive mode -> displays `/Pure Note` and direct sign-in controls!
        await tester.tap(find.byKey(const ValueKey('sync-mode-quark')));
        await tester.pumpAndSettle();
        expect(settings.pureNoteSyncMode, 'quark');
        expect(find.text('/Pure Note'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('direct-cloud-login-btn')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('direct-cloud-sharecode-btn')),
          findsOneWidget,
        );

        // Switch to Aliyun Drive & Google Drive modes cleanly.
        await tester.tap(selector);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('sync-mode-aliyun')));
        await tester.pumpAndSettle();
        expect(settings.pureNoteSyncMode, 'aliyun');
        expect(find.text('/Pure Note'), findsOneWidget);

        await tester.tap(selector);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('sync-mode-google_drive')));
        await tester.pumpAndSettle();
        expect(settings.pureNoteSyncMode, 'google_drive');
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}

class _OversizeInjectingFs implements VaultFs {
  _OversizeInjectingFs(
    this.inner, {
    required this.oversizedName,
    required this.oversizedBytes,
  });

  final VaultFs inner;
  final String oversizedName;
  final int oversizedBytes;

  @override
  String get label => inner.label;

  @override
  Future<bool> exists(String relative) async =>
      relative == oversizedName || await inner.exists(relative);

  @override
  Future<List<VaultNode>> list(String relative) async {
    final base = await inner.list(relative);
    if (relative.isEmpty) {
      return [
        ...base,
        VaultNode(
          name: oversizedName,
          isDirectory: false,
          modified: DateTime(2026, 11, 29, 1, 0),
          size: oversizedBytes,
        ),
      ];
    }
    return base;
  }

  @override
  Future<List<int>> readBytes(String relative) {
    if (relative == oversizedName) {
      throw StateError('Oversized file must never be read into memory!');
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
