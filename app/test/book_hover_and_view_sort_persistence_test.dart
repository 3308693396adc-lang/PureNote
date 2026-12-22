import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/ui/home_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _DiskBackedSettings extends AppSettings {
  _DiskBackedSettings(
    this.backingFile, {
    required super.vaultPath,
    super.language = 'zh',
    super.booksViewMode = 'list',
    super.librarySortMode = 'manual',
  });

  final File backingFile;
  int saveCount = 0;

  factory _DiskBackedSettings.fromFile(File file) {
    final raw = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    final parsed = AppSettings.fromJson(raw);
    return _DiskBackedSettings(
      file,
      vaultPath: parsed.vaultPath,
      language: parsed.language,
      booksViewMode: parsed.booksViewMode,
      librarySortMode: parsed.librarySortMode,
    );
  }

  @override
  Future<void> save() async {
    saveCount++;
    backingFile.parent.createSync(recursive: true);
    backingFile.writeAsStringSync(jsonEncode(toJson()));
  }
}

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Book hover shadow flash fix & view/sort preference persistence', () {
    late Directory root;
    late Directory settingsDir;
    late File settingsFile;
    late VaultRepository repo;
    late VaultServer server;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('purenote-view-sort-');
      settingsDir = await Directory.systemTemp.createTemp('purenote-cfg-');
      settingsFile = File('${settingsDir.path}/app.json');
      final fs = DirectoryVaultFs(root);
      repo = VaultRepository(fs);
      await repo.init();
      await repo.createNotebook('选题');
      await repo.createNotebook('English');
      await repo.createNotebook('杂事');
      await repo.reorder('', ['选题', 'English', '杂事']);
      server = VaultServer(fs);
    });

    tearDown(() async {
      server.stop();
      for (final dir in [root, settingsDir]) {
        for (var i = 0; i < 6; i++) {
          if (!dir.existsSync()) break;
          try {
            await dir.delete(recursive: true);
            break;
          } on FileSystemException {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        }
      }
    });

    Widget wrapApp(
      Widget child, {
      Brightness brightness = Brightness.light,
    }) {
      return MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: recordingTheme(brightness),
        home: child,
      );
    }

    Future<void> setViewport(WidgetTester tester, Size size) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
    }

    test(
      '1) AppSettings round-trip, legacy defaults, and unknown-field preservation',
      () {
        final legacy = AppSettings.fromJson({
          'vaultPath': root.path,
          'futureKey': 'keep-me',
        });
        expect(legacy.booksViewMode, 'grid');
        expect(legacy.librarySortMode, 'manual');

        final invalid = AppSettings.fromJson({
          'vaultPath': root.path,
          'booksViewMode': 'unknown_view',
          'librarySortMode': 'unknown_sort',
        });
        expect(invalid.booksViewMode, 'grid');
        expect(invalid.librarySortMode, 'manual');

        legacy.booksViewMode = 'list';
        legacy.librarySortMode = 'name';
        final listJson = legacy.toJson();
        expect(listJson['booksViewMode'], 'list');
        expect(AppSettings.fromJson(listJson).booksViewMode, 'list');

        legacy.booksViewMode = 'grid';
        final json = legacy.toJson();
        expect(json['booksViewMode'], 'grid');
        expect(json['librarySortMode'], 'name');
        expect(json['futureKey'], 'keep-me');

        final restored = AppSettings.fromJson(json);
        expect(restored.booksViewMode, 'grid');
        expect(restored.librarySortMode, 'name');
      },
    );

    testWidgets(
      '2) CloudGlassRowTile & StudioSidebarNavItem hover transitions never flash a dark-gray mid-frame shadow',
      (tester) async {
        await setViewport(tester, const Size(900, 600));
        await tester.pumpWidget(
          wrapApp(
            Scaffold(
              body: Column(
                children: [
                  CloudGlassPanel(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CloudGlassRowTile(
                          key: const ValueKey('book-row-1'),
                          title: 'ECMO-RAFT',
                          subtitle: '1 脑图 · 11-24',
                          showLeading: false,
                          showChevron: false,
                          onTap: () {},
                        ),
                        CloudGlassRowTile(
                          key: const ValueKey('book-row-2'),
                          title: '选题',
                          subtitle: '2 脑图 · 11-28',
                          showLeading: false,
                          showChevron: false,
                          showDivider: false,
                          onTap: () {},
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: 240,
                    child: StudioSidebarNavItem(
                      key: const ValueKey('sidebar-item'),
                      icon: Icons.menu_book_outlined,
                      label: '书本',
                      onTap: () {},
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        Color? readRowBg(Key tileKey) {
          final animFinder = find.descendant(
            of: find.byKey(tileKey),
            matching: find.byType(AnimatedContainer),
          );
          final boxFinder = find.descendant(
            of: animFinder,
            matching: find.byType(DecoratedBox),
          );
          final box = tester.widget<DecoratedBox>(boxFinder.first);
          final dec = box.decoration as BoxDecoration;
          return dec.color;
        }

        void assertNoDarkFlashOnLightSurface(Color? color, String phase) {
          expect(color, isNotNull, reason: 'color missing at $phase');
          // Composite the row background over pure white panel surface and
          // verify it stays clean and bright (never dips into muddy gray).
          final blended = Color.alphaBlend(color!, Colors.white);
          expect(
            blended.computeLuminance(),
            greaterThan(0.90),
            reason:
                'Unexpected dark hover shadow at $phase: color=$color blended=$blended',
          );
        }

        // Initial idle color must not be opaque or dark-interpolating transparent black.
        final idleColor = readRowBg(const ValueKey('book-row-1'));
        expect(idleColor?.a, 0.0);
        expect(idleColor, isNot(equals(Colors.transparent)));

        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);

        // Hover onto first book row and sample mid-transition and settled frames.
        await mouse.moveTo(
          tester.getCenter(find.byKey(const ValueKey('book-row-1'))),
        );
        await tester.pump();
        for (final ms in [20, 45, 65, 95, 140]) {
          await tester.pump(Duration(milliseconds: ms));
          assertNoDarkFlashOnLightSurface(
            readRowBg(const ValueKey('book-row-1')),
            'row-1 enter +${ms}ms',
          );
        }

        // Move straight to second book row so row 1 fades out while row 2 fades in.
        await mouse.moveTo(
          tester.getCenter(find.byKey(const ValueKey('book-row-2'))),
        );
        await tester.pump();
        for (final ms in [20, 45, 65, 95, 140]) {
          await tester.pump(Duration(milliseconds: ms));
          assertNoDarkFlashOnLightSurface(
            readRowBg(const ValueKey('book-row-1')),
            'row-1 exit +${ms}ms',
          );
          assertNoDarkFlashOnLightSurface(
            readRowBg(const ValueKey('book-row-2')),
            'row-2 enter +${ms}ms',
          );
        }

        // Also check StudioSidebarNavItem hover transition.
        await mouse.moveTo(
          tester.getCenter(find.byKey(const ValueKey('sidebar-item'))),
        );
        await tester.pump();
        for (final ms in [30, 80, 170]) {
          await tester.pump(Duration(milliseconds: ms));
          assertNoDarkFlashOnLightSurface(
            readRowBg(const ValueKey('sidebar-item')),
            'sidebar enter +${ms}ms',
          );
        }
        await mouse.moveTo(Offset.zero);
        await tester.pump();
        for (final ms in [30, 80, 170]) {
          await tester.pump(Duration(milliseconds: ms));
          assertNoDarkFlashOnLightSurface(
            readRowBg(const ValueKey('sidebar-item')),
            'sidebar exit +${ms}ms',
          );
        }
      },
    );

    testWidgets(
      '3) Switching to Shelf Grid view and Name Sort persists across simulated app restart',
      (tester) async {
        await setViewport(tester, const Size(1200, 800));

        // --- First launch (default: list view + manual sort) ---
        final settings1 = _DiskBackedSettings(
          settingsFile,
          vaultPath: root.path,
        );
        final library1 = LibraryController(
          repo,
          initialSortMode: settings1.librarySortMode,
          onSortModeChanged: (mode) {
            if (settings1.librarySortMode == mode) return;
            settings1.librarySortMode = mode;
            unawaited(settings1.save());
          },
        );
        await tester.runAsync(() => library1.refresh());
        final host1 = AppHost(
          library: library1,
          settings: settings1,
          server: server,
          secrets: _NoSecrets(),
          openAi: () {},
          themeMode: ThemeMode.light,
          setThemeMode: (_) {},
          onSettingsChanged: () async {},
        );
        addTearDown(() {
          host1.dispose();
          library1.dispose();
        });

        await tester.pumpWidget(
          wrapApp(HomePage(library: library1, host: host1)),
        );
        await tester.pumpAndSettle();

        // Starts in list view + manual order.
        expect(find.byType(CloudGlassRowTile), findsNWidgets(3));
        expect(find.byType(PaperHardcoverBookCard), findsNothing);
        expect(library1.sortMode, 'manual');
        expect(library1.items.map((e) => e.title).toList(), [
          '选题',
          'English',
          '杂事',
        ]);

        // Toggle to Shelf Grid view.
        await tester.tap(find.byKey(const ValueKey('toggle-book-grid')));
        await tester.pumpAndSettle();
        expect(find.byType(PaperHardcoverBookCard), findsNWidgets(3));
        expect(settings1.booksViewMode, 'grid');
        expect(settingsFile.existsSync(), isTrue);

        expect(find.byIcon(Icons.sort_rounded), findsNothing);
        expect(find.text('按名称排序'), findsNothing);
        await tester.runAsync(() async {
          await library1.setSortMode('name');
        });
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pumpAndSettle();
        expect(library1.sortMode, 'name');
        expect(settings1.librarySortMode, 'name');
        expect(library1.items.first.title, 'English');

        // Unmount first session (simulate killing the app process).
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();

        // --- Second launch (cold restart reading persisted app.json) ---
        final settings2 = _DiskBackedSettings.fromFile(settingsFile);
        expect(settings2.booksViewMode, 'grid');
        expect(settings2.librarySortMode, 'name');

        final library2 = LibraryController(
          repo,
          initialSortMode: settings2.librarySortMode,
          onSortModeChanged: (mode) {
            if (settings2.librarySortMode == mode) return;
            settings2.librarySortMode = mode;
            unawaited(settings2.save());
          },
        );
        await tester.runAsync(() => library2.refresh());
        final host2 = AppHost(
          library: library2,
          settings: settings2,
          server: server,
          secrets: _NoSecrets(),
          openAi: () {},
          themeMode: ThemeMode.light,
          setThemeMode: (_) {},
          onSettingsChanged: () async {},
        );
        addTearDown(() {
          host2.dispose();
          library2.dispose();
        });

        await tester.pumpWidget(
          wrapApp(HomePage(library: library2, host: host2)),
        );
        await tester.pumpAndSettle();

        // Restores Shelf Grid view and Name Sort automatically!
        expect(find.byType(PaperHardcoverBookCard), findsNWidgets(3));
        expect(find.byType(CloudGlassRowTile), findsNothing);
        expect(library2.sortMode, 'name');
        expect(library2.items.first.title, 'English');

        // Switch back to List View & Manual Order and verify persistence again.
        await tester.tap(find.byKey(const ValueKey('toggle-book-grid')));
        await tester.pumpAndSettle();
        expect(find.byType(CloudGlassRowTile), findsNWidgets(3));
        expect(find.byType(PaperHardcoverBookCard), findsNothing);
        expect(settings2.booksViewMode, 'list');

        expect(find.byIcon(Icons.sort_rounded), findsNothing);
        expect(find.text('手动顺序'), findsNothing);
        await tester.runAsync(() => library2.setSortMode('manual'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pumpAndSettle();
        expect(library2.sortMode, 'manual');
        expect(settings2.librarySortMode, 'manual');
        expect(library2.items.map((e) => e.title).toList(), [
          '选题',
          'English',
          '杂事',
        ]);

        final reloaded = _DiskBackedSettings.fromFile(settingsFile);
        expect(reloaded.booksViewMode, 'list');
        expect(reloaded.librarySortMode, 'manual');
      },
    );
  });
}
