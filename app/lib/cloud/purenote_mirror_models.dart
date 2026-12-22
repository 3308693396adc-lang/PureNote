/// Data models and path normalization helpers for PureNote one-way cloud
/// mirror synchronization (Google Drive / Aliyun Drive / Quark Drive).
///
/// Local storage is always the single source of truth; cloud targets are
/// strictly one-way mirror destinations.
enum MirrorProvider {
  off,
  googleDrive,
  aliyun,
  quark;

  /// Persisted value stored in `AppSettings.cloudMirrorProvider`.
  String get storageValue => switch (this) {
    MirrorProvider.off => 'off',
    MirrorProvider.googleDrive => 'google_drive',
    MirrorProvider.aliyun => 'aliyun',
    MirrorProvider.quark => 'quark',
  };

  String displayName({required bool zh}) => switch (this) {
    MirrorProvider.off => zh ? '已关闭' : 'Off',
    MirrorProvider.googleDrive => 'Google Drive',
    MirrorProvider.aliyun => zh ? '阿里云盘' : 'Aliyun Drive',
    MirrorProvider.quark => zh ? '夸克网盘' : 'Quark Drive',
  };

  static MirrorProvider fromStorageValue(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    return switch (normalized) {
      'google_drive' || 'googledrive' || 'gdrive' => MirrorProvider.googleDrive,
      'aliyun' => MirrorProvider.aliyun,
      'quark' => MirrorProvider.quark,
      _ => MirrorProvider.off,
    };
  }
}

enum MirrorItemKind {
  note,
  mindmap;

  static MirrorItemKind fromName(String? raw) {
    return raw == 'mindmap' ? MirrorItemKind.mindmap : MirrorItemKind.note;
  }
}

/// Persistent mapping from a stable local item identity to its remote cloud
/// target, enabling in-place updates and zombie-free renames/moves.
class MirrorItemMapping {
  const MirrorItemMapping({
    required this.itemId,
    required this.kind,
    required this.provider,
    required this.localRelativePath,
    required this.remotePath,
    required this.remoteTitle,
    required this.remoteFolderPath,
    required this.lastHash,
    required this.updatedAtMs,
    this.driveId,
    this.remoteFolderId,
  });

  final String itemId;
  final MirrorItemKind kind;
  final MirrorProvider provider;
  final String localRelativePath;
  final String remotePath;
  final String remoteTitle;
  final String remoteFolderPath;
  final String? driveId;
  final String? remoteFolderId;
  final String lastHash;
  final int updatedAtMs;

  MirrorItemMapping copyWith({
    String? itemId,
    MirrorItemKind? kind,
    MirrorProvider? provider,
    String? localRelativePath,
    String? remotePath,
    String? remoteTitle,
    String? remoteFolderPath,
    String? driveId,
    bool clearDriveId = false,
    String? remoteFolderId,
    bool clearRemoteFolderId = false,
    String? lastHash,
    int? updatedAtMs,
  }) {
    return MirrorItemMapping(
      itemId: itemId ?? this.itemId,
      kind: kind ?? this.kind,
      provider: provider ?? this.provider,
      localRelativePath: localRelativePath ?? this.localRelativePath,
      remotePath: remotePath ?? this.remotePath,
      remoteTitle: remoteTitle ?? this.remoteTitle,
      remoteFolderPath: remoteFolderPath ?? this.remoteFolderPath,
      driveId: clearDriveId ? null : (driveId ?? this.driveId),
      remoteFolderId: clearRemoteFolderId
          ? null
          : (remoteFolderId ?? this.remoteFolderId),
      lastHash: lastHash ?? this.lastHash,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  Map<String, dynamic> toJson() => {
    'itemId': itemId,
    'kind': kind.name,
    'provider': provider.storageValue,
    'localRelativePath': localRelativePath,
    'remotePath': remotePath,
    'remoteTitle': remoteTitle,
    'remoteFolderPath': remoteFolderPath,
    if (driveId != null && driveId!.isNotEmpty) 'driveId': driveId,
    if (remoteFolderId != null && remoteFolderId!.isNotEmpty)
      'remoteFolderId': remoteFolderId,
    'lastHash': lastHash,
    'updatedAtMs': updatedAtMs,
  };

  static MirrorItemMapping? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final itemId = raw['itemId'];
    final localRelativePath = raw['localRelativePath'];
    final remotePath = raw['remotePath'];
    final lastHash = raw['lastHash'];
    if (itemId is! String ||
        itemId.trim().isEmpty ||
        localRelativePath is! String ||
        remotePath is! String ||
        lastHash is! String) {
      return null;
    }
    final provider = MirrorProvider.fromStorageValue(
      raw['provider'] is String ? raw['provider'] as String : null,
    );
    if (provider == MirrorProvider.off) return null;
    final remoteTitle = raw['remoteTitle'] is String
        ? raw['remoteTitle'] as String
        : _basenameWithoutExt(remotePath);
    final remoteFolderPath = raw['remoteFolderPath'] is String
        ? raw['remoteFolderPath'] as String
        : _dirname(remotePath);
    return MirrorItemMapping(
      itemId: itemId,
      kind: MirrorItemKind.fromName(
        raw['kind'] is String ? raw['kind'] as String : null,
      ),
      provider: provider,
      localRelativePath: localRelativePath,
      remotePath: remotePath,
      remoteTitle: remoteTitle,
      remoteFolderPath: remoteFolderPath,
      driveId: raw['driveId'] is String && (raw['driveId'] as String).isNotEmpty
          ? raw['driveId'] as String
          : null,
      remoteFolderId:
          raw['remoteFolderId'] is String &&
              (raw['remoteFolderId'] as String).isNotEmpty
          ? raw['remoteFolderId'] as String
          : null,
      lastHash: lastHash,
      updatedAtMs: (raw['updatedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Pending upload entry stored in app-private storage so offline or
/// interrupted mirrors resume automatically on next startup or foregrounding.
class MirrorDirtyEntry {
  const MirrorDirtyEntry({
    required this.key,
    required this.kind,
    required this.queuedAtMs,
    this.itemId,
    this.relativePath,
    this.mindMapId,
    this.contentHash,
    this.attempts = 0,
    this.lastError,
  });

  final String key;
  final MirrorItemKind kind;
  final String? itemId;
  final String? relativePath;
  final String? mindMapId;
  final String? contentHash;
  final int queuedAtMs;
  final int attempts;
  final String? lastError;

  MirrorDirtyEntry copyWith({
    String? key,
    MirrorItemKind? kind,
    String? itemId,
    String? relativePath,
    String? mindMapId,
    String? contentHash,
    int? queuedAtMs,
    int? attempts,
    String? lastError,
    bool clearError = false,
  }) {
    return MirrorDirtyEntry(
      key: key ?? this.key,
      kind: kind ?? this.kind,
      itemId: itemId ?? this.itemId,
      relativePath: relativePath ?? this.relativePath,
      mindMapId: mindMapId ?? this.mindMapId,
      contentHash: contentHash ?? this.contentHash,
      queuedAtMs: queuedAtMs ?? this.queuedAtMs,
      attempts: attempts ?? this.attempts,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }

  Map<String, dynamic> toJson() => {
    'key': key,
    'kind': kind.name,
    if (itemId != null && itemId!.isNotEmpty) 'itemId': itemId,
    if (relativePath != null && relativePath!.isNotEmpty)
      'relativePath': relativePath,
    if (mindMapId != null && mindMapId!.isNotEmpty) 'mindMapId': mindMapId,
    if (contentHash != null && contentHash!.isNotEmpty)
      'contentHash': contentHash,
    'queuedAtMs': queuedAtMs,
    'attempts': attempts,
    if (lastError != null && lastError!.isNotEmpty) 'lastError': lastError,
  };

  static MirrorDirtyEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final key = raw['key'];
    if (key is! String || key.trim().isEmpty) return null;
    return MirrorDirtyEntry(
      key: key,
      kind: MirrorItemKind.fromName(
        raw['kind'] is String ? raw['kind'] as String : null,
      ),
      itemId: raw['itemId'] is String ? raw['itemId'] as String : null,
      relativePath: raw['relativePath'] is String
          ? raw['relativePath'] as String
          : null,
      mindMapId: raw['mindMapId'] is String ? raw['mindMapId'] as String : null,
      contentHash: raw['contentHash'] is String
          ? raw['contentHash'] as String
          : null,
      queuedAtMs: (raw['queuedAtMs'] as num?)?.toInt() ?? 0,
      attempts: (raw['attempts'] as num?)?.toInt() ?? 0,
      lastError: raw['lastError'] is String ? raw['lastError'] as String : null,
    );
  }
}

/// Summary returned by manual or incremental mirror synchronization runs.
class MirrorSyncReport {
  const MirrorSyncReport({
    required this.provider,
    required this.scanned,
    required this.uploaded,
    required this.updated,
    required this.movedOrRenamed,
    required this.skipped,
    required this.failed,
    required this.startedAt,
    required this.finishedAt,
    this.errors = const [],
  });

  final MirrorProvider provider;
  final int scanned;
  final int uploaded;
  final int updated;
  final int movedOrRenamed;
  final int skipped;
  final int failed;
  final List<String> errors;
  final DateTime startedAt;
  final DateTime finishedAt;

  int get syncedCount => uploaded + updated;
  bool get ok => failed == 0 && errors.isEmpty;

  String summary({required bool zh}) {
    if (provider == MirrorProvider.off) {
      return zh ? '云端自动镜像已关闭' : 'Cloud mirror is off';
    }
    if (!ok) {
      final firstErr = errors.isNotEmpty ? errors.first : '';
      if (zh) {
        return '镜像同步部分失败：成功 $syncedCount，失败 $failed'
            '${firstErr.isNotEmpty ? '（$firstErr）' : ''}';
      }
      return 'Mirror sync finished with errors: $syncedCount synced, $failed failed'
          '${firstErr.isNotEmpty ? ' ($firstErr)' : ''}';
    }
    if (syncedCount == 0 && skipped > 0) {
      return zh
          ? '所有文档均为最新（已检查 $scanned 项）'
          : 'All items are up to date ($scanned checked)';
    }
    if (zh) {
      final movedPart = movedOrRenamed > 0 ? '，更新路径 $movedOrRenamed' : '';
      return '已同步 $syncedCount 项（新建 $uploaded，更新 $updated$movedPart，跳过 $skipped）';
    }
    final movedPart = movedOrRenamed > 0 ? ', $movedOrRenamed moved' : '';
    return 'Synced $syncedCount items ($uploaded new, $updated updated$movedPart, $skipped skipped)';
  }
}

/// Safe, secret-free snapshot of Google Drive OAuth & fallback status.
class GoogleOAuthStatus {
  const GoogleOAuthStatus({
    this.hasClientId = false,
    this.hasClientSecret = false,
    this.signedIn = false,
    this.hasRefreshToken = false,
    this.expiresAt,
    this.accountEmail = '',
    this.cloudGlassFallbackReady = false,
  });

  final bool hasClientId;
  final bool hasClientSecret;
  final bool signedIn;
  final bool hasRefreshToken;
  final DateTime? expiresAt;
  final String accountEmail;
  final bool cloudGlassFallbackReady;

  bool get isUsable => signedIn || cloudGlassFallbackReady;

  bool get isExpired =>
      expiresAt != null &&
      DateTime.now().toUtc().isAfter(expiresAt!.toUtc());
}

/// Sanitizes a single book/folder or document title segment so it is safe
/// across Google Drive, Aliyun Drive, Quark Drive, WebDAV and Windows/Android.
String sanitizeMirrorSegment(String raw, {String fallback = '未命名'}) {
  var cleaned = raw.trim().replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F\x7F]'), ' ');
  cleaned = cleaned.replaceAll(RegExp(r'\s+'), ' ').trim();
  cleaned = cleaned.replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
  if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
    return fallback;
  }
  const reserved = {
    'CON',
    'PRN',
    'AUX',
    'NUL',
    'COM1',
    'COM2',
    'COM3',
    'COM4',
    'COM5',
    'COM6',
    'COM7',
    'COM8',
    'COM9',
    'LPT1',
    'LPT2',
    'LPT3',
    'LPT4',
    'LPT5',
    'LPT6',
    'LPT7',
    'LPT8',
    'LPT9',
  };
  if (reserved.contains(cleaned.toUpperCase())) {
    cleaned = '$cleaned-Note';
  }
  if (cleaned.length > 100) {
    cleaned = cleaned.substring(0, 100).trimRight();
  }
  return cleaned.isEmpty ? fallback : cleaned;
}

/// Normalizes a cloud mirror root path (always starts with `/`, never ends
/// with `/` unless root itself, strips `.` and `..` segments).
String normalizeMirrorRoot(String raw, {required String fallback}) {
  final parts = raw
      .replaceAll('\\', '/')
      .split('/')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty && s != '.' && s != '..')
      .toList();
  if (parts.isEmpty) {
    return normalizeMirrorRoot(fallback, fallback: '/PureNote');
  }
  return '/${parts.join('/')}';
}

/// Maps a local book relative path (empty = quick notes / unfiled root) to
/// sanitized folder segments under the mirror root.
List<String> mirrorBookSegments(String bookRelativePath) {
  final raw = bookRelativePath.replaceAll('\\', '/').trim();
  if (raw.isEmpty) {
    return const ['速记'];
  }
  final segments = raw
      .split('/')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty && s != '.' && s != '..')
      .map((s) => sanitizeMirrorSegment(s, fallback: '书本'))
      .toList();
  return segments.isEmpty ? const ['速记'] : segments;
}

String _dirname(String path) {
  final idx = path.lastIndexOf('/');
  if (idx <= 0) return '/';
  return path.substring(0, idx);
}

String _basenameWithoutExt(String path) {
  final idx = path.lastIndexOf('/');
  final name = idx < 0 ? path : path.substring(idx + 1);
  if (name.toLowerCase().endsWith('.md')) {
    return name.substring(0, name.length - 3);
  }
  return name;
}
