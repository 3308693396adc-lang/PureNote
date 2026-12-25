import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:recording/l10n/ui_translations.dart';
import 'package:recording/settings/legacy_data_migration.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/ui/desktop_book_cover.dart';

void main() {
  group('PN-BUG-040: Windows low-RAM renderer & PureNote identity migration', () {
    test(
      '1) Windows native runner disables experimental Impeller and ships as PureNote.exe',
      () {
        final appRoot = Directory.current;
        final mainCpp = File(
          p.join(appRoot.path, 'windows', 'runner', 'main.cpp'),
        ).readAsStringSync();
        final cmake = File(
          p.join(appRoot.path, 'windows', 'CMakeLists.txt'),
        ).readAsStringSync();
        final runnerRc = File(
          p.join(appRoot.path, 'windows', 'runner', 'Runner.rc'),
        ).readAsStringSync();
        final iss = File(
          p.join(appRoot.parent.path, 'installer', 'Recording.iss'),
        ).readAsStringSync();

        expect(
          mainCpp,
          contains('project.set_impeller_switch(flutter::ImpellerSwitch::Disabled)'),
        );
        expect(cmake, contains('project(purenote LANGUAGES CXX)'));
        expect(cmake, contains('set(BINARY_NAME "PureNote")'));

        expect(runnerRc, contains('VALUE "CompanyName", "PureNote"'));
        expect(runnerRc, contains('VALUE "FileDescription", "PureNote"'));
        expect(runnerRc, contains('VALUE "InternalName", "PureNote"'));
        expect(runnerRc, contains('VALUE "OriginalFilename", "PureNote.exe"'));
        expect(runnerRc, contains('VALUE "ProductName", "PureNote"'));
        expect(runnerRc, isNot(contains('"recording.exe"')));
        expect(runnerRc, isNot(contains('"Recording"')));

        // Installer retains immutable AppId for in-place upgrade while migrating
        // shortcuts, default install folder, and exe name to PureNote.
        expect(
          iss,
          contains('AppId={{B7E1C4A2-9F3D-4C6E-8A1B-2D5E6F708192}'),
        );
        expect(
          iss,
          contains(r'DefaultDirName={localappdata}\Programs\PureNote'),
        );
        expect(iss, contains('OutputBaseFilename=PureNote-windows-setup'));
        expect(iss, contains(r'UninstallDisplayIcon={app}\PureNote.exe'));
        expect(iss, contains(r'Filename: "{app}\PureNote.exe"'));
        expect(iss, contains('CurStepChanged'));
      },
    );

    test(
      '2) Legacy Windows support dir migrates non-destructively, preserves newer files, and is idempotent',
      () async {
        final root = await Directory.systemTemp.createTemp('pn_bug_040_mig_');
        addTearDown(() async {
          if (await root.exists()) {
            await root.delete(recursive: true);
          }
        });

        final legacy = Directory(
          p.join(root.path, 'app.recording', 'Recording'),
        );
        final target = Directory(p.join(root.path, 'PureNote', 'PureNote'));
        await Directory(p.join(legacy.path, 'tsnet_state')).create(
          recursive: true,
        );
        await Directory(p.join(legacy.path, 'models')).create(recursive: true);
        await target.create(recursive: true);

        await File(p.join(legacy.path, 'app.json')).writeAsString(
          '{"vaultPath":"C:/Users/demo/Documents/Recording","theme":"dark"}',
        );
        await File(p.join(legacy.path, 'deepseek.key')).writeAsBytes([1, 2, 3]);
        await File(p.join(legacy.path, 'gemini.key')).writeAsBytes([4, 5, 6]);
        await File(
          p.join(legacy.path, 'tsnet_state', 'tailscaled.state'),
        ).writeAsString('state-payload');
        await File(
          p.join(legacy.path, 'models', 'meta.json'),
        ).writeAsString('{"ready":true}');
        // Temp & diagnostics files must be skipped.
        await File(p.join(legacy.path, 'orphan.tmp')).writeAsString('ignore');
        await File(
          p.join(legacy.path, 'crash_diagnostics.log'),
        ).writeAsString('old-log');

        // Pre-seed a newer target file to prove migration never clobbers it.
        await File(p.join(target.path, 'gemini.key')).writeAsBytes([9, 9, 9]);

        final first =
            await LegacyDataMigration.migrateWindowsSupportDirIfNeeded(
              legacyDirOverride: legacy,
              targetDirOverride: target,
            );
        expect(first.migrated, isTrue);
        expect(first.alreadyCompleted, isFalse);
        expect(first.copiedFiles, 4);
        expect(first.skippedExisting, 1);

        expect(
          await File(p.join(target.path, 'app.json')).readAsString(),
          contains('Documents/Recording'),
        );
        expect(
          await File(p.join(target.path, 'deepseek.key')).readAsBytes(),
          [1, 2, 3],
        );
        expect(
          await File(p.join(target.path, 'gemini.key')).readAsBytes(),
          [9, 9, 9],
        );
        expect(
          await File(
            p.join(target.path, 'tsnet_state', 'tailscaled.state'),
          ).readAsString(),
          'state-payload',
        );
        expect(
          await File(p.join(target.path, 'models', 'meta.json')).readAsString(),
          '{"ready":true}',
        );
        expect(await File(p.join(target.path, 'orphan.tmp')).exists(), isFalse);
        expect(
          await File(p.join(target.path, 'crash_diagnostics.log')).exists(),
          isFalse,
        );
        // Legacy backup directory remains completely intact.
        expect(await File(p.join(legacy.path, 'app.json')).exists(), isTrue);
        expect(
          await File(p.join(legacy.path, 'deepseek.key')).exists(),
          isTrue,
        );
        expect(
          await File(
            p.join(target.path, LegacyDataMigration.sentinelFileName),
          ).exists(),
          isTrue,
        );

        // Second run is an immediate idempotent no-op.
        final second =
            await LegacyDataMigration.migrateWindowsSupportDirIfNeeded(
              legacyDirOverride: legacy,
              targetDirOverride: target,
            );
        expect(second.alreadyCompleted, isTrue);
        expect(second.copiedFiles, 0);
      },
    );

    test(
      '3) Default vault path uses PureNote for fresh installs while preserving existing Recording vaults',
      () async {
        final docs = await Directory.systemTemp.createTemp('pn_bug_040_docs_');
        addTearDown(() async {
          if (await docs.exists()) {
            await docs.delete(recursive: true);
          }
        });

        // Fresh install -> Documents/PureNote.
        expect(
          LegacyDataMigration.resolveDefaultVaultPath(
            documentsDirPath: docs.path,
          ),
          p.join(docs.path, 'PureNote'),
        );

        // Existing user with Documents/Recording -> keep Documents/Recording.
        await Directory(p.join(docs.path, 'Recording')).create();
        expect(
          LegacyDataMigration.resolveDefaultVaultPath(
            documentsDirPath: docs.path,
          ),
          p.join(docs.path, 'Recording'),
        );
        expect(
          LegacyDataMigration.resolveAndroidPrivateVaultPath(
            appDocsDirPath: docs.path,
          ),
          p.join(docs.path, 'Recording'),
        );

        // Once Documents/PureNote exists -> prefer Documents/PureNote.
        await Directory(p.join(docs.path, 'PureNote')).create();
        expect(
          LegacyDataMigration.resolveDefaultVaultPath(
            documentsDirPath: docs.path,
          ),
          p.join(docs.path, 'PureNote'),
        );
      },
    );

    test(
      '4) Book cover thumbnail cache enforces byte budget, skips huge raw files, and clears on memory pressure',
      () {
        clearBookCoverImageCache();
        expect(debugBookCoverImageCacheBytes, 0);
        expect(debugBookCoverImageCacheCount, 0);

        // Oversized single raw image (> 4 MB) must not be pinned in cache.
        debugPutBookCoverImageCache('huge', Uint8List(5 * 1024 * 1024));
        expect(debugBookCoverImageCacheBytes, 0);
        expect(debugBookCoverImageCacheCount, 0);

        // Adding 10 x 3 MB images must evict oldest entries to stay <= 24 MB.
        for (var i = 0; i < 10; i++) {
          debugPutBookCoverImageCache('img_$i', Uint8List(3 * 1024 * 1024));
        }
        expect(debugBookCoverImageCacheBytes, lessThanOrEqualTo(24 * 1024 * 1024));
        expect(debugBookCoverImageCacheCount, lessThanOrEqualTo(8));

        clearBookCoverImageCache();
        expect(debugBookCoverImageCacheBytes, 0);
        expect(debugBookCoverImageCacheCount, 0);
      },
    );

    test(
      '5) User-facing defaults and UI hints refer to PureNote instead of Recording',
      () {
        expect(
          suggestAiWordFileName('   ', fallback: 'PureNote-Response'),
          'PureNote-Response',
        );
        final aiPanelSrc = File(
          p.join(Directory.current.path, 'lib', 'ui', 'ai_panel.dart'),
        ).readAsStringSync();
        expect(aiPanelSrc, contains("fallback: 'PureNote-Response'"));
        expect(
          chineseToEnglish['卸载会删除此目录。建议选择 Documents/PureNote 长期保存。'],
          contains('Documents/PureNote'),
        );
        expect(
          chineseToEnglish['卸载会删除此目录。建议选择 Documents/Recording 长期保存。'],
          contains('Documents/PureNote'),
        );
        expect(
          englishToChinese['Uninstalling removes this folder. Use Documents/PureNote for long-term storage.'],
          contains('Documents/PureNote'),
        );

        final devPage = File(
          p.join(
            Directory.current.path,
            'lib',
            'ui',
            'developer_settings_page.dart',
          ),
        ).readAsStringSync();
        expect(devPage, contains('Documents/PureNote'));
        expect(devPage, isNot(contains('Documents/Recording')));
      },
    );
  });
}
