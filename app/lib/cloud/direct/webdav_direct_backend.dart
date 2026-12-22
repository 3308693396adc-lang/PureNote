import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../purenote_cloud_backend.dart';
import 'direct_credentials_store.dart';

/// Standard WebDAV (`OPTIONS` / `PROPFIND` / `MKCOL` / `GET` / `PUT` / `DELETE`)
/// backend for PureNote full-vault sync.
///
/// Encodes every path segment with `Uri.encodeComponent` so spaces in
/// `Pure Note` are strictly encoded as `%20` (`Pure%20Note`).
class WebDavDirectBackend implements DirectNoteBackend {
  WebDavDirectBackend({
    required this.credentials,
    HttpClient? httpClient,
  }) : _ownsHttp = httpClient == null,
       _http =
           httpClient ??
           (HttpClient()..connectionTimeout = const Duration(seconds: 15));

  final WebDavDirectCredentials credentials;
  final HttpClient _http;
  final bool _ownsHttp;
  final Set<String> _verifiedDirs = {};

  String get _cleanBaseUrl =>
      credentials.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');

  @override
  PureNoteSyncMode get mode => PureNoteSyncMode.webdav;

  @override
  String get syncRootId {
    final parsed = Uri.tryParse(_cleanBaseUrl);
    if (parsed != null && parsed.host.isNotEmpty) {
      final cleanPath = parsed.path.replaceAll(RegExp(r'/+$'), '');
      return 'webdav://${parsed.authority.toLowerCase()}$cleanPath:$kPureNoteDisplayDirectPath';
    }
    return 'webdav:$kPureNoteDisplayDirectPath';
  }

  @override
  String get displaySyncPath => kPureNoteDisplayDirectPath;

  Uri _uriForSegments(List<String> segments, {bool trailingSlash = false}) {
    final base = _cleanBaseUrl;
    if (base.isEmpty) {
      throw StateError('请先填写 WebDAV 服务器地址');
    }
    final encoded = segments.map(Uri.encodeComponent).join('/');
    final suffix = encoded.isEmpty
        ? (trailingSlash ? '/' : '')
        : '/$encoded${trailingSlash ? '/' : ''}';
    return Uri.parse('$base$suffix');
  }

  void _attachAuth(HttpClientRequest req) {
    if (credentials.username.isEmpty && credentials.password.isEmpty) return;
    final basic = base64Encode(
      utf8.encode('${credentials.username}:${credentials.password}'),
    );
    req.headers.set(HttpHeaders.authorizationHeader, 'Basic $basic');
  }

  Future<void> checkConnection() async {
    final uri = _uriForSegments(const [], trailingSlash: true);
    final req = await _http
        .openUrl('OPTIONS', uri)
        .timeout(const Duration(seconds: 15));
    _attachAuth(req);
    final resp = await req.close().timeout(const Duration(seconds: 15));
    await resp.drain<void>();
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw HttpException('WebDAV 认证失败 (HTTP ${resp.statusCode})');
    }
    if (resp.statusCode >= 200 && resp.statusCode < 300) return;

    final propReq = await _http
        .openUrl('PROPFIND', uri)
        .timeout(const Duration(seconds: 15));
    _attachAuth(propReq);
    propReq.headers.set('Depth', '0');
    final propResp = await propReq.close().timeout(const Duration(seconds: 15));
    await propResp.drain<void>();
    if (propResp.statusCode == 401 || propResp.statusCode == 403) {
      throw HttpException('WebDAV 认证失败 (HTTP ${propResp.statusCode})');
    }
    if (propResp.statusCode < 200 || propResp.statusCode >= 300) {
      throw HttpException('WebDAV 连接检查失败 (HTTP ${propResp.statusCode})');
    }
  }

  Future<void> _ensureDirSegments(List<String> segments) async {
    final built = <String>[];
    for (final seg in segments) {
      built.add(seg);
      final key = built.join('/');
      if (_verifiedDirs.contains(key)) continue;
      final uri = _uriForSegments(built, trailingSlash: true);
      final req = await _http
          .openUrl('MKCOL', uri)
          .timeout(const Duration(seconds: 15));
      _attachAuth(req);
      final resp = await req.close().timeout(const Duration(seconds: 15));
      await resp.drain<void>();
      if (resp.statusCode == 200 ||
          resp.statusCode == 201 ||
          resp.statusCode == 204 ||
          resp.statusCode == 301 ||
          resp.statusCode == 302 ||
          resp.statusCode == 405) {
        _verifiedDirs.add(key);
        continue;
      }
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        throw HttpException('WebDAV 认证或权限失败 (HTTP ${resp.statusCode})');
      }
      throw HttpException('WebDAV 创建目录失败 (HTTP ${resp.statusCode}): /$key');
    }
  }

  @override
  Future<PureNoteBackendStatus> probeAndEnsurePureSeriesTree({
    bool ensureTree = true,
  }) async {
    try {
      await checkConnection();
      if (ensureTree) {
        await _ensureDirSegments([kPureNoteRelativeSyncDir, 'objects']);
      }
      final hostLabel = Uri.tryParse(_cleanBaseUrl)?.host ?? 'WebDAV';
      return PureNoteBackendStatus(
        mode: mode,
        reachable: true,
        displayPath: displaySyncPath,
        accountName: hostLabel,
        activeChannel: 'webdav',
      );
    } catch (error) {
      return PureNoteBackendStatus(
        mode: mode,
        reachable: false,
        displayPath: displaySyncPath,
        activeChannel: 'webdav',
        message: '$error'
            .replaceFirst('HttpException: ', '')
            .replaceFirst('Bad state: ', '')
            .trim(),
      );
    }
  }

  List<String> _noteSegments(String relativePath) {
    final rel = relativePath
        .replaceAll('\\', '/')
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .toList();
    if (rel.isEmpty) throw ArgumentError('Empty WebDAV note path');
    return [kPureNoteRelativeSyncDir, ...rel];
  }

  @override
  Future<Uint8List?> readNoteFileBytes(
    String relativePath, {
    bool Function()? isCancelled,
    bool legacy = false,
  }) async {
    final uri = _uriForSegments(legacy
        ? [...kLegacyNoteDir.split('/'), ..._noteSegments(relativePath).skip(1)]
        : _noteSegments(relativePath));
    final req = await _http.getUrl(uri).timeout(const Duration(seconds: 20));
    _attachAuth(req);
    final resp = await req.close().timeout(const Duration(seconds: 90));
    if (resp.statusCode == HttpStatus.notFound) {
      await resp.drain<void>();
      return null;
    }
    if (resp.statusCode == HttpStatus.unauthorized ||
        resp.statusCode == HttpStatus.forbidden) {
      await resp.drain<void>();
      throw HttpException('WebDAV 认证失败 (HTTP ${resp.statusCode})，请重新配置账号密码');
    }
    if (resp.statusCode != HttpStatus.ok &&
        resp.statusCode != HttpStatus.partialContent) {
      await resp.drain<void>();
      throw HttpException('WebDAV 读取失败 (HTTP ${resp.statusCode})');
    }
    return DirectCloudHttpUtils.readResponseBytes(
      resp,
      isCancelled: isCancelled,
    );
  }

  @override
  Future<void> writeNoteFileBytes(String relativePath, List<int> bytes) async {
    final segs = _noteSegments(relativePath);
    await _ensureDirSegments(segs.sublist(0, segs.length - 1));
    final uri = _uriForSegments(segs);
    final req = await _http.putUrl(uri).timeout(const Duration(seconds: 20));
    _attachAuth(req);
    req.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/octet-stream',
    );
    req.contentLength = bytes.length;
    req.add(bytes);
    final resp = await req.close().timeout(const Duration(seconds: 120));
    await resp.drain<void>();
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw HttpException('WebDAV 认证失败 (HTTP ${resp.statusCode})，请重新配置账号密码');
    }
    if (resp.statusCode != 200 &&
        resp.statusCode != 201 &&
        resp.statusCode != 204) {
      throw HttpException('WebDAV 上传失败 (HTTP ${resp.statusCode})');
    }
  }

  @override
  Future<void> deleteNoteFile(String relativePath) async {
    final uri = _uriForSegments(_noteSegments(relativePath));
    final req = await _http
        .deleteUrl(uri)
        .timeout(const Duration(seconds: 20));
    _attachAuth(req);
    final resp = await req.close().timeout(const Duration(seconds: 20));
    await resp.drain<void>();
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw HttpException('WebDAV 认证失败 (HTTP ${resp.statusCode})，请重新配置账号密码');
    }
    if (resp.statusCode != 200 &&
        resp.statusCode != 204 &&
        resp.statusCode != 404) {
      throw HttpException('WebDAV 删除失败 (HTTP ${resp.statusCode})');
    }
  }

  @override
  Future<int?> notifyRemoteChanged({String? sourceDevice}) async => null;

  @override
  void close() {
    if (_ownsHttp) _http.close(force: true);
  }
}
