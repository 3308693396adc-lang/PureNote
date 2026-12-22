import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:recording/main.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/developer_settings_page.dart';
import 'package:recording/ui/home_page.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class MemorySettings extends AppSettings {
  MemorySettings(String path) : super(vaultPath: path);
  var saves = 0;
  @override
  Future<void> save() async {
    saves++;
  }
}

class NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

// The keyboard test exercises the real app/route. Keep its unrelated startup
// filesystem refresh out of the widget binding's fake clock.
class PreparedLibrary extends LibraryController {
  PreparedLibrary(super.repo) {
    loading = false;
  }
  @override
  Future<void> refresh() async {
    notifyListeners();
  }
}

void main() {
  late Directory root;
  late LibraryController library;
  late MemorySettings settings;
  late VaultServer server;
  late AppHost host;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('recording-ui-');
    library = LibraryController(VaultRepository(DirectoryVaultFs(root)));
    await library.refresh();
    settings = MemorySettings(root.path);
    server = VaultServer(library.repo.fs);
    host = AppHost(
      library: library,
      settings: settings,
      server: server,
      secrets: NoSecrets(),
      openAi: () {},
      themeMode: ThemeMode.light,
      setThemeMode: (_) {},
      onSettingsChanged: () async {},
    );
  });
  tearDown(() async {
    // Windows can briefly hold a directory handle after the widget tree is
    // disposed (indexer/antivirus). Retry the cleanup instead of failing an
    // otherwise passing test.
    for (var attempt = 0; ; attempt++) {
      if (!root.existsSync()) return;
      try {
        await root.delete(recursive: true);
        return;
      } on FileSystemException {
        if (attempt >= 4) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  Future<void> viewport(WidgetTester tester, Size size) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
  }

  test('about version matches the APK and installer version', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('version: ${RecordingStyle.version}+${RecordingStyle.build}'),
    );
    expect(
      File('../release/version.iss').readAsStringSync(),
      contains('#define AppVersion "${RecordingStyle.version}"'),
    );
  });

  for (final language in ['en', 'zh']) {
    testWidgets('$language desktop sidebar localizes Note counts', (
      tester,
    ) async {
      await viewport(tester, const Size(1200, 800));
      await tester.runAsync(() async {
        await library.repo.createNotebook('Count QA');
        await library.repo.createNote('Count QA', title: 'Existing Note');
        await library.setSection('all');
        await tester.pumpWidget(
          MaterialApp(
            locale: Locale(language),
            supportedLocales: const [Locale('en'), Locale('zh')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: HomePage(library: library, host: host),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(
        find.textContaining(language == 'zh' ? '1 篇笔记' : '1 notes'),
        findsWidgets,
      );
      if (language == 'zh') expect(find.text('1 Note'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      host.dispose();
      library.dispose();
    });
  }

  testWidgets('follow system updates labels when the device locale changes', (
    tester,
  ) async {
    await viewport(tester, const Size(360, 800));
    settings.language = 'system';
    tester.binding.platformDispatcher.localesTestValue = const [
      Locale('zh', 'CN'),
    ];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    final prepared = PreparedLibrary(library.repo);
    await tester.pumpWidget(
      RecordingApp(
        settings: settings,
        library: prepared,
        server: server,
        secrets: NoSecrets(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('书本'), findsWidgets);
    tester.binding.platformDispatcher.localesTestValue = const [
      Locale('en', 'US'),
    ];
    await tester.pumpAndSettle();
    expect(find.text('Books'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    library.dispose();
  });

  testWidgets(
    'language and glass preferences update the real app immediately',
    (tester) async {
      await viewport(tester, const Size(360, 800));
      settings.language = 'en';
      final prepared = PreparedLibrary(library.repo);
      await tester.pumpWidget(
        RecordingApp(
          settings: settings,
          library: prepared,
          server: server,
          secrets: NoSecrets(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      final settingsScroll = find
          .descendant(
            of: find.byType(SettingsPage),
            matching: find.byType(Scrollable),
          )
          .first;
      final language = find.descendant(
        of: find.byType(ListTile),
        matching: find.text('Language'),
      );
      await tester.scrollUntilVisible(
        language,
        260,
        scrollable: settingsScroll,
      );
      await tester.ensureVisible(language.first);
      await tester.pumpAndSettle();
      await tester.tap(language.first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('简体中文'));
      await tester.pumpAndSettle();
      expect(settings.language, 'zh');
      expect(find.text('设置'), findsOneWidget);
      expect(AppSettings.fromJson(settings.toJson()).language, 'zh');
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('settings-developer-entry')),
        260,
        scrollable: settingsScroll,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-developer-entry')));
      await tester.pumpAndSettle();
      expect(find.byType(DeveloperSettingsPage), findsOneWidget);
      final devScroll = find
          .descendant(
            of: find.byType(DeveloperSettingsPage),
            matching: find.byType(Scrollable),
          )
          .first;
      final effects = find.text('视觉效果');
      await tester.scrollUntilVisible(
        effects,
        260,
        scrollable: devScroll,
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(effects);
      await tester.pumpAndSettle();
      await tester.tap(effects);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('减少特效'));
      await tester.pumpAndSettle();
      expect(settings.glassEffects, 'reduced');
      expect(AppSettings.fromJson(settings.toJson()).glassEffects, 'reduced');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      library.dispose();
    },
  );

  testWidgets(
    'settings remains reachable inside a notebook and create action writes a real notebook',
    (tester) async {
      await viewport(tester, const Size(360, 800));
      await tester.pumpWidget(
        MaterialApp(
          theme: recordingTheme(Brightness.light),
          home: AppShell(library: library, host: host),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home-fab-add')));
      await tester.pumpAndSettle();
      expect(find.text('Import Files'), findsNothing);
      expect(find.byKey(const ValueKey('top-import-btn')),findsOneWidget);
      expect(find.text('Import Mind Map'),findsOneWidget);
      expect(find.byKey(const ValueKey('fab-action-book')), findsOneWidget);
      expect(find.byKey(const ValueKey('fab-action-quick')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('fab-action-book')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '界面验收');
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      for (
        var attempt = 0;
        attempt < 80 && library.notebooks.isEmpty;
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(Directory('${root.path}/界面验收').existsSync(), isTrue);
      expect(library.notebook, '界面验收');
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('settings-developer-entry')),
        200,
        scrollable: find
            .descendant(
              of: find.byType(SettingsPage),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-developer-entry')));
      await tester.pumpAndSettle();
      expect(find.byType(DeveloperSettingsPage), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Storage'),
        200,
        scrollable: find
            .descendant(
              of: find.byType(DeveloperSettingsPage),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text('Storage'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      library.dispose();
    },
  );

  testWidgets(
    'visible notebook actions omit book icon editor and preserve existing records & sidecars intact',
    (tester) async {
      await viewport(tester, const Size(320, 720));
      final record = await tester.runAsync(() async {
        await library.repo.createNotebook('操作验收');
        final entry = await library.repo.createNote('操作验收', title: '历史记录');
        await library.setSection('all');
        return entry;
      });
      final before = File('${root.path}/${record!.relativePath}')
          .readAsBytesSync();
      await tester.pumpWidget(
        MaterialApp(
          theme: recordingTheme(Brightness.light),
          home: HomePage(library: library, host: host),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('本地 · '), findsNothing);
      final bookRow = find.ancestor(
        of: find.text('操作验收'),
        matching: find.byType(CloudGlassRowTile),
      );
      expect(bookRow, findsOneWidget);
      expect(tester.widget<CloudGlassRowTile>(bookRow).showLeading, isFalse);
      expect(find.byType(PaperHardcoverBookCard), findsNothing);
      await tester.tap(find.byKey(const ValueKey('book-menu-操作验收')));
      await tester.pumpAndSettle();
      expect(find.text('Icon & Color'), findsNothing);
      expect(find.text('Rename'), findsOneWidget);
      expect(find.text('Export'), findsOneWidget);
      expect(find.text('Delete'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(
        File('${root.path}/${record.relativePath}').readAsBytesSync(),
        before,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      library.dispose();
    },
  );

  testWidgets(
    'action sheet scrolls at 320dp with large Chinese text and returns its action',
    (tester) async {
      await viewport(tester, const Size(320, 540));
      String? selected;
      await tester.pumpWidget(
        MaterialApp(
          theme: recordingTheme(Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.8)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  selected = await showRecordingActions<String>(
                    context,
                    title: '记录一点什么',
                    actions: const [
                      RecordingAction(
                        'note',
                        Icons.edit_note,
                        'New Note',
                        description: '支持中文、列表、表格和图片',
                      ),
                      RecordingAction(
                        'book',
                        Icons.menu_book,
                        'New Book',
                        description: '按主题整理你的记录',
                      ),
                      RecordingAction(
                        'import',
                        Icons.file_download,
                        '导入文件',
                        description: 'Markdown、Word、图片和 PDF',
                      ),
                      RecordingAction(
                        'export',
                        Icons.ios_share,
                        '导出内容',
                        description: '完整保留小册子与附件',
                      ),
                    ],
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('导出内容'),
        180,
        scrollable: find
            .descendant(
              of: find.byType(ActionSheet<String>),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('导出内容'));
      await tester.pumpAndSettle();
      expect(selected, 'export');
      expect(tester.takeException(), isNull);
      library.dispose();
    },
  );

  testWidgets(
    'theme selection saves immediately and About is reachable on a narrow screen',
    (tester) async {
      await viewport(tester, const Size(320, 640));
      await tester.pumpWidget(
        MaterialApp(
          theme: recordingTheme(Brightness.light),
          home: SettingsPage(host: host),
        ),
      );
      await tester.pumpAndSettle();
      final settingsScroll = find
          .descendant(
            of: find.byType(SettingsPage),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('settings-accent-tile')),
        300,
        scrollable: settingsScroll,
      );
      await tester.pumpAndSettle();
      expect(find.text('Appearance Mode'), findsNothing);
      final darkOption = find.byKey(const ValueKey('settings-theme-mode-dark'));
      await tester.scrollUntilVisible(
        darkOption,
        200,
        scrollable: settingsScroll,
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: darkOption, matching: find.text('Dark')),
        findsOneWidget,
      );
      await tester.tap(darkOption);
      await tester.pumpAndSettle();
      expect(settings.theme, 'dark');
      expect(settings.saves, 1);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('settings-developer-entry')),
        260,
        scrollable: settingsScroll,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-developer-entry')));
      await tester.pumpAndSettle();
      expect(find.byType(DeveloperSettingsPage), findsOneWidget);
      final devScroll = find
          .descendant(
            of: find.byType(DeveloperSettingsPage),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('About'),
        260,
        scrollable: devScroll,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('About'));
      await tester.pumpAndSettle();
      expect(
        find.text('${RecordingStyle.version}+${RecordingStyle.build}'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      library.dispose();
    },
  );

  testWidgets(
    'AI composer stays above keyboard and missing-key message remains usable',
    (tester) async {
      await viewport(tester, const Size(320, 700));
      final prepared = PreparedLibrary(library.repo);
      await tester.pumpWidget(
        RecordingApp(
          settings: settings,
          library: prepared,
          server: server,
          secrets: NoSecrets(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('nav-assistant')));
      await tester.pumpAndSettle();
      // Disk-backed scope restoration uses real I/O outside the fake clock.
      final picker = find.byKey(const ValueKey('chat-scope-picker'));
      bool pickerEnabled() {
        final w = tester.widget(picker);
        if (w is InkWell) return w.onTap != null;
        if (w is TextButton) return w.onPressed != null;
        return false;
      }

      for (
        var attempt = 0;
        attempt < 100 && !pickerEnabled();
        attempt++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(pickerEnabled(), isTrue);
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pumpAndSettle();
      final input = find.widgetWithText(TextField, 'Ask a question...');
      await tester.enterText(input, '测试问题');
      expect(
        tester.getRect(find.byTooltip('Send')).bottom,
        lessThanOrEqualTo(420),
      );
      await tester.tap(find.byTooltip('Send'));
      await tester.pumpAndSettle();
      expect(find.textContaining('No API key configured'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      library.dispose();
    },
  );

  testWidgets(
    'AI long input and context control fit a short panel with large text',
    (tester) async {
      await viewport(tester, const Size(320, 240));
      host.session.markdown = () async => '当前记录';
      await tester.pumpWidget(
        MaterialApp(
          theme: recordingTheme(Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.6)),
            child: child!,
          ),
          home: Scaffold(
            body: AiPanel(host: host, onClose: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '第一行\n第二行\n第三行\n第四行');
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byTooltip('Send')).bottom,
        lessThanOrEqualTo(240),
      );
      await tester.tap(find.byKey(const ValueKey('ai-composer-plus-menu')));
      await tester.pumpAndSettle();
      final contextOption = find.text('Confirm References Before Sending');
      expect(contextOption, findsOneWidget);
      await tester.ensureVisible(contextOption);
      await tester.tap(contextOption);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      library.dispose();
    },
  );
}
