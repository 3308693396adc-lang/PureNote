import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/cloud/direct/direct_credentials_store.dart';
import 'package:recording/cloud/purecloud_realtime_sync.dart';
import 'package:recording/cloud/purenote_cloud_backend.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/main.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/theme/glass_surface.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _MemSettings extends AppSettings {
  _MemSettings(String vaultPath)
    : super(
        vaultPath: vaultPath,
        language: 'zh',
        theme: 'light',
        pureNoteSyncMode: 'webdav',
      );

  @override
  Future<void> save() async {}
}

class _MemSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;

  @override
  Future<void> write(String? next) async {}
}

class _InMemoryDirectStore extends DirectCredentialsStore {
  _InMemoryDirectStore(this._bundle);

  DirectCloudCredentialsBundle _bundle;

  @override
  Future<DirectCloudCredentialsBundle> load({bool forceReload = false}) async =>
      _bundle;

  @override
  Future<void> save(DirectCloudCredentialsBundle bundle) async {
    _bundle = bundle;
  }
}

class _ControllableCloudBackend implements PureNoteCloudBackend {
  _ControllableCloudBackend({
    required this.files,
    required this.onReadStarted,
    required this.readGate,
  });

  final Map<String, Uint8List> files;
  final VoidCallback onReadStarted;
  final Completer<void> Function()? readGate;

  @override
  PureNoteSyncMode get mode => PureNoteSyncMode.webdav;

  @override
  String get displaySyncPath => '/Pure Series/PureNote';

  @override
  String get syncRootId => 'webdav:https://sync.example.test/dav';

  @override
  Future<PureNoteBackendStatus> probeAndEnsurePureSeriesTree({
    bool ensureTree = true,
  }) async {
    if (ensureTree) {
      onReadStarted();
      final gate = readGate?.call();
      if (gate != null && !gate.isCompleted) {
        await gate.future;
      }
    }
    return const PureNoteBackendStatus(
      mode: PureNoteSyncMode.webdav,
      reachable: true,
      displayPath: '/Pure Series/PureNote',
      accountName: 'test-user',
      message: 'ok',
    );
  }

  @override
  Future<Uint8List?> readNoteFileBytes(
    String relativePath, {
    bool Function()? isCancelled,
  }) async {
    return files[relativePath];
  }

  @override
  Future<void> writeNoteFileBytes(String relativePath, List<int> bytes) async {
    files[relativePath] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> deleteNoteFile(String relativePath) async {
    files.remove(relativePath);
  }

  @override
  Future<int?> notifyRemoteChanged({String? sourceDevice}) async => null;

  @override
  void close() {}
}

int _ch(double unit) => (unit * 255.0).round().clamp(0, 255);

Color _hex(String raw) {
  final clean = raw.replaceFirst('#', '').toUpperCase();
  return Color(int.parse('FF$clean', radix: 16));
}

void _expectColorNear(Color actual, String expectedHex, String label) {
  final expected = _hex(expectedHex);
  final dr = (_ch(actual.r) - _ch(expected.r)).abs();
  final dg = (_ch(actual.g) - _ch(expected.g)).abs();
  final db = (_ch(actual.b) - _ch(expected.b)).abs();
  expect(
    dr <= 1 && dg <= 1 && db <= 1,
    isTrue,
    reason:
        '$label mismatch: actual=${PureThemeTokens.formatHexColor(actual)}, expected=$expectedHex (delta=($dr,$dg,$db))',
  );
}

double _rgbDistance(Color a, Color b) {
  final dr = (_ch(a.r) - _ch(b.r)).toDouble();
  final dg = (_ch(a.g) - _ch(b.g)).toDouble();
  final db = (_ch(a.b) - _ch(b.b)).toDouble();
  return math.sqrt(dr * dr + dg * dg + db * db);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group(
    'PN-BUG-005: Background sync exit freedom, drag feedback fidelity, Recent cleanup & unified Pure Series appearance/theme',
    () {
      late Directory root;
      late VaultRepository repo;
      late LibraryController library;
      late VaultServer server;
      late _MemSettings settings;

      setUp(() async {
        root = await Directory.systemTemp.createTemp('pn_bug_005_test_');
        final fs = DirectoryVaultFs(root);
        repo = VaultRepository(fs);
        await repo.init();
        library = LibraryController(repo);
        server = VaultServer(fs);
        settings = _MemSettings(root.path);
      });

      tearDown(() async {
        await server.stop();
        library.dispose();
        for (var i = 0; i < 6; i++) {
          if (!root.existsSync()) break;
          try {
            await root.delete(recursive: true);
            break;
          } on FileSystemException {
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
        }
      });

      Future<void> setViewport(WidgetTester tester, Size size) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = size;
        await tester.binding.setSurfaceSize(size);
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });
      }

      Widget wrapApp(
        Widget home, {
        Locale locale = const Locale('zh', 'CN'),
        ThemeData? theme,
      }) {
        return MaterialApp(
          locale: locale,
          supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: theme ?? recordingTheme(Brightness.light),
          home: home,
        );
      }

      testWidgets(
        'PN-019 silent task exposes progress, account actions and cancellation',
        (tester) async {
          await setViewport(tester, const Size(400, 860));
          await tester.runAsync(() async {
            await repo.createNotebook('ECMO-RAFT');
            await repo.createNote('ECMO-RAFT', title: '同步验证笔记');
            await library.refresh();
          });

          final remoteFiles = <String, Uint8List>{};
          final syncGate = Completer<void>();
          var readHitCount = 0;

          final credsStore = _InMemoryDirectStore(
            const DirectCloudCredentialsBundle(
              webdav: WebDavDirectCredentials(
                baseUrl: 'https://sync.example.test/dav',
                username: 'tester',
                password: 'secret',
              ),
            ),
          );

          final syncSvc = PureCloudRealtimeSyncService(
            libraryProvider: () => library,
            settings: settings,
            directCredentialsStore: credsStore,
            directBackendFactory: (mode, creds) => _ControllableCloudBackend(
              files: remoteFiles,
              onReadStarted: () => readHitCount++,
              readGate: () => syncGate,
            ),
          );

          final host = AppHost(
            library: library,
            openAi: () {},
            themeMode: ThemeMode.light,
            setThemeMode: (_) {},
            settings: settings,
            secrets: _MemSecrets(),
            server: server,
            pureCloudSync: syncSvc,
            onSettingsChanged: () async {},
          );
          addTearDown(() {
            syncSvc.dispose();
            host.dispose();
          });

          await tester.pumpWidget(
            wrapApp(AppShell(library: library, host: host)),
          );
          await tester.pumpAndSettle();

          // Open Settings from Home
          await tester.tap(find.byKey(const ValueKey('top-settings-btn')));
          await tester.pumpAndSettle();
          expect(find.byType(SettingsPage), findsOneWidget);

          await tester.scrollUntilVisible(
            find.byKey(const ValueKey('purecloud-sync-now-btn')), 180,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.byKey(const ValueKey('restore-missing-drive-files')), findsOneWidget);
          late Future<Object?> running;
          await tester.runAsync(() async {
            running = syncSvc.syncNow(silent: true);
            for (var i = 0; i < 80 && readHitCount == 0; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 15));
            }
          });
          await tester.pump();
          await tester.pump(const Duration(milliseconds:100));
          expect(readHitCount, greaterThan(0));
          expect(syncSvc.isSilentSyncing, isTrue);
          expect(find.byKey(const ValueKey('drive-stage-progress')), findsOneWidget);
          expect(find.textContaining('tester'), findsOneWidget);
          expect(find.textContaining('准备云端'), findsOneWidget);
          expect(tester.widget<TextButton>(find.byKey(const ValueKey('direct-cloud-sharecode-btn'))).onPressed,isNotNull);
          expect(tester.widget<TextButton>(find.widgetWithText(TextButton,'更换账号')).onPressed,isNotNull);
          expect(find.text('立即同步'), findsNothing);
          await tester.ensureVisible(find.text('取消同步'));
          await tester.tap(find.text('取消同步'));
          await tester.runAsync(() async { expect(await running.timeout(const Duration(seconds:2)), isNull); });
          await tester.pump();
          await tester.pump(const Duration(milliseconds:200));
          expect(syncSvc.isSyncing, isFalse);

          expect(find.text('立即同步'), findsOneWidget);
          expect(find.byKey(const ValueKey('drive-stage-progress')), findsNothing);
          syncGate.complete();
          await tester.pump(const Duration(seconds:2));
          expect(remoteFiles,isEmpty);
          expect(syncSvc.lastSyncedAt,isNull);
          expect(syncSvc.isSyncing,isFalse);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );

      testWidgets(
        '1) Manual sync runs in app-level background: SettingsPage stays poppable, Home has zero spinners, re-entering Settings shows live progress & completion',
        (tester) async {
          await setViewport(tester, const Size(400, 860));
          await tester.runAsync(() async {
            await repo.createNotebook('ECMO-RAFT');
            await repo.createNote('ECMO-RAFT', title: '同步验证笔记');
            await library.refresh();
          });

          final remoteFiles = <String, Uint8List>{};
          final syncGate = Completer<void>();
          var readHitCount = 0;

          final credsStore = _InMemoryDirectStore(
            const DirectCloudCredentialsBundle(
              webdav: WebDavDirectCredentials(
                baseUrl: 'https://sync.example.test/dav',
                username: 'tester',
                password: 'secret',
              ),
            ),
          );

          final syncSvc = PureCloudRealtimeSyncService(
            libraryProvider: () => library,
            settings: settings,
            directCredentialsStore: credsStore,
            directBackendFactory: (mode, creds) => _ControllableCloudBackend(
              files: remoteFiles,
              onReadStarted: () => readHitCount++,
              readGate: () => syncGate,
            ),
          );

          final host = AppHost(
            library: library,
            openAi: () {},
            themeMode: ThemeMode.light,
            setThemeMode: (_) {},
            settings: settings,
            secrets: _MemSecrets(),
            server: server,
            pureCloudSync: syncSvc,
            onSettingsChanged: () async {},
          );
          addTearDown(() {
            syncSvc.dispose();
            host.dispose();
          });

          await tester.pumpWidget(
            wrapApp(AppShell(library: library, host: host)),
          );
          await tester.pumpAndSettle();

          // Open Settings from Home
          await tester.tap(find.byKey(const ValueKey('top-settings-btn')));
          await tester.pumpAndSettle();
          expect(find.byType(SettingsPage), findsOneWidget);

          // Scroll to Sync Now button and trigger manual sync
          final syncBtn = find.byKey(const ValueKey('purecloud-sync-now-btn'));
          await tester.scrollUntilVisible(
            syncBtn,
            180,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pump();
          await tester.tap(syncBtn);
          await tester.pump();
          await tester.runAsync(() async {
            for (var i = 0; i < 80 && readHitCount == 0; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 15));
            }
          });
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          // Verify sync is actively running in background without locking page
          expect(syncSvc.isManualSyncing, isTrue);
          expect(readHitCount, greaterThanOrEqualTo(1));
          expect(find.text('同步中…'), findsOneWidget);
          expect(find.byType(LinearProgressIndicator), findsOneWidget);
          expect(
            find.byKey(const ValueKey('settings-sync-progress-text')),
            findsOneWidget,
          );

          final popScope = tester.widget<PopScope>(
            find.descendant(
              of: find.byType(SettingsPage),
              matching: find.byType(PopScope),
            ),
          );
          expect(popScope.canPop, isTrue);
          expect(
            find.descendant(
              of: find.byType(SettingsPage),
              matching: find.byWidgetPredicate(
                (w) => w is AbsorbPointer && w.absorbing,
              ),
            ),
            findsNothing,
          );

          // User taps top-left Back button while sync is STILL running -> exits immediately!
          await tester.tap(find.byType(BackButton));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          expect(find.byType(SettingsPage), findsNothing);
          expect(find.byType(AppShell), findsOneWidget);
          // Background sync must NOT be cancelled on exit
          expect(syncSvc.isManualSyncing, isTrue);
          // Home must remain 100% free of sync spinners or persistent banners
          expect(find.byType(CircularProgressIndicator), findsNothing);
          expect(find.byType(LinearProgressIndicator), findsNothing);
          expect(find.byKey(const ValueKey('top-sync-status-pill')), findsNothing);

          // Re-enter Settings while sync is still running -> live progress resumes automatically
          await tester.tap(find.byKey(const ValueKey('top-settings-btn')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.byType(SettingsPage), findsOneWidget);
          await tester.scrollUntilVisible(
            find.byKey(const ValueKey('purecloud-sync-now-btn')),
            180,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pump();
          expect(syncSvc.isManualSyncing, isTrue);
          expect(find.text('同步中…'), findsOneWidget);
          expect(find.byType(LinearProgressIndicator), findsOneWidget);

          // Exit again, let background sync finish while user is on Home -> zero exceptions!
          await tester.tap(find.byType(BackButton));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.byType(SettingsPage), findsNothing);

          syncGate.complete();
          for (var i = 0; i < 120 && syncSvc.isSyncing; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 25)),
            );
            await tester.pump(const Duration(milliseconds: 30));
          }
          await tester.pumpAndSettle();

          expect(syncSvc.isSyncing, isFalse);
          expect(syncSvc.lastReport, isNotNull);
          expect(syncSvc.lastSyncedAt, isNotNull);
          expect(remoteFiles.isNotEmpty, isTrue);
          expect(tester.takeException(), isNull);

          // Re-enter Settings after background completion -> shows synced summary & Ready button
          await tester.tap(find.byKey(const ValueKey('top-settings-btn')));
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.byKey(const ValueKey('purecloud-sync-now-btn')),
            180,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          expect(find.text('立即同步'), findsOneWidget);
          expect(find.textContaining('已同步'), findsWidgets);
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        },
      );

      testWidgets(
        '2) Long-press drag feedback preserves full row width, two-line layout (title + subtitle + menu dots) and never collapses into narrow single-line pill',
        (tester) async {
          await setViewport(tester, const Size(390, 844));
          await tester.runAsync(() async {
            await repo.createNotebook('English');
            await repo.createNotebook('ECMO-RAFT');
            await repo.toggleBookStar('ECMO-RAFT');
            await repo.createNote('ECMO-RAFT', title: '肺保护通气');
            await library.createMindMap(
              title: 'ECMO-RAFT 导图',
              bookPath: 'ECMO-RAFT',
            );
            await library.refresh();
          });

          final host = AppHost(
            library: library,
            openAi: () {},
            themeMode: ThemeMode.light,
            setThemeMode: (_) {},
            settings: settings,
            secrets: _MemSecrets(),
            server: server,
            onSettingsChanged: () async {},
          );
          addTearDown(host.dispose);

          await tester.pumpWidget(
            MaterialApp(
              locale: const Locale('zh', 'CN'),
              supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              theme: recordingTheme(
                Brightness.light,
              ).copyWith(platform: TargetPlatform.android),
              home: AppShell(library: library, host: host),
            ),
          );
          await tester.pumpAndSettle();

          final rowFinder = find.ancestor(
            of: find.text('ECMO-RAFT'),
            matching: find.byType(CloudGlassRowTile),
          );
          expect(rowFinder, findsOneWidget);
          final originalRect = tester.getRect(rowFinder);
          expect(originalRect.width, greaterThan(320.0));
          expect(originalRect.height, greaterThan(56.0));

          // Start long-press drag on ECMO-RAFT row
          final gesture = await tester.startGesture(originalRect.center);
          await tester.pump(const Duration(milliseconds: 420));
          await gesture.moveBy(const Offset(0, 64));
          await tester.pump(const Duration(milliseconds: 180));

          final feedbackFinder = find.byKey(
            const ValueKey('library-drag-feedback-ECMO-RAFT'),
          );
          expect(feedbackFinder, findsOneWidget);
          final feedbackRect = tester.getRect(feedbackFinder);

          // Feedback preserves original row width (scaled by 1.02) and two-line height
          expect(
            feedbackRect.width,
            greaterThanOrEqualTo(originalRect.width - 4.0),
          );
          expect(
            feedbackRect.height,
            greaterThanOrEqualTo(originalRect.height - 4.0),
          );

          // Feedback contains complete two-line row content: title, subtitle ('1 脑图'), star & menu dots
          expect(
            find.descendant(
              of: feedbackFinder,
              matching: find.text('ECMO-RAFT'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: feedbackFinder,
              matching: find.textContaining('1 脑图'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: feedbackFinder,
              matching: find.byIcon(Icons.more_horiz_rounded),
            ),
            findsOneWidget,
          );
          // Must NOT fall back to the legacy narrow icon pill
          expect(
            find.descendant(
              of: feedbackFinder,
              matching: find.byIcon(Icons.menu_book_outlined),
            ),
            findsNothing,
          );

          await gesture.cancel();
          await tester.pumpAndSettle();
          expect(feedbackFinder, findsNothing);
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        },
      );

      testWidgets(
        '3) Recent tab has zero New Quick Note button or FAB in both populated and empty states (desktop & mobile), while Quick tab keeps it',
        (tester) async {
          final host = AppHost(
            library: library,
            openAi: () {},
            themeMode: ThemeMode.light,
            setThemeMode: (_) {},
            settings: settings,
            secrets: _MemSecrets(),
            server: server,
            onSettingsChanged: () async {},
          );
          addTearDown(host.dispose);

          Future<void> switchSectionAndSettle(
            String tabKey,
            String expectedSection, {
            bool Function()? extraReady,
          }) async {
            var notified = false;
            void onNotify() {
              if (library.section == expectedSection && !library.loading) {
                notified = true;
              }
            }

            library.addListener(onNotify);
            try {
              await tester.tap(find.byKey(ValueKey(tabKey)));
              await tester.pump();
              for (
                var i = 0;
                i < 100 &&
                    !(notified && (extraReady == null || extraReady()));
                i++
              ) {
                await tester.runAsync(
                  () => Future<void>.delayed(const Duration(milliseconds: 15)),
                );
                await tester.pump(const Duration(milliseconds: 20));
              }
            } finally {
              library.removeListener(onNotify);
            }
            await tester.pumpAndSettle();
          }

          // 3a. Empty vault on desktop (1280x820)
          await setViewport(tester, const Size(1280, 820));
          await tester.runAsync(() => library.refresh());
          await tester.pumpWidget(
            wrapApp(AppShell(library: library, host: host)),
          );
          await tester.pumpAndSettle();

          await switchSectionAndSettle('home-tab-recent', 'recent');
          expect(library.section, 'recent');
          expect(find.text('新建速记'), findsNothing);
          expect(find.byTooltip('新建速记'), findsNothing);

          // Quick Notes tab still exposes New Quick Note
          await switchSectionAndSettle('home-tab-quick', 'quick');
          expect(library.section, 'quick');
          expect(find.text('新建速记'), findsWidgets);

          // 3b. Populated vault on desktop & mobile (390x844)
          await tester.runAsync(() async {
            await repo.createNotebook('临床笔记');
            await repo.createNote('临床笔记', title: '查房摘要');
            await library.refresh();
          });

          await switchSectionAndSettle(
            'home-tab-recent',
            'recent',
            extraReady: () => library.entries.any((e) => e.title == '查房摘要'),
          );
          expect(find.text('查房摘要'), findsOneWidget);
          expect(find.text('新建速记'), findsNothing);
          expect(find.byTooltip('新建速记'), findsNothing);

          // Mobile viewport check: Recent hides New Quick Note & FAB; Books keeps FAB
          await setViewport(tester, const Size(390, 844));
          await tester.pumpAndSettle();
          expect(library.section, 'recent');
          expect(find.text('查房摘要'), findsOneWidget);
          expect(find.text('新建速记'), findsNothing);
          expect(find.byTooltip('新建速记'), findsNothing);
          expect(find.byKey(const ValueKey('home-fab-add')), findsNothing);

          await switchSectionAndSettle('home-tab-books', 'all');
          expect(find.byKey(const ValueKey('home-fab-add')), findsOneWidget);
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        },
      );

      test(
        '4) PureThemeTokens matches Pure Series Spec v1.0 §3 & §4.6 tables (<= 1/255 delta), WCAG contrast, custom colors & legacy migration',
        () {
          // Strict §3 order, IDs, Chinese labels & exact HEX
          expect(
            kPureAccentPresets.map((p) => (p.id, p.zhLabel, p.hex)).toList(),
            const [
              ('obsidian', '黑色', '#09090B'),
              ('glacier', '蓝色', '#2563EB'),
              ('aurora', '青色', '#0284C7'),
              ('lavender', '紫色', '#6366F1'),
              ('emerald', '绿色', '#10B981'),
              ('amber', '橙色', '#F59E0B'),
            ],
          );

          // §4.6 Light Mode exact table verification
          const lightSpec = <String, Map<String, String>>{
            'obsidian': {
              'accent': '#141923',
              'onAccent': '#FFFFFF',
              'accentText': '#141923',
              'canvasTop': '#E2E4E7',
              'canvasMid': '#EBECEE',
              'canvasBottom': '#F2F3F4',
              'auroraA': '#C7CBD1',
              'auroraB': '#D3D4D9',
              'auroraC': '#D0D4D8',
              'cardTop': '#FDFEFE',
              'cardBottom': '#FAFAFB',
              'iconTrayBg': '#F5F5F6',
              'refractRgb': '#C1C5CD',
            },
            'glacier': {
              'accent': '#2563EB',
              'onAccent': '#FFFFFF',
              'accentText': '#1556E5',
              'canvasTop': '#C2D2F5',
              'canvasMid': '#D5DFF6',
              'canvasBottom': '#E2F2F8',
              'auroraA': '#80A3EF',
              'auroraB': '#A197ED',
              'auroraC': '#91D3EE',
              'cardTop': '#F5F8FE',
              'cardBottom': '#E5ECFB',
              'iconTrayBg': '#DCE5FA',
              'refractRgb': '#7A9EEB',
            },
            'aurora': {
              'accent': '#0284C7',
              'onAccent': '#FFFFFF',
              'accentText': '#04689C',
              'canvasTop': '#BFE4F8',
              'canvasMid': '#D3ECF8',
              'canvasBottom': '#E1F9F8',
              'auroraA': '#7ACBF5',
              'auroraB': '#93A8F1',
              'auroraC': '#8CF3ED',
              'cardTop': '#F5FBFE',
              'cardBottom': '#E3F4FC',
              'iconTrayBg': '#DBF0FB',
              'refractRgb': '#75C6F0',
            },
            'lavender': {
              'accent': '#6366F1',
              'onAccent': '#FFFFFF',
              'accentText': '#474AEE',
              'canvasTop': '#C2C3F5',
              'canvasMid': '#D4D5F7',
              'canvasBottom': '#E2EBF8',
              'auroraA': '#8082F0',
              'auroraB': '#BA97ED',
              'auroraC': '#90B8EE',
              'cardTop': '#F5F6FE',
              'cardBottom': '#E5E5FB',
              'iconTrayBg': '#DCDDFA',
              'refractRgb': '#7A7DEB',
            },
            'emerald': {
              'accent': '#10B981',
              'onAccent': '#0B101B',
              'accentText': '#0A714F',
              'canvasTop': '#C1F5E4',
              'canvasMid': '#D4F7EB',
              'canvasBottom': '#E2F8E8',
              'auroraA': '#7FF0CB',
              'auroraB': '#97E4ED',
              'auroraC': '#90EEA9',
              'cardTop': '#F5FEFB',
              'cardBottom': '#E4FBF4',
              'iconTrayBg': '#DCFAF0',
              'refractRgb': '#7AEBC6',
            },
            'amber': {
              'accent': '#F59E0B',
              'onAccent': '#0B101B',
              'accentText': '#8A5806',
              'canvasTop': '#F8E3BF',
              'canvasMid': '#F8EAD3',
              'canvasBottom': '#F9E7E1',
              'auroraA': '#F5C77A',
              'auroraB': '#EBF193',
              'auroraC': '#F3A38C',
              'cardTop': '#FEFBF5',
              'cardBottom': '#FCF3E3',
              'iconTrayBg': '#FBEFDB',
              'refractRgb': '#F0C275',
            },
          };

          // §4.6 Dark Mode exact table verification
          const darkSpec = <String, Map<String, String>>{
            'obsidian': {
              'accent': '#F1F5FF',
              'onAccent': '#0B101B',
              'accentText': '#F1F5FF',
              'canvasTop': '#0B0C0D',
              'canvasMid': '#111214',
              'canvasBottom': '#17191A',
              'auroraA': '#42464C',
              'auroraB': '#3A3B41',
              'auroraC': '#373B3E',
              'cardTop': '#202228',
              'cardBottom': '#101217',
              'iconTrayBg': '#191B20',
              'refractRgb': '#B8C0CE',
            },
            'glacier': {
              'accent': '#6793F1',
              'onAccent': '#0B101B',
              'accentText': '#9CB8F6',
              'canvasTop': '#090E19',
              'canvasMid': '#0E1422',
              'canvasBottom': '#13242A',
              'auroraA': '#1E52C2',
              'auroraB': '#3524B2',
              'auroraC': '#207CA1',
              'cardTop': '#1F293E',
              'cardBottom': '#101828',
              'iconTrayBg': '#14223D',
              'refractRgb': '#5A85E2',
            },
            'aurora': {
              'accent': '#0C9DE8',
              'onAccent': '#0B101B',
              'accentText': '#5EC3F7',
              'canvasTop': '#08141A',
              'canvasMid': '#0D1C23',
              'canvasBottom': '#122C2A',
              'auroraA': '#158DCB',
              'auroraB': '#1C40BA',
              'auroraC': '#1AA8A0',
              'cardTop': '#1E303F',
              'cardBottom': '#101D29',
              'iconTrayBg': '#132E3F',
              'refractRgb': '#53B6E9',
            },
            'lavender': {
              'accent': '#888BF4',
              'onAccent': '#0B101B',
              'accentText': '#B1B3F8',
              'canvasTop': '#090919',
              'canvasMid': '#0E0E22',
              'canvasBottom': '#131D2A',
              'auroraA': '#1E21C3',
              'auroraB': '#5F24B3',
              'auroraC': '#2057A2',
              'cardTop': '#1F233E',
              'cardBottom': '#101328',
              'iconTrayBg': '#14173D',
              'refractRgb': '#5A5DE2',
            },
            'emerald': {
              'accent': '#10B981',
              'onAccent': '#0B101B',
              'accentText': '#12D292',
              'canvasTop': '#091914',
              'canvasMid': '#0D221C',
              'canvasBottom': '#132A19',
              'auroraA': '#1DC38C',
              'auroraB': '#23A4B3',
              'auroraC': '#20A243',
              'cardTop': '#1F3836',
              'cardBottom': '#102223',
              'iconTrayBg': '#143932',
              'refractRgb': '#5AE3B5',
            },
            'amber': {
              'accent': '#F59E0B',
              'onAccent': '#0B101B',
              'accentText': '#F4AA2C',
              'canvasTop': '#1A1308',
              'canvasMid': '#231B0D',
              'canvasBottom': '#2C1812',
              'auroraA': '#CB8715',
              'auroraB': '#B0BA1C',
              'auroraC': '#A83A1A',
              'cardTop': '#363027',
              'cardBottom': '#211D18',
              'iconTrayBg': '#392D1A',
              'refractRgb': '#E9B153',
            },
          };

          void verifyTable(
            Brightness brightness,
            Map<String, Map<String, String>> table,
          ) {
            for (final preset in kPureAccentPresets) {
              final spec = table[preset.id]!;
              final theme = recordingTheme(brightness, accent: preset.id);
              final tokens = theme.extension<PaperPalette>()!.tokens;
              final tag = '${brightness.name}.${preset.id}';
              _expectColorNear(tokens.accent, spec['accent']!, '$tag.accent');
              _expectColorNear(
                tokens.onAccent,
                spec['onAccent']!,
                '$tag.onAccent',
              );
              _expectColorNear(
                tokens.accentText,
                spec['accentText']!,
                '$tag.accentText',
              );
              _expectColorNear(
                tokens.canvasTop,
                spec['canvasTop']!,
                '$tag.canvasTop',
              );
              _expectColorNear(
                tokens.canvasMid,
                spec['canvasMid']!,
                '$tag.canvasMid',
              );
              _expectColorNear(
                tokens.canvasBottom,
                spec['canvasBottom']!,
                '$tag.canvasBottom',
              );
              _expectColorNear(
                tokens.auroraA,
                spec['auroraA']!,
                '$tag.auroraA',
              );
              _expectColorNear(
                tokens.auroraB,
                spec['auroraB']!,
                '$tag.auroraB',
              );
              _expectColorNear(
                tokens.auroraC,
                spec['auroraC']!,
                '$tag.auroraC',
              );
              _expectColorNear(
                tokens.surfaceCardTopSolid,
                spec['cardTop']!,
                '$tag.cardTop',
              );
              _expectColorNear(
                tokens.surfaceCardBottomSolid,
                spec['cardBottom']!,
                '$tag.cardBottom',
              );
              _expectColorNear(
                tokens.iconTrayBg,
                spec['iconTrayBg']!,
                '$tag.iconTrayBg',
              );
              _expectColorNear(
                tokens.refractRgb,
                spec['refractRgb']!,
                '$tag.refractRgb',
              );
            }
          }

          verifyTable(Brightness.light, lightSpec);
          verifyTable(Brightness.dark, darkSpec);

          // Verify 6 presets + 2 custom colors (Sakura Pink #EC4899 & Lemon Yellow #FACC15)
          final allColors = <String, (String id, String hex)>{
            for (final p in kPureAccentPresets) p.id: (p.id, ''),
            'sakura': ('custom', 'EC4899'),
            'lemon': ('custom', 'FACC15'),
          };
          for (final brightness in Brightness.values) {
            final obsidianTokens = recordingTheme(
              brightness,
              accent: 'obsidian',
            ).extension<PaperPalette>()!.tokens;
            final glacierTokens = recordingTheme(
              brightness,
              accent: 'glacier',
            ).extension<PaperPalette>()!.tokens;

            // Obsidian vs Glacier must have clearly distinct canvas & aurora glow
            expect(
              _rgbDistance(obsidianTokens.auroraA, glacierTokens.auroraA),
              greaterThan(60.0),
            );
            expect(
              _rgbDistance(obsidianTokens.canvasTop, glacierTokens.canvasTop),
              greaterThan(brightness == Brightness.light ? 25.0 : 8.0),
            );

            for (final entry in allColors.entries) {
              final tokens = recordingTheme(
                brightness,
                accent: entry.value.$1,
                accentHex: entry.value.$2,
              ).extension<PaperPalette>()!.tokens;

              expect(
                PureThemeTokens.contrastRatio(tokens.onAccent, tokens.accent),
                greaterThanOrEqualTo(4.05),
                reason: '${brightness.name}.${entry.key} button contrast',
              );
              expect(
                PureThemeTokens.contrastRatio(
                  tokens.accentText,
                  tokens.surfaceCardTopSolid,
                ),
                greaterThanOrEqualTo(4.5),
                reason: '${brightness.name}.${entry.key} card text contrast',
              );
              expect(
                PureThemeTokens.contrastRatio(
                  tokens.accentText,
                  tokens.iconTrayBg,
                ),
                greaterThanOrEqualTo(4.5),
                reason: '${brightness.name}.${entry.key} icon tray contrast',
              );
            }
          }

          // Lemon yellow auto-adjusts brightness in light mode
          final lemonLight = PureThemeTokens.derive(
            const Color(0xFFFACC15),
            Brightness.light,
          );
          expect(lemonLight.autoAdjustedLight, isTrue);

          // Legacy storage compatibility (zero data loss)
          final migratedMono = AppSettings.fromJson({
            'accent': 'mono',
            'paperThemeVersion': 3,
          });
          expect(migratedMono.accent, 'obsidian');

          final keptCoralAmber = AppSettings.fromJson({
            'accent': 'amber',
            'paperThemeVersion': 4,
          });
          expect(keptCoralAmber.accent, 'amber');

          final legacyWarmPaper = AppSettings.fromJson({
            'accent': 'amber',
            'paperThemeVersion': 2,
          });
          expect(legacyWarmPaper.accent, 'obsidian');

          final preservedCustom = AppSettings.fromJson({
            'accent': 'custom',
            'accentHex': 'EC4899',
            'paperThemeVersion': 3,
          });
          expect(preservedCustom.accent, 'custom');
          expect(preservedCustom.accentHex, 'EC4899');
        },
      );

      testWidgets(
        '5) Settings appearance UI matches PureCloud benchmark (3x2 centered swatches, custom hex picker) and switching colors updates live canvas/cards/accent across light & dark',
        (tester) async {
          await setViewport(tester, const Size(390, 844));
          final appLibrary = LibraryController(repo);
          await tester.pumpWidget(
            RecordingApp(
              settings: settings,
              library: appLibrary,
              server: server,
              secrets: _MemSecrets(),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 80));

          await tester.tap(find.byKey(const ValueKey('top-settings-btn')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.byType(SettingsPage), findsOneWidget);

          // Verify benchmark section headings, refresh badge & custom button
          expect(find.text('外观模式'), findsNothing);
          expect(find.text('切换浅色冰川极光与深色黑曜液态水晶'), findsNothing);
          expect(find.textContaining('切换全局光感'), findsNothing);
          expect(find.text('浅色'), findsOneWidget);
          expect(find.text('深色'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('settings-refresh-rate-label')),
            findsOneWidget,
          );
          expect(find.text('主题色'), findsNothing);
          expect(tester.getCenter(find.text('外观')).dy,
              closeTo(tester.getCenter(find.byKey(const ValueKey('settings-accent-custom-btn'))).dy, 2));
          expect(tester.getBottomLeft(find.byKey(const ValueKey('settings-accent-palette-card'))).dy,
              lessThan(tester.getTopLeft(find.text('浅色')).dy));
          expect(
            find.byKey(const ValueKey('settings-accent-custom-btn')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('settings-accent-palette-card')),
            findsOneWidget,
          );

          // Verify 3x2 centered grid layout & all 6 Chinese labels in exact order
          final swatchRects = <Rect>[];
          for (final preset in kPureAccentPresets) {
            final swatch = find.byKey(
              ValueKey('settings-accent-dot-${preset.id}'),
            );
            expect(swatch, findsOneWidget);
            expect(
              find.descendant(of: swatch, matching: find.text(preset.zhLabel)),
              findsOneWidget,
            );
            swatchRects.add(tester.getRect(swatch));
          }
          // Row 1 (0,1,2) share horizontal row, left-to-right; Row 2 (3,4,5) below Row 1
          expect(swatchRects[1].top, closeTo(swatchRects[0].top, 2.0));
          expect(swatchRects[2].top, closeTo(swatchRects[0].top, 2.0));
          expect(swatchRects[0].left, lessThan(swatchRects[1].left));
          expect(swatchRects[1].left, lessThan(swatchRects[2].left));
          expect(swatchRects[3].top, greaterThan(swatchRects[0].bottom));
          expect(swatchRects[4].top, closeTo(swatchRects[3].top, 2.0));
          expect(swatchRects[5].top, closeTo(swatchRects[3].top, 2.0));

          PureThemeTokens currentCanvasTokens() {
            final paints = tester
                .widgetList<CustomPaint>(
                  find.descendant(
                    of: find.byType(SettingsPage),
                    matching: find.byType(CustomPaint),
                  ),
                )
                .where((cp) => cp.painter is StudioCanvasFieldPainter)
                .toList();
            expect(paints, isNotEmpty);
            return (paints.first.painter! as StudioCanvasFieldPainter).tokens;
          }

          final obsidianLightTokens = currentCanvasTokens();
          expect(obsidianLightTokens.isObsidian, isTrue);
          _expectColorNear(
            obsidianLightTokens.canvasMid,
            '#EBECEE',
            'live.obsidian.light.canvasMid',
          );

          // Switch to Glacier Blue -> live canvas, aurora, cards & primary all update
          await tester.tap(
            find.byKey(const ValueKey('settings-accent-dot-glacier')),
          );
          await tester.pump();
          final glacierLightTokens = currentCanvasTokens();
          expect(glacierLightTokens.isObsidian, isFalse);
          _expectColorNear(
            glacierLightTokens.canvasMid,
            '#D5DFF6',
            'live.glacier.light.canvasMid',
          );
          _expectColorNear(
            glacierLightTokens.auroraA,
            '#80A3EF',
            'live.glacier.light.auroraA',
          );
          expect(
            _rgbDistance(
              obsidianLightTokens.auroraA,
              glacierLightTokens.auroraA,
            ),
            greaterThan(60.0),
          );

          // Switch to Coral Amber + Dark Mode -> full dark amber palette activates
          await tester.tap(
            find.byKey(const ValueKey('settings-accent-dot-amber')),
          );
          await tester.pump();
          await tester.tap(
            find.byKey(const ValueKey('settings-theme-mode-dark')),
          );
          await tester.pump();
          final amberDarkTokens = currentCanvasTokens();
          expect(amberDarkTokens.isDark, isTrue);
          _expectColorNear(
            amberDarkTokens.canvasMid,
            '#231B0D',
            'live.amber.dark.canvasMid',
          );
          _expectColorNear(
            amberDarkTokens.auroraA,
            '#CB8715',
            'live.amber.dark.auroraA',
          );

          // Switch back to Light & open Custom Color dialog -> apply Sakura Pink #EC4899
          await tester.tap(
            find.byKey(const ValueKey('settings-theme-mode-light')),
          );
          await tester.pump();
          await tester.tap(
            find.byKey(const ValueKey('settings-accent-custom-btn')),
          );
          await tester.pumpAndSettle();

          final hexInput = find.byKey(
            const ValueKey('settings-custom-hex-input'),
          );
          expect(hexInput, findsOneWidget);
          await tester.enterText(hexInput, '#FACC15');
          await tester.pump();
          expect(
            find.byKey(const ValueKey('settings-custom-lum-tip')),
            findsOneWidget,
          );

          await tester.enterText(hexInput, '#EC4899');
          await tester.pump();
          await tester.tap(
            find.byKey(const ValueKey('settings-custom-hex-apply')),
          );
          await tester.pumpAndSettle();

          expect(settings.accent, 'custom');
          expect(settings.accentHex, 'EC4899');
          final sakuraTokens = currentCanvasTokens();
          expect(
            _rgbDistance(sakuraTokens.auroraA, glacierLightTokens.auroraA),
            greaterThan(80.0),
          );
          expect(tester.takeException(), isNull);

          await tester.pump(const Duration(seconds: 3));
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        },
      );
    },
  );
}
