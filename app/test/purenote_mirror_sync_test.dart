import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/cloud/cloudglass_bridge.dart';
import 'package:recording/cloud/google_drive_client.dart';
import 'package:recording/cloud/purenote_mirror_models.dart';
import 'package:recording/cloud/purenote_mirror_service.dart';
import 'package:recording/docx/ooxml_codec.dart';
import 'package:recording/mindmap/mindmap_models.dart';
import 'package:recording/mindmap/mindmap_store.dart';
import 'package:recording/model/document.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _FakeGoogleDriveItem {
  _FakeGoogleDriveItem({
    required this.id,
    required this.name,
    required this.mimeType,
    required this.parents,
    this.content = '',
    this.contentType = '',
  });

  final String id;
  String name;
  String mimeType;
  List<String> parents;
  String content;
  String contentType;
}

class _FakeGoogleDriveServer {
  late final HttpServer server;
  int _nextId = 1;
  bool rejectMarkdownConversion = false;
  bool failAllUploads = false;
  String expectedEmail = 'scholar@example.com';

  final Map<String, _FakeGoogleDriveItem> items = {};
  final List<String> requests = [];
  int tokenRefreshCalls = 0;
  int createDocCalls = 0;
  int patchDocCalls = 0;

  String get baseUrl => 'http://127.0.0.1:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> close() async {
    await server.close(force: true);
  }

  String pathOf(String itemId) {
    final segments = <String>[];
    var current = items[itemId];
    var guard = 0;
    while (current != null && guard < 20) {
      segments.insert(0, current.name);
      final parentId = current.parents.isNotEmpty ? current.parents.first : '';
      if (parentId.isEmpty || parentId == 'root') break;
      current = items[parentId];
      guard++;
    }
    return '/${segments.join('/')}';
  }

  List<_FakeGoogleDriveItem> get docs => items.values
      .where((e) => e.mimeType == GoogleDriveClient.googleDocsMimeType)
      .toList();

  Future<void> _handle(HttpRequest req) async {
    requests.add('${req.method} ${req.uri.path}');
    final bodyBytes = await req.fold<List<int>>([], (a, b) => a..addAll(b));
    final bodyStr = utf8.decode(bodyBytes, allowMalformed: true);

    if (req.uri.path == '/oauth/token' && req.method == 'POST') {
      final params = Uri.splitQueryString(bodyStr);
      final grantType = params['grant_type'];
      if (grantType == 'authorization_code') {
        await _sendJson(req, 200, {
          'access_token': 'acc_initial_token',
          'refresh_token': 'ref_secret_token',
          'expires_in': 3600,
          'token_type': 'Bearer',
          'scope': GoogleDriveClient.defaultScope,
        });
        return;
      }
      if (grantType == 'refresh_token') {
        tokenRefreshCalls++;
        await _sendJson(req, 200, {
          'access_token': 'acc_refreshed_$tokenRefreshCalls',
          'expires_in': 3600,
          'token_type': 'Bearer',
        });
        return;
      }
      await _sendJson(req, 400, {'error': 'unsupported_grant_type'});
      return;
    }

    if (req.uri.path == '/drive/v3/about' && req.method == 'GET') {
      await _sendJson(req, 200, {
        'user': {'emailAddress': expectedEmail, 'displayName': 'Scholar'},
      });
      return;
    }

    if (req.uri.path == '/drive/v3/files' && req.method == 'GET') {
      final q = req.uri.queryParameters['q'] ?? '';
      final nameMatch = RegExp(r"name = '((?:\\'|[^'])*)'").firstMatch(q);
      final parentMatch = RegExp(r"'([^']+)' in parents").firstMatch(q);
      final targetName =
          nameMatch?.group(1)?.replaceAll(r"\'", "'").replaceAll(r'\\', r'\') ??
          '';
      final parentId = parentMatch?.group(1) ?? 'root';
      final matches = items.values
          .where(
            (e) =>
                e.mimeType == GoogleDriveClient.googleFolderMimeType &&
                e.name == targetName &&
                e.parents.contains(parentId),
          )
          .map((e) => {'id': e.id, 'name': e.name})
          .toList();
      await _sendJson(req, 200, {'files': matches});
      return;
    }

    if (req.uri.path == '/drive/v3/files' && req.method == 'POST') {
      final json = jsonDecode(bodyStr) as Map<String, dynamic>;
      final id = 'folder_${_nextId++}';
      final parents = ((json['parents'] as List?) ?? const ['root'])
          .cast<String>();
      final item = _FakeGoogleDriveItem(
        id: id,
        name: json['name'] as String,
        mimeType: json['mimeType'] as String,
        parents: List<String>.from(parents),
      );
      items[id] = item;
      await _sendJson(req, 200, {'id': id, 'name': item.name});
      return;
    }

    if (req.uri.path.startsWith('/upload/drive/v3/files')) {
      if (failAllUploads) {
        await _sendJson(req, 503, {
          'error': {'message': 'Service temporarily unavailable'},
        });
        return;
      }
      final parsed = _parseMultipart(req.headers.contentType, bodyStr);
      if (parsed == null) {
        await _sendJson(req, 400, {
          'error': {'message': 'Invalid multipart body'},
        });
        return;
      }
      if (rejectMarkdownConversion &&
          parsed.mediaContentType.contains('text/markdown')) {
        await _sendJson(req, 400, {
          'error': {
            'message': 'Conversion from text/markdown is unsupported',
            'errors': [
              {'reason': 'conversionUnsupported'},
            ],
          },
        });
        return;
      }

      if (req.method == 'POST') {
        createDocCalls++;
        final parents = ((parsed.meta['parents'] as List?) ?? const ['root'])
            .cast<String>();
        final parentId = parents.first;
        if (parentId != 'root' && !items.containsKey(parentId)) {
          await _sendJson(req, 404, {
            'error': {'message': 'Parent folder not found'},
          });
          return;
        }
        final id = 'doc_${_nextId++}';
        final item = _FakeGoogleDriveItem(
          id: id,
          name: parsed.meta['name'] as String,
          mimeType:
              parsed.meta['mimeType'] as String? ??
              GoogleDriveClient.googleDocsMimeType,
          parents: List<String>.from(parents),
          content: parsed.content,
          contentType: parsed.mediaContentType,
        );
        items[id] = item;
        await _sendJson(req, 200, {
          'id': id,
          'name': item.name,
          'mimeType': item.mimeType,
          'parents': item.parents,
        });
        return;
      }

      if (req.method == 'PATCH') {
        patchDocCalls++;
        final fileId = req.uri.pathSegments.last;
        final existing = items[fileId];
        if (existing == null) {
          await _sendJson(req, 404, {
            'error': {'message': 'File not found'},
          });
          return;
        }
        if (parsed.meta['name'] is String &&
            (parsed.meta['name'] as String).isNotEmpty) {
          existing.name = parsed.meta['name'] as String;
        }
        final removeParents = req.uri.queryParameters['removeParents'];
        final addParents = req.uri.queryParameters['addParents'];
        if (removeParents != null && removeParents.isNotEmpty) {
          for (final p in removeParents.split(',')) {
            existing.parents.remove(p);
          }
        }
        if (addParents != null && addParents.isNotEmpty) {
          for (final p in addParents.split(',')) {
            if (!existing.parents.contains(p)) existing.parents.add(p);
          }
        }
        existing.content = parsed.content;
        existing.contentType = parsed.mediaContentType;
        await _sendJson(req, 200, {
          'id': existing.id,
          'name': existing.name,
          'mimeType': existing.mimeType,
          'parents': existing.parents,
        });
        return;
      }
    }

    await _sendJson(req, 404, {
      'error': {'message': 'Unhandled endpoint: ${req.method} ${req.uri}'},
    });
  }

  ({Map<String, dynamic> meta, String content, String mediaContentType})?
  _parseMultipart(ContentType? contentType, String body) {
    final boundary = contentType?.parameters['boundary'];
    if (boundary == null || boundary.isEmpty) return null;
    final parts = body.split('--$boundary');
    if (parts.length < 3) return null;
    final metaPart = parts[1].trim();
    final contentPart = parts[2];

    final metaSplit = metaPart.indexOf('\r\n\r\n');
    if (metaSplit < 0) return null;
    final metaJson = jsonDecode(metaPart.substring(metaSplit + 4).trim());

    final contentSplit = contentPart.indexOf('\r\n\r\n');
    if (contentSplit < 0) return null;
    final headerSection = contentPart.substring(0, contentSplit);
    final ctMatch = RegExp(
      r'Content-Type:\s*([^\r\n]+)',
      caseSensitive: false,
    ).firstMatch(headerSection);
    final mediaCt = ctMatch?.group(1)?.trim() ?? '';
    var text = contentPart.substring(contentSplit + 4);
    if (text.endsWith('\r\n')) {
      text = text.substring(0, text.length - 2);
    }
    return (
      meta: Map<String, dynamic>.from(metaJson as Map),
      content: text,
      mediaContentType: mediaCt,
    );
  }

  Future<void> _sendJson(
    HttpRequest req,
    int statusCode,
    Map<String, dynamic> body,
  ) async {
    req.response
      ..statusCode = statusCode
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    await req.response.close();
  }
}

class _FakeCloudGlassServer {
  late final HttpServer server;
  final Set<String> mounts = {'aliyun', 'quark', 'gdrive'};
  final Set<String> dirs = {'/aliyun', '/quark', '/gdrive'};
  final Map<String, String> files = {};
  final List<String> deletedPaths = [];
  int putCount = 0;

  String get baseUrl => 'http://127.0.0.1:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> close() async {
    await server.close(force: true);
  }

  Future<void> _handle(HttpRequest req) async {
    final bodyBytes = await req.fold<List<int>>([], (a, b) => a..addAll(b));
    final bodyStr = utf8.decode(bodyBytes, allowMalformed: true);

    if (req.uri.path == '/v1/health') {
      await _sendJson(req, 200, {'ok': true, 'bound_roots': {}});
      return;
    }
    if (req.uri.path == '/v1/fs/list') {
      final path = CloudGlassBridgeClient.normalizeCloudPath(
        req.uri.queryParameters['path'] ?? '/',
      );
      if (path == '/') {
        await _sendJson(req, 200, {
          'ok': true,
          'items': [
            for (final m in mounts)
              {
                'name': m,
                'full_path': '/$m',
                'size': 0,
                'is_dir': true,
                'modified': '',
              },
          ],
        });
        return;
      }
      final top = path.split('/').where((s) => s.isNotEmpty).firstOrNull ?? '';
      if (!mounts.contains(top)) {
        await _sendJson(req, 404, {'ok': false, 'error': 'not found'});
        return;
      }
      await _sendJson(req, 200, {'ok': true, 'items': const []});
      return;
    }
    if (req.uri.path == '/v1/fs/mkdir' && req.method == 'POST') {
      final json = jsonDecode(bodyStr) as Map<String, dynamic>;
      final path = CloudGlassBridgeClient.normalizeCloudPath(
        json['path'] as String,
      );
      dirs.add(path);
      await _sendJson(req, 200, {'ok': true});
      return;
    }
    if (req.uri.path == '/v1/fs/file' && req.method == 'PUT') {
      putCount++;
      final path = CloudGlassBridgeClient.normalizeCloudPath(
        req.uri.queryParameters['path'] ?? '',
      );
      files[path] = bodyStr;
      await _sendJson(req, 200, {'ok': true});
      return;
    }
    if (req.uri.path == '/v1/fs/file' && req.method == 'DELETE') {
      final path = CloudGlassBridgeClient.normalizeCloudPath(
        req.uri.queryParameters['path'] ?? '',
      );
      deletedPaths.add(path);
      final removed = files.remove(path) != null;
      await _sendJson(req, removed ? 200 : 404, {'ok': removed});
      return;
    }
    await _sendJson(req, 404, {'ok': false, 'error': 'not found'});
  }

  Future<void> _sendJson(
    HttpRequest req,
    int statusCode,
    Map<String, dynamic> body,
  ) async {
    req.response
      ..statusCode = statusCode
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    await req.response.close();
  }
}

class _FakeWebDavServer {
  late final HttpServer server;
  String expectedAuthHeader = '';
  final Set<String> dirs = {};
  final Map<String, String> files = {};
  final List<String> deletedPaths = [];
  int putCount = 0;

  String get baseUrl => 'http://127.0.0.1:${server.port}/dav';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> close() async {
    await server.close(force: true);
  }

  Future<void> _handle(HttpRequest req) async {
    final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
    if (expectedAuthHeader.isNotEmpty && auth != expectedAuthHeader) {
      req.response.statusCode = 401;
      await req.response.close();
      return;
    }
    final decodedPath = Uri.decodeFull(req.uri.path);
    final rel = decodedPath.startsWith('/dav')
        ? decodedPath.substring('/dav'.length)
        : decodedPath;
    final cleanRel = rel.replaceAll(RegExp(r'/+$'), '');

    if (req.method == 'OPTIONS') {
      req.response
        ..statusCode = 200
        ..headers.set('DAV', '1,2');
      await req.response.close();
      return;
    }
    if (req.method == 'MKCOL') {
      final existed = dirs.contains(cleanRel);
      dirs.add(cleanRel);
      req.response.statusCode = existed ? 405 : 201;
      await req.response.close();
      return;
    }
    if (req.method == 'PUT') {
      putCount++;
      final body = await utf8.decoder.bind(req).join();
      files[cleanRel] = body;
      req.response.statusCode = 201;
      await req.response.close();
      return;
    }
    if (req.method == 'DELETE') {
      deletedPaths.add(cleanRel);
      final removed = files.remove(cleanRel) != null;
      req.response.statusCode = removed ? 204 : 404;
      await req.response.close();
      return;
    }
    req.response.statusCode = 404;
    await req.response.close();
  }
}

void main() {
  late Directory tempRoot;
  late Directory vaultDir;
  late Directory supportDir;
  late VaultRepository repo;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('purenote_mirror_test_');
    vaultDir = Directory('${tempRoot.path}${Platform.pathSeparator}vault')
      ..createSync(recursive: true);
    supportDir = Directory('${tempRoot.path}${Platform.pathSeparator}support')
      ..createSync(recursive: true);
    repo = VaultRepository(DirectoryVaultFs(vaultDir));
    await repo.init();
  });

  tearDown(() async {
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  test(
    'Google Drive REST v3 mirrors nested books, quick notes, DOCX & clean mind maps as native Google Docs and skips unchanged hashes',
    () async {
      final fakeDrive = _FakeGoogleDriveServer();
      await fakeDrive.start();
      addTearDown(fakeDrive.close);

      // 1. Nested Books + Note + Quick Note + DOCX + Mind Maps (nested & unfiled)
      await repo.createNotebook('医学');
      await repo.createNotebook('生理学', parent: '医学');

      final nestedNote = await repo.createNote('医学/生理学', title: '心肌动作电位');
      final snap1 = await repo.readNote(nestedNote.relativePath);
      await repo.saveNote(
        relativePath: nestedNote.relativePath,
        expectedHash: snap1.hash,
        title: '心肌动作电位',
        html: '<p>0 期快钠通道内流，2 期钙内流平台期。</p>',
        starred: false,
      );

      final quickNote = await repo.createNote('', title: '灵感速记:思考?');
      final snap2 = await repo.readNote(quickNote.relativePath);
      await repo.saveNote(
        relativePath: quickNote.relativePath,
        expectedHash: snap2.hash,
        title: '灵感速记:思考?',
        html: '<p>根目录无书本归属的速记应自动落入 /PureNote/速记。</p>',
        starred: false,
      );

      final docxBytes = writeDocx(const [
        ParagraphBlock(level: 2, inlines: [TextRun('Word 小节')]),
        ParagraphBlock(inlines: [TextRun('从 DOCX 提取的清晰 Markdown 文本。')]),
      ], const {});
      await repo.fs.writeBytesAtomic('医学/临床手册.docx', docxBytes);

      final mindStore = MindMapStore(repo.fs);
      final mapNested = await mindStore.create(
        bookPath: '医学/生理学',
        title: '循环系统导图',
        initialRoot: const MindMapNode(
          id: '11111111-1111-4111-8111-111111111111',
          title: '循环系统导图',
          children: [
            MindMapNode(
              id: '22222222-2222-4222-8222-222222222222',
              title: '心脏泵血',
              backsideNote: '重点掌握心动周期七个时期',
              children: [
                MindMapNode(
                  id: '33333333-3333-4333-8333-333333333333',
                  title: '等容收缩期',
                ),
              ],
            ),
          ],
        ),
      );
      final mapQuick = await mindStore.create(
        bookPath: '',
        title: '随手脑图',
      );

      final settings = AppSettings(
        cloudMirrorProvider: 'google_drive',
        googleDriveClientId: 'test-client-id.apps.googleusercontent.com',
      );
      final driveClient = GoogleDriveClient(
        apiBaseUrl: fakeDrive.baseUrl,
        uploadBaseUrl: fakeDrive.baseUrl,
        oauthTokenUrl: '${fakeDrive.baseUrl}/oauth/token',
      );
      final service = PureNoteMirrorService(
        repoProvider: () => repo,
        settings: settings,
        supportDirProvider: () async => supportDir,
        googleDriveClient: driveClient,
        useDpapiOverride: false,
      );
      addTearDown(service.dispose);

      // Sign in via manual authorization code exchange (PKCE)
      final authUrl = service.buildGoogleOAuthAuthorizeUrl();
      expect(authUrl.queryParameters['code_challenge_method'], 'S256');
      expect(authUrl.queryParameters['access_type'], 'offline');
      final oauthStatus = await service.exchangeGoogleOAuthCode(
        code: 'http://127.0.0.1/callback?code=auth_code_123&state=xyz',
      );
      expect(oauthStatus.signedIn, isTrue);
      expect(oauthStatus.accountEmail, 'scholar@example.com');

      // First full mirror sync
      final report1 = await service.syncAllNow(forceFull: true);
      expect(report1.ok, isTrue, reason: '${report1.errors}');
      expect(report1.scanned, 5);
      expect(report1.uploaded, 5);
      expect(report1.skipped, 0);
      expect(fakeDrive.createDocCalls, 5);

      // Verify exact 1:1 folder hierarchy & native Google Docs mimeType
      final byPath = {
        for (final doc in fakeDrive.docs) fakeDrive.pathOf(doc.id): doc,
      };
      expect(byPath.keys, contains('/PureNote/医学/生理学/心肌动作电位'));
      expect(byPath.keys, contains('/PureNote/速记/灵感速记 思考'));
      expect(byPath.keys, contains('/PureNote/医学/临床手册'));
      expect(byPath.keys, contains('/PureNote/医学/生理学/循环系统导图'));
      expect(byPath.keys, contains('/PureNote/速记/随手脑图'));

      // Verify mind map outline is clean Markdown without <!-- mm:... --> meta
      final mindDoc = byPath['/PureNote/医学/生理学/循环系统导图']!;
      expect(mindDoc.mimeType, GoogleDriveClient.googleDocsMimeType);
      expect(mindDoc.content, contains('# 循环系统导图'));
      expect(mindDoc.content, contains('## 心脏泵血'));
      expect(mindDoc.content, contains('等容收缩期'));
      expect(mindDoc.content, contains('> 重点掌握心动周期七个时期'));
      expect(mindDoc.content, isNot(contains('<!-- mm:')));

      // Verify DOCX extracted readable Markdown
      final wordDoc = byPath['/PureNote/医学/临床手册']!;
      expect(wordDoc.content, contains('Word 小节'));
      expect(wordDoc.content, contains('从 DOCX 提取的清晰 Markdown 文本'));

      // Second sync with zero content/path changes -> hash matches -> zero uploads!
      final createCallsBefore = fakeDrive.createDocCalls;
      final patchCallsBefore = fakeDrive.patchDocCalls;
      final report2 = await service.syncAllNow(forceFull: true);
      expect(report2.ok, isTrue);
      expect(report2.uploaded, 0);
      expect(report2.updated, 0);
      expect(report2.skipped, 5);
      expect(fakeDrive.createDocCalls, createCallsBefore);
      expect(fakeDrive.patchDocCalls, patchCallsBefore);

      // Ensure mindMap id was properly mapped
      expect(
        service.mappingsSnapshot['google_drive::mindmap:${mapNested.id}'],
        isNotNull,
      );
      expect(
        service.mappingsSnapshot['google_drive::mindmap:${mapQuick.id}'],
        isNotNull,
      );

      // Ensure zero secrets or mirror files leaked into local Vault directory
      final vaultPrefixLen = vaultDir.path.length;
      final vaultRelFiles = vaultDir
          .listSync(recursive: true)
          .whereType<File>()
          .map((f) => f.path.substring(vaultPrefixLen).toLowerCase())
          .toList();
      expect(
        vaultRelFiles.any(
          (rel) =>
              rel.contains('oauth') ||
              rel.contains('purenote_mirror') ||
              rel.contains('webdav'),
        ),
        isFalse,
      );
      for (final f in vaultDir.listSync(recursive: true).whereType<File>()) {
        final raw = utf8.decode(f.readAsBytesSync(), allowMalformed: true);
        expect(raw, isNot(contains('acc_initial_token')));
        expect(raw, isNot(contains('ref_secret_token')));
      }
    },
  );

  test(
    'Google Drive rename/move reuses existing driveId via PATCH (zero zombie files), falls back to text/plain, and recreates on 404',
    () async {
      final fakeDrive = _FakeGoogleDriveServer()
        ..rejectMarkdownConversion = true;
      await fakeDrive.start();
      addTearDown(fakeDrive.close);

      await repo.createNotebook('书本A');
      await repo.createNotebook('书本B');
      final note = await repo.createNote('书本A', title: '原始笔记');
      final snap = await repo.readNote(note.relativePath);
      await repo.saveNote(
        relativePath: note.relativePath,
        expectedHash: snap.hash,
        title: '原始笔记',
        html: '<p>第一版内容</p>',
        starred: false,
      );

      final settings = AppSettings(
        cloudMirrorProvider: 'google_drive',
        googleDriveClientId: 'cid',
      );
      final service = PureNoteMirrorService(
        repoProvider: () => repo,
        settings: settings,
        supportDirProvider: () async => supportDir,
        googleDriveClient: GoogleDriveClient(
          apiBaseUrl: fakeDrive.baseUrl,
          uploadBaseUrl: fakeDrive.baseUrl,
          oauthTokenUrl: '${fakeDrive.baseUrl}/oauth/token',
        ),
        useDpapiOverride: false,
      );
      addTearDown(service.dispose);

      await service.exchangeGoogleOAuthCode(code: 'code_ok');

      final first = await service.syncAllNow(forceFull: true);
      expect(first.ok, isTrue);
      expect(fakeDrive.docs.length, 1);
      final originalDocId = fakeDrive.docs.single.id;
      expect(fakeDrive.docs.single.contentType, contains('text/plain'));
      expect(fakeDrive.pathOf(originalDocId), '/PureNote/书本A/原始笔记');

      // Rename & move note to 书本B + edit content
      final movedPath = await repo.moveEntry(note.relativePath, '书本B');
      final movedSnap = await repo.readNote(movedPath);
      await repo.saveNote(
        relativePath: movedPath,
        expectedHash: movedSnap.hash,
        title: '改名后笔记',
        html: '<p>第二版更新内容</p>',
        starred: false,
      );

      final second = await service.syncAllNow(forceFull: true);
      expect(second.ok, isTrue);
      expect(second.updated, 1);
      expect(second.movedOrRenamed, 1);
      // Still strictly 1 doc in Drive with the SAME driveId!
      expect(fakeDrive.docs.length, 1);
      expect(fakeDrive.docs.single.id, originalDocId);
      expect(fakeDrive.pathOf(originalDocId), '/PureNote/书本B/改名后笔记');
      expect(fakeDrive.docs.single.content, contains('第二版更新内容'));

      // Simulate user manually deleting the file on Google Drive (404 on PATCH)
      fakeDrive.items.remove(originalDocId);
      final afterMoveEntries = await repo.entriesIn('书本B');
      final renamedNote = afterMoveEntries.single;
      final snap3 = await repo.readNote(renamedNote.relativePath);
      await repo.saveNote(
        relativePath: renamedNote.relativePath,
        expectedHash: snap3.hash,
        title: '改名后笔记',
        html: '<p>远端删了也能自动重建</p>',
        starred: false,
      );

      final third = await service.syncAllNow(forceFull: true);
      expect(third.ok, isTrue);
      expect(third.uploaded, 1);
      expect(fakeDrive.docs.length, 1);
      expect(fakeDrive.docs.single.id, isNot(originalDocId));
      expect(fakeDrive.docs.single.content, contains('远端删了也能自动重建'));
    },
  );

  test(
    'Google Drive Loopback OAuth sign-in & automatic CloudGlass /gdrive fallback',
    () async {
      final fakeDrive = _FakeGoogleDriveServer();
      await fakeDrive.start();
      addTearDown(fakeDrive.close);

      // 1. Desktop loopback OAuth sign-in
      final settings = AppSettings(
        cloudMirrorProvider: 'google_drive',
        googleDriveClientId: 'loopback-client-id',
      );
      final service = PureNoteMirrorService(
        repoProvider: () => repo,
        settings: settings,
        supportDirProvider: () async => supportDir,
        googleDriveClient: GoogleDriveClient(
          apiBaseUrl: fakeDrive.baseUrl,
          uploadBaseUrl: fakeDrive.baseUrl,
          oauthTokenUrl: '${fakeDrive.baseUrl}/oauth/token',
        ),
        browserLauncher: (authUri) async {
          final redirect = Uri.parse(authUri.queryParameters['redirect_uri']!);
          final state = authUri.queryParameters['state']!;
          final callbackUri = redirect.replace(
            queryParameters: {'code': 'loopback_code_99', 'state': state},
          );
          final client = HttpClient();
          final req = await client.getUrl(callbackUri);
          final resp = await req.close();
          await resp.drain<void>();
          client.close();
        },
        useDpapiOverride: false,
      );
      addTearDown(service.dispose);

      final status = await service.startLoopbackOAuthSignIn();
      expect(status.signedIn, isTrue);
      expect(status.hasRefreshToken, isTrue);
      expect(status.accountEmail, 'scholar@example.com');

      // Token toString must redact secrets
      const tokenSample = GoogleOAuthToken(
        accessToken: 'secret_access_xyz',
        refreshToken: 'secret_refresh_abc',
      );
      expect(tokenSample.toString(), isNot(contains('secret_access_xyz')));
      expect(tokenSample.toString(), isNot(contains('secret_refresh_abc')));

      // 2. Sign out and verify CloudGlass `/gdrive` fallback automatically works
      await service.signOutGoogleDrive();
      final fakeBridge = _FakeCloudGlassServer();
      await fakeBridge.start();
      addTearDown(fakeBridge.close);

      await repo.createNote('', title: '兜底测试笔记');
      final fallbackService = PureNoteMirrorService(
        repoProvider: () => repo,
        settings: AppSettings(cloudMirrorProvider: 'google_drive'),
        supportDirProvider: () async => supportDir,
        bridgeConfigLoader: () async => CloudGlassBridgeConfig(
          baseUrl: fakeBridge.baseUrl,
          token: 'cgb_test',
          useCompanionV1: true,
        ),
        useDpapiOverride: false,
      );
      addTearDown(fallbackService.dispose);

      expect(await fallbackService.checkConnection(), isTrue);
      final report = await fallbackService.syncAllNow(forceFull: true);
      expect(report.ok, isTrue);
      expect(
        fakeBridge.files.keys,
        contains('/gdrive/PureNote/速记/兜底测试笔记.md'),
      );
    },
  );

  test(
    'Aliyun & Quark mirrors via CloudGlass and WebDAV clean old paths on rename without zombie files',
    () async {
      // A. Aliyun via CloudGlass Bridge
      final fakeBridge = _FakeCloudGlassServer();
      await fakeBridge.start();
      addTearDown(fakeBridge.close);

      await repo.createNotebook('工作');
      final workNote = await repo.createNote('工作', title: '周报初稿');
      final snap = await repo.readNote(workNote.relativePath);
      await repo.saveNote(
        relativePath: workNote.relativePath,
        expectedHash: snap.hash,
        title: '周报初稿',
        html: '<p>完成了第一阶段交付。</p>',
        starred: false,
      );

      final aliyunSettings = AppSettings(
        cloudMirrorProvider: 'aliyun',
        cloudMirrorAliyunRoot: '/aliyun/PureNote',
      );
      final aliyunService = PureNoteMirrorService(
        repoProvider: () => repo,
        settings: aliyunSettings,
        supportDirProvider: () async => supportDir,
        bridgeConfigLoader: () async => CloudGlassBridgeConfig(
          baseUrl: fakeBridge.baseUrl,
          token: 'cgb_aliyun',
          useCompanionV1: true,
        ),
        useDpapiOverride: false,
      );
      addTearDown(aliyunService.dispose);

      final r1 = await aliyunService.syncAllNow(forceFull: true);
      expect(r1.ok, isTrue);
      expect(
        fakeBridge.files['/aliyun/PureNote/工作/周报初稿.md'],
        contains('完成了第一阶段交付'),
      );

      // Rename note -> new path written, old path deleted -> zero zombie files!
      await repo.renameEntry(workNote.relativePath, '周报终稿');
      final r2 = await aliyunService.syncAllNow(forceFull: true);
      expect(r2.ok, isTrue);
      expect(r2.movedOrRenamed, 1);
      expect(fakeBridge.files.containsKey('/aliyun/PureNote/工作/周报初稿.md'), isFalse);
      expect(fakeBridge.files.containsKey('/aliyun/PureNote/工作/周报终稿.md'), isTrue);
      expect(fakeBridge.deletedPaths, contains('/aliyun/PureNote/工作/周报初稿.md'));

      // B. Quark via standard WebDAV (Basic Auth + MKCOL + PUT + DELETE old path)
      final fakeWebdav = _FakeWebDavServer()
        ..expectedAuthHeader =
            'Basic ${base64Encode(utf8.encode('alice:topsecret'))}';
      await fakeWebdav.start();
      addTearDown(fakeWebdav.close);

      final quarkSettings = AppSettings(
        cloudMirrorProvider: 'quark',
        cloudMirrorWebdavUrl: fakeWebdav.baseUrl,
        cloudMirrorWebdavUsername: 'alice',
      );
      final quarkService = PureNoteMirrorService(
        repoProvider: () => repo,
        settings: quarkSettings,
        supportDirProvider: () async => supportDir,
        useDpapiOverride: false,
      );
      addTearDown(quarkService.dispose);

      await quarkService.saveWebdavPassword('topsecret');
      expect(await quarkService.hasWebdavPassword(), isTrue);
      expect(await quarkService.checkConnection(), isTrue);

      final w1 = await quarkService.syncAllNow(forceFull: true);
      expect(w1.ok, isTrue);
      expect(
        fakeWebdav.files['/PureNote/工作/周报终稿.md'],
        contains('完成了第一阶段交付'),
      );

      // Rename book 工作 -> 项目管理 and verify old WebDAV file is deleted
      await repo.renameNotebook('工作', '项目管理');
      final w2 = await quarkService.syncAllNow(forceFull: true);
      expect(w2.ok, isTrue);
      expect(w2.movedOrRenamed, 1);
      expect(fakeWebdav.files.containsKey('/PureNote/工作/周报终稿.md'), isFalse);
      expect(fakeWebdav.files.containsKey('/PureNote/项目管理/周报终稿.md'), isTrue);
      expect(fakeWebdav.deletedPaths, contains('/PureNote/工作/周报终稿.md'));
    },
  );

  test(
    'Zero-blocking exit markNoteDirty/markMindMapDirty persists dirty queue and resumes on next startup',
    () async {
      final fakeDrive = _FakeGoogleDriveServer()..failAllUploads = true;
      await fakeDrive.start();
      addTearDown(fakeDrive.close);

      final note = await repo.createNote('', title: '离线编辑笔记');
      final snap = await repo.readNote(note.relativePath);
      await repo.saveNote(
        relativePath: note.relativePath,
        expectedHash: snap.hash,
        title: '离线编辑笔记',
        html: '<p>断网时写下的内容，重启后必须自动补传。</p>',
        starred: false,
      );
      final mindDoc = await MindMapStore(repo.fs).create(
        bookPath: '',
        title: '离线脑图',
      );

      final settings = AppSettings(
        cloudMirrorProvider: 'google_drive',
        googleDriveClientId: 'offline-cid',
      );
      final service1 = PureNoteMirrorService(
        repoProvider: () => repo,
        settings: settings,
        supportDirProvider: () async => supportDir,
        googleDriveClient: GoogleDriveClient(
          apiBaseUrl: fakeDrive.baseUrl,
          uploadBaseUrl: fakeDrive.baseUrl,
          oauthTokenUrl: '${fakeDrive.baseUrl}/oauth/token',
        ),
        useDpapiOverride: false,
      );
      await service1.exchangeGoogleOAuthCode(code: 'offline_code');

      // Measure synchronous return latency of markNoteDirty & markMindMapDirty
      final sw = Stopwatch()..start();
      service1.markNoteDirty(
        relativePath: note.relativePath,
        noteId: note.id,
        triggerFlush: true,
      );
      service1.markMindMapDirty(
        mindMapId: mindDoc.id,
        triggerFlush: true,
      );
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(25));
      expect(service1.pendingCount, 2);

      // Flush while network is failing -> dirty queue must persist untouched!
      await service1.flushDirtyQueue();
      expect(service1.pendingCount, 2);
      expect(fakeDrive.docs, isEmpty);
      service1.dispose();

      // Simulate app restart after network recovers!
      fakeDrive.failAllUploads = false;
      final service2 = PureNoteMirrorService(
        repoProvider: () => repo,
        settings: settings,
        supportDirProvider: () async => supportDir,
        googleDriveClient: GoogleDriveClient(
          apiBaseUrl: fakeDrive.baseUrl,
          uploadBaseUrl: fakeDrive.baseUrl,
          oauthTokenUrl: '${fakeDrive.baseUrl}/oauth/token',
        ),
        useDpapiOverride: false,
      );
      addTearDown(service2.dispose);

      service2.onAppStarted();

      // Wait briefly for background async startup flush to finish
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while ((service2.pendingCount > 0 || fakeDrive.docs.length < 2) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      expect(service2.pendingCount, 0);
      expect(fakeDrive.docs.length, 2);
      final paths = fakeDrive.docs.map((d) => fakeDrive.pathOf(d.id)).toSet();
      expect(paths, containsAll(['/PureNote/速记/离线编辑笔记', '/PureNote/速记/离线脑图']));
    },
  );

  test(
    'MirrorProvider helpers, segment sanitization, and OAuth refresh token renewal',
    () async {
      expect(
        MirrorProvider.fromStorageValue('google_drive'),
        MirrorProvider.googleDrive,
      );
      expect(MirrorProvider.fromStorageValue('aliyun'), MirrorProvider.aliyun);
      expect(MirrorProvider.fromStorageValue('quark'), MirrorProvider.quark);
      expect(MirrorProvider.fromStorageValue('unknown'), MirrorProvider.off);
      expect(sanitizeMirrorSegment('  A/B:C*D?  '), 'A B C D');
      expect(sanitizeMirrorSegment('CON'), 'CON-Note');
      expect(mirrorBookSegments(''), ['速记']);
      expect(mirrorBookSegments('数学/高数:上'), ['数学', '高数 上']);

      final fakeDrive = _FakeGoogleDriveServer();
      await fakeDrive.start();
      addTearDown(fakeDrive.close);

      final client = GoogleDriveClient(
        apiBaseUrl: fakeDrive.baseUrl,
        uploadBaseUrl: fakeDrive.baseUrl,
        oauthTokenUrl: '${fakeDrive.baseUrl}/oauth/token',
      );
      addTearDown(client.close);

      const expiredToken = GoogleOAuthToken(
        accessToken: 'expired_access',
        refreshToken: 'valid_refresh_token',
        expiresAtMs: 1000,
      );
      GoogleOAuthToken? persisted;
      final freshAccess = await client.ensureValidAccessToken(
        clientId: 'cid',
        currentToken: expiredToken,
        onTokenUpdated: (updated) async {
          persisted = updated;
        },
      );
      expect(freshAccess, 'acc_refreshed_1');
      expect(fakeDrive.tokenRefreshCalls, 1);
      expect(persisted?.refreshToken, 'valid_refresh_token');
    },
  );

  test(
    'Windows auto-discover prioritizes PureCloud bridge file and falls back cleanly',
    () async {
      if (!Platform.isWindows) return;
      final tmp = await Directory.systemTemp.createTemp('purecloud-discover-');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final pureCloudFile = File(
        '${tmp.path}${Platform.pathSeparator}PureCloud${Platform.pathSeparator}companion_bridge.json',
      );
      final legacyFile = File(
        '${tmp.path}${Platform.pathSeparator}CloudGlass${Platform.pathSeparator}companion_bridge.json',
      );
      await legacyFile.parent.create(recursive: true);
      await legacyFile.writeAsString(
        jsonEncode({
          'enabled': true,
          'port': 5246,
          'bridge_token': 'cgb_legacy_tok',
          'notes_root': '/quark/LegacyVault',
        }),
      );

      // Falls back to legacy path when PureCloud file does not exist yet.
      final fallbackCfg = await CloudGlassBridgeClient.autoDiscoverWindows(
        customCandidates: [pureCloudFile.path, legacyFile.path],
      );
      expect(fallbackCfg, isNotNull);
      expect(fallbackCfg!.baseUrl, 'http://127.0.0.1:5246');
      expect(fallbackCfg.token, 'cgb_legacy_tok');

      // Prioritizes PureCloud path as soon as it exists.
      await pureCloudFile.parent.create(recursive: true);
      await pureCloudFile.writeAsString(
        jsonEncode({
          'enabled': true,
          'port': 5245,
          'bridge_token': 'cgb_purecloud_tok',
          'notes_root': '/quark/RecordingVault',
        }),
      );
      final preferredCfg = await CloudGlassBridgeClient.autoDiscoverWindows(
        customCandidates: [pureCloudFile.path, legacyFile.path],
      );
      expect(preferredCfg, isNotNull);
      expect(preferredCfg!.baseUrl, 'http://127.0.0.1:5245');
      expect(preferredCfg.token, 'cgb_purecloud_tok');
    },
  );

  test(
    'PureNoteMirrorService probes PureCloud on startup and surfaces PureCloud label',
    () async {
      final tmp = await Directory.systemTemp.createTemp('purecloud-mirror-');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final vaultDir = Directory('${tmp.path}${Platform.pathSeparator}vault');
      final supportDir = Directory('${tmp.path}${Platform.pathSeparator}sup');
      await vaultDir.create(recursive: true);
      await supportDir.create(recursive: true);

      final fakeBridge = _FakeCloudGlassServer();
      await fakeBridge.start();
      addTearDown(fakeBridge.close);

      final repo = VaultRepository(DirectoryVaultFs(vaultDir));
      await repo.init();
      final settings = AppSettings(cloudMirrorProvider: 'aliyun');
      final service = PureNoteMirrorService(
        repoProvider: () => repo,
        settings: settings,
        supportDirProvider: () async => supportDir,
        bridgeConfigLoader: () async => CloudGlassBridgeConfig(
          baseUrl: fakeBridge.baseUrl,
          token: 'cgb_test_token',
          useCompanionV1: true,
        ),
      );
      addTearDown(service.dispose);

      service.onAppStarted();
      final deadline = DateTime.now().add(const Duration(seconds: 4));
      while (!service.isConnected && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      expect(service.isConnected, isTrue);
      expect(service.connectionSummary(zh: true), contains('PureCloud'));
      expect(service.connectionSummary(zh: false), contains('PureCloud'));
    },
  );
}
