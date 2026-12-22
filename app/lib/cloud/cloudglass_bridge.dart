import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../sync/tsnet_service.dart';

/// Default Pure Series Google Drive folder for PureNote real-time bidirectional sync.
const String defaultPureNoteSyncRoot = '/gdrive/Pure Series/PureNote';

/// Previous space-less default path automatically migrated to [defaultPureNoteSyncRoot].
const String legacyPureNoteSyncRoot = '/gdrive/PureSeries/PureNote';

/// Preset mount roots offered in Settings for PureCloud hub synchronization.
const List<String> presetPureCloudNoteRoots = <String>[
  '/gdrive/Pure Series/PureNote',
  '/quark/Pure Series/PureNote',
  '/aliyun/Pure Series/PureNote',
];

/// Client adapter for PureCloud `:5245` (`CompanionBridge` `/v1/*`,
/// `companion_bridge.json`, and `cgbridge://connect?...` URI), with automatic
/// LAN fast-lane + embedded userspace Tailscale (`tsnet`) dual-channel routing
/// and fallback compatibility for raw OpenList (`5244`) endpoints.
class CloudGlassBridgeConfig {
  const CloudGlassBridgeConfig({
    required this.baseUrl,
    this.token = '',
    this.vaultSyncRoot = '',
    this.mediaLibraryRoot = '',
    this.openlistUrl = '',
    this.localFallbackUrl = '',
    this.lanEndpoint = '',
    this.tsEndpoint = '',
    this.wakeupScheme = 'cloudglass://bridge/start',
    this.useCompanionV1 = false,
    this.explicitCustomRoot = false,
  });

  final String baseUrl;
  final String token;
  final String vaultSyncRoot;
  final String mediaLibraryRoot;
  final String openlistUrl;
  final String localFallbackUrl;
  final String lanEndpoint;
  final String tsEndpoint;
  final String wakeupScheme;
  final bool useCompanionV1;
  final bool explicitCustomRoot;

  String get localEndpoint => localFallbackUrl;

  bool get usable =>
      baseUrl.trim().isNotEmpty ||
      lanEndpoint.trim().isNotEmpty ||
      tsEndpoint.trim().isNotEmpty ||
      localFallbackUrl.trim().isNotEmpty;

  /// Effective vault sync root, defaulting to `/gdrive/Pure Series/PureNote`.
  String get effectiveVaultSyncRoot {
    if (vaultSyncRoot.trim().isNotEmpty) {
      return CloudGlassBridgeClient.migrateLegacyPureSeriesPath(
        CloudGlassBridgeClient.normalizeCloudPath(vaultSyncRoot),
      );
    }
    return defaultPureNoteSyncRoot;
  }

  /// True when targeting the PureCloud / CloudGlass Companion Bridge (`/v1/*`).
  bool get isV1Bridge =>
      useCompanionV1 ||
      token.startsWith('cgb_') ||
      baseUrl.endsWith(':5245') ||
      lanEndpoint.endsWith(':5245') ||
      tsEndpoint.endsWith(':5245') ||
      localFallbackUrl.endsWith(':5245');

  /// Default sandboxed directory to open in the picker without hitting `/` 403.
  String get defaultBrowseRoot {
    if (mediaLibraryRoot.trim().isNotEmpty) {
      return CloudGlassBridgeClient.normalizeCloudPath(mediaLibraryRoot);
    }
    if (vaultSyncRoot.trim().isNotEmpty) {
      return CloudGlassBridgeClient.normalizeCloudPath(vaultSyncRoot);
    }
    return isV1Bridge ? defaultPureNoteSyncRoot : '/';
  }

  CloudGlassBridgeConfig copyWith({
    String? baseUrl,
    String? token,
    String? vaultSyncRoot,
    String? mediaLibraryRoot,
    String? openlistUrl,
    String? localFallbackUrl,
    String? lanEndpoint,
    String? tsEndpoint,
    String? wakeupScheme,
    bool? useCompanionV1,
    bool? explicitCustomRoot,
  }) => CloudGlassBridgeConfig(
    baseUrl: baseUrl ?? this.baseUrl,
    token: token ?? this.token,
    vaultSyncRoot: vaultSyncRoot ?? this.vaultSyncRoot,
    mediaLibraryRoot: mediaLibraryRoot ?? this.mediaLibraryRoot,
    openlistUrl: openlistUrl ?? this.openlistUrl,
    localFallbackUrl: localFallbackUrl ?? this.localFallbackUrl,
    lanEndpoint: lanEndpoint ?? this.lanEndpoint,
    tsEndpoint: tsEndpoint ?? this.tsEndpoint,
    wakeupScheme: wakeupScheme ?? this.wakeupScheme,
    useCompanionV1: useCompanionV1 ?? this.useCompanionV1,
    explicitCustomRoot: explicitCustomRoot ?? this.explicitCustomRoot,
  );

  Map<String, dynamic> toJson() => {
    'baseUrl': baseUrl,
    if (token.isNotEmpty) 'token': token,
    if (vaultSyncRoot.isNotEmpty) ...{
      'purenote_root': vaultSyncRoot,
      'notes_root': vaultSyncRoot,
    },
    if (mediaLibraryRoot.isNotEmpty) 'media_root': mediaLibraryRoot,
    if (openlistUrl.isNotEmpty) 'openlist_url': openlistUrl,
    if (localFallbackUrl.isNotEmpty) 'local_endpoint': localFallbackUrl,
    if (lanEndpoint.isNotEmpty) 'lan_endpoint': lanEndpoint,
    if (tsEndpoint.isNotEmpty) 'ts_endpoint': tsEndpoint,
    if (wakeupScheme.isNotEmpty) 'wakeup': wakeupScheme,
    'useCompanionV1': isV1Bridge,
    if (explicitCustomRoot) 'explicit_custom_root': true,
  };

  /// Parses both PureCloud `companion_bridge.json` (`active_port`/`port`,
  /// `bridge_token`, `purenote_root`/`notes_root`) and PureNote's saved pairing JSON.
  static CloudGlassBridgeConfig? fromJson(
    Object? raw, {
    bool defaultPureSeriesRootWhenMissing = false,
  }) {
    if (raw is! Map) return null;
    if (raw['enabled'] == false) return null;

    String pickStr(List<String> keys, [String fallback = '']) {
      for (final k in keys) {
        final v = raw[k];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
      return fallback;
    }

    // Prefer `active_port` when PureCloud bound to a live fallback port, else `port`.
    final portVal = raw['active_port'] ?? raw['port'];
    final resolvedPort =
        (portVal is num && portVal.toInt() >= 1024) ? portVal.toInt() : null;

    String resolvedUrl = pickStr([
      'baseUrl',
      'endpoint',
      'local_endpoint',
      'lan_endpoint',
      'ts_endpoint',
      'openlist_base_url',
      'url',
    ]);
    if (resolvedUrl.isEmpty && resolvedPort != null) {
      resolvedUrl = 'http://127.0.0.1:$resolvedPort';
    }
    if (resolvedUrl.isEmpty) return null;

    final tok = pickStr(['bridge_token', 'token']);
    var purenoteRoot = pickStr([
      'purenote_root',
      'purenoteRoot',
      'notes_root',
      'vaultSyncRoot',
      'vault_sync_root',
    ]);
    if (purenoteRoot.isEmpty) {
      final syncRoot = pickStr(['sync_root', 'syncRoot']);
      if (syncRoot.isNotEmpty) {
        purenoteRoot =
            '${CloudGlassBridgeClient.normalizeCloudPath(syncRoot)}/PureNote';
      } else if (defaultPureSeriesRootWhenMissing) {
        purenoteRoot = defaultPureNoteSyncRoot;
      }
    }

    final mediaRoot = pickStr([
      'media_root',
      'mediaLibraryRoot',
      'media_library_root',
    ]);
    final openlist = pickStr(['openlist_url', 'openlist']);

    var lanEp = pickStr(['lan_endpoint', 'lanEndpoint']);
    if (lanEp.isEmpty && resolvedPort != null) {
      final lanIp = pickStr(['lan_ip', 'lanIp']);
      if (lanIp.isNotEmpty) {
        lanEp = 'http://$lanIp:$resolvedPort';
      }
    }

    var tsEp = pickStr(['ts_endpoint', 'tsEndpoint', 'tailscale_endpoint']);
    if (tsEp.isEmpty && resolvedPort != null) {
      final tsIp = pickStr(['tailscale_ip', 'tailscaleIp']);
      if (tsIp.isNotEmpty) {
        tsEp = 'http://$tsIp:$resolvedPort';
      }
    }

    var localFb = pickStr(['local_endpoint', 'localFallbackUrl']);
    if (localFb.isEmpty && resolvedPort != null) {
      localFb = 'http://127.0.0.1:$resolvedPort';
    }

    final wakeup = pickStr(
      ['wakeup', 'wakeup_scheme'],
      'cloudglass://bridge/start',
    );
    final isV1 =
        raw['useCompanionV1'] == true ||
        tok.startsWith('cgb_') ||
        raw.containsKey('bridge_token') ||
        raw.containsKey('purenote_root') ||
        raw.containsKey('notes_root') ||
        raw.containsKey('media_root') ||
        raw.containsKey('sync_root');
    final explicitCustom =
        raw['explicit_custom_root'] == true ||
        (!raw.containsKey('bridge_token') &&
            purenoteRoot.isNotEmpty &&
            raw.containsKey('purenote_root'));

    return CloudGlassBridgeConfig(
      baseUrl: _stripTrailingSlash(resolvedUrl),
      token: tok,
      vaultSyncRoot: purenoteRoot.isNotEmpty
          ? CloudGlassBridgeClient.migrateLegacyPureSeriesPath(
              CloudGlassBridgeClient.normalizeCloudPath(purenoteRoot),
            )
          : '',
      mediaLibraryRoot: mediaRoot,
      openlistUrl: _stripTrailingSlash(openlist),
      localFallbackUrl: _stripTrailingSlash(localFb),
      lanEndpoint: _stripTrailingSlash(lanEp),
      tsEndpoint: _stripTrailingSlash(tsEp),
      wakeupScheme: wakeup,
      useCompanionV1: isV1,
      explicitCustomRoot: explicitCustom,
    );
  }

  /// Parses:
  /// 1. PureCloud unified `cgbridge://connect?endpoint=...&token=cgb_...&lan_endpoint=...&ts_endpoint=...&local_endpoint=...&purenote_root=...&notes_root=...`
  /// 2. Legacy `cgbridge://pair?openlist=...&token=...&vault=...&media=...`
  /// 3. JSON object (`companion_bridge.json` content)
  /// 4. Bare HTTP URL (`http://127.0.0.1:5245` or `http://127.0.0.1:5244`)
  static CloudGlassBridgeConfig? parsePairingString(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('{')) {
      try {
        return fromJson(
          jsonDecode(trimmed),
          defaultPureSeriesRootWhenMissing: true,
        );
      } catch (_) {
        return null;
      }
    }
    if (trimmed.startsWith('cgbridge://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri == null) return null;
      final q = uri.queryParameters;
      final endpointParam = (q['endpoint'] ?? '').trim();
      final lanEndpointParam = (q['lan_endpoint'] ?? '').trim();
      final tsEndpointParam = (q['ts_endpoint'] ?? '').trim();
      final localEndpointParam = (q['local_endpoint'] ?? '').trim();
      final openlistParam = (q['openlist'] ?? '').trim();
      final tok = (q['token'] ?? '').trim();

      final rawPureNoteRoot = (q['purenote_root'] ?? '').trim();
      final rawNotesRoot = (q['notes_root'] ?? q['vault'] ?? '').trim();
      final rawSyncRoot = (q['sync_root'] ?? '').trim();
      String resolvedNotesRoot;
      bool explicitPureNote = false;
      if (rawPureNoteRoot.isNotEmpty) {
        resolvedNotesRoot = CloudGlassBridgeClient.migrateLegacyPureSeriesPath(
          CloudGlassBridgeClient.normalizeCloudPath(rawPureNoteRoot),
        );
        explicitPureNote = true;
      } else if (rawNotesRoot.isNotEmpty) {
        resolvedNotesRoot = CloudGlassBridgeClient.migrateLegacyPureSeriesPath(
          CloudGlassBridgeClient.normalizeCloudPath(rawNotesRoot),
        );
        explicitPureNote = true;
      } else if (rawSyncRoot.isNotEmpty) {
        resolvedNotesRoot = CloudGlassBridgeClient.migrateLegacyPureSeriesPath(
          '${CloudGlassBridgeClient.normalizeCloudPath(rawSyncRoot)}/PureNote',
        );
        explicitPureNote = true;
      } else {
        resolvedNotesRoot = defaultPureNoteSyncRoot;
      }

      final mediaRoot = (q['media_root'] ?? q['media'] ?? '').trim();
      final wakeup = (q['wakeup'] ?? 'cloudglass://bridge/start').trim();

      String primaryUrl;
      bool isV1;
      if (endpointParam.isNotEmpty) {
        primaryUrl = endpointParam;
        isV1 = true;
      } else if (lanEndpointParam.isNotEmpty) {
        primaryUrl = lanEndpointParam;
        isV1 = true;
      } else if (tsEndpointParam.isNotEmpty) {
        primaryUrl = tsEndpointParam;
        isV1 = true;
      } else if (localEndpointParam.isNotEmpty) {
        primaryUrl = localEndpointParam;
        isV1 = true;
      } else if (openlistParam.isNotEmpty) {
        primaryUrl = openlistParam;
        isV1 = tok.startsWith('cgb_');
      } else {
        final host =
            (uri.host.isEmpty || uri.host == 'connect' || uri.host == 'pair')
            ? '127.0.0.1'
            : uri.host;
        final port =
            uri.hasPort ? uri.port : (tok.startsWith('cgb_') ? 5245 : 5244);
        primaryUrl = 'http://$host:$port';
        isV1 = port == 5245 || tok.startsWith('cgb_');
      }

      return CloudGlassBridgeConfig(
        baseUrl: _stripTrailingSlash(primaryUrl),
        token: tok,
        vaultSyncRoot: resolvedNotesRoot,
        mediaLibraryRoot: mediaRoot,
        openlistUrl: _stripTrailingSlash(openlistParam),
        localFallbackUrl: _stripTrailingSlash(localEndpointParam),
        lanEndpoint: _stripTrailingSlash(lanEndpointParam),
        tsEndpoint: _stripTrailingSlash(tsEndpointParam),
        wakeupScheme: wakeup,
        useCompanionV1: isV1,
        explicitCustomRoot: explicitPureNote,
      );
    }
    final uri = Uri.tryParse(trimmed);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      final isV1 = uri.hasPort && uri.port == 5245;
      return CloudGlassBridgeConfig(
        baseUrl: _stripTrailingSlash(trimmed),
        vaultSyncRoot: isV1 ? defaultPureNoteSyncRoot : '',
        useCompanionV1: isV1,
      );
    }
    return null;
  }

  static String _stripTrailingSlash(String s) =>
      s.trim().replaceAll(RegExp(r'/+$'), '');
}

class CloudGlassEntry {
  const CloudGlassEntry({
    required this.name,
    required this.fullPath,
    required this.size,
    required this.isDir,
    required this.modified,
    this.modifiedMs,
    this.sign = '',
    this.streamUrl = '',
    this.bridgeStreamUrl = '',
  });

  final String name;
  final String fullPath;
  final int size;
  final bool isDir;
  final String modified;
  final int? modifiedMs;
  final String sign;
  final String streamUrl;
  final String bridgeStreamUrl;
}

class CloudGlassMountedDrive {
  const CloudGlassMountedDrive({
    required this.mountPath,
    required this.driver,
    required this.kind,
    required this.remark,
    required this.status,
    required this.disabled,
    required this.online,
    this.authExpired = false,
    this.statusMessage = '',
  });

  final String mountPath;
  final String driver;
  final String kind;
  final String remark;
  final String status;
  final bool disabled;
  final bool online;
  final bool authExpired;
  final String statusMessage;

  String get noteRoot => '${CloudGlassBridgeClient.normalizeCloudPath(mountPath)}/Pure Series/PureNote';

  String get displayName {
    if (remark.trim().isNotEmpty) return remark.trim();
    if (driver.trim().isNotEmpty) return driver.trim();
    if (kind.trim().isNotEmpty) return kind.trim();
    return mountPath;
  }

  String cleanDetailSuffix({required bool zh}) {
    final cleanMsg =
        (statusMessage == '已连接' || statusMessage == '已暂停')
            ? ''
            : statusMessage.trim();
    final rawDetail = cleanMsg.isNotEmpty
        ? cleanMsg
        : (status.toLowerCase() != 'work' ? status.trim() : '');
    if (rawDetail.isEmpty) return '';
    return zh ? '：$rawDetail' : ': $rawDetail';
  }

  factory CloudGlassMountedDrive.fromJson(Map<String, dynamic> json) {
    final rawMp = '${json['mount_path'] ?? json['mountPath'] ?? ''}'.trim();
    final mp = rawMp.isEmpty
        ? ''
        : CloudGlassBridgeClient.normalizeCloudPath(rawMp);
    final status = '${json['status'] ?? ''}'.trim();
    final disabled = json['disabled'] == true;
    final authExpired = json['auth_expired'] == true;
    final online = !disabled &&
        !authExpired &&
        (status.isEmpty ? (json['online'] != false) : status.toLowerCase() == 'work');
    final msg = '${json['status_message'] ?? json['statusMessage'] ?? ''}'.trim();
    return CloudGlassMountedDrive(
      mountPath: mp,
      driver: '${json['driver'] ?? ''}'.trim(),
      kind: '${json['kind'] ?? ''}'.trim().toLowerCase(),
      remark: '${json['remark'] ?? ''}'.trim(),
      status: status,
      disabled: disabled,
      online: online,
      authExpired: authExpired,
      statusMessage: msg,
    );
  }
}

class CloudGlassAuthWarning {
  const CloudGlassAuthWarning({
    required this.mountPath,
    required this.kind,
    required this.authExpired,
    required this.message,
    this.remark = '',
  });

  final String mountPath;
  final String kind;
  final String remark;
  final bool authExpired;
  final String message;

  bool matchesSyncRoot(String syncRoot) {
    final normRoot =
        CloudGlassBridgeClient.normalizeCloudPath(syncRoot).toLowerCase();
    if (normRoot == '/') return false;
    final segs = normRoot.split('/').where((s) => s.isNotEmpty).toList();
    final rootMount = segs.isNotEmpty ? '/${segs.first}' : '';
    final mp = mountPath.toLowerCase();
    if (mp.isNotEmpty && mp != '/') {
      return normRoot == mp ||
          normRoot.startsWith('$mp/') ||
          mp == rootMount;
    }
    if (kind.isNotEmpty && rootMount.isNotEmpty) {
      return '/$kind' == rootMount;
    }
    // Plain legacy string warning without structured mount/kind applies globally.
    return mp.isEmpty && kind.isEmpty && message.trim().isNotEmpty;
  }

  String toReadableMessage({required bool zh}) {
    final cleanMsg = message.trim().isNotEmpty
        ? message.trim()
        : (zh
              ? (authExpired ? '登录凭证已失效或过期，请重新扫码或更新令牌' : '挂载状态异常')
              : (authExpired ? 'Authentication expired' : 'Drive unavailable'));
    if (mountPath.isEmpty && kind.isEmpty) {
      return cleanMsg;
    }
    final label = remark.isNotEmpty
        ? '「$remark」($mountPath)'
        : (mountPath.isNotEmpty ? mountPath : kind);
    return zh
        ? 'PureCloud 挂载网盘 $label：$cleanMsg'
        : 'PureCloud drive $label: $cleanMsg';
  }
}

class CloudGlassStatus {
  const CloudGlassStatus({
    required this.reachable,
    required this.baseUrl,
    this.isCompanionV1 = false,
    this.notesRoot = '',
    this.purenoteRoot = '',
    this.mediaRoot = '',
    this.googleDriveReachable = true,
    this.purenoteRevision = 0,
    this.activeChannel = 'direct',
    this.standbyDrives = const [],
    this.mountedDrives = const [],
    this.authWarnings = const [],
    this.message = '',
    this.peerHostname = '',
  });

  final bool reachable;
  final String baseUrl;
  final bool isCompanionV1;
  final String notesRoot;
  final String purenoteRoot;
  final String mediaRoot;
  final bool googleDriveReachable;
  final int purenoteRevision;

  /// `'local'` | `'lan'` | `'tailscale'` | `'direct'`
  final String activeChannel;
  final List<String> standbyDrives;
  final List<CloudGlassMountedDrive> mountedDrives;
  final List<CloudGlassAuthWarning> authWarnings;
  final String message;
  final String peerHostname;

  String get effectiveNotesRoot => purenoteRoot.isNotEmpty
      ? purenoteRoot
      : (notesRoot.isNotEmpty ? notesRoot : defaultPureNoteSyncRoot);

  CloudGlassMountedDrive? findDriveForRoot(String syncRoot) {
    final normRoot =
        CloudGlassBridgeClient.normalizeCloudPath(syncRoot).toLowerCase();
    if (normRoot == '/' || mountedDrives.isEmpty) return null;
    final segs = normRoot.split('/').where((s) => s.isNotEmpty).toList();
    final rootMount = segs.isNotEmpty ? '/${segs.first}' : '';

    CloudGlassMountedDrive? matched;
    var bestLen = -1;
    for (final d in mountedDrives) {
      final mp = d.mountPath.toLowerCase();
      if (mp.isNotEmpty && mp != '/') {
        if (normRoot == mp || normRoot.startsWith('$mp/')) {
          if (mp.length > bestLen) {
            matched = d;
            bestLen = mp.length;
          }
        }
      } else if (matched == null &&
          d.kind.isNotEmpty &&
          '/${d.kind}' == rootMount) {
        matched = d;
      }
    }
    return matched;
  }

  Iterable<CloudGlassMountedDrive> get noteDrives => mountedDrives.where(
    (drive) => drive.kind != 'computer' && drive.mountPath != '/' &&
        drive.mountPath.isNotEmpty && drive.online &&
        !evaluateStorageForRoot(drive.noteRoot).hasIssue,
  );

  static bool isGoogleDriveSyncRoot(
    String syncRoot, {
    CloudGlassMountedDrive? matchedDrive,
  }) {
    final normRoot =
        CloudGlassBridgeClient.normalizeCloudPath(syncRoot).toLowerCase();
    final segs = normRoot.split('/').where((s) => s.isNotEmpty).toList();
    final rootMount = segs.isNotEmpty ? '/${segs.first}' : '';
    if (matchedDrive != null) {
      final k = matchedDrive.kind.toLowerCase();
      final drv = matchedDrive.driver.toLowerCase();
      if (k.isNotEmpty) return k == 'gdrive';
      if (drv.isNotEmpty) return drv.contains('google');
    }
    return rootMount == '/gdrive' ||
        rootMount.startsWith('/gdrive_') ||
        rootMount.startsWith('/gdrive-') ||
        RegExp(r'^/gdrive\d').hasMatch(rootMount);
  }

  /// Evaluates health of the specific mount targeted by [syncRoot]:
  /// - Only reports desktop VPN needed when [syncRoot] actually targets Google Drive;
  /// - Surfaces explicit auth-expiration / offline / disabled reasons for the target mount;
  /// - Ignores unrelated drive warnings (e.g. `/aliyun` expired while syncing to `/quark`).
  ({bool hasIssue, bool needsVpn, bool authExpired, String message})
      evaluateStorageForRoot(String syncRoot, {bool zh = true}) {
    final targetRoot = syncRoot.trim().isNotEmpty
        ? syncRoot
        : effectiveNotesRoot;
    final normTarget =
        CloudGlassBridgeClient.normalizeCloudPath(targetRoot).toLowerCase();
    final targetSegs =
        normTarget.split('/').where((s) => s.isNotEmpty).toList();
    final targetMount = targetSegs.isNotEmpty ? '/${targetSegs.first}' : '';
    final standbySet = standbyDrives
        .map((s) => CloudGlassBridgeClient.normalizeCloudPath(s).toLowerCase())
        .toSet();
    final matchedDrive = findDriveForRoot(targetRoot);
    final inVpnStandby = standbySet.contains(targetMount) ||
        (matchedDrive != null &&
            matchedDrive.mountPath.isNotEmpty &&
            standbySet.contains(matchedDrive.mountPath.toLowerCase())) ||
        (matchedDrive != null &&
            matchedDrive.disabled &&
            matchedDrive.status.toLowerCase().contains('vpn'));
    final isGdrive =
        isGoogleDriveSyncRoot(targetRoot, matchedDrive: matchedDrive) ||
        inVpnStandby;

    if (matchedDrive == null && !inVpnStandby && mountedDrives.isNotEmpty &&
        normTarget == '$targetMount/pure series/purenote' &&
        !authWarnings.any((warning) => warning.matchesSyncRoot(targetRoot))) {
      return (
        hasIssue: true,
        needsVpn: false,
        authExpired: false,
        message: zh
            ? '电脑未挂载 $targetMount，请点“选择同步盘”重新指定位置。'
            : 'Drive $targetMount is missing. Select a mounted drive.',
      );
    }

    // A global connectivity probe can lag behind a recovered mount.
    // Explicit standby remains authoritative even if the drive list is stale.
    if (inVpnStandby ||
        (isGdrive && !googleDriveReachable && matchedDrive == null)) {
      return (
        hasIssue: true,
        needsVpn: true,
        authExpired: false,
        message: zh
            ? 'Google Drive 暂不可用。请检查电脑网络、是否已开启 VPN，或更换同步盘'
            : 'Google Drive unavailable. Check desktop connectivity or choose another drive.',
      );
    }

    if (matchedDrive != null) {
      if (matchedDrive.authExpired) {
        return (
          hasIssue: true,
          needsVpn: false,
          authExpired: true,
          message: zh
              ? 'PureCloud 挂载网盘「${matchedDrive.displayName}」(${matchedDrive.mountPath}) 登录已过期${matchedDrive.cleanDetailSuffix(zh: true)}，请在 PureCloud 中重新扫码或更新令牌'
              : 'PureCloud drive ${matchedDrive.displayName} (${matchedDrive.mountPath}) auth expired${matchedDrive.cleanDetailSuffix(zh: false)}.',
        );
      }
      if (matchedDrive.disabled) {
        return (
          hasIssue: true,
          needsVpn: false,
          authExpired: false,
          message: zh
              ? 'PureCloud 挂载网盘「${matchedDrive.displayName}」(${matchedDrive.mountPath}) 已暂停，请在 PureCloud 中启用'
              : 'PureCloud drive ${matchedDrive.displayName} (${matchedDrive.mountPath}) is disabled.',
        );
      }
      if (!matchedDrive.online) {
        return (
          hasIssue: true,
          needsVpn: false,
          authExpired: false,
          message: zh
              ? 'PureCloud 挂载网盘「${matchedDrive.displayName}」(${matchedDrive.mountPath}) 当前不可用${matchedDrive.cleanDetailSuffix(zh: true)}'
              : 'PureCloud drive ${matchedDrive.displayName} (${matchedDrive.mountPath}) is unavailable${matchedDrive.cleanDetailSuffix(zh: false)}.',
        );
      }
    }

    for (final w in authWarnings) {
      if (w.matchesSyncRoot(targetRoot)) {
        return (
          hasIssue: true,
          needsVpn: false,
          authExpired: w.authExpired,
          message: w.toReadableMessage(zh: zh),
        );
      }
    }

    return (
      hasIssue: false,
      needsVpn: false,
      authExpired: false,
      message: '',
    );
  }
}

class CloudGlassWatchResult {
  const CloudGlassWatchResult({
    required this.ok,
    required this.changed,
    required this.revision,
    this.updatedAtMs,
  });

  final bool ok;
  final bool changed;
  final int revision;
  final int? updatedAtMs;
}

class CloudGlassBridgeClient {
  CloudGlassBridgeClient({
    required this.config,
    HttpClient? httpClient,
    TsnetService? tsnetService,
    this.streamIdleTimeout = const Duration(seconds: 25),
  }) : _owned = httpClient == null,
       _tsnet = tsnetService ?? TsnetService.instance,
       _http = httpClient ?? _createDirectFriendlyHttpClient();

  CloudGlassBridgeConfig config;
  final HttpClient _http;
  final bool _owned;
  final TsnetService _tsnet;
  final Duration streamIdleTimeout;

  Future<String> _readResponseText(
    HttpClientResponse resp, {
    Duration? idleTimeout,
  }) async {
    final limit = idleTimeout ?? streamIdleTimeout;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in resp.timeout(
      limit,
      onTimeout: (sink) {
        sink.addError(
          TimeoutException('PureCloud response body stalled after ${limit.inMilliseconds}ms'),
        );
        sink.close();
      },
    )) {
      builder.add(chunk);
    }
    return utf8.decode(builder.takeBytes(), allowMalformed: true);
  }

  Future<Uint8List> _readResponseBytes(
    HttpClientResponse resp, {
    required int maxBytes,
    required String label,
    bool Function()? isCancelled,
    Duration? idleTimeout,
  }) async {
    final limit = idleTimeout ?? streamIdleTimeout;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in resp.timeout(
      limit,
      onTimeout: (sink) {
        sink.addError(
          TimeoutException('PureCloud stream stalled ($label) after ${limit.inMilliseconds}ms'),
        );
        sink.close();
      },
    )) {
      if (isCancelled?.call() == true) {
        throw const HttpException('Cancelled');
      }
      if (builder.length + chunk.length > maxBytes) {
        throw HttpException(
          'PureCloud file exceeds safety limit ($maxBytes B): $label',
        );
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  static HttpClient _createDirectFriendlyHttpClient() {
    final client = HttpClient()
      ..connectionTimeout = const Duration(milliseconds: 3500);
    // Bypass system proxy for loopback, LAN RFC1918, and Tailscale 100.64.0.0/10
    // so mobile/desktop VPN never hijacks local PureCloud `:5245` connections.
    client.findProxy = (uri) {
      if (_isDirectLocalOrTailscaleHost(uri.host)) {
        return 'DIRECT';
      }
      return HttpClient.findProxyFromEnvironment(uri);
    };
    return client;
  }

  static bool _isDirectLocalOrTailscaleHost(String host) {
    final h = host.trim().toLowerCase();
    if (h.isEmpty || h == 'localhost' || h == '127.0.0.1' || h == '::1') {
      return true;
    }
    if (h.endsWith('.local') || TsnetService.isTailscaleHost(h)) {
      return true;
    }
    final parts = h.split('.');
    if (parts.length == 4) {
      final a = int.tryParse(parts[0]);
      final b = int.tryParse(parts[1]);
      if (a == 10) return true;
      if (a == 127) return true;
      if (a == 192 && b == 168) return true;
      if (a == 172 && b != null && b >= 16 && b <= 31) return true;
    }
    return false;
  }

  static bool _isLoopbackHost(String rawUrl) {
    final h = (Uri.tryParse(rawUrl)?.host ?? '').toLowerCase();
    return h == '127.0.0.1' || h == 'localhost' || h == '::1';
  }

  static bool isLikelyTunVirtualHost(String rawHostOrUrl) {
    final trimmed = rawHostOrUrl.trim();
    if (trimmed.isEmpty) return false;
    final parsed = trimmed.contains('://') ? Uri.tryParse(trimmed) : null;
    final host = (parsed?.host ?? trimmed).trim().toLowerCase();
    final parts = host.split('.');
    if (parts.length != 4) return false;
    final a = int.tryParse(parts[0]);
    final b = int.tryParse(parts[1]);
    final c = int.tryParse(parts[2]);
    final d = int.tryParse(parts[3]);
    if (a == null || b == null || c == null || d == null) return false;
    // sing-box / Mihomo / Clash / v2rayN / Docker TUN 虚拟网段地址（如 172.19.0.1）
    if (a == 172 && b == 19 && c == 0 && d <= 2) return true;
    if (a == 172 && (b == 17 || b == 18) && c == 0 && d == 1) return true;
    if (a == 198 && (b == 18 || b == 19)) return true;
    return false;
  }

  static String formatReadableBridgeError(
    Object error, {
    bool zh = true,
  }) {
    final raw = '$error'
        .replaceFirst('Bad state: ', '')
        .replaceFirst('StateError: ', '')
        .replaceFirst('HttpException: ', '')
        .replaceFirst('FormatException: ', '')
        .replaceFirst('Invalid argument(s): ', '')
        .trim();
    final lower = raw.toLowerCase();
    if (error is TimeoutException ||
        lower.contains('timeoutexception') ||
        lower.contains('timed out')) {
      return zh
          ? '连接电脑端 PureCloud 超时，请确认电脑已打开 PureCloud 且两端已登录同一 Tailscale 账号'
          : 'Timed out connecting to PureCloud. Check that desktop PureCloud is running on the same Tailscale account.';
    }
    if (error is SocketException ||
        lower.contains('socketexception') ||
        lower.contains('connection refused') ||
        lower.contains('failed host lookup') ||
        lower.contains('network is unreachable') ||
        lower.contains('no route to host') ||
        lower.contains('errno = 111')) {
      if (lower.contains('172.19.0.1') ||
          lower.contains('172.18.0.1') ||
          lower.contains('172.17.0.1') ||
          lower.contains('198.18.')) {
        return zh
            ? '检测到电脑旧局域网代理虚拟网卡地址不可用，请先在第 1 步登录同一 Tailscale 账号自动重连 PureCloud'
            : 'Saved LAN address is a proxy TUN interface. Sign in to the same Tailscale account in Step 1 to reconnect automatically.';
      }
      return zh
          ? '暂时无法连上电脑端 PureCloud，请确认电脑端 PureCloud 正在运行且两端已登录同一 Tailscale 账号'
          : 'Cannot reach desktop PureCloud. Confirm desktop PureCloud is open and both devices use the same Tailscale account.';
    }
    return raw;
  }

  static bool _isLanHost(String rawUrl) {
    final h = (Uri.tryParse(rawUrl)?.host ?? '').toLowerCase();
    if (h.isEmpty ||
        _isLoopbackHost(rawUrl) ||
        TsnetService.isTailscaleHost(h) ||
        isLikelyTunVirtualHost(h)) {
      return false;
    }
    return _isDirectLocalOrTailscaleHost(h);
  }

  static String classifyChannel(String rawUrl) {
    final h = (Uri.tryParse(rawUrl)?.host ?? '').toLowerCase();
    if (h.isEmpty) return 'direct';
    if (TsnetService.isTailscaleHost(h)) return 'tailscale';
    if (_isLoopbackHost(rawUrl)) return 'local';
    if (_isLanHost(rawUrl)) return 'lan';
    return 'direct';
  }

  /// Resolves `config.baseUrl` (or a candidate endpoint) through the embedded
  /// userspace Tailscale (`tsnet`) loopback tunnel whenever the host targets a
  /// `100.x.y.z` or `*.ts.net` address, bypassing Android's single-VPN limit.
  String _effectiveBaseUrl([String? overrideUrl]) {
    final raw = (overrideUrl ?? config.baseUrl).trim();
    if (raw.isEmpty) return raw;
    return _tsnet.resolveEndpointUrl(raw);
  }

  void close() {
    if (_owned) _http.close(force: false);
  }

  static Future<File> _localPairingFile({Directory? supportDirOverride}) async {
    final dir = supportDirOverride ?? await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'cloudglass_bridge_pairing.json'));
  }

  /// Saves a user-provided `cgbridge://` pairing config in app-private storage
  /// (never inside the synced note vault or release installer).
  static Future<void> saveLocalPairing(
    CloudGlassBridgeConfig cfg, {
    Directory? supportDirOverride,
  }) async {
    final f = await _localPairingFile(supportDirOverride: supportDirOverride);
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(cfg.toJson()),
      flush: true,
    );
    await tmp.rename(f.path);
  }

  /// Reads persisted pairing config from `<supportDir>/cloudglass_bridge_pairing.json`.
  static Future<CloudGlassBridgeConfig?> loadLocalPairing({
    Directory? supportDirOverride,
  }) async {
    try {
      final saved = await _localPairingFile(
        supportDirOverride: supportDirOverride,
      );
      if (await saved.exists()) {
        final parsed = CloudGlassBridgeConfig.fromJson(
          jsonDecode(await saved.readAsString()),
          defaultPureSeriesRootWhenMissing: true,
        );
        if (parsed != null && parsed.usable) return parsed;
      }
    } catch (_) {}
    return null;
  }

  /// Loads live Windows PureCloud `companion_bridge.json` first when present,
  /// otherwise falls back to saved pairing config.
  static Future<CloudGlassBridgeConfig?> loadSavedOrAutoDiscover({
    Directory? supportDirOverride,
    List<String>? windowsCandidatesOverride,
  }) async {
    final saved = await loadLocalPairing(
      supportDirOverride: supportDirOverride,
    );
    if (Platform.isWindows) {
      final winLive = await autoDiscoverWindows(
        customCandidates: windowsCandidatesOverride,
      );
      if (winLive != null && winLive.usable) {
        // Preserve explicit custom root if user configured one locally.
        if (saved != null &&
            saved.explicitCustomRoot &&
            saved.vaultSyncRoot.isNotEmpty) {
          return winLive.copyWith(
            vaultSyncRoot: saved.vaultSyncRoot,
            explicitCustomRoot: true,
          );
        }
        return winLive;
      }
    }
    if (saved != null && saved.usable) return saved;
    return null;
  }

  static List<String> _defaultWindowsBridgeCandidates() {
    final candidates = <String>[
      r'F:\Pure series\PureCloud\Release\data\companion_bridge.json',
      r'F:\Pure series\Release\cloud\data\companion_bridge.json',
    ];
    try {
      final exeDir = File(Platform.resolvedExecutable).parent;
      final parent1 = exeDir.parent;
      final parent2 = parent1.parent;
      for (final base in [exeDir, parent1, parent2]) {
        candidates.add(
          p.join(
            base.path,
            'PureCloud',
            'Release',
            'data',
            'companion_bridge.json',
          ),
        );
        candidates.add(
          p.join(base.path, 'cloud', 'data', 'companion_bridge.json'),
        );
        candidates.add(
          p.join(
            base.path,
            'Release',
            'cloud',
            'data',
            'companion_bridge.json',
          ),
        );
      }
    } catch (_) {}
    final localAppData = Platform.environment['LOCALAPPDATA'];
    final appData = Platform.environment['APPDATA'];
    if (localAppData != null && localAppData.isNotEmpty) {
      candidates.add(
        p.join(localAppData, 'com.purecloud.app', 'companion_bridge.json'),
      );
      candidates.add(
        p.join(localAppData, 'PureCloud', 'companion_bridge.json'),
      );
      candidates.add(
        p.join(localAppData, 'com.cloudglass.app', 'companion_bridge.json'),
      );
    }
    if (appData != null && appData.isNotEmpty) {
      candidates.add(
        p.join(appData, 'com.purecloud.app', 'companion_bridge.json'),
      );
      candidates.add(p.join(appData, 'PureCloud', 'companion_bridge.json'));
      candidates.add(
        p.join(appData, 'com.cloudglass.app', 'companion_bridge.json'),
      );
    }
    candidates.add(r'F:\CloudGlass\Release\data\companion_bridge.json');
    return candidates;
  }

  static List<String> _defaultWindowsStandbyCandidates() => const [
    r'F:\Pure series\PureCloud\Release\data\gdrive_vpn_standby.json',
    r'F:\Pure series\Release\cloud\data\gdrive_vpn_standby.json',
    r'F:\CloudGlass\Release\data\gdrive_vpn_standby.json',
  ];

  /// Auto-discovers local PureCloud `companion_bridge.json` on Windows.
  static Future<CloudGlassBridgeConfig?> autoDiscoverWindows({
    List<String>? customCandidates,
  }) async {
    if (!Platform.isWindows && customCandidates == null) return null;
    // Never touch real host PureCloud config during automated `flutter test` runs
    // unless a test explicitly injects candidate paths.
    if (customCandidates == null &&
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return null;
    }
    final candidates = customCandidates ?? _defaultWindowsBridgeCandidates();
    final seen = <String>{};
    for (final path in candidates) {
      final norm = path.toLowerCase();
      if (!seen.add(norm)) continue;
      final bridgeFile = File(path);
      if (await bridgeFile.exists()) {
        try {
          final parsed = CloudGlassBridgeConfig.fromJson(
            jsonDecode(await bridgeFile.readAsString()),
            defaultPureSeriesRootWhenMissing: true,
          );
          if (parsed != null && parsed.usable) {
            // On the same Windows PC, always bind primary baseUrl to 127.0.0.1:<port>
            // when localFallbackUrl is present so local requests stay 0ms loopback.
            final preferredBase = parsed.localFallbackUrl.isNotEmpty
                ? parsed.localFallbackUrl
                : parsed.baseUrl;
            return parsed.copyWith(baseUrl: preferredBase);
          }
        } catch (_) {}
      }
    }
    if (customCandidates == null) {
      for (final standbyPath in _defaultWindowsStandbyCandidates()) {
        final standbyFile = File(standbyPath);
        if (await standbyFile.parent.exists()) {
          return const CloudGlassBridgeConfig(
            baseUrl: 'http://127.0.0.1:5245',
            vaultSyncRoot: defaultPureNoteSyncRoot,
            localFallbackUrl: 'http://127.0.0.1:5245',
            useCompanionV1: true,
          );
        }
      }
    }
    return null;
  }

  void _attachBridgeAuth(HttpClientRequest req) {
    if (config.token.isEmpty) return;
    if (config.isV1Bridge) {
      req.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${config.token}',
      );
      req.headers.set('X-Bridge-Token', config.token);
    } else {
      req.headers.set(HttpHeaders.authorizationHeader, config.token);
    }
  }

  Future<CloudGlassStatus?> _probeV1Health(
    String endpoint, {
    Duration timeout = const Duration(milliseconds: 2000),
    String? channelOverride,
    bool bypassProxy = false,
  }) async {
    HttpClient? fastLanClient;
    try {
      final effective = _effectiveBaseUrl(endpoint);
      final clientToUse = bypassProxy
          ? (fastLanClient = HttpClient()
              ..connectionTimeout = timeout
              ..findProxy = (_) => 'DIRECT')
          : _http;
      final req = await clientToUse
          .getUrl(Uri.parse('$effective/v1/health'))
          .timeout(timeout);
      if (config.token.isNotEmpty) {
        req.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${config.token}',
        );
        req.headers.set('X-Bridge-Token', config.token);
      }
      final resp = await req.close().timeout(timeout);
      final body = await _readResponseText(resp, idleTimeout: timeout);
      final channel = channelOverride ?? classifyChannel(endpoint);
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(body);
        if (decoded is Map && decoded['ok'] == true) {
          final engineStateRaw = '${decoded['engine_state'] ?? ''}'.trim();
          if (engineStateRaw.isNotEmpty &&
              engineStateRaw.toLowerCase() != 'running') {
            return CloudGlassStatus(
              reachable: false,
              baseUrl: endpoint,
              isCompanionV1: true,
              activeChannel: channel,
              message:
                  'PureCloud 已连接，但底层存储引擎尚未就绪（状态：$engineStateRaw）',
            );
          }
          final standby = <String>[];
          if (decoded['standby_drives'] is List) {
            for (final s in decoded['standby_drives'] as List) {
              if (s is String && s.trim().isNotEmpty) standby.add(s.trim());
            }
          }
          final gdriveReachable = decoded['google_drive_reachable'] is bool
              ? decoded['google_drive_reachable'] as bool
              : !standby.any((d) => d.toLowerCase().contains('gdrive'));

          var purenoteRev = 0;
          final revisions = decoded['revisions'];
          if (revisions is Map && revisions['purenote'] is num) {
            purenoteRev = (revisions['purenote'] as num).toInt();
          }

          String serverPureNoteRoot = '';
          String serverNotesRoot = '';
          String mediaRoot = config.mediaLibraryRoot;
          final bound = decoded['bound_roots'];
          if (bound is Map) {
            if (bound['purenote_root'] is String &&
                (bound['purenote_root'] as String).trim().isNotEmpty) {
              serverPureNoteRoot = migrateLegacyPureSeriesPath(
                normalizeCloudPath(bound['purenote_root'] as String),
              );
            }
            if (bound['notes_root'] is String &&
                (bound['notes_root'] as String).trim().isNotEmpty) {
              serverNotesRoot = migrateLegacyPureSeriesPath(
                normalizeCloudPath(bound['notes_root'] as String),
              );
            }
            if (bound['media_root'] is String &&
                (bound['media_root'] as String).trim().isNotEmpty) {
              mediaRoot = migrateLegacyPureSeriesPath(
                normalizeCloudPath(bound['media_root'] as String),
              );
            }
          }

          final clientNormalizedRoot = config.vaultSyncRoot.trim().isNotEmpty
              ? migrateLegacyPureSeriesPath(
                  normalizeCloudPath(config.vaultSyncRoot),
                )
              : '';
          String resolvedNotesRoot;
          if (config.explicitCustomRoot && clientNormalizedRoot.isNotEmpty) {
            resolvedNotesRoot = clientNormalizedRoot;
          } else if (clientNormalizedRoot == defaultPureNoteSyncRoot) {
            // If client explicitly targets `/gdrive/PureSeries/PureNote`, keep it
            // unless server explicitly provides a newer `bound_roots.purenote_root`.
            resolvedNotesRoot = serverPureNoteRoot.isNotEmpty
                ? serverPureNoteRoot
                : defaultPureNoteSyncRoot;
          } else if (serverPureNoteRoot.isNotEmpty) {
            resolvedNotesRoot = serverPureNoteRoot;
          } else if (serverNotesRoot.isNotEmpty) {
            resolvedNotesRoot = serverNotesRoot;
          } else if (clientNormalizedRoot.isNotEmpty) {
            resolvedNotesRoot = clientNormalizedRoot;
          } else {
            resolvedNotesRoot = defaultPureNoteSyncRoot;
          }

          final parsedDrives = <CloudGlassMountedDrive>[];
          if (decoded['drives'] is List) {
            for (final rawDrive in decoded['drives'] as List) {
              if (rawDrive is Map) {
                final info = CloudGlassMountedDrive.fromJson(
                  Map<String, dynamic>.from(rawDrive),
                );
                if (info.mountPath.isNotEmpty && info.mountPath != '/') {
                  parsedDrives.add(info);
                }
              }
            }
          }

          final parsedWarnings = <CloudGlassAuthWarning>[];
          if (decoded['auth_warnings'] is List) {
            for (final rawWarn in decoded['auth_warnings'] as List) {
              if (rawWarn is Map) {
                final m = Map<String, dynamic>.from(rawWarn);
                final rawMp =
                    '${m['mount_path'] ?? m['mountPath'] ?? ''}'.trim();
                final mp = rawMp.isEmpty ? '' : normalizeCloudPath(rawMp);
                final kind = '${m['kind'] ?? ''}'.trim().toLowerCase();
                var remark = '${m['remark'] ?? ''}'.trim();
                if (remark.isEmpty && mp.isNotEmpty) {
                  for (final d in parsedDrives) {
                    if (d.mountPath.toLowerCase() == mp.toLowerCase() &&
                        d.remark.isNotEmpty) {
                      remark = d.remark;
                      break;
                    }
                  }
                }
                parsedWarnings.add(
                  CloudGlassAuthWarning(
                    mountPath: mp,
                    kind: kind,
                    remark: remark,
                    authExpired: m['auth_expired'] == true,
                    message:
                        '${m['message'] ?? m['status_message'] ?? m['error'] ?? ''}'
                            .trim(),
                  ),
                );
              } else if (rawWarn != null) {
                final s = rawWarn.toString().trim();
                if (s.isNotEmpty) {
                  parsedWarnings.add(
                    CloudGlassAuthWarning(
                      mountPath: '',
                      kind: '',
                      authExpired: s.contains('过期') ||
                          s.contains('失效') ||
                          s.toLowerCase().contains('expired') ||
                          s.contains('401') ||
                          s.contains('403'),
                      message: s,
                    ),
                  );
                }
              }
            }
          }

          config = config.copyWith(
            baseUrl: endpoint,
            vaultSyncRoot: resolvedNotesRoot,
            mediaLibraryRoot: mediaRoot,
            useCompanionV1: true,
          );
          return CloudGlassStatus(
            reachable: true,
            baseUrl: endpoint,
            isCompanionV1: true,
            notesRoot: resolvedNotesRoot,
            purenoteRoot: resolvedNotesRoot,
            mediaRoot: mediaRoot,
            googleDriveReachable: gdriveReachable,
            purenoteRevision: purenoteRev,
            activeChannel: channel,
            standbyDrives: standby,
            mountedDrives: parsedDrives,
            authWarnings: parsedWarnings,
          );
        }
      }
      if (resp.statusCode == 401) {
        return CloudGlassStatus(
          reachable: false,
          baseUrl: endpoint,
          isCompanionV1: true,
          activeChannel: channel,
          message: '桥接令牌已失效 (HTTP 401)，请在电脑端 PureCloud 设置中复制最新连接码重新配对',
        );
      }
    } catch (_) {
    } finally {
      fastLanClient?.close(force: true);
    }
    return null;
  }

  /// Probes PureCloud Bridge with dual-channel smart routing:
  /// - Desktop Windows: `localEndpoint` (`127.0.0.1`) -> `baseUrl` -> `lanEndpoint` -> `tsEndpoint`.
  /// - Android / Mobile:
  ///   1) `lanEndpoint` fast-lane (1.5s direct timeout, bypassing proxy);
  ///   2) Non-Tailscale `baseUrl`;
  ///   3) `tsEndpoint` (or Tailscale `baseUrl`) via embedded userspace `TsnetService`.
  Future<CloudGlassStatus> probeStatus({
    bool allowAutoStartTsnet = true,
  }) async {
    final standby = <String>[];
    if (Platform.isWindows &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      for (final standbyPath in _defaultWindowsStandbyCandidates()) {
        final f = File(standbyPath);
        if (await f.exists()) {
          try {
            final m = jsonDecode(await f.readAsString());
            if (m is Map && m['standby_mounts'] is List) {
              for (final item in m['standby_mounts'] as List) {
                if (item is String && item.trim().isNotEmpty) {
                  standby.add(item.trim());
                }
              }
            }
          } catch (_) {}
          break;
        }
      }
    }

    final tried = <String>{};
    Future<CloudGlassStatus?> tryEndpoint(
      String rawEp, {
      Duration timeout = const Duration(milliseconds: 2000),
      String? channel,
      bool bypassProxy = false,
    }) async {
      final clean = rawEp.trim();
      if (clean.isEmpty || !tried.add(clean)) return null;
      return _probeV1Health(
        clean,
        timeout: timeout,
        channelOverride: channel,
        bypassProxy: bypassProxy,
      );
    }

    if (Platform.isWindows) {
      for (final ep in [
        config.localFallbackUrl,
        config.baseUrl,
        config.lanEndpoint,
      ]) {
        if (isLikelyTunVirtualHost(ep)) continue;
        final st = await tryEndpoint(ep);
        if (st != null && (st.reachable || st.message.contains('401'))) {
          return st;
        }
      }
    } else {
      // 1. Mobile / Cross-device LAN fast lane (1.5s direct timeout, bypass proxy; skip proxy TUN virtual IPs like 172.19.0.1).
      if (config.lanEndpoint.isNotEmpty &&
          !isLikelyTunVirtualHost(config.lanEndpoint)) {
        final lanSt = await tryEndpoint(
          config.lanEndpoint,
          timeout: const Duration(milliseconds: 1500),
          channel: 'lan',
          bypassProxy: true,
        );
        if (lanSt != null &&
            (lanSt.reachable || lanSt.message.contains('401'))) {
          return lanSt;
        }
      }

      // 2. Primary non-Tailscale endpoint (e.g. direct LAN or loopback test server; skip proxy TUN virtual IPs).
      final baseHost = Uri.tryParse(config.baseUrl)?.host ?? '';
      if (config.baseUrl.isNotEmpty &&
          !TsnetService.isTailscaleHost(baseHost) &&
          !isLikelyTunVirtualHost(config.baseUrl)) {
        final directSt = await tryEndpoint(
          config.baseUrl,
          timeout: const Duration(milliseconds: 1500),
          bypassProxy: _isLanHost(config.baseUrl),
        );
        if (directSt != null &&
            (directSt.reachable || directSt.message.contains('401'))) {
          return directSt;
        }
      }
    }

    // 3. Tailscale remote channel (direct tailnet first, then embedded userspace tsnet tunnel).
    final tsCandidate = config.tsEndpoint.isNotEmpty
        ? config.tsEndpoint
        : (TsnetService.isTailscaleHost(Uri.tryParse(config.baseUrl)?.host ?? '')
              ? config.baseUrl
              : '');
    if (tsCandidate.isNotEmpty) {
      if (!_tsnet.isOnline) {
        final directTs = await _probeV1Health(
          tsCandidate,
          timeout: const Duration(milliseconds: 1500),
          channelOverride: 'tailscale',
          bypassProxy: true,
        );
        if (directTs != null &&
            (directTs.reachable || directTs.message.contains('401'))) {
          return directTs;
        }
      }
      if (allowAutoStartTsnet &&
          (!Platform.environment.containsKey('FLUTTER_TEST') ||
              !identical(_tsnet, TsnetService.instance))) {
        await _tsnet.ensureStartedForEndpoint(tsCandidate);
      }
      var tsSt = await _probeV1Health(
        tsCandidate,
        timeout: const Duration(seconds: 5),
        channelOverride: 'tailscale',
      );
      if (tsSt != null && (tsSt.reachable || tsSt.message.contains('401'))) {
        return tsSt;
      }
      if (_tsnet.isOnline) {
        // Cached loopback proxy may have gone stale across mobile VPN/network transitions:
        // tear it down, refresh tsnet status, and retry once cleanly.
        _tsnet.invalidateTunnelForEndpoint(tsCandidate);
        try {
          await _tsnet.refreshStatusAsync();
        } catch (_) {}
        tsSt = await _probeV1Health(
          tsCandidate,
          timeout: const Duration(seconds: 5),
          channelOverride: 'tailscale',
        );
        if (tsSt != null && (tsSt.reachable || tsSt.message.contains('401'))) {
          return tsSt;
        }
      }
    }

    // 4. Local fallback URL if not tried yet.
    if (config.localFallbackUrl.isNotEmpty &&
        !isLikelyTunVirtualHost(config.localFallbackUrl)) {
      final localSt = await tryEndpoint(
        config.localFallbackUrl,
        timeout: const Duration(milliseconds: 1500),
        channel: 'local',
      );
      if (localSt != null &&
          (localSt.reachable || localSt.message.contains('401'))) {
        return localSt;
      }
    }

    // 4.5 Embedded Tailscale auto-discovery fallback when configured endpoints fail.
    if (_tsnet.isOnline) {
      final discovered = await discoverViaTailscale(
        tsnetService: _tsnet,
        httpClient: _owned ? null : _http,
        existingVaultSyncRoot: config.vaultSyncRoot,
        explicitCustomRoot: config.explicitCustomRoot,
        existingToken: config.token,
      );
      if (discovered != null && discovered.status.reachable) {
        config = discovered.config;
        return discovered.status;
      }
    }

    // 5. Fallback: raw OpenList `/api/public/settings` (port 5244 / unit test mock).
    if (config.baseUrl.isNotEmpty && !isLikelyTunVirtualHost(config.baseUrl)) {
      try {
        final req = await _http
            .getUrl(Uri.parse('${_effectiveBaseUrl()}/api/public/settings'))
            .timeout(const Duration(seconds: 2));
        final resp = await req.close().timeout(const Duration(seconds: 2));
        await resp.drain<void>();
        if (resp.statusCode >= 200 && resp.statusCode < 500) {
          return CloudGlassStatus(
            reachable: true,
            baseUrl: config.baseUrl,
            activeChannel: classifyChannel(config.baseUrl),
            standbyDrives: standby,
          );
        }
        return CloudGlassStatus(
          reachable: false,
          baseUrl: config.baseUrl,
          standbyDrives: standby,
          message: 'HTTP ${resp.statusCode}',
        );
      } catch (error) {
        final tsHintOffline = tsCandidate.isNotEmpty && !_tsnet.isOnline;
        final tsHintOnlineUnreachable = tsCandidate.isNotEmpty && _tsnet.isOnline;
        return CloudGlassStatus(
          reachable: false,
          baseUrl: config.baseUrl,
          standbyDrives: standby,
          message: tsHintOffline
              ? '无法连接电脑端 PureCloud：局域网不可达，且内置 Tailscale 尚未上线。请先在第 1 步开启并登录同一 Tailscale 账号'
              : (tsHintOnlineUnreachable
                    ? '内置 Tailscale 已在线，但未能连通电脑端 PureCloud。请确认电脑端 PureCloud 正在运行且登录了同一 Tailscale 账号'
                    : formatReadableBridgeError(error)),
        );
      }
    }

    return CloudGlassStatus(
      reachable: false,
      baseUrl: config.baseUrl,
      standbyDrives: standby,
      message: isLikelyTunVirtualHost(config.baseUrl)
          ? '检测到旧连接地址为代理虚拟网卡 (TUN)，请先在第 1 步登录同一 Tailscale 账号自动连接 PureCloud'
          : (_tsnet.isOnline
                ? '内置 Tailscale 已在线，但暂未发现运行中的同账号电脑端 PureCloud'
                : '未连接 PureCloud，请先在第 1 步登录同一 Tailscale 账号'),
    );
  }

  /// 免连接码自动发现同账号 Tailscale 下的 PureCloud `:5245` 节点：
  /// 并发探测在线节点（优先 `purecloud*` 与桌面端），经 `tsnet` userspace 隧道调用 `/v1/health`，
  /// 对端 `PureCloud` `tsbridge` 自动通过 Tailscale `WhoIs` 验证同账号并放行。
  static Future<
    ({
      CloudGlassBridgeConfig config,
      CloudGlassStatus status,
      String peerHostname,
    })?
  >
  discoverViaTailscale({
    TsnetService? tsnetService,
    HttpClient? httpClient,
    int port = 5245,
    String existingVaultSyncRoot = '',
    bool explicitCustomRoot = false,
    String existingToken = '',
    Duration perPeerTimeout = const Duration(seconds: 4),
  }) async {
    final tsnet = tsnetService ?? TsnetService.instance;
    if (!tsnet.isOnline) return null;
    final candidates = tsnet.status.pureCloudCandidatePeers.take(12).toList();
    if (candidates.isEmpty) return null;

    final futures = <
      Future<
        ({
          CloudGlassBridgeConfig config,
          CloudGlassStatus status,
          String peerHostname,
        })?
      >
    >[];
    for (final peer in candidates) {
      final ip = peer.primaryIp.trim();
      final endpoint = 'http://${ip.contains(':') ? '[$ip]' : ip}:$port';
      futures.add(() async {
        final probeCfg = CloudGlassBridgeConfig(
          baseUrl: endpoint,
          token: existingToken,
          vaultSyncRoot: existingVaultSyncRoot,
          tsEndpoint: endpoint,
          useCompanionV1: true,
          explicitCustomRoot: explicitCustomRoot,
        );
        final client = CloudGlassBridgeClient(
          config: probeCfg,
          httpClient: httpClient,
          tsnetService: tsnet,
        );
        try {
          final st = await client._probeV1Health(
            endpoint,
            timeout: perPeerTimeout,
            channelOverride: 'tailscale',
          );
          if (st != null && st.reachable) {
            final resolvedPeerName = peer.hostname.isNotEmpty
                ? peer.hostname
                : ip;
            final enrichedStatus = CloudGlassStatus(
              reachable: st.reachable,
              baseUrl: st.baseUrl,
              isCompanionV1: st.isCompanionV1,
              notesRoot: st.notesRoot,
              purenoteRoot: st.purenoteRoot,
              mediaRoot: st.mediaRoot,
              googleDriveReachable: st.googleDriveReachable,
              purenoteRevision: st.purenoteRevision,
              activeChannel: st.activeChannel,
              standbyDrives: st.standbyDrives,
              mountedDrives: st.mountedDrives,
              authWarnings: st.authWarnings,
              message: st.message,
              peerHostname: resolvedPeerName,
            );
            return (
              config: client.config.copyWith(
                baseUrl: endpoint,
                tsEndpoint: endpoint,
                useCompanionV1: true,
              ),
              status: enrichedStatus,
              peerHostname: resolvedPeerName,
            );
          }
        } catch (_) {
        } finally {
          client.close();
        }
        return null;
      }());
    }
    final results = await Future.wait(futures);
    for (final item in results) {
      if (item != null) return item;
    }
    return null;
  }

  /// 通知电脑端 PureCloud 绑定用户选择的自定义同步文件夹（支持选择网盘内任意子目录）。
  Future<String> selectPureNoteRootOnBridge(String folderPath) async {
    final clean = migrateLegacyPureSeriesPath(normalizeCloudPath(folderPath));
    if (!config.isV1Bridge) return clean;
    final payload = utf8.encode(jsonEncode({'purenote_root': clean}));
    final req = await _http
        .postUrl(Uri.parse('${_effectiveBaseUrl()}/v1/sync/select-root'))
        .timeout(const Duration(seconds: 6));
    req.headers.contentType = ContentType.json;
    _attachBridgeAuth(req);
    req.contentLength = payload.length;
    req.add(payload);
    final resp = await req.close().timeout(const Duration(seconds: 8));
    final body = await _readResponseText(
      resp,
      idleTimeout: const Duration(seconds: 8),
    );
    if (resp.statusCode == 200) {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['ok'] == true) {
        final serverRoot = '${decoded['purenote_root'] ?? ''}'.trim();
        return serverRoot.isNotEmpty ? serverRoot : clean;
      }
    }
    if (resp.statusCode == 404) {
      // 兼容旧版 PureCloud：若目标已在 Pure Series 标准目录下则放行，自定义目录提示更新电脑端 PureCloud
      final lower = clean.toLowerCase();
      if (lower.contains('/pure series/')) {
        return clean;
      }
      throw const HttpException(
        '电脑端 PureCloud 版本较旧，暂不支持自定义非 Pure Series 子目录；请更新电脑端 PureCloud 或选择网盘默认 Pure Series 目录',
      );
    }
    String errMsg = 'HTTP ${resp.statusCode}';
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['error'] != null) {
        errMsg = '${decoded['error']}';
      }
    } catch (_) {}
    throw HttpException(errMsg);
  }

  /// Long-polls `/v1/sync/watch?app=purenote&since_rev=...&timeout_ms=...` for
  /// sub-second cross-device change notifications.
  Future<CloudGlassWatchResult> watchRemoteRevision({
    required int sinceRev,
    int timeoutMs = 25000,
    bool Function()? isCancelled,
  }) async {
    final clampedTimeout = timeoutMs.clamp(1000, 30000);
    final uri = Uri.parse('${_effectiveBaseUrl()}/v1/sync/watch').replace(
      queryParameters: {
        'app': 'purenote',
        'since_rev': '$sinceRev',
        'timeout_ms': '$clampedTimeout',
      },
    );
    final req = await _http
        .getUrl(uri)
        .timeout(const Duration(seconds: 6));
    _attachBridgeAuth(req);
    final resp = await req.close().timeout(
      Duration(milliseconds: clampedTimeout + 8000),
    );
    if (isCancelled?.call() == true) {
      await resp.drain<void>();
      throw const HttpException('Cancelled');
    }
    final body = await _readResponseText(
      resp,
      idleTimeout: const Duration(seconds: 15),
    );
    if (resp.statusCode != 200) {
      throw HttpException(
        'PureCloud sync/watch failed (${resp.statusCode}): $body',
      );
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map || decoded['ok'] != true) {
      throw HttpException('PureCloud sync/watch malformed response: $body');
    }
    return CloudGlassWatchResult(
      ok: true,
      changed: decoded['changed'] == true,
      revision: (decoded['revision'] as num?)?.toInt() ?? sinceRev,
      updatedAtMs: (decoded['updated_at_ms'] as num?)?.toInt(),
    );
  }

  /// Notifies PureCloud SyncHub after an atomic manifest commit so all peers
  /// waiting on `/v1/sync/watch?app=purenote` wake up in <10ms.
  Future<int?> notifyRemoteChanged({String? sourceDevice}) async {
    if (!config.isV1Bridge) return null;
    try {
      final payload = utf8.encode(
        jsonEncode({
          'app': 'purenote',
          if (sourceDevice != null && sourceDevice.isNotEmpty)
            'source_device': sourceDevice,
        }),
      );
      final req = await _http
          .postUrl(Uri.parse('${_effectiveBaseUrl()}/v1/sync/notify'))
          .timeout(const Duration(seconds: 5));
      req.headers.contentType = ContentType.json;
      _attachBridgeAuth(req);
      req.contentLength = payload.length;
      req.add(payload);
      final resp = await req.close().timeout(const Duration(seconds: 5));
      final body = await _readResponseText(
        resp,
        idleTimeout: const Duration(seconds: 5),
      );
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(body);
        if (decoded is Map && decoded['ok'] == true) {
          return (decoded['revision'] as num?)?.toInt();
        }
      }
    } catch (_) {}
    return null;
  }

  /// Builds a URI whose query parameters strictly percent-encode spaces as `%20`
  /// (`Uri.encodeComponent`) rather than `+` (`application/x-www-form-urlencoded`).
  static Uri _uriWithPercent20Query(
    String endpointUrl,
    Map<String, String> params,
  ) {
    if (params.isEmpty) return Uri.parse(endpointUrl);
    final query = params.entries
        .map(
          (e) =>
              '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}',
        )
        .join('&');
    return Uri.parse('$endpointUrl?$query');
  }

  /// Builds an HTTP Range-capable stream URL for `cloudPath`.
  String streamUrlFor(
    String cloudPath, {
    String sign = '',
    bool refresh = false,
  }) {
    final clean = normalizeCloudPath(cloudPath);
    final base = _effectiveBaseUrl();
    if (config.isV1Bridge) {
      final q = <String, String>{
        'path': clean,
        if (refresh) 'refresh': '1',
        if (config.token.isNotEmpty) 'token': config.token,
      };
      return _uriWithPercent20Query('$base/v1/fs/file', q).toString();
    }
    final encoded = clean
        .split('/')
        .where((s) => s.isNotEmpty)
        .map(Uri.encodeComponent)
        .join('/');
    if (sign.isEmpty) return '$base/d/$encoded';
    return '$base/d/$encoded?sign=${Uri.encodeComponent(sign)}';
  }

  /// Resolves the best HTTP Range stream URL via `/v1/fs/stream-url` or `/api/fs/get`.
  Future<String> resolveStreamUrl(String cloudPath) async {
    final clean = normalizeCloudPath(cloudPath);
    if (config.isV1Bridge) {
      try {
        final uri = _uriWithPercent20Query(
          '${_effectiveBaseUrl()}/v1/fs/stream-url',
          {'path': clean},
        );
        final req = await _http.getUrl(uri);
        _attachBridgeAuth(req);
        final resp = await req.close().timeout(const Duration(seconds: 8));
        final body = await _readResponseText(
          resp,
          idleTimeout: const Duration(seconds: 8),
        );
        if (resp.statusCode == 200) {
          final m = jsonDecode(body);
          if (m is Map && m['ok'] == true) {
            final bridgeUrl = m['bridge_stream_url'];
            if (bridgeUrl is String && bridgeUrl.isNotEmpty) return bridgeUrl;
            final directUrl = m['stream_url'];
            if (directUrl is String && directUrl.isNotEmpty) return directUrl;
          }
        }
      } catch (_) {}
      return streamUrlFor(clean);
    }
    final info = await getEntry(clean);
    return streamUrlFor(clean, sign: info?.sign ?? '');
  }

  /// Best-effort cache invalidation for [cloudDir] on PureCloud / OpenList so
  /// manifest reads observe changes uploaded directly to the cloud drive by
  /// another device without waiting for OpenList's directory cache TTL.
  Future<void> refreshDirectoryCacheBestEffort(
    String cloudDir, {
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final clean = normalizeCloudPath(cloudDir);
    if (clean == '/') return;
    try {
      await listDirectory(clean, refresh: true).timeout(timeout);
    } catch (_) {}
  }

  Future<List<CloudGlassEntry>> listDirectory(
    String cloudPath, {
    bool refresh = false,
    int? sinceMs,
  }) async {
    var clean = normalizeCloudPath(cloudPath);
    if (config.isV1Bridge) {
      Future<HttpClientResponse> doList(
        String targetPath,
        bool forceRefresh,
      ) async {
        final qp = <String, String>{
          'path': targetPath,
          if (forceRefresh) 'refresh': '1',
          if (sinceMs != null) 'since': '$sinceMs',
        };
        final uri = _uriWithPercent20Query(
          '${_effectiveBaseUrl()}/v1/fs/list',
          qp,
        );
        final req = await _http.getUrl(uri);
        _attachBridgeAuth(req);
        return req.close().timeout(const Duration(seconds: 15));
      }

      var resp = await doList(clean, refresh);
      var body = await _readResponseText(resp);
      if (resp.statusCode == 403 &&
          clean == '/' &&
          config.defaultBrowseRoot != '/') {
        clean = config.defaultBrowseRoot;
        resp = await doList(clean, refresh);
        body = await _readResponseText(resp);
      }
      if ((resp.statusCode == 500 || resp.statusCode == 404) &&
          body.toLowerCase().contains('not found') &&
          (clean == normalizeCloudPath(config.mediaLibraryRoot) ||
              clean == normalizeCloudPath(config.effectiveVaultSyncRoot))) {
        try {
          await ensureDirectoryPath(clean);
          resp = await doList(clean, true);
          body = await _readResponseText(resp);
          if ((resp.statusCode == 500 || resp.statusCode == 404) &&
              body.toLowerCase().contains('not found')) {
            return const [];
          }
        } catch (_) {}
      }

      final json = jsonDecode(body);
      if (resp.statusCode != 200 || json is! Map || json['ok'] != true) {
        final err = json is Map
            ? '${json['error'] ?? 'HTTP ${resp.statusCode}'}'
            : 'HTTP ${resp.statusCode}';
        throw HttpException(err);
      }
      final items = json['items'];
      if (items is! List) return const [];
      final out = <CloudGlassEntry>[];
      for (final item in items) {
        if (item is! Map) continue;
        final name = item['name'];
        if (name is! String || name.isEmpty) continue;
        final full =
            item['full_path'] is String &&
                (item['full_path'] as String).isNotEmpty
            ? item['full_path'] as String
            : (clean == '/' ? '/$name' : '$clean/$name');
        out.add(
          CloudGlassEntry(
            name: name,
            fullPath: full,
            size: (item['size'] as num?)?.toInt() ?? 0,
            isDir: item['is_dir'] == true,
            modified:
                item['modified'] is String ? item['modified'] as String : '',
            modifiedMs: (item['modified_ms'] as num?)?.toInt(),
            streamUrl: item['stream_url'] is String
                ? item['stream_url'] as String
                : '',
            bridgeStreamUrl: item['bridge_stream_url'] is String
                ? item['bridge_stream_url'] as String
                : '',
          ),
        );
      }
      return out;
    }

    // Legacy raw OpenList `/api/fs/list`.
    final payload = utf8.encode(
      jsonEncode({
        'path': clean,
        'password': '',
        'page': 1,
        'per_page': 0,
        'refresh': refresh,
      }),
    );
    final req = await _http.postUrl(
      Uri.parse('${_effectiveBaseUrl()}/api/fs/list'),
    );
    req.headers.contentType = ContentType.json;
    _attachBridgeAuth(req);
    req.contentLength = payload.length;
    req.add(payload);
    final resp = await req.close().timeout(const Duration(seconds: 15));
    final body = await utf8.decoder.bind(resp).join();
    final json = jsonDecode(body);
    if (json is! Map || json['code'] != 200) {
      final msg = json is Map
          ? '${json['message'] ?? 'fs/list failed'}'
          : 'fs/list failed';
      throw HttpException(msg);
    }
    final data = json['data'];
    final content = data is Map ? data['content'] : null;
    if (content is! List) return const [];
    final out = <CloudGlassEntry>[];
    for (final item in content) {
      if (item is! Map) continue;
      final name = item['name'];
      if (name is! String || name.isEmpty) continue;
      final fullPath = clean == '/' ? '/$name' : '$clean/$name';
      out.add(
        CloudGlassEntry(
          name: name,
          fullPath: fullPath,
          size: (item['size'] as num?)?.toInt() ?? 0,
          isDir: item['is_dir'] == true,
          modified:
              item['modified'] is String ? item['modified'] as String : '',
          sign: item['sign'] is String ? item['sign'] as String : '',
        ),
      );
    }
    return out;
  }

  /// Streams a remote cloud file to a temporary local staging file without
  /// storing it inside the PureNote vault.
  Future<File> downloadToTempFile(
    String cloudPath, {
    required Directory tempDir,
    String? preferredFileName,
    String sign = '',
    bool Function()? isCancelled,
  }) async {
    await tempDir.create(recursive: true);
    final ext = p.extension(cloudPath);
    final safeName =
        (preferredFileName != null && preferredFileName.trim().isNotEmpty)
        ? preferredFileName.trim().replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')
        : 'cg_${DateTime.now().microsecondsSinceEpoch}${ext.isEmpty ? '.mp4' : ext}';
    final out = File(p.join(tempDir.path, safeName));

    String targetUrl;
    if (config.isV1Bridge) {
      targetUrl = streamUrlFor(cloudPath);
    } else {
      String resolvedSign = sign;
      if (resolvedSign.isEmpty) {
        try {
          final info = await getEntry(cloudPath);
          if (info != null) resolvedSign = info.sign;
        } catch (_) {}
      }
      targetUrl = streamUrlFor(cloudPath, sign: resolvedSign);
    }

    final req = await _http.getUrl(Uri.parse(targetUrl));
    _attachBridgeAuth(req);
    final resp = await req.close();
    if (resp.statusCode != 200 && resp.statusCode != 206) {
      await resp.drain<void>();
      throw HttpException('PureCloud stream returned HTTP ${resp.statusCode}');
    }
    final sink = out.openWrite();
    try {
      await for (final chunk in resp) {
        if (isCancelled?.call() == true) {
          throw const HttpException('Cancelled');
        }
        sink.add(chunk);
      }
      await sink.flush();
    } catch (_) {
      await sink.close();
      if (await out.exists()) await out.delete();
      rethrow;
    }
    await sink.close();
    return out;
  }

  /// Pulls any companion `.vtt`, `.srt` or `.chapters.json` files sitting next
  /// to `videoCloudPath` into `tempDir` alongside the staged video.
  Future<List<File>> downloadCompanionSidecars(
    String videoCloudPath, {
    required Directory tempDir,
    bool Function()? isCancelled,
  }) async {
    final clean = normalizeCloudPath(videoCloudPath);
    final slash = clean.lastIndexOf('/');
    if (slash <= 0) return const [];
    final parentDir = clean.substring(0, slash);
    final videoFileName = clean.substring(slash + 1);
    final stemLower = p.basenameWithoutExtension(videoFileName).toLowerCase();
    if (stemLower.isEmpty) return const [];

    List<CloudGlassEntry> siblings;
    try {
      siblings = await listDirectory(parentDir);
    } catch (_) {
      return const [];
    }

    final downloaded = <File>[];
    for (final entry in siblings) {
      if (entry.isDir) continue;
      final lower = entry.name.toLowerCase();
      if (!lower.startsWith(stemLower)) continue;
      final isSidecar =
          lower.endsWith('.vtt') ||
          lower.endsWith('.srt') ||
          lower.endsWith('.chapters.json');
      if (!isSidecar || entry.size <= 0 || entry.size > 8 * 1024 * 1024) {
        continue;
      }
      try {
        final f = await downloadToTempFile(
          entry.fullPath,
          tempDir: tempDir,
          preferredFileName: entry.name,
          sign: entry.sign,
          isCancelled: isCancelled,
        );
        downloaded.add(f);
      } catch (_) {}
    }
    return downloaded;
  }

  Future<CloudGlassEntry?> getEntry(String cloudPath) async {
    final clean = normalizeCloudPath(cloudPath);
    if (config.isV1Bridge) {
      try {
        final slash = clean.lastIndexOf('/');
        if (slash > 0) {
          final parent = clean.substring(0, slash);
          final name = clean.substring(slash + 1);
          final list = await listDirectory(parent);
          for (final item in list) {
            if (item.name == name || item.fullPath == clean) return item;
          }
        }
      } catch (_) {}
      return null;
    }

    final payload = utf8.encode(jsonEncode({'path': clean, 'password': ''}));
    final req = await _http.postUrl(
      Uri.parse('${_effectiveBaseUrl()}/api/fs/get'),
    );
    req.headers.contentType = ContentType.json;
    _attachBridgeAuth(req);
    req.contentLength = payload.length;
    req.add(payload);
    final resp = await req.close().timeout(const Duration(seconds: 10));
    final body = await _readResponseText(
      resp,
      idleTimeout: const Duration(seconds: 15),
    );
    final json = jsonDecode(body);
    if (json is! Map || json['code'] != 200 || json['data'] is! Map) {
      return null;
    }
    final data = json['data'] as Map;
    final name = data['name'] is String
        ? data['name'] as String
        : clean.split('/').last;
    return CloudGlassEntry(
      name: name,
      fullPath: clean,
      size: (data['size'] as num?)?.toInt() ?? 0,
      isDir: data['is_dir'] == true,
      modified: data['modified'] is String ? data['modified'] as String : '',
      sign: data['sign'] is String ? data['sign'] as String : '',
    );
  }

  Future<void> makeDirectory(String cloudPath) async {
    final clean = normalizeCloudPath(cloudPath);
    final payload = utf8.encode(jsonEncode({'path': clean}));
    if (config.isV1Bridge) {
      final req = await _http.postUrl(
        Uri.parse('${_effectiveBaseUrl()}/v1/fs/mkdir'),
      );
      _attachBridgeAuth(req);
      req.headers.contentType = ContentType.json;
      req.contentLength = payload.length;
      req.add(payload);
      final resp = await req.close().timeout(const Duration(seconds: 15));
      final body = await _readResponseText(
        resp,
        idleTimeout: const Duration(seconds: 15),
      );
      if (resp.statusCode != 200) {
        throw HttpException('PureCloud mkdir failed: $body');
      }
      return;
    }
    final req = await _http.postUrl(
      Uri.parse('${_effectiveBaseUrl()}/api/fs/mkdir'),
    );
    _attachBridgeAuth(req);
    req.headers.contentType = ContentType.json;
    req.contentLength = payload.length;
    req.add(payload);
    final resp = await req.close().timeout(const Duration(seconds: 15));
    await resp.drain<void>();
  }

  Future<void> putSmallBytes(String cloudPath, List<int> bytes) async {
    final clean = normalizeCloudPath(cloudPath);
    if (config.isV1Bridge) {
      final uri = _uriWithPercent20Query(
        '${_effectiveBaseUrl()}/v1/fs/file',
        {'path': clean, 'app': 'purenote'},
      );
      final req = await _http.putUrl(uri);
      _attachBridgeAuth(req);
      req.headers.contentType = ContentType.binary;
      req.contentLength = bytes.length;
      req.add(bytes);
      final resp = await req.close().timeout(const Duration(seconds: 120));
      final body = await _readResponseText(resp);
      final json = jsonDecode(body);
      if (resp.statusCode != 200 || json is! Map || json['ok'] != true) {
        throw HttpException('PureCloud v1 upload failed: $body');
      }
      return;
    }

    final req = await _http.putUrl(
      Uri.parse('${_effectiveBaseUrl()}/api/fs/put'),
    );
    _attachBridgeAuth(req);
    req.headers.set('File-Path', Uri.encodeComponent(clean));
    req.headers.contentType = ContentType.binary;
    req.contentLength = bytes.length;
    req.add(bytes);
    final resp = await req.close().timeout(const Duration(seconds: 60));
    final body = await _readResponseText(resp);
    final json = jsonDecode(body);
    if (json is! Map || json['code'] != 200) {
      throw HttpException('PureCloud put failed: $body');
    }
  }

  /// Reads a file from PureCloud into memory, returning `null` if it does not
  /// exist (HTTP 404). Used for sync manifests and content-addressed vault blobs.
  Future<Uint8List?> readBytes(
    String cloudPath, {
    int maxBytes = 256 * 1024 * 1024,
    bool Function()? isCancelled,
    bool refresh = false,
  }) async {
    final clean = normalizeCloudPath(cloudPath);
    String targetUrl;
    if (config.isV1Bridge) {
      targetUrl = streamUrlFor(clean, refresh: refresh);
    } else {
      final info = await getEntry(clean);
      if (info == null) return null;
      targetUrl = streamUrlFor(clean, sign: info.sign);
    }
    final req = await _http
        .getUrl(Uri.parse(targetUrl))
        .timeout(const Duration(seconds: 15));
    _attachBridgeAuth(req);
    final resp = await req.close().timeout(const Duration(seconds: 30));
    if (resp.statusCode == 404) {
      await resp.drain<void>();
      return null;
    }
    if (resp.statusCode != 200 && resp.statusCode != 206) {
      final body = await _readResponseText(resp);
      if (body.toLowerCase().contains('not found')) {
        return null;
      }
      throw HttpException(
        'PureCloud read failed (${resp.statusCode}): $body',
      );
    }
    return _readResponseBytes(
      resp,
      maxBytes: maxBytes,
      label: clean,
      isCancelled: isCancelled,
    );
  }

  Future<void> deleteEntry(String cloudPath) async {
    final clean = normalizeCloudPath(cloudPath);
    if (config.isV1Bridge) {
      final uri = _uriWithPercent20Query(
        '${_effectiveBaseUrl()}/v1/fs/file',
        {'path': clean, 'app': 'purenote'},
      );
      final req = await _http.deleteUrl(uri);
      _attachBridgeAuth(req);
      final resp = await req.close().timeout(const Duration(seconds: 20));
      final body = await _readResponseText(resp);
      if (resp.statusCode != 200 && resp.statusCode != 404) {
        throw HttpException('PureCloud delete failed: $body');
      }
      return;
    }
  }

  /// Removes a file or folder path across both PureCloud Companion Bridge v1
  /// and raw OpenList endpoints. Treats missing remote paths (404) as success.
  Future<void> removePath(String cloudPath) async {
    final clean = normalizeCloudPath(cloudPath);
    if (clean == '/') {
      throw ArgumentError('Refusing to remove cloud root /');
    }
    if (config.isV1Bridge) {
      final uri = _uriWithPercent20Query(
        '${_effectiveBaseUrl()}/v1/fs/file',
        {'path': clean, 'app': 'purenote'},
      );
      final req = await _http.deleteUrl(uri);
      _attachBridgeAuth(req);
      final resp = await req.close().timeout(const Duration(seconds: 20));
      final body = await _readResponseText(resp);
      if (resp.statusCode == 200 || resp.statusCode == 404) {
        return;
      }
      if (body.toLowerCase().contains('not found')) {
        return;
      }
      throw HttpException('PureCloud removePath failed: $body');
    }

    final slash = clean.lastIndexOf('/');
    final dir = slash <= 0 ? '/' : clean.substring(0, slash);
    final name = clean.substring(slash + 1);
    final payload = utf8.encode(
      jsonEncode({
        'dir': dir,
        'names': [name],
      }),
    );
    final req = await _http.postUrl(
      Uri.parse('${_effectiveBaseUrl()}/api/fs/remove'),
    );
    req.headers.contentType = ContentType.json;
    _attachBridgeAuth(req);
    req.contentLength = payload.length;
    req.add(payload);
    final resp = await req.close().timeout(const Duration(seconds: 20));
    final body = await utf8.decoder.bind(resp).join();
    if (resp.statusCode == 404) return;
    try {
      final json = jsonDecode(body);
      if (json is Map) {
        final code = (json['code'] as num?)?.toInt();
        final msg = '${json['message'] ?? ''}'.toLowerCase();
        if (code == 200 || code == 404 || msg.contains('not found')) {
          return;
        }
      }
    } catch (_) {}
    if (resp.statusCode != 200) {
      throw HttpException('PureCloud removePath failed: $body');
    }
  }

  /// Attempts to rename or move a remote cloud entry in place.
  /// Sends both `src_path`/`dst_path` and legacy `from`/`to` for full contract compatibility.
  Future<bool> renameOrMove(String fromCloudPath, String toCloudPath) async {
    final from = normalizeCloudPath(fromCloudPath);
    final to = normalizeCloudPath(toCloudPath);
    if (from == to) return true;
    if (from == '/' || to == '/') return false;

    try {
      if (config.isV1Bridge) {
        final payload = utf8.encode(
          jsonEncode({
            'src_path': from,
            'dst_path': to,
            'from': from,
            'to': to,
          }),
        );
        final req = await _http.postUrl(
          Uri.parse('${_effectiveBaseUrl()}/v1/fs/move'),
        );
        req.headers.contentType = ContentType.json;
        _attachBridgeAuth(req);
        req.contentLength = payload.length;
        req.add(payload);
        final resp = await req.close().timeout(const Duration(seconds: 20));
        final body = await utf8.decoder.bind(resp).join();
        if (resp.statusCode == 200) {
          final decoded = jsonDecode(body);
          if (decoded is Map && decoded['ok'] == true) return true;
        }
        return false;
      }

      final fromSlash = from.lastIndexOf('/');
      final toSlash = to.lastIndexOf('/');
      final fromDir = fromSlash <= 0 ? '/' : from.substring(0, fromSlash);
      final toDir = toSlash <= 0 ? '/' : to.substring(0, toSlash);
      final fromName = from.substring(fromSlash + 1);
      final toName = to.substring(toSlash + 1);

      if (fromDir == toDir) {
        final payload = utf8.encode(jsonEncode({'path': from, 'name': toName}));
        final req = await _http.postUrl(
          Uri.parse('${_effectiveBaseUrl()}/api/fs/rename'),
        );
        req.headers.contentType = ContentType.json;
        _attachBridgeAuth(req);
        req.contentLength = payload.length;
        req.add(payload);
        final resp = await req.close().timeout(const Duration(seconds: 20));
        final body = await utf8.decoder.bind(resp).join();
        final decoded = jsonDecode(body);
        return resp.statusCode == 200 &&
            decoded is Map &&
            decoded['code'] == 200;
      }

      await ensureDirectoryPath(toDir);
      final movePayload = utf8.encode(
        jsonEncode({
          'src_dir': fromDir,
          'dst_dir': toDir,
          'names': [fromName],
        }),
      );
      final moveReq = await _http.postUrl(
        Uri.parse('${_effectiveBaseUrl()}/api/fs/move'),
      );
      moveReq.headers.contentType = ContentType.json;
      _attachBridgeAuth(moveReq);
      moveReq.contentLength = movePayload.length;
      moveReq.add(movePayload);
      final moveResp = await moveReq.close().timeout(
        const Duration(seconds: 20),
      );
      final moveBody = await utf8.decoder.bind(moveResp).join();
      final moveJson = jsonDecode(moveBody);
      if (moveResp.statusCode != 200 ||
          moveJson is! Map ||
          moveJson['code'] != 200) {
        return false;
      }
      if (fromName != toName) {
        final movedPath = toDir == '/' ? '/$fromName' : '$toDir/$fromName';
        return await renameOrMove(movedPath, to);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Recursively ensures every nested folder along [cloudPath] exists, skipping
  /// top-level mount roots (e.g. `/aliyun`, `/quark`, `/gdrive`) and ignoring
  /// already-existing folder responses.
  Future<void> ensureDirectoryPath(String cloudPath) async {
    final clean = normalizeCloudPath(cloudPath);
    if (clean == '/') return;
    final segments = clean.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return;
    final startIdx = segments.length > 1 ? 1 : 0;
    for (var i = startIdx; i < segments.length; i++) {
      final partial = '/${segments.sublist(0, i + 1).join('/')}';
      try {
        await makeDirectory(partial);
      } on HttpException catch (err) {
        final lower = err.message.toLowerCase();
        if (lower.contains('exist') || lower.contains('already')) {
          continue;
        }
        rethrow;
      }
    }
  }

  /// Checks whether a top-level cloud drive mount (e.g. `/gdrive`, `/aliyun`,
  /// `/quark`) is accessible through this PureCloud bridge.
  Future<bool> hasMountedRoot(String rootPrefix) async {
    final clean = normalizeCloudPath(rootPrefix);
    final segments = clean.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return false;
    final mountName = segments.first;
    try {
      final rootEntries = await listDirectory('/');
      if (rootEntries.any(
        (e) => e.isDir && e.name.toLowerCase() == mountName.toLowerCase(),
      )) {
        return true;
      }
    } catch (_) {}
    try {
      await listDirectory('/$mountName');
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Only provision the configured notes path, never sibling applications.
  Future<void> ensurePureSeriesTreeForNotesRoot(String notesRoot) async {
    await ensureDirectoryPath(normalizeCloudPath(migrateLegacyPureSeriesPath(notesRoot)));
  }

  /// Smoothly upgrades legacy space-less `/<mount>/PureSeries...` paths to
  /// canonical `/<mount>/Pure Series...` paths with a single space.
  static String migrateLegacyPureSeriesPath(String raw) {
    final clean = normalizeCloudPath(raw);
    final segs = clean.split('/').where((s) => s.isNotEmpty).toList();
    if (segs.isEmpty) return clean;
    var changed = false;
    for (var i = 0; i < segs.length; i++) {
      if (segs[i] == 'PureSeries') {
        segs[i] = 'Pure Series';
        changed = true;
      }
    }
    return changed ? '/${segs.join('/')}' : clean;
  }

  static String normalizeCloudPath(String raw) {
    final parts = raw
        .replaceAll('\\', '/')
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .toList();
    return parts.isEmpty ? '/' : '/${parts.join('/')}';
  }
}
