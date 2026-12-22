import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../secrets/dpapi.dart';
import '../google_drive_client.dart';
import '../purenote_cloud_backend.dart';

class QuarkDirectCredentials {
  const QuarkDirectCredentials({
    this.cookie = '',
    this.nickname = '',
  });

  final String cookie;
  final String nickname;

  bool get isUsable => cookie.trim().isNotEmpty;

  QuarkDirectCredentials copyWith({
    String? cookie,
    String? nickname,
  }) => QuarkDirectCredentials(
    cookie: cookie ?? this.cookie,
    nickname: nickname ?? this.nickname,
  );

  Map<String, dynamic> toJson() => {
    if (cookie.trim().isNotEmpty) 'cookie': cookie.trim(),
    if (nickname.trim().isNotEmpty) 'nickname': nickname.trim(),
  };

  static QuarkDirectCredentials fromJson(Object? raw) {
    if (raw is! Map) return const QuarkDirectCredentials();
    return QuarkDirectCredentials(
      cookie: '${raw['cookie'] ?? ''}'.trim(),
      nickname: '${raw['nickname'] ?? ''}'.trim(),
    );
  }

  @override
  String toString() =>
      'QuarkDirectCredentials(hasCookie: $isUsable, nickname: $nickname)';
}

class AliyunDirectCredentials {
  const AliyunDirectCredentials({
    this.refreshToken = '',
    this.accessToken = '',
    this.expiresAtMs = 0,
    this.driveId = '',
    this.driveScope = 'resource',
    this.clientId = '',
    this.clientSecret = '',
    this.oauthTokenUrl = '',
    this.nickname = '',
  });

  final String refreshToken;
  final String accessToken;
  final int expiresAtMs;
  final String driveId;

  /// `'resource'` (default) or `'backup'`.
  final String driveScope;
  final String clientId;
  final String clientSecret;
  final String oauthTokenUrl;
  final String nickname;

  bool get isUsable =>
      refreshToken.trim().isNotEmpty || accessToken.trim().isNotEmpty;

  bool get isAccessTokenFresh {
    if (accessToken.trim().isEmpty) return false;
    if (expiresAtMs <= 0) return true;
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    return nowMs + 90 * 1000 < expiresAtMs;
  }

  AliyunDirectCredentials copyWith({
    String? refreshToken,
    String? accessToken,
    int? expiresAtMs,
    String? driveId,
    String? driveScope,
    String? clientId,
    String? clientSecret,
    String? oauthTokenUrl,
    String? nickname,
  }) => AliyunDirectCredentials(
    refreshToken: refreshToken ?? this.refreshToken,
    accessToken: accessToken ?? this.accessToken,
    expiresAtMs: expiresAtMs ?? this.expiresAtMs,
    driveId: driveId ?? this.driveId,
    driveScope: driveScope ?? this.driveScope,
    clientId: clientId ?? this.clientId,
    clientSecret: clientSecret ?? this.clientSecret,
    oauthTokenUrl: oauthTokenUrl ?? this.oauthTokenUrl,
    nickname: nickname ?? this.nickname,
  );

  Map<String, dynamic> toJson() => {
    if (refreshToken.trim().isNotEmpty) 'refreshToken': refreshToken.trim(),
    if (accessToken.trim().isNotEmpty) 'accessToken': accessToken.trim(),
    if (expiresAtMs > 0) 'expiresAtMs': expiresAtMs,
    if (driveId.trim().isNotEmpty) 'driveId': driveId.trim(),
    'driveScope': driveScope == 'backup' ? 'backup' : 'resource',
    if (clientId.trim().isNotEmpty) 'clientId': clientId.trim(),
    if (clientSecret.trim().isNotEmpty) 'clientSecret': clientSecret.trim(),
    if (oauthTokenUrl.trim().isNotEmpty) 'oauthTokenUrl': oauthTokenUrl.trim(),
    if (nickname.trim().isNotEmpty) 'nickname': nickname.trim(),
  };

  static AliyunDirectCredentials fromJson(Object? raw) {
    if (raw is! Map) return const AliyunDirectCredentials();
    final rawScope = '${raw['driveScope'] ?? 'resource'}'.trim().toLowerCase();
    return AliyunDirectCredentials(
      refreshToken: '${raw['refreshToken'] ?? ''}'.trim(),
      accessToken: '${raw['accessToken'] ?? ''}'.trim(),
      expiresAtMs: (raw['expiresAtMs'] as num?)?.toInt() ?? 0,
      driveId: '${raw['driveId'] ?? ''}'.trim(),
      driveScope: rawScope == 'backup' ? 'backup' : 'resource',
      clientId: '${raw['clientId'] ?? ''}'.trim(),
      clientSecret: '${raw['clientSecret'] ?? ''}'.trim(),
      oauthTokenUrl: '${raw['oauthTokenUrl'] ?? ''}'.trim(),
      nickname: '${raw['nickname'] ?? ''}'.trim(),
    );
  }

  @override
  String toString() =>
      'AliyunDirectCredentials(usable: $isUsable, scope: $driveScope, nickname: $nickname)';
}

class GoogleDirectCredentials {
  const GoogleDirectCredentials({
    this.clientId = '',
    this.clientSecret = '',
    this.token,
  });

  final String clientId;
  final String clientSecret;
  final GoogleOAuthToken? token;

  bool get isUsable =>
      token != null &&
      (token!.hasAccessToken ||
          (token!.hasRefreshToken && clientId.trim().isNotEmpty));

  String get accountEmail => token?.accountEmail ?? '';

  GoogleDirectCredentials copyWith({
    String? clientId,
    String? clientSecret,
    GoogleOAuthToken? token,
    bool clearToken = false,
  }) => GoogleDirectCredentials(
    clientId: clientId ?? this.clientId,
    clientSecret: clientSecret ?? this.clientSecret,
    token: clearToken ? null : (token ?? this.token),
  );

  Map<String, dynamic> toJson() => {
    if (clientId.trim().isNotEmpty) 'clientId': clientId.trim(),
    if (clientSecret.trim().isNotEmpty) 'clientSecret': clientSecret.trim(),
    if (token != null) 'token': token!.toJson(),
  };

  static GoogleDirectCredentials fromJson(Object? raw) {
    if (raw is! Map) return const GoogleDirectCredentials();
    return GoogleDirectCredentials(
      clientId: '${raw['clientId'] ?? ''}'.trim(),
      clientSecret: '${raw['clientSecret'] ?? ''}'.trim(),
      token: GoogleOAuthToken.fromJson(raw['token']),
    );
  }

  @override
  String toString() =>
      'GoogleDirectCredentials(hasClientId: ${clientId.isNotEmpty}, '
      'usable: $isUsable, email: $accountEmail)';
}

class WebDavDirectCredentials {
  const WebDavDirectCredentials({
    this.baseUrl = '',
    this.username = '',
    this.password = '',
  });

  final String baseUrl;
  final String username;
  final String password;

  bool get isUsable => baseUrl.trim().isNotEmpty;

  WebDavDirectCredentials copyWith({
    String? baseUrl,
    String? username,
    String? password,
  }) => WebDavDirectCredentials(
    baseUrl: baseUrl ?? this.baseUrl,
    username: username ?? this.username,
    password: password ?? this.password,
  );

  Map<String, dynamic> toJson() => {
    if (baseUrl.trim().isNotEmpty) 'baseUrl': baseUrl.trim(),
    if (username.trim().isNotEmpty) 'username': username.trim(),
    if (password.trim().isNotEmpty) 'password': password.trim(),
  };

  static WebDavDirectCredentials fromJson(Object? raw) {
    if (raw is! Map) return const WebDavDirectCredentials();
    return WebDavDirectCredentials(
      baseUrl: '${raw['baseUrl'] ?? ''}'.trim(),
      username: '${raw['username'] ?? ''}'.trim(),
      password: '${raw['password'] ?? ''}'.trim(),
    );
  }

  @override
  String toString() =>
      'WebDavDirectCredentials(baseUrl: $baseUrl, username: $username)';
}

class DirectCloudCredentialsBundle {
  const DirectCloudCredentialsBundle({
    this.quark = const QuarkDirectCredentials(),
    this.aliyun = const AliyunDirectCredentials(),
    this.google = const GoogleDirectCredentials(),
    this.webdav = const WebDavDirectCredentials(),
  });

  final QuarkDirectCredentials quark;
  final AliyunDirectCredentials aliyun;
  final GoogleDirectCredentials google;
  final WebDavDirectCredentials webdav;

  DirectCloudCredentialsBundle copyWith({
    QuarkDirectCredentials? quark,
    AliyunDirectCredentials? aliyun,
    GoogleDirectCredentials? google,
    WebDavDirectCredentials? webdav,
  }) => DirectCloudCredentialsBundle(
    quark: quark ?? this.quark,
    aliyun: aliyun ?? this.aliyun,
    google: google ?? this.google,
    webdav: webdav ?? this.webdav,
  );

  Map<String, dynamic> toJson() => {
    'version': 1,
    'quark': quark.toJson(),
    'aliyun': aliyun.toJson(),
    'google': google.toJson(),
    'webdav': webdav.toJson(),
  };

  static DirectCloudCredentialsBundle fromJson(Object? raw) {
    if (raw is! Map) return const DirectCloudCredentialsBundle();
    return DirectCloudCredentialsBundle(
      quark: QuarkDirectCredentials.fromJson(raw['quark']),
      aliyun: AliyunDirectCredentials.fromJson(raw['aliyun']),
      google: GoogleDirectCredentials.fromJson(raw['google']),
      webdav: WebDavDirectCredentials.fromJson(raw['webdav']),
    );
  }
}

/// Encrypted app-private store for standalone cloud drive credentials
/// (Windows DPAPI + app-private support directory on Android).
///
/// Never writes any secret into `app.json` or into the synced note vault.
class DirectCredentialsStore {
  DirectCredentialsStore({
    this.supportDirProvider,
    this.useDpapiOverride,
  });

  static const String _dpapiMagic = 'PNDC01';
  static const String _plainMagic = 'PNDM01';
  static const String shareCodePrefix = 'PNCLOUD1:';

  final Future<Directory> Function()? supportDirProvider;
  final bool? useDpapiOverride;

  DirectCloudCredentialsBundle? _cached;
  Future<void> _writeTail = Future<void>.value();

  bool get _shouldUseDpapi => useDpapiOverride ?? Platform.isWindows;

  Future<File> _credFile() async {
    final base = supportDirProvider != null
        ? await supportDirProvider!()
        : await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'purenote_direct_cloud'));
    await dir.create(recursive: true);
    return File(p.join(dir.path, 'credentials.dat'));
  }

  Future<DirectCloudCredentialsBundle> load({bool forceReload = false}) async {
    if (!forceReload && _cached != null) return _cached!;
    if (supportDirProvider == null &&
        Platform.environment.containsKey('FLUTTER_TEST')) {
      _cached = const DirectCloudCredentialsBundle();
      return _cached!;
    }
    try {
      final file = await _credFile();
      if (!await file.exists()) {
        _cached = const DirectCloudCredentialsBundle();
        return _cached!;
      }
      final raw = await file.readAsBytes();
      if (raw.length <= 6) {
        _cached = const DirectCloudCredentialsBundle();
        return _cached!;
      }
      final header = utf8.decode(raw.sublist(0, 6), allowMalformed: true);
      final body = Uint8List.sublistView(raw, 6);
      Uint8List plain;
      if (header == _dpapiMagic) {
        plain = Uint8List.fromList(unprotectData(body));
      } else if (header == _plainMagic) {
        plain = body;
      } else {
        _cached = const DirectCloudCredentialsBundle();
        return _cached!;
      }
      final decoded = jsonDecode(utf8.decode(plain));
      _cached = DirectCloudCredentialsBundle.fromJson(decoded);
      return _cached!;
    } catch (_) {
      _cached = const DirectCloudCredentialsBundle();
      return _cached!;
    }
  }

  Future<void> save(DirectCloudCredentialsBundle bundle) {
    _cached = bundle;
    final encoded = utf8.encode(jsonEncode(bundle.toJson()));
    final next = _writeTail.then((_) async {
      final file = await _credFile();
      await file.parent.create(recursive: true);
      Uint8List outBytes;
      if (_shouldUseDpapi) {
        try {
          final protected = protectData(encoded);
          outBytes = Uint8List.fromList([
            ...utf8.encode(_dpapiMagic),
            ...protected,
          ]);
        } catch (_) {
          outBytes = Uint8List.fromList([
            ...utf8.encode(_plainMagic),
            ...encoded,
          ]);
        }
      } else {
        outBytes = Uint8List.fromList([
          ...utf8.encode(_plainMagic),
          ...encoded,
        ]);
      }
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(outBytes, flush: true);
      await tmp.rename(file.path);
    });
    _writeTail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<void> updateQuark(QuarkDirectCredentials next) async {
    final cur = await load();
    await save(cur.copyWith(quark: next));
  }

  Future<void> updateAliyun(AliyunDirectCredentials next) async {
    final cur = await load();
    await save(cur.copyWith(aliyun: next));
  }

  Future<void> updateGoogle(GoogleDirectCredentials next) async {
    final cur = await load();
    await save(cur.copyWith(google: next));
  }

  Future<void> updateWebDav(WebDavDirectCredentials next) async {
    final cur = await load();
    await save(cur.copyWith(webdav: next));
  }

  /// Exports a portable cross-device share code (`PNCLOUD1:<base64url>`) so a
  /// user who signed into Google Drive / Quark / Aliyun / WebDAV on Desktop can
  /// bind their phone in one paste without re-entering Client IDs or tokens.
  static String exportShareCode({
    required PureNoteSyncMode mode,
    required DirectCloudCredentialsBundle bundle,
  }) {
    final Map<String, dynamic> data;
    switch (mode) {
      case PureNoteSyncMode.quark:
        if (!bundle.quark.isUsable) {
          throw StateError('夸克网盘尚未登录，无法生成跨端绑定码');
        }
        data = bundle.quark.toJson();
      case PureNoteSyncMode.aliyun:
        if (!bundle.aliyun.isUsable) {
          throw StateError('阿里云盘尚未配置有效令牌，无法生成跨端绑定码');
        }
        data = bundle.aliyun.toJson();
      case PureNoteSyncMode.googleDrive:
        if (!bundle.google.isUsable) {
          throw StateError('Google Drive 尚未完成授权，无法生成跨端绑定码');
        }
        data = bundle.google.toJson();
      case PureNoteSyncMode.webdav:
        if (!bundle.webdav.isUsable) {
          throw StateError('WebDAV 尚未配置连接信息，无法生成跨端绑定码');
        }
        data = bundle.webdav.toJson();
      case PureNoteSyncMode.pureCloud:
        throw StateError('PureCloud 中枢模式请直接使用 cgbridge:// 连接码');
    }
    final payload = {
      'v': 1,
      'mode': mode.storageValue,
      'data': data,
    };
    final b64 = base64UrlEncode(utf8.encode(jsonEncode(payload)));
    return '$shareCodePrefix$b64';
  }

  /// Parses a `PNCLOUD1:<base64url>` share code and merges it into [current].
  static ({
    PureNoteSyncMode mode,
    DirectCloudCredentialsBundle updatedBundle,
  }) importShareCode(
    String rawCode, {
    required DirectCloudCredentialsBundle current,
  }) {
    final trimmed = rawCode.trim();
    if (!trimmed.startsWith(shareCodePrefix)) {
      throw const FormatException('绑定码格式无效，请粘贴以 PNCLOUD1: 开头的跨端直连绑定码');
    }
    final body = trimmed.substring(shareCodePrefix.length).trim();
    if (body.isEmpty) {
      throw const FormatException('绑定码内容为空');
    }
    Map<String, dynamic> map;
    try {
      final normalized = base64Url.normalize(body);
      final decoded = jsonDecode(utf8.decode(base64Url.decode(normalized)));
      if (decoded is! Map) {
        throw const FormatException('绑定码结构异常');
      }
      map = Map<String, dynamic>.from(decoded);
    } catch (_) {
      throw const FormatException('绑定码解析失败，请确认复制完整');
    }
    final mode = PureNoteSyncMode.fromStorage('${map['mode'] ?? ''}');
    final data = map['data'];
    switch (mode) {
      case PureNoteSyncMode.quark:
        final creds = QuarkDirectCredentials.fromJson(data);
        if (!creds.isUsable) throw const FormatException('夸克网盘绑定码缺少有效凭证');
        return (mode: mode, updatedBundle: current.copyWith(quark: creds));
      case PureNoteSyncMode.aliyun:
        final creds = AliyunDirectCredentials.fromJson(data);
        if (!creds.isUsable) throw const FormatException('阿里云盘绑定码缺少有效令牌');
        return (mode: mode, updatedBundle: current.copyWith(aliyun: creds));
      case PureNoteSyncMode.googleDrive:
        final creds = GoogleDirectCredentials.fromJson(data);
        if (!creds.isUsable) {
          throw const FormatException('Google Drive 绑定码缺少有效授权令牌');
        }
        return (mode: mode, updatedBundle: current.copyWith(google: creds));
      case PureNoteSyncMode.webdav:
        final creds = WebDavDirectCredentials.fromJson(data);
        if (!creds.isUsable) throw const FormatException('WebDAV 绑定码缺少服务器地址');
        return (mode: mode, updatedBundle: current.copyWith(webdav: creds));
      case PureNoteSyncMode.pureCloud:
        throw const FormatException('请使用 cgbridge:// 配对入口导入 PureCloud 连接码');
    }
  }
}
