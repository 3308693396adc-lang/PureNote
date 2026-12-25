import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/ui/ai_keyboard_sheet.dart';
import 'package:recording/ui/ai_markdown.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';
import 'package:recording/scan/scan_service.dart';

void main() {
  for (final withImage in [false, true]) {
    testWidgets(
      '${withImage ? "Image and text" : "Text"}: IME changes and selection reuse Markdown and lazily build history',
      (t) async {
        t.view.physicalSize = const Size(410, 900);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        addTearDown(t.view.resetViewInsets);
        late Directory dir;
        await t.runAsync(() async {
          dir = await Directory.systemTemp.createTemp('keyboard-152-');
        });
        final fs = DirectoryVaultFs(dir, delay: (_) async {});
        final library = LibraryController(VaultRepository(fs));
        final settings = AppSettings()
          ..retainChats = true
          ..aiEnabled = true;
        final host = AppHost(
          library: library,
          openAi: () {},
          themeMode: ThemeMode.light,
          setThemeMode: (_) {},
          settings: settings,
          secrets: SecretStore(),
          server: VaultServer(fs),
          onSettingsChanged: () async {},
        );
        if (withImage) {
          const png =
              'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=';
          host.scanDraft = ScanAiDraft(
            image: Uint8List.fromList(base64Decode(png)),
            imageDataUrl: 'data:image/png;base64,$png',
            description: 'Image fixture',
          );
        }
        await t.runAsync(() async {
          await library.repo.init();
          final now = DateTime.now().toUtc().toIso8601String();
          await fs.writeStringAtomic(
            '.recording/chats/keyboard-test.json',
            jsonEncode({
              'schema': 1,
              'id': 'keyboard-test',
              'title': 'Keyboard',
              'updated': now,
              'cycleStartedAt': now,
              'messages': [
                for (var i = 0; i < 80; i++)
                  {
                    'id': 'turn-$i',
                    'role': i.isEven ? 'user' : 'assistant',
                    'content':
                        '# Message $i\n\n**Bold** and \$x^2\$.\n\n| A | B |\n| --- | --- |\n| one | two |',
                  },
              ],
            }),
          );
          await fs.writeStringAtomic(
            '.recording/current-chat.json',
            jsonEncode({'schema': 1, 'id': 'keyboard-test'}),
          );
        });
        await t.runAsync(() async {
          await t.pumpWidget(
            MaterialApp(
              home: Scaffold(
                resizeToAvoidBottomInset: false,
                body: AiKeyboardSheet(
                  child: AiPanel(host: host, onClose: () {}),
                ),
              ),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 500));
        });
        await t.pumpAndSettle();
        expect(find.byType(AiMarkdown).evaluate().length, lessThan(20));
        expect(find.byType(MarkdownBody), findsWidgets);
        final before = t
            .widgetList<MarkdownBody>(find.byType(MarkdownBody))
            .toList();
        final imagesBefore = t.widgetList<Image>(find.byType(Image)).toList();
        if (withImage) expect(imagesBefore, isNotEmpty);
        final field = find.byType(TextField).last;
        await t.tap(field);
        await t.pump();
        for (final inset in [100.0, 220.0, 300.0, 160.0, 0.0]) {
          t.view.viewInsets = FakeViewPadding(bottom: inset);
          await t.pump();
        }
        await t.enterText(field, 'A question');
        await t.pump();
        final after = t
            .widgetList<MarkdownBody>(find.byType(MarkdownBody))
            .toList();
        expect(
          after.any((widget) => before.any((old) => identical(old, widget))),
          true,
        );
        if (withImage) {
          expect(
            t
                .widgetList<Image>(find.byType(Image))
                .any(
                  (image) => imagesBefore.any((old) => identical(old, image)),
                ),
            true,
          );
        }
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        for (var round = 0; round < 10 && DateTime.now().isBefore(deadline); round++) {
          final queue = host.chatWriteQueue;
          var done = false;
          queue.then((_) => done = true, onError: (Object _) => done = true);
          for (var i = 0; !done && i < 1200 && DateTime.now().isBefore(deadline); i++) {
            await t.runAsync(
              () => Future<void>.delayed(
                i % 8 == 7 ? const Duration(milliseconds: 2) : Duration.zero,
              ),
            );
            await t.pump(const Duration(milliseconds: 20));
          }
          if (identical(queue, host.chatWriteQueue)) break;
        }
        host.dispose();
        library.dispose();
        await t.runAsync(() async {
          for (var attempt = 0; attempt < 15; attempt++) {
            try {
              if (await dir.exists()) await dir.delete(recursive: true);
              return;
            } on FileSystemException {
              if (attempt == 14) rethrow;
              await Future<void>.delayed(
                Duration(milliseconds: 50 * (attempt + 1)),
              );
            }
          }
        });
      },
    );
  }
}
