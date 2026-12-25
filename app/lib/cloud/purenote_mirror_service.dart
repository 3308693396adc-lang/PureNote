import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../docx/ooxml_codec.dart';
import '../markdown/markdown_codec.dart';
import '../mindmap/mindmap_ai_codec.dart';
import '../mindmap/mindmap_models.dart';
import '../mindmap/mindmap_store.dart';
import '../secrets/dpapi.dart';
import '../settings/app_settings.dart';
import '../util/hash.dart';
import '../vault/library_tree.dart';
import '../vault/vault_fs.dart';
import '../vault/vault_repository.dart';
import 'cloudglass_bridge.dart';
import 'google_drive_client.dart';
import 'purenote_mirror_models.dart';

class _MirrorCandidate {
  const _MirrorCandidate({
    required this.itemId,
    required this.kind,
    required this.localRelativePath,
    required this.bookSegments,
    required this.title,
    required this.markdown,
    required this.contentHash,
  });

  final String itemId;
  final MirrorItemKind kind;
  final String localRelativePath;
  final List<String> bookSegments;
  final String title;
  final String markdown;
  final String contentHash;
}

class _GoogleCredentialBundle {
  const _GoogleCredentialBundle({this.clientSecret = '', this.token});

  final String clientSecret;
  final GoogleOAuthToken? token;

  Map<String, dynamic> toJson() => {
    'version': 1,
    'clientSecret': clientSecret,
    if (token != null) 'token': token!.toJson(),
  };

  static _GoogleCredentialBundle fromJson(Object? raw) {
    if (raw is! Map) return const _GoogleCredentialBundle();
    return _GoogleCredentialBundle(
      clientSecret: raw['clientSecret'] is String
          ? (raw['clientSecret'] as String).trim()
          : '',
      token: GoogleOAuthToken.fromJson(raw['token']),
    );
  }
}

/// One-way local-to-cloud mirror synchronization service for PureNote.
///
/// Architecture invariants:
/// - Local vault is ALWAYS the single source of truth. Never pulls from cloud
///   to overwrite local files and never writes mirror metadata into the vault.
/// - All credentials (Google OAuth tokens, client secret, WebDAV password) and
///   sync state/dirty queue live strictly inside app-private support storage.
/// - `markNoteDirty` / `markMindMapDirty` return synchronously in ~0ms without
///   blocking editor navigation or `SaveQueue`.
class PureNoteMirrorService extends ChangeNotifier {
  PureNoteMirrorService({
    required this.repoProvider,
    required this.settings,
    this.supportDirProvider,
    this.bridgeConfigLoader,
    GoogleDriveClient? googleDriveClient,
    HttpClient? httpClient,
    this.browserLauncher,
    this.vaultKeyOverride,
    this.useDpapiOverride,
  }) : _ownsGoogleClient = googleDriveClient == null,
       _googleClient = googleDriveClient ?? GoogleDriveClient(),
       _ownsHttpClient = httpClient == null,
       _httpClient =
           httpClient ??
           (HttpClient()..connectionTimeout = const Duration(seconds: 12));

  static const _dpapiMagic = 'PNDP01';
  static const _privateMagic = 'PNPR01';
  static const _googleCloudGlassFallbackRoot = '/gdrive/PureNote';

  final VaultRepository Function() repoProvider;
  final AppSettings settings;
  final Future<Directory> Function()? supportDirProvider;
  final Future<CloudGlassBridgeConfig?> Function()? bridgeConfigLoader;
  final GoogleDriveClient _googleClient;
  final bool _ownsGoogleClient;
  final HttpClient _httpClient;
  final bool _ownsHttpClient;
  final Future<void> Function(Uri authUrl)? browserLauncher;
  final String? vaultKeyOverride;
  final bool? useDpapiOverride;

  bool _disposed = false;
  bool _loaded = false;
  Future<void>? _loadFuture;

  bool _isSyncing = false;
  bool _isConnected = false;
  DateTime? _lastSyncedAt;
  String _lastStatusMessage = '';
  String? _lastError;

  final Map<String, MirrorItemMapping> _mappings = {};
  final Map<String, MirrorDirtyEntry> _dirtyQueue = {};
  final Map<String, String> _googleFolderIds = {};

  _GoogleCredentialBundle _googleCreds = const _GoogleCredentialBundle();
  bool _hasWebdavPasswordCached = false;
  bool _cloudGlassGdriveReady = false;

  String? _pendingPkceVerifier;
  String? _pendingOAuthState;

  Future<void>? _persistTail;
  Future<void>? _flushFuture;
  bool _flushAgainRequested = false;

  // --- Public read-only status properties ---

  bool get isSyncing => _isSyncing;
  int get pendingCount => _dirtyQueue.length;
  DateTime? get lastSyncedAt => _lastSyncedAt;
  String get lastStatusMessage => _lastStatusMessage;
  String? get lastError => _lastError;
  bool get isConnected => _isConnected;
  MirrorProvider get currentProvider =>
      MirrorProvider.fromStorageValue(settings.cloudMirrorProvider);

  GoogleOAuthStatus get googleOAuthStatus => GoogleOAuthStatus(
    hasClientId: settings.googleDriveClientId.trim().isNotEmpty,
    hasClientSecret: _googleCreds.clientSecret.isNotEmpty,
    signedIn:
        _googleCreds.token != null &&
        (_googleCreds.token!.hasAccessToken ||
            _googleCreds.token!.hasRefreshToken),
    hasRefreshToken: _googleCreds.token?.hasRefreshToken ?? false,
    expiresAt: _googleCreds.token?.expiresAt,
    accountEmail: _googleCreds.token?.accountEmail ?? '',
    cloudGlassFallbackReady: _cloudGlassGdriveReady,
  );

  Map<String, MirrorItemMapping> get mappingsSnapshot =>
      Map.unmodifiable(_mappings);

  List<MirrorDirtyEntry> get dirtyQueueSnapshot =>
      List.unmodifiable(_dirtyQueue.values);

  String connectionSummary({required bool zh}) {
    final provider = currentProvider;
    if (provider == MirrorProvider.off) {
      return zh ? '已关闭（仅保存在本地）' : 'Off (local only)';
    }
    if (_isSyncing) {
      return zh
          ? '${provider.displayName(zh: true)} · 正在后台镜像同步…'
          : '${provider.displayName(zh: false)} · Syncing mirror...';
    }
    if (_lastError != null && _lastError!.trim().isNotEmpty) {
      return zh
          ? '${provider.displayName(zh: true)} · 待重试（待传 $pendingCount 项）'
          : '${provider.displayName(zh: false)} · Retry pending ($pendingCount queued)';
    }
    switch (provider) {
      case MirrorProvider.off:
        return zh ? '已关闭（仅保存在本地）' : 'Off (local only)';
      case MirrorProvider.googleDrive:
        final oauth = googleOAuthStatus;
        if (oauth.signedIn) {
          final acct = oauth.accountEmail.isNotEmpty
              ? ' (${oauth.accountEmail})'
              : '';
          if (pendingCount > 0) {
            return zh
                ? 'Google Drive 已授权$acct · 待同步 $pendingCount 项'
                : 'Google Drive connected$acct · $pendingCount pending';
          }
          return zh
              ? 'Google Drive 已连接$acct · 原生 Google Docs 镜像'
              : 'Google Drive connected$acct · Native Google Docs';
        }
        if (oauth.cloudGlassFallbackReady) {
          return zh
              ? 'Google Drive · 通过 PureCloud 通道就绪'
              : 'Google Drive · Ready via PureCloud';
        }
        return zh
            ? 'Google Drive · 未授权（请在开发者选项配置）'
            : 'Google Drive · Not signed in (configure in Developer Options)';
      case MirrorProvider.aliyun:
      case MirrorProvider.quark:
        final name = provider.displayName(zh: zh);
        final hasWebdav = settings.cloudMirrorWebdavUrl.trim().isNotEmpty;
        if (_isConnected) {
          final mode = hasWebdav ? 'WebDAV' : 'PureCloud';
          if (pendingCount > 0) {
            return zh
                ? '$name · $mode 已连接（待传 $pendingCount 项）'
                : '$name · $mode connected ($pendingCount pending)';
          }
          return zh
              ? '$name · $mode 已就绪'
              : '$name · $mode ready';
        }
        if (hasWebdav) {
          return zh
              ? '$name · 已配置 WebDAV 端点'
              : '$name · WebDAV endpoint configured';
        }
        return zh
            ? '$name · 需连接 PureCloud 或配置 WebDAV'
            : '$name · Connect PureCloud or configure WebDAV';
    }
  }

  /// Resumes pending offline mirror uploads when the app returns to foreground.
  void onAppResumed() {
    if (_disposed || !_loaded) return;
    if (currentProvider == MirrorProvider.off) return;
    if (_dirtyQueue.isNotEmpty && !_isSyncing) {
      unawaited(flushDirtyQueue().catchError((Object _) {}));
    }
  }

  /// Refreshes cached state when settings change (e.g., switching provider).
  void notifySettingsChanged() {
    _lastError = null;
    if (currentProvider == MirrorProvider.off) {
      _isConnected = false;
    } else if (currentProvider == MirrorProvider.googleDrive) {
      _isConnected = googleOAuthStatus.isUsable;
      if (!googleOAuthStatus.signedIn && _loaded) {
        unawaited(_probeCloudGlassGdriveFallback());
      }
    } else if (_loaded && settings.cloudMirrorWebdavUrl.trim().isEmpty) {
      unawaited(_probeDomesticBridgeReady());
    }
    _scheduleNotify();
  }

  // --- Zero-blocking lifecycle & dirty triggers ---

  /// Synchronous ~0ms trigger invoked when exiting an edited Note.
  /// Never awaits disk or network IO; skips queueing if [contentHash] already
  /// matches the last synced mapping for the current provider and path.
  void markNoteDirty({
    required String relativePath,
    String? noteId,
    String? contentHash,
    bool triggerFlush = false,
  }) {
    if (_disposed) return;
    final provider = currentProvider;
    if (provider == MirrorProvider.off) return;
    final cleanPath = _safeNormalizeRelative(relativePath);
    if (cleanPath.isEmpty) return;

    final stableId = (noteId != null && noteId.trim().isNotEmpty)
        ? 'note:${noteId.trim()}'
        : null;
    if (contentHash != null && contentHash.isNotEmpty) {
      final existing = _findMappingForNote(
        provider: provider,
        itemId: stableId,
        relativePath: cleanPath,
      );
      if (existing != null &&
          existing.lastHash == contentHash &&
          existing.localRelativePath == cleanPath) {
        return;
      }
    }

    final key = stableId ?? 'notePath:$cleanPath';
    // Deduplicate if an earlier path-keyed dirty entry now has a stable noteId.
    if (stableId != null) {
      _dirtyQueue.remove('notePath:$cleanPath');
    }
    _dirtyQueue[key] = MirrorDirtyEntry(
      key: key,
      kind: MirrorItemKind.note,
      itemId: stableId,
      relativePath: cleanPath,
      contentHash: contentHash,
      queuedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
    );
    _scheduleNotify();
    unawaited(_persistAndMaybeFlush(triggerFlush: triggerFlush));
  }

  /// Synchronous ~0ms trigger invoked when exiting an edited Mind Map.
  void markMindMapDirty({
    required String mindMapId,
    String? contentHash,
    bool triggerFlush = false,
  }) {
    if (_disposed) return;
    final provider = currentProvider;
    if (provider == MirrorProvider.off) return;
    final cleanId = mindMapId.trim();
    if (cleanId.isEmpty) return;

    final itemId = 'mindmap:$cleanId';
    if (contentHash != null && contentHash.isNotEmpty) {
      final existing = _mappings[_mappingKey(provider, itemId)];
      if (existing != null && existing.lastHash == contentHash) {
        return;
      }
    }

    _dirtyQueue[itemId] = MirrorDirtyEntry(
      key: itemId,
      kind: MirrorItemKind.mindmap,
      itemId: itemId,
      mindMapId: cleanId,
      contentHash: contentHash,
      queuedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
    );
    _scheduleNotify();
    unawaited(_persistAndMaybeFlush(triggerFlush: triggerFlush));
  }

  /// Silently flushes pending dirty items in the background when the app moves
  /// to background / inactive state.
  void onAppPaused() {
    if (_disposed) return;
    if (currentProvider == MirrorProvider.off) return;
    if (_dirtyQueue.isEmpty) return;
    unawaited(flushDirtyQueue());
  }

  /// Loads persisted mappings, credentials and dirty queue after cold start,
  /// and automatically resumes any pending dirty items in the background.
  void onAppStarted() {
    if (_disposed) return;
    unawaited(_startAsync());
  }

  Future<void> _startAsync() async {
    try {
      await ensureLoaded();
      if (_disposed) return;
      if (currentProvider == MirrorProvider.googleDrive &&
          !googleOAuthStatus.signedIn) {
        unawaited(_probeCloudGlassGdriveFallback());
      } else if ((currentProvider == MirrorProvider.aliyun ||
              currentProvider == MirrorProvider.quark) &&
          settings.cloudMirrorWebdavUrl.trim().isEmpty) {
        unawaited(_probeDomesticBridgeReady());
      }
      if (currentProvider != MirrorProvider.off && _dirtyQueue.isNotEmpty) {
        await flushDirtyQueue();
      }
    } catch (_) {
      // Silent background startup: never crash or stall cold start.
    }
  }

  Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loadFuture ??= _loadAllState();
  }

  Future<void> _loadAllState() async {
    try {
      await _loadCredentials();
      final stateFile = await _stateFile();
      if (await stateFile.exists()) {
        final decoded = jsonDecode(await stateFile.readAsString());
        if (decoded is Map) {
          final ver = (decoded['version'] as num?)?.toInt() ?? 1;
          if (ver <= 1) {
            final rawMappings = decoded['mappings'];
            if (rawMappings is Map) {
              for (final entry in rawMappings.entries) {
                final m = MirrorItemMapping.fromJson(entry.value);
                if (m != null) {
                  _mappings[_mappingKey(m.provider, m.itemId)] = m;
                }
              }
            }
            final rawDirty = decoded['dirty'];
            if (rawDirty is List) {
              for (final item in rawDirty) {
                final d = MirrorDirtyEntry.fromJson(item);
                if (d != null) {
                  _dirtyQueue.putIfAbsent(d.key, () => d);
                }
              }
            }
            final rawFolders = decoded['googleFolderIds'];
            if (rawFolders is Map) {
              for (final e in rawFolders.entries) {
                if (e.key is String &&
                    e.value is String &&
                    (e.value as String).isNotEmpty) {
                  _googleFolderIds[e.key as String] = e.value as String;
                }
              }
            }
            final syncedMs = (decoded['lastSyncedAtMs'] as num?)?.toInt();
            if (syncedMs != null && syncedMs > 0) {
              _lastSyncedAt = DateTime.fromMillisecondsSinceEpoch(
                syncedMs,
                isUtc: true,
              );
            }
            if (decoded['lastStatusMessage'] is String) {
              _lastStatusMessage = decoded['lastStatusMessage'] as String;
            }
          }
        }
      }
      if (currentProvider == MirrorProvider.googleDrive) {
        _isConnected = googleOAuthStatus.isUsable;
      }
    } catch (_) {
      // Corrupt private cache must never disturb local vault or crash app.
    } finally {
      _loaded = true;
      _loadFuture = null;
      _scheduleNotify();
    }
  }

  Future<void> _persistAndMaybeFlush({required bool triggerFlush}) async {
    try {
      await ensureLoaded();
      await _persistState();
      if (triggerFlush && !_disposed && currentProvider != MirrorProvider.off) {
        await flushDirtyQueue();
      }
    } catch (_) {
      // Never surface unhandled async errors from fire-and-forget triggers.
    }
  }

  /// Flushes every queued dirty entry to the active cloud provider.
  /// Serialized so overlapping triggers never race or duplicate uploads.
  Future<void> flushDirtyQueue() {
    if (_disposed) return Future<void>.value();
    if (_flushFuture != null) {
      _flushAgainRequested = true;
      return _flushFuture!;
    }
    final task = _runFlushLoop();
    _flushFuture = task.whenComplete(() {
      if (identical(_flushFuture, task)) _flushFuture = null;
    });
    return _flushFuture!;
  }

  Future<void> _runFlushLoop() async {
    await ensureLoaded();
    do {
      _flushAgainRequested = false;
      if (_disposed ||
          currentProvider == MirrorProvider.off ||
          _dirtyQueue.isEmpty) {
        break;
      }
      await _flushDirtyOnce();
    } while (_flushAgainRequested &&
        !_disposed &&
        currentProvider != MirrorProvider.off &&
        _dirtyQueue.isNotEmpty);
  }

  Future<void> _flushDirtyOnce() async {
    final provider = currentProvider;
    if (provider == MirrorProvider.off || _dirtyQueue.isEmpty) return;

    _isSyncing = true;
    _lastError = null;
    _scheduleNotify();

    final repo = repoProvider();
    final snapshot = List<MirrorDirtyEntry>.of(_dirtyQueue.values);
    var synced = 0;
    var failed = 0;
    String? firstError;

    try {
      final transport = await _prepareTransport(provider);
      final usedNoteTitlesByFolder = await _collectNoteTitleIndex(repo);

      for (final dirty in snapshot) {
        if (_disposed) break;
        try {
          final candidate = await _buildCandidateForDirty(
            repo,
            dirty,
            usedNoteTitlesByFolder: usedNoteTitlesByFolder,
          );
          if (candidate == null) {
            // Item was deleted or trashed locally; drop from dirty queue.
            _dirtyQueue.remove(dirty.key);
            continue;
          }
          final outcome = await _mirrorCandidate(
            provider: provider,
            transport: transport,
            candidate: candidate,
          );
          if (outcome.uploaded || outcome.updated) {
            synced++;
          }
          _dirtyQueue.remove(dirty.key);
        } catch (err) {
          failed++;
          final msg = _cleanErrorMessage(err);
          firstError ??= msg;
          _dirtyQueue[dirty.key] = dirty.copyWith(
            attempts: dirty.attempts + 1,
            lastError: msg,
          );
        }
      }

      if (failed == 0) {
        _isConnected = true;
        _lastError = null;
        if (synced > 0) {
          _lastSyncedAt = DateTime.now().toUtc();
          _lastStatusMessage = '已自动镜像同步 $synced 项';
        }
      } else {
        _lastError = firstError;
        _lastStatusMessage = '待重试 $failed 项：$firstError';
      }
      await _persistState();
    } catch (err) {
      final msg = _cleanErrorMessage(err);
      _lastError = msg;
      _lastStatusMessage = msg;
      for (final dirty in snapshot) {
        if (_dirtyQueue.containsKey(dirty.key)) {
          _dirtyQueue[dirty.key] = dirty.copyWith(
            attempts: dirty.attempts + 1,
            lastError: msg,
          );
        }
      }
      try {
        await _persistState();
      } catch (_) {}
    } finally {
      _isSyncing = false;
      _scheduleNotify();
    }
  }

  /// Scans the entire local vault (Notes + Mind Maps) and mirrors any new,
  /// modified, moved, or renamed items one-way to the selected cloud provider.
  ///
  /// When [forceFull] is `true` (default), scans all local notes and mind maps
  /// in addition to dirty entries, while still skipping items whose SHA-256
  /// content hash and remote mirror path are already up to date. Set
  /// [reuploadUnchanged] to `true` to re-push unchanged items as well.
  Future<MirrorSyncReport> syncAllNow({
    bool forceFull = true,
    bool reuploadUnchanged = false,
  }) async {
    await ensureLoaded();
    final startedAt = DateTime.now().toUtc();
    final provider = currentProvider;
    if (provider == MirrorProvider.off) {
      return MirrorSyncReport(
        provider: provider,
        scanned: 0,
        uploaded: 0,
        updated: 0,
        movedOrRenamed: 0,
        skipped: 0,
        failed: 0,
        startedAt: startedAt,
        finishedAt: DateTime.now().toUtc(),
      );
    }

    // Wait for any background flush to settle before starting full sync.
    if (_flushFuture != null) {
      try {
        await _flushFuture;
      } catch (_) {}
    }

    _isSyncing = true;
    _lastError = null;
    _scheduleNotify();

    var scanned = 0;
    var uploaded = 0;
    var updated = 0;
    var movedOrRenamed = 0;
    var skipped = 0;
    var failed = 0;
    final errors = <String>[];

    try {
      final transport = await _prepareTransport(provider);
      final repo = repoProvider();
      final candidates = forceFull
          ? await _collectAllCandidates(repo)
          : await _collectDirtyCandidates(repo);
      scanned = candidates.length;

      for (final candidate in candidates) {
        if (_disposed) break;
        try {
          final outcome = await _mirrorCandidate(
            provider: provider,
            transport: transport,
            candidate: candidate,
            forceUploadUnchanged: reuploadUnchanged,
          );
          if (outcome.uploaded) uploaded++;
          if (outcome.updated) updated++;
          if (outcome.movedOrRenamed) movedOrRenamed++;
          if (outcome.skipped) skipped++;

          // Remove matching dirty entries once synced or confirmed up to date.
          _dirtyQueue.remove(candidate.itemId);
          _dirtyQueue.remove('notePath:${candidate.localRelativePath}');
        } catch (err) {
          failed++;
          final msg = _cleanErrorMessage(err);
          errors.add('${candidate.title}: $msg');
        }
      }

      final finishedAt = DateTime.now().toUtc();
      final report = MirrorSyncReport(
        provider: provider,
        scanned: scanned,
        uploaded: uploaded,
        updated: updated,
        movedOrRenamed: movedOrRenamed,
        skipped: skipped,
        failed: failed,
        errors: List.unmodifiable(errors),
        startedAt: startedAt,
        finishedAt: finishedAt,
      );

      if (report.ok) {
        _isConnected = true;
        _lastSyncedAt = finishedAt;
        _lastError = null;
        _lastStatusMessage = report.summary(zh: true);
      } else {
        _lastError = errors.isNotEmpty ? errors.first : '同步失败';
        _lastStatusMessage = report.summary(zh: true);
      }
      await _persistState();
      return report;
    } catch (err) {
      final msg = _cleanErrorMessage(err);
      _lastError = msg;
      _lastStatusMessage = msg;
      await _persistState();
      return MirrorSyncReport(
        provider: provider,
        scanned: scanned,
        uploaded: uploaded,
        updated: updated,
        movedOrRenamed: movedOrRenamed,
        skipped: skipped,
        failed: failed > 0 ? failed : 1,
        errors: [msg, ...errors],
        startedAt: startedAt,
        finishedAt: DateTime.now().toUtc(),
      );
    } finally {
      _isSyncing = false;
      _scheduleNotify();
    }
  }

  /// Checks connectivity to the currently selected cloud mirror provider.
  Future<bool> checkConnection() async {
    await ensureLoaded();
    final provider = currentProvider;
    if (provider == MirrorProvider.off) {
      _isConnected = false;
      _lastError = null;
      _lastStatusMessage = '云端自动镜像已关闭';
      _scheduleNotify();
      return false;
    }

    try {
      final transport = await _prepareTransport(provider);
      switch (transport) {
        case _GoogleOAuthTransport(:final accessToken):
          final probe = await _googleClient.checkConnection(
            accessToken: accessToken,
          );
          if (probe.email.isNotEmpty &&
              _googleCreds.token != null &&
              probe.email != _googleCreds.token!.accountEmail) {
            _googleCreds = _GoogleCredentialBundle(
              clientSecret: _googleCreds.clientSecret,
              token: _googleCreds.token!.copyWith(accountEmail: probe.email),
            );
            await _saveGoogleCredentialBundle(_googleCreds);
          }
          _isConnected = probe.ok;
          _lastError = null;
          _lastStatusMessage = probe.email.isNotEmpty
              ? 'Google Drive 已连接（${probe.email}）'
              : 'Google Drive 已连接';
        case _CloudGlassTransport(:final client, :final rootPath):
          final status = await client.probeStatus();
          if (!status.reachable) {
            throw HttpException(
              status.message.isNotEmpty ? status.message : '无法连接 PureCloud',
            );
          }
          final mounted = await client.hasMountedRoot(rootPath);
          if (!mounted) {
            throw HttpException('PureCloud 未检测到目标网盘挂载：$rootPath');
          }
          if (provider == MirrorProvider.googleDrive) {
            _cloudGlassGdriveReady = true;
          }
          _isConnected = true;
          _lastError = null;
          _lastStatusMessage =
              '${provider.displayName(zh: true)} · PureCloud 通道已就绪';
        case _WebDavTransport(:final client):
          await client.checkConnection();
          _isConnected = true;
          _lastError = null;
          _lastStatusMessage =
              '${provider.displayName(zh: true)} · WebDAV 通道已连接';
      }
      _scheduleNotify();
      return _isConnected;
    } catch (err) {
      _isConnected = false;
      final msg = _cleanErrorMessage(err);
      _lastError = msg;
      _lastStatusMessage = msg;
      _scheduleNotify();
      return false;
    }
  }

  // --- Google OAuth & WebDAV private credential management ---

  /// Saves Google OAuth credentials: non-secret `clientId` persists in
  /// `AppSettings`; optional `clientSecret` is encrypted in app-private storage
  /// and never written to `app.json` or the Vault.
  Future<void> saveGoogleOAuthCredentials({
    required String clientId,
    String? clientSecret,
  }) async {
    await ensureLoaded();
    settings.googleDriveClientId = clientId.trim();
    await settings.save();
    if (clientSecret != null) {
      _googleCreds = _GoogleCredentialBundle(
        clientSecret: clientSecret.trim(),
        token: _googleCreds.token,
      );
      await _saveGoogleCredentialBundle(_googleCreds);
    }
    _scheduleNotify();
  }

  Future<GoogleOAuthStatus> getGoogleOAuthStatus({
    bool probeCloudGlass = false,
  }) async {
    await ensureLoaded();
    if (probeCloudGlass) {
      await _probeCloudGlassGdriveFallback();
    }
    return googleOAuthStatus;
  }

  /// Builds a Google OAuth 2.0 authorization URL for manual code copy/paste
  /// flows (works on both Windows and Android).
  Uri buildGoogleOAuthAuthorizeUrl({
    String? clientId,
    String redirectUri = GoogleDriveClient.manualRedirectUri,
    bool usePkce = true,
  }) {
    final resolvedId = (clientId ?? settings.googleDriveClientId).trim();
    if (resolvedId.isEmpty) {
      throw StateError('请先填写 Google OAuth Client ID');
    }
    String? challenge;
    String? state;
    if (usePkce) {
      _pendingPkceVerifier = GoogleDriveClient.generateCodeVerifier();
      challenge = GoogleDriveClient.computeCodeChallenge(_pendingPkceVerifier!);
      _pendingOAuthState = GoogleDriveClient.generateState();
      state = _pendingOAuthState;
    } else {
      _pendingPkceVerifier = null;
      _pendingOAuthState = null;
    }
    return _googleClient.buildAuthorizeUrl(
      clientId: resolvedId,
      redirectUri: redirectUri,
      codeChallenge: challenge,
      state: state,
    );
  }

  /// Launches desktop loopback OAuth (`http://127.0.0.1:<port>/callback`) and
  /// stores the resulting token securely in app-private storage.
  Future<GoogleOAuthStatus> startLoopbackOAuthSignIn({
    String? clientId,
    Duration timeout = const Duration(minutes: 3),
  }) async {
    await ensureLoaded();
    final resolvedId = (clientId ?? settings.googleDriveClientId).trim();
    if (resolvedId.isEmpty) {
      throw StateError('请先填写 Google OAuth Client ID');
    }
    if (resolvedId != settings.googleDriveClientId) {
      settings.googleDriveClientId = resolvedId;
      await settings.save();
    }
    final token = await _googleClient.startLoopbackSignIn(
      clientId: resolvedId,
      clientSecret: _googleCreds.clientSecret,
      openBrowser: (uri) async {
        if (browserLauncher != null) {
          await browserLauncher!(uri);
          return;
        }
        final launched = await launchUrl(
          uri,
          mode: LaunchMode.externalApplication,
        );
        if (!launched) {
          throw StateError('无法打开系统浏览器，请使用手动粘贴授权码模式完成授权');
        }
      },
      timeout: timeout,
    );
    _googleCreds = _GoogleCredentialBundle(
      clientSecret: _googleCreds.clientSecret,
      token: token,
    );
    await _saveGoogleCredentialBundle(_googleCreds);
    _isConnected = true;
    _lastError = null;
    _lastStatusMessage = token.accountEmail.isNotEmpty
        ? 'Google Drive 已授权（${token.accountEmail}）'
        : 'Google Drive 已授权';
    _scheduleNotify();
    return googleOAuthStatus;
  }

  /// Completes manual authorization by exchanging [code] (or a pasted full
  /// redirect URL containing `?code=...`) for an OAuth token bundle.
  Future<GoogleOAuthStatus> exchangeGoogleOAuthCode({
    required String code,
    String redirectUri = GoogleDriveClient.manualRedirectUri,
    String? clientId,
    String? codeVerifier,
  }) async {
    await ensureLoaded();
    final resolvedId = (clientId ?? settings.googleDriveClientId).trim();
    if (resolvedId.isEmpty) {
      throw StateError('请先填写 Google OAuth Client ID');
    }
    final extractedCode = _extractAuthorizationCode(code);
    if (extractedCode.isEmpty) {
      throw ArgumentError('授权码不能为空');
    }
    final token = await _googleClient.exchangeCode(
      clientId: resolvedId,
      clientSecret: _googleCreds.clientSecret,
      code: extractedCode,
      redirectUri: redirectUri,
      codeVerifier: codeVerifier ?? _pendingPkceVerifier,
    );
    _pendingPkceVerifier = null;
    _pendingOAuthState = null;
    _googleCreds = _GoogleCredentialBundle(
      clientSecret: _googleCreds.clientSecret,
      token: token,
    );
    await _saveGoogleCredentialBundle(_googleCreds);
    _isConnected = true;
    _lastError = null;
    _lastStatusMessage = token.accountEmail.isNotEmpty
        ? 'Google Drive 已授权（${token.accountEmail}）'
        : 'Google Drive 已授权';
    _scheduleNotify();
    return googleOAuthStatus;
  }

  Future<void> signOutGoogleDrive() async {
    await ensureLoaded();
    _googleCreds = _GoogleCredentialBundle(
      clientSecret: _googleCreds.clientSecret,
      token: null,
    );
    _googleClient.clearFolderCache();
    _googleFolderIds.clear();
    await _saveGoogleCredentialBundle(_googleCreds);
    await _persistState();
    if (currentProvider == MirrorProvider.googleDrive) {
      _isConnected = _cloudGlassGdriveReady;
      _lastStatusMessage = '已退出 Google Drive 授权';
    }
    _scheduleNotify();
  }

  Future<void> saveWebdavPassword(String password) async {
    await ensureLoaded();
    final trimmed = password.trim();
    final file = await _webdavSecretFile();
    if (trimmed.isEmpty) {
      if (await file.exists()) await file.delete();
      _hasWebdavPasswordCached = false;
    } else {
      await _writeProtectedBytes(
        file,
        utf8.encode(jsonEncode({'version': 1, 'password': trimmed})),
      );
      _hasWebdavPasswordCached = true;
    }
    _scheduleNotify();
  }

  Future<bool> hasWebdavPassword() async {
    await ensureLoaded();
    return _hasWebdavPasswordCached;
  }

  // --- Internal sync & mapping logic ---

  Future<void> _probeDomesticBridgeReady() async {
    try {
      final cfg = await _loadBridgeConfig();
      if (cfg == null || !cfg.usable) {
        if (!_disposed &&
            (currentProvider == MirrorProvider.aliyun ||
                currentProvider == MirrorProvider.quark) &&
            settings.cloudMirrorWebdavUrl.trim().isEmpty) {
          _isConnected = false;
          _scheduleNotify();
        }
        return;
      }
      final client = CloudGlassBridgeClient(
        config: cfg,
        httpClient: _httpClient,
      );
      final status = await client.probeStatus();
      if (!_disposed &&
          (currentProvider == MirrorProvider.aliyun ||
              currentProvider == MirrorProvider.quark) &&
          settings.cloudMirrorWebdavUrl.trim().isEmpty) {
        _isConnected = status.reachable;
        _scheduleNotify();
      }
    } catch (_) {}
  }

  Future<void> _probeCloudGlassGdriveFallback() async {
    try {
      final cfg = await _loadBridgeConfig();
      if (cfg == null || !cfg.usable) {
        _cloudGlassGdriveReady = false;
        return;
      }
      final client = CloudGlassBridgeClient(
        config: cfg,
        httpClient: _httpClient,
      );
      final status = await client.probeStatus();
      if (!status.reachable) {
        _cloudGlassGdriveReady = false;
        return;
      }
      _cloudGlassGdriveReady = await client.hasMountedRoot('/gdrive');
      if (currentProvider == MirrorProvider.googleDrive &&
          !googleOAuthStatus.signedIn) {
        _isConnected = _cloudGlassGdriveReady;
      }
      _scheduleNotify();
    } catch (_) {
      _cloudGlassGdriveReady = false;
    }
  }

  Future<_MirrorTransport> _prepareTransport(MirrorProvider provider) async {
    switch (provider) {
      case MirrorProvider.off:
        throw StateError('云端自动镜像同步已关闭');
      case MirrorProvider.googleDrive:
        final token = _googleCreds.token;
        final clientId = settings.googleDriveClientId.trim();
        if (token != null &&
            (token.hasAccessToken || token.hasRefreshToken)) {
          final validAccess = await _googleClient.ensureValidAccessToken(
            clientId: clientId,
            clientSecret: _googleCreds.clientSecret,
            currentToken: token,
            onTokenUpdated: (updated) async {
              _googleCreds = _GoogleCredentialBundle(
                clientSecret: _googleCreds.clientSecret,
                token: updated,
              );
              await _saveGoogleCredentialBundle(_googleCreds);
            },
          );
          return _GoogleOAuthTransport(accessToken: validAccess);
        }
        // Fallback: CloudGlass mounted `/gdrive`
        final cfg = await _loadBridgeConfig();
        if (cfg != null && cfg.usable) {
          final client = CloudGlassBridgeClient(
            config: cfg,
            httpClient: _httpClient,
          );
          final status = await client.probeStatus();
          if (status.reachable && await client.hasMountedRoot('/gdrive')) {
            _cloudGlassGdriveReady = true;
            return _CloudGlassTransport(
              client: client,
              rootPath: _googleCloudGlassFallbackRoot,
            );
          }
        }
        throw StateError(
          'Google Drive 尚未授权登录，且未检测到挂载 /gdrive 的 PureCloud 通道',
        );
      case MirrorProvider.aliyun:
      case MirrorProvider.quark:
        final webdavUrl = settings.cloudMirrorWebdavUrl.trim();
        if (webdavUrl.isNotEmpty) {
          final password = await _readWebdavPassword();
          return _WebDavTransport(
            client: _WebDavMirrorClient(
              baseUrl: webdavUrl,
              username: settings.cloudMirrorWebdavUsername.trim(),
              password: password,
              httpClient: _httpClient,
            ),
          );
        }
        final cfg = await _loadBridgeConfig();
        if (cfg == null || !cfg.usable) {
          throw StateError(
            '未检测到 PureCloud 桥接服务，请启动 PureCloud 或配置 WebDAV 端点',
          );
        }
        final client = CloudGlassBridgeClient(
          config: cfg,
          httpClient: _httpClient,
        );
        final rootPath = provider == MirrorProvider.aliyun
            ? normalizeMirrorRoot(
                settings.cloudMirrorAliyunRoot,
                fallback: '/aliyun/PureNote',
              )
            : normalizeMirrorRoot(
                settings.cloudMirrorQuarkRoot,
                fallback: '/quark/PureNote',
              );
        return _CloudGlassTransport(client: client, rootPath: rootPath);
    }
  }

  Future<CloudGlassBridgeConfig?> _loadBridgeConfig() async {
    if (bridgeConfigLoader != null) {
      return bridgeConfigLoader!();
    }
    return CloudGlassBridgeClient.loadSavedOrAutoDiscover();
  }

  Future<({bool uploaded, bool updated, bool movedOrRenamed, bool skipped})>
  _mirrorCandidate({
    required MirrorProvider provider,
    required _MirrorTransport transport,
    required _MirrorCandidate candidate,
    bool forceUploadUnchanged = false,
  }) async {
    final mapKey = _mappingKey(provider, candidate.itemId);
    final existing = _mappings[mapKey];
    final folderSegs = candidate.bookSegments;

    switch (transport) {
      case _GoogleOAuthTransport(:final accessToken):
        final folderPath = '/PureNote/${folderSegs.join('/')}';
        final targetRemotePath = '$folderPath/${candidate.title}';
        if (!forceUploadUnchanged &&
            existing != null &&
            existing.lastHash == candidate.contentHash &&
            existing.remotePath == targetRemotePath &&
            existing.driveId != null &&
            existing.driveId!.isNotEmpty) {
          return (
            uploaded: false,
            updated: false,
            movedOrRenamed: false,
            skipped: true,
          );
        }
        final result = await _googleClient.upsertGoogleDoc(
          title: candidate.title,
          folderPath: folderPath,
          markdownContent: candidate.markdown,
          accessToken: accessToken,
          existingFileId: existing?.driveId,
          existingParentId: existing?.remoteFolderId,
          previousTitle: existing?.remoteTitle,
          folderIdCache: _googleFolderIds,
        );
        final moved =
            result.movedOrRenamed ||
            (existing != null && existing.remotePath != targetRemotePath);
        _mappings[mapKey] = MirrorItemMapping(
          itemId: candidate.itemId,
          kind: candidate.kind,
          provider: provider,
          localRelativePath: candidate.localRelativePath,
          remotePath: targetRemotePath,
          remoteTitle: candidate.title,
          remoteFolderPath: folderPath,
          driveId: result.fileId,
          remoteFolderId: result.parentFolderId,
          lastHash: candidate.contentHash,
          updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
        );
        return (
          uploaded: result.created,
          updated: !result.created,
          movedOrRenamed: moved,
          skipped: false,
        );

      case _CloudGlassTransport(:final client, :final rootPath):
        final folderPath = '$rootPath/${folderSegs.join('/')}';
        final targetRemotePath = '$folderPath/${candidate.title}.md';
        if (!forceUploadUnchanged &&
            existing != null &&
            existing.lastHash == candidate.contentHash &&
            existing.remotePath == targetRemotePath) {
          return (
            uploaded: false,
            updated: false,
            movedOrRenamed: false,
            skipped: true,
          );
        }
        await client.ensureDirectoryPath(folderPath);
        await client.putSmallBytes(
          targetRemotePath,
          utf8.encode(candidate.markdown),
        );
        var moved = false;
        if (existing != null &&
            existing.remotePath.isNotEmpty &&
            existing.remotePath != targetRemotePath) {
          moved = true;
          try {
            await client.removePath(existing.remotePath);
          } catch (_) {
            // New file is already safely written; ignore cleanup error if old file was gone.
          }
        }
        final isNew = existing == null;
        _mappings[mapKey] = MirrorItemMapping(
          itemId: candidate.itemId,
          kind: candidate.kind,
          provider: provider,
          localRelativePath: candidate.localRelativePath,
          remotePath: targetRemotePath,
          remoteTitle: candidate.title,
          remoteFolderPath: folderPath,
          lastHash: candidate.contentHash,
          updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
        );
        return (
          uploaded: isNew,
          updated: !isNew,
          movedOrRenamed: moved,
          skipped: false,
        );

      case _WebDavTransport(:final client):
        final relFolderSegs = ['PureNote', ...folderSegs];
        final folderPath = '/${relFolderSegs.join('/')}';
        final targetRemotePath = '$folderPath/${candidate.title}.md';
        if (!forceUploadUnchanged &&
            existing != null &&
            existing.lastHash == candidate.contentHash &&
            existing.remotePath == targetRemotePath) {
          return (
            uploaded: false,
            updated: false,
            movedOrRenamed: false,
            skipped: true,
          );
        }
        await client.ensureDirectoryPath(relFolderSegs);
        await client.putMarkdown(
          relFolderSegs,
          '${candidate.title}.md',
          candidate.markdown,
        );
        var moved = false;
        if (existing != null &&
            existing.remotePath.isNotEmpty &&
            existing.remotePath != targetRemotePath) {
          moved = true;
          try {
            await client.deleteRelativePath(existing.remotePath);
          } catch (_) {
            // Best-effort cleanup of stale path after writing new path.
          }
        }
        final isNew = existing == null;
        _mappings[mapKey] = MirrorItemMapping(
          itemId: candidate.itemId,
          kind: candidate.kind,
          provider: provider,
          localRelativePath: candidate.localRelativePath,
          remotePath: targetRemotePath,
          remoteTitle: candidate.title,
          remoteFolderPath: folderPath,
          lastHash: candidate.contentHash,
          updatedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
        );
        return (
          uploaded: isNew,
          updated: !isNew,
          movedOrRenamed: moved,
          skipped: false,
        );
    }
  }

  Future<List<_MirrorCandidate>> _collectAllCandidates(
    VaultRepository repo,
  ) async {
    await repo.ensureIndex();
    final entries = await repo.recent();
    final treeNodes = _readTreeNodesMap(repo);

    final candidates = <_MirrorCandidate>[];
    final usedNamesByFolder = <String, Set<String>>{};

    for (final entry in entries) {
      if (entry.kind != EntryKind.markdown &&
          entry.kind != EntryKind.text &&
          entry.kind != EntryKind.docx) {
        continue;
      }
      final candidate = await _buildNoteCandidate(
        repo: repo,
        relativePath: entry.relativePath,
        fallbackTitle: entry.title,
        hintedNoteId: entry.id,
        treeNodes: treeNodes,
        usedNamesByFolder: usedNamesByFolder,
      );
      if (candidate != null) {
        candidates.add(candidate);
      }
    }

    final mindSnap = await MindMapStore(repo.fs).load(includeTrashed: false);
    for (final doc in mindSnap.maps) {
      final candidate = _buildMindMapCandidate(
        doc,
        usedNamesByFolder: usedNamesByFolder,
      );
      candidates.add(candidate);
    }

    return candidates;
  }

  Future<List<_MirrorCandidate>> _collectDirtyCandidates(
    VaultRepository repo,
  ) async {
    final usedNoteTitlesByFolder = await _collectNoteTitleIndex(repo);
    final candidates = <_MirrorCandidate>[];
    for (final dirty in _dirtyQueue.values) {
      final c = await _buildCandidateForDirty(
        repo,
        dirty,
        usedNoteTitlesByFolder: usedNoteTitlesByFolder,
      );
      if (c != null) candidates.add(c);
    }
    return candidates;
  }

  Future<Map<String, Set<String>>> _collectNoteTitleIndex(
    VaultRepository repo,
  ) async {
    final map = <String, Set<String>>{};
    try {
      await repo.ensureIndex();
      for (final entry in await repo.recent()) {
        if (entry.kind != EntryKind.markdown &&
            entry.kind != EntryKind.text &&
            entry.kind != EntryKind.docx) {
          continue;
        }
        final folderKey = mirrorBookSegments(entry.notebook).join('/');
        final title = sanitizeMirrorSegment(entry.title);
        (map[folderKey] ??= <String>{}).add(title.toLowerCase());
      }
    } catch (_) {}
    return map;
  }

  Future<_MirrorCandidate?> _buildCandidateForDirty(
    VaultRepository repo,
    MirrorDirtyEntry dirty, {
    required Map<String, Set<String>> usedNoteTitlesByFolder,
  }) async {
    if (dirty.kind == MirrorItemKind.mindmap) {
      final id = dirty.mindMapId ??
          (dirty.itemId != null && dirty.itemId!.startsWith('mindmap:')
              ? dirty.itemId!.substring('mindmap:'.length)
              : '');
      if (id.isEmpty) return null;
      final doc = await MindMapStore(repo.fs).read(id);
      if (doc == null || doc.isTrashed) return null;
      final copy = {
        for (final e in usedNoteTitlesByFolder.entries)
          e.key: Set<String>.of(e.value),
      };
      return _buildMindMapCandidate(doc, usedNamesByFolder: copy);
    }

    final rel = dirty.relativePath;
    if (rel == null || rel.isEmpty) return null;
    if (!await repo.fs.exists(rel)) return null;
    final treeNodes = _readTreeNodesMap(repo);
    final hintedId = dirty.itemId != null && dirty.itemId!.startsWith('note:')
        ? dirty.itemId!.substring('note:'.length)
        : null;
    return _buildNoteCandidate(
      repo: repo,
      relativePath: rel,
      hintedNoteId: hintedId,
      treeNodes: treeNodes,
    );
  }

  Future<_MirrorCandidate?> _buildNoteCandidate({
    required VaultRepository repo,
    required String relativePath,
    String? fallbackTitle,
    String? hintedNoteId,
    required Map<String, String> treeNodes,
    Map<String, Set<String>>? usedNamesByFolder,
  }) async {
    final cleanPath = _safeNormalizeRelative(relativePath);
    if (cleanPath.isEmpty || !await repo.fs.exists(cleanPath)) return null;

    final kind = kindOf(cleanPath);
    if (kind != EntryKind.markdown &&
        kind != EntryKind.text &&
        kind != EntryKind.docx) {
      return null;
    }

    final notebook = libraryParent(cleanPath);
    final bookSegs = mirrorBookSegments(notebook);
    final fileStem = _fileStem(cleanPath);

    var resolvedTitle = (fallbackTitle ?? '').trim().isNotEmpty
        ? fallbackTitle!.trim()
        : fileStem;
    var resolvedNoteId = (hintedNoteId ?? '').trim();
    late final String markdownBody;

    if (kind == EntryKind.markdown) {
      final raw = await repo.fs.readString(cleanPath);
      final parsed = parseNoteSource(raw);
      final fieldTitle = (parsed.fields['title'] ?? '').trim();
      if (fieldTitle.isNotEmpty) resolvedTitle = fieldTitle;
      final fieldId = (parsed.fields['id'] ?? '').trim();
      if (fieldId.isNotEmpty) resolvedNoteId = fieldId;
      markdownBody = _composeReadableMarkdown(
        title: resolvedTitle,
        body: parsed.rawBody,
      );
    } else if (kind == EntryKind.text) {
      final raw = await repo.fs.readString(cleanPath);
      markdownBody = _composeReadableMarkdown(title: resolvedTitle, body: raw);
    } else {
      final bytes = Uint8List.fromList(await repo.fs.readBytes(cleanPath));
      final docx = readDocx(bytes);
      final extracted = !docx.corrupt && docx.blocks.isNotEmpty
          ? writeMarkdown(docx.blocks)
          : docx.preview;
      markdownBody = _composeReadableMarkdown(
        title: resolvedTitle,
        body: extracted,
      );
    }

    if (resolvedNoteId.isEmpty) {
      final treeId = treeNodes[cleanPath];
      if (treeId != null && treeId.isNotEmpty) {
        resolvedNoteId = treeId;
      }
    }
    if (resolvedNoteId.isEmpty) {
      final existingByPath = _findMappingForNote(
        provider: currentProvider,
        itemId: null,
        relativePath: cleanPath,
      );
      if (existingByPath != null && existingByPath.itemId.startsWith('note:')) {
        resolvedNoteId = existingByPath.itemId.substring('note:'.length);
      }
    }
    final itemId = resolvedNoteId.isNotEmpty
        ? 'note:$resolvedNoteId'
        : 'note:path:${sha256Text(cleanPath).substring(0, 16)}';

    var safeTitle = sanitizeMirrorSegment(resolvedTitle);
    if (usedNamesByFolder != null) {
      final folderKey = bookSegs.join('/');
      final used = usedNamesByFolder.putIfAbsent(folderKey, () => <String>{});
      if (!used.add(safeTitle.toLowerCase())) {
        final suffix = sha256Text(itemId).substring(0, 4);
        safeTitle = sanitizeMirrorSegment('$safeTitle ($suffix)');
        used.add(safeTitle.toLowerCase());
      }
    }

    return _MirrorCandidate(
      itemId: itemId,
      kind: MirrorItemKind.note,
      localRelativePath: cleanPath,
      bookSegments: bookSegs,
      title: safeTitle,
      markdown: markdownBody,
      contentHash: sha256Text(markdownBody),
    );
  }

  _MirrorCandidate _buildMindMapCandidate(
    MindMapDocument doc, {
    required Map<String, Set<String>> usedNamesByFolder,
  }) {
    final bookSegs = mirrorBookSegments(doc.bookPath);
    final folderKey = bookSegs.join('/');
    final used = usedNamesByFolder.putIfAbsent(folderKey, () => <String>{});

    var safeTitle = sanitizeMirrorSegment(doc.title, fallback: '未命名思维导图');
    if (used.contains(safeTitle.toLowerCase())) {
      safeTitle = sanitizeMirrorSegment('$safeTitle（思维导图）');
      if (used.contains(safeTitle.toLowerCase())) {
        final suffix = doc.id.length >= 4 ? doc.id.substring(0, 4) : doc.id;
        safeTitle = sanitizeMirrorSegment('$safeTitle ($suffix)');
      }
    }
    used.add(safeTitle.toLowerCase());

    final outline = exportMindMapForAiMarkdown(doc, includeNodeMeta: false);
    return _MirrorCandidate(
      itemId: 'mindmap:${doc.id}',
      kind: MirrorItemKind.mindmap,
      localRelativePath: MindMapStore.path(doc.id),
      bookSegments: bookSegs,
      title: safeTitle,
      markdown: outline,
      contentHash: sha256Text(outline),
    );
  }

  Map<String, String> _readTreeNodesMap(VaultRepository repo) {
    final rawNodes = repo.tree.raw['nodes'];
    if (rawNodes is! Map) return const {};
    return {
      for (final e in rawNodes.entries)
        if (e.key is String && e.value is String) e.key as String: e.value as String,
    };
  }

  MirrorItemMapping? _findMappingForNote({
    required MirrorProvider provider,
    required String? itemId,
    required String relativePath,
  }) {
    if (itemId != null && itemId.isNotEmpty) {
      final direct = _mappings[_mappingKey(provider, itemId)];
      if (direct != null) return direct;
    }
    for (final m in _mappings.values) {
      if (m.provider == provider &&
          m.kind == MirrorItemKind.note &&
          m.localRelativePath == relativePath) {
        return m;
      }
    }
    return null;
  }

  String _composeReadableMarkdown({
    required String title,
    required String body,
  }) {
    final normalized = body.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
    final cleanTitle = title.trim();
    if (normalized.isEmpty) {
      return cleanTitle.isEmpty ? '\n' : '# $cleanTitle\n';
    }
    if (cleanTitle.isNotEmpty && !normalized.startsWith('# ')) {
      return '# $cleanTitle\n\n$normalized\n';
    }
    return '$normalized\n';
  }

  // --- App-private storage helpers ---

  Future<Directory> _resolveMirrorDir() async {
    final sandboxDir =
        Platform.environment['PURENOTE_SANDBOX_DIR']?.trim() ?? '';
    final base = supportDirProvider != null
        ? await supportDirProvider!()
        : (sandboxDir.isNotEmpty
              ? Directory(p.join(sandboxDir, 'config'))
              : await getApplicationSupportDirectory());
    final dir = Directory(p.join(base.path, 'purenote_mirror'));
    await dir.create(recursive: true);
    return dir;
  }

  Future<File> _stateFile() async {
    final dir = await _resolveMirrorDir();
    final vaultKey = vaultKeyOverride ?? repoProvider().fs.label;
    final hash = sha256Text(vaultKey).substring(0, 16);
    return File(p.join(dir.path, 'state_$hash.json'));
  }

  Future<File> _googleCredFile() async {
    final dir = await _resolveMirrorDir();
    return File(p.join(dir.path, 'credentials', 'google_oauth.dat'));
  }

  Future<File> _webdavSecretFile() async {
    final dir = await _resolveMirrorDir();
    return File(p.join(dir.path, 'credentials', 'webdav_secret.dat'));
  }

  Future<void> _persistState() {
    final previous = _persistTail ?? Future<void>.value();
    final next = previous.then((_) async {
      final file = await _stateFile();
      await file.parent.create(recursive: true);
      final payload = {
        'version': 1,
        'lastSyncedAtMs': _lastSyncedAt?.millisecondsSinceEpoch ?? 0,
        'lastStatusMessage': _lastStatusMessage,
        'googleFolderIds': _googleFolderIds,
        'mappings': {
          for (final e in _mappings.entries) e.key: e.value.toJson(),
        },
        'dirty': [for (final d in _dirtyQueue.values) d.toJson()],
      };
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(jsonEncode(payload), flush: true);
      await tmp.rename(file.path);
    });
    _persistTail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<void> _loadCredentials() async {
    try {
      final gFile = await _googleCredFile();
      if (await gFile.exists()) {
        final plain = await _readProtectedBytes(gFile);
        if (plain != null && plain.isNotEmpty) {
          _googleCreds = _GoogleCredentialBundle.fromJson(
            jsonDecode(utf8.decode(plain)),
          );
        }
      }
    } catch (_) {
      _googleCreds = const _GoogleCredentialBundle();
    }

    try {
      final wFile = await _webdavSecretFile();
      if (await wFile.exists()) {
        final pwd = await _readWebdavPassword();
        _hasWebdavPasswordCached = pwd.isNotEmpty;
      } else {
        _hasWebdavPasswordCached = false;
      }
    } catch (_) {
      _hasWebdavPasswordCached = false;
    }
  }

  Future<void> _saveGoogleCredentialBundle(_GoogleCredentialBundle bundle) async {
    final file = await _googleCredFile();
    if (bundle.clientSecret.isEmpty && bundle.token == null) {
      if (await file.exists()) await file.delete();
      return;
    }
    await _writeProtectedBytes(file, utf8.encode(jsonEncode(bundle.toJson())));
  }

  Future<String> _readWebdavPassword() async {
    final file = await _webdavSecretFile();
    if (!await file.exists()) return '';
    final plain = await _readProtectedBytes(file);
    if (plain == null || plain.isEmpty) return '';
    try {
      final decoded = jsonDecode(utf8.decode(plain));
      if (decoded is Map && decoded['password'] is String) {
        return (decoded['password'] as String).trim();
      }
    } catch (_) {}
    return '';
  }

  bool get _shouldUseDpapi => useDpapiOverride ?? Platform.isWindows;

  Future<void> _writeProtectedBytes(File file, List<int> plainBytes) async {
    await file.parent.create(recursive: true);
    final plain = Uint8List.fromList(plainBytes);
    Uint8List outBytes;
    if (_shouldUseDpapi) {
      try {
        final protected = protectData(plain);
        outBytes = Uint8List.fromList([...utf8.encode(_dpapiMagic), ...protected]);
      } catch (_) {
        outBytes = Uint8List.fromList([...utf8.encode(_privateMagic), ...plain]);
      }
    } else {
      outBytes = Uint8List.fromList([...utf8.encode(_privateMagic), ...plain]);
    }
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(outBytes, flush: true);
    await tmp.rename(file.path);
  }

  Future<Uint8List?> _readProtectedBytes(File file) async {
    final raw = await file.readAsBytes();
    if (raw.length <= 6) return null;
    final header = utf8.decode(raw.sublist(0, 6), allowMalformed: true);
    final body = Uint8List.sublistView(raw, 6);
    if (header == _dpapiMagic) {
      return unprotectData(body);
    }
    if (header == _privateMagic) {
      return body;
    }
    return null;
  }

  static String _mappingKey(MirrorProvider provider, String itemId) =>
      '${provider.storageValue}::$itemId';

  static String _safeNormalizeRelative(String raw) {
    try {
      return normalizeVaultRelative(raw.trim());
    } catch (_) {
      return '';
    }
  }

  static String _fileStem(String relativePath) {
    final name = relativePath.split('/').last;
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  static String _extractAuthorizationCode(String rawInput) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.contains('://') || trimmed.contains('code=')) {
      final parsed = Uri.tryParse(trimmed);
      final fromUri = parsed?.queryParameters['code'];
      if (fromUri != null && fromUri.trim().isNotEmpty) {
        return fromUri.trim();
      }
      final match = RegExp(r'[?&]code=([^&\s]+)').firstMatch(trimmed);
      if (match != null) {
        return Uri.decodeQueryComponent(match.group(1)!).trim();
      }
    }
    return trimmed;
  }

  static String _cleanErrorMessage(Object err) {
    if (err is GoogleDriveApiException) return err.message;
    if (err is HttpException) return err.message;
    if (err is StateError) return err.message;
    return '$err'
        .replaceFirst('Bad state: ', '')
        .replaceFirst('HttpException: ', '');
  }

  void _scheduleNotify() {
    if (_disposed) return;
    Future<void>.microtask(() {
      if (!_disposed) notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    if (_ownsGoogleClient) _googleClient.close();
    if (_ownsHttpClient) _httpClient.close(force: false);
    super.dispose();
  }
}

sealed class _MirrorTransport {
  const _MirrorTransport();
}

class _GoogleOAuthTransport extends _MirrorTransport {
  const _GoogleOAuthTransport({required this.accessToken});
  final String accessToken;
}

class _CloudGlassTransport extends _MirrorTransport {
  const _CloudGlassTransport({
    required this.client,
    required this.rootPath,
  });
  final CloudGlassBridgeClient client;
  final String rootPath;
}

class _WebDavTransport extends _MirrorTransport {
  const _WebDavTransport({required this.client});
  final _WebDavMirrorClient client;
}

/// Lightweight standard WebDAV (`MKCOL` / `PUT` / `DELETE` / `OPTIONS`) client
/// backed exclusively by `dart:io` `HttpClient` for Aliyun / Quark WebDAV.
class _WebDavMirrorClient {
  _WebDavMirrorClient({
    required String baseUrl,
    required this.username,
    required this.password,
    required this.httpClient,
  }) : baseUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');

  final String baseUrl;
  final String username;
  final String password;
  final HttpClient httpClient;
  final Set<String> _createdDirs = {};

  Uri _uriForSegments(List<String> segments, {bool trailingSlash = false}) {
    final encoded = segments.map(Uri.encodeComponent).join('/');
    final suffix = encoded.isEmpty
        ? (trailingSlash ? '/' : '')
        : '/$encoded${trailingSlash ? '/' : ''}';
    return Uri.parse('$baseUrl$suffix');
  }

  void _attachAuth(HttpClientRequest req) {
    if (username.isEmpty && password.isEmpty) return;
    final basic = base64Encode(utf8.encode('$username:$password'));
    req.headers.set(HttpHeaders.authorizationHeader, 'Basic $basic');
  }

  Future<void> checkConnection() async {
    final uri = Uri.parse('$baseUrl/');
    final req = await httpClient
        .openUrl('OPTIONS', uri)
        .timeout(const Duration(seconds: 15));
    _attachAuth(req);
    final resp = await req.close().timeout(const Duration(seconds: 15));
    await resp.drain<void>();
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw HttpException('WebDAV 认证失败（HTTP ${resp.statusCode}）');
    }
    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return;
    }
    // Fallback to PROPFIND Depth: 0 for servers that disallow OPTIONS.
    final propReq = await httpClient
        .openUrl('PROPFIND', uri)
        .timeout(const Duration(seconds: 15));
    _attachAuth(propReq);
    propReq.headers.set('Depth', '0');
    final propResp = await propReq.close().timeout(const Duration(seconds: 15));
    await propResp.drain<void>();
    if (propResp.statusCode == 401 || propResp.statusCode == 403) {
      throw HttpException('WebDAV 认证失败（HTTP ${propResp.statusCode}）');
    }
    if (propResp.statusCode < 200 || propResp.statusCode >= 300) {
      throw HttpException('WebDAV 连接检查失败（HTTP ${propResp.statusCode}）');
    }
  }

  Future<void> ensureDirectoryPath(List<String> segments) async {
    final built = <String>[];
    for (final seg in segments) {
      built.add(seg);
      final key = built.join('/');
      if (_createdDirs.contains(key)) continue;
      final uri = _uriForSegments(built, trailingSlash: true);
      final req = await httpClient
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
        _createdDirs.add(key);
        continue;
      }
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        throw HttpException('WebDAV 认证或权限失败（HTTP ${resp.statusCode}）');
      }
      throw HttpException('WebDAV 创建目录失败（HTTP ${resp.statusCode}）: /$key');
    }
  }

  Future<void> putMarkdown(
    List<String> folderSegments,
    String fileName,
    String markdown,
  ) async {
    final uri = _uriForSegments([...folderSegments, fileName]);
    final bytes = utf8.encode(markdown);
    final req = await httpClient
        .openUrl('PUT', uri)
        .timeout(const Duration(seconds: 30));
    _attachAuth(req);
    req.headers.set(
      HttpHeaders.contentTypeHeader,
      'text/markdown; charset=utf-8',
    );
    req.contentLength = bytes.length;
    req.add(bytes);
    final resp = await req.close().timeout(const Duration(seconds: 30));
    await resp.drain<void>();
    if (resp.statusCode != 200 &&
        resp.statusCode != 201 &&
        resp.statusCode != 204) {
      throw HttpException('WebDAV 写入失败（HTTP ${resp.statusCode}）');
    }
  }

  Future<void> deleteRelativePath(String relativePath) async {
    final segments = relativePath
        .replaceAll('\\', '/')
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (segments.isEmpty) return;
    final uri = _uriForSegments(segments);
    final req = await httpClient
        .openUrl('DELETE', uri)
        .timeout(const Duration(seconds: 20));
    _attachAuth(req);
    final resp = await req.close().timeout(const Duration(seconds: 20));
    await resp.drain<void>();
    if (resp.statusCode != 200 &&
        resp.statusCode != 204 &&
        resp.statusCode != 404) {
      throw HttpException('WebDAV 删除旧文件失败（HTTP ${resp.statusCode}）');
    }
  }
}
