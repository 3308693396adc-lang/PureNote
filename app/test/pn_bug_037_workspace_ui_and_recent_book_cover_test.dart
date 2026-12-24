import 'dart:convert';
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
import 'package:recording/ui/components.dart';
import 'package:recording/ui/desktop_book_cover.dart';
import 'package:recording/ui/desktop_library.dart';
import 'package:recording/ui/desktop_workspace.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

// Minimal valid 1x1 PNG (warm rose pixel) for real image-cover decoding tests.
final _samplePngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

class _LocalSettings extends AppSettings {
  _LocalSettings(String path, {super.booksViewMode = 'grid'})
    : super(vaultPath: path, language: 'zh');

  @override
  Future<void> save() async {}
}

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

bool _isHarshOpaqueWhite(Color color) =>
    color.r >= 0.98 && color.g >= 0.98 && color.b >= 0.98 && color.a >= 0.65;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);
  final android = TargetPlatformVariant.only(TargetPlatform.android);

  late Directory root;
  late VaultRepository repo;
  late LibraryController library;
  late VaultServer server;
  late AppHost host;
  late _LocalSettings settings;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('pn037-');
    repo = VaultRepository(DirectoryVaultFs(root));
    await repo.init();
    library = LibraryController(repo);
    server = VaultServer(repo.fs);
    settings = _LocalSettings(root.path, booksViewMode: 'grid');
    host = AppHost(
      settings: settings,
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
    if (await root.exists()) {
      for (var i = 0; i < 6; i++) {
        try {
          await root.delete(recursive: true);
          break;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      }
    }
  });

  Finder key(String value) => find.byKey(ValueKey(value));

  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 240 && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 12)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    expect(finder, findsWidgets);
  }

  Future<void> launchShell(
    WidgetTester tester, {
    Size size = const Size(1280, 820),
    double textScale = 1.0,
    String accent = 'custom',
    String accentHex = '#E02476',
    Brightness brightness = Brightness.light,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: recordingTheme(
          brightness,
          accent: accent,
          accentHex: accentHex,
        ),
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: AppShell(library: library, host: host),
      ),
    );
    await tester.pump();
  }

  group('PN-BUG-037: BookRecentRecord index & reading-order priority', () {
    test(
      'recentRecordForBook aggregates sub-books, prioritizes explicit opens & persists across restarts',
      () async {
        await repo.createNotebook('大三上');
        await repo.createNotebook('成人护理学', parent: '大三上');
        await repo.createNotebook('空白书本');

        final olderNote = await repo.createNote('大三上/成人护理学', title: '术后换药笔记');
        await repo.saveNote(
          relativePath: olderNote.relativePath,
          expectedHash: '',
          title: '术后换药笔记',
          html: '<p>先评估疼痛与切口渗液，严格执行无菌持物钳操作规范。</p>',
          starred: false,
          force: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 25));

        final newerNote = await repo.createNote('大三上', title: '较新未打开笔记');
        await repo.saveNote(
          relativePath: newerNote.relativePath,
          expectedHash: '',
          title: '较新未打开笔记',
          html: '<p>这条笔记修改时间更新，但从未被用户主动打开过。</p>',
          starred: false,
          force: true,
        );

        await library.refresh();
        await library.recentBookDocuments();

        // Empty book returns null.
        expect(library.recentRecordForBook('空白书本'), isNull);

        // Before any explicit open, fallback uses newest modified record.
        final beforeOpen = library.recentRecordForBook('大三上');
        expect(beforeOpen, isNotNull);
        expect(beforeOpen!.fromOpenHistory, isFalse);
        expect(beforeOpen.item.title, '较新未打开笔记');

        // Explicitly opening the older sub-book note overrides modified order
        // and bubbles up to both the sub-book and top-level parent book.
        await library.recordOpened(olderNote.relativePath);
        final afterNoteOpen = library.recentRecordForBook('大三上');
        expect(afterNoteOpen, isNotNull);
        expect(afterNoteOpen!.fromOpenHistory, isTrue);
        expect(afterNoteOpen.item.path, olderNote.relativePath);
        expect(
          library.recentRecordForBook('大三上/成人护理学')?.item.path,
          olderNote.relativePath,
        );

        // Opening a mind map inside the sub-book becomes the newest opened cover.
        final map = await library.createMindMap(
          title: '呼吸系统',
          bookPath: '大三上/成人护理学',
        );
        await library.recordMapOpened(map);
        final afterMapOpen = library.recentRecordForBook('大三上');
        expect(afterMapOpen, isNotNull);
        expect(afterMapOpen!.fromOpenHistory, isTrue);
        expect(afterMapOpen.item.mindMap, isNotNull);
        expect(afterMapOpen.item.mindMap?.id, map.id);

        // Cold restart with a fresh LibraryController restores persisted open order.
        final restarted = LibraryController(repo);
        addTearDown(restarted.dispose);
        await restarted.refresh();
        await restarted.recentBookDocuments();
        for (var i = 0; i < 40; i++) {
          final restored = restarted.recentRecordForBook('大三上');
          if (restored != null &&
              restored.fromOpenHistory &&
              restored.item.mindMap?.id == map.id) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 15));
        }
        final restored = restarted.recentRecordForBook('大三上');
        expect(restored, isNotNull);
        expect(restored!.fromOpenHistory, isTrue);
        expect(restored.item.mindMap?.id, map.id);
      },
    );
  });

  group('PN-BUG-037: Apple Journal dynamic covers & PureCloud workspace parity', () {
    testWidgets(
      'Shelf covers render live note excerpt, real mind map nodes, real photo & empty page in grid and list views',
      (tester) async {
        await tester.runAsync(() async {
          await repo.createNotebook('杂事');
          await repo.createNotebook('大三上');
          await repo.createNotebook('呼吸专题', parent: '大三上');
          await repo.createNotebook('相册笔记');
          await repo.createNotebook('新书本');

          // 1. Text note with rich body excerpt inside '杂事'
          final diary = await repo.createNote('杂事', title: '2026 12 23见习');
          await repo.saveNote(
            relativePath: diary.relativePath,
            expectedHash: '',
            title: '2026 12 23见习',
            html: '<p>今天跟查呼吸内科病房，记录了动脉血气分析与氧疗护理要点。</p>',
            starred: false,
            force: true,
          );

          // 2. Mind map with real child branches inside sub-book '大三上/呼吸专题'
          var map = await library.createMindMap(
            title: '呼吸系统总览',
            bookPath: '大三上/呼吸专题',
          );
          map = map.copyWith(
            root: map.root.copyWith(
              title: '呼吸系统总览',
              children: const [
                MindMapNode(id: 'n1', title: '气道解剖'),
                MindMapNode(id: 'n2', title: '通气换气'),
                MindMapNode(id: 'n3', title: '临床护理'),
              ],
            ),
          );
          await library.saveMindMap(map);

          // 3. Real PNG image entry inside '相册笔记'
          final imgPath = await library.importFile(
            '相册笔记',
            '手绘图谱.png',
            _samplePngBytes,
          );

          await library.refresh();
          await library.recentBookDocuments();
          await library.recordOpened(diary.relativePath);
          await library.recordMapOpened(map);
          await library.recordOpened(imgPath);
          await library.refresh();
        });

        await launchShell(tester, size: const Size(1360, 860));
        await waitFor(tester, find.byType(DesktopShelfBook));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pumpAndSettle();

        // Shelf grid sits inside PureCloud-aligned elevated DesktopSurface panel.
        expect(key('records-main-panel'), findsOneWidget);
        expect(
          find.descendant(
            of: key('records-main-panel'),
            matching: find.byType(DesktopShelfBook),
          ),
          findsNWidgets(4),
        );

        // Journal covers reflect each book's most recently opened record.
        expect(key('book-cover-recent-杂事'), findsOneWidget);
        expect(key('book-cover-recent-大三上'), findsOneWidget);
        expect(key('book-cover-recent-相册笔记'), findsOneWidget);
        expect(key('book-cover-empty-新书本'), findsOneWidget);

        // Text note journal cover displays note title & cleaned excerpt.
        expect(
          find.descendant(
            of: key('book-cover-recent-杂事'),
            matching: find.text('2026 12 23见习'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: key('book-cover-recent-杂事'),
            matching: find.textContaining('呼吸内科病房'),
          ),
          findsOneWidget,
        );

        // Mind map journal cover renders real root title & branch nodes from doc.
        expect(
          find.descendant(
            of: key('book-cover-recent-大三上'),
            matching: find.text('呼吸系统总览'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: key('book-cover-recent-大三上'),
            matching: find.text('气道解剖'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: key('book-cover-recent-大三上'),
            matching: find.text('通气换气'),
          ),
          findsOneWidget,
        );

        // Image record cover decodes real PNG via VaultRecordThumbnail -> Image.
        expect(
          find.descendant(
            of: key('book-cover-recent-相册笔记'),
            matching: find.byType(VaultRecordThumbnail),
          ),
          findsOneWidget,
        );
        await waitFor(
          tester,
          find.descendant(
            of: key('book-cover-recent-相册笔记'),
            matching: find.byType(Image),
          ),
        );

        // Switch to list view: 44x44 compact recent thumbnails & subtitle show recent title.
        await tester.tap(key('toggle-book-grid'));
        await tester.pumpAndSettle();
        expect(key('book-cover-recent-杂事'), findsOneWidget);
        expect(tester.getSize(key('book-cover-recent-杂事')), const Size(44, 44));
        expect(find.textContaining('最近：2026 12 23见习'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: windows,
    );

    testWidgets(
      'Workspace aligns with PureCloud: collapsible recent surface, recessed recent filter bar, zero BackdropFilter/harsh white rim & large-text safety',
      (tester) async {
        await tester.runAsync(() async {
          await repo.createNotebook('课程');
          final note = await repo.createNote('课程', title: '课堂摘要');
          await repo.saveNote(
            relativePath: note.relativePath,
            expectedHash: '',
            title: '课堂摘要',
            html: '<p>心脏瓣膜听诊区总结。</p>',
            starred: false,
            force: true,
          );
          final map = await library.createMindMap(
            title: '循环系统导图',
            bookPath: '课程',
          );
          await library.importFile(
            '课程',
            '检查单.pdf',
            utf8.encode('%PDF-1.4\n'),
          );
          await library.refresh();
          await library.recentBookDocuments();
          await library.recordOpened(note.relativePath);
          await library.recordMapOpened(map);
          await library.refresh();
        });

        await launchShell(tester, size: const Size(1280, 820));
        await waitFor(tester, key('desktop-recent-panel'));

        // Recent section sits inside elevated DesktopSurface and supports collapse/expand.
        expect(key('desktop-recent-panel'), findsOneWidget);
        expect(key('desktop-recent-collapse'), findsOneWidget);
        expect(key('desktop-recent-collapsed-bar'), findsNothing);

        await tester.tap(key('desktop-recent-collapse'));
        await tester.pumpAndSettle();
        expect(key('desktop-recent-collapsed-bar'), findsOneWidget);
        expect(key('desktop-recent-panel'), findsNothing);

        await tester.tap(key('desktop-recent-collapse'));
        await tester.pumpAndSettle();
        expect(key('desktop-recent-panel'), findsOneWidget);

        // Zero BackdropFilter and zero harsh opaque pure-white border strokes.
        expect(find.byType(BackdropFilter), findsNothing);
        for (final box in tester.widgetList<DecoratedBox>(
          find.byType(DecoratedBox),
        )) {
          final dec = box.decoration;
          if (dec is BoxDecoration && dec.border is Border) {
            final border = dec.border! as Border;
            for (final side in [
              border.top,
              border.bottom,
              border.left,
              border.right,
            ]) {
              if (side.width > 0) {
                expect(
                  _isHarshOpaqueWhite(side.color),
                  isFalse,
                  reason: 'Found harsh opaque white border: ${side.color}',
                );
              }
            }
          }
        }

        // Navigate to Recent section via "查看全部" and test recessed filter pills.
        await tester.tap(key('desktop-see-recent'));
        await waitFor(tester, key('desktop-recent-filter-bar'));
        expect(key('desktop-recent-filter-all'), findsOneWidget);
        expect(key('desktop-recent-filter-notes'), findsOneWidget);
        expect(key('desktop-recent-filter-maps'), findsOneWidget);
        expect(key('desktop-recent-filter-docs'), findsOneWidget);

        // Filter: Mind Maps only.
        await tester.tap(key('desktop-recent-filter-maps'));
        await tester.pumpAndSettle();
        expect(find.text('循环系统导图'), findsWidgets);
        expect(find.text('课堂摘要'), findsNothing);
        expect(find.text('检查单.pdf'), findsNothing);

        // Filter: Notes only.
        await tester.tap(key('desktop-recent-filter-notes'));
        await tester.pumpAndSettle();
        expect(find.text('课堂摘要'), findsWidgets);
        expect(find.text('循环系统导图'), findsNothing);

        // Filter: Documents/Media only.
        await tester.tap(key('desktop-recent-filter-docs'));
        await tester.pumpAndSettle();
        expect(find.textContaining('检查单'), findsWidgets);
        expect(find.text('课堂摘要'), findsNothing);

        // Return to All Books and verify tight viewport + 1.4x text scale has zero overflow.
        await tester.tap(key('home-tab-books'));
        await waitFor(tester, find.byType(DesktopShelfBook));
        await launchShell(
          tester,
          size: const Size(720, 550),
          textScale: 1.4,
          brightness: Brightness.dark,
        );
        await waitFor(tester, find.byType(DesktopShelfBook));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: windows,
    );

    testWidgets(
      'Android keeps original segmented mobile library without DesktopWorkspace or DesktopBookCover',
      (tester) async {
        await tester.runAsync(() async {
          await repo.createNotebook('手机书本');
          await repo.createNote('手机书本', title: '移动笔记');
          await library.refresh();
        });

        await launchShell(tester, size: const Size(390, 844));
        await waitFor(tester, find.byType(PureSectionFloatingIsland));
        expect(find.byType(DesktopWorkspace), findsNothing);
        expect(find.byType(DesktopBookCover), findsNothing);
        expect(key('desktop-recent-panel'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: android,
    );
  });

  group('PN-BUG-038: Compiled mobile editor asset ships handle-drag pill stability', () {
    test('assets/editor/editor.js and index.html stay synced with PN-BUG-038 fixes', () {
      final srcEditor = File('editor_web/src/editor.js').readAsStringSync();
      final assetEditor = File('assets/editor/editor.js').readAsStringSync();
      final srcHtml = File('editor_web/index.html').readAsStringSync();
      final assetHtml = File('assets/editor/index.html').readAsStringSync();

      expect(assetHtml, equals(srcHtml));
      expect(srcEditor, contains('pointercancel'));
      expect(srcEditor, contains('hasLiveDomSelectionInEditor'));
      expect(srcEditor, contains('lastTouchActivityAt'));
      expect(assetEditor, contains('pointercancel'));
      expect(assetEditor, contains('selectionchange'));
      expect(assetEditor, contains('pill-more'));
    });
  });
}
