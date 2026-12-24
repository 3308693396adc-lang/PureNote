import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/cloud/cloudglass_vault_sync.dart';
import 'package:recording/cloud/purenote_cloud_backend.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/markdown/html_codec.dart';
import 'package:recording/markdown/markdown_codec.dart';
import 'package:recording/model/document.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/desktop_library.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/note_image_layout.dart';
import 'package:recording/vault/note_videos.dart';
import 'package:recording/vault/vault_repository.dart';

// Minimal valid MP4 header (`ftypisom`) + payload bytes for real Range & codec tests.
final Uint8List _sampleMp4Bytes = Uint8List.fromList([
  0x00, 0x00, 0x00, 0x18, // box size
  0x66, 0x74, 0x79, 0x70, // 'ftyp'
  0x69, 0x73, 0x6f, 0x6d, // 'isom'
  0x00, 0x00, 0x02, 0x00, // minor version
  0x69, 0x73, 0x6f, 0x6d, // compatible brand
  0x6d, 0x70, 0x34, 0x31, // 'mp41'
  0x00, 0x00, 0x00, 0x08, // 'mdat' header
  0x6d, 0x64, 0x61, 0x74,
]);

final Uint8List _samplePngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

class _FakeDirectDrive extends Fake implements DirectNoteBackend {
  final objects = <String, Uint8List>{};
  int writes = 0;

  @override
  PureNoteSyncMode get mode => PureNoteSyncMode.aliyun;

  @override
  String get displaySyncPath => '/Pure Note';

  @override
  String get syncRootId => 'aliyun:/Pure Note';

  @override
  Future<PureNoteBackendStatus> probeAndEnsurePureSeriesTree({
    bool ensureTree = true,
  }) async => PureNoteBackendStatus(
    mode: mode,
    reachable: true,
    displayPath: displaySyncPath,
  );

  @override
  Future<Uint8List?> readNoteFileBytes(
    String path, {
    bool Function()? isCancelled,
    bool legacy = false,
  }) async => legacy ? null : objects[path];

  @override
  Future<void> writeNoteFileBytes(String path, List<int> bytes) async {
    writes++;
    objects[path] = Uint8List.fromList(bytes);
  }

  @override
  Future<int?> notifyRemoteChanged({String? sourceDevice}) async => null;
}

class _TrackingSettings extends AppSettings {
  _TrackingSettings(
    String path, {
    super.language = 'zh',
    super.booksViewMode = 'grid',
  }) : super(vaultPath: path);

  int saveCalls = 0;

  @override
  Future<void> save() async {
    saveCalls++;
  }
}

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);

  group('PN-BUG-039: Direct cloud sync protection false-positive fix & lossless union recovery', () {
    late _FakeDirectDrive drive;
    late Directory dirA;
    late Directory dirB;
    late DirectoryVaultFs fsA;
    late DirectoryVaultFs fsB;
    late CloudGlassVaultSync syncA;
    late CloudGlassVaultSync syncB;
    const manifestKey = CloudGlassVaultSync.manifestFileName;

    setUp(() async {
      drive = _FakeDirectDrive();
      dirA = await Directory.systemTemp.createTemp('pn039-sync-a-');
      dirB = await Directory.systemTemp.createTemp('pn039-sync-b-');
      fsA = DirectoryVaultFs(dirA);
      fsB = DirectoryVaultFs(dirB);
      syncA = CloudGlassVaultSync(fs: fsA, backend: drive);
      syncB = CloudGlassVaultSync(fs: fsB, backend: drive);
    });

    tearDown(() async {
      if (await dirA.exists()) await dirA.delete(recursive: true);
      if (await dirB.exists()) await dirB.delete(recursive: true);
    });

    test(
      'Peer editing H1 -> H2 then renaming/deleting P does NOT deadlock offline desktop (base H1)',
      () async {
        const oldPath = '课程/未命名.md';
        const renamedPath = '课程/成人护理.md';

        // Both devices sync initial version H1.
        await fsA.ensureDir('课程');
        await fsA.writeStringAtomic(oldPath, 'initial v1 content');
        await syncA.sync();
        await syncB.sync();
        expect(await fsB.readString(oldPath), 'initial v1 content');

        // Phone (device A) edits note H1 -> H2 and syncs while PC (device B) is offline.
        await fsA.writeStringAtomic(oldPath, 'edited v2 content on phone');
        await syncA.sync();

        // Phone renames/moves note from oldPath to renamedPath (deletedFiles[oldPath] = H2).
        await fsA.writeStringAtomic(renamedPath, 'edited v2 content on phone');
        await VaultRepository.recordLocalDeletion(fsA, oldPath, isDirectory: false);
        await fsA.delete(oldPath);
        await syncA.sync();

        final manifest =
            jsonDecode(utf8.decode(drive.objects[manifestKey]!)) as Map;
        expect((manifest['deletedFiles'] as Map).containsKey(oldPath), isTrue);

        // PC (still at baseline H1) syncs -> must NOT throw '云端文件缺失' deadlock!
        final reportB = await syncB.sync();
        expect(await fsB.exists(oldPath), isFalse);
        expect(await fsB.readString(renamedPath), 'edited v2 content on phone');
        expect(reportB.archivedToTrash, greaterThanOrEqualTo(1));
        expect(await fsB.list('.recording/trash'), isNotEmpty);

        // Subsequent edits continue syncing smoothly in both directions.
        await fsB.writeStringAtomic(renamedPath, 'updated on pc v3');
        await syncB.sync();
        await syncA.sync();
        expect(await fsA.readString(renamedPath), 'updated on pc v3');
      },
    );

    test(
      'Content-preserving remote rename without deletedFiles proof still syncs, while true truncated manifest keeps PN-020 guard',
      () async {
        const path = '书本/笔记.md';
        const moved = '书本/已改名.md';
        await fsA.ensureDir('书本');
        await fsA.writeStringAtomic(path, 'same body content');
        await syncA.sync();
        await syncB.sync();

        // Simulate legacy client moving file without writing deletedFiles entry.
        final map = jsonDecode(utf8.decode(drive.objects[manifestKey]!)) as Map;
        final files = Map<String, dynamic>.from(map['files'] as Map);
        final entry = files.remove(path);
        files[moved] = entry;
        map['files'] = files;
        map['deletedFiles'] = <String, String>{};
        map['revision'] = (map['revision'] as int) + 1;
        drive.objects[manifestKey] = Uint8List.fromList(utf8.encode(jsonEncode(map)));

        await syncB.sync();
        expect(await fsB.exists(path), isFalse);
        expect(await fsB.readString(moved), 'same body content');

        // True corrupt/truncated manifest (files wiped with no deletedFiles & no moved hash)
        // MUST STILL trigger PN-020 sync protection!
        final corrupt = jsonDecode(utf8.decode(drive.objects[manifestKey]!)) as Map;
        corrupt['files'] = <String, dynamic>{};
        corrupt['deletedFiles'] = <String, String>{};
        corrupt['revision'] = (corrupt['revision'] as int) + 1;
        drive.objects[manifestKey] =
            Uint8List.fromList(utf8.encode(jsonEncode(corrupt)));
        drive.writes = 0;

        await expectLater(
          syncB.sync(),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('同步保护：云端文件缺失'),
            ),
          ),
        );
        expect(await fsB.readString(moved), 'same body content');
        expect(drive.writes, 0);

        // Explicit lossless union recovery (`keepBothOnBaselineReset: true`) resolves
        // legacy protection deadlock without losing local or cloud files.
        final report = await syncB.sync(keepBothOnBaselineReset: true);
        expect(report.uploaded, greaterThanOrEqualTo(1));
        expect(await fsB.readString(moved), 'same body content');
        final healed = jsonDecode(utf8.decode(drive.objects[manifestKey]!)) as Map;
        expect((healed['files'] as Map).containsKey(moved), isTrue);
      },
    );
  });

  group('PN-BUG-039: Note labels (no 手记) & resizable desktop sidebar divider', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late _TrackingSettings settings;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pn039-ui-');
      repo = VaultRepository(DirectoryVaultFs(root));
      await repo.init();
      library = LibraryController(repo);
      server = VaultServer(repo.fs);
      settings = _TrackingSettings(root.path, language: 'zh', booksViewMode: 'grid');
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

    testWidgets(
      'Book cover & recent cards show 笔记/Note instead of 手记/Journal, and sidebar divider resizes, clamps, persists & resets on double-tap',
      (tester) async {
        await tester.runAsync(() async {
          await repo.createNotebook('大三上');
          final note = await repo.createNote('大三上', title: '慢阻肺复习');
          await repo.saveNote(
            relativePath: note.relativePath,
            expectedHash: '',
            title: '慢阻肺复习',
            html: '<p>持续气流受限与肺功能检查要点。</p>',
            starred: false,
            force: true,
          );
          await library.refresh();
          await library.recentBookDocuments();
          await library.recordOpened(note.relativePath);
          await library.refresh();
        });

        await tester.binding.setSurfaceSize(const Size(1280, 820));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            theme: recordingTheme(Brightness.light, accent: 'pine'),
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: AppShell(library: library, host: host),
          ),
        );
        await waitFor(tester, find.byType(DesktopShelfBook));

        // Problem 2: Covers & recent cards label notes as '笔记' and NEVER '手记'.
        expect(find.text('手记'), findsNothing);
        expect(find.textContaining('手记'), findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('book-cover-recent-大三上')),
            matching: find.text('笔记'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('desktop-recent-panel')),
            matching: find.text('笔记'),
          ),
          findsWidgets,
        );

        // Problem 3: Sidebar divider is draggable, persists width, clamps bounds, and double-tap resets.
        final sidebarFinder = find.byKey(const ValueKey('desktop-sidebar'));
        final resizerFinder = find.byKey(const ValueKey('desktop-sidebar-resizer'));
        expect(resizerFinder, findsOneWidget);

        final initialWidth = tester.getSize(sidebarFinder).width;
        await tester.drag(resizerFinder, const Offset(80, 0));
        await tester.pumpAndSettle();
        final widened = tester.getSize(sidebarFinder).width;
        expect(widened, greaterThan(initialWidth + 50));
        expect(settings.desktopSidebarWidth, closeTo(widened, 1.0));
        expect(settings.saveCalls, greaterThanOrEqualTo(1));

        // Clamp lower bound (>= 180px)
        await tester.drag(resizerFinder, const Offset(-320, 0));
        await tester.pumpAndSettle();
        expect(tester.getSize(sidebarFinder).width, closeTo(180.0, 0.5));

        // Clamp upper bound (<= 380px)
        await tester.drag(resizerFinder, const Offset(500, 0));
        await tester.pumpAndSettle();
        expect(tester.getSize(sidebarFinder).width, closeTo(380.0, 0.5));

        // Double-tap resets back to responsive default width.
        final center = tester.getCenter(resizerFinder);
        await tester.tapAt(center);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(center);
        await tester.pumpAndSettle();
        expect(settings.desktopSidebarWidth, isNull);
        expect(tester.getSize(sidebarFinder).width, closeTo(initialWidth, 0.5));

        // Collapsing sidebar hides the resizer cleanly and settles at 68px.
        await tester.tap(find.byKey(const ValueKey('desktop-toggle-sidebar')));
        await tester.pumpAndSettle();
        expect(tester.getSize(sidebarFinder).width, closeTo(68.0, 0.5));
        expect(resizerFinder, findsNothing);

        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      variant: windows,
    );

    test('AppSettings serializes and clamps desktopSidebarWidth cleanly', () {
      final restored = AppSettings.fromJson({
        'vaultPath': 'C:/notes',
        'desktopSidebarWidth': 296.5,
      });
      expect(restored.desktopSidebarWidth, 296.5);
      expect(restored.toJson()['desktopSidebarWidth'], 296.5);

      final clamped = AppSettings.fromJson({'desktopSidebarWidth': 999});
      expect(clamped.desktopSidebarWidth, 380.0);

      final omitted = AppSettings.fromJson({});
      expect(omitted.desktopSidebarWidth, isNull);
      expect(omitted.toJson().containsKey('desktopSidebarWidth'), isFalse);
    });
  });

  group('PN-BUG-039: Note video storage, HTTP 206 Range streaming & Markdown/HTML roundtrip', () {
    late Directory root;
    late DirectoryVaultFs fs;
    late VaultServer server;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pn039-video-');
      fs = DirectoryVaultFs(root);
      server = VaultServer(fs);
    });

    tearDown(() async {
      await server.stop();
      if (await root.exists()) await root.delete(recursive: true);
    });

    test(
      'NoteVideos saves MP4 bytes/files, VaultServer serves video/mp4 with HTTP 206 Partial Content Range streaming',
      () async {
        final store = NoteVideos(fs, '临床');
        final relFromBytes = await store.addBytes(
          _sampleMp4Bytes,
          fileName: '操作.mp4',
        );
        expect(relFromBytes, startsWith('assets/'));
        expect(relFromBytes, endsWith('.mp4'));
        expect(await fs.exists(store.resolve(relFromBytes)), isTrue);

        // Also verify zero-OOM file copy import path.
        final externalFile = File('${root.path}/external_demo.mp4');
        await externalFile.writeAsBytes(_sampleMp4Bytes);
        final relFromFile = await store.addFromFile(externalFile.path);
        expect(relFromFile, endsWith('.mp4'));
        expect(
          await fs.readBytes(store.resolve(relFromFile)),
          equals(_sampleMp4Bytes),
        );

        // Real loopback HTTP Range verification on VaultServer.
        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = prevOverrides);
        await server.start();
        final url = Uri.parse(server.assetUrl(store.resolve(relFromBytes)));
        final client = HttpClient();
        addTearDown(client.close);

        // 1. Full GET -> 200 OK, video/mp4, Accept-Ranges: bytes
        final fullReq = await client.getUrl(url);
        final fullRes = await fullReq.close();
        final fullBody = await fullRes.fold<List<int>>(
          <int>[],
          (acc, chunk) => acc..addAll(chunk),
        );
        expect(fullRes.statusCode, HttpStatus.ok);
        expect(fullRes.headers.contentType?.mimeType, 'video/mp4');
        expect(fullRes.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');
        expect(fullBody, equals(_sampleMp4Bytes));

        // 2. Partial Range GET -> 206 Partial Content + exact byte slice
        final rangeReq = await client.getUrl(url);
        rangeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=4-15');
        final rangeRes = await rangeReq.close();
        final rangeBody = await rangeRes.fold<List<int>>(
          <int>[],
          (acc, chunk) => acc..addAll(chunk),
        );
        expect(rangeRes.statusCode, HttpStatus.partialContent);
        expect(
          rangeRes.headers.value(HttpHeaders.contentRangeHeader),
          'bytes 4-15/${_sampleMp4Bytes.length}',
        );
        expect(rangeBody, equals(_sampleMp4Bytes.sublist(4, 16)));

        // 3. Out-of-bounds Range -> 416 Range Not Satisfiable
        final badReq = await client.getUrl(url);
        badReq.headers.set(HttpHeaders.rangeHeader, 'bytes=999999-');
        final badRes = await badReq.close();
        await badRes.drain<void>();
        expect(badRes.statusCode, HttpStatus.requestedRangeNotSatisfiable);
      },
    );

    test(
      'VideoBlock roundtrips Markdown <-> HTML without triggering protected mode, preserves layout width & skips video for note coverImage',
      () async {
        const md = '# 换药笔记\n\n![无菌演示.mp4](assets/demo.mp4)\n\n正文说明';
        final parsed = parseMarkdown(md);
        expect(parsed.protected, isFalse);
        expect(parsed.blocks.whereType<VideoBlock>(), hasLength(1));
        final video = parsed.blocks.whereType<VideoBlock>().first;
        expect(video.src, 'assets/demo.mp4');
        expect(video.title, '无菌演示.mp4');

        final html = blocksToHtml(parsed.blocks);
        expect(html, contains('<video '));
        expect(html, contains('data-vault-src="assets/demo.mp4"'));
        expect(html, contains('data-title="无菌演示.mp4"'));

        final editorHtml = htmlForEditor(
          html,
          (vaultSrc) => 'http://127.0.0.1:4321/vault/tok/book/$vaultSrc',
        );
        expect(
          editorHtml,
          contains('src="http://127.0.0.1:4321/vault/tok/book/assets/demo.mp4"'),
        );

        final blocksBack = htmlToBlocks(editorHtml);
        expect(blocksBack.whereType<VideoBlock>(), hasLength(1));
        expect(writeMarkdown(blocksBack), equals(md));

        // NoteImageLayout persists & reapplies <video> display width cleanly.
        final layout = NoteImageLayout(fs, 'note-video-1');
        final resizedHtml = html.replaceFirst(
          'data-vault-src="assets/demo.mp4"',
          'data-vault-src="assets/demo.mp4" data-recording-width="520"',
        );
        await layout.save(resizedHtml);
        final reloadedLayout = NoteImageLayout(fs, 'note-video-1');
        await reloadedLayout.load();
        expect(reloadedLayout.apply(html), contains('data-recording-width="520'));

        // VaultRepository indexing skips .mp4 when extracting coverImage and picks the real image.
        final repo = VaultRepository(fs);
        await repo.init();
        await repo.createNotebook('演示书');
        await fs.writeBytesAtomic('演示书/assets/clip.mp4', _sampleMp4Bytes);
        await fs.writeBytesAtomic('演示书/assets/pic.png', _samplePngBytes);
        final note = await repo.createNote('演示书', title: '视频与图片');
        await repo.saveNote(
          relativePath: note.relativePath,
          expectedHash: '',
          title: '视频与图片',
          html:
              '<video src="assets/clip.mp4" data-vault-src="assets/clip.mp4" data-title="clip.mp4" controls></video>'
              '<img src="assets/pic.png" data-vault-src="assets/pic.png" alt="">',
          starred: false,
          force: true,
        );
        final entries = await repo.entriesIn('演示书');
        final indexed = entries.firstWhere((e) => e.relativePath == note.relativePath);
        expect(indexed.coverImage, '演示书/assets/pic.png');
      },
    );
  });
}
