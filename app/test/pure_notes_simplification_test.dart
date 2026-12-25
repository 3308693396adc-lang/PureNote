import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/projects/project_store.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/theme/glass_surface.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/ui/settings_page.dart';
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

class _FastLibrary extends LibraryController {
  _FastLibrary(super.repo) {
    loading = false;
  }

  @override
  Future<void> refresh() async {
    notifyListeners();
  }
}

void main() {
  group('PureNote pure-notes simplification regression suite', () {
    late Directory root;
    late VaultRepository repo;
    late _FastLibrary library;
    late _MemSettings settings;
    late VaultServer server;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('purenote-pure-');
      repo = VaultRepository(DirectoryVaultFs(root));
      await repo.init();
      library = _FastLibrary(repo);
      settings = _MemSettings(root.path);
      server = VaultServer(repo.fs);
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
      await server.stop();
      library.dispose();
      for (var i = 0; i < 5; i++) {
        if (!root.existsSync()) return;
        try {
          await root.delete(recursive: true);
          return;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 60));
        }
      }
    });

    Widget wrap(Widget home, {Locale locale = const Locale('zh', 'CN')}) {
      return MaterialApp(
        locale: locale,
        supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: recordingTheme(Brightness.light, accent: settings.accent),
        home: home,
      );
    }

    testWidgets(
      'Home top bar removes menu/focus/calendar and places Search, AI Assistant, and Settings icons cleanly on top-right',
      (tester) async {
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.binding.setSurfaceSize(const Size(390, 844));
        await tester.pumpWidget(wrap(AppShell(library: library, host: host)));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('shell-menu-btn')), findsNothing);
        expect(find.byKey(const ValueKey('shell-liquid-drawer')), findsNothing);
        expect(find.byKey(const ValueKey('home-focus-shortcut')), findsNothing);
        expect(find.byKey(const ValueKey('top-calendar-btn')), findsNothing);

        final searchBtn = find.byKey(const ValueKey('top-search-btn'));
        final aiBtn = find.byKey(const ValueKey('nav-assistant'));
        final settingsBtn = find.byKey(const ValueKey('top-settings-btn'));
        expect(searchBtn, findsOneWidget);
        expect(aiBtn, findsOneWidget);
        expect(settingsBtn, findsOneWidget);

        // Verify left-to-right ordering and matching compact circular sizing.
        final searchRect = tester.getRect(searchBtn);
        final aiRect = tester.getRect(aiBtn);
        final settingsRect = tester.getRect(settingsBtn);
        expect(searchRect.right, lessThan(aiRect.left));
        expect(aiRect.right, lessThan(settingsRect.left));
        expect(aiRect.width, closeTo(searchRect.width, 0.5));
        expect(settingsRect.width, closeTo(searchRect.width, 0.5));

        // Tap AI Assistant icon -> switches to AI panel with clean back button.
        await tester.tap(aiBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('ai-back-btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('shell-menu-btn')), findsNothing);
        expect(find.byKey(const ValueKey('ai-voice-call-toggle')), findsNothing);

        // Tap back -> returns directly to Home.
        await tester.tap(find.byKey(const ValueKey('ai-back-btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('top-settings-btn')), findsOneWidget);

        // Tap Settings icon -> pushes SettingsPage with Trash inside.
        await tester.tap(find.byKey(const ValueKey('top-settings-btn')));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsPage), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Home hidden + sheet uses pure flat UI without local recording, trash, or nested icon boxes',
      (tester) async {
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.binding.setSurfaceSize(const Size(390, 844));
        await tester.pumpWidget(wrap(AppShell(library: library, host: host)));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('home-fab-add')));
        await tester.pumpAndSettle();

        // Removed clutter & non-note actions inside the + popup sheet.
        final sheetFinder = find
            .ancestor(
              of: find.byKey(const ValueKey('fab-action-quick')),
              matching: find.byType(GlassSurface),
            )
            .first;
        expect(sheetFinder, findsOneWidget);
        expect(find.text('新建与工作台工具'), findsNothing);
        expect(find.text('本地录音'), findsNothing);
        expect(find.byKey(const ValueKey('fab-action-audio')), findsNothing);
        expect(find.text('回收站'), findsNothing);
        expect(find.byKey(const ValueKey('fab-action-trash')), findsNothing);
        expect(
          find.descendant(
            of: sheetFinder,
            matching: find.byType(IconBadge),
          ),
          findsNothing,
        );

        // Core pure note actions remain cleanly accessible.
        expect(find.byKey(const ValueKey('fab-action-quick')), findsOneWidget);
        expect(find.byKey(const ValueKey('fab-action-book')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('fab-action-mindmap_ai')),
          findsOneWidget,
        );
        for (final id in ['scan','import','sort_toggle','export','mindmap','note']) {
          expect(find.byKey(ValueKey('fab-action-$id')),findsNothing);
        }
        expect(find.byKey(const ValueKey('top-import-btn')),findsOneWidget);
        expect(find.text('导入脑图'),findsOneWidget);
        expect(find.text('扫描识别'),findsNothing);
        expect(find.text('导入文件'),findsNothing);
        expect(
          find.descendant(of: sheetFinder, matching: find.text('新建速记')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheetFinder, matching: find.text('新建书本')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheetFinder, matching: find.text('排序方式')),
          findsNothing,
        );
        expect(
          find.descendant(of: sheetFinder, matching: find.text('导出整库备份')),
          findsNothing,
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('Inside a book the compact menu includes management and file import stays in the toolbar', (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(360,780));
      final book = await tester.runAsync(() => repo.createNotebook('Example'));
      library.allBooks = [book!];
      library.notebook = book.name;
      library.section = 'notebook';
      await tester.pumpWidget(wrap(AppShell(library:library,host:host)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('top-import-btn')),findsOneWidget);
      expect(find.byTooltip('导入文件'),findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('home-fab-add')));
      await tester.pumpAndSettle();
      for (final id in ['quick','subbook','mindmap_ai','manage_book']) {
        expect(find.byKey(ValueKey('fab-action-$id')),findsOneWidget);
      }
      for (final id in ['note','mindmap','scan','import','sort_toggle','export']) {
        expect(find.byKey(ValueKey('fab-action-$id')),findsNothing);
      }
      expect(tester.takeException(),isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'Settings omits Home Motto and AI Voice options, retains Trash, and preserves legacy AppSettings JSON fields',
      (tester) async {
        // Legacy app.json compatibility check.
        final legacyJson = <String, dynamic>{
          'language': 'zh',
          'homeMotto': {
            'phrases': ['静心写作', '纯粹记录'],
            'primaryIndex': 0,
            'clockStyle': 'atelier',
          },
          'aiVoiceCallEnabled': true,
          'aiVoiceId': 'stella',
          'futureKey': {'keep': 1},
        };
        final parsed = AppSettings.fromJson(legacyJson);
        final roundtrip =
            jsonDecode(jsonEncode(parsed.toJson())) as Map<String, dynamic>;
        expect(
          (roundtrip['homeMotto'] as Map)['phrases'],
          ['静心写作', '纯粹记录'],
        );
        expect(roundtrip['aiVoiceCallEnabled'], isTrue);
        expect(roundtrip['aiVoiceId'], 'stella');
        expect(roundtrip['futureKey'], {'keep': 1});

        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.binding.setSurfaceSize(const Size(420, 900));
        await tester.pumpWidget(wrap(SettingsPage(host: host)));
        await tester.pumpAndSettle();

        expect(find.text('AI'), findsOneWidget);
        expect(find.text('外观'), findsOneWidget);
        expect(find.text('AI 与语音'), findsNothing);
        expect(find.text('外观与主页'), findsNothing);
        expect(find.text('语音对话'), findsNothing);
        expect(find.text('播报音色'), findsNothing);
        expect(find.text('主页寄语'), findsNothing);
        expect(
          find.byKey(const ValueKey('settings-voice-call-switch')),
          findsNothing,
        );

        final scroll = find
            .descendant(
              of: find.byType(SettingsPage),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('settings-trash-tile')),
          220,
          scrollable: scroll,
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('settings-trash-tile')),
          findsOneWidget,
        );
        expect(find.text('回收站'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'AI Assistant hides built-in Learning Analysis without deleting disk files, removes voice UI, and supports creating custom projects',
      (tester) async {
        // Seed legacy built-in Learning Analysis project on disk to verify
        // it is filtered out from UI while preserved intact on disk.
        await tester.runAsync(() async {
          await host.projects.ensureDefaultProject();
        });
        final builtinFile = File(
          '${root.path}/${ProjectStore.root}/${ProjectStore.defaultProjectId}/project.json',
        );
        expect(builtinFile.existsSync(), isTrue);

        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.binding.setSurfaceSize(const Size(412, 860));
        await tester.pumpWidget(
          wrap(
            Scaffold(
              body: AiPanel(host: host, onClose: () {}),
            ),
          ),
        );

        // Wait for scope picker to load projects from disk.
        final picker = find.byKey(const ValueKey('chat-scope-picker'));
        bool pickerReady() {
          if (picker.evaluate().isEmpty) return false;
          final w = tester.widget(picker);
          if (w is TextButton) return w.onPressed != null;
          if (w is InkWell) return w.onTap != null;
          return false;
        }

        for (var i = 0; i < 80 && !pickerReady(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        // Zero voice controls in AI Assistant.
        expect(find.byKey(const ValueKey('ai-voice-call-toggle')), findsNothing);
        expect(find.byKey(const ValueKey('ai-voice-call-bar')), findsNothing);
        expect(find.byIcon(Icons.mic_none_rounded), findsNothing);
        expect(find.byIcon(Icons.record_voice_over_rounded), findsNothing);

        // Open conversation scope picker.
        await tester.tap(picker);
        await tester.pumpAndSettle();

        expect(find.text('普通对话'), findsWidgets);
        expect(find.text('Learning Analysis'), findsNothing);
        expect(find.text('学情分析'), findsNothing);
        expect(find.text('综合'), findsNothing);
        expect(
          find.byKey(const ValueKey('chat-scope-new-project')),
          findsOneWidget,
        );

        // Create a custom project directly from the conversation sheet.
        await tester.tap(find.byKey(const ValueKey('chat-scope-new-project')));
        await tester.pumpAndSettle();
        final dialogFinder = find.byType(AlertDialog);
        expect(dialogFinder, findsOneWidget);
        final fieldFinder = find.descendant(
          of: find.byKey(const ValueKey('project-create-name-input')),
          matching: find.byType(TextField),
        );
        await tester.enterText(fieldFinder, '临床科研');
        await tester.pump();
        expect(tester.widget<TextField>(fieldFinder).controller?.text, '临床科研');

        final confirmBtn = find.descendant(
          of: dialogFinder,
          matching: find.byType(FilledButton),
        );
        expect(confirmBtn, findsOneWidget);
        await tester.tap(confirmBtn);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);

        for (var i = 0; i < 250; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (find.textContaining('临床科研').evaluate().isNotEmpty &&
              pickerReady()) {
            break;
          }
        }
        await tester.pumpAndSettle();
        expect(pickerReady(), isTrue);
        expect(tester.takeException(), isNull);

        final onDisk = (await tester.runAsync(
          () => host.projects.listProjects(),
        ))!;
        expect(onDisk.errors, isEmpty);
        expect(
          onDisk.projects.map((p) => p.name).toList(),
          contains('临床科研'),
        );

        // Re-open picker to verify custom project is listed while built-in stays hidden.
        await tester.tap(picker);
        await tester.pumpAndSettle();
        expect(find.text('普通对话'), findsWidgets);
        expect(find.text('临床科研'), findsWidgets);
        expect(find.text('Learning Analysis'), findsNothing);

        // Disk-level legacy built-in project file remains untouched.
        expect(builtinFile.existsSync(), isTrue);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
