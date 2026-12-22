import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'cloudglass_bridge.dart';

const String kPureNoteRelativeSyncDir = 'Pure Note';
const String kPureNoteDisplayDirectPath = '/$kPureNoteRelativeSyncDir';
const String kLegacyNoteDir = 'Pure Series/PureNote';

/// Only direct drives import old vaults. Legacy lookups must never create paths.
abstract interface class DirectNoteBackend implements PureNoteCloudBackend {
  @override
  Future<Uint8List?> readNoteFileBytes(
    String relativePath, {
    bool Function()? isCancelled,
    bool legacy = false,
  });
}

/// Maps both PureCloud hub mount roots (e.g. `/gdrive/Pure Series/PureNote`,
/// `/quark/PureSeries/PureNote`) and standalone direct `syncRootId` values
/// (e.g. `google_drive:/Pure Series/PureNote`, `quark:/Pure Series/PureNote`)
/// onto a single canonical target key so switching transports on the same
/// underlying cloud drive preserves the local 3-way sync baseline without
/// resurrecting deleted notes.
String canonicalizeSyncTargetKey(String rawRoot) {
  final trimmed = rawRoot.trim();
  if (trimmed.isEmpty) return '';

  String normalizeRel(String p) {
    final migrated = CloudGlassBridgeClient.migrateLegacyPureSeriesPath(
      CloudGlassBridgeClient.normalizeCloudPath(p),
    );
    return migrated;
  }

  final colonIdx = trimmed.lastIndexOf(':/');
  if (colonIdx > 0 && !trimmed.substring(0, colonIdx).endsWith('http') && !trimmed.substring(0, colonIdx).endsWith('https')) {
    final rawPrefix = trimmed.substring(0, colonIdx).trim().toLowerCase();
    final rawScheme = rawPrefix.contains('://')
        ? rawPrefix.substring(0, rawPrefix.indexOf('://'))
        : rawPrefix;
    final relPath = normalizeRel(trimmed.substring(colonIdx + 1));
    final canonicalDrive = switch (rawScheme) {
      'google_drive' || 'googledrive' || 'gdrive' => 'gdrive',
      'quark' || 'quark_drive' => 'quark',
      'aliyun' || 'aliyun_drive' || 'alipan' => 'aliyun',
      'webdav' => 'webdav',
      _ => rawScheme,
    };
    return '$canonicalDrive:$relPath';
  }

  final normPath = normalizeRel(trimmed);
  final segs = normPath.split('/').where((s) => s.isNotEmpty).toList();
  if (segs.length >= 2) {
    final mount = segs.first.toLowerCase();
    final rest = '/${segs.sublist(1).join('/')}';
    final canonicalMount = switch (mount) {
      'gdrive' || 'google_drive' || 'googledrive' => 'gdrive',
      'quark' || 'quark_drive' => 'quark',
      'aliyun' || 'aliyun_drive' || 'alipan' => 'aliyun',
      'webdav' => 'webdav',
      _ => '',
    };
    if (canonicalMount.isNotEmpty) {
      return '$canonicalMount:$rest';
    }
  }
  return normPath;
}

/// Picks the authoritative manifest payload among duplicate same-name files
/// (highest `revision`, breaking ties by `updatedAtMs`).
Uint8List? selectLatestSyncManifestBytes(List<Uint8List> candidates) {
  if (candidates.isEmpty) return null;
  if (candidates.length == 1) return candidates.single;
  Uint8List? bestBytes;
  var bestRev = -1;
  var bestUpdatedMs = -1;
  for (final raw in candidates) {
    if (raw.isEmpty) continue;
    try {
      final decoded = jsonDecode(utf8.decode(raw));
      if (decoded is Map) {
        final rev = (decoded['revision'] as num?)?.toInt() ?? 0;
        final updatedMs = (decoded['updatedAtMs'] as num?)?.toInt() ?? 0;
        if (rev > bestRev || (rev == bestRev && updatedMs > bestUpdatedMs)) {
          bestRev = rev;
          bestUpdatedMs = updatedMs;
          bestBytes = raw;
        }
      }
    } catch (_) {}
  }
  return bestBytes ?? candidates.first;
}

/// Supported synchronization transport modes for PureNote full-vault sync.
enum PureNoteSyncMode {
  pureCloud('purecloud'),
  quark('quark'),
  aliyun('aliyun'),
  googleDrive('google_drive'),
  webdav('webdav');

  const PureNoteSyncMode(this.storageValue);

  final String storageValue;

  static PureNoteSyncMode fromStorage(String? raw) {
    final clean = (raw ?? '').trim().toLowerCase();
    for (final m in values) {
      if (m.storageValue == clean) return m;
    }
    if (clean == 'pure_cloud') return PureNoteSyncMode.pureCloud;
    if (clean == 'quark_drive') return PureNoteSyncMode.quark;
    if (clean == 'aliyun_drive') return PureNoteSyncMode.aliyun;
    if (clean == 'gdrive') return PureNoteSyncMode.googleDrive;
    return PureNoteSyncMode.pureCloud;
  }

  String label({required bool zh}) => switch (this) {
    PureNoteSyncMode.pureCloud => zh ? 'PureCloud 中枢' : 'PureCloud Hub',
    PureNoteSyncMode.quark => zh ? '夸克网盘' : 'Quark Drive',
    PureNoteSyncMode.aliyun => zh ? '阿里云盘' : 'Aliyun Drive',
    PureNoteSyncMode.googleDrive => 'Google Drive',
    PureNoteSyncMode.webdav => 'WebDAV',
  };

  String shortLabel({required bool zh}) => switch (this) {
    PureNoteSyncMode.pureCloud => 'PureCloud',
    PureNoteSyncMode.quark => zh ? '夸克' : 'Quark',
    PureNoteSyncMode.aliyun => zh ? '阿里云盘' : 'Aliyun',
    PureNoteSyncMode.googleDrive => 'Google Drive',
    PureNoteSyncMode.webdav => 'WebDAV',
  };
}

class PureNoteBackendStatus {
  const PureNoteBackendStatus({
    required this.mode,
    required this.reachable,
    required this.displayPath,
    this.accountName = '',
    this.activeChannel = 'direct',
    this.googleDriveReachable = true,
    this.remoteRevision = 0,
    this.message = '',
  });

  final PureNoteSyncMode mode;
  final bool reachable;
  final String displayPath;
  final String accountName;
  final String activeChannel;
  final bool googleDriveReachable;
  final int remoteRevision;
  final String message;
}

/// Unified remote storage contract for `CloudGlassVaultSync`.
///
/// Direct and bridge transports share the same manifest format.
abstract class PureNoteCloudBackend {
  PureNoteSyncMode get mode;

  /// Canonical root identifier stored in local 3-way sync state.
  String get syncRootId;

  /// Human-readable cloud folder path displayed in UI & sync reports.
  String get displaySyncPath;

  /// Ensure the selected notes directory and its objects folder.
  Future<PureNoteBackendStatus> probeAndEnsurePureSeriesTree({
    bool ensureTree = true,
  });

  /// Reads a file relative to the active notes folder (e.g.
  /// `'_recording_sync_manifest.json'` or `'objects/<sha256>.blob'`).
  /// Returns `null` if the file does not exist remotely.
  Future<Uint8List?> readNoteFileBytes(
    String relativePath, {
    bool Function()? isCancelled,
  });

  /// Atomically writes or overwrites a file relative to the active notes folder.
  Future<void> writeNoteFileBytes(String relativePath, List<int> bytes);

  /// Deletes a file relative to the active notes folder (missing files succeed).
  Future<void> deleteNoteFile(String relativePath);

  /// Optional fast wake-up hook for PureCloud SyncHub (`/v1/sync/notify`).
  Future<int?> notifyRemoteChanged({String? sourceDevice}) async => null;

  void close();
}

extension PureNoteCloudBackendCacheRefreshExt on PureNoteCloudBackend {
  /// Best-effort hook to refresh any intermediate directory listing cache
  /// before reading `_recording_sync_manifest.json`.
  Future<void> refreshManifestDirectoryCache() async {
    final self = this;
    if (self is PureCloudBridgeBackend) {
      await self.refreshBridgeManifestDirectoryCache();
    }
  }
}

/// Adapter running `PureNoteCloudBackend` over `CloudGlassBridgeClient` (`:5245`).
class PureCloudBridgeBackend implements PureNoteCloudBackend {
  PureCloudBridgeBackend(this.client, {this.ownsClient = false});

  final CloudGlassBridgeClient client;
  final bool ownsClient;

  String get _resolvedNotesRoot {
    final raw = client.config.vaultSyncRoot.trim().isNotEmpty
        ? client.config.vaultSyncRoot
        : defaultPureNoteSyncRoot;
    return CloudGlassBridgeClient.normalizeCloudPath(
      CloudGlassBridgeClient.migrateLegacyPureSeriesPath(raw),
    );
  }

  @override
  PureNoteSyncMode get mode => PureNoteSyncMode.pureCloud;

  @override
  String get syncRootId => _resolvedNotesRoot;

  @override
  String get displaySyncPath => _resolvedNotesRoot;

  @override
  Future<PureNoteBackendStatus> probeAndEnsurePureSeriesTree({
    bool ensureTree = true,
  }) async {
    final st = await client.probeStatus();
    final root = _resolvedNotesRoot;
    if (!st.reachable) {
      return PureNoteBackendStatus(
        mode: mode,
        reachable: false,
        displayPath: root,
        activeChannel: st.activeChannel,
        googleDriveReachable: st.googleDriveReachable,
        remoteRevision: st.purenoteRevision,
        message: st.message.isNotEmpty
            ? st.message
            : '无法连接 PureCloud (${client.config.baseUrl})',
      );
    }
    if (root == '/') {
      throw StateError('笔记同步目录不能为网盘全局根目录 /');
    }
    final storageDiag = st.evaluateStorageForRoot(root);
    if (storageDiag.hasIssue) {
      return PureNoteBackendStatus(
        mode: mode,
        reachable: false,
        displayPath: root,
        activeChannel: st.activeChannel,
        googleDriveReachable: !storageDiag.needsVpn,
        remoteRevision: st.purenoteRevision,
        message: storageDiag.message,
      );
    }
    if (ensureTree) {
      await client.ensurePureSeriesTreeForNotesRoot(root);
      await client.ensureDirectoryPath('$root/objects');
    }
    return PureNoteBackendStatus(
      mode: mode,
      reachable: true,
      displayPath: root,
      activeChannel: st.activeChannel,
      googleDriveReachable: true,
      remoteRevision: st.purenoteRevision,
      message: st.message,
    );
  }

  String _fullCloudPath(String relativePath) {
    final cleanRel = relativePath
        .replaceAll('\\', '/')
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .join('/');
    if (cleanRel.isEmpty) {
      throw ArgumentError('Empty relative note cloud path');
    }
    return '$_resolvedNotesRoot/$cleanRel';
  }

  @override
  Future<Uint8List?> readNoteFileBytes(
    String relativePath, {
    bool Function()? isCancelled,
  }) {
    final bypassCache = relativePath.endsWith('_manifest.json');
    return client.readBytes(
      _fullCloudPath(relativePath),
      isCancelled: isCancelled,
      refresh: bypassCache,
    );
  }

  @override
  Future<void> writeNoteFileBytes(String relativePath, List<int> bytes) async {
    final full = _fullCloudPath(relativePath);
    final slash = full.lastIndexOf('/');
    if (slash > 0) {
      final parent = full.substring(0, slash);
      if (parent != _resolvedNotesRoot &&
          parent != '$_resolvedNotesRoot/objects') {
        await client.ensureDirectoryPath(parent);
      }
    }
    await client.putSmallBytes(full, bytes);
  }

  @override
  Future<void> deleteNoteFile(String relativePath) {
    return client.removePath(_fullCloudPath(relativePath));
  }

  @override
  Future<int?> notifyRemoteChanged({String? sourceDevice}) {
    return client.notifyRemoteChanged(sourceDevice: sourceDevice);
  }

  Future<void> refreshBridgeManifestDirectoryCache() {
    return client.refreshDirectoryCacheBestEffort(_resolvedNotesRoot);
  }

  @override
  void close() {
    if (ownsClient) {
      client.close();
    }
  }
}

/// Shared HTTP response & GMT date helpers for standalone cloud drive clients.
abstract final class DirectCloudHttpUtils {
  static const List<String> _weekdays = [
    'Mon',
    'Tue',
    'Wed',
    'Thu',
    'Fri',
    'Sat',
    'Sun',
  ];
  static const List<String> _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  /// Formats a UTC [DateTime] into RFC 1123 HTTP GMT string (`Sat, 28 Nov 2026 17:00:00 GMT`).
  static String formatHttpGmtDate(DateTime dateTime) {
    final utc = dateTime.toUtc();
    final wd = _weekdays[utc.weekday - 1];
    final mon = _months[utc.month - 1];
    String two(int n) => n.toString().padLeft(2, '0');
    return '$wd, ${two(utc.day)} $mon ${utc.year} '
        '${two(utc.hour)}:${two(utc.minute)}:${two(utc.second)} GMT';
  }

  static Future<String> readResponseText(HttpClientResponse resp) async {
    final bytes = await readResponseBytes(resp);
    return utf8.decode(bytes, allowMalformed: true);
  }

  static Future<Uint8List> readResponseBytes(
    HttpClientResponse resp, {
    int maxBytes = 256 * 1024 * 1024,
    bool Function()? isCancelled,
    Duration idleTimeout = const Duration(seconds: 25),
  }) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in resp.timeout(
      idleTimeout,
      onTimeout: (sink) {
        sink.addError(
          TimeoutException('云端响应流超时中断 (${idleTimeout.inSeconds}s)'),
        );
        sink.close();
      },
    )) {
      if (isCancelled?.call() == true) {
        throw const HttpException('已取消同步传输');
      }
      if (builder.length + chunk.length > maxBytes) {
        throw HttpException('云端文件超出安全读取上限 ($maxBytes B)');
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  static String sanitizeSecrets(String message, Iterable<String> secrets) {
    var out = message;
    for (final s in secrets) {
      final clean = s.trim();
      if (clean.length >= 6) {
        out = out.replaceAll(clean, '***');
      }
    }
    return out;
  }
}
