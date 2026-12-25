import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Result of a non-destructive Windows legacy support directory migration.
class LegacySupportMigrationReport {
  const LegacySupportMigrationReport({
    this.migrated = false,
    this.alreadyCompleted = false,
    this.recoveredAppSettings = false,
    this.copiedFiles = 0,
    this.skippedExisting = 0,
  });

  final bool migrated;
  final bool alreadyCompleted;
  final bool recoveredAppSettings;
  final int copiedFiles;
  final int skippedExisting;
}

/// Non-destructive migration helpers when transitioning PureNote from the
/// historical `Recording` Windows identity (`%APPDATA%\app.recording\Recording`
/// and `Documents\Recording`) to `PureNote` (`%APPDATA%\PureNote\PureNote` and
/// `Documents\PureNote`).
///
/// Safety guarantees:
/// - Never deletes legacy directories or files (they stay intact as backup).
/// - Never overwrites user-modified files in the target `PureNote` folder.
/// - Self-heals an untouched blank default `app.json` created when an earlier
///   post-install launch ran under Windows 11 RedirectionGuard and could not
///   traverse a junctioned `%APPDATA%\app.recording` folder (PN-BUG-041).
/// - Atomic `.tmp -> rename` file copy per item and skips symlinks / `.tmp`.
/// - Preserves existing `Documents/Recording` vaults for returning users while
///   defaulting fresh installs to `Documents/PureNote`.
abstract final class LegacyDataMigration {
  static const String sentinelFileName = '.migrated_from_recording';
  static const int currentMigrationVersion = 2;

  /// Migrates legacy Windows app-support data (`app.json`, DPAPI `.key` files,
  /// cloud credentials, `tsnet_state`, downloaded local `models/`, etc.) from
  /// `%APPDATA%\app.recording\Recording` into `%APPDATA%\PureNote\PureNote`.
  ///
  /// Windows DPAPI keys are bound to the logged-in Windows user account rather
  /// than executable or directory path, so copied `.key` / credential files
  /// decrypt seamlessly after migration.
  static Future<LegacySupportMigrationReport> migrateWindowsSupportDirIfNeeded({
    Directory? legacyDirOverride,
    Directory? targetDirOverride,
    String? userHomeOverride,
  }) async {
    final hasOverrides =
        legacyDirOverride != null || targetDirOverride != null;
    if (!hasOverrides) {
      if (!Platform.isWindows) {
        return const LegacySupportMigrationReport();
      }
      final sandboxDir =
          Platform.environment['PURENOTE_SANDBOX_DIR']?.trim() ?? '';
      if (sandboxDir.isNotEmpty) {
        return const LegacySupportMigrationReport();
      }
    }

    final Directory targetDir;
    final Directory legacyDir;
    if (hasOverrides) {
      if (legacyDirOverride == null || targetDirOverride == null) {
        throw ArgumentError(
          'Both legacyDirOverride and targetDirOverride must be supplied.',
        );
      }
      legacyDir = legacyDirOverride;
      targetDir = targetDirOverride;
    } else {
      targetDir = await getApplicationSupportDirectory();
      final appData = (Platform.environment['APPDATA'] ?? '').trim();
      final roamingBase = appData.isNotEmpty
          ? appData
          : targetDir.parent.parent.path;
      legacyDir = Directory(p.join(roamingBase, 'app.recording', 'Recording'));
    }

    final normLegacy = p.normalize(legacyDir.absolute.path).toLowerCase();
    final normTarget = p.normalize(targetDir.absolute.path).toLowerCase();
    if (normLegacy == normTarget) {
      return const LegacySupportMigrationReport();
    }

    final sentinel = File(p.join(targetDir.path, sentinelFileName));
    final sentinelVersion = await _readSentinelVersion(sentinel);
    if (sentinelVersion >= currentMigrationVersion) {
      return const LegacySupportMigrationReport(alreadyCompleted: true);
    }

    bool legacyAccessible;
    try {
      legacyAccessible = await legacyDir.exists();
      if (legacyAccessible) {
        // Probe actual directory readability so RedirectionGuard / ACL failures
        // never silently mark migration complete.
        await legacyDir.list(followLinks: false).take(1).toList();
      }
    } catch (_) {
      return const LegacySupportMigrationReport();
    }
    if (!legacyAccessible) {
      return const LegacySupportMigrationReport();
    }

    await targetDir.create(recursive: true);

    var copied = 0;
    var skipped = 0;
    var recoveredAppSettings = false;
    final homeDir = userHomeOverride ??
        Platform.environment[Platform.isLinux ? 'HOME' : 'USERPROFILE'] ??
        '';

    Future<void> copyTree(Directory src, Directory dst, {bool isRoot = false}) async {
      await for (final entity in src.list(followLinks: false)) {
        if (entity is Link) continue;
        final name = p.basename(entity.path);
        if (name.isEmpty ||
            name == sentinelFileName ||
            name.endsWith('.tmp') ||
            name == 'crash_diagnostics.log') {
          continue;
        }
        final destPath = p.join(dst.path, name);
        if (entity is Directory) {
          final subDst = Directory(destPath);
          if (!await subDst.exists()) {
            await subDst.create(recursive: true);
          }
          await copyTree(entity, subDst);
        } else if (entity is File) {
          final destFile = File(destPath);
          if (await destFile.exists()) {
            if (isRoot &&
                name.toLowerCase() == 'app.json' &&
                await _shouldRecoverBlankAppSettings(
                  targetAppJson: destFile,
                  legacyAppJson: entity,
                  homeDir: homeDir,
                )) {
              try {
                final backup = File(
                  p.join(dst.path, 'app.json.default-before-migrate.bak'),
                );
                if (!await backup.exists()) {
                  await destFile.copy(backup.path);
                }
                final tmp = File('$destPath.migrate.tmp');
                await entity.copy(tmp.path);
                await tmp.rename(destFile.path);
                copied++;
                recoveredAppSettings = true;
                continue;
              } catch (_) {
                try {
                  final stale = File('$destPath.migrate.tmp');
                  if (await stale.exists()) await stale.delete();
                } catch (_) {}
              }
            }
            skipped++;
            continue;
          }
          try {
            final tmp = File('$destPath.migrate.tmp');
            await entity.copy(tmp.path);
            await tmp.rename(destFile.path);
            copied++;
          } catch (_) {
            // Skip transient locked files without aborting remaining items.
            try {
              final stale = File('$destPath.migrate.tmp');
              if (await stale.exists()) await stale.delete();
            } catch (_) {}
          }
        }
      }
    }

    await copyTree(legacyDir, targetDir, isRoot: true);

    try {
      final tmpSentinel = File('${sentinel.path}.tmp');
      await tmpSentinel.writeAsString(
        jsonEncode({
          'version': currentMigrationVersion,
          'migratedUtc': DateTime.now().toUtc().toIso8601String(),
          'copiedFiles': copied,
          'skippedExisting': skipped,
          'recoveredAppSettings': recoveredAppSettings,
        }),
        flush: true,
      );
      await tmpSentinel.rename(sentinel.path);
    } catch (_) {
      // Never block app startup if sentinel write fails.
    }

    return LegacySupportMigrationReport(
      migrated: copied > 0 || recoveredAppSettings,
      recoveredAppSettings: recoveredAppSettings,
      copiedFiles: copied,
      skippedExisting: skipped,
    );
  }

  static Future<int> _readSentinelVersion(File sentinel) async {
    if (!await sentinel.exists()) return 0;
    try {
      final decoded = jsonDecode(await sentinel.readAsString());
      if (decoded is Map && decoded['version'] is int) {
        return decoded['version'] as int;
      }
      return 1;
    } catch (_) {
      return 1;
    }
  }

  static Future<bool> _shouldRecoverBlankAppSettings({
    required File targetAppJson,
    required File legacyAppJson,
    required String homeDir,
  }) async {
    try {
      final targetDecoded = jsonDecode(await targetAppJson.readAsString());
      final legacyDecoded = jsonDecode(await legacyAppJson.readAsString());
      if (targetDecoded is! Map || legacyDecoded is! Map) return false;
      final targetMap = Map<String, dynamic>.from(targetDecoded);
      final legacyMap = Map<String, dynamic>.from(legacyDecoded);
      if (!isUntouchedDefaultAppSettings(
        targetMap,
        legacyMap,
        homeDir: homeDir,
      )) {
        return false;
      }
      // Never replace if the target's default vault folder already contains
      // real user notes or books (ignoring internal `.recording` metadata).
      final targetVault = (targetMap['vaultPath'] is String)
          ? (targetMap['vaultPath'] as String).trim()
          : '';
      if (targetVault.isNotEmpty && await _vaultHasUserContent(targetVault)) {
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _vaultHasUserContent(String vaultPath) async {
    final dir = Directory(vaultPath);
    if (!await dir.exists()) return false;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        final name = p.basename(entity.path);
        if (name.isEmpty || name.startsWith('.')) continue;
        return true;
      }
    } catch (_) {
      // Be conservative when unreadable.
      return true;
    }
    return false;
  }

  /// Pure check determining whether [targetJson] is an untouched auto-created
  /// default settings file whereas [legacyJson] holds meaningful prior user
  /// customization (e.g. custom `vaultPath`, theme/accent, sync mode, AI setup).
  static bool isUntouchedDefaultAppSettings(
    Map<String, dynamic> targetJson,
    Map<String, dynamic> legacyJson, {
    String homeDir = '',
  }) {
    String str(Map<String, dynamic> m, String k, [String fb = '']) =>
        m[k] is String ? (m[k] as String).trim() : fb;
    bool isEmptyMapOrMissing(Map<String, dynamic> m, String k) {
      final v = m[k];
      return v == null || (v is Map && v.isEmpty);
    }
    bool isEmptyListOrMissing(Map<String, dynamic> m, String k) {
      final v = m[k];
      return v == null || (v is List && v.isEmpty);
    }

    // Target must still match factory defaults on user-customizable fields.
    if (str(targetJson, 'theme', 'system') != 'system') return false;
    if (str(targetJson, 'language', 'system') != 'system') return false;
    if (str(targetJson, 'accent', 'obsidian') != 'obsidian') return false;
    if (str(targetJson, 'accentHex').isNotEmpty) return false;
    if (str(targetJson, 'pureNoteSyncMode', 'purecloud') != 'purecloud') {
      return false;
    }
    if (str(targetJson, 'cloudMirrorProvider', 'off') != 'off') return false;
    if (str(targetJson, 'aiCustomPrompt').isNotEmpty) return false;
    if (!isEmptyMapOrMissing(targetJson, 'wallpapers')) return false;
    if (!isEmptyMapOrMissing(targetJson, 'aiProfiles')) return false;
    if (!isEmptyListOrMissing(targetJson, 'recentAccents')) return false;

    final targetVault = str(targetJson, 'vaultPath');
    final normTargetVault = _normalizeComparePath(targetVault);
    final allowedDefaultVaults = <String>{''};
    if (homeDir.trim().isNotEmpty) {
      allowedDefaultVaults.add(
        _normalizeComparePath(p.join(homeDir, 'Documents', 'Recording')),
      );
      allowedDefaultVaults.add(
        _normalizeComparePath(p.join(homeDir, 'Documents', 'PureNote')),
      );
    } else if (normTargetVault.endsWith('/documents/recording') ||
        normTargetVault.endsWith('/documents/purenote')) {
      allowedDefaultVaults.add(normTargetVault);
    }
    if (!allowedDefaultVaults.contains(normTargetVault)) return false;

    // Legacy must actually contain distinct user configuration worth restoring.
    final legacyVault = _normalizeComparePath(str(legacyJson, 'vaultPath'));
    if (legacyVault.isNotEmpty && legacyVault != normTargetVault) return true;
    if (str(legacyJson, 'theme', 'system') != 'system') return true;
    if (str(legacyJson, 'language', 'system') != 'system') return true;
    if (str(legacyJson, 'accent', 'obsidian') != 'obsidian') return true;
    if (str(legacyJson, 'accentHex').isNotEmpty) return true;
    if (str(legacyJson, 'pureNoteSyncMode', 'purecloud') != 'purecloud') {
      return true;
    }
    if (str(legacyJson, 'cloudMirrorProvider', 'off') != 'off') return true;
    if (str(legacyJson, 'aiCustomPrompt').isNotEmpty) return true;
    if (!isEmptyMapOrMissing(legacyJson, 'wallpapers')) return true;
    if (!isEmptyMapOrMissing(legacyJson, 'aiProfiles')) return true;
    if (!isEmptyListOrMissing(legacyJson, 'recentAccents')) return true;
    return false;
  }

  static String _normalizeComparePath(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    return p.normalize(trimmed).replaceAll('\\', '/').toLowerCase();
  }

  /// Resolves the default desktop vault folder:
  /// - Uses `Documents/PureNote` when it already exists or on fresh installs.
  /// - Preserves `Documents/Recording` when an existing user already has notes
  ///   there and has not created `Documents/PureNote`, preventing data loss.
  static String resolveDefaultVaultPath({
    required String documentsDirPath,
    bool Function(String path)? dirExists,
  }) {
    final exists = dirExists ?? ((path) => Directory(path).existsSync());
    final pureNoteDir = p.join(documentsDirPath, 'PureNote');
    if (exists(pureNoteDir)) return pureNoteDir;
    final legacyDir = p.join(documentsDirPath, 'Recording');
    if (exists(legacyDir)) return legacyDir;
    return pureNoteDir;
  }

  /// Resolves the default Android private vault folder with identical legacy
  /// preservation semantics.
  static String resolveAndroidPrivateVaultPath({
    required String appDocsDirPath,
    bool Function(String path)? dirExists,
  }) {
    return resolveDefaultVaultPath(
      documentsDirPath: appDocsDirPath,
      dirExists: dirExists,
    );
  }
}
