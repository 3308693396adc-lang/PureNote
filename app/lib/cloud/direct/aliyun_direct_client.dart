import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../purenote_cloud_backend.dart';
import 'direct_credentials_store.dart';

class AliyunRemoteItem {
  const AliyunRemoteItem({
    required this.fileId,
    required this.name,
    required this.isFolder,
    this.size = 0,
  });

  final String fileId;
  final String name;
  final bool isFolder;
  final int size;
}

/// Standalone Aliyun Drive (`https://openapi.alipan.com`) client:
/// - Supports Refresh Token auto-renewal via OpenList public token bridge
///   (`https://api.oplist.org/alicloud/renewapi`), legacy web token endpoint,
///   or custom OAuth `clientId` / `clientSecret`.
/// - Automatically creates `Pure Note` and syncs
///   `Pure Note` via SHA-1 rapid upload + 10MB chunked PUT + atomic rename.
class AliyunDirectClient {
  AliyunDirectClient({
    required this.credentials,
    this.onCredentialsUpdated,
    String apiBaseUrl = defaultApiBaseUrl,
    this.openListRenewUrl = defaultOpenListRenewUrl,
    this.legacyWebTokenUrl = defaultLegacyWebTokenUrl,
    HttpClient Function()? httpClientFactory,
  }) : apiBaseUrl = apiBaseUrl.replaceAll(RegExp(r'/+$'), ''),
       _httpClientFactory = httpClientFactory ?? HttpClient.new;

  static const String defaultApiBaseUrl = 'https://openapi.alipan.com';
  static const String defaultOpenListRenewUrl =
      'https://api.oplist.org/alicloud/renewapi';
  static const String defaultLegacyWebTokenUrl =
      'https://auth.aliyundrive.com/v2/account/token';
  static const String tokenHelperWebUrl = 'https://api.oplist.org/';
  static const String _desktopUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  // Independent clients are created by settings, the watcher and manual sync.
  // Share the server's cooldown so a new client cannot immediately retry.
  static final _retryAt = <String, DateTime>{};
  static final _nextRequest = <String, DateTime>{};
  static Duration retryDelay([String origin = defaultApiBaseUrl]) {
    final until = _retryAt[origin];
    if (until == null) return Duration.zero;
    final remaining = until.difference(DateTime.now());
    return remaining.isNegative ? Duration.zero : remaining;
  }

  Future<void> _pace() async {
    final now = DateTime.now();
    final next = _nextRequest[apiBaseUrl];
    final slot = next != null && next.isAfter(now) ? next : now;
    _nextRequest[apiBaseUrl] = slot.add(const Duration(milliseconds: 150));
    if (slot.isAfter(now)) await Future<void>.delayed(slot.difference(now));
    if (retryDelay(apiBaseUrl) > Duration.zero) {
      throw const HttpException('阿里云盘请求过于频繁 (HTTP 429)');
    }
  }

  static const int _partSizeBytes = 10 * 1024 * 1024;

  AliyunDirectCredentials credentials;
  final Future<void> Function(AliyunDirectCredentials updated)?
  onCredentialsUpdated;
  final String apiBaseUrl;
  final String openListRenewUrl;
  final String legacyWebTokenUrl;
  final HttpClient Function() _httpClientFactory;
  HttpClient? _client;

  final Map<String, String> _folderIdCache = {};

  bool _closed = false;
  HttpClient get _http {
    if (_closed) throw StateError('网盘连接已关闭');
    _client ??= _httpClientFactory()
      ..connectionTimeout = const Duration(seconds: 15);
    return _client!;
  }

  void close() {
    _client?.close(force: true);
    _closed = true;
  }

  Future<({int statusCode, String body})> _rawPostJson(
    Uri uri,
    Map<String, dynamic> payload, {
    String? bearerToken,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final encoded = utf8.encode(jsonEncode(payload));
    final req = await _http.postUrl(uri);
    req.headers.set(HttpHeaders.userAgentHeader, _desktopUa);
    req.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/json; charset=UTF-8',
    );
    if (bearerToken != null && bearerToken.isNotEmpty) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearerToken');
    }
    req.contentLength = encoded.length;
    req.add(encoded);
    final resp = await req.close().timeout(timeout);
    final text = await utf8.decoder.bind(resp).join();
    if (resp.statusCode == HttpStatus.tooManyRequests) {
      final value = resp.headers.value(HttpHeaders.retryAfterHeader);
      final now = DateTime.now();
      var seconds = int.tryParse(value ?? '');
      if (seconds == null && value != null) {
        try {
          seconds = HttpDate.parse(value).difference(now).inSeconds + 1;
        } on FormatException {
          seconds = null;
        } on HttpException {
          seconds = null;
        }
      }
      final until = now.add(Duration(seconds: (seconds ?? 5).clamp(1, 3600)));
      if (until.isAfter(_retryAt[apiBaseUrl] ?? now)) _retryAt[apiBaseUrl] = until;
    }
    return (statusCode: resp.statusCode, body: text);
  }

  // OpenList's QR driver requires GET. Never propagate the credential-bearing
  // URL via a redirect, transport exception, or an echoed error response.
  Future<({int statusCode, String body})> _renewOpenList(String token) async {
    const timeout = Duration(seconds: 25);
    try {
      final endpoint = Uri.parse(openListRenewUrl);
      final uri = endpoint.replace(
        queryParameters: {
          ...endpoint.queryParameters,
          'refresh_ui': token,
          'server_use': 'true',
          'driver_txt': 'alicloud_qr',
        },
      );
      final request = await _http.getUrl(uri).timeout(timeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      final response = await request.close().timeout(timeout);
      final body = await utf8.decoder.bind(response).join().timeout(timeout);
      return (statusCode: response.statusCode, body: body);
    } on TimeoutException {
      throw TimeoutException('阿里云盘续期超时');
    } on Exception {
      throw const HttpException('无法连接阿里云盘续期服务');
    }
  }

  /// Ensures `accessToken` is valid, refreshing via `refreshToken` when needed.
  Future<String> ensureAccessToken({bool forceRefresh = false}) async {
    if (!forceRefresh && credentials.isAccessTokenFresh) {
      return credentials.accessToken.trim();
    }
    final rt = credentials.refreshToken.trim();
    if (rt.isEmpty) {
      if (!forceRefresh && credentials.accessToken.trim().isNotEmpty) {
        return credentials.accessToken.trim();
      }
      throw StateError('请先填写阿里云盘 Refresh Token');
    }

    var viaOpenList = false;
    ({int statusCode, String body}) res;
    if (credentials.oauthTokenUrl.trim().isNotEmpty) {
      res = await _rawPostJson(Uri.parse(credentials.oauthTokenUrl.trim()), {
        'grant_type': 'refresh_token',
        'refresh_token': rt,
        if (credentials.clientId.trim().isNotEmpty)
          'client_id': credentials.clientId.trim(),
        if (credentials.clientSecret.trim().isNotEmpty)
          'client_secret': credentials.clientSecret.trim(),
      });
    } else if (credentials.clientId.trim().isNotEmpty &&
        credentials.clientSecret.trim().isNotEmpty) {
      res = await _rawPostJson(Uri.parse('$apiBaseUrl/oauth/access_token'), {
        'client_id': credentials.clientId.trim(),
        'client_secret': credentials.clientSecret.trim(),
        'grant_type': 'refresh_token',
        'refresh_token': rt,
      });
    } else {
      viaOpenList = true;
      res = await _renewOpenList(rt);
      if (res.statusCode != 200 && rt.length <= 48) {
        final legacy = await _rawPostJson(Uri.parse(legacyWebTokenUrl), {
          'grant_type': 'refresh_token',
          'refresh_token': rt,
        });
        if (legacy.statusCode == 200) {
          viaOpenList = false;
          res = legacy;
        }
      }
    }

    Map<String, dynamic>? map;
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map) map = Map<String, dynamic>.from(decoded);
    } catch (_) {}

    if (viaOpenList) {
      final reason = '${map?['text'] ?? map?['message'] ?? ''}'.toLowerCase();
      if (reason.contains('invalid refresh_token') ||
          reason.contains('invalid_grant') ||
          res.statusCode == 401) {
        throw const HttpException('阿里云盘授权已过期，请重新扫码获取刷新令牌');
      }
      if (res.statusCode != 200 || map == null) {
        throw HttpException('阿里云盘续期服务异常 (HTTP ${res.statusCode})');
      }
    }
    if (res.statusCode != 200 || map == null) {
      final detail = DirectCloudHttpUtils.sanitizeSecrets(
        '${map?['message'] ?? map?['error_description'] ?? res.body}',
        [rt, credentials.clientSecret],
      );
      if (res.statusCode == 400 ||
          res.statusCode == 401 ||
          res.statusCode == 403) {
        throw HttpException(
          '阿里云盘登录已过期，请重新配置 Refresh Token (HTTP ${res.statusCode})：$detail',
        );
      }
      throw HttpException('刷新阿里云盘令牌失败 (HTTP ${res.statusCode})：$detail');
    }

    final nextAccess = '${map['access_token'] ?? ''}'.trim();
    if (nextAccess.isEmpty) {
      throw const HttpException('阿里云盘续期响应未包含 access_token');
    }
    final nextRefresh = '${map['refresh_token'] ?? ''}'.trim();
    final expiresIn = (map['expires_in'] as num?)?.toInt() ?? 7200;
    final expiresAtMs =
        DateTime.now().toUtc().millisecondsSinceEpoch + expiresIn * 1000;

    credentials = credentials.copyWith(
      accessToken: nextAccess,
      refreshToken: nextRefresh.isNotEmpty ? nextRefresh : rt,
      expiresAtMs: expiresAtMs,
    );
    await onCredentialsUpdated?.call(credentials);
    return nextAccess;
  }

  Future<Map<String, dynamic>> _postApi(
    String path,
    Map<String, dynamic> payload, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    var token = await ensureAccessToken();
    var refreshed = false;
    var retries = 0;
    late ({int statusCode, String body}) res;
    Map<String, dynamic>? map;
    while (true) {
      await _pace();
      res = await _rawPostJson(
        Uri.parse('$apiBaseUrl$path'),
        payload,
        bearerToken: token,
        timeout: timeout,
      );
      map = null;
      try {
        final decoded = jsonDecode(res.body);
        if (decoded is Map) map = Map<String, dynamic>.from(decoded);
      } on FormatException {
        // A proxy may return an HTML error page.
      }
      final expired =
          res.statusCode == HttpStatus.unauthorized ||
          ((res.statusCode == 400 || res.statusCode == 403) &&
              const {
                'AccessTokenInvalid',
                'AccessTokenExpired',
                'InvalidAccessToken',
              }.contains(map?['code']));
      if (expired && !refreshed && credentials.refreshToken.trim().isNotEmpty) {
        refreshed = true;
        token = await ensureAccessToken(
          forceRefresh: token == credentials.accessToken,
        );
        continue;
      }
      if (res.statusCode == HttpStatus.tooManyRequests) {
        if (retries > 0 && retryDelay(apiBaseUrl).inSeconds < 10) {
          _retryAt[apiBaseUrl] = DateTime.now().add(Duration(seconds: retries == 1 ? 10 : 45));
        }
        final delay = retryDelay(apiBaseUrl);
        if (retries++ >= 2 || delay > const Duration(seconds: 15)) break;
        await Future<void>.delayed(delay + const Duration(milliseconds: 80));
        continue;
      }
      break;
    }
    if (res.statusCode != HttpStatus.ok &&
        res.statusCode != HttpStatus.created) {
      final detail = DirectCloudHttpUtils.sanitizeSecrets(
        '${map?['message'] ?? map?['code'] ?? res.body}',
        [credentials.accessToken, credentials.refreshToken],
      );
      throw HttpException('阿里云盘接口报错 (HTTP ${res.statusCode})：$detail');
    }
    return map ?? <String, dynamic>{};
  }

  /// Resolves `driveId` (`resource_drive_id` or `backup_drive_id`) and nickname.
  Future<({String driveId, String nickname})> verifyAndResolveDrive({
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh &&
        credentials.driveId.trim().isNotEmpty &&
        credentials.nickname.trim().isNotEmpty) {
      await ensureAccessToken();
      return (
        driveId: credentials.driveId.trim(),
        nickname: credentials.nickname.trim(),
      );
    }

    final map = await _postApi('/adrive/v1.0/user/getDriveInfo', const {});
    final wantBackup = credentials.driveScope == 'backup';
    final resourceId = '${map['resource_drive_id'] ?? ''}'.trim();
    final backupId = '${map['backup_drive_id'] ?? ''}'.trim();
    final defaultId = '${map['default_drive_id'] ?? ''}'.trim();
    final resolvedDriveId = wantBackup
        ? (backupId.isNotEmpty
              ? backupId
              : (defaultId.isNotEmpty ? defaultId : resourceId))
        : (resourceId.isNotEmpty
              ? resourceId
              : (defaultId.isNotEmpty ? defaultId : backupId));
    if (resolvedDriveId.isEmpty) {
      throw const HttpException('未能从阿里云盘获取有效的盘位 ID (drive_id)');
    }
    final nick = [map['nick_name'], map['name'], map['user_name'], credentials.nickname]
        .whereType<String>().map((v) => v.trim()).firstWhere((v) => v.isNotEmpty, orElse: () => '阿里云盘');
    if (resolvedDriveId != credentials.driveId ||
        (nick.isNotEmpty && nick != credentials.nickname)) {
      credentials = credentials.copyWith(
        driveId: resolvedDriveId,
        nickname: nick,
      );
      await onCredentialsUpdated?.call(credentials);
    }
    return (driveId: resolvedDriveId, nickname: nick);
  }

  Future<String> _ensureDriveId() async {
    if (credentials.driveId.trim().isNotEmpty) {
      return credentials.driveId.trim();
    }
    final info = await verifyAndResolveDrive();
    return info.driveId;
  }

  Future<List<AliyunRemoteItem>> listFolder(String parentFileId) async {
    final driveId = await _ensureDriveId();
    final out = <AliyunRemoteItem>[];
    var marker = '';
    final seenMarkers = <String>{};
    while (true) {
      final map = await _postApi('/adrive/v1.0/openFile/list', {
        'drive_id': driveId,
        'parent_file_id': parentFileId,
        'limit': 200,
        if (marker.isNotEmpty) 'marker': marker,
        'order_by': 'name',
        'order_direction': 'ASC',
      });
      final items = (map['items'] as List?) ?? const [];
      for (final raw in items.whereType<Map>()) {
        final id = '${raw['file_id'] ?? ''}'.trim();
        final name = '${raw['name'] ?? ''}'.trim();
        if (id.isEmpty || name.isEmpty) continue;
        out.add(
          AliyunRemoteItem(
            fileId: id,
            name: name,
            isFolder: '${raw['type'] ?? ''}' == 'folder',
            size: (raw['size'] as num?)?.toInt() ?? 0,
          ),
        );
      }
      marker = '${map['next_marker'] ?? ''}'.trim();
      if (marker.isEmpty) break;
      if (!seenMarkers.add(marker)) {
        throw const HttpException('阿里云盘目录分页异常，已停止同步');
      }
    }
    return out;
  }

  Future<String> ensureSingleFolder(
    String parentFileId,
    String folderName,
  ) async {
    final driveId = await _ensureDriveId();
    final cacheKey = '$driveId::$parentFileId/$folderName';
    final cached = _folderIdCache[cacheKey];
    if (cached != null && cached.isNotEmpty) return cached;

    final siblings = await listFolder(parentFileId);
    for (final s in siblings) {
      if (s.isFolder && s.name == folderName) {
        _folderIdCache[cacheKey] = s.fileId;
        return s.fileId;
      }
    }

    final created = await _postApi('/adrive/v1.0/openFile/create', {
      'drive_id': driveId,
      'parent_file_id': parentFileId,
      'name': folderName,
      'type': 'folder',
      'check_name_mode': 'refuse',
    });
    final id = '${created['file_id'] ?? ''}'.trim();
    if (id.isEmpty) {
      throw HttpException('阿里云盘创建目录「$folderName」失败：缺少 file_id');
    }
    _folderIdCache[cacheKey] = id;
    return id;
  }

  /// Create only the standalone notes folder and its object store.
  Future<({String pureNoteFileId, String objectsFileId})>
  ensureNoteStructure() async {
    final pureNoteId = await ensureSingleFolder('root', kPureNoteRelativeSyncDir);
    final objectsId = await ensureSingleFolder(pureNoteId, 'objects');
    return (pureNoteFileId: pureNoteId, objectsFileId: objectsId);
  }

  Future<List<AliyunRemoteItem>> findAllChildFiles(
    String parentFileId,
    String fileName,
  ) async {
    final items = await listFolder(parentFileId);
    return [
      for (final item in items)
        if (!item.isFolder && item.name == fileName) item,
    ];
  }

  Future<AliyunRemoteItem?> findChildFile(
    String parentFileId,
    String fileName,
  ) async {
    final matches = await findAllChildFiles(parentFileId, fileName);
    return matches.isEmpty ? null : matches.last;
  }

  Future<Uint8List> downloadFileBytes(
    String fileId, {
    bool Function()? isCancelled,
  }) async {
    final driveId = await _ensureDriveId();
    final map = await _postApi('/adrive/v1.0/openFile/getDownloadUrl', {
      'drive_id': driveId,
      'file_id': fileId,
      'expire_sec': 3600,
    });
    final dlUrl = '${map['url'] ?? ''}'.trim();
    if (dlUrl.isEmpty) {
      throw const HttpException('阿里云盘未返回有效文件下载直链');
    }
    final uri = Uri.parse(dlUrl);
    for (final referer in const <String?>[
      'https://www.alipan.com/',
      'https://www.aliyundrive.com/',
      null,
    ]) {
      final req = await _http.getUrl(uri);
      req.headers.set(HttpHeaders.userAgentHeader, _desktopUa);
      if (referer != null) {
        req.headers.set(HttpHeaders.refererHeader, referer);
      }
      final resp = await req.close().timeout(const Duration(seconds: 90));
      if (resp.statusCode == HttpStatus.ok ||
          resp.statusCode == HttpStatus.partialContent) {
        return DirectCloudHttpUtils.readResponseBytes(
          resp,
          isCancelled: isCancelled,
        );
      }
      await resp.drain<void>();
      if (resp.statusCode != HttpStatus.forbidden) {
        throw HttpException('阿里云盘下载失败 (HTTP ${resp.statusCode})');
      }
    }
    throw const HttpException('阿里云盘下载被拒绝 (HTTP 403)');
  }

  Future<String> uploadBytes({
    required String parentFileId,
    required String fileName,
    required List<int> bytes,
    String? existingFileId,
    Set<String>? observedManifestIds,
  }) async {
    final driveId = await _ensureDriveId();
    final hasOld = existingFileId != null && existingFileId.trim().isNotEmpty;
    final uploadName = hasOld
        ? '.purenote_tmp_${DateTime.now().millisecondsSinceEpoch}_$fileName'
        : fileName;
    final totalBytes = bytes.length;
    final sha1Hex = sha1.convert(bytes).toString().toUpperCase();
    final partCount = totalBytes == 0
        ? 1
        : ((totalBytes + _partSizeBytes - 1) ~/ _partSizeBytes);
    final partInfoList = [
      for (var i = 1; i <= partCount; i++) {'part_number': i},
    ];

    final createResp = await _postApi('/adrive/v1.0/openFile/create', {
      'drive_id': driveId,
      'parent_file_id': parentFileId,
      'name': uploadName,
      'type': 'file',
      'check_name_mode': 'auto_rename',
      'size': totalBytes,
      'part_info_list': partInfoList,
      if (totalBytes > 0) 'content_hash': sha1Hex,
      if (totalBytes > 0) 'content_hash_name': 'sha1',
    });

    final fileId = '${createResp['file_id'] ?? ''}'.trim();
    final uploadId = '${createResp['upload_id'] ?? ''}'.trim();
    final rapidUpload = createResp['rapid_upload'] == true;
    final serverName = '${createResp['file_name'] ?? uploadName}'.trim();
    if (fileId.isEmpty) {
      throw HttpException('阿里云盘创建上传任务《$fileName》失败：缺少 file_id');
    }

    if (!rapidUpload) {
      final serverParts = (createResp['part_info_list'] as List?) ?? const [];
      for (var i = 0; i < partCount; i++) {
        final start = i * _partSizeBytes;
        final endExclusive = (start + _partSizeBytes) < totalBytes
            ? (start + _partSizeBytes)
            : totalBytes;
        final partUrl = (i < serverParts.length && serverParts[i] is Map)
            ? '${(serverParts[i] as Map)['upload_url'] ?? ''}'.trim()
            : '';
        if (partUrl.isEmpty) {
          throw HttpException('阿里云盘未返回第 ${i + 1} 分片上传地址');
        }
        final chunk = totalBytes == 0
            ? Uint8List(0)
            : Uint8List.fromList(bytes.sublist(start, endExclusive));
        final putReq = await _http.putUrl(Uri.parse(partUrl));
        putReq.contentLength = chunk.length;
        putReq.add(chunk);
        final putResp = await putReq.close().timeout(
          const Duration(seconds: 120),
        );
        if (putResp.statusCode != HttpStatus.ok &&
            putResp.statusCode != HttpStatus.created) {
          final errText = await utf8.decoder.bind(putResp).join();
          throw HttpException(
            '阿里云盘上传分片 ${i + 1}/$partCount 失败 (HTTP ${putResp.statusCode})：$errText',
          );
        }
        await putResp.drain<void>();
      }

      await _postApi('/adrive/v1.0/openFile/complete', {
        'drive_id': driveId,
        'file_id': fileId,
        'upload_id': uploadId,
      });
    }

    final needsCanonicalRename =
        hasOld || (serverName.isNotEmpty && serverName != fileName);
    if (needsCanonicalRename) {
      final staleIds = <String>{if (hasOld) existingFileId.trim()};
      try {
        final siblings = await listFolder(parentFileId);
        for (final item in siblings) {
          if (item.isFolder || item.fileId == fileId) continue;
          if (item.name == fileName ||
              (item.name.startsWith('.purenote_tmp_') &&
                  item.name.endsWith('_$fileName'))) {
            if (observedManifestIds != null && !observedManifestIds.contains(item.fileId)) {
              throw const HttpException('另一台设备正在更新同步清单，请重试');
            }
            staleIds.add(item.fileId);
          }
        }
      } catch (_) {
        if (observedManifestIds != null) rethrow;
      }
      for (final oldId in staleIds) {
        if (oldId.isEmpty || oldId == fileId) continue;
        try {
          await deleteFileById(oldId);
        } catch (_) {}
      }
      try {
        await _postApi('/adrive/v1.0/openFile/update', {
          'drive_id': driveId,
          'file_id': fileId,
          'name': fileName,
          'check_name_mode': 'refuse',
        });
      } catch (_) {
        // Never delete an unseen peer's newly published manifest.
        if (observedManifestIds != null) rethrow;
        // Concurrent peer write may have placed a sibling right before rename;
        // remove older siblings once more and complete atomic rename cleanly.
        try {
          final collisions = await findAllChildFiles(parentFileId, fileName);
          for (final item in collisions) {
            if (item.fileId != fileId) {
              await deleteFileById(item.fileId);
            }
          }
        } catch (_) {}
        await _postApi('/adrive/v1.0/openFile/update', {
          'drive_id': driveId,
          'file_id': fileId,
          'name': fileName,
          'check_name_mode': 'refuse',
        });
      }
    }
    return fileId;
  }

  Future<void> deleteFileById(String fileId) async {
    if (fileId.trim().isEmpty) return;
    final driveId = await _ensureDriveId();
    await _postApi('/adrive/v1.0/openFile/recyclebin/trash', {
      'drive_id': driveId,
      'file_id': fileId.trim(),
    });
  }
}

/// `PureNoteCloudBackend` implementation over standalone `AliyunDirectClient`.
class AliyunDirectBackend implements DirectNoteBackend {
  AliyunDirectBackend(this.client, {this.ownsClient = true});

  final AliyunDirectClient client;
  final bool ownsClient;

  String? _pureNoteFileId;
  String? _objectsFileId;
  Set<String>? _observedManifestIds;
  // Content hashes are immutable. Share one listing across all transfer steps
  // of this sync, while always reading the mutable manifest from the server.
  Map<String, AliyunRemoteItem>? _objects;

  Future<AliyunRemoteItem?> _object(String parent, String name) async {
    final objects = _objects ??= {
      for (final item in await client.listFolder(parent))
        if (!item.isFolder) item.name: item,
    };
    return objects[name];
  }

  @override
  PureNoteSyncMode get mode => PureNoteSyncMode.aliyun;

  @override
  String get syncRootId => 'aliyun:$kPureNoteDisplayDirectPath';

  @override
  String get displaySyncPath => kPureNoteDisplayDirectPath;

  @override
  Future<PureNoteBackendStatus> probeAndEnsurePureSeriesTree({
    bool ensureTree = true,
  }) async {
    try {
      final info = await client.verifyAndResolveDrive();
      if (ensureTree) {
        final tree = await client.ensureNoteStructure();
        _pureNoteFileId = tree.pureNoteFileId;
        _objectsFileId = tree.objectsFileId;
        _objects = null;
      }
      return PureNoteBackendStatus(
        mode: mode,
        reachable: true,
        displayPath: displaySyncPath,
        accountName: info.nickname,
        activeChannel: 'aliyun',
      );
    } catch (error) {
      return PureNoteBackendStatus(
        mode: mode,
        reachable: false,
        displayPath: displaySyncPath,
        activeChannel: 'aliyun',
        message: '$error'
            .replaceFirst('HttpException: ', '')
            .replaceFirst('Bad state: ', '')
            .trim(),
      );
    }
  }

  Future<({String parentId, String fileName})> _resolveParentAndName(
    String relativePath,
  ) async {
    if (_pureNoteFileId == null || _objectsFileId == null) {
      final tree = await client.ensureNoteStructure();
      _pureNoteFileId = tree.pureNoteFileId;
      _objectsFileId = tree.objectsFileId;
    }
    final segs = relativePath
        .replaceAll('\\', '/')
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .toList();
    if (segs.isEmpty) {
      throw ArgumentError('Invalid relative path');
    }
    if (segs.length == 1) {
      return (parentId: _pureNoteFileId!, fileName: segs.single);
    }
    if (segs.length == 2 && segs.first == 'objects') {
      return (parentId: _objectsFileId!, fileName: segs[1]);
    }
    var cur = _pureNoteFileId!;
    for (var i = 0; i < segs.length - 1; i++) {
      cur = await client.ensureSingleFolder(cur, segs[i]);
    }
    return (parentId: cur, fileName: segs.last);
  }

  Future<({String parentId, String fileName})?> _legacyTarget(String path) async {
    final parts = '$kLegacyNoteDir/$path'.split('/');
    var parent = 'root';
    for (final name in parts.take(parts.length - 1)) {
      final children = await client.listFolder(parent);
      final folder = children.where((e) => e.isFolder && e.name == name);
      if (folder.isEmpty) return null;
      parent = folder.single.fileId;
    }
    return (parentId: parent, fileName: parts.last);
  }

  @override
  Future<Uint8List?> readNoteFileBytes(
    String relativePath, {
    bool Function()? isCancelled,
    bool legacy = false,
  }) async {
    final target = legacy
        ? await _legacyTarget(relativePath)
        : await _resolveParentAndName(relativePath);
    if (target == null) return null;
    if (target.fileName.endsWith('_manifest.json')) {
      final siblings = await client.listFolder(target.parentId);
      if (!legacy) {
        _observedManifestIds = {
          for (final item in siblings)
            if (!item.isFolder && (item.name == target.fileName ||
                (item.name.startsWith('.purenote_tmp_') && item.name.endsWith('_${target.fileName}'))))
              item.fileId,
        };
      }
      final exactHits = [
        for (final item in siblings)
          if (!item.isFolder && item.name == target.fileName) item,
      ];
      final candidates = exactHits.isNotEmpty
          ? exactHits
          : [
              for (final item in siblings)
                if (!item.isFolder &&
                    item.name.startsWith('.purenote_tmp_') &&
                    item.name.endsWith('_${target.fileName}'))
                  item,
            ];
      if (candidates.isEmpty) return null;
      if (exactHits.length == 1) {
        return client.downloadFileBytes(
          exactHits.single.fileId,
          isCancelled: isCancelled,
        );
      }
      final payloads = <Uint8List>[];
      for (final hit in candidates) {
        try {
          final bytes = await client.downloadFileBytes(
            hit.fileId,
            isCancelled: isCancelled,
          );
          final decoded = jsonDecode(utf8.decode(bytes));
          if (decoded is Map) payloads.add(bytes);
        } catch (_) {}
      }
      if (payloads.isEmpty) {
        throw const HttpException('无法读取阿里云盘同步清单');
      }
      return selectLatestSyncManifestBytes(payloads);
    }
    if (!legacy && target.parentId == _objectsFileId && target.fileName.endsWith('.blob')) {
      final item = await _object(target.parentId, target.fileName);
      if (item != null) {
        return client.downloadFileBytes(item.fileId, isCancelled: isCancelled);
      }
    }
    final hits = await client.findAllChildFiles(
      target.parentId,
      target.fileName,
    );
    if (hits.isEmpty) return null;
    return client.downloadFileBytes(hits.last.fileId, isCancelled: isCancelled);
  }

  @override
  Future<void> writeNoteFileBytes(String relativePath, List<int> bytes) async {
    final target = await _resolveParentAndName(relativePath);
    final blob = target.parentId == _objectsFileId && target.fileName.endsWith('.blob');
    final existing = blob
        ? await _object(target.parentId, target.fileName)
        : (await client.findAllChildFiles(target.parentId, target.fileName)).lastOrNull;
    if (existing != null &&
        target.fileName.endsWith('.blob') &&
        existing.size == bytes.length) {
      return;
    }
    final observed = target.fileName.endsWith('_manifest.json') ? _observedManifestIds : null;
    if (observed != null && existing != null && !observed.contains(existing.fileId)) {
      throw const HttpException('另一台设备已更新同步清单，请重试');
    }
    final id = await client.uploadBytes(
      observedManifestIds: observed,
      parentFileId: target.parentId,
      fileName: target.fileName,
      bytes: bytes,
      existingFileId: existing?.fileId,
    );
    if (blob) {
      _objects?[target.fileName] = AliyunRemoteItem(
        fileId: id, name: target.fileName, isFolder: false, size: bytes.length,
      );
    }
    if (target.fileName.endsWith('_manifest.json')) {
      final expected = sha256.convert(bytes);
      for (final wait in [0, 300, 1000]) {
        if (wait > 0) await Future<void>.delayed(Duration(milliseconds: wait));
        final published = await readNoteFileBytes(relativePath);
        if (published != null && sha256.convert(published) == expected) return;
      }
      throw const HttpException('阿里云盘未确认同步清单，请稍后重试');
    }
  }

  @override
  Future<void> deleteNoteFile(String relativePath) async {
    final target = await _resolveParentAndName(relativePath);
    final matches = await client.findAllChildFiles(
      target.parentId,
      target.fileName,
    );
    for (final existing in matches) {
      await client.deleteFileById(existing.fileId);
      _objects?.remove(target.fileName);
    }
  }

  @override
  Future<int?> notifyRemoteChanged({String? sourceDevice}) async => null;

  @override
  void close() {
    if (ownsClient) client.close();
  }
}
