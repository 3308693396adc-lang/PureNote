import 'dart:typed_data';

import '../google_drive_client.dart';
import '../purenote_cloud_backend.dart';
import 'direct_credentials_store.dart';

/// Standalone Google Drive backend for PureNote full-vault sync.
///
/// Stores `_recording_sync_manifest.json` and `objects/<sha256>.blob` as raw
/// binary/JSON files (never converted to Google Docs) inside
/// `/Pure Note`.
class GoogleDriveDirectBackend implements DirectNoteBackend {
  GoogleDriveDirectBackend({
    required this.credentials,
    GoogleDriveClient? client,
    this.onCredentialsUpdated,
  }) : _ownsClient = client == null,
       _client = client ?? GoogleDriveClient();

  GoogleDirectCredentials credentials;
  final GoogleDriveClient _client;
  final bool _ownsClient;
  final Future<void> Function(GoogleDirectCredentials updated)?
      onCredentialsUpdated;

  final Map<String, String> _folderIdCache = {};

  @override
  PureNoteSyncMode get mode => PureNoteSyncMode.googleDrive;

  @override
  String get syncRootId => 'google_drive:$kPureNoteDisplayDirectPath';

  @override
  String get displaySyncPath => kPureNoteDisplayDirectPath;

  Future<String> _requireAccessToken({bool forceRefresh = false}) async {
    final tok = credentials.token;
    if (tok == null || !credentials.isUsable) {
      throw StateError('Google Drive 尚未登录，请先完成浏览器授权或粘贴绑定码');
    }
    if (!forceRefresh && !tok.isExpiredOrExpiringSoon && tok.hasAccessToken) {
      return tok.accessToken;
    }
    if (credentials.clientId.trim().isEmpty || !tok.hasRefreshToken) {
      if (!forceRefresh && tok.hasAccessToken) return tok.accessToken;
      throw StateError('Google Drive 登录授权已过期，请重新登录授权');
    }
    try {
      final tokenForRefresh = forceRefresh ? tok.copyWith(expiresAtMs: 1) : tok;
      return await _client.ensureValidAccessToken(
        clientId: credentials.clientId,
        clientSecret: credentials.clientSecret,
        currentToken: tokenForRefresh,
        onTokenUpdated: (updated) async {
          credentials = credentials.copyWith(token: updated);
          await onCredentialsUpdated?.call(credentials);
        },
      );
    } on GoogleDriveApiException catch (err) {
      if (err.statusCode == 400 || err.statusCode == 401 || err.statusCode == 403) {
        throw StateError('Google Drive 登录授权已过期，请重新登录授权 (${err.message})');
      }
      rethrow;
    }
  }

  Future<T> _withAuthRetry<T>(
    Future<T> Function(String accessToken) action,
  ) async {
    var accessToken = await _requireAccessToken();
    try {
      return await action(accessToken);
    } on GoogleDriveApiException catch (err) {
      if (err.statusCode == 401) {
        final tok = credentials.token;
        if (tok != null &&
            tok.hasRefreshToken &&
            credentials.clientId.trim().isNotEmpty) {
          accessToken = await _requireAccessToken(forceRefresh: true);
          return action(accessToken);
        }
        throw StateError('Google Drive 登录授权已过期，请重新登录授权');
      }
      rethrow;
    }
  }

  Future<void> _ensurePureSeriesTreeWithToken(String accessToken) async {
    await _client.ensureFolderPath(
      '$kPureNoteDisplayDirectPath/objects',
      accessToken: accessToken,
      folderIdCache: _folderIdCache,
    );
  }

  @override
  Future<PureNoteBackendStatus> probeAndEnsurePureSeriesTree({
    bool ensureTree = true,
  }) async {
    try {
      return await _withAuthRetry((accessToken) async {
        final probe = await _client.checkConnection(accessToken: accessToken);
        if (probe.email.isNotEmpty &&
            credentials.token != null &&
            probe.email != credentials.token!.accountEmail) {
          credentials = credentials.copyWith(
            token: credentials.token!.copyWith(accountEmail: probe.email),
          );
          await onCredentialsUpdated?.call(credentials);
        }
        if (ensureTree) {
          await _ensurePureSeriesTreeWithToken(accessToken);
        }
        return PureNoteBackendStatus(
          mode: mode,
          reachable: true,
          displayPath: displaySyncPath,
          accountName: probe.email.isNotEmpty
              ? probe.email
              : credentials.accountEmail,
          activeChannel: 'google_drive',
        );
      });
    } catch (error) {
      return PureNoteBackendStatus(
        mode: mode,
        reachable: false,
        displayPath: displaySyncPath,
        activeChannel: 'google_drive',
        message: error is GoogleDriveApiException
            ? error.message
            : '$error'
                  .replaceFirst('Bad state: ', '')
                  .replaceFirst('StateError: ', '')
                  .trim(),
      );
    }
  }

  ({String folderPath, String fileName}) _splitNoteRelativePath(
    String relativePath,
  ) {
    final segs = relativePath
        .replaceAll('\\', '/')
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty && s != '.' && s != '..')
        .toList();
    if (segs.isEmpty) {
      throw ArgumentError('Empty Google Drive relative note path');
    }
    if (segs.length == 1) {
      return (
        folderPath: kPureNoteDisplayDirectPath,
        fileName: segs.single,
      );
    }
    final subDirs = segs.sublist(0, segs.length - 1).join('/');
    return (
      folderPath: '$kPureNoteDisplayDirectPath/$subDirs',
      fileName: segs.last,
    );
  }

  @override
  Future<Uint8List?> readNoteFileBytes(
    String relativePath, {
    bool Function()? isCancelled,
    bool legacy = false,
  }) async {
    return _withAuthRetry((accessToken) async {
      final target = _splitNoteRelativePath(relativePath);
      final hits = await _client.findBinaryFilesInFolder(
        folderPath: legacy
            ? target.folderPath.replaceFirst(kPureNoteDisplayDirectPath, '/$kLegacyNoteDir')
            : target.folderPath,
        createFolders: !legacy,
        fileName: target.fileName,
        accessToken: accessToken,
        folderIdCache: _folderIdCache,
      );
      if (hits.isEmpty) return null;
      if (hits.length > 1 && target.fileName.endsWith('_manifest.json')) {
        final payloads = <Uint8List>[];
        for (final hit in hits) {
          final bytes = await _client.downloadBinaryFile(
            fileId: hit.id,
            accessToken: accessToken,
            isCancelled: isCancelled,
          );
          if (bytes != null) payloads.add(bytes);
        }
        return selectLatestSyncManifestBytes(payloads);
      }
      return _client.downloadBinaryFile(
        fileId: hits.first.id,
        accessToken: accessToken,
        isCancelled: isCancelled,
      );
    });
  }

  @override
  Future<void> writeNoteFileBytes(String relativePath, List<int> bytes) async {
    await _withAuthRetry((accessToken) async {
      final target = _splitNoteRelativePath(relativePath);
      final matches = await _client.findBinaryFilesInFolder(
        folderPath: target.folderPath,
        fileName: target.fileName,
        accessToken: accessToken,
        folderIdCache: _folderIdCache,
      );
      final existing = matches.isEmpty ? null : matches.first;
      if (existing != null &&
          target.fileName.endsWith('.blob') &&
          existing.size == bytes.length) {
        return;
      }
      final mimeType = target.fileName.endsWith('.json')
          ? 'application/json'
          : 'application/octet-stream';
      await _client.upsertBinaryFile(
        folderPath: target.folderPath,
        fileName: target.fileName,
        bytes: bytes,
        accessToken: accessToken,
        existingFileId: existing?.id,
        knownMatches: matches,
        mimeType: mimeType,
        folderIdCache: _folderIdCache,
      );
    });
  }

  @override
  Future<void> deleteNoteFile(String relativePath) async {
    await _withAuthRetry((accessToken) async {
      final target = _splitNoteRelativePath(relativePath);
      final matches = await _client.findBinaryFilesInFolder(
        folderPath: target.folderPath,
        fileName: target.fileName,
        accessToken: accessToken,
        folderIdCache: _folderIdCache,
      );
      for (final item in matches) {
        await _client.deleteFileById(
          fileId: item.id,
          accessToken: accessToken,
        );
      }
    });
  }

  @override
  Future<int?> notifyRemoteChanged({String? sourceDevice}) async => null;

  @override
  void close() {
    if (_ownsClient) _client.close();
  }
}
