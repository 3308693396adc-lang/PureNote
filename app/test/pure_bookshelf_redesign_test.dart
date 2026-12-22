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
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _MemSettings extends AppSettings {
  _MemSettings(String path) : super(vaultPath: path, language: 'zh');

  @override
  Future<void> save() async {}
}

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Pure Scheme C Minimalist Liquid-Glass Bookshelf Redesign', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late _MemSettings settings;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pure-bookshelf-c-');
      final fs = DirectoryVaultFs(root);
      repo = VaultRepository(fs);
      await repo.init();
      library = LibraryController(repo);
      server = VaultServer(fs);
      settings = _MemSettings(root.path);
      host = AppHost(
        library: library,
        settings: settings,
        server: server,
        secrets: _NoSecrets(),
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        onSettingsChanged: () async {},
      );
    });

    tearDown(() async {
      host.dispose();
      server.stop();
      library.dispose();
      for (var i = 0; i < 6; i++) {
        if (!root.existsSync()) break;
        try {
          await root.delete(recursive: true);
          break;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    });

    Widget buildApp(
      Widget child, {
      Brightness brightness = Brightness.light,
    }) {
      return MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: recordingTheme(brightness, accent: settings.accent),
        home: child,
      );
    }

    Future<void> setViewport(WidgetTester tester, Size size) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = size;
      await tester.binding.setSurfaceSize(size);
      addTearDown(() async {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        await tester.binding.setSurfaceSize(null);
      });
    }

    Future<void> seedSixBooks() async {
      await repo.createNotebook('English');
      await repo.toggleBookStar('English');
      await repo.createNote('English', title: 'Vocabulary');
      await repo.createNotebook('杂事');
      await repo.createNotebook('ECMO-RAFT');
      await repo.createNotebook('选题');
      await repo.createNotebook('油管AI视频');
      await repo.fs.writeBytesAtomic(
        'test.pdf',
        '%PDF-1.4\n%%EOF\n'.codeUnits,
      );
      await library.refresh();
    }

    test(
      '1) PaperPalette exposes Pure Optical Liquid Glass v3 light & Obsidian Aurora dark tokens',
      () {
        final light = recordingTheme(Brightness.light).extension<PaperPalette>()!;
        final dark = recordingTheme(Brightness.dark).extension<PaperPalette>()!;

        expect(light.hardcoverWashPalette.length, 6);
        expect(dark.hardcoverWashPalette.length, 6);
        expect(
          light.hardcoverWashFor('English'),
          equals(light.hardcoverWashFor('English')),
        );
        expect(light.islandShadows.length, greaterThanOrEqualTo(2));
        expect(light.shelfBookShadows.length, greaterThanOrEqualTo(2));
        expect(light.shelfBookHoverShadows.length, greaterThanOrEqualTo(2));
        expect(dark.shelfBookHoverShadows.length, greaterThanOrEqualTo(2));
        expect(light.glassBorder.a, lessThan(0.75));
        expect(dark.glassTopSheen.a, greaterThanOrEqualTo(0.16));
        expect(dark.pdfBadgeInk.computeLuminance(), greaterThan(0.50));
      },
    );

    for (final action in ['pull', 'list', 'grid', 'blank']) {
      testWidgets('PN-018 desktop mouse $action', (tester) async {
        await setViewport(tester, const Size(1280, 800));
        final grid = action == 'grid';
        final reorder = grid || action == 'list';
        settings.booksViewMode = grid ? 'grid' : 'list';
        await tester.runAsync(() async {
          await repo.createNotebook('Alpha');
          await repo.createNotebook('Beta');
          await library.refresh();
        });
        await tester.pumpWidget(buildApp(AppShell(library:library,host:host)));
        await tester.pumpAndSettle();
        final first = library.items.first.path;
        final last = library.items.last.path;
        expect(find.byKey(const ValueKey('desktop-refresh-books')), findsOneWidget);
        if (action == 'blank') {
          await tester.runAsync(() => repo.createNotebook('NewBook'));
          final blank = find.byKey(const ValueKey('desktop-blank-pull'));
          final g = await tester.startGesture(tester.getBottomLeft(blank) + const Offset(100,-260),kind:PointerDeviceKind.mouse);
          await g.moveBy(const Offset(0,30));
          await tester.pump();
          await g.moveBy(const Offset(0,130));
          await g.up();
          for (var i=0;i<160 && library.items.length!=3;i++) {
            await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:15)));
            await tester.pump(const Duration(milliseconds:30));
          }
          expect(library.items.map((e)=>e.path),contains('NewBook'));
          await tester.pumpWidget(const SizedBox.shrink());
          return;
        }
        final gesture = await tester.startGesture(tester.getCenter(find.text(first)),kind:PointerDeviceKind.mouse);
        if (reorder) {
          await tester.pump(const Duration(milliseconds:420));
          expect(find.byKey(ValueKey('library-drag-feedback-$first')),findsOneWidget);
          await tester.pump(const Duration(milliseconds:180));
          final target = tester.getRect(find.byKey(ValueKey(last)));
          await gesture.moveTo(grid
              ? target.centerRight - const Offset(8, 0)
              : target.bottomCenter - const Offset(0, 8));
        } else {
          await gesture.moveBy(const Offset(0, 35));
          await tester.pump();
          await gesture.moveBy(const Offset(0, 260));
          await tester.pump();
          expect(find.byKey(ValueKey('library-drag-feedback-$first')),findsNothing);
          expect(find.byType(RefreshProgressIndicator),findsOneWidget);
        }
        await tester.pump();
        await gesture.up();
        for (var i=0;i<160;i++){
          if (i >= 15 && (!reorder || library.items.first.path == last)) break;
          await tester.pump(const Duration(milliseconds:80));
          await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:15)));
        }
        expect(library.items.first.path,reorder?last:first);
        if(reorder){
          await tester.runAsync(() async {
            final fresh=VaultRepository(DirectoryVaultFs(root));
            await fresh.init();
            expect(fresh.orderOf('',[first,last]),[last,first]);
          });
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },variant:TargetPlatformVariant.only(TargetPlatform.windows));
    }

    testWidgets(
      '2) Desktop 1366x820 renders centered floating island in 54px top bar, frameless toolbar, and 4-column vertical hardcover bookshelf with PDF cover',
      (tester) async {
        await setViewport(tester, const Size(1366, 820));
        await tester.runAsync(seedSixBooks);

        await tester.pumpWidget(
          buildApp(AppShell(library: library, host: host)),
        );
        await tester.pumpAndSettle();

        // Compact floating liquid-glass island sits centered inside the 54px desktop top bar.
        final pillFinder = find.byKey(const ValueKey('home-section-pill'));
        expect(pillFinder, findsOneWidget);
        final pillRect = tester.getRect(pillFinder);
        expect(pillRect.width, lessThanOrEqualTo(360.0));
        expect(pillRect.height, lessThanOrEqualTo(42.0));
        expect(pillRect.center.dx, closeTo(1366 / 2, 2.0));
        expect(pillRect.top, lessThan(24.0));

        // Top-right glass circles stay aligned in the same top bar without overlapping the centered island.
        final searchRect = tester.getRect(
          find.byKey(const ValueKey('top-search-btn')),
        );
        expect(searchRect.left, greaterThan(pillRect.right + 40.0));

        // Frameless section header shows title + count badge and no giant wrapper CloudGlassPanel.
        expect(
          find.byKey(const ValueKey('home-frameless-toolbar')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('home-section-count-badge')),
          findsOneWidget,
        );
        expect(find.text('6'), findsOneWidget);
        expect(find.byType(CloudGlassPanel), findsNothing);

        // All 6 items render as vertical portrait hardcover book cards in a 4-column grid (4 top + 2 bottom).
        final cardsFinder = find.byType(PaperHardcoverBookCard);
        expect(cardsFinder, findsNWidgets(6));
        final cardWidgets = tester
            .widgetList<PaperHardcoverBookCard>(cardsFinder)
            .toList();
        for (final w in cardWidgets) {
          expect(w.verticalCover, isTrue);
        }
        expect(cardWidgets.where((w) => w.isPdf).length, 1);
        expect(
          find.byKey(const ValueKey('book-cover-pdf-badge')),
          findsOneWidget,
        );

        final rects = List.generate(
          6,
          (i) => tester.getRect(cardsFinder.at(i)),
        );
        for (final r in rects) {
          expect(r.height, greaterThan(r.width));
        }
        // First 4 cards share row 1; cards 5 & 6 sit on row 2.
        for (var i = 1; i < 4; i++) {
          expect(rects[i].top, closeTo(rects[0].top, 2.0));
        }
        expect(rects[4].top, greaterThan(rects[0].bottom + 12.0));
        expect(rects[5].top, closeTo(rects[4].top, 2.0));

        // Hover interaction smoothly elevates the card without throwing.
        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await gesture.addPointer(location: Offset.zero);
        addTearDown(gesture.removePointer);
        await gesture.moveTo(rects[0].center);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      '3) Dark Obsidian Aurora bookshelf renders cleanly and toggles seamlessly between Shelf Grid and List View on desktop and mobile',
      (tester) async {
        await setViewport(tester, const Size(1280, 800));
        await tester.runAsync(seedSixBooks);

        await tester.pumpWidget(
          buildApp(
            AppShell(library: library, host: host),
            brightness: Brightness.dark,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(PaperHardcoverBookCard), findsNWidgets(6));
        expect(find.byType(CloudGlassPanel), findsNothing);

        // Switch to List View via the rounded-square view button.
        await tester.tap(find.byKey(const ValueKey('toggle-book-grid')));
        await tester.pumpAndSettle();
        expect(settings.booksViewMode, 'list');
        expect(find.byType(PaperHardcoverBookCard), findsNothing);
        expect(find.byType(CloudGlassPanel), findsOneWidget);
        expect(find.byType(CloudGlassRowTile), findsNWidgets(6));

        // Switch back to Shelf Grid.
        await tester.tap(find.byKey(const ValueKey('toggle-book-grid')));
        await tester.pumpAndSettle();
        expect(settings.booksViewMode, 'grid');
        expect(find.byType(PaperHardcoverBookCard), findsNWidgets(6));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();

        // Mobile 390x844 adapts cleanly to a compact single-column liquid-glass list panel without overflow.
        await setViewport(tester, const Size(390, 844));
        await tester.pumpWidget(
          buildApp(AppShell(library: library, host: host)),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('home-section-pill')), findsOneWidget);
        expect(find.byType(PaperHardcoverBookCard), findsNothing);
        expect(find.byType(CloudGlassPanel), findsOneWidget);
        final mobileRows = find.byType(CloudGlassRowTile);
        expect(mobileRows, findsNWidgets(6));
        final m0 = tester.getRect(mobileRows.at(0));
        final m1 = tester.getRect(mobileRows.at(1));
        expect(m1.top, greaterThanOrEqualTo(m0.bottom));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
