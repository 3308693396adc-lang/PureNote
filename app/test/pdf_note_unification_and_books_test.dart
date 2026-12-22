import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/pdf/pdf_reader_page.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/book_navigation.dart';
import 'package:recording/ui/compact_more_menu.dart';
import 'package:recording/ui/home_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _TestSettings extends AppSettings {
  _TestSettings(String path) : super(vaultPath: path, glassEffects: 'reduced');
  @override
  Future<void> save() async {}
}

class _TestSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

Widget _wrapApp(Widget child, AppHost host) => MaterialApp(
  locale: const Locale('zh'),
  supportedLocales: const [Locale('zh'), Locale('en')],
  localizationsDelegates: const [
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  theme: recordingTheme(Brightness.light, accent: host.settings.accent),
  home: child,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Root-imported PDFs appear in Books tab while Quick Notes stay isolated', () {
    late Directory vaultDir;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late AppHost host;

    setUp(() async {
      vaultDir = await Directory.systemTemp.createTemp('purenote-books-pdf-');
      repo = VaultRepository(DirectoryVaultFs(vaultDir, delay: (_) async {}));
      await repo.init();
      await repo.createNotebook('English');
      await repo.createNote('', title: 'Quick Scratch');
      final rootPdf = File('${vaultDir.path}/2025-06_第2套_真题-2.pdf');
      await rootPdf.writeAsBytes(_buildMinimalPdfBytes());
      library = LibraryController(repo);
      await library.refresh();
      server = VaultServer(repo.fs);
      host = AppHost(
        library: library,
        openAi: () {},
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        settings: _TestSettings(vaultDir.path),
        secrets: _TestSecrets(),
        server: server,
        onSettingsChanged: () async {},
      );
    });

    tearDown(() async {
      host.dispose();
      await server.stop();
      library.dispose();
      try {
        if (await vaultDir.exists()) {
          await vaultDir.delete(recursive: true);
        }
      } catch (_) {}
    });

    test('LibraryController exposes root PDFs in Books tab while keeping root markdown notes isolated in Quick Notes', () async {
      await library.setSection('all');
      expect(library.notebooks.map((b) => b.name), contains('English'));
      expect(
        library.entries.map((e) => e.relativePath),
        contains('2025-06_第2套_真题-2.pdf'),
      );
      expect(
        library.entries.map((e) => e.title),
        isNot(contains('Quick Scratch')),
      );

      // Quick Notes tab still shows root markdown note.
      await library.setSection('quick');
      expect(library.entries.map((e) => e.title), contains('Quick Scratch'));

      // Recent tab shows both.
      await library.setSection('recent');
      expect(
        library.entries.map((e) => e.relativePath),
        contains('2025-06_第2套_真题-2.pdf'),
      );
    });

    testWidgets('HomePage Books tab renders imported root PDF alongside Books without leaking Quick Notes', (tester) async {
      tester.view.physicalSize = const Size(1200, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.runAsync(() => library.setSection('all'));
      await tester.pumpWidget(
        _wrapApp(
          Scaffold(body: HomePage(library: library, host: host)),
          host,
        ),
      );
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        if (find.text('2025-06_第2套_真题-2').evaluate().isNotEmpty) break;
      }
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('English'), findsOneWidget);
      expect(find.text('2025-06_第2套_真题-2'), findsOneWidget);
      expect(find.text('Quick Scratch'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('PdfReaderPage shares NoteEditorPage chrome, AI session and document actions', () {
    late Directory vaultDir;
    late Directory cacheDir;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late AppHost host;
    var aiOpened = false;
    const pdfRelPath = 'English/2025-06_第2套_真题-2.pdf';

    setUp(() async {
      aiOpened = false;
      vaultDir = await Directory.systemTemp.createTemp('purenote-pdf-ui-');
      cacheDir = await Directory.systemTemp.createTemp('purenote-pdf-cache-');
      Pdfrx.cacheDirectoryPath = cacheDir.path;
      repo = VaultRepository(DirectoryVaultFs(vaultDir, delay: (_) async {}));
      await repo.init();
      await repo.createNotebook('English');
      await File('${vaultDir.path}/$pdfRelPath').writeAsBytes(
        _buildMinimalPdfBytes(),
      );
      library = LibraryController(repo);
      await library.refresh();
      server = VaultServer(repo.fs);
      host = AppHost(
        library: library,
        openAi: () => aiOpened = true,
        themeMode: ThemeMode.light,
        setThemeMode: (_) {},
        settings: _TestSettings(vaultDir.path),
        secrets: _TestSecrets(),
        server: server,
        onSettingsChanged: () async {},
      );
    });

    tearDown(() async {
      host.dispose();
      await server.stop();
      library.dispose();
      try {
        if (await vaultDir.exists()) await vaultDir.delete(recursive: true);
        if (await cacheDir.exists()) await cacheDir.delete(recursive: true);
      } catch (_) {}
    });

    testWidgets('renders Note-style AppBar, paper sheet, star favorite, AI assistant and unified bottom dock', (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.runAsync(() async {
        await tester.pumpWidget(
          _wrapApp(
            PdfReaderPage(
              library: library,
              host: host,
              relativePath: pdfRelPath,
              title: '2025-06_第2套_真题-2',
            ),
            host,
          ),
        );
        for (var i = 0; i < 40; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pump();
          if (host.session.activeEditingPath == pdfRelPath) break;
        }
      });
      await tester.pump(const Duration(milliseconds: 100));

      // Reused Note chrome components
      expect(find.byType(BookPathTitle), findsOneWidget);
      expect(find.byType(CompactMoreMenu<String>), findsOneWidget);
      expect(find.byKey(const ValueKey('pdf-paper-sheet')), findsOneWidget);
      expect(find.byKey(const ValueKey('pdf-action-save')), findsOneWidget);
      expect(find.byKey(const ValueKey('pdf-jump-top')), findsOneWidget);
      expect(find.byKey(const ValueKey('pdf-jump-bottom')), findsOneWidget);
      expect(find.byKey(const ValueKey('pdf-action-ocr')), findsOneWidget);
      expect(find.byKey(const ValueKey('pdf-action-ai')), findsOneWidget);
      expect(find.byKey(const ValueKey('pdf-star-btn')), findsOneWidget);
      expect(find.byKey(const ValueKey('pdf-bottom-dock')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('pdf-toolbar-annotations-btn')),
        findsOneWidget,
      );

      // Session bridge is bound to the PDF so AI assistant can read its context
      expect(host.session.activeEditingPath, pdfRelPath);
      expect(host.session.title, '2025-06_第2套_真题-2');

      // Clicking AI Assistant opens AI panel with pinned note session
      await tester.tap(find.byKey(const ValueKey('pdf-action-ai')));
      await tester.pump();
      expect(aiOpened, isTrue);
      expect(host.session.pinNote, isTrue);

      // Clicking star toggles favorite state cleanly
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('pdf-star-btn')));
        await Future<void>.delayed(const Duration(milliseconds: 120));
      });
      await tester.pump();
      final entries = await tester.runAsync(() => repo.entriesIn('English'));
      expect(
        entries?.where((e) => e.relativePath == pdfRelPath).firstOrNull?.starred,
        isTrue,
      );

      // Clicking dock collapse & expand works smoothly like NoteEditorPage
      await tester.tap(find.byKey(const ValueKey('pdf-dock-collapse-btn')));
      await tester.pump();
      expect(find.byKey(const ValueKey('pdf-dock-expand-btn')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('pdf-dock-expand-btn')));
      await tester.pump();
      expect(find.byKey(const ValueKey('pdf-bottom-dock')), findsOneWidget);

      // Dispose clears bound session cleanly
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 600));
      expect(host.session.activeEditingPath, isNull);
    });
  });
}

List<int> _buildMinimalPdfBytes() {
  final out = <int>[];
  final offsets = <int>[0];
  void writeAscii(String s) => out.addAll(ascii.encode(s));
  writeAscii('%PDF-1.4\n');
  final objs = <String>[
    '1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n',
    '2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n',
    '3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>\nendobj\n',
    '4 0 obj\n<< /Length 44 >>\nstream\nBT /F1 18 Tf 72 760 Td (Hello PureNote) Tj ET\nendstream\nendobj\n',
    '5 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n',
  ];
  for (final o in objs) {
    offsets.add(out.length);
    writeAscii(o);
  }
  final xrefPos = out.length;
  writeAscii('xref\n0 ${objs.length + 1}\n');
  writeAscii('0000000000 65535 f \n');
  for (var i = 1; i < offsets.length; i++) {
    writeAscii('${offsets[i].toString().padLeft(10, '0')} 00000 n \n');
  }
  writeAscii(
    'trailer\n<< /Size ${objs.length + 1} /Root 1 0 R >>\nstartxref\n$xrefPos\n%%EOF\n',
  );
  return out;
}
