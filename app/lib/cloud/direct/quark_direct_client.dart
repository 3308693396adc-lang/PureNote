import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../purenote_cloud_backend.dart';
import 'direct_credentials_store.dart';

class QuarkQrSession {
  const QuarkQrSession({
    required this.qrToken,
    required this.qrUrl,
  });

  final String qrToken;
  final String qrUrl;
}

enum QuarkQrPollState {
  pending,
  confirmed,
  expired,
}

class QuarkQrPollResult {
  const QuarkQrPollResult({
    required this.state,
    required this.message,
    this.cookie,
    this.nickname,
  });

  final QuarkQrPollState state;
  final String message;
  final String? cookie;
  final String? nickname;
}

class QuarkRemoteItem {
  const QuarkRemoteItem({
    required this.fid,
    required this.name,
    required this.isFolder,
    this.size = 0,
  });

  final String fid;
  final String name;
  final bool isFolder;
  final int size;
}

/// Standalone Quark Drive (`https://drive-pc.quark.cn/1/clouddrive`) client:
/// - Supports Quark mobile App QR-code sign-in (`uop.quark.cn` -> `service_ticket` -> `__puus`)
///   and manual Cookie paste.
/// - Automatically absorbs rolling `Set-Cookie` headers (`__puus`) into encrypted `DirectCredentialsStore`.
/// - Automatically creates `Pure Note` and syncs
///   `Pure Note` via 5-step OSS multipart / instant hash upload.
class QuarkDirectClient {
  QuarkDirectClient({
    required this.credentials,
    this.onCredentialsUpdated,
    String driveBaseUrl = defaultDriveBaseUrl,
    String accountBaseUrl = defaultAccountBaseUrl,
    String qrAuthBaseUrl = defaultQrAuthBaseUrl,
    this.ossUrlRewriter,
    HttpClient Function()? httpClientFactory,
  }) : driveBaseUrl = driveBaseUrl.replaceAll(RegExp(r'/+$'), ''),
       accountBaseUrl = accountBaseUrl.replaceAll(RegExp(r'/+$'), ''),
       qrAuthBaseUrl = qrAuthBaseUrl.replaceAll(RegExp(r'/+$'), ''),
       _httpClientFactory = httpClientFactory ?? HttpClient.new;

  static const String defaultDriveBaseUrl =
      'https://drive-pc.quark.cn/1/clouddrive';
  static const String defaultAccountBaseUrl = 'https://pan.quark.cn';
  static const String defaultQrAuthBaseUrl = 'https://uop.quark.cn';
  static const String defaultReferer = 'https://pan.quark.cn/';
  static const String defaultOrigin = 'https://pan.quark.cn';
  static const String quarkClientUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) quark-cloud-drive/2.5.20 Chrome/100.0.4896.160 '
      'Electron/18.3.5.4-b478491100 Safari/537.36 Channel/pckk_other_ch';
  static const String _qrBrowserUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36';
  static const String _ossSdkUserAgent =
      'aliyun-sdk-js/6.6.1 Chrome 98.0.4758.80 on Windows 10 64-bit';

  QuarkDirectCredentials credentials;
  final Future<void> Function(QuarkDirectCredentials updated)?
      onCredentialsUpdated;
  final String driveBaseUrl;
  final String accountBaseUrl;
  final String qrAuthBaseUrl;
  final Uri Function(Uri original)? ossUrlRewriter;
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

  static String normalizeCookie(String raw) {
    var s = raw.trim();
    if (s.toLowerCase().startsWith('cookie:')) {
      s = s.substring(7);
    }
    return s.replaceAll(RegExp(r'[\r\n]+'), '').trim();
  }

  static String mergeCookieHeader(
    String existing, {
    List<Cookie> cookies = const [],
    List<String>? rawSetCookies,
  }) {
    final map = <String, String>{};
    for (final seg in normalizeCookie(existing).split(';')) {
      final trimmed = seg.trim();
      if (trimmed.isEmpty) continue;
      final eq = trimmed.indexOf('=');
      if (eq <= 0) continue;
      final k = trimmed.substring(0, eq).trim();
      final v = trimmed.substring(eq + 1).trim();
      if (k.isNotEmpty) map[k] = v;
    }
    for (final c in cookies) {
      final k = c.name.trim();
      if (k.isNotEmpty && c.value.isNotEmpty) {
        map[k] = c.value;
      }
    }
    if (rawSetCookies != null) {
      for (final raw in rawSetCookies) {
        final first = raw.split(';').first.trim();
        final eq = first.indexOf('=');
        if (eq <= 0) continue;
        final k = first.substring(0, eq).trim();
        final v = first.substring(eq + 1).trim();
        if (k.isNotEmpty && v.isNotEmpty) {
          map[k] = v;
        }
      }
    }
    return map.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  String _requireCookie() {
    final clean = normalizeCookie(credentials.cookie);
    if (clean.isEmpty) {
      throw StateError('夸克网盘尚未登录，请使用夸克 App 扫码或粘贴 Cookie');
    }
    return clean;
  }

  Future<void> _absorbSetCookies(HttpClientResponse resp) async {
    final rawSet = resp.headers[HttpHeaders.setCookieHeader];
    if ((rawSet == null || rawSet.isEmpty) && resp.cookies.isEmpty) return;
    final currentClean = normalizeCookie(credentials.cookie);
    final merged = mergeCookieHeader(
      currentClean,
      cookies: resp.cookies,
      rawSetCookies: rawSet,
    );
    if (merged.isNotEmpty && merged != currentClean) {
      credentials = credentials.copyWith(cookie: merged);
      await onCredentialsUpdated?.call(credentials);
    }
  }

  void _applyQuarkHeaders(
    HttpClientRequest req, {
    required String cookie,
    String userAgent = quarkClientUa,
    bool jsonBody = false,
  }) {
    req.headers.set(HttpHeaders.userAgentHeader, userAgent);
    req.headers.set(HttpHeaders.refererHeader, defaultReferer);
    req.headers.set('Origin', defaultOrigin);
    final clean = normalizeCookie(cookie);
    if (clean.isNotEmpty) {
      req.headers.set(HttpHeaders.cookieHeader, clean);
    }
    if (jsonBody) {
      req.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/json; charset=UTF-8',
      );
    }
  }

  /// Starts a Quark QR-code login session.
  Future<QuarkQrSession> startQrSession() async {
    final uri = Uri.parse(
      '$qrAuthBaseUrl/cas/ajax/getTokenForQrcodeLogin?client_id=532&v=1.2',
    );
    final req = await _http.getUrl(uri);
    _applyQuarkHeaders(req, cookie: '', userAgent: _qrBrowserUa);
    final resp = await req.close().timeout(const Duration(seconds: 15));
    final body = await utf8.decoder.bind(resp).join();
    if (resp.statusCode != 200) {
      throw HttpException('连接夸克扫码服务失败 (HTTP ${resp.statusCode})');
    }
    final decoded = jsonDecode(body);
    final token = decoded is Map
        ? (((decoded['data'] as Map?)?['members'] as Map?)?['token']
                  ?.toString()
                  .trim() ??
              '')
        : '';
    if (token.isEmpty) {
      throw StateError('未获取到夸克扫码令牌');
    }
    final qrUrl =
        'https://su.quark.cn/4_eMHBJ?token=$token&client_id=532&ssb=weblogin'
        '&uc_param_str=&uc_biz_str=S%3Acustom%7CC%3Atitlebar_hover_2%7COPT%3AIMMERSIVE%401%7COPT%3ABACK_BTN_STYLE%400';
    return QuarkQrSession(qrToken: token, qrUrl: qrUrl);
  }

  /// Polls a Quark QR-code login session; exchanges `service_ticket` for full
  /// session cookies (`__puus`) and persists them when confirmed.
  Future<QuarkQrPollResult> pollQrSession(String qrToken) async {
    final pollUri = Uri.parse(
      '$qrAuthBaseUrl/cas/ajax/getServiceTicketByQrcodeToken'
      '?client_id=532&v=1.2&token=${Uri.encodeQueryComponent(qrToken)}',
    );
    final pollReq = await _http.getUrl(pollUri);
    _applyQuarkHeaders(pollReq, cookie: '', userAgent: _qrBrowserUa);
    final pollResp = await pollReq.close().timeout(const Duration(seconds: 15));
    final pollBody = await utf8.decoder.bind(pollResp).join();
    final pollJson = jsonDecode(pollBody);
    if (pollJson is! Map) {
      throw const FormatException('夸克扫码状态响应异常');
    }
    final status = (pollJson['status'] as num?)?.toInt() ?? 0;
    if (status == 50004002) {
      return const QuarkQrPollResult(
        state: QuarkQrPollState.expired,
        message: '二维码已过期，请点击刷新重新生成',
      );
    }
    if (status != 2000000) {
      return const QuarkQrPollResult(
        state: QuarkQrPollState.pending,
        message: '请使用手机夸克 App 扫码并确认登录',
      );
    }

    final st = (((pollJson['data'] as Map?)?['members'] as Map?)?['service_ticket'])
        ?.toString()
        .trim();
    if (st == null || st.isEmpty) {
      throw StateError('扫码已通过，但未返回 service_ticket');
    }

    var collected = mergeCookieHeader(
      '',
      cookies: pollResp.cookies,
      rawSetCookies: pollResp.headers[HttpHeaders.setCookieHeader],
    );

    // 1. Exchange service_ticket on pan.quark.cn and fetch nickname.
    final infoUri = Uri.parse(
      '$accountBaseUrl/account/info?st=${Uri.encodeQueryComponent(st)}&lw=scan',
    );
    final infoReq = await _http.getUrl(infoUri);
    _applyQuarkHeaders(infoReq, cookie: collected, userAgent: _qrBrowserUa);
    final infoResp = await infoReq.close().timeout(const Duration(seconds: 15));
    final infoBody = await utf8.decoder.bind(infoResp).join();
    collected = mergeCookieHeader(
      collected,
      cookies: infoResp.cookies,
      rawSetCookies: infoResp.headers[HttpHeaders.setCookieHeader],
    );

    String nickname = '';
    try {
      final infoJson = jsonDecode(infoBody);
      if (infoJson is Map && infoJson['data'] is Map) {
        nickname = '${(infoJson['data'] as Map)['nickname'] ?? ''}'.trim();
      }
    } catch (_) {}

    // 2. Trigger drive-pc domain to issue `__puus` business cookie.
    final cfgUri = Uri.parse('$driveBaseUrl/config?pr=ucpro&fr=pc');
    final cfgReq = await _http.getUrl(cfgUri);
    _applyQuarkHeaders(cfgReq, cookie: collected);
    final cfgResp = await cfgReq.close().timeout(const Duration(seconds: 15));
    await cfgResp.drain<void>();
    collected = mergeCookieHeader(
      collected,
      cookies: cfgResp.cookies,
      rawSetCookies: cfgResp.headers[HttpHeaders.setCookieHeader],
    );

    if (collected.isEmpty) {
      throw StateError('扫码已完成，但未获取到有效夸克会话 Cookie');
    }

    credentials = QuarkDirectCredentials(
      cookie: collected,
      nickname: nickname,
    );
    await onCredentialsUpdated?.call(credentials);

    return QuarkQrPollResult(
      state: QuarkQrPollState.confirmed,
      cookie: collected,
      nickname: nickname,
      message: nickname.isNotEmpty
          ? '夸克网盘登录成功（$nickname）'
          : '夸克网盘扫码登录成功',
    );
  }

  Uri _buildDriveUri(String path, [Map<String, String>? extraQuery]) {
    final base = Uri.parse('$driveBaseUrl$path');
    final params = <String, String>{
      'pr': 'ucpro',
      'fr': 'pc',
      'uc_param_str': '',
      ...?extraQuery,
    };
    return base.replace(queryParameters: params);
  }

  Future<Map<String, dynamic>> _requestDriveJson({
    required String method,
    required String path,
    Map<String, String>? query,
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final cookie = _requireCookie();
    final uri = _buildDriveUri(path, query);
    final HttpClientRequest req;
    if (method == 'POST') {
      req = await _http.postUrl(uri);
      _applyQuarkHeaders(req, cookie: cookie, jsonBody: true);
      final encoded = utf8.encode(jsonEncode(body ?? const {}));
      req.contentLength = encoded.length;
      req.add(encoded);
    } else {
      req = await _http.getUrl(uri);
      _applyQuarkHeaders(req, cookie: cookie);
    }
    final resp = await req.close().timeout(timeout);
    await _absorbSetCookies(resp);
    final text = await utf8.decoder.bind(resp).join();

    if (resp.statusCode == HttpStatus.unauthorized ||
        resp.statusCode == HttpStatus.forbidden) {
      throw HttpException(
        '夸克网盘登录已过期 (HTTP ${resp.statusCode})，请重新扫码或更新 Cookie',
      );
    }
    Map<String, dynamic>? map;
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) map = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    if (map == null) {
      throw HttpException('夸克网盘返回异常响应 (HTTP ${resp.statusCode})');
    }
    final status = (map['status'] as num?)?.toInt() ?? resp.statusCode;
    final code = (map['code'] as num?)?.toInt() ?? 0;
    if (status >= 400 || (code != 0 && code != 200)) {
      final rawMsg = '${map['message'] ?? map['msg'] ?? '请求失败'}';
      final safeMsg = DirectCloudHttpUtils.sanitizeSecrets(rawMsg, [cookie]);
      final lowerMsg = safeMsg.toLowerCase();
      if (status == HttpStatus.unauthorized ||
          status == HttpStatus.forbidden ||
          code == 41001 ||
          code == 13001 ||
          safeMsg.contains('未登录') ||
          safeMsg.contains('登录') ||
          lowerMsg.contains('not login') ||
          lowerMsg.contains('unauthorized')) {
        throw HttpException('夸克网盘登录已过期，请重新扫码或更新 Cookie ($code)');
      }
      throw HttpException('夸克网盘接口异常 ($code)：$safeMsg');
    }
    return map;
  }

  /// Verifies account cookie and returns signed-in nickname.
  Future<String> verifyAccount() async {
    final cookie = _requireCookie();
    var nick = credentials.nickname;
    try {
      final accUri = Uri.parse(
        '$accountBaseUrl/account/info?fr=pc&platform=pc',
      );
      final req = await _http.getUrl(accUri);
      _applyQuarkHeaders(req, cookie: cookie);
      final resp = await req.close().timeout(const Duration(seconds: 15));
      await _absorbSetCookies(resp);
      final text = await utf8.decoder.bind(resp).join();
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(text);
        if (decoded is Map && decoded['data'] is Map) {
          final n = '${(decoded['data'] as Map)['nickname'] ?? ''}'.trim();
          if (n.isNotEmpty) nick = n;
        }
      }
    } catch (_) {}

    final memberMap = await _requestDriveJson(
      method: 'GET',
      path: '/member',
      query: const {
        'fetch_subscribe': 'true',
        '_ch': 'home',
        'fetch_identity': 'true',
      },
    );
    if (nick.isEmpty && memberMap['data'] is Map) {
      nick = '${(memberMap['data'] as Map)['nickname'] ?? ''}'.trim();
    }
    if (nick.isNotEmpty && nick != credentials.nickname) {
      credentials = credentials.copyWith(nickname: nick);
      await onCredentialsUpdated?.call(credentials);
    }
    return nick.isEmpty ? '夸克网盘' : nick;
  }

  Future<List<QuarkRemoteItem>> listFolder(String folderId) async {
    final out = <QuarkRemoteItem>[];
    var page = 1;
    const pageSize = 200;
    while (page <= 10) {
      final res = await _requestDriveJson(
        method: 'GET',
        path: '/file/sort',
        query: {
          'pdir_fid': folderId,
          '_page': '$page',
          '_size': '$pageSize',
          '_fetch_total': '1',
          '_fetch_sub_dirs': '0',
          '_sort': 'file_type:asc,file_name:asc',
        },
      );
      final data = res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : const <String, dynamic>{};
      final list = (data['list'] as List?) ?? const [];
      for (final raw in list.whereType<Map>()) {
        final fid = '${raw['fid'] ?? ''}'.trim();
        final name = '${raw['file_name'] ?? ''}'.trim();
        if (fid.isEmpty || name.isEmpty) continue;
        final isDir =
            raw['dir'] == true ||
            raw['file'] == false ||
            (raw['file_type'] as num?)?.toInt() == 0;
        out.add(
          QuarkRemoteItem(
            fid: fid,
            name: name,
            isFolder: isDir,
            size: (raw['size'] as num?)?.toInt() ?? 0,
          ),
        );
      }
      final meta = res['metadata'] is Map ? res['metadata'] as Map : const {};
      final total = (meta['_total'] as num?)?.toInt() ?? out.length;
      if (list.length < pageSize || out.length >= total) break;
      page++;
    }
    return out;
  }

  Future<String> ensureSingleFolder(String parentId, String folderName) async {
    final cacheKey = '$parentId/$folderName';
    final cached = _folderIdCache[cacheKey];
    if (cached != null && cached.isNotEmpty) return cached;

    final siblings = await listFolder(parentId);
    for (final s in siblings) {
      if (s.isFolder && s.name == folderName) {
        _folderIdCache[cacheKey] = s.fid;
        return s.fid;
      }
    }

    final res = await _requestDriveJson(
      method: 'POST',
      path: '/file',
      body: {
        'pdir_fid': parentId,
        'file_name': folderName,
        'dir_path': '',
        'dir_init_lock': false,
      },
    );
    final data = res['data'] is Map ? res['data'] as Map : const {};
    final fid = '${data['fid'] ?? ''}'.trim();
    if (fid.isEmpty) {
      throw HttpException('夸克网盘创建目录「$folderName」失败：缺少 fid');
    }
    _folderIdCache[cacheKey] = fid;
    return fid;
  }

  /// Create only the standalone notes folder and its object store.
  Future<({String pureNoteFid, String objectsFid})>
  ensureNoteStructure() async {
    final pureNoteFid = await ensureSingleFolder('0', kPureNoteRelativeSyncDir);
    final objectsFid = await ensureSingleFolder(pureNoteFid, 'objects');
    return (pureNoteFid: pureNoteFid, objectsFid: objectsFid);
  }

  Future<List<QuarkRemoteItem>> findAllChildFiles(
    String parentFid,
    String fileName,
  ) async {
    final items = await listFolder(parentFid);
    return [
      for (final item in items)
        if (!item.isFolder && item.name == fileName) item,
    ];
  }

  Future<QuarkRemoteItem?> findChildFile(
    String parentFid,
    String fileName,
  ) async {
    final matches = await findAllChildFiles(parentFid, fileName);
    return matches.isEmpty ? null : matches.last;
  }

  Future<Uint8List> downloadFileBytes(
    String fid, {
    bool Function()? isCancelled,
  }) async {
    final res = await _requestDriveJson(
      method: 'POST',
      path: '/file/download',
      body: {
        'fids': [fid],
      },
    );
    final data = res['data'];
    String dlUrl = '';
    if (data is List && data.isNotEmpty && data.first is Map) {
      dlUrl = '${(data.first as Map)['download_url'] ?? ''}'.trim();
    }
    if (dlUrl.isEmpty) {
      throw const HttpException('夸克网盘未返回文件下载直链');
    }
    final req = await _http.getUrl(Uri.parse(dlUrl));
    _applyQuarkHeaders(req, cookie: _requireCookie());
    final resp = await req.close().timeout(const Duration(seconds: 90));
    if (resp.statusCode != HttpStatus.ok &&
        resp.statusCode != HttpStatus.partialContent) {
      await resp.drain<void>();
      throw HttpException('夸克网盘下载失败 (HTTP ${resp.statusCode})');
    }
    return DirectCloudHttpUtils.readResponseBytes(
      resp,
      isCancelled: isCancelled,
    );
  }

  Future<String> uploadBytes({
    required String parentFid,
    required String fileName,
    required List<int> bytes,
    String? existingFid,
  }) async {
    final hasOld = existingFid != null && existingFid.trim().isNotEmpty;
    final uploadName = hasOld
        ? '.purenote_tmp_${DateTime.now().millisecondsSinceEpoch}_$fileName'
        : fileName;
    const mimeType = 'application/octet-stream';
    final totalBytes = bytes.length;
    final md5Hex = md5.convert(bytes).toString();
    final sha1Hex = sha1.convert(bytes).toString();
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    // Step 1: upload/pre
    final preRes = await _requestDriveJson(
      method: 'POST',
      path: '/file/upload/pre',
      body: {
        'ccp_hash_update': true,
        'dir_name': '',
        'file_name': uploadName,
        'format_type': mimeType,
        'l_created_at': nowMs,
        'l_updated_at': nowMs,
        'pdir_fid': parentFid,
        'size': totalBytes,
      },
    );
    final preData = preRes['data'] is Map
        ? Map<String, dynamic>.from(preRes['data'] as Map)
        : const <String, dynamic>{};
    final preMeta = preRes['metadata'] is Map
        ? Map<String, dynamic>.from(preRes['metadata'] as Map)
        : const <String, dynamic>{};

    var fid = '${preData['fid'] ?? ''}'.trim();
    var serverFileName = '${preData['file_name'] ?? uploadName}'.trim();
    final taskId = '${preData['task_id'] ?? ''}'.trim();
    final objKey = '${preData['obj_key'] ?? ''}'.trim();
    final uploadId = '${preData['upload_id'] ?? ''}'.trim();
    final authInfo = '${preData['auth_info'] ?? ''}'.trim();
    final bucket = '${preData['bucket'] ?? ''}'.trim();
    final rawUploadUrl = '${preData['upload_url'] ?? ''}'.trim();
    final callbackObj = preData['callback'];
    var finished = preData['finish'] == true;

    // Step 2: update/hash (instant dedup upload)
    if (!finished && taskId.isNotEmpty) {
      final hashRes = await _requestDriveJson(
        method: 'POST',
        path: '/file/update/hash',
        body: {
          'md5': md5Hex,
          'sha1': sha1Hex,
          'task_id': taskId,
        },
      );
      final hashData = hashRes['data'] is Map
          ? Map<String, dynamic>.from(hashRes['data'] as Map)
          : const <String, dynamic>{};
      if (hashData['finish'] == true) {
        finished = true;
        final hFid = '${hashData['fid'] ?? ''}'.trim();
        if (hFid.isNotEmpty) fid = hFid;
      }
    }

    // Step 3..5: OSS multipart PUT + CompleteMultipartUpload + upload/finish
    if (!finished) {
      final partSize =
          ((preMeta['part_size'] as num?)?.toInt() ?? 4 * 1024 * 1024).clamp(
            256 * 1024,
            20 * 1024 * 1024,
          );
      final cleanHost = rawUploadUrl
          .replaceFirst(RegExp(r'^https?://'), '')
          .replaceAll(RegExp(r'/+$'), '');
      final ossBase = Uri.parse('https://$bucket.$cleanHost/$objKey');

      final etags = <String>[];
      final partCount = totalBytes == 0
          ? 1
          : ((totalBytes + partSize - 1) ~/ partSize);
      for (var partNo = 1; partNo <= partCount; partNo++) {
        final start = (partNo - 1) * partSize;
        final endExclusive = (start + partSize) < totalBytes
            ? (start + partSize)
            : totalBytes;
        final chunk = totalBytes == 0
            ? Uint8List(0)
            : Uint8List.fromList(bytes.sublist(start, endExclusive));

        final gmt = DirectCloudHttpUtils.formatHttpGmtDate(
          DateTime.now().toUtc(),
        );
        final authMeta =
            'PUT\n\n$mimeType\n$gmt\n'
            'x-oss-date:$gmt\n'
            'x-oss-user-agent:$_ossSdkUserAgent\n'
            '/$bucket/$objKey?partNumber=$partNo&uploadId=$uploadId';
        final authKey = await _fetchOssAuthKey(
          authInfo: authInfo,
          authMeta: authMeta,
          taskId: taskId,
        );

        final rawPartUri = ossBase.replace(
          queryParameters: {'partNumber': '$partNo', 'uploadId': uploadId},
        );
        final partUri = ossUrlRewriter != null
            ? ossUrlRewriter!(rawPartUri)
            : rawPartUri;
        final putReq = await _http.putUrl(partUri);
        putReq.headers.set(HttpHeaders.authorizationHeader, authKey);
        putReq.headers.set(HttpHeaders.contentTypeHeader, mimeType);
        putReq.headers.set(HttpHeaders.refererHeader, defaultReferer);
        putReq.headers.set('x-oss-date', gmt);
        putReq.headers.set('x-oss-user-agent', _ossSdkUserAgent);
        putReq.contentLength = chunk.length;
        putReq.add(chunk);
        final putResp = await putReq.close().timeout(
          const Duration(seconds: 120),
        );
        if (putResp.statusCode != HttpStatus.ok &&
            putResp.statusCode != HttpStatus.created) {
          final errText = await utf8.decoder.bind(putResp).join();
          throw HttpException(
            '夸克网盘分片上传失败 ($partNo/$partCount, HTTP ${putResp.statusCode})：$errText',
          );
        }
        final etag = (putResp.headers.value(HttpHeaders.etagHeader) ?? '')
            .trim();
        await putResp.drain<void>();
        etags.add(etag.isEmpty ? '"$partNo"' : etag);
      }

      final xmlParts = StringBuffer();
      for (var i = 0; i < etags.length; i++) {
        xmlParts.write(
          '<Part><PartNumber>${i + 1}</PartNumber><ETag>${etags[i]}</ETag></Part>',
        );
      }
      final xmlBody =
          '<?xml version="1.0" encoding="UTF-8"?>\n'
          '<CompleteMultipartUpload>$xmlParts</CompleteMultipartUpload>';
      final xmlBytes = utf8.encode(xmlBody);
      final contentMd5 = base64Encode(md5.convert(xmlBytes).bytes);
      final callbackB64 = base64Encode(
        utf8.encode(jsonEncode(callbackObj ?? const {})),
      );
      final commitGmt = DirectCloudHttpUtils.formatHttpGmtDate(
        DateTime.now().toUtc(),
      );
      final commitAuthMeta =
          'POST\n$contentMd5\napplication/xml\n$commitGmt\n'
          'x-oss-callback:$callbackB64\n'
          'x-oss-date:$commitGmt\n'
          'x-oss-user-agent:$_ossSdkUserAgent\n'
          '/$bucket/$objKey?uploadId=$uploadId';
      final commitAuthKey = await _fetchOssAuthKey(
        authInfo: authInfo,
        authMeta: commitAuthMeta,
        taskId: taskId,
      );
      final rawCommitUri = ossBase.replace(
        queryParameters: {'uploadId': uploadId},
      );
      final commitUri = ossUrlRewriter != null
          ? ossUrlRewriter!(rawCommitUri)
          : rawCommitUri;
      final commitReq = await _http.postUrl(commitUri);
      commitReq.headers.set(HttpHeaders.authorizationHeader, commitAuthKey);
      commitReq.headers.set('Content-MD5', contentMd5);
      commitReq.headers.set(HttpHeaders.contentTypeHeader, 'application/xml');
      commitReq.headers.set(HttpHeaders.refererHeader, defaultReferer);
      commitReq.headers.set('x-oss-callback', callbackB64);
      commitReq.headers.set('x-oss-date', commitGmt);
      commitReq.headers.set('x-oss-user-agent', _ossSdkUserAgent);
      commitReq.contentLength = xmlBytes.length;
      commitReq.add(xmlBytes);
      final commitResp = await commitReq.close().timeout(
        const Duration(seconds: 60),
      );
      if (commitResp.statusCode != HttpStatus.ok &&
          commitResp.statusCode != HttpStatus.created) {
        final errText = await utf8.decoder.bind(commitResp).join();
        throw HttpException(
          '夸克网盘合并分片失败 (HTTP ${commitResp.statusCode})：$errText',
        );
      }
      await commitResp.drain<void>();

      final finRes = await _requestDriveJson(
        method: 'POST',
        path: '/file/upload/finish',
        body: {
          'obj_key': objKey,
          'task_id': taskId,
        },
      );
      final finData = finRes['data'] is Map ? finRes['data'] as Map : const {};
      final finFid = '${finData['fid'] ?? ''}'.trim();
      final finName = '${finData['file_name'] ?? ''}'.trim();
      if (finFid.isNotEmpty) fid = finFid;
      if (finName.isNotEmpty) serverFileName = finName;
    }

    final needsCanonicalRename =
        hasOld || (serverFileName.isNotEmpty && serverFileName != fileName);
    if (needsCanonicalRename) {
      final staleFids = <String>{
        if (hasOld) existingFid.trim(),
      };
      try {
        final siblings = await listFolder(parentFid);
        for (final item in siblings) {
          if (item.isFolder || item.fid == fid) continue;
          if (item.name == fileName ||
              (item.name.startsWith('.purenote_tmp_') &&
                  item.name.endsWith('_$fileName'))) {
            staleFids.add(item.fid);
          }
        }
      } catch (_) {}
      for (final oldFid in staleFids) {
        if (oldFid.isEmpty || oldFid == fid) continue;
        try {
          await deleteFileById(oldFid);
        } catch (_) {}
      }
      if (fid.isNotEmpty) {
        try {
          await _requestDriveJson(
            method: 'POST',
            path: '/file/rename',
            body: {'fid': fid, 'file_name': fileName},
          );
        } catch (_) {
          try {
            final collisions = await findAllChildFiles(parentFid, fileName);
            for (final item in collisions) {
              if (item.fid != fid) {
                await deleteFileById(item.fid);
              }
            }
          } catch (_) {}
          await _requestDriveJson(
            method: 'POST',
            path: '/file/rename',
            body: {'fid': fid, 'file_name': fileName},
          );
        }
      }
    }
    return fid;
  }

  Future<String> _fetchOssAuthKey({
    required String authInfo,
    required String authMeta,
    required String taskId,
  }) async {
    final res = await _requestDriveJson(
      method: 'POST',
      path: '/file/upload/auth',
      body: {
        'auth_info': authInfo,
        'auth_meta': authMeta,
        'task_id': taskId,
      },
    );
    final data = res['data'] is Map ? res['data'] as Map : const {};
    final authKey = '${data['auth_key'] ?? ''}'.trim();
    if (authKey.isEmpty) {
      throw const HttpException('夸克网盘未返回 OSS 上传授权签名');
    }
    return authKey;
  }

  Future<void> deleteFileById(String fid) async {
    if (fid.trim().isEmpty) return;
    await _requestDriveJson(
      method: 'POST',
      path: '/file/delete',
      body: {
        'action_type': 2,
        'filelist': [fid.trim()],
        'exclude_fids': const <String>[],
      },
    );
  }
}

/// `PureNoteCloudBackend` implementation over standalone `QuarkDirectClient`.
class QuarkDirectBackend implements DirectNoteBackend {
  QuarkDirectBackend(this.client, {this.ownsClient = true});

  final QuarkDirectClient client;
  final bool ownsClient;

  String? _pureNoteFid;
  String? _objectsFid;

  @override
  PureNoteSyncMode get mode => PureNoteSyncMode.quark;

  @override
  String get syncRootId => 'quark:$kPureNoteDisplayDirectPath';

  @override
  String get displaySyncPath => kPureNoteDisplayDirectPath;

  @override
  Future<PureNoteBackendStatus> probeAndEnsurePureSeriesTree({
    bool ensureTree = true,
  }) async {
    try {
      final nickname = await client.verifyAccount();
      if (ensureTree) {
        final tree = await client.ensureNoteStructure();
        _pureNoteFid = tree.pureNoteFid;
        _objectsFid = tree.objectsFid;
      }
      return PureNoteBackendStatus(
        mode: mode,
        reachable: true,
        displayPath: displaySyncPath,
        accountName: nickname,
        activeChannel: 'quark',
      );
    } catch (error) {
      return PureNoteBackendStatus(
        mode: mode,
        reachable: false,
        displayPath: displaySyncPath,
        activeChannel: 'quark',
        message: '$error'
            .replaceFirst('HttpException: ', '')
            .replaceFirst('Bad state: ', '')
            .trim(),
      );
    }
  }

  Future<({String parentFid, String fileName})> _resolveParentAndName(
    String relativePath,
  ) async {
    if (_pureNoteFid == null || _objectsFid == null) {
      final tree = await client.ensureNoteStructure();
      _pureNoteFid = tree.pureNoteFid;
      _objectsFid = tree.objectsFid;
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
      return (parentFid: _pureNoteFid!, fileName: segs.single);
    }
    if (segs.length == 2 && segs.first == 'objects') {
      return (parentFid: _objectsFid!, fileName: segs[1]);
    }
    var cur = _pureNoteFid!;
    for (var i = 0; i < segs.length - 1; i++) {
      cur = await client.ensureSingleFolder(cur, segs[i]);
    }
    return (parentFid: cur, fileName: segs.last);
  }

  Future<({String parentFid, String fileName})?> _legacyTarget(String path) async {
    final parts = '$kLegacyNoteDir/$path'.split('/');
    var parent = '0';
    for (final name in parts.take(parts.length - 1)) {
      final children = await client.listFolder(parent);
      final folder = children.where((e) => e.isFolder && e.name == name);
      if (folder.isEmpty) return null;
      parent = folder.single.fid;
    }
    return (parentFid: parent, fileName: parts.last);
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
      final siblings = await client.listFolder(target.parentFid);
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
          exactHits.single.fid,
          isCancelled: isCancelled,
        );
      }
      final payloads = <Uint8List>[];
      for (final hit in candidates) {
        try {
          final bytes = await client.downloadFileBytes(
            hit.fid,
            isCancelled: isCancelled,
          );
          final decoded = jsonDecode(utf8.decode(bytes));
          if (decoded is Map) payloads.add(bytes);
        } catch (_) {}
      }
      return payloads.isEmpty ? null : selectLatestSyncManifestBytes(payloads);
    }
    final hits = await client.findAllChildFiles(
      target.parentFid,
      target.fileName,
    );
    if (hits.isEmpty) return null;
    return client.downloadFileBytes(hits.last.fid, isCancelled: isCancelled);
  }

  @override
  Future<void> writeNoteFileBytes(String relativePath, List<int> bytes) async {
    final target = await _resolveParentAndName(relativePath);
    final matches = await client.findAllChildFiles(
      target.parentFid,
      target.fileName,
    );
    final existing = matches.isEmpty ? null : matches.last;
    // Content-addressed `.blob` files are immutable once completely written.
    if (existing != null &&
        target.fileName.endsWith('.blob') &&
        existing.size == bytes.length) {
      return;
    }
    await client.uploadBytes(
      parentFid: target.parentFid,
      fileName: target.fileName,
      bytes: bytes,
      existingFid: existing?.fid,
    );
  }

  @override
  Future<void> deleteNoteFile(String relativePath) async {
    final target = await _resolveParentAndName(relativePath);
    final matches = await client.findAllChildFiles(
      target.parentFid,
      target.fileName,
    );
    for (final existing in matches) {
      await client.deleteFileById(existing.fid);
    }
  }

  @override
  Future<int?> notifyRemoteChanged({String? sourceDevice}) async => null;

  @override
  void close() {
    if (ownsClient) client.close();
  }
}
