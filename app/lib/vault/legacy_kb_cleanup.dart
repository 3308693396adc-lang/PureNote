import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../settings/app_settings.dart';
import '../vault/vault_fs.dart';

class LegacyKbCleanupReport {
  const LegacyKbCleanupReport({
    this.removedVaultDirs = const [],
    this.removedSupportCaches = const [],
    this.clearedLegacySettings = false,
  });

  final List<String> removedVaultDirs;
  final List<String> removedSupportCaches;
  final bool clearedLegacySettings;

  bool get didClean =>
      removedVaultDirs.isNotEmpty ||
      removedSupportCaches.isNotEmpty ||
      clearedLegacySettings;
}

/// Silently removes obsolete built-in Knowledge Base artifacts from legacy
/// Recording installations while strictly preserving all user records:
/// books, Markdown/DOCX notes, PDFs, mind maps, recordings, calendar events,
/// focus logs, and AI chat history.
class LegacyKbCleanupService {
  static const List<String> _legacyVaultDirs = [
    '.recording/kb',
    '.recording/knowledge',
    '.recording/trash/kb',
  ];

  static Future<LegacyKbCleanupReport> cleanSilently({
    required VaultFs fs,
    AppSettings? settings,
    Directory? supportDirOverride,
  }) async {
    final removedVault = <String>[];
    final removedSupport = <String>[];
    var clearedSettings = false;

    for (final rel in _legacyVaultDirs) {
      try {
        if (await fs.exists(rel)) {
          await fs.delete(rel);
          removedVault.add(rel);
        }
      } catch (_) {
        // Never fail startup or interrupt user notes on read-only/revoked vaults.
      }
    }

    try {
      final support = supportDirOverride ?? await getApplicationSupportDirectory();
      for (final name in const ['kb-cache', 'knowledge-cache', 'kb_packs']) {
        final dir = Directory(p.join(support.path, name));
        if (await dir.exists()) {
          await dir.delete(recursive: true);
          removedSupport.add(name);
        }
      }
    } catch (_) {}

    if (settings != null) {
      try {
        if (settings.wallpapers.containsKey('knowledge')) {
          settings.wallpapers.remove('knowledge');
          clearedSettings = true;
          await settings.save();
        }
      } catch (_) {}
    }

    return LegacyKbCleanupReport(
      removedVaultDirs: List.unmodifiable(removedVault),
      removedSupportCaches: List.unmodifiable(removedSupport),
      clearedLegacySettings: clearedSettings,
    );
  }
}
