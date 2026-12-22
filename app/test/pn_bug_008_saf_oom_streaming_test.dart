import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:recording/docx/ooxml_codec.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/model/document.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/note_editor_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/saf_vault_fs.dart';
import 'package:recording/vault/vault_fs.dart';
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

class _FlakyOnceVaultFs extends DirectoryVaultFs {
  _FlakyOnceVaultFs(super.root);

  var _failedOnce = false;

  @override
  Future<String> readString(String relative) async {
    if (relative.endsWith('.md') && !_failedOnce) {
      _failedOnce = true;
      throw VaultAccessException('File is too large for available memory');
    }
    return super.readString(relative);
  }
}

String _appRootPath() {
  final cwd = Directory.current.path;
  if (File(p.join(cwd, 'pubspec.yaml')).existsSync()) return cwd;
  final nested = p.join(cwd, 'app');
  if (File(p.join(nested, 'pubspec.yaml')).existsSync()) return nested;
  return cwd;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PN-BUG-008: Android SAF OOM streaming transfer & recovery', () {
    test(
      '1) SafVaultFs.readBytes uses inline bytes for small files and file-backed streaming with auto-cleanup for large files',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('pn_bug_008_read_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        const channel = MethodChannel('app.recording/saf_test_read_smart');
        final calls = <String>[];
        final smallBytes = Uint8List.fromList(utf8.encode('# Small Note\nHello'));
        final largePayload = Uint8List(3 * 1024 * 1024);
        for (var i = 0; i < largePayload.length; i++) {
          largePayload[i] = (i * 31) & 0xFF;
        }
        String? createdTempFile;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call.method);
              final args = Map<String, dynamic>.from(call.arguments as Map);
              final rel = args['relative'] as String;
              if (call.method == 'readSmart') {
                final limit = args['inlineLimitBytes'] as int;
                expect(limit, SafVaultFs.defaultInlineTransferThresholdBytes);
                if (rel == 'PBL/small.md') {
                  return {'mode': 'bytes', 'bytes': smallBytes};
                }
                if (rel == 'PBL/large.docx') {
                  final staged = File(p.join(tempDir.path, 'staged-large.bin'));
                  await staged.writeAsBytes(largePayload, flush: true);
                  createdTempFile = staged.path;
                  return {'mode': 'file', 'path': staged.path};
                }
              }
              throw MissingPluginException();
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final fs = SafVaultFs(
          uri: 'content://com.android.externalstorage.documents/tree/primary%3ADocuments',
          labelText: 'Documents',
          bridge: const SafBridge(channel: channel),
        );

        final gotSmall = await fs.readString('PBL/small.md');
        expect(gotSmall, '# Small Note\nHello');

        final gotLarge = await fs.readBytes('PBL/large.docx');
        expect(gotLarge.length, largePayload.length);
        expect(gotLarge.first, largePayload.first);
        expect(gotLarge.last, largePayload.last);
        expect(createdTempFile, isNotNull);
        expect(await File(createdTempFile!).exists(), isFalse);
        expect(calls, ['readSmart', 'readSmart']);
      },
    );

    test(
      '2) SafVaultFs automatically falls back to readToTemp when saf_oom is returned by readSmart or legacy read',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('pn_bug_008_oom_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        const channel = MethodChannel('app.recording/saf_test_oom_fallback');
        final calls = <String>[];
        final expectedText = '# PBL 病例讨论\n内容完整恢复，无 OOM 报错。\n';
        String? stagedPath;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call.method);
              if (call.method == 'readSmart') {
                throw PlatformException(
                  code: 'saf_oom',
                  message: 'File is too large for available memory',
                );
              }
              if (call.method == 'readToTemp') {
                final file = File(p.join(tempDir.path, 'fallback-oom.bin'));
                await file.writeAsString(expectedText, flush: true);
                stagedPath = file.path;
                return file.path;
              }
              throw MissingPluginException();
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final fs = SafVaultFs(
          uri: 'content://com.android.externalstorage.documents/tree/primary%3ADocuments',
          labelText: 'Documents',
          bridge: const SafBridge(channel: channel),
        );

        final recovered = await fs.readString('PBL/case.md');
        expect(recovered, expectedText);
        expect(calls, ['readSmart', 'readToTemp']);
        expect(stagedPath, isNotNull);
        expect(await File(stagedPath!).exists(), isFalse);
      },
    );

    test(
      '3) SafVaultFs.writeBytesAtomic streams payloads above threshold via prepareWriteTemp + writeFromTemp and recovers on saf_oom',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('pn_bug_008_write_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        const channel = MethodChannel('app.recording/saf_test_write_temp');
        final calls = <String>[];
        final writtenByPath = <String, Uint8List>{};
        var seq = 0;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call.method);
              if (call.method == 'prepareWriteTemp') {
                seq++;
                return p.join(tempDir.path, 'out-$seq.bin');
              }
              if (call.method == 'writeFromTemp') {
                final args = Map<String, dynamic>.from(call.arguments as Map);
                final rel = args['relative'] as String;
                final path = args['path'] as String;
                final f = File(path);
                expect(await f.exists(), isTrue);
                writtenByPath[rel] = await f.readAsBytes();
                await f.delete();
                return null;
              }
              if (call.method == 'write') {
                final args = Map<String, dynamic>.from(call.arguments as Map);
                final rel = args['relative'] as String;
                if (rel == 'PBL/oom-small.md') {
                  throw PlatformException(
                    code: 'saf_oom',
                    message: 'File is too large for available memory',
                  );
                }
                writtenByPath[rel] = args['bytes'] as Uint8List;
                return null;
              }
              throw MissingPluginException();
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final fs = SafVaultFs(
          uri: 'content://com.android.externalstorage.documents/tree/primary%3ADocuments',
          labelText: 'Documents',
          bridge: const SafBridge(channel: channel),
          inlineTransferThresholdBytes: 1024,
        );

        final bigData = Uint8List.fromList(List<int>.generate(4096, (i) => i % 251));
        await fs.writeBytesAtomic('PBL/big.docx', bigData);
        expect(writtenByPath['PBL/big.docx'], equals(bigData));

        final smallData = Uint8List.fromList(utf8.encode('oom fallback write'));
        await fs.writeBytesAtomic('PBL/oom-small.md', smallData);
        expect(writtenByPath['PBL/oom-small.md'], equals(smallData));

        expect(
          calls,
          [
            'prepareWriteTemp',
            'writeFromTemp',
            'write',
            'prepareWriteTemp',
            'writeFromTemp',
          ],
        );
        expect(tempDir.listSync(), isEmpty);
      },
    );

    test(
      '4) inspectDocx opens a large DOCX over SAF file-backed streaming without byte-array IPC OOM',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('pn_bug_008_docx_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        final docxBytes = writeDocx(
          [
            const ParagraphBlock(
              level: 1,
              inlines: [TextRun('PBL 临床案例大纲')],
            ),
            ParagraphBlock(
              inlines: [TextRun('A' * 8000)],
            ),
          ],
          const {},
        );
        expect(docxBytes.length, greaterThan(512));

        const channel = MethodChannel('app.recording/saf_test_docx');
        String? stagedPath;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'readSmart') {
                final staged = File(p.join(tempDir.path, 'pbl-large.bin'));
                await staged.writeAsBytes(docxBytes, flush: true);
                stagedPath = staged.path;
                return {'mode': 'file', 'path': staged.path};
              }
              throw MissingPluginException();
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final fs = SafVaultFs(
          uri: 'content://com.android.externalstorage.documents/tree/primary%3ADocuments',
          labelText: 'Documents',
          bridge: const SafBridge(channel: channel),
          inlineTransferThresholdBytes: 256,
        );
        final repo = VaultRepository(fs);

        final opened = await inspectDocx(repo, 'PBL/case.docx');
        expect(opened.docx, isNotNull);
        expect(opened.docx!.corrupt, isFalse);
        expect(opened.preview, contains('PBL 临床案例大纲'));
        expect(stagedPath, isNotNull);
        expect(await File(stagedPath!).exists(), isFalse);
      },
    );

    testWidgets(
      '5) NoteEditorPage shows retry/external actions on load error and recovers cleanly when Retry is tapped',
      (tester) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final tempDir = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('pn_bug_008_ui_'),
        ))!;
        addTearDown(() => tester.runAsync(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        }));

        final fs = _FlakyOnceVaultFs(tempDir);
        final repo = VaultRepository(fs);
        final entryPath = (await tester.runAsync(() async {
          await repo.init();
          await repo.createNotebook('PBL');
          final entry = await repo.createNote('PBL', title: 'PBL 讨论');
          return entry.relativePath;
        }))!;

        final library = LibraryController(repo);
        final server = VaultServer(repo.fs);
        final settings = _MemSettings(tempDir.path);
        final host = AppHost(
          library: library,
          settings: settings,
          server: server,
          secrets: _NullSecrets(),
          openAi: () {},
          themeMode: ThemeMode.light,
          setThemeMode: (_) {},
          onSettingsChanged: () async {},
        );
        addTearDown(() {
          host.dispose();
          library.dispose();
        });
        addTearDown(server.stop);

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            supportedLocales: const [Locale('zh'), Locale('en')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            theme: recordingTheme(Brightness.light),
            home: NoteEditorPage(
              library: library,
              host: host,
              relativePath: entryPath,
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

        expect(
          find.text('File is too large for available memory'),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('note-error-retry-btn')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('note-error-external-btn')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('note-error-retry-btn')));
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        expect(
          find.text('File is too large for available memory'),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('xuan-paper-sheet')), findsOneWidget);
      },
    );

    test(
      '6) Android native Manifest, SafStore, and MainActivity expose streamed SAF transfer contracts and largeHeap',
      () {
        final appRoot = _appRootPath();
        final manifest = File(
          p.join(appRoot, 'android', 'app', 'src', 'main', 'AndroidManifest.xml'),
        ).readAsStringSync();
        expect(manifest, contains('android:largeHeap="true"'));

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
        expect(safStore, contains('fun readStreamed('));
        expect(safStore, contains('fun readToTemp('));
        expect(safStore, contains('fun prepareWriteTemp('));
        expect(safStore, contains('fun writeFromTemp('));
        expect(safStore, contains('SAF_TRANSFER_DIR_NAME = "saf-transfer"'));
        expect(safStore, contains('validateTransferFile('));
        expect(safStore, contains('64L * 1024 * 1024'));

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
        expect(mainActivity, contains('"readSmart"'));
        expect(mainActivity, contains('"readToTemp"'));
        expect(mainActivity, contains('"prepareWriteTemp"'));
        expect(mainActivity, contains('"writeFromTemp"'));
        expect(mainActivity, contains('saf_oom'));
      },
    );
  });
}
