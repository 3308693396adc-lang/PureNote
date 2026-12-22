import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Persisted OAuth 2.0 token bundle for Google Drive API v3.
///
/// `toString()` intentionally redacts all secret values so tokens never leak
/// into logs or crash reports.
class GoogleOAuthToken {
  const GoogleOAuthToken({
    required this.accessToken,
    this.refreshToken = '',
    this.expiresAtMs = 0,
    this.tokenType = 'Bearer',
    this.scope = '',
    this.accountEmail = '',
  });

  final String accessToken;
  final String refreshToken;
  final int expiresAtMs;
  final String tokenType;
  final String scope;
  final String accountEmail;

  DateTime? get expiresAt => expiresAtMs > 0
      ? DateTime.fromMillisecondsSinceEpoch(expiresAtMs, isUtc: true)
      : null;

  bool get hasAccessToken => accessToken.trim().isNotEmpty;
  bool get hasRefreshToken => refreshToken.trim().isNotEmpty;

  /// Treats tokens within 60 seconds of expiry as needing a refresh.
  bool get isExpiredOrExpiringSoon {
    if (!hasAccessToken) return true;
    if (expiresAtMs <= 0) return false;
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    return nowMs + 60 * 1000 >= expiresAtMs;
  }

  GoogleOAuthToken copyWith({
    String? accessToken,
    String? refreshToken,
    int? expiresAtMs,
    String? tokenType,
    String? scope,
    String? accountEmail,
  }) {
    return GoogleOAuthToken(
      accessToken: accessToken ?? this.accessToken,
      refreshToken: refreshToken ?? this.refreshToken,
      expiresAtMs: expiresAtMs ?? this.expiresAtMs,
      tokenType: tokenType ?? this.tokenType,
      scope: scope ?? this.scope,
      accountEmail: accountEmail ?? this.accountEmail,
    );
  }

  Map<String, dynamic> toJson() => {
    'accessToken': accessToken,
    'refreshToken': refreshToken,
    'expiresAtMs': expiresAtMs,
    'tokenType': tokenType,
    'scope': scope,
    'accountEmail': accountEmail,
  };

  static GoogleOAuthToken? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final access = raw['accessToken'] is String ? raw['accessToken'] as String : '';
    final refresh = raw['refreshToken'] is String ? raw['refreshToken'] as String : '';
    if (access.trim().isEmpty && refresh.trim().isEmpty) return null;
    return GoogleOAuthToken(
      accessToken: access.trim(),
      refreshToken: refresh.trim(),
      expiresAtMs: (raw['expiresAtMs'] as num?)?.toInt() ?? 0,
      tokenType: raw['tokenType'] is String && (raw['tokenType'] as String).isNotEmpty
          ? raw['tokenType'] as String
          : 'Bearer',
      scope: raw['scope'] is String ? raw['scope'] as String : '',
      accountEmail: raw['accountEmail'] is String ? raw['accountEmail'] as String : '',
    );
  }

  @override
  String toString() =>
      'GoogleOAuthToken(hasAccessToken: $hasAccessToken, '
      'hasRefreshToken: $hasRefreshToken, '
      'expiresAtMs: $expiresAtMs, '
      'accountEmail: $accountEmail)';
}

class GoogleDriveUploadResult {
  const GoogleDriveUploadResult({
    required this.fileId,
    required this.name,
    required this.parentFolderId,
    required this.mimeType,
    required this.created,
    required this.movedOrRenamed,
    this.usedPlainTextFallback = false,
  });

  final String fileId;
  final String name;
  final String parentFolderId;
  final String mimeType;
  final bool created;
  final bool movedOrRenamed;
  final bool usedPlainTextFallback;
}

class GoogleDriveApiException implements Exception {
  const GoogleDriveApiException({
    required this.statusCode,
    required this.message,
    this.reason = '',
  });

  final int statusCode;
  final String message;
  final String reason;

  @override
  String toString() =>
      'GoogleDriveApiException(HTTP $statusCode${reason.isNotEmpty ? ', $reason' : ''}): $message';
}

/// Google Drive REST API v3 client tailored for PureNote one-way mirror sync.
///
/// Highlights:
/// - Pure `dart:io` `HttpClient` + `crypto` (zero native DLL additions).
/// - OAuth 2.0 with PKCE (`S256`) supporting both Desktop Loopback
///   (`http://127.0.0.1:<port>/callback`) and manual authorization code entry.
/// - Automatic nested folder resolution/creation under `/PureNote/...` with
///   in-memory cache & concurrent deduplication.
/// - Uploads notes & mind-map outlines as native Google Docs
///   (`application/vnd.google-apps.document`) via `multipart/related` so
///   Gemini `@Google Drive` can index and reason over them directly.
/// - Automatic `text/markdown` -> `text/plain` conversion fallback.
/// - Updates existing `driveId` in place (`PATCH` + `addParents`/`removeParents`
///   + `name`) and transparently recreates if the remote file was deleted (404).
class GoogleDriveClient {
  GoogleDriveClient({
    HttpClient? httpClient,
    String apiBaseUrl = defaultApiBaseUrl,
    String uploadBaseUrl = defaultUploadBaseUrl,
    this.oauthAuthUrl = defaultOAuthAuthUrl,
    this.oauthTokenUrl = defaultOAuthTokenUrl,
    this.requestTimeout = const Duration(seconds: 30),
  }) : _owned = httpClient == null,
       _http =
           httpClient ??
           (HttpClient()..connectionTimeout = const Duration(seconds: 12)),
       apiBaseUrl = apiBaseUrl.replaceAll(RegExp(r'/+$'), ''),
       uploadBaseUrl = uploadBaseUrl.replaceAll(RegExp(r'/+$'), '');

  static const defaultApiBaseUrl = 'https://www.googleapis.com';
  static const defaultUploadBaseUrl = 'https://www.googleapis.com';
  static const defaultOAuthAuthUrl =
      'https://accounts.google.com/o/oauth2/v2/auth';
  static const defaultOAuthTokenUrl = 'https://oauth2.googleapis.com/token';

  static const googleDocsMimeType = 'application/vnd.google-apps.document';
  static const googleFolderMimeType = 'application/vnd.google-apps.folder';
  static const defaultScope = 'https://www.googleapis.com/auth/drive.file';
  static const fullDriveScope = 'https://www.googleapis.com/auth/drive';
  static const manualRedirectUri = 'http://127.0.0.1/callback';
  static const int _resumableChunkBytes = 4 * 1024 * 1024;

  final HttpClient _http;
  final bool _owned;
  final String apiBaseUrl;
  final String uploadBaseUrl;
  final String oauthAuthUrl;
  final String oauthTokenUrl;
  final Duration requestTimeout;

  final Map<String, String> _folderCache = {};
  final Map<String, Future<String>> _inflightFolders = {};
  Future<GoogleOAuthToken>? _refreshInFlight;

  void close() {
    if (_owned) _http.close(force: false);
  }

  void clearFolderCache() {
    _folderCache.clear();
  }

  static String generateCodeVerifier() {
    final rng = math.Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  static String computeCodeChallenge(String verifier) {
    final digest = sha256.convert(ascii.encode(verifier));
    return base64UrlEncode(digest.bytes).replaceAll('=', '');
  }

  static String generateState() {
    final rng = math.Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  /// Constructs an OAuth 2.0 authorization URL with offline refresh access and
  /// optional PKCE (`S256`).
  Uri buildAuthorizeUrl({
    required String clientId,
    required String redirectUri,
    String? codeChallenge,
    String? state,
    String scope = defaultScope,
  }) {
    final cleanId = clientId.trim();
    if (cleanId.isEmpty) {
      throw ArgumentError('Google OAuth Client ID is required');
    }
    final params = <String, String>{
      'client_id': cleanId,
      'redirect_uri': redirectUri.trim(),
      'response_type': 'code',
      'scope': scope,
      'access_type': 'offline',
      'prompt': 'consent',
      if (codeChallenge != null && codeChallenge.isNotEmpty) ...{
        'code_challenge': codeChallenge,
        'code_challenge_method': 'S256',
      },
      if (state != null && state.isNotEmpty) 'state': state,
    };
    return Uri.parse(oauthAuthUrl).replace(queryParameters: params);
  }

  /// Starts a local loopback HTTP listener (`http://127.0.0.1:<port>/callback`),
  /// launches the system browser via [openBrowser], receives the OAuth code and
  /// exchanges it for a [GoogleOAuthToken].
  Future<GoogleOAuthToken> startLoopbackSignIn({
    required String clientId,
    String clientSecret = '',
    required Future<void> Function(Uri authUrl) openBrowser,
    Duration timeout = const Duration(minutes: 3),
    String scope = defaultScope,
  }) async {
    final cleanId = clientId.trim();
    if (cleanId.isEmpty) {
      throw ArgumentError('Google OAuth Client ID is required');
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final redirectUri = 'http://127.0.0.1:${server.port}/callback';
    final verifier = generateCodeVerifier();
    final challenge = computeCodeChallenge(verifier);
    final expectedState = generateState();
    final authUri = buildAuthorizeUrl(
      clientId: cleanId,
      redirectUri: redirectUri,
      codeChallenge: challenge,
      state: expectedState,
      scope: scope,
    );

    final codeCompleter = Completer<String>();
    final sub = server.listen((HttpRequest req) async {
      try {
        if (req.uri.path != '/callback') {
          req.response
            ..statusCode = HttpStatus.notFound
            ..headers.contentType = ContentType.text
            ..write('Not Found');
          await req.response.close();
          return;
        }
        final q = req.uri.queryParameters;
        final err = q['error'];
        final state = q['state'];
        final code = q['code'];
        if (err != null && err.isNotEmpty) {
          req.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.html
            ..write(_callbackHtml(success: false, detail: err));
          await req.response.close();
          if (!codeCompleter.isCompleted) {
            codeCompleter.completeError(
              GoogleDriveApiException(
                statusCode: 400,
                message: 'Google 授权被取消或拒绝：$err',
                reason: err,
              ),
            );
          }
          return;
        }
        if (state != expectedState) {
          req.response
            ..statusCode = HttpStatus.badRequest
            ..headers.contentType = ContentType.html
            ..write(_callbackHtml(success: false, detail: 'state mismatch'));
          await req.response.close();
          if (!codeCompleter.isCompleted) {
            codeCompleter.completeError(
              const GoogleDriveApiException(
                statusCode: 400,
                message: 'OAuth 状态校验失败，请重试',
                reason: 'invalid_state',
              ),
            );
          }
          return;
        }
        if (code == null || code.trim().isEmpty) {
          req.response
            ..statusCode = HttpStatus.badRequest
            ..headers.contentType = ContentType.html
            ..write(_callbackHtml(success: false, detail: 'missing code'));
          await req.response.close();
          if (!codeCompleter.isCompleted) {
            codeCompleter.completeError(
              const GoogleDriveApiException(
                statusCode: 400,
                message: '回调中未包含授权码',
                reason: 'missing_code',
              ),
            );
          }
          return;
        }
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.html
          ..write(_callbackHtml(success: true));
        await req.response.close();
        if (!codeCompleter.isCompleted) {
          codeCompleter.complete(code.trim());
        }
      } catch (error) {
        if (!codeCompleter.isCompleted) {
          codeCompleter.completeError(error);
        }
      }
    });

    try {
      await openBrowser(authUri);
      final code = await codeCompleter.future.timeout(
        timeout,
        onTimeout: () => throw TimeoutException('Google 授权等待超时'),
      );
      return await exchangeCode(
        clientId: cleanId,
        clientSecret: clientSecret,
        code: code,
        redirectUri: redirectUri,
        codeVerifier: verifier,
      );
    } finally {
      await sub.cancel();
      await server.close(force: true);
    }
  }

  /// Exchanges an OAuth authorization code for access & refresh tokens.
  Future<GoogleOAuthToken> exchangeCode({
    required String clientId,
    String clientSecret = '',
    required String code,
    required String redirectUri,
    String? codeVerifier,
  }) async {
    final fields = <String, String>{
      'client_id': clientId.trim(),
      'code': code.trim(),
      'redirect_uri': redirectUri.trim(),
      'grant_type': 'authorization_code',
      if (clientSecret.trim().isNotEmpty) 'client_secret': clientSecret.trim(),
      if (codeVerifier != null && codeVerifier.trim().isNotEmpty)
        'code_verifier': codeVerifier.trim(),
    };
    final decoded = await _postForm(Uri.parse(oauthTokenUrl), fields);
    final accessToken = _readString(decoded['access_token']);
    if (accessToken.isEmpty) {
      throw const GoogleDriveApiException(
        statusCode: 500,
        message: 'Google OAuth 响应缺少 access_token',
      );
    }
    final refreshToken = _readString(decoded['refresh_token']);
    final expiresIn = (decoded['expires_in'] as num?)?.toInt() ?? 3600;
    final expiresAtMs =
        DateTime.now().toUtc().millisecondsSinceEpoch + expiresIn * 1000;
    var token = GoogleOAuthToken(
      accessToken: accessToken,
      refreshToken: refreshToken,
      expiresAtMs: expiresAtMs,
      tokenType: _readString(decoded['token_type'], fallback: 'Bearer'),
      scope: _readString(decoded['scope']),
    );
    try {
      final probe = await checkConnection(accessToken: accessToken);
      if (probe.email.isNotEmpty) {
        token = token.copyWith(accountEmail: probe.email);
      }
    } catch (_) {
      // Non-fatal: email is informational only.
    }
    return token;
  }

  /// Refreshes an expired access token using the stored refresh token.
  Future<GoogleOAuthToken> refreshAccessToken({
    required String clientId,
    String clientSecret = '',
    required String refreshToken,
    String previousEmail = '',
  }) async {
    final cleanRefresh = refreshToken.trim();
    if (cleanRefresh.isEmpty) {
      throw const GoogleDriveApiException(
        statusCode: 401,
        message: '缺少 Google Refresh Token，请重新授权登录',
        reason: 'missing_refresh_token',
      );
    }
    final fields = <String, String>{
      'client_id': clientId.trim(),
      'refresh_token': cleanRefresh,
      'grant_type': 'refresh_token',
      if (clientSecret.trim().isNotEmpty) 'client_secret': clientSecret.trim(),
    };
    final decoded = await _postForm(Uri.parse(oauthTokenUrl), fields);
    final accessToken = _readString(decoded['access_token']);
    if (accessToken.isEmpty) {
      throw const GoogleDriveApiException(
        statusCode: 401,
        message: '刷新 Google Token 失败，请重新授权登录',
        reason: 'refresh_failed',
      );
    }
    final nextRefresh = _readString(
      decoded['refresh_token'],
      fallback: cleanRefresh,
    );
    final expiresIn = (decoded['expires_in'] as num?)?.toInt() ?? 3600;
    final expiresAtMs =
        DateTime.now().toUtc().millisecondsSinceEpoch + expiresIn * 1000;
    return GoogleOAuthToken(
      accessToken: accessToken,
      refreshToken: nextRefresh,
      expiresAtMs: expiresAtMs,
      tokenType: _readString(decoded['token_type'], fallback: 'Bearer'),
      scope: _readString(decoded['scope']),
      accountEmail: previousEmail,
    );
  }

  /// Returns a valid access token, refreshing and persisting automatically
  /// with concurrent deduplication whenever the token is expired or expiring.
  Future<String> ensureValidAccessToken({
    required String clientId,
    String clientSecret = '',
    required GoogleOAuthToken currentToken,
    Future<void> Function(GoogleOAuthToken updated)? onTokenUpdated,
  }) async {
    if (!currentToken.isExpiredOrExpiringSoon) {
      return currentToken.accessToken;
    }
    final inflight = _refreshInFlight;
    if (inflight != null) {
      final refreshed = await inflight;
      return refreshed.accessToken;
    }
    final task = refreshAccessToken(
      clientId: clientId,
      clientSecret: clientSecret,
      refreshToken: currentToken.refreshToken,
      previousEmail: currentToken.accountEmail,
    );
    _refreshInFlight = task;
    try {
      final refreshed = await task;
      if (onTokenUpdated != null) {
        await onTokenUpdated(refreshed);
      }
      return refreshed.accessToken;
    } finally {
      if (identical(_refreshInFlight, task)) {
        _refreshInFlight = null;
      }
    }
  }

  /// Probes the Drive `about` endpoint to verify connectivity and retrieve the
  /// signed-in account email address.
  Future<({bool ok, String email, String message})> checkConnection({
    required String accessToken,
  }) async {
    final uri = Uri.parse(
      '$apiBaseUrl/drive/v3/about',
    ).replace(queryParameters: const {'fields': 'user(emailAddress,displayName)'});
    final req = await _http.getUrl(uri).timeout(requestTimeout);
    _attachAuth(req, accessToken);
    final resp = await req.close().timeout(requestTimeout);
    final body = await utf8.decoder.bind(resp).join();
    if (resp.statusCode != 200) {
      throw _parseApiError(resp.statusCode, body);
    }
    final decoded = jsonDecode(body);
    final user = decoded is Map ? decoded['user'] : null;
    final email = user is Map && user['emailAddress'] is String
        ? (user['emailAddress'] as String).trim()
        : '';
    return (ok: true, email: email, message: email.isNotEmpty ? email : 'OK');
  }

  /// Ensures `/PureNote` and any arbitrarily nested child folder path exist in
  /// Google Drive, returning the leaf folder ID. Uses cache and concurrent
  /// deduplication so parallel uploads never create duplicate folders.
  Future<String> ensureFolderPath(
    String folderPath, {
    required String accessToken,
    Map<String, String>? folderIdCache,
  }) async {
    final segments = folderPath
        .replaceAll('\\', '/')
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .toList();
    if (segments.isEmpty) return 'root';

    var parentId = 'root';
    final built = <String>[];
    for (final seg in segments) {
      built.add(seg);
      final currentPath = '/${built.join('/')}';
      final cached = folderIdCache?[currentPath] ?? _folderCache[currentPath];
      if (cached != null && cached.isNotEmpty) {
        _folderCache[currentPath] = cached;
        parentId = cached;
        continue;
      }
      final existingFuture = _inflightFolders[currentPath];
      if (existingFuture != null) {
        parentId = await existingFuture;
        if (folderIdCache != null) folderIdCache[currentPath] = parentId;
        continue;
      }
      final parentSnapshot = parentId;
      final future = _findOrCreateSingleFolder(
        parentId: parentSnapshot,
        name: seg,
        accessToken: accessToken,
      );
      _inflightFolders[currentPath] = future;
      try {
        final id = await future;
        _folderCache[currentPath] = id;
        if (folderIdCache != null) folderIdCache[currentPath] = id;
        parentId = id;
      } finally {
        if (identical(_inflightFolders[currentPath], future)) {
          _inflightFolders.remove(currentPath);
        }
      }
    }
    return parentId;
  }

  Future<String?> _findSingleFolder({
    required String parentId,
    required String name,
    required String accessToken,
  }) async {
    final escaped = name.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    final query =
        "name = '$escaped' and mimeType = '$googleFolderMimeType' "
        "and '$parentId' in parents and trashed = false";
    final listUri = Uri.parse('$apiBaseUrl/drive/v3/files').replace(
      queryParameters: {
        'q': query,
        'fields': 'files(id,name)',
        'pageSize': '1',
        'spaces': 'drive',
      },
    );
    final req = await _http.getUrl(listUri).timeout(requestTimeout);
    _attachAuth(req, accessToken);
    final resp = await req.close().timeout(requestTimeout);
    final body = await utf8.decoder.bind(resp).join();
    if (resp.statusCode != 200) {
      throw _parseApiError(resp.statusCode, body);
    }
    final decoded = jsonDecode(body);
    if (decoded is Map && decoded['files'] is List) {
      final files = decoded['files'] as List;
      if (files.isNotEmpty && files.first is Map) {
        final id = files.first['id'];
        if (id is String && id.isNotEmpty) return id;
      }
    }

    return null;
  }

  Future<String> _findOrCreateSingleFolder({
    required String parentId,
    required String name,
    required String accessToken,
  }) async {
    final existing = await _findSingleFolder(parentId: parentId, name: name, accessToken: accessToken);
    if (existing != null) return existing;
    // Create folder when not found.
    final createUri = Uri.parse(
      '$apiBaseUrl/drive/v3/files',
    ).replace(queryParameters: const {'fields': 'id,name'});
    final payload = utf8.encode(
      jsonEncode({
        'name': name,
        'mimeType': googleFolderMimeType,
        'parents': [parentId],
      }),
    );
    final createReq = await _http.postUrl(createUri).timeout(requestTimeout);
    _attachAuth(createReq, accessToken);
    createReq.headers.contentType = ContentType.json;
    createReq.contentLength = payload.length;
    createReq.add(payload);
    final createResp = await createReq.close().timeout(requestTimeout);
    final createBody = await utf8.decoder.bind(createResp).join();
    if (createResp.statusCode != 200 && createResp.statusCode != 201) {
      throw _parseApiError(createResp.statusCode, createBody);
    }
    final created = jsonDecode(createBody);
    if (created is Map && created['id'] is String && (created['id'] as String).isNotEmpty) {
      return created['id'] as String;
    }
    throw const GoogleDriveApiException(
      statusCode: 500,
      message: '创建 Google Drive 文件夹成功但缺少文件 ID',
    );
  }

  /// Creates or updates a native Google Docs file (`application/vnd.google-apps.document`)
  /// inside [folderPath] with [markdownContent].
  ///
  /// - When [existingFileId] is provided, updates content, title (`name`) and
  ///   parent folder (`addParents`/`removeParents`) in place so no duplicate
  ///   zombie documents are created.
  /// - If the remote file returns HTTP 404 (deleted remotely), transparently
  ///   recreates it and returns the new `fileId`.
  /// - Prefers `text/markdown` conversion and falls back to `text/plain` if
  ///   the endpoint rejects `text/markdown` conversion.
  Future<GoogleDriveUploadResult> upsertGoogleDoc({
    required String title,
    required String folderPath,
    required String markdownContent,
    required String accessToken,
    String? existingFileId,
    String? existingParentId,
    String? previousTitle,
    Map<String, String>? folderIdCache,
  }) async {
    var targetFolderId = await ensureFolderPath(
      folderPath,
      accessToken: accessToken,
      folderIdCache: folderIdCache,
    );

    final cleanExistingId = existingFileId?.trim() ?? '';
    if (cleanExistingId.isNotEmpty) {
      final parentChanged =
          existingParentId != null &&
          existingParentId.isNotEmpty &&
          existingParentId != targetFolderId;
      final titleChanged =
          previousTitle != null &&
          previousTitle.isNotEmpty &&
          previousTitle != title;
      final query = <String, String>{
        'uploadType': 'multipart',
        'fields': 'id,name,parents,mimeType,modifiedTime',
        if (parentChanged) 'addParents': targetFolderId,
        if (parentChanged) 'removeParents': existingParentId,
      };
      final patchUri = Uri.parse(
        '$uploadBaseUrl/upload/drive/v3/files/${Uri.encodeComponent(cleanExistingId)}',
      ).replace(queryParameters: query);

      try {
        final response = await _uploadMultipartWithFallback(
          method: 'PATCH',
          uri: patchUri,
          metadata: {'name': title},
          content: markdownContent,
          accessToken: accessToken,
        );
        return GoogleDriveUploadResult(
          fileId: response.fileId,
          name: response.name,
          parentFolderId: targetFolderId,
          mimeType: response.mimeType,
          created: false,
          movedOrRenamed: parentChanged || titleChanged,
          usedPlainTextFallback: response.usedPlainTextFallback,
        );
      } on GoogleDriveApiException catch (err) {
        if (err.statusCode != 404) rethrow;
        // Remote file or cached parent folder was removed; drop cache and recreate.
      }
    }

    // Create brand-new native Google Doc.
    final createUri = Uri.parse('$uploadBaseUrl/upload/drive/v3/files').replace(
      queryParameters: const {
        'uploadType': 'multipart',
        'fields': 'id,name,parents,mimeType,modifiedTime',
      },
    );
    try {
      final response = await _uploadMultipartWithFallback(
        method: 'POST',
        uri: createUri,
        metadata: {
          'name': title,
          'mimeType': googleDocsMimeType,
          'parents': [targetFolderId],
        },
        content: markdownContent,
        accessToken: accessToken,
      );
      return GoogleDriveUploadResult(
        fileId: response.fileId,
        name: response.name,
        parentFolderId: targetFolderId,
        mimeType: response.mimeType,
        created: true,
        movedOrRenamed: false,
        usedPlainTextFallback: response.usedPlainTextFallback,
      );
    } on GoogleDriveApiException catch (err) {
      if (err.statusCode != 404) rethrow;
      // Cached target folder itself may have been deleted remotely; rebuild path once.
      _invalidateFolderSubtree(folderPath, folderIdCache);
      targetFolderId = await ensureFolderPath(
        folderPath,
        accessToken: accessToken,
        folderIdCache: folderIdCache,
      );
      final response = await _uploadMultipartWithFallback(
        method: 'POST',
        uri: createUri,
        metadata: {
          'name': title,
          'mimeType': googleDocsMimeType,
          'parents': [targetFolderId],
        },
        content: markdownContent,
        accessToken: accessToken,
      );
      return GoogleDriveUploadResult(
        fileId: response.fileId,
        name: response.name,
        parentFolderId: targetFolderId,
        mimeType: response.mimeType,
        created: true,
        movedOrRenamed: false,
        usedPlainTextFallback: response.usedPlainTextFallback,
      );
    }
  }

  void _invalidateFolderSubtree(
    String folderPath,
    Map<String, String>? folderIdCache,
  ) {
    final segments = folderPath
        .replaceAll('\\', '/')
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    final built = <String>[];
    for (final seg in segments) {
      built.add(seg);
      final key = '/${built.join('/')}';
      _folderCache.remove(key);
      folderIdCache?.remove(key);
    }
  }

  /// Looks up all regular (non-folder) files named [fileName] inside [folderPath],
  /// ordered newest-first (`modifiedTime desc`).
  Future<List<({String id, int size})>> findBinaryFilesInFolder({
    required String folderPath,
    required String fileName,
    required String accessToken,
    Map<String, String>? folderIdCache,
    bool createFolders = true,
  }) async {
    var parentId = 'root';
    if (createFolders) {
      parentId = await ensureFolderPath(folderPath, accessToken: accessToken, folderIdCache: folderIdCache);
    } else {
      for (final name in folderPath.split('/').where((s) => s.isNotEmpty)) {
        final id = await _findSingleFolder(parentId: parentId, name: name, accessToken: accessToken);
        if (id == null) return [];
        parentId = id;
      }
    }
    final escapedName = fileName.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    final escapedParent = parentId
        .replaceAll(r'\', r'\\')
        .replaceAll("'", r"\'");
    final query =
        "name = '$escapedName' and '$escapedParent' in parents "
        "and mimeType != '$googleFolderMimeType' and trashed = false";
    final listUri = Uri.parse('$apiBaseUrl/drive/v3/files').replace(
      queryParameters: {
        'q': query,
        'fields': 'files(id,name,size,mimeType,modifiedTime)',
        'orderBy': 'modifiedTime desc',
        'pageSize': '10',
        'spaces': 'drive',
      },
    );
    final req = await _http.getUrl(listUri).timeout(requestTimeout);
    _attachAuth(req, accessToken);
    final resp = await req.close().timeout(requestTimeout);
    final body = await utf8.decoder.bind(resp).join();
    if (resp.statusCode == 404) {
      _invalidateFolderSubtree(folderPath, folderIdCache);
      return const [];
    }
    if (resp.statusCode != 200) {
      throw _parseApiError(resp.statusCode, body);
    }
    final decoded = jsonDecode(body);
    final out = <({String id, int size})>[];
    if (decoded is Map && decoded['files'] is List) {
      for (final item in decoded['files'] as List) {
        if (item is! Map) continue;
        final id = '${item['id'] ?? ''}'.trim();
        if (id.isNotEmpty) {
          final size = int.tryParse('${item['size'] ?? '0'}') ?? 0;
          out.add((id: id, size: size));
        }
      }
    }
    return out;
  }

  /// Looks up the newest regular (non-folder) file named [fileName] inside [folderPath].
  /// Returns `(id, size)` when found, or `null` when absent.
  Future<({String id, int size})?> findBinaryFileInFolder({
    required String folderPath,
    required String fileName,
    required String accessToken,
    Map<String, String>? folderIdCache,
  }) async {
    final matches = await findBinaryFilesInFolder(
      folderPath: folderPath,
      fileName: fileName,
      accessToken: accessToken,
      folderIdCache: folderIdCache,
    );
    return matches.isEmpty ? null : matches.first;
  }

  /// Downloads raw binary/JSON bytes of [fileId] via `alt=media`.
  Future<Uint8List?> downloadBinaryFile({
    required String fileId,
    required String accessToken,
    int maxBytes = 256 * 1024 * 1024,
    bool Function()? isCancelled,
  }) async {
    final uri = Uri.parse(
      '$apiBaseUrl/drive/v3/files/${Uri.encodeComponent(fileId.trim())}',
    ).replace(queryParameters: const {'alt': 'media'});
    final req = await _http.getUrl(uri).timeout(requestTimeout);
    _attachAuth(req, accessToken);
    final resp = await req.close().timeout(const Duration(seconds: 90));
    if (resp.statusCode == 404) {
      await resp.drain<void>();
      return null;
    }
    if (resp.statusCode != 200 && resp.statusCode != 206) {
      final body = await utf8.decoder.bind(resp).join();
      throw _parseApiError(resp.statusCode, body);
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in resp) {
      if (isCancelled?.call() == true) {
        throw const HttpException('已取消同步下载');
      }
      if (builder.length + chunk.length > maxBytes) {
        throw GoogleDriveApiException(
          statusCode: 413,
          message: 'Google Drive 文件超出安全读取限制 ($maxBytes B)',
        );
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  /// Creates or updates a raw binary/JSON file inside [folderPath] WITHOUT
  /// converting to Google Docs (`application/vnd.google-apps.document`), so
  /// `_recording_sync_manifest.json` and `objects/<sha256>.blob` stay 100%
  /// byte-identical between PureCloud OpenList and standalone Google Drive!
  Future<String> upsertBinaryFile({
    required String folderPath,
    required String fileName,
    required List<int> bytes,
    required String accessToken,
    String? existingFileId,
    List<({String id, int size})>? knownMatches,
    String mimeType = 'application/octet-stream',
    Map<String, String>? folderIdCache,
  }) async {
    var parentId = await ensureFolderPath(
      folderPath,
      accessToken: accessToken,
      folderIdCache: folderIdCache,
    );
    final matches =
        knownMatches ??
        await findBinaryFilesInFolder(
          folderPath: folderPath,
          fileName: fileName,
          accessToken: accessToken,
          folderIdCache: folderIdCache,
        );
    var targetId = existingFileId?.trim() ?? '';
    if (targetId.isEmpty && matches.isNotEmpty) {
      targetId = matches.first.id;
    }

    String committedId;
    try {
      committedId = await _resumableBinaryUpload(
        parentId: parentId,
        fileName: fileName,
        bytes: bytes,
        mimeType: mimeType,
        accessToken: accessToken,
        existingFileId: targetId.isEmpty ? null : targetId,
      );
    } on GoogleDriveApiException catch (err) {
      if (err.statusCode != 404) rethrow;
      _invalidateFolderSubtree(folderPath, folderIdCache);
      parentId = await ensureFolderPath(
        folderPath,
        accessToken: accessToken,
        folderIdCache: folderIdCache,
      );
      committedId = await _resumableBinaryUpload(
        parentId: parentId,
        fileName: fileName,
        bytes: bytes,
        mimeType: mimeType,
        accessToken: accessToken,
        existingFileId: null,
      );
    }

    // Best-effort cleanup of duplicate same-name siblings created by concurrent
    // first-time uploads so subsequent reads never hit a stale manifest copy.
    if (committedId.isNotEmpty && matches.length > 1) {
      for (final dup in matches) {
        if (dup.id != committedId) {
          try {
            await deleteFileById(fileId: dup.id, accessToken: accessToken);
          } catch (_) {}
        }
      }
    }
    return committedId;
  }

  Future<String> _resumableBinaryUpload({
    required String parentId,
    required String fileName,
    required List<int> bytes,
    required String mimeType,
    required String accessToken,
    String? existingFileId,
  }) async {
    final isUpdate = existingFileId != null && existingFileId.isNotEmpty;
    final initUri = isUpdate
        ? Uri.parse(
            '$uploadBaseUrl/upload/drive/v3/files/${Uri.encodeComponent(existingFileId)}',
          ).replace(
            queryParameters: const {
              'uploadType': 'resumable',
              'fields': 'id,name,size',
            },
          )
        : Uri.parse('$uploadBaseUrl/upload/drive/v3/files').replace(
            queryParameters: const {
              'uploadType': 'resumable',
              'fields': 'id,name,size',
            },
          );
    final metaBytes = utf8.encode(
      jsonEncode(
        isUpdate
            ? {'name': fileName}
            : {
                'name': fileName,
                'parents': [parentId],
              },
      ),
    );
    final initReq = isUpdate
        ? await _http.patchUrl(initUri).timeout(requestTimeout)
        : await _http.postUrl(initUri).timeout(requestTimeout);
    _attachAuth(initReq, accessToken);
    initReq.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/json; charset=UTF-8',
    );
    initReq.headers.set('X-Upload-Content-Type', mimeType);
    initReq.headers.set('X-Upload-Content-Length', '${bytes.length}');
    initReq.contentLength = metaBytes.length;
    initReq.add(metaBytes);
    final initResp = await initReq.close().timeout(requestTimeout);
    final initBody = await utf8.decoder.bind(initResp).join();
    if (initResp.statusCode != 200 && initResp.statusCode != 201) {
      throw _parseApiError(initResp.statusCode, initBody);
    }
    final sessionLocation = initResp.headers.value(HttpHeaders.locationHeader);
    if (sessionLocation == null || sessionLocation.trim().isEmpty) {
      throw const GoogleDriveApiException(
        statusCode: 500,
        message: 'Google Drive 未返回分片上传会话地址 (Location)',
      );
    }
    final uploadUri = Uri.parse(sessionLocation.trim());
    final total = bytes.length;
    if (total == 0) {
      final putReq = await _http.putUrl(uploadUri).timeout(requestTimeout);
      putReq.headers.set(HttpHeaders.contentTypeHeader, mimeType);
      putReq.contentLength = 0;
      final putResp = await putReq.close().timeout(const Duration(seconds: 60));
      final putBody = await utf8.decoder.bind(putResp).join();
      if (putResp.statusCode != 200 && putResp.statusCode != 201) {
        throw _parseApiError(putResp.statusCode, putBody);
      }
      final decoded = jsonDecode(putBody);
      return decoded is Map && decoded['id'] is String
          ? decoded['id'] as String
          : '';
    }

    var offset = 0;
    while (offset < total) {
      final endExclusive = math.min(offset + _resumableChunkBytes, total);
      final chunk = bytes.sublist(offset, endExclusive);
      final putReq = await _http.putUrl(uploadUri).timeout(requestTimeout);
      putReq.headers.set(HttpHeaders.contentTypeHeader, mimeType);
      putReq.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $offset-${endExclusive - 1}/$total',
      );
      putReq.contentLength = chunk.length;
      putReq.add(chunk);
      final putResp = await putReq
          .close()
          .timeout(const Duration(seconds: 120));
      final putBody = await utf8.decoder.bind(putResp).join();
      if (putResp.statusCode == 308) {
        offset = endExclusive;
        continue;
      }
      if (putResp.statusCode == 200 || putResp.statusCode == 201) {
        final decoded = jsonDecode(putBody);
        if (decoded is Map && decoded['id'] is String) {
          return decoded['id'] as String;
        }
        return existingFileId ?? '';
      }
      throw _parseApiError(putResp.statusCode, putBody);
    }
    return existingFileId ?? '';
  }

  /// Deletes a remote file by ID (treats 404 as already deleted).
  Future<void> deleteFileById({
    required String fileId,
    required String accessToken,
  }) async {
    final cleanId = fileId.trim();
    if (cleanId.isEmpty) return;
    final uri = Uri.parse(
      '$apiBaseUrl/drive/v3/files/${Uri.encodeComponent(cleanId)}',
    );
    final req = await _http.deleteUrl(uri).timeout(requestTimeout);
    _attachAuth(req, accessToken);
    final resp = await req.close().timeout(requestTimeout);
    if (resp.statusCode == 200 ||
        resp.statusCode == 204 ||
        resp.statusCode == 404) {
      await resp.drain<void>();
      return;
    }
    final body = await utf8.decoder.bind(resp).join();
    throw _parseApiError(resp.statusCode, body);
  }

  Future<({String fileId, String name, String mimeType, bool usedPlainTextFallback})>
  _uploadMultipartWithFallback({
    required String method,
    required Uri uri,
    required Map<String, dynamic> metadata,
    required String content,
    required String accessToken,
  }) async {
    try {
      final result = await _sendMultipartRequest(
        method: method,
        uri: uri,
        metadata: metadata,
        content: content,
        contentMediaType: 'text/markdown',
        accessToken: accessToken,
      );
      return (
        fileId: result.fileId,
        name: result.name,
        mimeType: result.mimeType,
        usedPlainTextFallback: false,
      );
    } on GoogleDriveApiException catch (err) {
      if (!_shouldFallbackToPlainText(err)) rethrow;
      final result = await _sendMultipartRequest(
        method: method,
        uri: uri,
        metadata: metadata,
        content: content,
        contentMediaType: 'text/plain',
        accessToken: accessToken,
      );
      return (
        fileId: result.fileId,
        name: result.name,
        mimeType: result.mimeType,
        usedPlainTextFallback: true,
      );
    }
  }

  bool _shouldFallbackToPlainText(GoogleDriveApiException err) {
    if (err.statusCode != 400 && err.statusCode != 415) return false;
    final lower = '${err.reason} ${err.message}'.toLowerCase();
    return lower.contains('conversion') ||
        lower.contains('markdown') ||
        lower.contains('media') ||
        lower.contains('mime') ||
        lower.contains('unsupported') ||
        err.statusCode == 415;
  }

  Future<({String fileId, String name, String mimeType})> _sendMultipartRequest({
    required String method,
    required Uri uri,
    required Map<String, dynamic> metadata,
    required String content,
    required String contentMediaType,
    required String accessToken,
  }) async {
    final boundary = 'purenote_mirror_${DateTime.now().microsecondsSinceEpoch}';
    final metaJson = jsonEncode(metadata);
    final payloadText =
        '--$boundary\r\n'
        'Content-Type: application/json; charset=UTF-8\r\n\r\n'
        '$metaJson\r\n'
        '--$boundary\r\n'
        'Content-Type: $contentMediaType; charset=UTF-8\r\n\r\n'
        '$content\r\n'
        '--$boundary--\r\n';
    final bytes = utf8.encode(payloadText);

    final req = await _http.openUrl(method, uri).timeout(requestTimeout);
    _attachAuth(req, accessToken);
    req.headers.set(
      HttpHeaders.contentTypeHeader,
      'multipart/related; boundary=$boundary',
    );
    req.contentLength = bytes.length;
    req.add(bytes);
    final resp = await req.close().timeout(requestTimeout);
    final body = await utf8.decoder.bind(resp).join();
    if (resp.statusCode != 200 && resp.statusCode != 201) {
      throw _parseApiError(resp.statusCode, body);
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map || decoded['id'] is! String || (decoded['id'] as String).isEmpty) {
      throw const GoogleDriveApiException(
        statusCode: 500,
        message: 'Google Drive 上传响应缺少文件 ID',
      );
    }
    return (
      fileId: decoded['id'] as String,
      name: decoded['name'] is String
          ? decoded['name'] as String
          : '${metadata['name'] ?? ''}',
      mimeType: decoded['mimeType'] is String
          ? decoded['mimeType'] as String
          : googleDocsMimeType,
    );
  }

  Future<Map<String, dynamic>> _postForm(
    Uri uri,
    Map<String, String> fields,
  ) async {
    final encoded = fields.entries
        .map(
          (e) =>
              '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
        )
        .join('&');
    final bytes = utf8.encode(encoded);
    final req = await _http.postUrl(uri).timeout(requestTimeout);
    req.headers.contentType = ContentType(
      'application',
      'x-www-form-urlencoded',
      charset: 'utf-8',
    );
    req.contentLength = bytes.length;
    req.add(bytes);
    final resp = await req.close().timeout(requestTimeout);
    final body = await utf8.decoder.bind(resp).join();
    if (resp.statusCode != 200) {
      throw _parseApiError(resp.statusCode, body);
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const GoogleDriveApiException(
        statusCode: 500,
        message: 'Google OAuth 响应格式异常',
      );
    }
    return Map<String, dynamic>.from(decoded);
  }

  void _attachAuth(HttpClientRequest req, String accessToken) {
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $accessToken');
  }

  GoogleDriveApiException _parseApiError(int statusCode, String rawBody) {
    var message = 'HTTP $statusCode';
    var reason = '';
    try {
      final decoded = jsonDecode(rawBody);
      if (decoded is Map) {
        final err = decoded['error'];
        if (err is Map) {
          if (err['message'] is String && (err['message'] as String).isNotEmpty) {
            message = err['message'] as String;
          }
          if (err['errors'] is List && (err['errors'] as List).isNotEmpty) {
            final first = (err['errors'] as List).first;
            if (first is Map && first['reason'] is String) {
              reason = first['reason'] as String;
            }
          }
        } else if (err is String && err.isNotEmpty) {
          reason = err;
          final desc = decoded['error_description'];
          message = desc is String && desc.isNotEmpty ? desc : err;
        }
      }
    } catch (_) {
      if (rawBody.trim().isNotEmpty && rawBody.length < 240) {
        message = rawBody.trim();
      }
    }
    return GoogleDriveApiException(
      statusCode: statusCode,
      message: message,
      reason: reason,
    );
  }

  static String _readString(Object? value, {String fallback = ''}) {
    if (value is String && value.trim().isNotEmpty) return value.trim();
    return fallback;
  }

  static String _callbackHtml({required bool success, String detail = ''}) {
    final safeDetail = const HtmlEscape().convert(detail);
    final title = success ? 'PureNote 授权成功' : 'PureNote 授权未完成';
    final body = success
        ? 'Google Drive 已连接成功，现在可以关闭此页面并返回 PureNote。'
        : 'Google Drive 授权失败${safeDetail.isNotEmpty ? '（$safeDetail）' : ''}，请返回 PureNote 重试。';
    return '<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">'
        '<title>$title</title>'
        '<style>body{font-family:system-ui,-apple-system,sans-serif;display:flex;'
        'align-items:center;justify-content:center;min-height:100vh;margin:0;'
        'background:#f7f7f8;color:#111}main{max-width:420px;padding:28px 32px;'
        'border-radius:18px;background:#fff;box-shadow:0 12px 32px rgba(0,0,0,.08)}'
        'h1{margin:0 0 10px;font-size:20px}p{margin:0;line-height:1.6;color:#555}'
        '</style></head><body><main><h1>$title</h1><p>$body</p></main></body></html>';
  }
}
