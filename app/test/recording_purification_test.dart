import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/mindmap/mindmap_models.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/mindmap_deck_sheet.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/legacy_kb_cleanup.dart';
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
  test('LegacyKbCleanupService removes obsolete KB artifacts while keeping all user notes, mindmaps and recordings intact', () async {
    final dir = await Directory.systemTemp.createTemp('recording_purify_');
    addTearDown(() => dir.delete(recursive: true));
    final fs = DirectoryVaultFs(dir);
    final repo = VaultRepository(fs);

    await repo.createNotebook('临床笔记');
    final note = await repo.createNote('临床笔记', title: '查房速记');
    await fs.writeStringAtomic('.recording/kb/book1/manifest.json', '{"title":"old"}');
    await fs.writeStringAtomic('.recording/knowledge/projects.json', '{"projects":[]}');
    await fs.writeStringAtomic('.recording/mindmaps/mm1.json', '{"version":1}');
    await fs.writeStringAtomic('.recording/calendar/events/ev1.json', '{"id":"ev1"}');

    final report = await LegacyKbCleanupService.cleanSilently(fs: fs);
    expect(report.didClean, isTrue);
    expect(await fs.exists('.recording/kb'), isFalse);
    expect(await fs.exists('.recording/knowledge'), isFalse);

    // All user records remain 100% intact.
    expect(await fs.exists(note.relativePath), isTrue);
    expect(await fs.exists('.recording/mindmaps/mm1.json'), isTrue);
    expect(await fs.exists('.recording/calendar/events/ev1.json'), isTrue);
  });

  test('MindMapSourceAnchor preserves legacy kb fields in extra without losing data and supports audio anchors', () {
    final legacy = MindMapSourceAnchor.fromJson({
      'noteId': 'n1',
      'notePath': 'Book/note.md',
      'kbBookId': 'legacy-book',
      'kbPointId': 'kp-42',
      'audioId': 'aud-1',
      'audioPath': '.recording/recordings/audio/abc.wav',
      'excerpt': '转写片段',
    });
    expect(legacy, isNotNull);
    expect(legacy!.hasNote, isTrue);
    expect(legacy.hasAudio, isTrue);
    final roundtrip = legacy.toJson();
    expect(roundtrip['kbBookId'], 'legacy-book');
    expect(roundtrip['kbPointId'], 'kp-42');
    expect(roundtrip['audioId'], 'aud-1');
  });

  testWidgets('AppShell converges navigation strictly to Records and AI Assistant with zero Knowledge entry', (tester) async {
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('recording_shell_'),
    ))!;
    final fs = DirectoryVaultFs(dir);
    final repo = VaultRepository(fs);
    final lib = LibraryController(repo);
    final settings = _MemSettings(dir.path);
    final server = VaultServer(fs);
    final host = AppHost(
      library: lib,
      openAi: () {},
      themeMode: ThemeMode.light,
      setThemeMode: (_) {},
      settings: settings,
      secrets: _NoSecrets(),
      server: server,
      onSettingsChanged: () async {},
    );
    addTearDown(() async {
      await tester.runAsync(() async {
        host.dispose();
        await server.stop();
        lib.dispose();
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
    });

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: recordingTheme(Brightness.light),
        home: AppShell(library: lib, host: host),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 20));
    }

    // Top bar directly exposes Search, AI Assistant, and Settings with no menu drawer or Knowledge Base.
    expect(find.byKey(const ValueKey('shell-menu-btn')), findsNothing);
    expect(find.byKey(const ValueKey('shell-liquid-drawer')), findsNothing);
    expect(find.byKey(const ValueKey('top-search-btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('nav-assistant')), findsOneWidget);
    expect(find.byKey(const ValueKey('top-settings-btn')), findsOneWidget);
    expect(find.byKey(const ValueKey('nav-knowledge')), findsNothing);
    expect(find.text('知识库'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('MindMapDeckSheet exposes only Manuscripts tab (zero Knowledge Base or Recordings coupling)', (tester) async {
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('recording_deck_'),
    ))!;
    addTearDown(() async {
      await tester.runAsync(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
    });
    final fs = DirectoryVaultFs(dir);
    final repo = VaultRepository(fs);
    await tester.runAsync(() async {
      await repo.createNotebook('内科学');
      await repo.createNote('内科学', title: '心衰笔记');
      // Seed an inert legacy recording file on disk; MindMapDeckSheet must ignore it without deleting it.
      await fs.writeStringAtomic(
        '.recording/recordings/items/22222222-2222-4222-8222-222222222222.json',
        '{"version":1,"id":"22222222-2222-4222-8222-222222222222","title":"内科查房录音"}',
      );
    });

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: recordingTheme(Brightness.light),
        home: Scaffold(
          body: MindMapDeckSheet(
            repo: repo,
            bookPath: '内科学',
            onAddMaterial: (_) {},
          ),
        ),
      ),
    );
    for (var i = 0; i < 120 && find.text('心衰笔记').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(find.text('手稿笔记'), findsOneWidget);
    expect(find.text('录音转写'), findsNothing);
    expect(find.textContaining('知识库'), findsNothing);
    expect(find.text('心衰笔记'), findsOneWidget);
    expect(find.text('内科查房录音'), findsNothing);
    expect(
      await tester.runAsync(
        () => fs.exists('.recording/recordings/items/22222222-2222-4222-8222-222222222222.json'),
      ),
      isTrue,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
