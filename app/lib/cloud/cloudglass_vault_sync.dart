import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import '../calendar/calendar_store.dart';
import '../markdown/markdown_codec.dart';
import '../mindmap/mindmap_store.dart';
import '../release_info.dart';
import '../settings/app_settings.dart';
import '../settings/home_motto_pref.dart';
import '../util/hash.dart';
import '../util/ids.dart';
import '../vault/directory_vault_fs.dart';
import '../vault/library_tree.dart';
import '../vault/vault_changes.dart';
import '../vault/vault_fs.dart';
import '../vault/vault_repository.dart';
import 'cloudglass_bridge.dart';
import 'purenote_cloud_backend.dart';

class CloudSyncFileEntry {
  const CloudSyncFileEntry({
    required this.sha256,
    required this.size,
    required this.modifiedMs,
  });

  final String sha256;
  final int size;
  final int modifiedMs;

  Map<String, dynamic> toJson() => {
    'sha256': sha256,
    'size': size,
    'modifiedMs': modifiedMs,
  };

  static CloudSyncFileEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final sha = raw['sha256'];
    if (sha is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(sha)) {
      return null;
    }
    return CloudSyncFileEntry(
      sha256: sha,
      size: (raw['size'] as num?)?.toInt() ?? 0,
      modifiedMs: (raw['modifiedMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class CloudSyncFileMetaCacheEntry {
  const CloudSyncFileMetaCacheEntry({
    required this.size,
    required this.modifiedMs,
    required this.sha256,
    int? syncedSize,
  }) : syncedSize = syncedSize ?? size;

  final int size;
  final int modifiedMs;
  final String sha256;
  final int syncedSize;

  Map<String, dynamic> toJson() => {
    'size': size,
    'modifiedMs': modifiedMs,
    'sha256': sha256,
    if (syncedSize != size) 'syncedSize': syncedSize,
  };

  static CloudSyncFileMetaCacheEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final sha = raw['sha256'];
    final size = (raw['size'] as num?)?.toInt();
    final mod = (raw['modifiedMs'] as num?)?.toInt();
    if (sha is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(sha) ||
        size == null ||
        size < 0 ||
        mod == null) {
      return null;
    }
    final synced = (raw['syncedSize'] as num?)?.toInt() ?? size;
    return CloudSyncFileMetaCacheEntry(
      size: size,
      modifiedMs: mod,
      sha256: sha,
      syncedSize: synced,
    );
  }
}

/// Non-sensitive cross-device appearance preferences stored inside the vault
/// (`.recording/app-appearance-sync.json`), strictly stripped of local paths & secrets.
abstract final class VaultAppearanceSync {
  static const String path = '.recording/app-appearance-sync.json';

  static bool isNonDefaultAppearance(AppSettings settings) {
    return settings.theme != 'system' ||
        (settings.accent != 'obsidian' && settings.accent != 'mono') ||
        settings.accentHex.trim().isNotEmpty ||
        settings.glassEffects != 'light' ||
        (settings.fontScale - 1.0).abs() > 0.001 ||
        settings.language != 'system' ||
        settings.homeMotto != const HomeMottoPref();
  }

  static Map<String, dynamic> extractFields(AppSettings settings) => {
    'theme': settings.theme,
    'accent': settings.accent,
    'accentHex': settings.accentHex,
    'glassEffects': settings.glassEffects,
    'fontScale': double.parse(settings.fontScale.toStringAsFixed(3)),
    'language': settings.language,
    'homeMotto': settings.homeMotto.toJson(),
  };

  static bool _sameAppearanceFields(
    Map<String, dynamic> a,
    Map<String, dynamic> b,
  ) {
    return jsonEncode(a) == jsonEncode(b);
  }

  /// Exports current `AppSettings` appearance fields into `.recording/app-appearance-sync.json`
  /// when modified (or when [forceCreate] is true and file is missing).
  static Future<bool> exportFromSettings(
    VaultFs fs,
    AppSettings settings, {
    bool forceCreate = false,
    bool bumpVaultChange = false,
  }) async {
    try {
      final currentFields = extractFields(settings);
      final exists = await fs.exists(path);
      if (exists) {
        try {
          final existingRaw = jsonDecode(await fs.readString(path));
          if (existingRaw is Map) {
            final existingFields = <String, dynamic>{
              'theme': existingRaw['theme'] ?? 'system',
              'accent': existingRaw['accent'] ?? 'obsidian',
              'accentHex': existingRaw['accentHex'] ?? '',
              'glassEffects': existingRaw['glassEffects'] ?? 'light',
              'fontScale': existingRaw['fontScale'] is num
                  ? double.parse(
                      (existingRaw['fontScale'] as num)
                          .toDouble()
                          .toStringAsFixed(3),
                    )
                  : 1.0,
              'language': existingRaw['language'] ?? 'system',
              'homeMotto': HomeMottoPref.fromJson(
                existingRaw['homeMotto'],
              ).toJson(),
            };
            if (_sameAppearanceFields(currentFields, existingFields)) {
              return false;
            }
          }
        } catch (_) {}
      } else if (!forceCreate) {
        return false;
      }

      await fs.ensureDir('.recording');
      final payload = <String, dynamic>{
        'schema': 1,
        'updatedAtMs': DateTime.now().millisecondsSinceEpoch,
        ...currentFields,
      };
      await fs.writeStringAtomic(path, jsonEncode(payload));
      if (bumpVaultChange) {
        VaultChanges.bump(fs);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Applies `.recording/app-appearance-sync.json` onto [settings].
  /// Returns `true` if any visible appearance field changed.
  static Future<bool> applyToSettings(
    VaultFs fs,
    AppSettings settings,
  ) async {
    try {
      if (!await fs.exists(path)) return false;
      final raw = jsonDecode(await fs.readString(path));
      if (raw is! Map) return false;
      final schema = raw['schema'];
      if (schema != null && schema is int && schema > 1) return false;

      var changed = false;
      final nextTheme = raw['theme'];
      if (nextTheme is String &&
          const {'system', 'light', 'dark'}.contains(nextTheme) &&
          settings.theme != nextTheme) {
        settings.theme = nextTheme;
        changed = true;
      }
      final nextAccent = raw['accent'];
      if (nextAccent is String &&
          nextAccent.trim().isNotEmpty &&
          settings.accent != nextAccent.trim()) {
        settings.accent = nextAccent.trim();
        changed = true;
      }
      final nextHex = raw['accentHex'];
      if (nextHex is String && settings.accentHex != nextHex.trim()) {
        settings.accentHex = nextHex.trim();
        changed = true;
      }
      final nextGlass = raw['glassEffects'];
      if (nextGlass is String &&
          const {'full', 'light', 'reduced'}.contains(nextGlass) &&
          settings.glassEffects != nextGlass) {
        settings.glassEffects = nextGlass;
        changed = true;
      }
      final nextScale = raw['fontScale'];
      if (nextScale is num && nextScale.isFinite) {
        final clamped = nextScale.toDouble().clamp(0.8, 1.4);
        if ((settings.fontScale - clamped).abs() > 0.001) {
          settings.fontScale = clamped;
          changed = true;
        }
      }
      final nextLang = raw['language'];
      if (nextLang is String &&
          const {'system', 'zh', 'en'}.contains(nextLang) &&
          settings.language != nextLang) {
        settings.language = nextLang;
        changed = true;
      }
      if (raw['homeMotto'] is Map) {
        final nextMotto = HomeMottoPref.fromJson(raw['homeMotto']);
        if (settings.homeMotto != nextMotto) {
          settings.homeMotto = nextMotto;
          changed = true;
        }
      }
      return changed;
    } catch (_) {
      return false;
    }
  }
}

class CloudGlassSyncReport {
  const CloudGlassSyncReport({
    required this.notesRoot,
    required this.uploaded,
    required this.downloaded,
    required this.conflictsSaved,
    required this.archivedToTrash,
    required this.emptyDirsSynced,
    required this.totalFiles,
    this.changedPaths = const [],
    this.skippedLargeFiles = const [],
    this.deferredModifiedFiles = const [],
    this.manifestRevision = 0,
    this.manifestUpdatedAtMs = 0,
    this.metaCacheHits = 0,
  });

  final String notesRoot;
  final int uploaded;
  final int downloaded;
  final int conflictsSaved;
  final int archivedToTrash;
  final int emptyDirsSynced;
  final int totalFiles;
  final List<String> changedPaths;
  final List<String> skippedLargeFiles;
  final List<String> deferredModifiedFiles;
  final int manifestRevision;
  final int manifestUpdatedAtMs;
  final int metaCacheHits;

  bool get hasDeferredChanges => deferredModifiedFiles.isNotEmpty;

  bool get hasLocalMutations =>
      changedPaths.isNotEmpty ||
      downloaded > 0 ||
      conflictsSaved > 0 ||
      archivedToTrash > 0 ||
      emptyDirsSynced > 0;

  bool get affectsAppAppearance =>
      changedPaths.any(isAppearancePath);

  bool get affectsCalendar =>
      changedPaths.any(isCalendarPath);

  bool get affectsFocus =>
      changedPaths.any(isFocusPath);

  bool get affectsAiChatsOrProjects =>
      changedPaths.any(isAiChatOrProjectPath);

  bool get affectsLibrary =>
      emptyDirsSynced > 0 || changedPaths.any(isLibraryPath);

  static bool isAppearancePath(String p) =>
      p == VaultAppearanceSync.path || p == '.recording/settings.json';

  static bool isCalendarPath(String p) =>
      p.startsWith('.recording/calendar/');

  static bool isFocusPath(String p) =>
      p.startsWith('.recording/focus/');

  static bool isAiChatOrProjectPath(String p) =>
      p.startsWith('.recording/projects/') ||
      p.startsWith('.recording/chats/') ||
      p == '.recording/current-chat.json';

  static bool isLibraryPath(String p) {
    if (!p.startsWith('.recording/')) return true;
    return p == LibraryTree.path ||
        p == '.recording/meta.json' ||
        p == '.recording/appearance.json' ||
        p.startsWith('.recording/mindmaps/') ||
        p.startsWith('.recording/pdf/') ||
        p.startsWith('.recording/annotations/') ||
        p.startsWith('.recording/note-image-layout/') ||
        p.startsWith('.recording/covers/');
  }
}

/// Incremental, content-addressed 3-way vault synchronization over PureCloud
/// Companion Bridge (`purenote_root`, default `/gdrive/PureSeries/PureNote`).
///
/// Key guarantees:
/// - Zero-read `(size, modifiedMs) -> sha256` metadata cache in
///   `.recording/cache/cloudglass_sync_state.json` so multi-hundred-MB PDFs
///   are never read into memory when unchanged.
/// - Strict `200 MB` single-file auto-upload ceiling (`maxAutoUploadBytes`):
///   files `> 200 MB` are gracefully skipped and recorded in `skippedLargeFiles`
///   without blocking notes, calendar, or normal attachments.
/// - Re-reads remote manifest right before commit to losslessly merge concurrent
///   peer updates without overwriting another device's newly committed entries.
/// - Protects `activeEditingPath` when an editor holds unsaved changes so a
///   background pull never rewrites the file underneath the editor (`SaveConflict`).
class CloudGlassVaultSync {
  CloudGlassVaultSync({
    required this.fs,
    CloudGlassBridgeClient? client,
    PureNoteCloudBackend? backend,
    this.appSettings,
  }) : assert(
         client != null || backend != null,
         'Either client or backend must be provided to CloudGlassVaultSync',
       ),
       backend = backend ?? PureCloudBridgeBackend(client!);

  final VaultFs fs;
  final PureNoteCloudBackend backend;
  final AppSettings? appSettings;

  static const manifestFileName = '_recording_sync_manifest.json';
  static const localBaseStatePath = '.recording/cache/cloudglass_sync_state.json';

  /// User-mandated 200 MB auto-upload ceiling per file (`209,715,200` bytes).
  static const int maxAutoUploadBytes = 200 * 1024 * 1024;

  /// Returns true when this vault has completed at least one PureCloud sync.
  static Future<bool> hasSyncedBefore(VaultFs fs) =>
      fs.exists(localBaseStatePath);

  /// Reads persisted last-synced timestamp and manifest revision without scanning the vault.
  static Future<({DateTime? lastSyncedAt, int revision})> readPersistedSyncMeta(
    VaultFs fs, {
    String? expectedRoot,
  }) async {
    try {
      if (!await fs.exists(localBaseStatePath)) {
        return (lastSyncedAt: null, revision: 0);
      }
      final decoded = jsonDecode(await fs.readString(localBaseStatePath));
      if (decoded is! Map) {
        return (lastSyncedAt: null, revision: 0);
      }
      if (expectedRoot != null && decoded['notesRoot'] != expectedRoot) {
        return (lastSyncedAt: null, revision: 0);
      }
      final rawTs = decoded['lastSyncedAt'];
      final dt = rawTs is String ? DateTime.tryParse(rawTs)?.toLocal() : null;
      final rev = (decoded['revision'] as num?)?.toInt() ?? 0;
      return (lastSyncedAt: dt, revision: rev);
    } catch (_) {
      return (lastSyncedAt: null, revision: 0);
    }
  }

  /// Explicit recovery never uploads, replaces a local file or advances the
  /// sync baseline. An interrupted run can safely resume on the next request.
  Future<int> restoreMissing({
    required bool Function() cancelled,
    required void Function(String) progress,
  }) async {
    final remote = await _fetchAndParseRemoteManifest(manifestFileName, isCancelled: cancelled);
    if (!remote.initialized || remote.files.isEmpty) {
      throw StateError('同步保护：没有可恢复的云端清单');
    }
    var restored = 0;
    var index = 0;
    for (final e in remote.files.entries) {
      if (cancelled()) throw StateError('已取消同步');
      index++;
      if (await fs.exists(e.key)) continue;
      progress('正在找回云端文件 ($index/${remote.files.length})');
      final bytes = await backend.readNoteFileBytes('objects/${e.value.sha256}.blob', isCancelled: cancelled);
      if (bytes == null || await sha256BytesBackground(bytes) != e.value.sha256) {
        throw StateError('同步保护：云端文件校验失败，已停止找回');
      }
      if (cancelled()) throw StateError('已取消同步');
      final slash = e.key.lastIndexOf('/');
      if (slash > 0) await fs.ensureDir(e.key.substring(0, slash));
      if (await fs.exists(e.key)) continue;
      if (cancelled()) throw StateError('已取消同步');
      await fs.writeBytesAtomic(e.key, bytes);
      await VaultRepository.clearLocalDeletion(fs, e.key);
      restored++;
    }
    return restored;
  }

  Future<CloudGlassSyncReport> sync({
    void Function(String message)? onProgress,
    bool Function()? isCancelled,
    String? activeEditingPath,
    bool hasUnsavedDraft = true,
    bool keepBothOnBaselineReset = false,
  }) async {
    if (await fs.exists(LibraryTree.journal)) {
      throw StateError('存在未完成的目录移动日志，请先打开书架完成自动恢复后再同步');
    }

    void checkCancel() {
      if (isCancelled?.call() == true) {
        throw StateError('已取消同步');
      }
    }

    onProgress?.call('正在准备云端笔记目录…');
    final status = await backend.probeAndEnsurePureSeriesTree(ensureTree: true);
    if (!status.reachable) {
      throw HttpException(
        status.message.isNotEmpty
            ? status.message
            : '无法连接云端同步通道 (${backend.displaySyncPath})',
      );
    }

    final syncRootId = backend.syncRootId;
    final notesRoot = backend.displaySyncPath;
    if (notesRoot == '/') {
      throw StateError('笔记同步目录不能为网盘全局根目录 /');
    }

    checkCancel();

    // If local vault already tracks appearance preferences, refresh snapshot when settings changed.
    if (appSettings != null && await fs.exists(VaultAppearanceSync.path)) {
      await VaultAppearanceSync.exportFromSettings(
        fs,
        appSettings!,
        forceCreate: false,
      );
    }

    // 1. Load local 3-way sync baseline + `(size, modifiedMs) -> sha256` cache.
    final baseState = await _loadLocalBaseState();
    final prevMetaCache = baseState.fileMetaCache;

    // 2. Fetch remote manifest (forcing remote directory cache refresh when needed).
    checkCancel();
    onProgress?.call('正在读取云端同步清单 ($notesRoot)…');
    var initialRemote = await _fetchAndParseRemoteManifest(
      manifestFileName,
      isCancelled: isCancelled,
    );
    if (!initialRemote.initialized &&
        baseState.revision > 0 &&
        baseState.savedNotesRoot.isNotEmpty &&
        (baseState.savedNotesRoot == syncRootId ||
            canonicalizeSyncTargetKey(baseState.savedNotesRoot) ==
                canonicalizeSyncTargetKey(syncRootId))) {
      // Guard against transient rename window on cloud drives that replace
      // manifests via upload-temp -> delete-old -> rename.
      await Future<void>.delayed(const Duration(milliseconds: 250));
      checkCancel();
      initialRemote = await _fetchAndParseRemoteManifest(
        manifestFileName,
        isCancelled: isCancelled,
      );
    }
    final direct = backend;
    if (!initialRemote.initialized && direct is DirectNoteBackend &&
        !(baseState.revision > 0 && baseState.savedNotesRoot == syncRootId)) {
      await _importLegacyNotes(direct, checkCancel, isCancelled);
      initialRemote = await _fetchAndParseRemoteManifest(
        manifestFileName, isCancelled: isCancelled,
      );
    }
    if (direct is DirectNoteBackend &&
        !keepBothOnBaselineReset &&
        baseState.revision > 0 &&
        baseState.savedNotesRoot == syncRootId &&
        (!initialRemote.initialized ||
            (baseState.vaultId == initialRemote.vaultId &&
             initialRemote.revision < baseState.revision))) {
      throw StateError('同步保护：云端清单缺失或版本回退，已停止写入');
    }
    final remoteInitialized = initialRemote.initialized;
    final remoteFiles = initialRemote.files;
    final remoteEmptyDirs = initialRemote.emptyDirs;
    final initialRemoteRevision = initialRemote.revision;

    // 3. Scan local vault incrementally (zero-byte skip for unchanged files & >200MB files).
    onProgress?.call('正在扫描本地记录库与计算增量指纹…');
    final localScan = await _scanLocalVault(
      prevMetaCache: prevMetaCache,
      isCancelled: isCancelled,
    );
    final localFiles = localScan.files;
    final nextMetaCache = Map<String, CloudSyncFileMetaCacheEntry>.of(
      localScan.metaCache,
    );
    final localAllDirs = localScan.allDirs;
    final skippedLargeFiles = List<String>.of(localScan.skippedLargeFiles)
      ..sort();
    final skippedLargeSet = skippedLargeFiles.toSet();

    final cleanActiveEdit = activeEditingPath != null &&
            activeEditingPath.trim().isNotEmpty
        ? _cleanVaultPath(activeEditingPath)
        : null;
    final protectActiveEditorFile =
        cleanActiveEdit != null && hasUnsavedDraft;

    // Reuse local 3-way baseline across PureCloud <-> Direct Cloud channel switches
    // when pointing at the same cloud vault, while resetting safely if remote was
    // uninitialized, switched to a distinct vault, or explicitly performing a
    // lossless union recovery (keepBothOnBaselineReset).
    final baselineUsable = !keepBothOnBaselineReset &&
        _canReuseLocalBaseline(
      savedNotesRoot: baseState.savedNotesRoot,
      currentSyncRootId: syncRootId,
      savedVaultId: baseState.vaultId,
      remoteVaultId: initialRemote.vaultId,
      remoteInitialized: remoteInitialized,
      savedRevision: baseState.revision,
      remoteRevision: initialRemoteRevision,
      savedFiles: baseState.files,
      remoteFiles: remoteFiles,
      savedDirs: baseState.dirs,
      remoteEmptyDirs: remoteEmptyDirs,
    );
    final effectiveBase =
        baselineUsable ? baseState.files : const <String, String>{};
    final effectiveBaseRevision = baselineUsable ? baseState.revision : 0;

    final localUserDirs = _expandDirAndAncestors(
      localAllDirs.where(_isUserSyncDir),
    );
    final remoteKnownDirs = <String>{
      ..._expandDirAndAncestors(remoteEmptyDirs.where(_isUserSyncDir)),
      ..._ancestorDirsOfFiles(remoteFiles.keys),
    };
    final effectiveBaseKnownDirs = baselineUsable
        ? <String>{
            ..._expandDirAndAncestors(baseState.dirs.where(_isUserSyncDir)),
            ..._ancestorDirsOfFiles(effectiveBase.keys),
          }
        : const <String>{};

    // Load local deletion tombstones so user-deleted notes/books NEVER resurrect
    // even when the local 3-way baseline was missing, stale (e.g. stuck on an
    // earlier failed sync), or reset across transport changes.
    // During explicit keepBothOnBaselineReset recovery, ignore prior local
    // tombstones so neither side loses files.
    final localDeletions = keepBothOnBaselineReset
        ? (files: const <String, int>{}, dirs: const <String, int>{})
        : await VaultRepository.readLocalDeletions(fs);
    final localDeletedFiles = localDeletions.files;
    final localDeletedDirs = localDeletions.dirs;

    bool isTombstonedLocally(String p, CloudSyncFileEntry remote) {
      int? deletedAt = localDeletedFiles[p];
      var slash = p.lastIndexOf('/');
      while (slash > 0) {
        final dir = p.substring(0, slash);
        final dirTs = localDeletedDirs[dir];
        if (dirTs != null && (deletedAt == null || dirTs > deletedAt)) {
          deletedAt = dirTs;
        }
        slash = p.lastIndexOf('/', slash - 1);
      }
      if (deletedAt == null) return false;
      // Honor local deletion whenever remote was not demonstrably modified
      // substantially after the local deletion (30s clock-skew tolerance).
      return remote.modifiedMs <= 0 || remote.modifiedMs <= deletedAt + 30000;
    }

    bool isDirTombstonedLocally(String dir) {
      if (localDeletedDirs.containsKey(dir)) return true;
      var slash = dir.lastIndexOf('/');
      while (slash > 0) {
        if (localDeletedDirs.containsKey(dir.substring(0, slash))) return true;
        slash = dir.lastIndexOf('/', slash - 1);
      }
      return false;
    }

    var uploadedCount = 0;
    var downloadedCount = 0;
    var conflictsCount = 0;
    var archivedTrashCount = 0;
    var emptyDirsCreatedLocally = 0;
    var emptyDirsRemovedLocally = 0;

    final changedLocalPaths = <String>{};
    final finalManifestFiles = <String, CloudSyncFileEntry>{...remoteFiles};
    final nextBaseHashes = <String, String>{};
    final pendingUploadPaths = <String>{};
    final inMemoryUploadPayloads = <String, Uint8List>{};
    final deferredModifiedFiles = <String>[];
    final pendingMetaRefresh =
        <String, ({int writtenLen, String sha256, int syncedSize})>{};
    final uploadedBlobHashes = <String>{
      for (final e in remoteFiles.values) e.sha256,
    };
    final explicitlyDeletedFromRemote = <String, String>{};

    Future<Uint8List> fetchVerifiedBlob(
      CloudSyncFileEntry remoteEntry,
      String forPath,
    ) async {
      final data = await backend.readNoteFileBytes(
        'objects/${remoteEntry.sha256}.blob',
        isCancelled: isCancelled,
      );
      if (data == null) {
        throw HttpException('云端缺少对象文件 ($forPath)，已中止写入保护本地数据');
      }
      final actualSha = await sha256BytesBackground(data);
      checkCancel();
      if (actualSha != remoteEntry.sha256) {
        throw FormatException('云端文件哈希校验不匹配 ($forPath)，已拒绝写入');
      }
      return data;
    }

    // A previous manifest commit can become visible before our local
    // checkpoint, or during a later upload. Compare exact versions only.
    Future<bool> continuesRemote(
      String path,
      CloudSyncFileEntry local,
      CloudSyncFileEntry remote,
    ) async {
      final isMd = path.toLowerCase().endsWith('.md');
      final isMindMap = MindMapStore.isMapPath(path);
      if (!isMd && !isMindMap) return false;
      final bytes = await _readScrubbedLocalBytes(path);
      if (await sha256BytesBackground(bytes) != local.sha256) {
        throw StateError(isMindMap ? '脑图在同步时已更新，请稍后重试' : '笔记在同步时已更新，请稍后重试');
      }
      return isMd
          ? _hasParent(bytes, remote.sha256)
          : _hasMindMapParent(bytes, remote.sha256);
    }

    Future<void> recordMetaRefresh(String path, Uint8List writtenBytes) async {
      if (_needsScrub(path)) return;
      final scrubbed = _scrubSecrets(path, writtenBytes);
      final sha = await sha256BytesBackground(scrubbed);
      pendingMetaRefresh[path] = (
        writtenLen: writtenBytes.length,
        sha256: sha,
        syncedSize: scrubbed.length,
      );
    }

    Future<void> writeLocalAndUpdateCache(String path, Uint8List bytes) async {
      await _ensureParentDir(path);
      final isMd = path.toLowerCase().endsWith('.md');
      final isMindMap = MindMapStore.isMapPath(path);
      if (isMd || isMindMap) {
        // The editor can autosave while a remote blob is downloading.
        // Never install a download over a version we have not reconciled.
        final expected = pendingMetaRefresh[path]?.sha256 ?? localFiles[path]?.sha256;
        final current = await fs.exists(path)
            ? await sha256BytesBackground(await _readScrubbedLocalBytes(path))
            : null;
        if (current != expected) {
          throw StateError(isMindMap ? '脑图在同步时已更新，请稍后重试' : '笔记在同步时已更新，请稍后重试');
        }
      }
      await fs.writeBytesAtomic(path, bytes);
      changedLocalPaths.add(path);
      await recordMetaRefresh(path, bytes);
    }

    // A listing omission is not evidence of a deletion. Require the local
    // repository's deletion record or the peer's valid remote deletion/move proof.
    if (direct is DirectNoteBackend && !keepBothOnBaselineReset) {
      if (!baselineUsable && remoteFiles.entries.any((e) =>
          !_isInternalMetadataPath(e.key) && !localFiles.containsKey(e.key) &&
          isTombstonedLocally(e.key, e.value))) {
        throw StateError('同步保护：本机删除记录与云端未配对，请先核对笔记目录');
      }
      final remoteShaSet = <String>{
        for (final entry in remoteFiles.values) entry.sha256,
      };
      for (final e in effectiveBase.entries) {
        final path = e.key;
        if (_isInternalMetadataPath(path) || skippedLargeSet.contains(path)) continue;
        final remote = remoteFiles[path];
        final local = localFiles[path];
        if (remote != null && local == null && remote.sha256 == e.value &&
            !isTombstonedLocally(path, remote)) {
          throw StateError('同步保护：本地文件缺失，请检查笔记目录或找回云端文件');
        }
        if (remote == null && local?.sha256 == e.value) {
          final remoteDeletedSha = initialRemote.deletedFiles[path];
          // PN-BUG-039: Accept both exact-hash deletion proof (H1 == H1) and
          // edit-then-delete/rename proof (peer edited H1 -> H2, synced, then
          // deleted/moved H2, recording deletedFiles[path] = H2 on a newer rev),
          // as well as verified content-preserving move/rename to another path.
          final hasValidDeleteProof =
              remoteDeletedSha == e.value ||
              (_isValidSha256Hex(remoteDeletedSha) &&
                  initialRemoteRevision > effectiveBaseRevision);
          final movedElsewhereInRemote = remoteShaSet.contains(e.value);
          if (!hasValidDeleteProof && !movedElsewhereInRemote) {
            throw StateError('同步保护：云端文件缺失，已保留本地内容');
          }
        }
      }
    }
    final allPaths = <String>{
      ...localFiles.keys,
      ...remoteFiles.keys,
      ...skippedLargeSet,
    }.toList()..sort();

    // Predict which physical files and directories will exist after 3-way
    // reconciliation so hierarchy.json merging (which runs first alphabetically)
    // accurately keeps newly created empty books and prunes deleted books.
    final survivingFilePaths = <String>{
      for (final p in skippedLargeSet)
        if (!_isInternalMetadataPath(p)) p,
    };
    final deletedFilePaths = <String>{};
    for (final p in allPaths) {
      if (_isInternalMetadataPath(p) || skippedLargeSet.contains(p)) continue;
      final loc = localFiles[p];
      final rem = remoteFiles[p];
      final base = effectiveBase[p];
      if (loc != null && rem != null) {
        survivingFilePaths.add(p);
      } else if (loc != null && rem == null) {
        if (base != null && base == loc.sha256) {
          if (protectActiveEditorFile && p == cleanActiveEdit) {
            survivingFilePaths.add(p);
          } else {
            deletedFilePaths.add(p);
          }
        } else {
          survivingFilePaths.add(p);
        }
      } else if (loc == null && rem != null) {
        if ((base != null && base == rem.sha256) ||
            (base == null && isTombstonedLocally(p, rem))) {
          deletedFilePaths.add(p);
        } else {
          survivingFilePaths.add(p);
        }
      }
    }
    final survivingAncestors = _ancestorDirsOfFiles(survivingFilePaths);
    final plannedKeptUserDirs = _reconcileThreeWayUserDirs(
      localUserDirs: localUserDirs,
      remoteKnownDirs: remoteKnownDirs,
      baseKnownDirs: effectiveBaseKnownDirs,
      requiredFileAncestors: survivingAncestors,
      isDirLocallyDeleted: isDirTombstonedLocally,
    );
    final plannedRemovedUserDirs = <String>{
      for (final d in <String>{...localUserDirs, ...remoteKnownDirs})
        if (!plannedKeptUserDirs.contains(d)) d,
    };
    Future<bool> pathWillExist(String p) async {
      if (survivingFilePaths.contains(p) || plannedKeptUserDirs.contains(p)) {
        return true;
      }
      if (deletedFilePaths.contains(p) || plannedRemovedUserDirs.contains(p)) {
        return false;
      }
      try {
        return await fs.exists(p);
      } catch (_) {
        return false;
      }
    }

    // 4. Reconcile each path via 3-way merge.
    var pathNumber = 0;
    for (final path in allPaths) {
      checkCancel();
      pathNumber++;
      // Never delete or overwrite a >200MB local file that was skipped by the upload cap.
      if (skippedLargeSet.contains(path)) {
        if (remoteFiles.containsKey(path)) {
          finalManifestFiles[path] = remoteFiles[path]!;
          nextBaseHashes[path] = remoteFiles[path]!.sha256;
        }
        continue;
      }

      final local = localFiles[path];
      final remote = remoteFiles[path];
      final baseSha = effectiveBase[path];

      if (local != null && remote == null) {
        if (baseSha != null && baseSha == local.sha256) {
          // Deleted on another device since last sync.
          if (protectActiveEditorFile && path == cleanActiveEdit) {
            // User is actively editing this note with unsaved changes; keep local file untouched!
            finalManifestFiles.remove(path);
            nextBaseHashes.remove(path);
            continue;
          }
          final localBytes = await _readScrubbedLocalBytes(path);
          if (await sha256BytesBackground(localBytes) != local.sha256) {
            throw StateError('同步保护：文件已被编辑，已保留本地内容');
          }
          final archived = await _archiveToTrash(path, localBytes);
          if (!archived && !_isInternalMetadataPath(path)) {
            throw StateError('同步保护：回收站写入失败，已保留原文件');
          }
          checkCancel();
          await fs.delete(path);
          nextMetaCache.remove(path);
          pendingMetaRefresh.remove(path);
          changedLocalPaths.add(path);
          finalManifestFiles.remove(path);
          if (archived) archivedTrashCount++;
        } else {
          // Created or modified locally -> queue upload to PureCloud.
          pendingUploadPaths.add(path);
          finalManifestFiles[path] = local;
          nextBaseHashes[path] = local.sha256;
        }
        continue;
      }

      if (local == null && remote != null) {
        if ((baseSha != null && baseSha == remote.sha256) ||
            (baseSha == null && isTombstonedLocally(path, remote))) {
          // Deleted locally on this device -> remove from cloud manifest and
          // record explicit deletion proof so offline peers accept it cleanly.
          finalManifestFiles.remove(path);
          if (!_isInternalMetadataPath(path)) {
            explicitlyDeletedFromRemote[path] = remote.sha256;
          }
        } else {
          // Created or updated on another device -> download & write atomically.
          onProgress?.call('正在拉取新增内容 · 核对文件 ($pathNumber/${allPaths.length})：$path');
          var bytes = await fetchVerifiedBlob(remote, path);
          if (path == LibraryTree.path) {
            final sanitized = await _sanitizeHierarchyBytes(
              bytes,
              exists: pathWillExist,
            );
            bytes = sanitized.bytes;
            if (sanitized.repaired) {
              await writeLocalAndUpdateCache(path, bytes);
              final repairedSha = await sha256BytesBackground(bytes);
              inMemoryUploadPayloads[path] = bytes;
              pendingUploadPaths.add(path);
              finalManifestFiles[path] = CloudSyncFileEntry(
                sha256: repairedSha,
                size: bytes.length,
                modifiedMs: DateTime.now().millisecondsSinceEpoch,
              );
              nextBaseHashes[path] = repairedSha;
              downloadedCount++;
              continue;
            }
          }
          await writeLocalAndUpdateCache(path, bytes);
          finalManifestFiles[path] = remote;
          nextBaseHashes[path] = remote.sha256;
          downloadedCount++;
        }
        continue;
      }

      if (local != null && remote != null) {
        if (local.sha256 == remote.sha256) {
          finalManifestFiles[path] = remote;
          nextBaseHashes[path] = remote.sha256;
          continue;
        }

        // Active editor draft protection: if remote changed the exact note currently
        // being edited with unsaved draft, NEVER overwrite the file under the editor!
        // Instead, materialize the incoming remote version as a safe sidecar copy.
        //
        // Only when the REMOTE side really changed since the last sync base. If
        // only the local side changed (the editor's own autosaves), it is a plain
        // upload; treating it as a conflict re-materialized our previous upload as
        // a new `云端更新` copy on every realtime tick while typing.
        final remoteChangedSinceBase =
            baseSha == null || remote.sha256 != baseSha;
        if (remoteChangedSinceBase &&
            local.sha256 != baseSha &&
            await continuesRemote(path, local, remote)) {
          pendingUploadPaths.add(path);
          finalManifestFiles[path] = local;
          nextBaseHashes[path] = local.sha256;
          continue;
        }
        if (protectActiveEditorFile &&
            path == cleanActiveEdit &&
            remoteChangedSinceBase) {
          if (MindMapStore.isMapPath(path)) {
            final remoteBytes = await fetchVerifiedBlob(remote, path);
            final clonedPath = await _cloneConflictingMindMap(
              remoteBytes,
              labelSuffix: '云端更新',
            );
            if (clonedPath != null) {
              final clonedRaw = await fs.readBytes(clonedPath);
              final clonedBytes = clonedRaw is Uint8List
                  ? clonedRaw
                  : Uint8List.fromList(clonedRaw);
              await recordMetaRefresh(clonedPath, clonedBytes);
              changedLocalPaths.add(clonedPath);
              final clonedSha = await sha256BytesBackground(clonedBytes);
              inMemoryUploadPayloads[clonedPath] = clonedBytes;
              pendingUploadPaths.add(clonedPath);
              finalManifestFiles[clonedPath] = CloudSyncFileEntry(
                sha256: clonedSha,
                size: clonedBytes.length,
                modifiedMs: DateTime.now().millisecondsSinceEpoch,
              );
              nextBaseHashes[clonedPath] = clonedSha;
            }
            finalManifestFiles[path] = remote;
            nextBaseHashes[path] = remote.sha256;
            downloadedCount++;
            conflictsCount++;
            continue;
          }
          // Never materialize the same remote version twice.
          final alreadyKept = <String, CloudSyncFileEntry>{
            ...localFiles,
            ...finalManifestFiles,
          }.entries.any(
            (e) =>
                e.key != path &&
                e.value.sha256 == remote.sha256 &&
                _isConflictSiblingOf(e.key, path),
          );
          if (alreadyKept) {
            finalManifestFiles[path] = remote;
            nextBaseHashes[path] = remote.sha256;
            continue;
          }
          final remoteBytes = await fetchVerifiedBlob(remote, path);
          final remoteCopyPath = await _conflictSiblingPath(
            path,
            labelPrefix: '云端更新',
          );
          await writeLocalAndUpdateCache(remoteCopyPath, remoteBytes);
          inMemoryUploadPayloads[remoteCopyPath] = remoteBytes;
          pendingUploadPaths.add(remoteCopyPath);
          finalManifestFiles[remoteCopyPath] = CloudSyncFileEntry(
            sha256: remote.sha256,
            size: remoteBytes.length,
            modifiedMs: DateTime.now().millisecondsSinceEpoch,
          );
          nextBaseHashes[remoteCopyPath] = remote.sha256;
          // Keep cloud manifest pointing to `remote` and advance base to `remote.sha256`
          // so once the user saves their draft, the new draft cleanly uploads next tick.
          finalManifestFiles[path] = remote;
          nextBaseHashes[path] = remote.sha256;
          downloadedCount++;
          conflictsCount++;
          continue;
        }

        // Only remote changed since last sync.
        if (baseSha != null && local.sha256 == baseSha) {
          final localBytes = await _readScrubbedLocalBytes(path);
          if (_hasNewerUnknownSchemaVersion(localBytes, path)) {
            finalManifestFiles[path] = local;
            nextBaseHashes[path] = local.sha256;
            pendingUploadPaths.add(path);
            continue;
          }
          onProgress?.call('正在更新云端改动 · 核对文件 ($pathNumber/${allPaths.length})：$path');
          final remoteBytes = await fetchVerifiedBlob(remote, path);
          if (_hasLowerSchemaThanLocal(localBytes, remoteBytes, path)) {
            finalManifestFiles[path] = local;
            nextBaseHashes[path] = local.sha256;
            pendingUploadPaths.add(path);
            continue;
          }
          await _archiveToTrash(path, localBytes, prefix: 'sync-prev');
          if (path == LibraryTree.path) {
            final sanitized = await _sanitizeHierarchyBytes(
              remoteBytes,
              exists: pathWillExist,
            );
            if (sanitized.repaired) {
              await writeLocalAndUpdateCache(path, sanitized.bytes);
              final repairedSha = await sha256BytesBackground(sanitized.bytes);
              inMemoryUploadPayloads[path] = sanitized.bytes;
              pendingUploadPaths.add(path);
              finalManifestFiles[path] = CloudSyncFileEntry(
                sha256: repairedSha,
                size: sanitized.bytes.length,
                modifiedMs: DateTime.now().millisecondsSinceEpoch,
              );
              nextBaseHashes[path] = repairedSha;
              downloadedCount++;
              continue;
            }
          }
          await writeLocalAndUpdateCache(path, remoteBytes);
          finalManifestFiles[path] = remote;
          nextBaseHashes[path] = remote.sha256;
          downloadedCount++;
          continue;
        }

        // Only local changed since last sync.
        if (baseSha != null && remote.sha256 == baseSha) {
          pendingUploadPaths.add(path);
          finalManifestFiles[path] = local;
          nextBaseHashes[path] = local.sha256;
          continue;
        }

        // True concurrent edit (or initial merge of two non-empty vaults)!
        onProgress?.call('正在无损合并双端改动 · 核对文件 ($pathNumber/${allPaths.length})：$path');
        final remoteBytes = await fetchVerifiedBlob(remote, path);
        final localBytes = await _readScrubbedLocalBytes(path);

        if (path.toLowerCase().endsWith('.md') || MindMapStore.isMapPath(path)) {
          final isMindMap = MindMapStore.isMapPath(path);
          final currentHash = await sha256BytesBackground(localBytes);
          if (currentHash != local.sha256) {
            throw StateError(isMindMap ? '脑图在同步时已更新，请稍后重试' : '笔记在同步时已更新，请稍后重试');
          }
          final remoteContinuesLocal = isMindMap
              ? _hasMindMapParent(remoteBytes, currentHash)
              : _hasParent(remoteBytes, currentHash);
          if (remoteContinuesLocal) {
            await _archiveToTrash(path, localBytes, prefix: 'sync-prev');
            await writeLocalAndUpdateCache(path, remoteBytes);
            finalManifestFiles[path] = remote;
            nextBaseHashes[path] = remote.sha256;
            downloadedCount++;
            continue;
          }
        }

        if (_hasLowerSchemaThanLocal(localBytes, remoteBytes, path)) {
          await _archiveToTrash(path, remoteBytes, prefix: 'sync-remote-older');
          pendingUploadPaths.add(path);
          finalManifestFiles[path] = local;
          nextBaseHashes[path] = local.sha256;
          conflictsCount++;
          continue;
        }

        if (path == LibraryTree.path) {
          final mergedBytes = await _mergeHierarchyJson(
            localBytes,
            remoteBytes,
            exists: pathWillExist,
          );
          await writeLocalAndUpdateCache(path, mergedBytes);
          final mergedSha = await sha256BytesBackground(mergedBytes);
          final mergedEntry = CloudSyncFileEntry(
            sha256: mergedSha,
            size: mergedBytes.length,
            modifiedMs: DateTime.now().millisecondsSinceEpoch,
          );
          inMemoryUploadPayloads[path] = mergedBytes;
          pendingUploadPaths.add(path);
          finalManifestFiles[path] = mergedEntry;
          nextBaseHashes[path] = mergedSha;
          continue;
        }

        if (path == VaultAppearanceSync.path) {
          final mergedBytes = _mergeAppearanceJson(localBytes, remoteBytes);
          await writeLocalAndUpdateCache(path, mergedBytes);
          final mergedSha = await sha256BytesBackground(mergedBytes);
          final mergedEntry = CloudSyncFileEntry(
            sha256: mergedSha,
            size: mergedBytes.length,
            modifiedMs: DateTime.now().millisecondsSinceEpoch,
          );
          if (mergedSha != remote.sha256) {
            inMemoryUploadPayloads[path] = mergedBytes;
            pendingUploadPaths.add(path);
          }
          finalManifestFiles[path] = mergedEntry;
          nextBaseHashes[path] = mergedSha;
          continue;
        }

        if (CalendarStore.isEventPath(path)) {
          final clonedPath = await _cloneConflictingCalendarEvent(localBytes);
          if (clonedPath != null) {
            final clonedRaw = await fs.readBytes(clonedPath);
            final clonedBytes = clonedRaw is Uint8List
                ? clonedRaw
                : Uint8List.fromList(clonedRaw);
            await recordMetaRefresh(clonedPath, clonedBytes);
            changedLocalPaths.add(clonedPath);
            final clonedSha = await sha256BytesBackground(clonedBytes);
            inMemoryUploadPayloads[clonedPath] = clonedBytes;
            pendingUploadPaths.add(clonedPath);
            finalManifestFiles[clonedPath] = CloudSyncFileEntry(
              sha256: clonedSha,
              size: clonedBytes.length,
              modifiedMs: DateTime.now().millisecondsSinceEpoch,
            );
            nextBaseHashes[clonedPath] = clonedSha;
          } else {
            await _archiveToTrash(path, localBytes, prefix: 'sync-conflict');
          }
          await writeLocalAndUpdateCache(path, remoteBytes);
          finalManifestFiles[path] = remote;
          nextBaseHashes[path] = remote.sha256;
          downloadedCount++;
          conflictsCount++;
          continue;
        }

        if (MindMapStore.isMapPath(path)) {
          final clonedPath = await _cloneConflictingMindMap(localBytes);
          if (clonedPath != null) {
            final clonedRaw = await fs.readBytes(clonedPath);
            final clonedBytes = clonedRaw is Uint8List
                ? clonedRaw
                : Uint8List.fromList(clonedRaw);
            await recordMetaRefresh(clonedPath, clonedBytes);
            changedLocalPaths.add(clonedPath);
            final clonedSha = await sha256BytesBackground(clonedBytes);
            inMemoryUploadPayloads[clonedPath] = clonedBytes;
            pendingUploadPaths.add(clonedPath);
            finalManifestFiles[clonedPath] = CloudSyncFileEntry(
              sha256: clonedSha,
              size: clonedBytes.length,
              modifiedMs: DateTime.now().millisecondsSinceEpoch,
            );
            nextBaseHashes[clonedPath] = clonedSha;
          } else {
            await _archiveToTrash(path, localBytes, prefix: 'sync-conflict');
          }
          await writeLocalAndUpdateCache(path, remoteBytes);
          finalManifestFiles[path] = remote;
          nextBaseHashes[path] = remote.sha256;
          downloadedCount++;
          conflictsCount++;
          continue;
        }

        // General Note / DOCX / attachment conflict: keep BOTH versions side by side!
        final conflictSibling = await _conflictSiblingPath(path);
        await writeLocalAndUpdateCache(conflictSibling, localBytes);
        inMemoryUploadPayloads[conflictSibling] = localBytes;
        pendingUploadPaths.add(conflictSibling);
        finalManifestFiles[conflictSibling] = CloudSyncFileEntry(
          sha256: local.sha256,
          size: localBytes.length,
          modifiedMs: DateTime.now().millisecondsSinceEpoch,
        );
        nextBaseHashes[conflictSibling] = local.sha256;

        await writeLocalAndUpdateCache(path, remoteBytes);
        finalManifestFiles[path] = remote;
        nextBaseHashes[path] = remote.sha256;
        downloadedCount++;
        conflictsCount++;
      }
    }

    // 5. Reconcile nested user directories via 3-way merge (create new empty dirs
    //    and propagate deleted empty books instead of resurrecting them via union).
    final actualSurvivingUserFiles = <String>{
      for (final p in finalManifestFiles.keys)
        if (!_isInternalMetadataPath(p)) p,
      for (final p in skippedLargeSet)
        if (!_isInternalMetadataPath(p)) p,
      if (protectActiveEditorFile && !_isInternalMetadataPath(cleanActiveEdit))
        cleanActiveEdit,
    };
    final keptUserDirs = _reconcileThreeWayUserDirs(
      localUserDirs: localUserDirs,
      remoteKnownDirs: remoteKnownDirs,
      baseKnownDirs: effectiveBaseKnownDirs,
      requiredFileAncestors: _ancestorDirsOfFiles(actualSurvivingUserFiles),
      isDirLocallyDeleted: isDirTombstonedLocally,
    );
    final dirsToCreate = keptUserDirs
        .where((d) => !localUserDirs.contains(d))
        .toList()
      ..sort();
    for (final dir in dirsToCreate) {
      if (!await fs.exists(dir)) {
        await fs.ensureDir(dir);
        emptyDirsCreatedLocally++;
      }
    }
    final dirsToPrune = localUserDirs
        .where((d) => !keptUserDirs.contains(d))
        .toList()
      ..sort(_compareDeepestFirst);
    for (final dir in dirsToPrune) {
      if (await _deleteIfPhysicallyEmptyDir(dir)) {
        emptyDirsRemovedLocally++;
      }
    }
    final finalEmptyDirs = _computeEmptyDirs(keptUserDirs, finalManifestFiles);

    // 6. Upload new content-addressed blobs ONE BY ONE (streaming-friendly memory profile)
    //    while strictly enforcing the 200 MB single-file upload limit.
    final sortedUploads = pendingUploadPaths.toList()..sort();
    for (var i = 0; i < sortedUploads.length; i++) {
      checkCancel();
      final path = sortedUploads[i];
      final inMemory = inMemoryUploadPayloads.remove(path);
      Uint8List bytes;
      if (inMemory != null) {
        bytes = inMemory;
      } else {
        if (!await fs.exists(path)) {
          // File was deleted locally while this sync was in progress: skip uploading
          // it and queue a follow-up sync instead of aborting the whole commit.
          pendingUploadPaths.remove(path);
          finalManifestFiles.remove(path);
          nextBaseHashes.remove(path);
          if (!deferredModifiedFiles.contains(path)) {
            deferredModifiedFiles.add(path);
          }
          continue;
        }
        try {
          bytes = await _readScrubbedLocalBytes(path);
        } on FileSystemException {
          if (await fs.exists(path)) rethrow;
          pendingUploadPaths.remove(path);
          finalManifestFiles.remove(path);
          nextBaseHashes.remove(path);
          if (!deferredModifiedFiles.contains(path)) {
            deferredModifiedFiles.add(path);
          }
          continue;
        }
      }
      if (bytes.length > maxAutoUploadBytes) {
        pendingUploadPaths.remove(path);
        if (!skippedLargeSet.contains(path)) {
          skippedLargeSet.add(path);
          skippedLargeFiles.add(path);
          skippedLargeFiles.sort();
        }
        if (remoteFiles.containsKey(path)) {
          finalManifestFiles[path] = remoteFiles[path]!;
          nextBaseHashes[path] = remoteFiles[path]!.sha256;
        } else {
          finalManifestFiles.remove(path);
          nextBaseHashes.remove(path);
        }
        continue;
      }
      final sha = await sha256BytesBackground(bytes);
      if (inMemory == null) {
        final scannedSha = localFiles[path]?.sha256;
        if (scannedSha != null && sha != scannedSha) {
          // File was modified locally while sync was in flight; defer to next sync
          // rather than uploading content that no longer matches the scanned hash.
          pendingUploadPaths.remove(path);
          deferredModifiedFiles.add(path);
          if (remoteFiles.containsKey(path)) {
            finalManifestFiles[path] = remoteFiles[path]!;
          } else {
            finalManifestFiles.remove(path);
          }
          if (effectiveBase.containsKey(path)) {
            nextBaseHashes[path] = effectiveBase[path]!;
          } else {
            nextBaseHashes.remove(path);
          }
          continue;
        }
      }
      final existingEntry = finalManifestFiles[path];
      if (existingEntry == null || existingEntry.sha256 != sha) {
        finalManifestFiles[path] = CloudSyncFileEntry(
          sha256: sha,
          size: bytes.length,
          modifiedMs: DateTime.now().millisecondsSinceEpoch,
        );
        nextBaseHashes[path] = sha;
      }
      if (!uploadedBlobHashes.contains(sha)) {
        onProgress?.call('正在上传增量对象 (${i + 1}/${sortedUploads.length})：$path');
        await backend.writeNoteFileBytes('objects/$sha.blob', bytes);
        uploadedBlobHashes.add(sha);
        uploadedCount++;
      }
    }

    // 7. Concurrent manifest guard: re-read latest remote manifest right before commit
    //    so simultaneous saves from two devices never clobber each other's entries!
    var committedRevision = initialRemoteRevision;
    var committedUpdatedAtMs = initialRemote.updatedAtMs;
    var committedVaultId = initialRemote.vaultId.isNotEmpty
        ? initialRemote.vaultId
        : (baselineUsable ? baseState.vaultId : '');
    final manifestChanged =
        !remoteInitialized ||
        initialRemote.vaultId.isEmpty ||
        pendingUploadPaths.isNotEmpty ||
        finalManifestFiles.length != remoteFiles.length ||
        !_sameKeyHashes(finalManifestFiles, remoteFiles) ||
        finalEmptyDirs.join('|') != (remoteEmptyDirs.toList()..sort()).join('|');

    if (manifestChanged) {
      checkCancel();
      final latestRemote = await _fetchAndParseRemoteManifest(
        manifestFileName,
        isCancelled: isCancelled,
      );
      if (direct is DirectNoteBackend &&
          !keepBothOnBaselineReset &&
          remoteInitialized &&
          (!latestRemote.initialized ||
              latestRemote.revision < initialRemoteRevision ||
              latestRemote.vaultId != initialRemote.vaultId ||
              remoteFiles.entries.any((e) {
                if (_isInternalMetadataPath(e.key) ||
                    latestRemote.files.containsKey(e.key)) {
                  return false;
                }
                final delProof = latestRemote.deletedFiles[e.key];
                final hasProof =
                    delProof == e.value.sha256 ||
                    (_isValidSha256Hex(delProof) &&
                        latestRemote.revision > initialRemoteRevision);
                final movedElsewhere = latestRemote.files.values.any(
                  (r) => r.sha256 == e.value.sha256,
                );
                return !hasProof && !movedElsewhere;
              }))) {
        throw StateError('同步保护：云端清单发生异常变化，请重新同步');
      }
      if (latestRemote.vaultId.isNotEmpty) {
        committedVaultId = latestRemote.vaultId;
      } else if (committedVaultId.isEmpty) {
        committedVaultId = newId();
      }
      if (latestRemote.initialized &&
          (latestRemote.revision > initialRemoteRevision ||
              !_sameKeyHashes(latestRemote.files, remoteFiles) ||
              latestRemote.emptyDirs.join('|') !=
                  (remoteEmptyDirs.toList()..sort()).join('|'))) {
        // Another device committed during our upload window -> merge losslessly!
        final concurrentPeerDeletedFiles = <String>{
          for (final oldPath in remoteFiles.keys)
            if (!latestRemote.files.containsKey(oldPath) &&
                finalManifestFiles[oldPath]?.sha256 ==
                    remoteFiles[oldPath]?.sha256)
              oldPath,
        };
        final concurrentSurvivingFiles = <String>{
          for (final p in finalManifestFiles.keys)
            if (!_isInternalMetadataPath(p) &&
                !concurrentPeerDeletedFiles.contains(p))
              p,
          for (final p in latestRemote.files.keys)
            if (!_isInternalMetadataPath(p) &&
                (finalManifestFiles.containsKey(p) || !remoteFiles.containsKey(p)))
              p,
          for (final p in skippedLargeSet)
            if (!_isInternalMetadataPath(p)) p,
        };
        final concurrentKeptDirs = <String>{
          ...keptUserDirs,
          ..._ancestorDirsOfFiles(concurrentSurvivingFiles),
          for (final d in _expandDirAndAncestors(
            latestRemote.emptyDirs.where(_isUserSyncDir),
          ))
            if (!remoteKnownDirs.contains(d)) d,
        };
        Future<bool> latestPathWillExist(String p) async {
          if (concurrentSurvivingFiles.contains(p) ||
              concurrentKeptDirs.contains(p)) {
            return true;
          }
          if (concurrentPeerDeletedFiles.contains(p) ||
              deletedFilePaths.contains(p) ||
              plannedRemovedUserDirs.contains(p)) {
            return false;
          }
          return pathWillExist(p);
        }

        for (final entry in latestRemote.files.entries) {
          final p = entry.key;
          final latestEntry = entry.value;
          final oldRemoteEntry = remoteFiles[p];
          if (oldRemoteEntry?.sha256 == latestEntry.sha256) continue;

          final ourPlanned = finalManifestFiles[p];
          final weUntouched = ourPlanned?.sha256 == oldRemoteEntry?.sha256;
          if (weUntouched) {
            finalManifestFiles[p] = latestEntry;
            if (protectActiveEditorFile && p == cleanActiveEdit) {
              // Local file is left untouched under the editor, so the base must
              // not advance; otherwise the next tick would silently upload the
              // local draft over the peer's version.
              final oldBase = effectiveBase[p];
              if (oldBase != null) {
                nextBaseHashes[p] = oldBase;
              } else {
                nextBaseHashes.remove(p);
              }
              continue;
            }
            if (skippedLargeSet.contains(p)) {
              nextBaseHashes[p] = latestEntry.sha256;
            } else {
              try {
                final bytes = await fetchVerifiedBlob(latestEntry, p);
                await writeLocalAndUpdateCache(p, bytes);
                nextBaseHashes[p] = latestEntry.sha256;
                downloadedCount++;
              } catch (_) {
                // Do NOT advance local baseline if downloading the concurrent
                // peer blob failed; defer so next sync pulls it safely instead
                // of misinterpreting the missing local file as a deletion!
                final oldBase = effectiveBase[p];
                if (oldBase != null) {
                  nextBaseHashes[p] = oldBase;
                } else {
                  nextBaseHashes.remove(p);
                }
                if (!deferredModifiedFiles.contains(p)) {
                  deferredModifiedFiles.add(p);
                }
              }
            }
          } else if (ourPlanned != null &&
              ourPlanned.sha256 != latestEntry.sha256) {
            if (await continuesRemote(p, ourPlanned, latestEntry)) {
              // Our already uploaded blob includes this intermediate save.
              nextBaseHashes[p] = ourPlanned.sha256;
              continue;
            }
            if (p == LibraryTree.path) {
              final localBytes = await _readScrubbedLocalBytes(p);
              final remoteBytes = await fetchVerifiedBlob(latestEntry, p);
              final mergedBytes = await _mergeHierarchyJson(
                localBytes,
                remoteBytes,
                exists: latestPathWillExist,
              );
              await writeLocalAndUpdateCache(p, mergedBytes);
              final mergedSha = await sha256BytesBackground(mergedBytes);
              if (!uploadedBlobHashes.contains(mergedSha)) {
                await backend.writeNoteFileBytes(
                  'objects/$mergedSha.blob',
                  mergedBytes,
                );
                uploadedBlobHashes.add(mergedSha);
                uploadedCount++;
              }
              finalManifestFiles[p] = CloudSyncFileEntry(
                sha256: mergedSha,
                size: mergedBytes.length,
                modifiedMs: DateTime.now().millisecondsSinceEpoch,
              );
              nextBaseHashes[p] = mergedSha;
            } else if (p == VaultAppearanceSync.path) {
              final localBytes = await _readScrubbedLocalBytes(p);
              final remoteBytes = await fetchVerifiedBlob(latestEntry, p);
              final mergedBytes = _mergeAppearanceJson(localBytes, remoteBytes);
              await writeLocalAndUpdateCache(p, mergedBytes);
              final mergedSha = await sha256BytesBackground(mergedBytes);
              if (!uploadedBlobHashes.contains(mergedSha)) {
                await backend.writeNoteFileBytes(
                  'objects/$mergedSha.blob',
                  mergedBytes,
                );
                uploadedBlobHashes.add(mergedSha);
                uploadedCount++;
              }
              finalManifestFiles[p] = CloudSyncFileEntry(
                sha256: mergedSha,
                size: mergedBytes.length,
                modifiedMs: DateTime.now().millisecondsSinceEpoch,
              );
              nextBaseHashes[p] = mergedSha;
            } else if (protectActiveEditorFile && p == cleanActiveEdit) {
              // A peer committed this note mid-upload while it is open with an
              // unsaved draft: keep the peer entry, leave the local file and
              // the base untouched, and let the next tick resolve it once.
              finalManifestFiles[p] = latestEntry;
              final oldBase = effectiveBase[p];
              if (oldBase != null) {
                nextBaseHashes[p] = oldBase;
              } else {
                nextBaseHashes.remove(p);
              }
            } else if (CalendarStore.isEventPath(p)) {
              final localBytes = await _readScrubbedLocalBytes(p);
              final clonedPath = await _cloneConflictingCalendarEvent(localBytes);
              if (clonedPath != null) {
                final clonedRaw = await fs.readBytes(clonedPath);
                final clonedBytes = clonedRaw is Uint8List
                    ? clonedRaw
                    : Uint8List.fromList(clonedRaw);
                await recordMetaRefresh(clonedPath, clonedBytes);
                changedLocalPaths.add(clonedPath);
                final clonedSha = await sha256BytesBackground(clonedBytes);
                if (!uploadedBlobHashes.contains(clonedSha)) {
                  await backend.writeNoteFileBytes(
                    'objects/$clonedSha.blob',
                    clonedBytes,
                  );
                  uploadedBlobHashes.add(clonedSha);
                  uploadedCount++;
                }
                finalManifestFiles[clonedPath] = CloudSyncFileEntry(
                  sha256: clonedSha,
                  size: clonedBytes.length,
                  modifiedMs: DateTime.now().millisecondsSinceEpoch,
                );
                nextBaseHashes[clonedPath] = clonedSha;
              } else {
                await _archiveToTrash(p, localBytes, prefix: 'sync-conflict');
              }
              final remoteBytes = await fetchVerifiedBlob(latestEntry, p);
              await writeLocalAndUpdateCache(p, remoteBytes);
              finalManifestFiles[p] = latestEntry;
              nextBaseHashes[p] = latestEntry.sha256;
              downloadedCount++;
              conflictsCount++;
            } else if (MindMapStore.isMapPath(p)) {
              final localBytes = await _readScrubbedLocalBytes(p);
              final remoteBytes = await fetchVerifiedBlob(latestEntry, p);
              if (_hasMindMapParent(remoteBytes, ourPlanned.sha256)) {
                await _archiveToTrash(p, localBytes, prefix: 'sync-prev');
                await writeLocalAndUpdateCache(p, remoteBytes);
                finalManifestFiles[p] = latestEntry;
                nextBaseHashes[p] = latestEntry.sha256;
                downloadedCount++;
                continue;
              }
              final clonedPath = await _cloneConflictingMindMap(localBytes);
              if (clonedPath != null) {
                final clonedRaw = await fs.readBytes(clonedPath);
                final clonedBytes = clonedRaw is Uint8List
                    ? clonedRaw
                    : Uint8List.fromList(clonedRaw);
                await recordMetaRefresh(clonedPath, clonedBytes);
                changedLocalPaths.add(clonedPath);
                final clonedSha = await sha256BytesBackground(clonedBytes);
                if (!uploadedBlobHashes.contains(clonedSha)) {
                  await backend.writeNoteFileBytes(
                    'objects/$clonedSha.blob',
                    clonedBytes,
                  );
                  uploadedBlobHashes.add(clonedSha);
                  uploadedCount++;
                }
                finalManifestFiles[clonedPath] = CloudSyncFileEntry(
                  sha256: clonedSha,
                  size: clonedBytes.length,
                  modifiedMs: DateTime.now().millisecondsSinceEpoch,
                );
                nextBaseHashes[clonedPath] = clonedSha;
              } else {
                await _archiveToTrash(p, localBytes, prefix: 'sync-conflict');
              }
              await writeLocalAndUpdateCache(p, remoteBytes);
              finalManifestFiles[p] = latestEntry;
              nextBaseHashes[p] = latestEntry.sha256;
              downloadedCount++;
              conflictsCount++;
            } else {
              // Preserve our concurrent edit as a conflict copy and keep peer's entry at `p`.
              final localBytes = await _readScrubbedLocalBytes(p);
              final remoteBytes = await fetchVerifiedBlob(latestEntry, p);
              if (p.toLowerCase().endsWith('.md') &&
                  _hasParent(remoteBytes, ourPlanned.sha256)) {
                await _archiveToTrash(p, localBytes, prefix: 'sync-prev');
                await writeLocalAndUpdateCache(p, remoteBytes);
                finalManifestFiles[p] = latestEntry;
                nextBaseHashes[p] = latestEntry.sha256;
                downloadedCount++;
                continue;
              }
              final sibling = await _conflictSiblingPath(p);
              await writeLocalAndUpdateCache(sibling, localBytes);
              final localSha = await sha256BytesBackground(localBytes);
              if (!uploadedBlobHashes.contains(localSha)) {
                await backend.writeNoteFileBytes(
                  'objects/$localSha.blob',
                  localBytes,
                );
                uploadedBlobHashes.add(localSha);
                uploadedCount++;
              }
              finalManifestFiles[sibling] = CloudSyncFileEntry(
                sha256: localSha,
                size: localBytes.length,
                modifiedMs: DateTime.now().millisecondsSinceEpoch,
              );
              nextBaseHashes[sibling] = localSha;
              finalManifestFiles[p] = latestEntry;
              nextBaseHashes[p] = latestEntry.sha256;
              await writeLocalAndUpdateCache(p, remoteBytes);
              downloadedCount++;
              conflictsCount++;
            }
          }
        }
        // Respect paths concurrently deleted by peer if we didn't modify them.
        for (final oldPath in remoteFiles.keys) {
          if (!latestRemote.files.containsKey(oldPath)) {
            final ourPlanned = finalManifestFiles[oldPath];
            if (ourPlanned?.sha256 == remoteFiles[oldPath]?.sha256) {
              finalManifestFiles.remove(oldPath);
              nextBaseHashes.remove(oldPath);
              if (!(protectActiveEditorFile && oldPath == cleanActiveEdit) &&
                  await fs.exists(oldPath)) {
                final localBytes = await _readScrubbedLocalBytes(oldPath);
                if (await sha256BytesBackground(localBytes) != ourPlanned?.sha256) {
                  throw StateError('同步保护：文件已被编辑，已保留本地内容');
                }
                final archived = await _archiveToTrash(oldPath, localBytes);
                if (!archived && !_isInternalMetadataPath(oldPath)) {
                  throw StateError('同步保护：回收站写入失败，已保留原文件');
                }
                checkCancel();
                await fs.delete(oldPath);
                nextMetaCache.remove(oldPath);
                pendingMetaRefresh.remove(oldPath);
                changedLocalPaths.add(oldPath);
                if (archived) archivedTrashCount++;
              }
            }
          }
        }

        // Reconcile concurrent directory additions/deletions from `latestRemote`
        // without resurrecting directories we deliberately deleted locally.
        final latestRemoteKnownDirs = <String>{
          ..._expandDirAndAncestors(
            latestRemote.emptyDirs.where(_isUserSyncDir),
          ),
          ..._ancestorDirsOfFiles(latestRemote.files.keys),
        };
        final latestSurvivingAncestors = _ancestorDirsOfFiles(<String>{
          for (final p in finalManifestFiles.keys)
            if (!_isInternalMetadataPath(p)) p,
          for (final p in skippedLargeSet)
            if (!_isInternalMetadataPath(p)) p,
        });
        keptUserDirs.addAll(latestSurvivingAncestors);
        for (final d in latestRemoteKnownDirs) {
          if (!remoteKnownDirs.contains(d)) {
            // Peer created a brand-new directory during our upload window.
            keptUserDirs.addAll(_expandDirAndAncestors([d]));
            if (!await fs.exists(d)) {
              await fs.ensureDir(d);
              emptyDirsCreatedLocally++;
            }
          }
        }
        final peerConcurrentlyDeletedDirs = remoteKnownDirs
            .where(
              (d) =>
                  !latestRemoteKnownDirs.contains(d) &&
                  !latestSurvivingAncestors.contains(d),
            )
            .toList()
          ..sort(_compareDeepestFirst);
        for (final d in peerConcurrentlyDeletedDirs) {
          final hasKeptChild = keptUserDirs.any((k) => k.startsWith('$d/'));
          if (!hasKeptChild) {
            keptUserDirs.remove(d);
            if (await _deleteIfPhysicallyEmptyDir(d)) {
              emptyDirsRemovedLocally++;
            }
          }
        }
      }

      final mergedEmptyDirs = _computeEmptyDirs(
        keptUserDirs,
        finalManifestFiles,
      );
      final baseMaxRev = math.max(
        math.max(initialRemoteRevision, latestRemote.revision),
        effectiveBaseRevision,
      );
      committedRevision = baseMaxRev + 1;
      final nowUtc = DateTime.now().toUtc();
      committedUpdatedAtMs = nowUtc.millisecondsSinceEpoch;

      onProgress?.call('正在提交云端同步清单 (rev $committedRevision)…');
      if (direct is DirectNoteBackend &&
          !keepBothOnBaselineReset &&
          latestRemote.files.entries.any((e) =>
              !_isInternalMetadataPath(e.key) &&
              !finalManifestFiles.containsKey(e.key) &&
              !explicitlyDeletedFromRemote.containsKey(e.key) &&
              !isTombstonedLocally(e.key, e.value))) {
        throw StateError('同步保护：同步期间文件发生变化，已保留云端内容');
      }
      final sortedPaths = finalManifestFiles.keys.toList()..sort();
      final nextDeletedFiles = <String, String>{
        for (final e in latestRemote.deletedFiles.entries)
          if (!finalManifestFiles.containsKey(e.key)) e.key: e.value,
        for (final e in explicitlyDeletedFromRemote.entries)
          if (!finalManifestFiles.containsKey(e.key)) e.key: e.value,
        for (final e in latestRemote.files.entries)
          if (!finalManifestFiles.containsKey(e.key) &&
              !_isInternalMetadataPath(e.key) &&
              (explicitlyDeletedFromRemote.containsKey(e.key) ||
                  isTombstonedLocally(e.key, e.value)))
            e.key: e.value.sha256,
      };
      final manifestJson = {
        'version': 1,
        'vaultId': committedVaultId,
        'revision': committedRevision,
        'updatedAtMs': committedUpdatedAtMs,
        'appVersion': releaseVersion,
        'platform': Platform.operatingSystem,
        'updatedAt': nowUtc.toIso8601String(),
        'emptyDirs': mergedEmptyDirs,
        if (direct is DirectNoteBackend || nextDeletedFiles.isNotEmpty)
          'deletedFiles': nextDeletedFiles,
        'files': {
          for (final p in sortedPaths) p: finalManifestFiles[p]!.toJson(),
        },
      };
      checkCancel();
      await backend.writeNoteFileBytes(
        manifestFileName,
        utf8.encode(const JsonEncoder.withIndent('  ').convert(manifestJson)),
      );
      await backend.notifyRemoteChanged(sourceDevice: Platform.operatingSystem);
    }

    // 8. Apply synced appearance preferences if `.recording/app-appearance-sync.json` arrived/updated.
    if (appSettings != null &&
        changedLocalPaths.contains(VaultAppearanceSync.path)) {
      final applied = await VaultAppearanceSync.applyToSettings(
        fs,
        appSettings!,
      );
      if (applied) {
        try {
          await appSettings!.save();
        } catch (_) {}
      }
    }

    // 9. Batch-refresh metadata cache (one fs.list per parent dir), then save
    //    updated local 3-way baseline & notify UI controllers.
    checkCancel();
    await _flushMetaCacheBatch(pendingMetaRefresh, nextMetaCache);
    final persistedEmptyDirs = _computeEmptyDirs(
      keptUserDirs,
      finalManifestFiles,
    );
    final totalEmptyDirsSynced =
        emptyDirsCreatedLocally + emptyDirsRemovedLocally;
    await _saveLocalBaseState(
      notesRoot: syncRootId,
      vaultId: committedVaultId,
      revision: committedRevision,
      files: nextBaseHashes,
      dirs: persistedEmptyDirs,
      fileMetaCache: nextMetaCache,
    );
    // Prune local deletion tombstones that have now been safely committed to cloud.
    if (localDeletedFiles.isNotEmpty || localDeletedDirs.isNotEmpty) {
      final remainingDelFiles = Map<String, int>.of(localDeletedFiles)
        ..removeWhere((p, _) => !finalManifestFiles.containsKey(p));
      final remainingDelDirs = Map<String, int>.of(localDeletedDirs)
        ..removeWhere((d, _) => !keptUserDirs.contains(d));
      await VaultRepository.writeLocalDeletions(
        fs,
        files: remainingDelFiles,
        dirs: remainingDelDirs,
      );
    }
    if (changedLocalPaths.isNotEmpty || totalEmptyDirsSynced > 0) {
      VaultChanges.bump(fs, fromRemoteSync: true);
    }

    final sortedChanged = changedLocalPaths.toList()..sort();
    deferredModifiedFiles.sort();
    return CloudGlassSyncReport(
      notesRoot: notesRoot,
      uploaded: uploadedCount,
      downloaded: downloadedCount,
      conflictsSaved: conflictsCount,
      archivedToTrash: archivedTrashCount,
      emptyDirsSynced: totalEmptyDirsSynced,
      totalFiles: finalManifestFiles.length,
      changedPaths: sortedChanged,
      skippedLargeFiles: skippedLargeFiles,
      deferredModifiedFiles: deferredModifiedFiles,
      manifestRevision: committedRevision,
      manifestUpdatedAtMs: committedUpdatedAtMs,
      metaCacheHits: localScan.cacheHits,
    );
  }

  static bool _isInternalMetadataPath(String path) {
    if (path == '.recording' || path.startsWith('.recording/')) return true;
    return path.split('/').any((seg) => seg == '.recording');
  }

  static bool _isUuidInternalRecordPath(String path) =>
      path.startsWith('.recording/calendar/events/') ||
      path.startsWith('.recording/mindmaps/') ||
      path.startsWith('.recording/chats/') ||
      path.startsWith('.recording/projects/');

  static bool _isUserSyncDir(String dir) {
    if (dir.isEmpty || _skipSyncPath(dir)) return false;
    final segs = dir.split('/');
    for (final seg in segs) {
      if (seg.isEmpty || seg.startsWith('.') || seg == 'assets') {
        return false;
      }
    }
    return true;
  }

  static Set<String> _expandDirAndAncestors(Iterable<String> dirs) {
    final out = <String>{};
    for (final raw in dirs) {
      var cur = raw;
      while (cur.isNotEmpty) {
        if (_isUserSyncDir(cur)) out.add(cur);
        final slash = cur.lastIndexOf('/');
        cur = slash > 0 ? cur.substring(0, slash) : '';
      }
    }
    return out;
  }

  static Set<String> _ancestorDirsOfFiles(Iterable<String> filePaths) {
    final out = <String>{};
    for (final p in filePaths) {
      if (p.startsWith('.recording/')) continue;
      var slash = p.lastIndexOf('/');
      while (slash > 0) {
        final dir = p.substring(0, slash);
        if (_isUserSyncDir(dir)) out.add(dir);
        slash = p.lastIndexOf('/', slash - 1);
      }
    }
    return out;
  }

  static Set<String> _reconcileThreeWayUserDirs({
    required Set<String> localUserDirs,
    required Set<String> remoteKnownDirs,
    required Set<String> baseKnownDirs,
    required Set<String> requiredFileAncestors,
    bool Function(String dir)? isDirLocallyDeleted,
  }) {
    final kept = <String>{...requiredFileAncestors};
    final allDirs = <String>{...localUserDirs, ...remoteKnownDirs};
    for (final d in allDirs) {
      if (!_isUserSyncDir(d)) continue;
      final inLocal = localUserDirs.contains(d);
      final inRemote = remoteKnownDirs.contains(d);
      final inBase = baseKnownDirs.contains(d);
      if (inLocal && inRemote) {
        kept.add(d);
      } else if (inLocal && !inRemote && !inBase) {
        kept.add(d);
      } else if (!inLocal && inRemote && !inBase) {
        if (isDirLocallyDeleted?.call(d) != true) {
          kept.add(d);
        }
      }
    }
    return _expandDirAndAncestors(kept);
  }

  static int _compareDeepestFirst(String a, String b) {
    final depthA = '/'.allMatches(a).length;
    final depthB = '/'.allMatches(b).length;
    if (depthA != depthB) return depthB.compareTo(depthA);
    return b.compareTo(a);
  }

  Future<bool> _pruneEmptyAuxiliaryDirTree(String auxDir) async {
    try {
      if (!await fs.exists(auxDir)) return true;
      final children = await fs.list(auxDir);
      for (final child in children) {
        if (!child.isDirectory) return false;
        final ok = await _pruneEmptyAuxiliaryDirTree('$auxDir/${child.name}');
        if (!ok) return false;
      }
      await fs.delete(auxDir);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _deleteIfPhysicallyEmptyDir(String dir) async {
    if (!_isUserSyncDir(dir)) return false;
    try {
      if (!await fs.exists(dir)) return false;
      var remaining = await fs.list(dir);
      for (final node in remaining) {
        if (!node.isDirectory) return false;
        if (node.name == '.recording' || node.name == 'assets') {
          final cleaned = await _pruneEmptyAuxiliaryDirTree(
            '$dir/${node.name}',
          );
          if (!cleaned) return false;
        } else {
          return false;
        }
      }
      remaining = await fs.list(dir);
      if (remaining.isNotEmpty) return false;
      await fs.delete(dir);
      return true;
    } catch (_) {
      return false;
    }
  }

  // Publish the old manifest last. Failed copies can resume without changing
  // either the old vault or the local three-way baseline.
  Future<void> _importLegacyNotes(
    DirectNoteBackend drive,
    void Function() checkCancel,
    bool Function()? isCancelled,
  ) async {
    checkCancel();
    final raw = await drive.readNoteFileBytes(
      manifestFileName, legacy: true, isCancelled: isCancelled,
    );
    if (raw == null) return;
    final manifest = jsonDecode(utf8.decode(raw));
    if (manifest is! Map || (manifest['version'] ?? 1) != 1 ||
        manifest['files'] is! Map) {
      throw const FormatException('旧笔记库清单无法识别，已停止迁移');
    }
    final hashes = <String>{};
    for (final value in (manifest['files'] as Map).values) {
      final entry = CloudSyncFileEntry.fromJson(value);
      if (entry == null) throw const FormatException('旧笔记库清单条目无效');
      hashes.add(entry.sha256);
    }
    for (final hash in hashes) {
      checkCancel();
      final path = 'objects/$hash.blob';
      var bytes = await drive.readNoteFileBytes(path, isCancelled: isCancelled);
      if (bytes == null) {
        final source = await drive.readNoteFileBytes(path, legacy: true, isCancelled: isCancelled);
        if (source == null || await sha256BytesBackground(source) != hash) {
          throw const FormatException('旧笔记库对象缺失或损坏，已停止迁移');
        }
        checkCancel();
        await drive.writeNoteFileBytes(path, source);
        bytes = await drive.readNoteFileBytes(path, isCancelled: isCancelled);
      }
      if (bytes == null || await sha256BytesBackground(bytes) != hash) {
        throw const FormatException('新笔记库对象校验失败，已停止迁移');
      }
    }
    checkCancel();
    await drive.refreshManifestDirectoryCache();
    final latest = await drive.readNoteFileBytes(
      manifestFileName, legacy: true, isCancelled: isCancelled,
    );
    if (latest == null || await sha256BytesBackground(latest) != await sha256BytesBackground(raw)) {
      throw StateError('迁移期间旧笔记库已更新，请重新同步');
    }
    if (await drive.readNoteFileBytes(manifestFileName, isCancelled: isCancelled) == null) {
      await drive.writeNoteFileBytes(manifestFileName, raw);
    }
  }

  static bool _canReuseLocalBaseline({
    required String savedNotesRoot,
    required String currentSyncRootId,
    required String savedVaultId,
    required String remoteVaultId,
    required bool remoteInitialized,
    required int savedRevision,
    required int remoteRevision,
    required Map<String, String> savedFiles,
    required Map<String, CloudSyncFileEntry> remoteFiles,
    required List<String> savedDirs,
    required Set<String> remoteEmptyDirs,
  }) {
    if (!remoteInitialized || savedNotesRoot.isEmpty) return false;
    if (savedVaultId.isNotEmpty &&
        remoteVaultId.isNotEmpty &&
        savedVaultId == remoteVaultId) {
      return true;
    }

    final sameRawRoot = savedNotesRoot == currentSyncRootId;
    final savedCanonical = canonicalizeSyncTargetKey(savedNotesRoot);
    final currentCanonical = canonicalizeSyncTargetKey(currentSyncRootId);
    final sameCanonicalTarget =
        sameRawRoot ||
        (savedCanonical.isNotEmpty && savedCanonical == currentCanonical);
    // A path migration only permits the existing revision and content checks
    // below. It cannot by itself establish that two vaults are the same.
    final migratedPath = savedCanonical.endsWith(':/$kLegacyNoteDir') &&
        currentCanonical == savedCanonical.replaceFirst(
          ':/$kLegacyNoteDir', ':$kPureNoteDisplayDirectPath',
        );
    if (!sameCanonicalTarget && !migratedPath) {
      return false;
    }

    if (savedVaultId.isNotEmpty &&
        remoteVaultId.isNotEmpty &&
        savedVaultId != remoteVaultId) {
      // Only reuse baseline across differing vaultIds when `remoteRevision > savedRevision`
      // AND a notebook-scoped user file or UUID record matches byte-for-byte
      // (proving a pre-vaultId client stripped `vaultId` and a peer regenerated it
      // on the exact same vault, rather than switching to a foreign account).
      if (remoteRevision <= savedRevision) return false;
      for (final e in savedFiles.entries) {
        final isScopedUserNote =
            !_isInternalMetadataPath(e.key) && e.key.contains('/');
        if ((isScopedUserNote || _isUuidInternalRecordPath(e.key)) &&
            remoteFiles[e.key]?.sha256 == e.value) {
          return true;
        }
      }
      return false;
    }

    final userSavedDirs = savedDirs.where(_isUserSyncDir).toList();
    final hasUserSaved =
        savedFiles.keys.any((k) => !_isInternalMetadataPath(k)) ||
        userSavedDirs.isNotEmpty;
    if (!hasUserSaved &&
        !savedFiles.keys.any(_isUuidInternalRecordPath)) {
      return true;
    }

    for (final e in savedFiles.entries) {
      if ((!_isInternalMetadataPath(e.key) ||
              _isUuidInternalRecordPath(e.key)) &&
          remoteFiles[e.key]?.sha256 == e.value) {
        return true;
      }
    }
    for (final k in savedFiles.keys) {
      if ((!_isInternalMetadataPath(k) || _isUuidInternalRecordPath(k)) &&
          remoteFiles.containsKey(k)) {
        return true;
      }
    }
    if (userSavedDirs.any(remoteEmptyDirs.contains)) return true;

    final hasUserRemote =
        remoteFiles.keys.any(
          (k) => !_isInternalMetadataPath(k) || _isUuidInternalRecordPath(k),
        ) ||
        remoteEmptyDirs.any(_isUserSyncDir);
    if (!hasUserRemote &&
        remoteVaultId.isEmpty &&
        savedRevision > 0 &&
        remoteRevision > savedRevision) {
      return true;
    }
    return false;
  }

  List<String> _computeEmptyDirs(
    Set<String> mergedAllDirs,
    Map<String, CloudSyncFileEntry> manifestFiles,
  ) {
    final nonEmptyParents = <String>{};
    for (final filePath in manifestFiles.keys) {
      if (_isInternalMetadataPath(filePath)) continue;
      var slash = filePath.lastIndexOf('/');
      while (slash > 0) {
        final parent = filePath.substring(0, slash);
        if (_isUserSyncDir(parent)) nonEmptyParents.add(parent);
        slash = filePath.lastIndexOf('/', slash - 1);
      }
    }
    for (final d in mergedAllDirs) {
      if (!_isUserSyncDir(d)) continue;
      var slash = d.lastIndexOf('/');
      while (slash > 0) {
        final parent = d.substring(0, slash);
        if (_isUserSyncDir(parent)) nonEmptyParents.add(parent);
        slash = d.lastIndexOf('/', slash - 1);
      }
    }
    return mergedAllDirs
        .where((d) => _isUserSyncDir(d) && !nonEmptyParents.contains(d))
        .toList()
      ..sort();
  }

  Future<({
    bool initialized,
    String vaultId,
    int revision,
    int updatedAtMs,
    Map<String, CloudSyncFileEntry> files,
    Map<String, String> deletedFiles,
    Set<String> emptyDirs,
  })> _fetchAndParseRemoteManifest(
    String manifestRelativePath, {
    bool Function()? isCancelled,
  }) async {
    await backend.refreshManifestDirectoryCache();
    final raw = await backend.readNoteFileBytes(
      manifestRelativePath,
      isCancelled: isCancelled,
    );
    final files = <String, CloudSyncFileEntry>{};
    final emptyDirs = <String>{};
    if (raw == null || raw.isEmpty) {
      return (
        initialized: false,
        deletedFiles: const <String,String>{},
        vaultId: '',
        revision: 0,
        updatedAtMs: 0,
        files: files,
        emptyDirs: emptyDirs,
      );
    }
    final decoded = jsonDecode(utf8.decode(raw));
    if (decoded is! Map) {
      throw const FormatException('云端同步清单格式异常，已中止同步以保护本地数据');
    }
    final ver = (decoded['version'] as num?)?.toInt() ?? 1;
    if (ver > 1) {
      throw FormatException(
        '云端同步清单版本 ($ver) 高于当前客户端支持版本，请先升级 PureNote',
      );
    }
    final vaultId = decoded['vaultId'] is String
        ? (decoded['vaultId'] as String).trim()
        : '';
    final rev = (decoded['revision'] as num?)?.toInt() ?? 1;
    final updatedAtMs = (decoded['updatedAtMs'] as num?)?.toInt() ?? 0;
    final fMap = decoded['files'];
    if (backend is DirectNoteBackend && fMap is! Map) {
      throw StateError('同步保护：云端清单不完整，已停止写入');
    }
    if (fMap is Map) {
      for (final entry in fMap.entries) {
        final k = _cleanVaultPath('${entry.key}');
        final v = CloudSyncFileEntry.fromJson(entry.value);
        if (backend is DirectNoteBackend && (k == null || v == null || files.containsKey(k))) {
          throw StateError('同步保护：云端文件记录不完整，已停止写入');
        }
        if (k != null && v != null && !_skipSyncPath(k)) {
          files[k] = v;
        }
      }
    }
    final dList = decoded['emptyDirs'];
    if (dList is List) {
      for (final d in dList) {
        final cleanDir = _cleanVaultPath('$d');
        if (cleanDir != null && !_skipSyncPath(cleanDir)) {
          emptyDirs.add(cleanDir);
        }
      }
    }
    final deletedFiles = <String, String>{};
    if (decoded['deletedFiles'] is Map) {
      for (final e in (decoded['deletedFiles'] as Map).entries) {
        if (e.key is String && e.value is String) {
          final k = _cleanVaultPath(e.key as String);
          final sha = (e.value as String).trim();
          if (k != null && sha.isNotEmpty && !files.containsKey(k)) {
            deletedFiles[k] = sha;
          }
        }
      }
    }
    return (
      initialized: true,
      deletedFiles: deletedFiles,
      vaultId: vaultId,
      revision: rev,
      updatedAtMs: updatedAtMs,
      files: files,
      emptyDirs: emptyDirs,
    );
  }

  static final RegExp _sha256HexRe = RegExp(r'^[0-9a-f]{64}$');

  static bool _isValidSha256Hex(String? value) =>
      value != null && _sha256HexRe.hasMatch(value.trim());

  bool _sameKeyHashes(
    Map<String, CloudSyncFileEntry> a,
    Map<String, CloudSyncFileEntry> b,
  ) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key]?.sha256 != e.value.sha256) return false;
    }
    return true;
  }

  Future<Uint8List> _readScrubbedLocalBytes(String path) async {
    final raw = await fs.readBytes(path);
    final bytes = raw is Uint8List ? raw : Uint8List.fromList(raw);
    return _scrubSecrets(path, bytes);
  }

  Future<void> _flushMetaCacheBatch(
    Map<String, ({int writtenLen, String sha256, int syncedSize})> pending,
    Map<String, CloudSyncFileMetaCacheEntry> cache,
  ) async {
    if (pending.isEmpty) return;
    final byParent =
        <
          String,
          List<MapEntry<String, ({int writtenLen, String sha256, int syncedSize})>>
        >{};
    for (final entry in pending.entries) {
      final slash = entry.key.lastIndexOf('/');
      final parent = slash < 0 ? '' : entry.key.substring(0, slash);
      (byParent[parent] ??= []).add(entry);
    }
    final fallbackNowMs = DateTime.now().millisecondsSinceEpoch;
    for (final group in byParent.entries) {
      Map<String, VaultNode>? nodesByName;
      try {
        final nodes = await fs.list(group.key);
        nodesByName = {
          for (final n in nodes)
            if (!n.isDirectory) n.name: n,
        };
      } catch (_) {
        nodesByName = null;
      }
      for (final item in group.value) {
        final path = item.key;
        final info = item.value;
        final slash = path.lastIndexOf('/');
        final name = slash < 0 ? path : path.substring(slash + 1);
        final hit = nodesByName?[name];
        cache[path] = CloudSyncFileMetaCacheEntry(
          size: hit?.size ?? info.writtenLen,
          modifiedMs: hit?.modified.millisecondsSinceEpoch ?? fallbackNowMs,
          sha256: info.sha256,
          syncedSize: info.syncedSize,
        );
      }
    }
  }

  Future<({
    Map<String, CloudSyncFileEntry> files,
    Map<String, CloudSyncFileMetaCacheEntry> metaCache,
    Set<String> allDirs,
    List<String> skippedLargeFiles,
    int cacheHits,
  })> _scanLocalVault({
    required Map<String, CloudSyncFileMetaCacheEntry> prevMetaCache,
    bool Function()? isCancelled,
  }) async {
    final files = <String, CloudSyncFileEntry>{};
    final nextMetaCache = <String, CloudSyncFileMetaCacheEntry>{};
    final allDirs = <String>{};
    final skippedLargeFiles = <String>[];
    var cacheHits = 0;

    Future<void> walk(String rel) async {
      if (isCancelled?.call() == true) throw StateError('已取消同步');
      // An inaccessible folder must never be interpreted as a deletion.
      final nodes = await fs.list(rel);
      for (final node in nodes) {
        final child = rel.isEmpty ? node.name : '$rel/${node.name}';
        if (_skipSyncPath(child)) continue;
        if (node.isDirectory) {
          allDirs.add(child);
          await walk(child);
          continue;
        }

        final nodeSize = node.size;
        final modMs = node.modified.millisecondsSinceEpoch;

        // 1. Fast-path > 200 MB check without reading a single byte into memory!
        if (nodeSize != null && nodeSize > maxAutoUploadBytes) {
          skippedLargeFiles.add(child);
          continue;
        }

        // 2. Fast-path `(size, modifiedMs)` cache hit: 0-byte disk read!
        if (!_needsScrub(child) && nodeSize != null && modMs > 0) {
          final cached = prevMetaCache[child];
          if (cached != null &&
              cached.size == nodeSize &&
              cached.modifiedMs == modMs) {
            cacheHits++;
            nextMetaCache[child] = cached;
            files[child] = CloudSyncFileEntry(
              sha256: cached.sha256,
              size: cached.syncedSize,
              modifiedMs: modMs,
            );
            continue;
          }
        }

        // 3. New or modified file -> compute sha256 once on demand off main thread.
        if (!_needsScrub(child)) {
          final localFs = fs;
          if (localFs is DirectoryVaultFs) {
            final fullPath = localFs.resolve(child);
            final actualSize = nodeSize ?? await File(fullPath).length();
            if (actualSize > maxAutoUploadBytes) {
              skippedLargeFiles.add(child);
              continue;
            }
            final sha = await sha256FileBackground(fullPath);
            nextMetaCache[child] = CloudSyncFileMetaCacheEntry(
              size: actualSize,
              modifiedMs: modMs,
              sha256: sha,
              syncedSize: actualSize,
            );
            files[child] = CloudSyncFileEntry(
              sha256: sha,
              size: actualSize,
              modifiedMs: modMs,
            );
            continue;
          }

          final raw = await fs.readBytes(child);
          final bytes = raw is Uint8List ? raw : Uint8List.fromList(raw);
          if (bytes.length > maxAutoUploadBytes) {
            skippedLargeFiles.add(child);
            continue;
          }
          String sha;
          try {
            sha = await Isolate.run(() => sha256Bytes(bytes));
          } catch (_) {
            sha = sha256Bytes(bytes);
          }
          final rawLen = nodeSize ?? bytes.length;
          nextMetaCache[child] = CloudSyncFileMetaCacheEntry(
            size: rawLen,
            modifiedMs: modMs,
            sha256: sha,
            syncedSize: bytes.length,
          );
          files[child] = CloudSyncFileEntry(
            sha256: sha,
            size: bytes.length,
            modifiedMs: modMs,
          );
          continue;
        }

        final raw = await fs.readBytes(child);
        final bytes = raw is Uint8List ? raw : Uint8List.fromList(raw);
        if (bytes.length > maxAutoUploadBytes) {
          skippedLargeFiles.add(child);
          continue;
        }
        final scrubbed = _scrubSecrets(child, bytes);
        final sha = await sha256BytesBackground(scrubbed);
        files[child] = CloudSyncFileEntry(
          sha256: sha,
          size: scrubbed.length,
          modifiedMs: modMs,
        );
      }
    }

    await walk('');
    return (
      files: files,
      metaCache: nextMetaCache,
      allDirs: allDirs,
      skippedLargeFiles: skippedLargeFiles,
      cacheHits: cacheHits,
    );
  }

  static bool _skipSyncPath(String path) {
    final slash = path.lastIndexOf('/');
    final name = slash < 0 ? path : path.substring(slash + 1);
    if (name.startsWith(r'~$') ||
        name.endsWith('.tmp') ||
        name.endsWith('.bak') ||
        name.endsWith('.pending')) {
      return true;
    }
    return path == '.recording/cache' ||
        path.startsWith('.recording/cache/') ||
        path == '.recording/trash' ||
        path.startsWith('.recording/trash/') ||
        path == '.recording/locks' ||
        path.startsWith('.recording/locks/') ||
        path == '.recording/restore-staging' ||
        path.startsWith('.recording/restore-staging/') ||
        path == '.recording/projects/ui-state.json' ||
        path == LibraryTree.journal;
  }

  static String? _cleanVaultPath(String raw) {
    final norm = raw.replaceAll('\\', '/').trim();
    if (norm.isEmpty ||
        norm.startsWith('/') ||
        norm.contains(':') ||
        norm.contains('\u0000')) {
      return null;
    }
    final parts = norm.split('/');
    if (parts.any((p) => p.isEmpty || p == '.' || p == '..')) return null;
    return parts.join('/');
  }

  static bool _hasParent(Uint8List bytes, String hash) {
    try {
      final fields = readNoteSummary(utf8.decode(bytes)).fields;
      return (fields['id'] ?? '').isNotEmpty &&
          (fields['pureNoteParents'] ?? '').split(' ').take(16).contains(hash);
    } on FormatException {
      return false;
    }
  }

  static bool _hasMindMapParent(Uint8List bytes, String hash) {
    if (hash.isEmpty) return false;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map) return false;
      final id = decoded['id'];
      final priors = decoded['priorRevisions'];
      if (id is! String || id.isEmpty || priors is! List) return false;
      return priors.take(16).any((entry) => entry is String && entry == hash);
    } catch (_) {
      return false;
    }
  }

  static bool _needsScrub(String path) => path == '.recording/settings.json';

  static Uint8List _scrubSecrets(String path, Uint8List data) {
    if (!_needsScrub(path)) return data;
    try {
      final decoded = jsonDecode(utf8.decode(data));
      if (decoded is Map<String, dynamic>) {
        decoded.remove('apiKey');
        decoded.remove('deepseekApiKey');
        decoded.remove('geminiApiKey');
        decoded.remove('gemini_api_key');
        decoded.remove('googleApiKey');
        decoded.remove('token');
        decoded.remove('bridge_token');
        decoded.remove('vaultPath');
        decoded.remove('vaultUri');
        return Uint8List.fromList(utf8.encode(jsonEncode(decoded)));
      }
    } catch (_) {}
    return data;
  }

  bool _hasNewerUnknownSchemaVersion(Uint8List localBytes, String path) {
    if (!path.startsWith('.recording/') || !path.endsWith('.json')) {
      return false;
    }
    try {
      final m = jsonDecode(utf8.decode(localBytes));
      if (m is Map && m['version'] is int && (m['version'] as int) > 2) {
        return true;
      }
    } catch (_) {}
    return false;
  }

  bool _hasLowerSchemaThanLocal(
    Uint8List localBytes,
    Uint8List remoteBytes,
    String path,
  ) {
    if (!path.startsWith('.recording/') || !path.endsWith('.json')) {
      return false;
    }
    try {
      final loc = jsonDecode(utf8.decode(localBytes));
      final rem = jsonDecode(utf8.decode(remoteBytes));
      if (loc is Map && rem is Map) {
        final lv = loc['version'];
        final rv = rem['version'];
        if (lv is int && rv is int && lv > rv) return true;
      }
    } catch (_) {}
    return false;
  }

  Uint8List _mergeAppearanceJson(Uint8List localBytes, Uint8List remoteBytes) {
    try {
      final loc = jsonDecode(utf8.decode(localBytes));
      final rem = jsonDecode(utf8.decode(remoteBytes));
      if (loc is Map && rem is Map) {
        final locTs = (loc['updatedAtMs'] as num?)?.toInt() ?? 0;
        final remTs = (rem['updatedAtMs'] as num?)?.toInt() ?? 0;
        return locTs > remTs ? localBytes : remoteBytes;
      }
    } catch (_) {}
    return remoteBytes;
  }

  Future<({Uint8List bytes, bool repaired})> _sanitizeHierarchyBytes(
    Uint8List rawBytes, {
    required Future<bool> Function(String path) exists,
  }) async {
    try {
      final outcome = await LibraryTree.decodeOrRepairV1(
        utf8.decode(rawBytes),
        existsOnDisk: exists,
      );
      if (!outcome.repaired) return (bytes: rawBytes, repaired: false);
      return (
        bytes: Uint8List.fromList(utf8.encode(jsonEncode(outcome.data))),
        repaired: true,
      );
    } catch (_) {
      return (bytes: rawBytes, repaired: false);
    }
  }

  Future<Uint8List> _mergeHierarchyJson(
    Uint8List localBytes,
    Uint8List remoteBytes, {
    Future<bool> Function(String path)? exists,
  }) async {
    final checkExists = exists ?? fs.exists;
    try {
      final loc = (await LibraryTree.decodeOrRepairV1(
        utf8.decode(localBytes),
        existsOnDisk: checkExists,
      )).data;
      final rem = (await LibraryTree.decodeOrRepairV1(
        utf8.decode(remoteBytes),
        existsOnDisk: checkExists,
      )).data;

      final locNodes = Map<String, String>.from(loc['nodes'] as Map);
      final remNodes = Map<String, String>.from(rem['nodes'] as Map);

      // If both sides list the exact same path under different IDs, keep local's
      // ID and remap remote's references in order/stars/timestamps.
      final remIdRemap = <String, String>{};
      final combinedPathToId = <String, String>{};
      for (final e in remNodes.entries) {
        final localSamePath = locNodes[e.key];
        if (localSamePath != null && localSamePath != e.value) {
          remIdRemap[e.value] = localSamePath;
          combinedPathToId[e.key] = localSamePath;
        } else {
          combinedPathToId[e.key] = e.value;
        }
      }
      for (final e in locNodes.entries) {
        combinedPathToId[e.key] = e.value;
      }

      // Deduplicate node IDs that appear under two different paths (e.g. a
      // file/book renamed on one device while the peer still has the old path).
      final idToPaths = <String, List<String>>{};
      for (final e in combinedPathToId.entries) {
        (idToPaths[e.value] ??= <String>[]).add(e.key);
      }

      final mergedNodes = <String, dynamic>{};
      final usedIds = <String>{};
      final extraOrderByParent = <String, List<String>>{};

      for (final e in idToPaths.entries) {
        final nodeId = e.key;
        final paths = e.value;
        if (paths.length == 1) {
          mergedNodes[paths.first] = nodeId;
          usedIds.add(nodeId);
          continue;
        }

        final alive = <String>[];
        for (final p in paths) {
          if (await checkExists(p)) alive.add(p);
        }

        if (alive.isNotEmpty) {
          // Prefer a path that exists after sync (local first when both exist).
          final winner = alive.firstWhere(
            locNodes.containsKey,
            orElse: () => alive.last,
          );
          mergedNodes[winner] = nodeId;
          usedIds.add(nodeId);
          for (final other in alive) {
            if (other == winner) continue;
            var fresh = newId();
            while (usedIds.contains(fresh)) {
              fresh = newId();
            }
            mergedNodes[other] = fresh;
            usedIds.add(fresh);
            (extraOrderByParent[libraryParent(other)] ??= <String>[]).add(
              fresh,
            );
          }
        } else {
          final fallback = paths.firstWhere(
            locNodes.containsKey,
            orElse: () => paths.last,
          );
          mergedNodes[fallback] = nodeId;
          usedIds.add(nodeId);
        }
      }

      String mapRemId(String id) => remIdRemap[id] ?? id;
      final mergedOrder = <String, dynamic>{};
      final locOrder = loc['order'] as Map;
      final remOrder = rem['order'] as Map;
      for (final key in {
        ...locOrder.keys,
        ...remOrder.keys,
        ...extraOrderByParent.keys,
      }) {
        final parentKey = '$key';
        final a = ((locOrder[key] as List?) ?? const []).cast<String>();
        final b = ((remOrder[key] as List?) ?? const [])
            .cast<String>()
            .map(mapRemId);
        final extras = extraOrderByParent[parentKey] ?? const <String>[];
        final seen = <String>{};
        final combined = <String>[];
        for (final id in [...a, ...b, ...extras]) {
          if (usedIds.contains(id) && seen.add(id)) {
            combined.add(id);
          }
        }
        if (combined.isNotEmpty) mergedOrder[parentKey] = combined;
      }

      final stars = <String>{
        ...((loc['bookStars'] as List?) ?? const [])
            .cast<String>()
            .where(usedIds.contains),
        ...((rem['bookStars'] as List?) ?? const [])
            .cast<String>()
            .map(mapRemId)
            .where(usedIds.contains),
      };

      final mergedTimestamps = <String, int>{};
      final remTs = rem['bookTimestamps'];
      if (remTs is Map) {
        for (final e in remTs.entries) {
          if (e.key is String && e.value is int) {
            final id = mapRemId(e.key as String);
            if (usedIds.contains(id) && (e.value as int) > 86400000) {
              final prev = mergedTimestamps[id] ?? 0;
              if ((e.value as int) > prev) {
                mergedTimestamps[id] = e.value as int;
              }
            }
          }
        }
      }
      final locTs = loc['bookTimestamps'];
      if (locTs is Map) {
        for (final e in locTs.entries) {
          if (e.key is String && e.value is int) {
            final id = e.key as String;
            if (usedIds.contains(id) && (e.value as int) > 86400000) {
              final prev = mergedTimestamps[id] ?? 0;
              if ((e.value as int) > prev) {
                mergedTimestamps[id] = e.value as int;
              }
            }
          }
        }
      }

      final mergedJson = jsonEncode({
        ...loc,
        'version': loc['version'] ?? 1,
        'nodes': mergedNodes,
        'order': mergedOrder,
        'bookStars': stars.toList(),
        if (mergedTimestamps.isNotEmpty) 'bookTimestamps': mergedTimestamps,
      });
      // Final invariant assertion so sync can never persist a conflicting tree.
      LibraryTree.decode(mergedJson);
      return Uint8List.fromList(utf8.encode(mergedJson));
    } catch (_) {
      final sanitizedRemote = await _sanitizeHierarchyBytes(
        remoteBytes,
        exists: checkExists,
      );
      try {
        LibraryTree.decode(utf8.decode(sanitizedRemote.bytes));
        return sanitizedRemote.bytes;
      } catch (_) {
        final sanitizedLocal = await _sanitizeHierarchyBytes(
          localBytes,
          exists: checkExists,
        );
        return sanitizedLocal.bytes;
      }
    }
  }

  Future<String?> _cloneConflictingMindMap(
    Uint8List sourceBytes, {
    String labelSuffix = '冲突副本',
  }) async {
    try {
      final rawText = utf8.decode(sourceBytes);
      final decoded = jsonDecode(rawText);
      final origId = decoded is Map && decoded['id'] is String
          ? decoded['id'] as String
          : '00000000-0000-4000-8000-000000000000';
      final map = MindMapStore.decodeFile(MindMapStore.path(origId), rawText);
      var id = newId();
      while (await fs.exists(MindMapStore.path(id))) {
        id = newId();
      }
      final target = MindMapStore.path(id);
      final cleanTitle = map.title.trim().isEmpty ? '未命名思维导图' : map.title.trim();
      final nextTitle = cleanTitle.contains('（$labelSuffix）')
          ? cleanTitle
          : '$cleanTitle（$labelSuffix）';
      await _ensureParentDir(target);
      await fs.writeStringAtomic(
        target,
        map
            .copyWith(
              id: id,
              title: nextTitle,
              priorRevisions: const [],
            )
            .encode(),
      );
      return target;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _cloneConflictingCalendarEvent(Uint8List localBytes) async {
    try {
      final rawText = utf8.decode(localBytes);
      final decoded = jsonDecode(rawText);
      final origId = decoded is Map && decoded['id'] is String
          ? decoded['id'] as String
          : '00000000-0000-4000-8000-000000000000';
      final event = CalendarStore.decodeFile(
        CalendarStore.path(origId),
        rawText,
      );
      var id = newId();
      while (await fs.exists(CalendarStore.path(id))) {
        id = newId();
      }
      final target = CalendarStore.path(id);
      await _ensureParentDir(target);
      await fs.writeStringAtomic(target, event.copyWith(id: id).encode());
      return target;
    } catch (_) {
      return null;
    }
  }

  /// True when [candidate] is a `<base> (<label> <stamp>[-n])<ext>` sibling of
  /// [path] produced by [_conflictSiblingPath].
  static bool _isConflictSiblingOf(String candidate, String path) {
    final slash = path.lastIndexOf('/');
    final parent = slash < 0 ? '' : path.substring(0, slash + 1);
    final file = slash < 0 ? path : path.substring(slash + 1);
    final dot = file.lastIndexOf('.');
    final base = dot > 0 ? file.substring(0, dot) : file;
    final ext = dot > 0 ? file.substring(dot) : '';
    final prefix = '$parent$base (';
    if (!candidate.startsWith(prefix) || !candidate.endsWith(')$ext')) {
      return false;
    }
    final inner = candidate.substring(
      prefix.length,
      candidate.length - ext.length - 1,
    );
    return RegExp(r'^(云端更新|冲突副本) \d{8}-\d{4}(-\d+)?$').hasMatch(inner);
  }

  Future<String> _conflictSiblingPath(
    String path, {
    String labelPrefix = '冲突副本',
  }) async {
    final slash = path.lastIndexOf('/');
    final parent = slash < 0 ? '' : path.substring(0, slash);
    final file = slash < 0 ? path : path.substring(slash + 1);
    final dot = file.lastIndexOf('.');
    final base = dot > 0 ? file.substring(0, dot) : file;
    final ext = dot > 0 ? file.substring(dot) : '';
    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}-${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
    var index = 1;
    while (true) {
      final suffix =
          index == 1 ? '$labelPrefix $stamp' : '$labelPrefix $stamp-$index';
      final name = '$base ($suffix)$ext';
      final candidate = parent.isEmpty ? name : '$parent/$name';
      if (!await fs.exists(candidate)) return candidate;
      index++;
    }
  }

  Future<bool> _archiveToTrash(
    String originalPath,
    Uint8List bytes, {
    String prefix = 'sync',
  }) async {
    if ((prefix == 'sync-prev' || prefix == 'sync') &&
        _isInternalMetadataPath(originalPath)) {
      return false;
    }
    try {
      final id = '$prefix-${newId()}';
      final dir = '.recording/trash/$id';
      final payloadDir = '$dir/payload';
      await fs.ensureDir(payloadDir);
      final slash = originalPath.lastIndexOf('/');
      final fileName =
          slash < 0 ? originalPath : originalPath.substring(slash + 1);
      await fs.writeBytesAtomic('$payloadDir/$fileName', bytes);
      await fs.writeStringAtomic(
        '$dir/manifest.json',
        jsonEncode({
          'original': originalPath,
          'directory': false,
          'deletedAt': DateTime.now().toIso8601String(),
        }),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _ensureParentDir(String path) async {
    final slash = path.lastIndexOf('/');
    if (slash > 0) {
      await fs.ensureDir(path.substring(0, slash));
    }
  }

  Future<({
    String savedNotesRoot,
    String vaultId,
    int revision,
    Map<String, String> files,
    List<String> dirs,
    Map<String, CloudSyncFileMetaCacheEntry> fileMetaCache,
  })> _loadLocalBaseState() async {
    try {
      if (!await fs.exists(localBaseStatePath)) {
        return (
          savedNotesRoot: '',
          vaultId: '',
          revision: 0,
          files: const <String, String>{},
          dirs: const <String>[],
          fileMetaCache: const <String, CloudSyncFileMetaCacheEntry>{},
        );
      }
      final decoded = jsonDecode(await fs.readString(localBaseStatePath));
      if (decoded is! Map) {
        return (
          savedNotesRoot: '',
          vaultId: '',
          revision: 0,
          files: const <String, String>{},
          dirs: const <String>[],
          fileMetaCache: const <String, CloudSyncFileMetaCacheEntry>{},
        );
      }
      // Note: `fileMetaCache` depends only on local disk `(size, modifiedMs) -> sha256`,
      // so it stays valid across channel/root switches, while 3-way `files` & `dirs`
      // baselines are validated against `savedNotesRoot` / `vaultId`.
      final metaCache = <String, CloudSyncFileMetaCacheEntry>{};
      if (decoded['fileMetaCache'] is Map) {
        for (final e in (decoded['fileMetaCache'] as Map).entries) {
          if (e.key is String) {
            final parsed = CloudSyncFileMetaCacheEntry.fromJson(e.value);
            if (parsed != null) metaCache[e.key as String] = parsed;
          }
        }
      }
      final savedNotesRoot = decoded['notesRoot'] is String
          ? (decoded['notesRoot'] as String).trim()
          : '';
      final vaultId = decoded['vaultId'] is String
          ? (decoded['vaultId'] as String).trim()
          : '';
      final rev = (decoded['revision'] as num?)?.toInt() ?? 0;
      final files = <String, String>{};
      if (decoded['files'] is Map) {
        for (final e in (decoded['files'] as Map).entries) {
          if (e.key is String && e.value is String) {
            files[e.key as String] = e.value as String;
          }
        }
      }
      final dirs = <String>[
        if (decoded['dirs'] is List)
          for (final d in decoded['dirs'] as List)
            if (d is String) d,
      ];
      return (
        savedNotesRoot: savedNotesRoot,
        vaultId: vaultId,
        revision: rev,
        files: files,
        dirs: dirs,
        fileMetaCache: metaCache,
      );
    } catch (_) {
      return (
        savedNotesRoot: '',
        vaultId: '',
        revision: 0,
        files: const <String, String>{},
        dirs: const <String>[],
        fileMetaCache: const <String, CloudSyncFileMetaCacheEntry>{},
      );
    }
  }

  Future<void> _saveLocalBaseState({
    required String notesRoot,
    required String vaultId,
    required int revision,
    required Map<String, String> files,
    required List<String> dirs,
    required Map<String, CloudSyncFileMetaCacheEntry> fileMetaCache,
  }) async {
    final payload = jsonEncode({
      'version': 1,
      if (vaultId.isNotEmpty) 'vaultId': vaultId,
      'revision': revision,
      'notesRoot': notesRoot,
      'lastSyncedAt': DateTime.now().toUtc().toIso8601String(),
      'dirs': dirs,
      'files': files,
      'fileMetaCache': {
        for (final e in fileMetaCache.entries) e.key: e.value.toJson(),
      },
    });
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        await fs.ensureDir('.recording/cache');
        await fs.writeStringAtomic(localBaseStatePath, payload);
        return;
      } catch (error) {
        if (attempt == 1) {
          rethrow;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  }
}
