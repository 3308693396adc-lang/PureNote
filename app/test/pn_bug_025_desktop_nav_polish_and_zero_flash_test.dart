import 'dart:io';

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
import 'package:recording/ui/desktop_motion.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

class _TestSettings extends AppSettings {
  _TestSettings(String path)
    : super(vaultPath: path, language: 'zh', booksViewMode: 'list');

  @override
  Future<void> save() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);
  final android = TargetPlatformVariant.only(TargetPlatform.android);

  late Directory root;
  late VaultRepository repo;
  late LibraryController library;
  late VaultServer server;
  late AppHost host;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('pn-bug-025-');
    repo = VaultRepository(DirectoryVaultFs(root));
    await repo.init();
    await repo.createNotebook('大三上');
    await repo.createNotebook('专科护理学', parent: '大三上');
    await repo.createNotebook('选题');
    await repo.createNote('大三上/专科护理学', title: '护理记录');
    await repo.createNote('', title: '新生儿穿刺');
    await repo.fs.writeBytesAtomic('25.12.1.docx', [0x50, 0x4B, 0x03, 0x04]);
    await repo.ensureIndex(verify: true);
    library = LibraryController(repo);
    await library.refresh();
    await library.createMindMap(title: '复习导图', bookPath: '大三上');
    await library.refresh();
    server = VaultServer(repo.fs);
    host = AppHost(
      settings: _TestSettings(root.path),
      server: server,
      library: library,
      secrets: _NoSecrets(),
      themeMode: ThemeMode.light,
      openAi: () {},
      setThemeMode: (_) {},
      onSettingsChanged: () async {},
    );
  });

  tearDown(() async {
    host.dispose();
    await server.stop();
    library.dispose();
    await root.delete(recursive: true);
  });

  Finder key(String value) => find.byKey(ValueKey(value));

  Future<void> pumpShell(
    WidgetTester tester, {
    Size size = const Size(1280, 720),
    bool dark = false,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: recordingTheme(
          dark ? Brightness.dark : Brightness.light,
          accent: 'custom',
          accentHex: '#EC4899',
        ),
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: AppShell(library: library, host: host),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Counts any `DecoratedBox` inside `sidebar` undergoing `Border.lerp(border, null, t)`
  /// which produces a partial-width high-alpha white hollow outline mid-transition.
  int countHollowLerpBorders(WidgetTester tester) {
    var count = 0;
    final boxes = find.descendant(
      of: key('desktop-sidebar'),
      matching: find.byType(DecoratedBox),
    );
    for (final element in boxes.evaluate()) {
      final decoration = (element.widget as DecoratedBox).decoration;
      if (decoration is BoxDecoration && decoration.border is Border) {
        final border = decoration.border! as Border;
        if (border.top.width > 0.01 &&
            border.top.width < 0.99 &&
            border.top.color.a > 0.5) {
          count++;
        }
      }
    }
    return count;
  }

  testWidgets(
    'Workspace tabs glide a single spring water-drop pill with zero hollow-border mid-frames',
    (tester) async {
      await pumpShell(tester);

      final pillFinder = key('desktop-workspace-spring-pill');
      expect(pillFinder, findsOneWidget);

      // Start at Recent (slot 1), then switch to Quick (slot 2) — the exact bug scenario.
      await tester.tap(key('home-tab-recent'));
      await tester.pumpAndSettle();
      final recentY = tester.getTopLeft(pillFinder).dy;

      await tester.tap(key('home-tab-quick'));
      await tester.pump();

      // Check multiple intermediate frames: never any hollow white outline, pill glides smoothly.
      var observedGlide = false;
      for (final dt in const [16, 30, 30, 40]) {
        await tester.pump(Duration(milliseconds: dt));
        expect(countHollowLerpBorders(tester), 0);
        final y = tester.getTopLeft(pillFinder).dy;
        if (y > recentY + 4 && y < recentY + 43) {
          observedGlide = true;
        }
      }
      expect(observedGlide, isTrue);

      await tester.pumpAndSettle();
      final quickY = tester.getTopLeft(pillFinder).dy;
      expect(quickY - recentY, closeTo(44.0, 1.0));
      expect(countHollowLerpBorders(tester), 0);

      // Switch across directory books as well: zero hollow white borders mid-frame.
      await tester.tap(key('directory-book-大三上'));
      await tester.pump();
      for (final dt in const [20, 40, 40]) {
        await tester.pump(Duration(milliseconds: dt));
        expect(countHollowLerpBorders(tester), 0);
      }
      await tester.pumpAndSettle();

      await tester.tap(key('directory-book-选题'));
      await tester.pump();
      for (final dt in const [20, 40, 40]) {
        await tester.pump(Duration(milliseconds: dt));
        expect(countHollowLerpBorders(tester), 0);
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
    variant: windows,
  );

  testWidgets(
    'Desktop Quick Notes and Recent keep right-aligned dates for Word, notes and mind maps',
    (tester) async {
      await pumpShell(tester);

      // Quick Notes: contains Markdown note + Word (.docx) without preview.
      await tester.tap(key('home-tab-quick'));
      await tester.pumpAndSettle();

      final wordRowFinder = find.ancestor(
        of: find.text('Word'),
        matching: find.byType(CloudGlassRowTile),
      );
      expect(wordRowFinder, findsOneWidget);
      final wordTile = tester.widget<CloudGlassRowTile>(wordRowFinder);
      expect(wordTile.trailing, isNotNull);
      expect(wordTile.subtitle, 'Word 文档');

      final noteRowFinder = find.ancestor(
        of: find.text('新生儿穿刺'),
        matching: find.byType(CloudGlassRowTile),
      );
      expect(noteRowFinder, findsOneWidget);
      final noteTile = tester.widget<CloudGlassRowTile>(noteRowFinder);
      expect(noteTile.trailing, isNotNull);

      // Both rows share identical right-column alignment.
      final wordMenu = find.descendant(
        of: wordRowFinder,
        matching: find.byIcon(Icons.more_horiz_rounded),
      );
      final noteMenu = find.descendant(
        of: noteRowFinder,
        matching: find.byIcon(Icons.more_horiz_rounded),
      );
      expect(
        tester.getCenter(wordMenu).dx,
        closeTo(tester.getCenter(noteMenu).dx, 0.5),
      );

      // Recent view: mind maps also place date in trailing column rather than subtitle.
      await tester.tap(key('home-tab-recent'));
      await tester.pumpAndSettle();
      final mapRowFinder = find.ancestor(
        of: find.text('复习导图'),
        matching: find.byType(CloudGlassRowTile),
      );
      expect(mapRowFinder, findsOneWidget);
      final mapTile = tester.widget<CloudGlassRowTile>(mapRowFinder);
      expect(mapTile.trailing, isNotNull);
      expect(mapTile.subtitle, startsWith('思维导图'));
      expect(tester.takeException(), isNull);
    },
    variant: windows,
  );

  testWidgets(
    'Desktop page switch never drops into a dark low-opacity flash frame',
    (tester) async {
      await pumpShell(tester);
      await tester.tap(key('home-tab-quick'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      final switchFinder = find.byType(DesktopSpringPageSwitch);
      expect(switchFinder, findsOneWidget);
      final opacityFinder = find.descendant(
        of: switchFinder,
        matching: find.byType(Opacity),
      );
      if (opacityFinder.evaluate().isNotEmpty) {
        final opacity = tester.widget<Opacity>(opacityFinder.first).opacity;
        expect(opacity, greaterThanOrEqualTo(0.75));
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
    variant: windows,
  );

  testWidgets(
    'Android mobile keeps original UI without desktop spring workspace pill',
    (tester) async {
      await pumpShell(tester, size: const Size(390, 844));
      expect(key('desktop-workspace-spring-pill'), findsNothing);
      expect(find.byType(PureSectionFloatingIsland), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: android,
  );
}
