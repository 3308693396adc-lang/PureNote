import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/ai/deepseek_client.dart';
import 'package:recording/ai/sse.dart';
import 'package:recording/ai/translation_service.dart';
import 'package:recording/annotations/annotation_store.dart';
import 'package:recording/docx/ooxml_codec.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/model/document.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/accent.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/note_editor_page.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/ui/translation_dialog.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _MemSettings extends AppSettings {
  _MemSettings(String path) : super(vaultPath: path, language: 'zh');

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

class _FakeDeepSeekClient extends DeepSeekClient {
  _FakeDeepSeekClient(this.chunks);

  final List<String> chunks;

  @override
  Future<void> stream({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiMessage> messages,
    required void Function(ChatDelta delta) onDelta,
    String? systemPrompt,
    AiCancelToken? cancelToken,
  }) async {
    for (final chunk in chunks) {
      if (cancelToken?.isCancelled == true) break;
      onDelta(ChatDelta(content: chunk));
    }
  }

  @override
  void close() {}
}

Widget _wrapApp(
  Widget child, {
  String accent = 'obsidian',
  String accentHex = '',
}) {
  return MaterialApp(
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: recordingTheme(
      Brightness.light,
      accent: accent,
      accentHex: accentHex,
    ),
    home: child,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PN-BUG-030: DOCX annotations, translation context select, right-click & expanded themes', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late _MemSettings settings;
    late AppHost host;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pn-bug-030-');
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

    test('1) AnnotationStore persists optional prefix/suffix under schema 1', () async {
      final store = AnnotationStore(repo.fs);
      final created = await store.create(
        'note-docx-1',
        'block size)',
        '区组大小',
        prefix: 'such as blocking and ',
        suffix: ' in Table 8b',
      );
      final id = created['id'] as String;
      final readBack = await store.read(id);
      expect(readBack, isNotNull);
      expect(readBack!['schema'], 1);
      expect(readBack['quote'], 'block size)');
      expect(readBack['prefix'], 'such as blocking and ');
      expect(readBack['suffix'], ' in Table 8b');

      await store.update(id, prefix: 'updated prefix ', suffix: '');
      final updated = await store.read(id);
      expect(updated!['prefix'], 'updated prefix ');
      expect(updated.containsKey('suffix'), isFalse);

      // Legacy annotation without prefix/suffix still reads cleanly.
      final legacy = await store.create('note-docx-1', 'legacy', '旧批注');
      final legacyRead = await store.read(legacy['id'] as String);
      expect(legacyRead!.containsKey('prefix'), isFalse);
      expect(legacyRead.containsKey('suffix'), isFalse);
    });

    testWidgets(
      '2) Translation dialog makes source, translation, and context note selectable with Chinese right-click copy/select-all menu',
      (tester) async {
        final service = TranslationService(
          clientFactory: () => _FakeDeepSeekClient(const [
            '区组大小\n语境：指随机分组中每个区组包含的受试者数量，是限制随机分配的一种方式。',
          ]),
        );
        var savedAnnotation = '';

        await tester.pumpWidget(
          _wrapApp(
            Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => unawaited(
                      showSelectionTranslationDialog(
                        context: context,
                        sourceText: 'block size)',
                        surroundingContext:
                            'details of any restriction (such as blocking and <<<block size)>>>',
                        baseUrl: 'https://api.deepseek.com',
                        apiKey: 'sk-test-key',
                        model: 'deepseek-chat',
                        service: service,
                        onSaveAsAnnotation: (translated) async {
                          savedAnnotation = translated;
                          return true;
                        },
                        onReplace: (_) async => true,
                      ),
                    ),
                    child: const Text('打开翻译'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('打开翻译'));
        await tester.pumpAndSettle();

        // Both context note, source preview and result use SelectableText.
        expect(
          find.byKey(const ValueKey('translate-source-text')),
          findsOneWidget,
        );
        expect(
          tester.widget<SelectableText>(
            find.byKey(const ValueKey('translate-source-text')),
          ),
          isA<SelectableText>(),
        );
        expect(
          tester.widget<SelectableText>(
            find.byKey(const ValueKey('translate-result-text')),
          ),
          isA<SelectableText>(),
        );
        final ctxFinder = find.byKey(const ValueKey('translate-context-note-text'));
        expect(ctxFinder, findsOneWidget);
        final ctxWidget = tester.widget<SelectableText>(ctxFinder);
        expect(ctxWidget.data, contains('受试者数量'));

        // Right-click (secondary tap) on the context note opens Chinese copy/select-all toolbar.
        final center = tester.getCenter(ctxFinder);
        final gesture = await tester.startGesture(
          center,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await gesture.up();
        await tester.pumpAndSettle();
        expect(find.text('全选'), findsOneWidget);

        // Select all inside context note and verify Chinese Copy button appears.
        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
        expect(find.text('复制'), findsWidgets);

        // Save as annotation still works directly from translation dialog.
        await tester.tap(find.byKey(const ValueKey('translate-save-annotation-btn')));
        await tester.pumpAndSettle();
        expect(savedAnnotation, contains('区组大小'));
        expect(savedAnnotation, contains('语境：'));
      },
    );

    testWidgets(
      '3) NoteEditorPage keeps DOCX annotations enabled in toolbar without rewriting DOCX bytes',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1100, 820);
        await tester.binding.setSurfaceSize(const Size(1100, 820));
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });

        late String docxRel;
        late Uint8List originalBytes;
        await tester.runAsync(() async {
          await repo.createNotebook('杂事');
          originalBytes = Uint8List.fromList(
            writeDocx(
              const [
                ParagraphBlock(
                  inlines: [
                    TextRun('Type of randomisation; blocking and block size)'),
                  ],
                ),
              ],
              const {},
            ),
          );
          docxRel = '杂事/consort.docx';
          await repo.fs.writeBytesAtomic(docxRel, originalBytes);
          await repo.tree.load();
          final noteId = repo.tree.id(docxRel);
          await repo.tree.save();
          await AnnotationStore(repo.fs).create(
            noteId,
            'block size)',
            '区组大小批注',
            prefix: 'blocking and ',
          );
          await library.refresh();
        });

        await tester.pumpWidget(
          _wrapApp(
            NoteEditorPage(
              library: library,
              host: host,
              relativePath: docxRel,
              docx: true,
            ),
          ),
        );
        for (var i = 0; i < 60; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
          if (find
              .byKey(const ValueKey('toolbar-annotations-btn'))
              .evaluate()
              .isNotEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();

        final annBtn = find.byKey(const ValueKey('toolbar-annotations-btn'));
        expect(annBtn, findsOneWidget);
        expect(
          find.descendant(of: annBtn, matching: find.text('1')),
          findsOneWidget,
        );

        // Original DOCX bytes remain byte-for-byte untouched.
        final afterBytes = await tester.runAsync(() => repo.fs.readBytes(docxRel));
        expect(afterBytes, orderedEquals(originalBytes));

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    test(
      '4) Extended custom theme palette (48 colors) and recent-6 LRU slot logic + persistence',
      () {
        expect(kExtendedAccentGroups.length, 6);
        expect(kExtendedAccentPalette.length, 48);
        final hexSet = kExtendedAccentPalette.map((e) => e.hex).toSet();
        expect(hexSet.length, 48, reason: 'All 48 palette entries must have distinct HEX values');
        for (final entry in kExtendedAccentPalette) {
          expect(entry.zhLabel.trim().isNotEmpty, isTrue);
          expect(entry.enLabel.trim().isNotEmpty, isTrue);
          expect(RegExp(r'^#[0-9A-F]{6}$').hasMatch(entry.hex), isTrue);
        }

        // Default empty history -> exact 6 built-in presets
        final initial = resolveRecentAccentSlots(const []);
        expect(
          initial.map((e) => e.id).toList(),
          kPureAccentPresets.map((e) => e.id).toList(),
        );

        // Replacing with new custom colors pushes newest first and evicts the oldest 6th slot
        var recent = recordRecentAccent(const [], id: 'custom', hex: 'EC4899');
        expect(recent, ['#EC4899', 'obsidian', 'glacier', 'aurora', 'lavender', 'emerald']);

        recent = recordRecentAccent(recent, id: 'custom', hex: 'FACC15');
        expect(recent, ['#FACC15', '#EC4899', 'obsidian', 'glacier', 'aurora', 'lavender']);

        // Selecting an already-visible color keeps slot order stable
        final stable = recordRecentAccent(recent, id: 'glacier');
        expect(stable, recent);

        // Persisting via AppSettings round-trips recentAccents cleanly
        final s = AppSettings(
          vaultPath: root.path,
          accent: 'custom',
          accentHex: 'FACC15',
          recentAccents: recent,
        );
        final restored = AppSettings.fromJson(Map<String, dynamic>.from(s.toJson()));
        expect(restored.recentAccents, recent);
      },
    );

    testWidgets(
      '5) SettingsPage custom accent dialog exposes 48 swatches + HSV sliders and replaces appearance 6 slots with most recently applied colors',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(960, 1100);
        await tester.binding.setSurfaceSize(const Size(960, 1100));
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await tester.binding.setSurfaceSize(null);
        });

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: SettingsPage(host: host),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open custom accent dialog
        await tester.tap(find.byKey(const ValueKey('settings-accent-custom-btn')));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('settings-custom-hue-slider')), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-custom-sat-slider')), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-custom-val-slider')), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-custom-swatch-EC4899')), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-custom-swatch-14B8A6')), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-custom-swatch-6B4F3A')), findsOneWidget);

        // Apply Sakura pink (#EC4899)
        await tester.tap(find.byKey(const ValueKey('settings-custom-swatch-EC4899')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('settings-custom-hex-apply')));
        await tester.pumpAndSettle();

        // Appearance card still shows 6 slots, now including Sakura pink (#EC4899) and evicting amber
        expect(find.byKey(const ValueKey('settings-accent-dot-hex-EC4899')), findsOneWidget);
        expect(find.text('樱花粉'), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-accent-dot-amber')), findsNothing);
        expect(settings.recentAccents.first, '#EC4899');
      },
    );
  });
}
