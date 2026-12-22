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
import 'package:recording/ui/ai_writing_settings_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _Settings extends AppSettings {
  int saves = 0;
  @override
  Future<void> save() async {
    saves++;
  }
}

void main() {
  late Directory dir;
  late LibraryController library;
  late _Settings settings;
  late AppHost host;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('recording-style-ui-');
    library = LibraryController(VaultRepository(DirectoryVaultFs(dir)));
    settings = _Settings();
    host = AppHost(
      library: library,
      openAi: () {},
      themeMode: ThemeMode.light,
      setThemeMode: (_) {},
      settings: settings,
      secrets: SecretStore(),
      server: VaultServer(library.repo.fs),
      onSettingsChanged: () async {},
    );
  });
  tearDown(() async {
    library.dispose();
    await dir.delete(recursive: true);
  });
  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: recordingTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(1.6)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => AiWritingSettingsPage(host: host),
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'custom style and prompt save with small screen, large text and keyboard',
    (tester) async {
      await open(tester);
      final settingsScroll = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.byType(DropdownButtonFormField<String>),
        180,
        scrollable: settingsScroll,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('简明扼要').last);
      await tester.pumpAndSettle();
      final customPrompt = find.byKey(const ValueKey('ai-custom-prompt'));
      await tester.scrollUntilVisible(
        customPrompt,
        180,
        scrollable: settingsScroll,
      );
      await tester.pumpAndSettle();
      await tester.enterText(customPrompt, '先给三点结论');
      expect(find.byKey(const ValueKey('ai-recording-prompt')), findsNothing);
      tester.view.viewInsets = const FakeViewPadding(bottom: 240);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(settings.saves, 0);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(settings.aiStyle, 'concise');
      expect(settings.aiCustomPrompt, '先给三点结论');
      expect(settings.saves, 1);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'reset remains local until explicit save and keeps connection settings',
    (tester) async {
      settings.aiStyle = 'detailed';
      settings.aiCustomPrompt = '旧偏好';
      settings.aiAgentTools = false;
      final base = settings.aiBaseUrl;
      await open(tester);
      expect(find.byKey(const ValueKey('ai-recording-prompt')), findsNothing);
      expect(find.textContaining('录音'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('恢复默认（保存后生效）'),
        180,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(find.text('恢复默认（保存后生效）'));
      await tester.pump();
      expect(settings.aiStyle, 'detailed');
      expect(settings.aiAgentTools, isFalse);
      expect(settings.saves, 0);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(settings.aiStyle, 'balanced');
      expect(settings.aiCustomPrompt, isEmpty);
      expect(settings.aiBaseUrl, base);
      expect(settings.aiAgentTools, isTrue);
      expect(settings.saves, 1);
    },
  );

  testWidgets(
    'AI actions switch stays local until saved and persists on reopen',
    (tester) async {
      final toggle = find.byKey(const ValueKey('ai-agent-tools-switch'));
      await open(tester);
      await tester.tap(toggle);
      await tester.pump();
      expect(settings.aiAgentTools, isTrue);
      expect(settings.saves, 0);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      await tester.tap(toggle);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(settings.aiAgentTools, isFalse);
      expect(settings.saves, 1);
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
