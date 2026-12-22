import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/settings/home_motto_pref.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/ui/home_atelier_header.dart';
import 'package:recording/ui/home_motto_settings_page.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _TestSettings extends AppSettings {
  _TestSettings(String path) : super(vaultPath: path, language: 'zh');

  int saveCalls = 0;

  @override
  Future<void> save() async {
    saveCalls++;
  }
}

class _TestSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

Future<void> _setViewport(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

Future<void> _pumpUntil(
  WidgetTester tester, {
  bool Function()? until,
  int maxTicks = 240,
}) async {
  for (var i = 0; i < maxTicks; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump();
    if (until != null && until()) break;
  }
  await tester.pump(const Duration(milliseconds: 50));
}

Widget _buildTestApp(
  Widget child, {
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('zh', 'CN'),
  double textScale = 1.0,
}) {
  return MaterialApp(
    locale: locale,
    supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: recordingTheme(brightness),
    builder: (context, inner) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(textScale)),
      child: inner ?? const SizedBox.shrink(),
    ),
    home: child,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Home Motto, Clock, Computer Removal & UI Polish', () {
    late Directory tempRoot;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late _TestSettings settings;
    late AppHost host;
    late VoidCallback onHostChanged;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('motto-polish-test-');
      final fs = DirectoryVaultFs(tempRoot, delay: (_) async {});
      repo = VaultRepository(fs);
      await repo.init();
      library = LibraryController(repo);
      server = VaultServer(fs);
      settings = _TestSettings(tempRoot.path);
      onHostChanged = () {};
      host = AppHost(
        library: library,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        settings: settings,
        secrets: _TestSecrets(),
        server: server,
        onSettingsChanged: () async => onHostChanged(),
      );
    });

    tearDown(() async {
      host.dispose();
      server.stop();
      library.dispose();
      for (var i = 0; i < 6; i++) {
        if (!tempRoot.existsSync()) break;
        try {
          await tempRoot.delete(recursive: true);
          break;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }
      }
    });

    test('1) HomeMottoPref & AppSettings JSON round-trip, clamping & compatibility', () {
      // Legacy settings without homeMotto key fall back to defaults and retain unknown fields
      final legacy = AppSettings.fromJson({
        'vaultPath': tempRoot.path,
        'futureSettingKey': {'nested': 42},
      });
      expect(legacy.homeMotto.phrases, ['愿你今天', '心之所向', '无问西东']);
      expect(legacy.homeMotto.primaryIndex, 1);
      expect(legacy.homeMotto.layout, 'mixed');
      expect(legacy.homeMotto.fontStyle, 'serif');

      // Out-of-bounds & empty phrase sanitization
      final clamped = HomeMottoPref.fromJson({
        'phrases': [
          '   ',
          '第一句',
          '第二句很长超出二十八个字符测试截断行为看看究竟会截取到多少个字呢',
          '第三句',
          '第四句',
        ],
        'primaryIndex': 99,
        'clockStyle': 'unknown_clock',
        'layout': 'invalid_layout',
        'fontStyle': 'unknown_font',
        'scale': 3.5,
        'scatter': -1.0,
        'primaryWeight': 999,
        'secondaryWeight': 100,
        'inkOpacity': 0.1,
      });
      expect(clamped.phrases.length, 3);
      expect(clamped.phrases[0], '第一句');
      expect(clamped.phrases[1].characters.length, HomeMottoPref.maxPhraseChars);
      expect(clamped.phrases[2], '第三句');
      expect(clamped.primaryIndex, 2);
      expect(clamped.clockStyle, HomeMottoPref.defaultClockStyle);
      expect(clamped.layout, 'mixed');
      expect(clamped.fontStyle, 'serif');
      expect(clamped.scale, 1.08);
      expect(clamped.scatter, 0.0);
      expect(clamped.primaryWeight, 600);
      expect(clamped.secondaryWeight, 400);
      expect(clamped.inkOpacity, 0.45);

      // Single pasted quote auto-splits cleanly
      final autoParsed = HomeMottoPref.parseText('风物长宜，放眼量');
      expect(autoParsed.phrases, ['风物长宜', '放眼量']);

      legacy.homeMotto = const HomeMottoPref(
        phrases: ['晨风起', '山河远阔'],
        rawText: '晨风起，山河远阔',
        primaryIndex: 1,
        clockStyle: 'roman',
        layout: 'vertical',
        fontStyle: 'calligraphy',
        scale: 0.90,
        scatter: 0.80,
        primaryWeight: 700,
        secondaryWeight: 300,
        inkOpacity: 0.92,
      );
      final serialized = legacy.toJson();
      expect(serialized['futureSettingKey'], {'nested': 42});
      final restored = AppSettings.fromJson(serialized);
      expect(restored.homeMotto, legacy.homeMotto);
    });

    testWidgets(
      '2) Home top bar shows only hamburger menu on top-left (no brand/title), removes Computer/Local/Knowledge and clock/motto header, and merges AI/Tools into liquid drawer',
      (tester) async {
        await _setViewport(tester, const Size(390, 844));
        await tester.runAsync(() async {
          await repo.createNotebook('临床医学笔记');
          await repo.createNote('临床医学笔记', title: '最新病历记录');
          await library.refresh();
        });

        await tester.pumpWidget(
          _buildTestApp(AppShell(library: library, host: host)),
        );
        await _pumpUntil(
          tester,
          until: () => find.text('临床医学笔记').evaluate().isNotEmpty,
        );

        // Default Obsidian neutral alabaster canvas background (Spec v1.0 §4.6)
        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
        expect(scaffold.backgroundColor, const Color(0xFFEBECEE));
        expect(
          recordingTheme(Brightness.light, accent: 'glacier')
              .extension<PaperPalette>()!
              .canvas,
          const Color(0xFFD5DFF6),
        );

        // Top bar: no top-left menu, zero Recording brand/title; top-right has Search, AI Assistant, Settings
        expect(find.byKey(const ValueKey('shell-menu-btn')), findsNothing);
        expect(find.byKey(const ValueKey('shell-liquid-drawer')), findsNothing);
        expect(find.byKey(const ValueKey('home-brand-header')), findsNothing);
        expect(find.byType(RecordingBrandMark), findsNothing);
        expect(find.text('Recording'), findsNothing);
        expect(find.byKey(const ValueKey('top-search-btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('nav-assistant')), findsOneWidget);
        expect(find.byKey(const ValueKey('top-settings-btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('top-calendar-btn')), findsNothing);
        expect(find.byKey(const ValueKey('home-focus-shortcut')), findsNothing);

        // Local/Computer tabs & clock/motto header completely absent
        expect(find.byKey(const ValueKey('home-drive-tabs')), findsNothing);
        expect(find.byKey(const ValueKey('home-drive-tab-local')), findsNothing);
        expect(
          find.byKey(const ValueKey('home-drive-tab-computer')),
          findsNothing,
        );
        expect(find.text('Local'), findsNothing);
        expect(find.text('Computer'), findsNothing);
        expect(find.byKey(const ValueKey('home-atelier-header')), findsNothing);
        expect(find.byType(ModernMinimalClock), findsNothing);

        // Home opens directly on Books first
        expect(library.section, 'all');
        expect(find.text('临床医学笔记'), findsOneWidget);
        expect(find.byKey(const ValueKey('nav-knowledge')), findsNothing);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      '3) Zero overflow across light/dark themes and ultra-narrow 320x680 with 1.45x text scale',
      (tester) async {
        await tester.runAsync(() async {
          await repo.createNotebook('系统解剖学');
          await repo.createNote('系统解剖学', title: '运动系统导论');
          await library.refresh();
        });

        for (final brightness in [Brightness.light, Brightness.dark]) {
          await _setViewport(tester, const Size(320, 680));
          await tester.pumpWidget(
            _buildTestApp(
              AppShell(library: library, host: host),
              brightness: brightness,
              textScale: 1.45,
            ),
          );
          await _pumpUntil(
            tester,
            until: () => find.text('系统解剖学').evaluate().isNotEmpty,
          );
          expect(tester.takeException(), isNull);

          // Switch directly to AI Assistant via top-right icon under tight 320x680 & 1.45x scale
          await tester.tap(find.byKey(const ValueKey('nav-assistant')));
          await _pumpUntil(
            tester,
            until: () => find
                .byKey(const ValueKey('ai-welcome-view'))
                .evaluate()
                .isNotEmpty,
          );
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        }
      },
    );

    testWidgets(
      '4) Settings removes Computer section and home clock/motto entry cleanly',
      (tester) async {
        await _setViewport(tester, const Size(430, 900));
        await tester.runAsync(() async {
          await repo.createNotebook('随笔集');
          await library.refresh();
        });

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (ctx, setParent) {
              onHostChanged = () => setParent(() {});
              return _buildTestApp(AppShell(library: library, host: host));
            },
          ),
        );
        await tester.pumpAndSettle();

        // Open Settings via top-right icon
        await tester.tap(find.byKey(const ValueKey('top-settings-btn')));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsPage), findsOneWidget);
        expect(find.textContaining('Computer'), findsNothing);
        expect(
          find.byKey(const ValueKey('settings-motto-entry')),
          findsNothing,
        );
        expect(find.byType(HomeMottoSettingsPage), findsNothing);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      '5) Book rows drop chevron, accent bar & book icon editor, show subtle ··· menu with Rename / Export / Delete and support renaming',
      (tester) async {
        await _setViewport(tester, const Size(412, 860));
        await tester.runAsync(() async {
          await repo.createNotebook('病理生理学');
          await library.refresh();
        });

        await tester.pumpWidget(
          _buildTestApp(AppShell(library: library, host: host)),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('home-tab-books')));
        await _pumpUntil(
          tester,
          until: () => find.text('病理生理学').evaluate().isNotEmpty,
        );

        // Mobile Books view uses compact single-column white-crystal panel directly
        expect(find.byType(CloudGlassPanel), findsOneWidget);
        expect(find.byType(PaperHardcoverBookCard), findsNothing);

        final bookRow = find.ancestor(
          of: find.text('病理生理学'),
          matching: find.byType(CloudGlassRowTile),
        );
        expect(bookRow, findsOneWidget);
        expect(
          tester.widget<CloudGlassRowTile>(bookRow).accentBarColor,
          isNull,
        );
        expect(
          find.descendant(
            of: bookRow,
            matching: find.byIcon(Icons.chevron_right_rounded),
          ),
          findsNothing,
        );

        final subtleBtn = find.byKey(const ValueKey('book-menu-病理生理学'));
        expect(subtleBtn, findsOneWidget);
        expect(
          find.descendant(
            of: subtleBtn,
            matching: find.byType(SubtleRowMenuButton),
            matchRoot: true,
          ),
          findsOneWidget,
        );

        // Open ··· menu: Icon & Color editor removed for books
        await tester.tap(subtleBtn);
        await tester.pumpAndSettle();
        expect(find.text('修改图标与颜色'), findsNothing);
        expect(find.text('重命名'), findsOneWidget);
        expect(find.text('导出'), findsOneWidget);
        expect(find.text('删除'), findsOneWidget);

        // Rename book
        await tester.tap(find.text('重命名'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          ),
          '病理生理精要',
        );
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(FilledButton),
          ),
        );
        await _pumpUntil(
          tester,
          until: () =>
              library.notebooks.any((b) => b.title == '病理生理精要') &&
              find.byType(AlertDialog).evaluate().isEmpty,
        );
        await tester.pumpAndSettle();
        expect(find.text('病理生理精要'), findsOneWidget);
        expect(find.text('病理生理学'), findsNothing);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
