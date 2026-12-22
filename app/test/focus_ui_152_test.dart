import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/focus/focus_controller.dart';
import 'package:recording/ui/focus_page.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  for (final language in ['en', 'zh']) {
    testWidgets(
      '$language optional activity, local dates, grouping and history editing',
      (t) async {
        t.view.physicalSize = const Size(360, 850);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        late Directory dir;
        await t.runAsync(() async {
          dir = await Directory.systemTemp.createTemp('focus-ui-152-');
        });
        final fs = DirectoryVaultFs(dir), repo = VaultRepository(fs);
        final library = LibraryController(repo);
        final host = AppHost(
          library: library,
          openAi: () {},
          themeMode: ThemeMode.light,
          setThemeMode: (_) {},
          settings: AppSettings(),
          secrets: SecretStore(),
          server: VaultServer(fs),
          onSettingsChanged: () async {},
        );
        await t.runAsync(() async {
          await repo.init();
          for (var i = 0; i < 3; i++) {
            final seconds = [3993, 1871, 2163][i];
            final start = DateTime(2026, 11, 7, 10 + i * 2);
            final id = '00000000-0000-4000-8000-00000000000$i';
            await fs.writeStringAtomic(
              '${FocusController.recordsPath}/$id.json',
              jsonEncode({
                'schema': 1,
                'id': id,
                'status': 'finished',
                'createdAt': start.toUtc().toIso8601String(),
                'endedAt': start
                    .add(Duration(seconds: seconds))
                    .toUtc()
                    .toIso8601String(),
                'elapsedMs': seconds * 1000 + 400,
                'segments': [
                  {
                    'start': start.toUtc().toIso8601String(),
                    'durationMs': seconds * 1000 + 400,
                  },
                ],
                'interrupted': i == 0,
                if (i == 0) 'book': 'Existing Book',
              }),
            );
          }
        });
        await t.runAsync(() async {
          await t.pumpWidget(
            MaterialApp(
              locale: Locale(language),
              supportedLocales: const [Locale('en'), Locale('zh')],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: FocusPage(host: host),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 300));
        });
        await t.pumpAndSettle();
        expect(
          find.text(language == 'zh' ? '正计时' : 'Count Up'),
          findsOneWidget,
        );
        expect(find.text(language == 'zh' ? '自定义' : 'Custom'), findsOneWidget);
        expect(
          find.text(language == 'zh' ? '未关联' : 'Not linked'),
          findsOneWidget,
        );
        await t.runAsync(
          () => t.tap(find.text(language == 'zh' ? '自定义' : 'Custom')),
        );
        await t.pumpAndSettle();
        await t.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          ),
          '37',
        );
        await t.tap(find.text(language == 'zh' ? '确定' : 'OK'));
        await t.pumpAndSettle();
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await t.pumpAndSettle();
        expect(
          find.text(language == 'zh' ? '37 分钟' : 'Minutes: 37'),
          findsOneWidget,
        );
        await t.ensureVisible(
          find.text(language == 'zh' ? '逐条显示' : 'Individual'),
        );
        await t.tap(find.text(language == 'zh' ? '逐条显示' : 'Individual'));
        await t.pumpAndSettle();
        final date = find.text(language == 'zh' ? '2026年11月7日' : '2026-11-07');
        await t.ensureVisible(date);
        await t.pumpAndSettle();
        expect(date, findsOneWidget);
        expect(
          find.text(
            language == 'zh'
                ? '总专注：02:13:47 · 共 3 次专注'
                : 'Total focus: 02:13:47 · 3 sessions',
          ),
          findsOneWidget,
        );
        final oldRecords = jsonEncode(host.focus.records);
        await t.tap(find.text(language == 'zh' ? '合并显示' : 'Merged'));
        await t.pumpAndSettle();
        expect(jsonEncode(host.focus.records), oldRecords);
        await t.tap(find.text(language == 'zh' ? '逐条显示' : 'Individual'));
        await t.pumpAndSettle();
        final firstSession = find.text('01:06:33');
        await t.ensureVisible(firstSession);
        await t.pumpAndSettle();
        await t.runAsync(() => t.tap(firstSession));
        await t.pumpAndSettle();
        final dialog = find.byType(AlertDialog);
        await t.enterText(
          find.descendant(of: dialog, matching: find.byType(TextField)),
          'Edited activity',
        );
        await t.ensureVisible(
          find.text(language == 'zh' ? '解除关联' : 'Remove Link'),
        );
        await t.tap(find.text(language == 'zh' ? '解除关联' : 'Remove Link'));
        await t.pumpAndSettle();
        await t.runAsync(() async {
          await t.tap(
            find.descendant(
              of: dialog,
              matching: find.text(language == 'zh' ? '保存' : 'Save'),
            ),
          );
          await t.pump();
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await t.pumpAndSettle();
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await t.pump();
        expect(find.byType(AlertDialog), findsNothing);
        final edited = host.focus.records.singleWhere(
          (r) => r['id'] == '00000000-0000-4000-8000-000000000000',
        );
        expect(edited['activity'], 'Edited activity');
        expect(edited['book'], isNull);
        expect(edited['elapsedMs'], 3993400);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
        host.dispose();
        library.dispose();
        await t.runAsync(() => dir.delete(recursive: true));
      },
    );
  }
}
