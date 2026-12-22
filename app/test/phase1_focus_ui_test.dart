import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/ui/focus_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  testWidgets('focus timer works at phone width and persists a completed session', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late Directory dir;
    await tester.runAsync(() async { dir = await Directory.systemTemp.createTemp('recording-focus-ui-'); });
    final fs = DirectoryVaultFs(dir);
    final repo = VaultRepository(fs);
    final library = LibraryController(repo);
    final host = AppHost(library: library, openAi: () {}, themeMode: ThemeMode.light,
      setThemeMode: (_) {}, settings: AppSettings(), secrets: SecretStore(),
      server: VaultServer(fs), onSettingsChanged: () async {});
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(home: FocusPage(host: host, book: '学习', note: '学习/笔记.md')));
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pumpAndSettle();
    Future<void> press(String label) async {
      await tester.runAsync(() async {
        await host.focus.idle;
      });
      await tester.pump();
      await tester.ensureVisible(find.text(label));
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(find.text(label));
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await host.focus.idle;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }
    await press('Start Focus');
    expect(find.text('Pause'), findsOneWidget);
    await press('Pause');
    expect(find.text('Resume'), findsOneWidget);
    await press('Finish and Save');
    expect(host.focus.records.length, 1);
    expect(host.focus.records.single['note'], '学习/笔记.md');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    host.dispose(); library.dispose();
    await tester.runAsync(() => dir.delete(recursive: true));
  });
}
