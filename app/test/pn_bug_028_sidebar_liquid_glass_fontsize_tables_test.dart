import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart' hide TableCell;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/editor_view.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/markdown/html_codec.dart';
import 'package:recording/markdown/markdown_codec.dart';
import 'package:recording/model/document.dart';
import 'package:recording/model/recording_marks.dart';
import 'package:recording/scan/note_image_recognizer.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/theme/glass_surface.dart';
import 'package:recording/ui/desktop_motion.dart';
import 'package:recording/ui/desktop_workspace.dart';
import 'package:recording/ui/image_recognize_dialog.dart';
import 'package:recording/ui/note_editor_page.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _LocalSettings extends AppSettings {
  _LocalSettings(String path) : super(vaultPath: path, language: 'zh');

  @override
  Future<void> save() async {}
}

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

class _StubRecognizer extends NoteImageRecognizer {
  _StubRecognizer(this.result);

  final NoteImageRecognitionResult result;

  @override
  Future<NoteImageRecognitionResult> recognizeOffline(
    Uint8List imageBytes, {
    bool latin = false,
  }) async => result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);

  // Valid 1x1 transparent PNG bytes for ImageRecognizeDialog widget testing.
  final tinyPng = Uint8List.fromList(const [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
    0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
    0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
    0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
    0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
    0x42, 0x60, 0x82,
  ]);

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    int maxTicks = 60,
  }) async {
    for (var i = 0; i < maxTicks; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (predicate()) break;
    }
    await tester.pumpAndSettle();
  }

  group('PN-BUG-028 Markdown & HTML persistence for font sizes and 5 table styles', () {
    test('Ordinary Markdown notes roundtrip arbitrary font sizes without entering protected mode', () {
      const md =
          '普通段落 <span data-recording-size="24">重点放大</span> 与 '
          '<span data-recording-font="楷体" data-recording-size="10.5">五号注释</span>。\n';
      final parsed = parseMarkdown(md);
      expect(parsed.protected, isFalse);
      expect(parsed.reasons, isEmpty);
      expect(parsed.blocks, hasLength(1));

      final paragraph = parsed.blocks.first as ParagraphBlock;
      final runs = paragraph.inlines.whereType<TextRun>().toList();
      final bigRun = runs.firstWhere((r) => r.text == '重点放大');
      final smallRun = runs.firstWhere((r) => r.text == '五号注释');
      expect(bigRun.fontSize, 24.0);
      expect(smallRun.fontSize, 10.5);
      expect(smallRun.fontFamily, '楷体');

      // HTML codec preserves both data-recording-size and inline font-size pt.
      final html = blocksToHtml(parsed.blocks);
      expect(html, contains('data-recording-size="24"'));
      expect(html, contains('font-size:24pt'));
      expect(html, contains('data-recording-size="10.5"'));
      expect(html, contains('font-size:10.5pt'));

      // HTML -> Blocks -> Markdown lossless roundtrip
      final fromHtml = htmlToBlocks(html);
      final written = writeMarkdown(fromHtml);
      expect(written, contains('data-recording-size="24"'));
      expect(written, contains('data-recording-size="10.5"'));
      expect(parseMarkdown(written).protected, isFalse);

      // Plain-text summary strips size spans cleanly
      expect(stripRecordingMarks(written), '普通段落 重点放大 与 五号注释。');
    });

    test('All 5 table styles roundtrip cleanly through Markdown and HTML without protected mode', () {
      const styles = ['modern', 'minimal', 'academic', 'striped', 'tinted'];
      for (final style in styles) {
        final table = TableBlock(
          tableStyle: style,
          rows: const [
            [
              TableCell(inlines: [TextRun('对比项目')]),
              TableCell(inlines: [TextRun('左心衰')]),
              TableCell(inlines: [TextRun('右心衰')]),
            ],
            [
              TableCell(inlines: [TextRun('主要改变')]),
              TableCell(inlines: [TextRun('肺循环淤血')]),
              TableCell(inlines: [TextRun('体循环淤血')]),
            ],
          ],
        );

        final md = writeMarkdown([table]);
        if (style == 'modern') {
          expect(md, isNot(contains('pure-table')));
        } else {
          expect(md, contains('<!-- pure-table: $style -->'));
        }

        final parsed = parseMarkdown(md);
        expect(
          parsed.protected,
          isFalse,
          reason: 'Style $style must never mark note protected',
        );
        expect(parsed.blocks, hasLength(1));
        final parsedTable = parsed.blocks.first as TableBlock;
        expect(parsedTable.tableStyle, style == 'modern' ? isNull : style);

        final html = blocksToHtml(parsed.blocks);
        if (style == 'modern') {
          expect(html, isNot(contains('data-table-style')));
        } else {
          expect(html, contains('data-table-style="$style"'));
        }

        final fromHtml = htmlToBlocks(html);
        expect(fromHtml, hasLength(1));
        final htmlTable = fromHtml.first as TableBlock;
        expect(htmlTable.tableStyle, style == 'modern' ? isNull : style);
      }
    });
  });

  group('PN-BUG-028 Desktop sidebar smoothness & zero-relayout transition', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pn-bug-028-sidebar-');
      repo = VaultRepository(DirectoryVaultFs(root));
      await repo.init();
      await repo.createNotebook('大三上');
      await repo.createNotebook('成人护理学', parent: '大三上');
      await repo.createNote('大三上/成人护理学', title: '心力衰竭');
      library = LibraryController(repo);
      await library.refresh();
    });

    tearDown(() async {
      library.dispose();
      await root.delete(recursive: true);
    });

    testWidgets(
      'Sidebar toggle keeps stage child constraints frozen during flight with zero BackdropFilter and no duplicate keys',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 720));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final seenStageWidths = <double>[];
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
                    seenStageWidths.add(constraints.maxWidth);
                    return const Center(child: Text('Stage Content'));
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(BackdropFilter), findsNothing);
        expect(find.byKey(const ValueKey('desktop-toggle-sidebar')), findsOneWidget);
        seenStageWidths.clear();

        // Tap collapse sidebar and sample multiple mid-flight frames.
        await tester.tap(find.byKey(const ValueKey('desktop-toggle-sidebar')));
        await tester.pump();
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 35));
          // Must never duplicate toggle or nav keys while crossfading layers.
          expect(find.byKey(const ValueKey('desktop-toggle-sidebar')), findsOneWidget);
        }
        await tester.pumpAndSettle();

        // Stage child should have laid out at target width once instead of relayouting on every animation frame!
        final uniqueFlightWidths = seenStageWidths.map((w) => w.round()).toSet();
        expect(
          uniqueFlightWidths.length,
          lessThanOrEqualTo(2),
          reason:
              'Right stage must not relayout every frame during sidebar collapse (got $seenStageWidths)',
        );
        expect(
          tester.getSize(find.byKey(const ValueKey('desktop-sidebar'))).width,
          closeTo(68.0, 0.5),
        );
        expect(tester.takeException(), isNull);
      },
      variant: windows,
    );
  });

  group('PN-BUG-028 Liquid glass recognize dialog & editor toolbar upgrades', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late VaultServer server;
    late AppHost host;
    late String notePath;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('pn-bug-028-editor-');
      repo = VaultRepository(DirectoryVaultFs(root));
      await repo.init();
      final created = await repo.createNote('', title: '循环系统');
      notePath = created.relativePath;
      library = LibraryController(repo);
      await library.refresh();
      server = VaultServer(repo.fs);
      host = AppHost(
        settings: _LocalSettings(root.path),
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
      await root.delete(recursive: true);
    });

    testWidgets(
      'ImageRecognizeDialog uses Pure liquid glass controls with zero Material chips or BackdropFilter',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1180, 760));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        ImageRecognizeDialogResult? result;
        final stub = _StubRecognizer(
          const NoteImageRecognitionResult(
            markdown:
                '## 左心衰与右心衰\n\n| 项目 | 左心衰 | 右心衰 |\n| --- | --- | --- |\n| 改变 | 肺淤血 | 体淤血 |',
            plainText: '左心衰与右心衰\n项目 左心衰 右心衰\n改变 肺淤血 体淤血',
            tableCount: 1,
            headingCount: 1,
            engineLabel: '本地识别',
          ),
        );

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
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: LiquidGlassButton(
                    label: 'Open',
                    onPressed: () async {
                      result = await showDesktopSpringDialog<ImageRecognizeDialogResult>(
                        context: ctx,
                        builder: (_) => ImageRecognizeDialog(
                          imageBytes: tinyPng,
                          recognizer: stub,
                          canUseVisionAi: true,
                          canUseTextAiPolish: true,
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        // Zero clunky Material chips/buttons & zero muddy BackdropFilter
        expect(find.byType(LiquidGlassDialog), findsOneWidget);
        expect(find.byType(LiquidSegmentedControl<bool>), findsNWidgets(2));
        expect(find.byType(LiquidGlassButton), findsAtLeastNWidgets(7));
        expect(find.byType(ChoiceChip), findsNothing);
        expect(find.byType(ActionChip), findsNothing);
        expect(find.byType(OutlinedButton), findsNothing);
        expect(find.byType(FilledButton), findsNothing);
        expect(find.byType(BackdropFilter), findsNothing);

        // Toggle edit mode and plain/structured mode via liquid segmented controls
        await tester.tap(find.byKey(const ValueKey('image-recognize-edit-tab')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('image-recognize-editor-field')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('image-recognize-plain-chip')));
        await tester.pumpAndSettle();
        final plainField = tester.widget<TextField>(
          find.byKey(const ValueKey('image-recognize-editor-field')),
        );
        expect(plainField.controller!.text, isNot(contains('| --- |')));

        await tester.tap(
          find.byKey(const ValueKey('image-recognize-structured-chip')),
        );
        await tester.pumpAndSettle();
        expect(plainField.controller!.text, contains('| 项目 | 左心衰 | 右心衰 |'));

        await tester.tap(
          find.byKey(const ValueKey('image-recognize-replace-btn')),
        );
        await tester.pumpAndSettle();
        expect(result, isNotNull);
        expect(result!.mode, ImageRecognizeApplyMode.replaceImage);
        expect(result!.markdown, contains('| 项目 | 左心衰 | 右心衰 |'));
      },
      variant: windows,
    );

    testWidgets(
      'NoteEditorPage exposes 20 font sizes, 5 visual table styles, kinetic liquid glass topbar and zero BackdropFilter',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 760));
        addTearDown(() => tester.binding.setSurfaceSize(null));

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
            home: NoteEditorPage(
              library: library,
              host: host,
              relativePath: notePath,
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find
              .byKey(const ValueKey('floating-format-toolbar'))
              .evaluate()
              .isNotEmpty,
        );

        final executedJs = <String>[];
        final editorView = tester.widget<EditorView>(find.byType(EditorView));
        editorView.handle.ready = true;
        editorView.handle.run = (js) async => executedJs.add(js);
        editorView.handle.eval = (js) async => executedJs.add(js);
        editorView.handle.read = (js) async {
          executedJs.add(js);
          if (js.contains('setFontSize') ||
              js.contains('setTableStyle') ||
              js.contains('captureFormatSelection')) {
            return 'true';
          }
          return '';
        };
        editorView.handle.readHtml = () async => '<p>Hello</p>';

        // Zero muddy BackdropFilter anywhere in the editor shell
        expect(find.byType(BackdropFilter), findsNothing);
        // Top-right action bar upgraded to kinetic liquid glass widgets (no clunky OutlinedButton)
        expect(find.byType(LiquidGlassSegmentPill), findsOneWidget);
        expect(find.byKey(const ValueKey('editor-jump-top')), findsOneWidget);
        expect(find.byKey(const ValueKey('editor-jump-bottom')), findsOneWidget);
        expect(find.byKey(const ValueKey('editor-scan-btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('editor-ai-btn')), findsOneWidget);
        expect(find.byType(OutlinedButton), findsNothing);

        // Ordinary Markdown note (docx: false) directly exposes font-size picker!
        expect(find.byKey(const ValueKey('toolbar-size-picker')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('toolbar-size-picker')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('font-size-picker-dialog')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('font-size-option-8')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('font-size-option-10.5')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('font-size-option-24')), findsOneWidget);
        expect(find.byKey(const ValueKey('font-size-option-48')), findsOneWidget);

        // Stepper works smoothly
        await tester.tap(find.byKey(const ValueKey('font-size-step-up')));
        await tester.pumpAndSettle();
        expect(find.text('15pt'), findsWidgets);

        // Picking 24pt dispatches setFontSize("24")
        await tester.tap(find.byKey(const ValueKey('font-size-option-24')));
        await tester.pumpAndSettle();
        expect(
          executedJs.any(
            (cmd) => cmd.contains('window.recordingEditor.setFontSize("24")'),
          ),
          isTrue,
        );

        // Simulate cursor entering a table -> Table style picker pill appears
        editorView.onMessage(
          const EditorMessage('state', {
            'inTable': true,
            'tableStyle': 'modern',
            'heading': 0,
          }),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('toolbar-table-style-picker')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey('toolbar-table-style-picker')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('table-style-picker-dialog')),
          findsOneWidget,
        );
        for (final style in const [
          'modern',
          'minimal',
          'academic',
          'striped',
          'tinted',
        ]) {
          expect(
            find.byKey(ValueKey('table-style-option-$style')),
            findsOneWidget,
          );
        }

        await tester.tap(
          find.byKey(const ValueKey('table-style-option-academic')),
        );
        await tester.pumpAndSettle();
        expect(
          executedJs.any(
            (cmd) =>
                cmd.contains('window.recordingEditor.setTableStyle("academic")'),
          ),
          isTrue,
        );
        expect(tester.takeException(), isNull);
      },
      variant: windows,
    );
  });
}
