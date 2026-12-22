import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:recording/ai/local_llm/local_llm_runtime_manager.dart';
import 'package:recording/cloud/direct/direct_credentials_store.dart';
import 'package:recording/cloud/purecloud_realtime_sync.dart';
import 'package:recording/editor/editor_view.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/mindmap/mindmap_models.dart';
import 'package:recording/pdf/pdf_file_access.dart';
import 'package:recording/pdf/pdf_ocr_service.dart';
import 'package:recording/scan/local_ocr_engine.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/file_page.dart';
import 'package:recording/ui/focus_page.dart';
import 'package:recording/ui/mindmap_canvas.dart';
import 'package:recording/ui/note_editor_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _MemSettings extends AppSettings {
  _MemSettings(String path) : super(vaultPath: path, language: 'zh');

  @override
  Future<void> save() async {}
}

class _NullSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

class _DelayedReadVaultFs extends DirectoryVaultFs {
  _DelayedReadVaultFs(super.root, this.gate);

  final Completer<String> gate;

  @override
  Future<String> readString(String relative) => gate.future;
}

class _FailingDisposeOcrEngine extends LocalPdfOcrEngine {
  _FailingDisposeOcrEngine(super.repo);

  bool disposeCalled = false;

  @override
  Future<void> dispose() async {
    disposeCalled = true;
    throw StateError('simulated native OCR dispose failure');
  }
}

class _ThrowingDirectCredentialsStore extends DirectCredentialsStore {
  @override
  Future<DirectCloudCredentialsBundle> load({bool forceReload = false}) async {
    throw PlatformException(
      code: 'keystore_corrupt',
      message: 'Simulated Keystore failure on Android',
    );
  }
}

Widget _wrapZh(Widget child) => MaterialApp(
  locale: const Locale('zh'),
  supportedLocales: const [Locale('zh'), Locale('en')],
  localizationsDelegates: const [
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  theme: recordingTheme(Brightness.light),
  home: child,
);

String _appRootPath() {
  final cwd = Directory.current.path;
  if (File(p.join(cwd, 'pubspec.yaml')).existsSync()) {
    return cwd;
  }
  return p.join(cwd, 'app');
}

(int width, int height) _readPngDimensions(Uint8List bytes) {
  expect(bytes.length, greaterThan(24));
  // PNG magic signature + IHDR width/height big-endian uint32 at offsets 16..23.
  expect(bytes[0], 0x89);
  expect(bytes[1], 0x50);
  expect(bytes[2], 0x4E);
  expect(bytes[3], 0x47);
  final data = ByteData.sublistView(bytes);
  final width = data.getUint32(16, Endian.big);
  final height = data.getUint32(20, Endian.big);
  return (width, height);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PN-BUG-003: App crash hardening, lifecycle safety & WebView recovery', () {
    test(
      '1) AppSettings.fromJson and AppSettings.loadFromFile tolerate wrong types and corrupt JSON without crashing',
      () async {
        final bad = AppSettings.fromJson(<String, dynamic>{
          'vaultPath': 12345,
          'vaultUri': ['content://bad'],
          'vaultLabel': {'nested': true},
          'theme': 99,
          'language': false,
          'glassEffects': 42,
          'aiEnabled': 'yes',
          'aiBaseUrl': 404,
          'aiModel': null,
          'retainChats': 1,
          'aiStyle': <String>[],
          'aiCustomPrompt': 77,
          'aiAgentTools': 'true',
          'activeChatModelId': 0,
          'activeKbModelId': false,
          'fontScale': double.nan,
          'calendarDateScale': double.infinity,
          'calendarAgendaScale': 'wide',
          'calendarFraction': -99,
          'accent': 123,
          'accentHex': 456,
          'paperThemeVersion': 'v3',
          'cloudMirrorProvider': 1,
          'cloudMirrorAutoOnExit': 'no',
          'pureNoteSyncMode': 2,
          'pureCloudRealtimeSync': 'invalid',
          'pureCloudSyncRoot': 999,
          'booksViewMode': 0,
          'librarySortMode': true,
        });

        expect(bad.vaultPath, AppSettings.defaultVaultPath());
        expect(bad.theme, 'system');
        expect(bad.language, 'system');
        expect(bad.glassEffects, 'light');
        expect(bad.aiEnabled, isTrue);
        expect(bad.aiBaseUrl, 'https://api.deepseek.com');
        expect(bad.aiModel, 'deepseek-flash');
        expect(bad.fontScale, 1.0);
        expect(bad.pureNoteSyncMode, 'purecloud');
        expect(bad.pureCloudSyncRoot, '/gdrive/Pure Series/PureNote');

        final tmpDir = await Directory.systemTemp.createTemp('pn-bug-003-cfg-');
        addTearDown(() async {
          if (tmpDir.existsSync()) await tmpDir.delete(recursive: true);
        });
        final corruptFile = File(p.join(tmpDir.path, 'app.json'));
        await corruptFile.writeAsString('{ "vaultPath": "C:/broken');

        final recovered = await AppSettings.loadFromFile(corruptFile);
        expect(recovered.vaultPath, isNotEmpty);
        expect(recovered.theme, 'system');

        final backup = File('${corruptFile.path}.corrupt');
        expect(backup.existsSync(), isTrue);
        expect(await backup.readAsString(), '{ "vaultPath": "C:/broken');
      },
    );

    test(
      '2) VaultServer absorbs mid-transfer socket resets without unhandled Zone errors and self-heals via ensureRunning()',
      () async {
        final tmpDir = await Directory.systemTemp.createTemp('pn-bug-003-srv-');
        addTearDown(() async {
          if (tmpDir.existsSync()) await tmpDir.delete(recursive: true);
        });
        final fs = DirectoryVaultFs(tmpDir);
        final payload = Uint8List.fromList(List<int>.filled(65536, 0x41));
        await fs.writeBytesAtomic('assets/sample.bin', payload);

        final unhandled = <Object>[];
        final server = VaultServer(fs);
        addTearDown(server.stop);

        final done = Completer<void>();
        Object? bodyError;
        StackTrace? bodyStack;

        runZonedGuarded(
          () async {
            try {
              await server.start();
              expect(server.port, greaterThan(0));

              // 2a) Abruptly reset socket mid-response.
              final sock = await Socket.connect(
                InternetAddress.loopbackIPv4,
                server.port,
              );
              sock.write(
                'GET /vault/${server.token}/assets/sample.bin HTTP/1.1\r\n'
                'Host: 127.0.0.1:${server.port}\r\n\r\n',
              );
              await sock.flush();
              sock.destroy();
              await Future<void>.delayed(const Duration(milliseconds: 30));

              // 2b) Trigger 404 missing file path and wrong token over real loopback TCP.
              Future<({int statusCode, int bodyBytes})> rawGet(
                int port,
                String reqPath,
              ) async {
                final s = await Socket.connect(
                  InternetAddress.loopbackIPv4,
                  port,
                );
                s.write(
                  'GET $reqPath HTTP/1.0\r\n'
                  'Host: 127.0.0.1:$port\r\n'
                  'Connection: close\r\n\r\n',
                );
                await s.flush();
                final chunks = await s
                    .fold<BytesBuilder>(
                      BytesBuilder(copy: false),
                      (b, chunk) => b..add(chunk),
                    )
                    .timeout(const Duration(seconds: 5));
                await s.close();
                final all = chunks.takeBytes();
                const marker = <int>[13, 10, 13, 10];
                var headerEnd = -1;
                for (var i = 0; i <= all.length - 4; i++) {
                  if (all[i] == marker[0] &&
                      all[i + 1] == marker[1] &&
                      all[i + 2] == marker[2] &&
                      all[i + 3] == marker[3]) {
                    headerEnd = i;
                    break;
                  }
                }
                expect(headerEnd, greaterThan(0));
                final headerText = ascii.decode(all.sublist(0, headerEnd));
                final statusLine = headerText.split('\r\n').first;
                final code = int.parse(statusLine.split(' ')[1]);
                return (
                  statusCode: code,
                  bodyBytes: all.length - (headerEnd + 4),
                );
              }

              final respMissing = await rawGet(
                server.port,
                '/vault/${server.token}/no-such.png',
              );
              expect(respMissing.statusCode, HttpStatus.notFound);

              final respBadToken = await rawGet(
                server.port,
                '/vault/wrong/assets/sample.bin',
              );
              expect(respBadToken.statusCode, HttpStatus.notFound);

              // 2c) Stop server and verify ensureRunning() transparently restarts.
              await server.stop();
              await server.ensureRunning();
              final respOk = await rawGet(
                server.port,
                '/vault/${server.token}/assets/sample.bin',
              );
              expect(respOk.statusCode, HttpStatus.ok);
              expect(respOk.bodyBytes, payload.length);

              await Future<void>.delayed(const Duration(milliseconds: 50));
            } catch (e, st) {
              bodyError = e;
              bodyStack = st;
            } finally {
              if (!done.isCompleted) done.complete();
            }
          },
          (error, _) {
            unhandled.add(error);
            if (!done.isCompleted) done.complete();
          },
        );

        await done.future;
        if (bodyError != null) {
          Error.throwWithStackTrace(bodyError!, bodyStack ?? StackTrace.current);
        }
        expect(unhandled, isEmpty);
      },
    );

    testWidgets(
      '3) NoteEditorPage recovers cleanly from WebView renderer-recovered, malformed editor messages, and annotation dialog exit frames',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('pn-bug-003-note-'),
        ))!;
        addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));

        final repo = VaultRepository(DirectoryVaultFs(root));
        final library = LibraryController(repo);
        final server = VaultServer(repo.fs);
        final host = AppHost(
          library: library,
          settings: _MemSettings(root.path),
          server: server,
          secrets: _NullSecrets(),
          openAi: () {},
          themeMode: ThemeMode.light,
          setThemeMode: (_) {},
          onSettingsChanged: () async {},
        );
        addTearDown(host.dispose);
        addTearDown(server.stop);

        final path = (await tester.runAsync(() async {
          await repo.init();
          final created = await repo.createNote('', title: '崩溃回归笔记');
          final raw = await repo.fs.readString(created.relativePath);
          await repo.fs.writeBytesAtomic(
            created.relativePath,
            utf8.encode('$raw\n这是用来验证渲染进程恢复与弹窗退场安全的正文。\n'),
          );
          await library.refresh();
          return created.relativePath;
        }))!;

        await tester.pumpWidget(
          _wrapZh(
            NoteEditorPage(
              library: library,
              host: host,
              relativePath: path,
            ),
          ),
        );
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        final editorView = tester.widget<EditorView>(find.byType(EditorView));
        final jsCalls = <String>[];
        editorView.handle.run = (script) async => jsCalls.add(script);
        editorView.handle.eval = (script) async => jsCalls.add(script);
        editorView.handle.read = (expr) async {
          if (expr.contains('canApplyComment')) return 'ok';
          return '';
        };
        editorView.handle.releaseNativeFocus = () async {};
        editorView.handle.dismissNativeSelection =
            ({bool hideKeyboard = true}) async {};

        // First ready pushes document HTML.
        editorView.onMessage(const EditorMessage('ready', {}));
        await tester.pump();
        final initialSetHtmlCount = jsCalls
            .where((c) => c.contains('recordingEditor.setHtml'))
            .length;
        expect(initialSetHtmlCount, greaterThanOrEqualTo(1));

        // Malformed state message with empty comma-only fontFamily must not crash.
        editorView.onMessage(
          const EditorMessage('state', {'fontFamily': ' , , "  " '}),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        // Malformed image-open message with non-int index must not crash.
        editorView.onMessage(
          const EditorMessage('image-open', {'src': 'assets/x.png', 'at': 'bad'}),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        // Simulate Android WebView renderer crash & recovery cycle.
        editorView.onMessage(const EditorMessage('renderer-recovered', {}));
        await tester.pump();
        editorView.onMessage(const EditorMessage('ready', {}));
        await tester.pump();
        final recoveredSetHtmlCount = jsCalls
            .where((c) => c.contains('recordingEditor.setHtml'))
            .length;
        expect(recoveredSetHtmlCount, greaterThan(initialSetHtmlCount));
        expect(tester.takeException(), isNull);

        // Open annotation creation dialog and close it while stepping exit animation frames.
        editorView.onMessage(
          const EditorMessage('comment-add-request', {
            'text': '验证渲染进程恢复',
          }),
        );
        await tester.pump();
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await tester.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          ),
          '批注退场帧验证',
        );
        await tester.tap(find.text('取消'));
        // Step through individual dialog pop transition frames to catch disposed-controller races.
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 35));
          expect(tester.takeException(), isNull);
        }
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Unmount page cleanly.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '4) TextFilePage never writes to a disposed TextEditingController when popped before slow read finishes',
      (tester) async {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('pn-bug-003-txt-'),
        ))!;
        addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));

        final gate = Completer<String>();
        final fs = _DelayedReadVaultFs(root, gate);
        final repo = VaultRepository(fs);
        final library = LibraryController(repo);
        addTearDown(library.dispose);

        await tester.pumpWidget(
          _wrapZh(TextFilePage(library: library, relativePath: 'slow.txt')),
        );
        await tester.pump();

        // Pop page immediately while readString() is still pending.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();

        // Complete the delayed read after TextFilePageState.dispose() has already run.
        gate.complete('loaded after dispose');
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '5) FocusPage custom duration dialog never throws used-after-disposed during dialog pop frames',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('pn-bug-003-focus-'),
        ))!;
        addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));

        final fs = DirectoryVaultFs(root);
        final repo = VaultRepository(fs);
        final library = LibraryController(repo);
        final server = VaultServer(fs);
        final host = AppHost(
          library: library,
          settings: _MemSettings(root.path),
          server: server,
          secrets: _NullSecrets(),
          openAi: () {},
          themeMode: ThemeMode.light,
          setThemeMode: (_) {},
          onSettingsChanged: () async {},
        );
        var hostDisposed = false;
        void disposeHostOnce() {
          if (hostDisposed) return;
          hostDisposed = true;
          host.dispose();
        }
        addTearDown(disposeHostOnce);
        addTearDown(server.stop);

        await tester.runAsync(() => repo.init());
        await tester.pumpWidget(_wrapZh(FocusPage(host: host)));
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
          if (find.text('自定义').evaluate().isNotEmpty) break;
        }
        await tester.pumpAndSettle();

        await tester.tap(find.text('自定义'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);

        await tester.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          ),
          '45',
        );
        await tester.tap(find.text('确定'));
        // Step frame-by-frame across dialog exit transition.
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 30));
          expect(tester.takeException(), isNull);
        }
        await tester.pumpAndSettle();
        expect(find.text('45 分钟'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        disposeHostOnce();
      },
    );

    test(
      '6) LocalPdfFile.dispose deletes managed temporary PDF copies and PdfOcrController.dispose swallows engine failures',
      () async {
        final mockTempRoot = await Directory.systemTemp.createTemp(
          'pn-bug-003-path-provider-',
        );
        const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathChannel, (call) async {
              if (call.method == 'getTemporaryDirectory') {
                return mockTempRoot.path;
              }
              return null;
            });
        addTearDown(() async {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(pathChannel, null);
          if (mockTempRoot.existsSync()) {
            await mockTempRoot.delete(recursive: true);
          }
        });

        final pdfDir = await pdfTemporaryDirectory();
        final tempFile = File(p.join(pdfDir.path, 'pnbg003tmp1.pdf'));
        await tempFile.writeAsBytes(const <int>[0x25, 0x50, 0x44, 0x46]);
        final local = LocalPdfFile(tempFile, temporary: true);
        expect(
          liveTemporaryPdfCopies.contains(p.normalize(tempFile.absolute.path)),
          isTrue,
        );

        await local.dispose();
        expect(tempFile.existsSync(), isFalse);
        expect(
          liveTemporaryPdfCopies.contains(p.normalize(tempFile.absolute.path)),
          isFalse,
        );
        // Second dispose is a safe no-op.
        await local.dispose();

        final tmpRoot = await Directory.systemTemp.createTemp('pn-bug-003-ocr-');
        addTearDown(() async {
          if (tmpRoot.existsSync()) await tmpRoot.delete(recursive: true);
        });
        final repo = VaultRepository(DirectoryVaultFs(tmpRoot));
        final failingEngine = _FailingDisposeOcrEngine(repo);
        final unhandled = <Object>[];

        await runZonedGuarded(
          () async {
            final controller = PdfOcrController(
              repo: repo,
              pdfPath: 'books/scan.pdf',
              engine: failingEngine,
            );
            controller.dispose();
            await Future<void>.delayed(const Duration(milliseconds: 30));
          },
          (err, _) => unhandled.add(err),
        );

        expect(failingEngine.disposeCalled, isTrue);
        expect(unhandled, isEmpty);
      },
    );

    test(
      '7) PureCloudRealtimeSyncService isolates credential/config loader exceptions without unhandled Zone escapes',
      () async {
        final tmpRoot = await Directory.systemTemp.createTemp('pn-bug-003-sync-');
        addTearDown(() async {
          if (tmpRoot.existsSync()) await tmpRoot.delete(recursive: true);
        });
        final repo = VaultRepository(DirectoryVaultFs(tmpRoot));
        await repo.init();
        final library = LibraryController(repo);
        addTearDown(library.dispose);

        final settings = _MemSettings(tmpRoot.path)
          ..pureNoteSyncMode = 'quark'
          ..pureCloudRealtimeSync = true;

        final unhandled = <Object>[];
        await runZonedGuarded(
          () async {
            final svc = PureCloudRealtimeSyncService(
              libraryProvider: () => library,
              settings: settings,
              configLoader: () async =>
                  throw StateError('simulated corrupt bridge config'),
              directCredentialsStore: _ThrowingDirectCredentialsStore(),
            );
            addTearDown(svc.dispose);

            await svc.start();
            final report = await svc.syncNow(silent: true);
            expect(report, isNull);
            expect(svc.lastError, isNotNull);
            await Future<void>.delayed(const Duration(milliseconds: 50));
          },
          (err, _) => unhandled.add(err),
        );

        expect(unhandled, isEmpty);
      },
    );

    test(
      '8) LocalLlmRuntimeManager guards post-dispose lifecycle notifications safely',
      () async {
        final manager = LocalLlmRuntimeManager();
        manager.dispose();
        await manager.unload();
        await manager.handleMemoryPressure();
        expect(manager.isModelLoaded, isFalse);
      },
    );

    test(
      '9) exportMindMapPng clamps oversized mind-map raster dimensions to <= 4096px per edge',
      () async {
        final branches = <MindMapNode>[
          for (var i = 0; i < 60; i++)
            MindMapNode(
              id: 'b$i',
              title: '超长思维导图分支标题节点 #$i 用于触发大尺寸离屏光栅化边界测试',
              children: [
                for (var j = 0; j < 4; j++)
                  MindMapNode(
                    id: 'b${i}_c$j',
                    title: '二级详细展开子节点 $i-$j 包含足够宽的描述文案以扩大逻辑画布边界',
                  ),
              ],
            ),
        ];
        final doc = MindMapDocument(
          id: 'huge-map-003',
          bookPath: '',
          title: '超大导图显存边界测试',
          root: MindMapNode(
            id: 'root',
            title: '核心主题',
            children: branches,
          ),
          createdAt: '2026-12-05T00:00:00Z',
          updatedAt: '2026-12-05T00:00:00Z',
        );

        final paper = recordingTheme(Brightness.light).extension<PaperPalette>()!;
        final pngBytes = await exportMindMapPng(
          doc,
          paper: paper,
          pixelRatio: 2.0,
        );
        final (width, height) = _readPngDimensions(pngBytes);
        expect(width, greaterThan(0));
        expect(height, greaterThan(0));
        expect(width, lessThanOrEqualTo(4096));
        expect(height, lessThanOrEqualTo(4096));
      },
    );

    test(
      '10) Android native, ProGuard, and main.dart crash-hardening structural contracts remain intact',
      () {
        final appRoot = _appRootPath();
        final mainActivity = File(
          p.join(
            appRoot,
            'android',
            'app',
            'src',
            'main',
            'kotlin',
            'app',
            'recording',
            'recording',
            'MainActivity.kt',
          ),
        ).readAsStringSync();
        expect(mainActivity, contains('class CrashSafeWebViewClient'));
        expect(mainActivity, contains('override fun onRenderProcessGone'));
        expect(mainActivity, contains('onWebViewRenderProcessGone'));
        expect(mainActivity, contains('"installWebViewCrashGuard"'));
        expect(mainActivity, contains('"memoryInfo"'));
        expect(mainActivity, contains('saf_oom'));
        expect(mainActivity, contains('!isFinishing && !isDestroyed'));

        final focusService = File(
          p.join(
            appRoot,
            'android',
            'app',
            'src',
            'main',
            'kotlin',
            'app',
            'recording',
            'recording',
            'FocusForegroundService.kt',
          ),
        ).readAsStringSync();
        expect(focusService, contains('START_NOT_STICKY'));
        expect(focusService, isNot(contains('START_STICKY')));
        expect(focusService, contains('startForeground('));

        final scanBridge = File(
          p.join(
            appRoot,
            'android',
            'app',
            'src',
            'main',
            'kotlin',
            'app',
            'recording',
            'recording',
            'ScanBridge.kt',
          ),
        ).readAsStringSync();
        expect(scanBridge, contains('safeSuccess'));
        expect(scanBridge, contains('safeError'));
        expect(scanBridge, contains('RejectedExecutionException'));

        final phoneBridge = File(
          p.join(
            appRoot,
            'android',
            'app',
            'src',
            'main',
            'kotlin',
            'app',
            'recording',
            'recording',
            'PhoneAgentBridge.kt',
          ),
        ).readAsStringSync();
        expect(phoneBridge, contains('safeExecute'));
        expect(phoneBridge, contains('RejectedExecutionException'));

        final safStore = File(
          p.join(
            appRoot,
            'android',
            'app',
            'src',
            'main',
            'kotlin',
            'app',
            'recording',
            'recording',
            'SafStore.kt',
          ),
        ).readAsStringSync();
        expect(safStore, contains('64L * 1024 * 1024'));
        expect(safStore, isNot(contains('getColumnIndexOrThrow')));

        final proguard = File(
          p.join(appRoot, 'android', 'app', 'proguard-rules.pro'),
        ).readAsStringSync();
        expect(proguard, contains('JavascriptInterface'));
        expect(proguard, contains('onRenderProcessGone'));
        expect(proguard, contains('androidx.security.crypto'));

        final mainDart = File(
          p.join(appRoot, 'lib', 'main.dart'),
        ).readAsStringSync();
        expect(mainDart, contains('runZonedGuarded'));
        expect(mainDart, contains('FlutterError.onError'));
        expect(mainDart, contains('PlatformDispatcher.instance.onError'));
        expect(mainDart, contains('onWebViewRenderProcessGone'));
        expect(mainDart, contains('ensureRunning'));
      },
    );
  });
}
