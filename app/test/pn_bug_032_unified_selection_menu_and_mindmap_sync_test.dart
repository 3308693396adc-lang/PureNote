import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/cloud/cloudglass_vault_sync.dart';
import 'package:recording/cloud/purenote_cloud_backend.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/mindmap/mindmap_models.dart';
import 'package:recording/mindmap/mindmap_store.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/desktop_motion.dart';
import 'package:recording/ui/desktop_workspace.dart';
import 'package:recording/ui/mindmap_page.dart';
import 'package:recording/ui/note_editor_page.dart';
import 'package:recording/ui/pure_sidebar_icons.dart';
import 'package:recording/util/hash.dart';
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

class _FakeDrive extends Fake implements DirectNoteBackend {
  final objects = <String, Uint8List>{};
  void Function()? afterCommit;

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
    objects[path] = Uint8List.fromList(bytes);
    if (path == CloudGlassVaultSync.manifestFileName) {
      afterCommit?.call();
    }
  }

  @override
  Future<int?> notifyRemoteChanged({String? sourceDevice}) async => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);

  group('PN-BUG-032: Unified vertical selection menu & zero redundant bottom capsule', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late _MemSettings settings;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pn-bug-032-sel-');
      final fs = DirectoryVaultFs(root);
      repo = VaultRepository(fs);
      await repo.init();
      library = LibraryController(repo);
      server = VaultServer(fs);
      settings = _MemSettings(root.path);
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
      server.stop();
      library.dispose();
      for (var i = 0; i < 6; i++) {
        if (!root.existsSync()) break;
        try {
          await root.delete(recursive: true);
          break;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    });

    testWidgets(
      '1) NoteEditorPage removes redundant bottom selection capsule on both desktop and mobile while keeping Android native ActionMode callback guard',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        late String notePath;
        await tester.runAsync(() async {
          await repo.createNotebook('呼吸系统');
          final note = await repo.createNote('呼吸系统', title: '通气与换气');
          notePath = note.relativePath;
          await library.refresh();
        });

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: recordingTheme(Brightness.light),
            home: NoteEditorPage(
              library: library,
              host: host,
              relativePath: notePath,
            ),
          ),
        );
        for (var i = 0; i < 60; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
          if (find
              .byKey(const ValueKey('floating-format-toolbar'))
              .evaluate()
              .isNotEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('floating-selection-capsule')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);

        // Verify Android native floating ActionMode menu suppression preserves handles via SilentWebViewActionMode (PN-BUG-035).
        final mainActivity = File(
          'android/app/src/main/kotlin/app/recording/recording/MainActivity.kt',
        ).readAsStringSync();
        expect(mainActivity, contains('onWindowStartingActionMode'));
        expect(mainActivity, contains('setWebViewSelectionMenuGuard'));
        expect(mainActivity, contains('SilentWebViewActionMode'));
        expect(mainActivity, contains('return silentMode'));

        final editorViewSrc = File('lib/editor/editor_view.dart').readAsStringSync();
        expect(editorViewSrc, contains('setWebViewSelectionMenuGuard'));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  group('PN-BUG-033: MindMap sync ancestor continuity, conflict cloning & UI recovery', () {
    late Directory root;
    late DirectoryVaultFs fs;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late _MemSettings settings;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pn-bug-033-mm-');
      fs = DirectoryVaultFs(root);
      repo = VaultRepository(fs);
      await repo.init();
      await repo.createNotebook('呼吸系统');
      library = LibraryController(repo);
      server = VaultServer(fs);
      settings = _MemSettings(root.path);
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
      server.stop();
      library.dispose();
      for (var i = 0; i < 6; i++) {
        if (!root.existsSync()) break;
        try {
          await root.delete(recursive: true);
          break;
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    });

    test(
      '2) MindMapStore records bounded priorRevisions and CloudGlassVaultSync continues autosaves without overwriting or creating corrupt conflict filenames',
      () async {
        final drive = _FakeDrive();
        final store = MindMapStore(fs);
        final sync = CloudGlassVaultSync(fs: fs, backend: drive);

        var doc = await store.create(bookPath: '呼吸系统', title: '呼吸系统');
        final mapPath = MindMapStore.path(doc.id);
        await sync.sync();

        // First autosave committed to remote, but local checkpoint interrupted before finishing.
        doc = await store.save(
          doc.copyWith(
            root: doc.root.addChildTo(
              doc.root.id,
              const MindMapNode(id: 'n1', title: '肺通气'),
            ),
          ),
        );
        final committedRev = doc.revision!;
        var cancelled = false;
        drive.afterCommit = () => cancelled = true;
        await expectLater(
          sync.sync(isCancelled: () => cancelled),
          throwsStateError,
        );
        drive.afterCommit = null;

        // User keeps adding nodes rapidly while local baseline still points to older version.
        doc = await store.save(
          doc.copyWith(
            root: doc.root.addChildTo(
              doc.root.id,
              const MindMapNode(id: 'n2', title: '肺换气'),
            ),
          ),
        );
        doc = await store.save(
          doc.copyWith(
            root: doc.root.addChildTo(
              doc.root.id,
              const MindMapNode(id: 'n3', title: '新分支'),
            ),
          ),
        );
        expect(doc.priorRevisions, contains(committedRev));
        expect(doc.priorRevisions.length, lessThanOrEqualTo(16));

        // Next sync MUST recognize local as strict descendant of remote (zero conflict, zero rollback).
        final report = await sync.sync(
          activeEditingPath: mapPath,
          hasUnsavedDraft: false,
        );
        expect(report.conflictsSaved, 0);

        final afterSync = await store.read(doc.id);
        expect(afterSync, isNotNull);
        expect(afterSync!.revision, doc.revision);
        expect(afterSync.root.findNode('n3')?.title, '新分支');

        // Verify subsequent save from the editor succeeds with zero MindMapSaveConflictError.
        final nextSaved = await store.save(
          doc.copyWith(
            root: doc.root.updateById('n3', (n) => n.copyWith(title: '二氧化碳潴留')),
          ),
        );
        expect(nextSaved.root.findNode('n3')?.title, '二氧化碳潴留');

        // True concurrent independent edit on a peer device -> clones valid UUID copy (zero store issues).
        final peerRoot = await Directory.systemTemp.createTemp('pn-bug-033-peer-');
        addTearDown(() => peerRoot.delete(recursive: true));
        final peerFs = DirectoryVaultFs(peerRoot);
        final peerRepo = VaultRepository(peerFs);
        await peerRepo.init();
        final peerSync = CloudGlassVaultSync(fs: peerFs, backend: drive);
        await peerSync.sync();

        final peerStore = MindMapStore(peerFs);
        final peerDoc = (await peerStore.read(doc.id))!;
        await peerStore.save(
          peerDoc.copyWith(
            root: peerDoc.root.addChildTo(
              peerDoc.root.id,
              const MindMapNode(id: 'peer_branch', title: '手机端新增分支'),
            ),
          ),
        );
        await peerSync.sync();

        // Local independently edits same map before pulling peer update.
        await store.save(
          nextSaved.copyWith(
            root: nextSaved.root.addChildTo(
              nextSaved.root.id,
              const MindMapNode(id: 'pc_branch', title: '电脑端独立分支'),
            ),
          ),
        );
        final conflictReport = await sync.sync();
        expect(conflictReport.conflictsSaved, greaterThanOrEqualTo(1));

        final snap = await store.load();
        expect(snap.issues, isEmpty, reason: 'Conflict cloning must produce valid UUID mind map files');
        expect(snap.maps.length, 2);
        expect(
          snap.maps.any((m) => m.root.findNode('peer_branch') != null),
          isTrue,
        );
        expect(
          snap.maps.any((m) => m.root.findNode('pc_branch') != null),
          isTrue,
        );
      },
    );

    testWidgets(
      '3) MindMapPage registers activeEditingPath, hot-reloads when clean, and resolves real save conflicts cleanly via dialog',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        late MindMapDocument initialDoc;
        await tester.runAsync(() async {
          initialDoc = await library.createMindMap(
            title: '呼吸系统',
            bookPath: '呼吸系统',
          );
          await library.refresh();
        });

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: recordingTheme(Brightness.light),
            home: MindMapPage(
              library: library,
              host: host,
              initialDocument: initialDoc,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Session registers the mind map path for cloud sync protection.
        final mapPath = MindMapStore.path(initialDoc.id);
        expect(host.session.activeEditingPath, mapPath);
        expect(host.session.hasUnsavedChanges?.call(), isFalse);

        // Clean external disk update -> reloadFromDiskIfClean refreshes revision seamlessly.
        late MindMapDocument externallyUpdated;
        await tester.runAsync(() async {
          externallyUpdated = await library.mindMapStore.save(
            initialDoc.copyWith(
              root: initialDoc.root.addChildTo(
                initialDoc.root.id,
                const MindMapNode(id: 'ext1', title: '外部同步节点'),
              ),
            ),
          );
          await host.session.reloadFromDiskIfClean?.call([mapPath]);
        });
        await tester.pumpAndSettle();
        expect(find.text('外部同步节点'), findsOneWidget);

        // Now simulate an UNNOTIFIED conflicting external edit before the user edits locally.
        await tester.runAsync(() async {
          final latestOnDisk = (await library.mindMapStore.read(initialDoc.id))!;
          final externalDiff = latestOnDisk.copyWith(
            root: latestOnDisk.root.addChildTo(
              latestOnDisk.root.id,
              const MindMapNode(id: 'ext2', title: '他端并发节点'),
            ),
            priorRevisions: const [],
          );
          await fs.writeStringAtomic(mapPath, externalDiff.encode());
          expect(sha256Text(externalDiff.encode()), isNot(externallyUpdated.revision));
        });

        // User adds a child node locally -> 350ms autosave detects conflict and opens recovery dialog
        // instead of throwing raw "Bad state: Mind map was changed elsewhere".
        await tester.tap(find.byKey(const ValueKey('mindmap-add-child')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 420));
        for (var i = 0; i < 25; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
          if (find
              .byKey(const ValueKey('mindmap-conflict-dialog'))
              .evaluate()
              .isNotEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('mindmap-conflict-dialog')), findsOneWidget);
        expect(find.textContaining('Bad state:'), findsNothing);

        // Choose "保留我的修改" -> force-saves user's work cleanly.
        await tester.tap(find.byKey(const ValueKey('mindmap-conflict-mine')));
        await tester.pumpAndSettle();
        for (var i = 0; i < 25; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
          if (host.session.hasUnsavedChanges?.call() == false) {
            break;
          }
        }
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('mindmap-conflict-dialog')), findsNothing);
        final savedAfterRecovery = await tester.runAsync(
          () => library.mindMapStore.read(initialDoc.id),
        );
        expect(savedAfterRecovery, isNotNull);
        final titles = savedAfterRecovery!.root.children.map((n) => n.title).toList();
        expect(
          titles,
          anyOf(contains('新分支'), contains('New Branch')),
          reason: 'Expected force-saved root children to contain new branch, got: $titles',
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  group('PN-BUG-034: Zero-Frame-0-relayout sidebar glide & refined Lucide vector sidebar icons', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pn-bug-034-sidebar-');
      repo = VaultRepository(DirectoryVaultFs(root));
      await repo.init();
      await repo.createNotebook('大三上');
      await repo.createNotebook('选题');
      await repo.createNote('大三上', title: '呼吸系统');
      library = LibraryController(repo);
      await library.refresh();
    });

    tearDown(() async {
      library.dispose();
      await root.delete(recursive: true);
    });

    testWidgets(
      '4) Sidebar toggle keeps stage child 100% frozen at pre-click width on Frame 0 and throughout flight, and renders refined PureSidebarIcon vectors',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 720));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final stageWidths = <double>[];
        await tester.pumpWidget(
          MaterialApp(
            theme: recordingTheme(
              Brightness.light,
              accent: 'custom',
              accentHex: '#EC4899',
            ),
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Scaffold(
              body: DesktopWorkspace(
                library: library,
                actions: (search: () {}, assistant: () {}),
                onImport: () {},
                onSettings: () {},
                wrapDrop: ({
                  required String targetPath,
                  required Widget child,
                  Key? dropKey,
                  bool promptBookForRootNote = false,
                }) => KeyedSubtree(key: dropKey, child: child),
                child: LayoutBuilder(
                  builder: (_, constraints) {
                    stageWidths.add(constraints.maxWidth);
                    return const ColoredBox(color: Colors.transparent);
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Verify all sidebar icons use refined PureSidebarIcon + DesktopSidebarToggleGlyph.
        expect(find.byType(PureSidebarIcon), findsAtLeastNWidgets(6));
        expect(find.byType(DesktopSidebarToggleGlyph), findsOneWidget);

        final initialStageWidth = stageWidths.last;
        stageWidths.clear();

        // Tap collapse: Frame 0 and EVERY in-flight frame must NOT relayout child to target width!
        await tester.tap(find.byKey(const ValueKey('desktop-toggle-sidebar')));
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 24));
          for (final w in stageWidths) {
            expect(
              w,
              closeTo(initialStageWidth, 0.5),
              reason: 'Stage child must stay frozen at pre-click width during collapse flight',
            );
          }
        }
        await tester.pumpAndSettle();
        final collapsedStageWidth = stageWidths.last;
        expect(collapsedStageWidth, greaterThan(initialStageWidth + 100));

        // Tap expand: Frame 0 and EVERY in-flight frame must stay frozen at collapsedStageWidth!
        stageWidths.clear();
        await tester.tap(find.byKey(const ValueKey('desktop-toggle-sidebar')));
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 24));
          for (final w in stageWidths) {
            expect(
              w,
              closeTo(collapsedStageWidth, 0.5),
              reason: 'Stage child must stay frozen at pre-click width during expand flight',
            );
          }
        }
        await tester.pumpAndSettle();
        expect(stageWidths.last, closeTo(initialStageWidth, 0.5));
        expect(tester.takeException(), isNull);
      },
      variant: windows,
    );
  });
}
