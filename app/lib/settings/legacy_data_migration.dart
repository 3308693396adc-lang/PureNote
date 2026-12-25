import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Result of a non-destructive Windows legacy support directory migration.
class LegacySupportMigrationReport {
  const LegacySupportMigrationReport({
    this.migrated = false,
    this.alreadyCompleted = false,
    this.copiedFiles = 0,
    this.skippedExisting = 0,
  });

  final bool migrated;
  final bool alreadyCompleted;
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
/// - Never overwrites files that already exist in the target `PureNote` folder.
/// - Atomic `.tmp -> rename` file copy per item and skips symlinks / `.tmp`.
/// - Preserves existing `Documents/Recording` vaults for returning users while
///   defaulting fresh installs to `Documents/PureNote`.
abstract final class LegacyDataMigration {
  static const String sentinelFileName = '.migrated_from_recording';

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
    if (await sentinel.exists()) {
      return const LegacySupportMigrationReport(alreadyCompleted: true);
    }

    if (!await legacyDir.exists()) {
      return const LegacySupportMigrationReport();
    }

    await targetDir.create(recursive: true);

    var copied = 0;
    var skipped = 0;

    Future<void> copyTree(Directory src, Directory dst) async {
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

    await copyTree(legacyDir, targetDir);

    try {
      final tmpSentinel = File('${sentinel.path}.tmp');
      await tmpSentinel.writeAsString(
        jsonEncode({
          'version': 1,
          'migratedUtc': DateTime.now().toUtc().toIso8601String(),
          'copiedFiles': copied,
          'skippedExisting': skipped,
        }),
        flush: true,
      );
      await tmpSentinel.rename(sentinel.path);
    } catch (_) {
      // Never block app startup if sentinel write fails.
    }

    return LegacySupportMigrationReport(
      migrated: copied > 0,
      copiedFiles: copied,
      skippedExisting: skipped,
    );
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
