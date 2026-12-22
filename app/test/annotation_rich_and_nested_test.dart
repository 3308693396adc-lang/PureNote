import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/annotations/annotation_rich_content.dart';
import 'package:recording/annotations/annotation_store.dart';
import 'package:recording/markdown/html_codec.dart';
import 'package:recording/markdown/markdown_codec.dart';
import 'package:recording/model/document.dart';
import 'package:recording/model/recording_marks.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/annotation_rich_widgets.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Nested & overlapping annotations codec + vault roundtrip', () {
    const idInner = '11111111-2222-4333-8444-555555555555';
    const idOuter = '22222222-3333-4444-8555-666666666666';
    const idThird = '33333333-4444-4555-8666-777777777777';

    test('recording_marks parses, validates, merges, and strips multi-comment attributes', () {
      expect(parseRecordingCommentIds(idInner), [idInner]);
      expect(parseRecordingCommentIds('$idInner,$idOuter'), [idInner, idOuter]);
      expect(
        parseRecordingCommentIds('$idInner, $idOuter, $idInner'),
        [idInner, idOuter],
      );
      expect(isValidRecordingCommentAttr('$idInner,$idOuter'), isTrue);
      expect(isValidRecordingCommentAttr('not-a-uuid'), isFalse);
      expect(isValidRecordingCommentAttr('$idInner,bad'), isFalse);
      expect(
        mergeRecordingCommentAttrs(idInner, '$idOuter,$idInner,$idThird'),
        '$idInner,$idOuter,$idThird',
      );
      expect(
        stripRecordingMarks(
          '<span data-recording-comment="$idInner,$idOuter">重点词</span>正常字',
        ),
        '重点词正常字',
      );
    });

    test('HTML and Markdown codecs roundtrip nested and stacked comment spans without loss', () {
      const html =
          '<p><span data-recording-comment="$idOuter">完整句子包含</span>'
          '<span data-recording-color="blue" data-recording-highlight="yellow" data-recording-comment="$idInner,$idOuter" data-comment-depth="2"><strong>重点词</strong></span>'
          '<span data-recording-comment="$idOuter">与后文</span></p>';

      final blocks = htmlToBlocks(html);
      final markdown = writeMarkdown(blocks);
      expect(markdown, contains('data-recording-comment="$idInner,$idOuter"'));
      expect(markdown, isNot(contains('data-comment-depth')));

      final parsed = parseMarkdown(markdown);
      expect(parsed.protected, isFalse);
      final para = parsed.blocks.single as ParagraphBlock;
      final runs = para.inlines.whereType<TextRun>().toList();
      expect(runs.length, 3);
      expect(runs[0].commentIds, [idOuter]);
      expect(runs[1].commentIds, [idInner, idOuter]);
      expect(runs[1].color, 'blue');
      expect(runs[1].highlight, 'yellow');
      expect(runs[1].marks, contains(Mark.bold));
      expect(runs[2].commentIds, [idOuter]);

      // Also verify legacy nested <span> tags merge both outer & inner IDs cleanly.
      const nestedRawMd =
          '<span data-recording-comment="$idOuter">前文<span data-recording-comment="$idInner">内词</span>后文</span>';
      final nestedParsed = parseMarkdown(nestedRawMd);
      expect(nestedParsed.protected, isFalse);
      final nestedRuns =
          (nestedParsed.blocks.single as ParagraphBlock).inlines
              .whereType<TextRun>()
              .toList();
      expect(nestedRuns[0].commentIds, [idOuter]);
      expect(nestedRuns[1].commentIds, containsAll([idInner, idOuter]));
      expect(nestedRuns[2].commentIds, [idOuter]);
    });

    test('vault save & reopen preserves stacked annotations and rich annotation bodies', () async {
      final dir = await Directory.systemTemp.createTemp('purenote-nested-ann-');
      addTearDown(() => dir.delete(recursive: true));
      final fs = DirectoryVaultFs(dir);
      final repo = VaultRepository(fs);
      await repo.createNotebook('写作');
      final created = await repo.createNote('写作', title: '批注测试');
      final opened = await repo.readNote(created.relativePath);
      final store = AnnotationStore(fs);

      final inner = await store.create(
        opened.id,
        'feedback',
        '==核心高频词==，可搭配 ==[green]make better use of==',
      );
      final outer = await store.create(
        opened.id,
        'make better use of feedback',
        '| 普通表达 | 六级推荐表达 | 中文 |\n| --- | --- | --- |\n| learn new things | ==acquire new knowledge== | 获取新知识 |',
      );

      final saved = await repo.saveNote(
        relativePath: created.relativePath,
        expectedHash: opened.hash,
        title: '批注测试',
        starred: false,
        html:
            '<p><span data-recording-comment="${outer['id']}">make better use of </span>'
            '<span data-recording-comment="${inner['id']},${outer['id']}">feedback</span></p>',
      );

      final reopened = await VaultRepository(DirectoryVaultFs(dir))
          .readNote(saved.relativePath);
      expect(reopened.protected, isFalse);
      expect(
        reopened.html,
        contains('data-recording-comment="${inner['id']},${outer['id']}"'),
      );
      final list = await AnnotationStore(DirectoryVaultFs(dir)).list(reopened.id);
      expect(list.items.length, 2);
    });
  });

  group('Annotation fluorescent highlights & table recognition engine', () {
    test('applyAnnotationHighlight wraps, switches colors, toggles off, clears, and protects table pipes', () {
      var val = const TextEditingValue(
        text: 'acquire new knowledge 获取新知识',
        selection: TextSelection(baseOffset: 0, extentOffset: 21),
      );
      val = applyAnnotationHighlight(val, 'yellow');
      expect(val.text, '==acquire new knowledge== 获取新知识');
      expect(activeAnnotationHighlight(val), 'yellow');

      // Switch to green without nesting syntax
      val = applyAnnotationHighlight(val, 'green');
      expect(val.text, '==[green]acquire new knowledge== 获取新知识');
      expect(activeAnnotationHighlight(val), 'green');

      // Clicking same color again toggles highlight off cleanly
      val = applyAnnotationHighlight(val, 'green');
      expect(val.text, 'acquire new knowledge 获取新知识');
      expect(activeAnnotationHighlight(val), isNull);

      // Highlighting across a Markdown table row preserves pipe delimiters
      const row = '| learn new things | acquire new knowledge | 获取新知识 |';
      final tableVal = applyAnnotationHighlight(
        const TextEditingValue(
          text: row,
          selection: TextSelection(baseOffset: 0, extentOffset: row.length),
        ),
        'pink',
      );
      expect(
        tableVal.text,
        '| ==[pink]learn new things== | ==[pink]acquire new knowledge== | ==[pink]获取新知识== |',
      );

      // Clear highlight across whole row
      final cleared = applyAnnotationHighlight(
        TextEditingValue(
          text: tableVal.text,
          selection: TextSelection(
            baseOffset: 0,
            extentOffset: tableVal.text.length,
          ),
        ),
        null,
      );
      expect(cleared.text, row);
    });

    test('parseAnnotationInlines parses ==, ==[color], HTML mark, and nested bold/italic', () {
      final spans = parseAnnotationInlines(
        '普通 ==重点== 和 ==[blue]**粗体蓝**== 与 <mark data-highlight="pink">粉标</mark>',
      );
      expect(spans.any((s) => s.text == '重点' && s.highlight == 'yellow'), isTrue);
      expect(
        spans.any((s) => s.text == '粗体蓝' && s.highlight == 'blue' && s.bold),
        isTrue,
      );
      expect(spans.any((s) => s.text == '粉标' && s.highlight == 'pink'), isTrue);
    });

    test('parseAnnotationBlocks recognizes GFM Markdown, shorthand pipe, TSV, and HTML tables', () {
      // 1) Standard Markdown table with highlight inside cell
      final mdBlocks = parseAnnotationBlocks(
        '总结：\n| 普通表达 | 六级推荐表达 | 中文 |\n| --- | --- | --- |\n| learn new things | ==acquire new knowledge== | 获取新知识 |',
      );
      expect(mdBlocks.length, 2);
      expect(mdBlocks[0], isA<AnnotationParagraphBlock>());
      final mdTable = mdBlocks[1] as AnnotationTableBlock;
      expect(mdTable.rows.length, 2);
      expect(mdTable.rows[0], ['普通表达', '六级推荐表达', '中文']);
      expect(mdTable.rows[1][1], '==acquire new knowledge==');

      // 2) TSV table (pasted from Excel/browser)
      final tsvBlocks = parseAnnotationBlocks(
        '普通表达\t六级推荐表达\t中文\nfind mistakes\tidentify mistakes\t发现错误',
      );
      expect(tsvBlocks.single, isA<AnnotationTableBlock>());
      expect((tsvBlocks.single as AnnotationTableBlock).rows.length, 2);

      // 3) HTML table
      final htmlBlocks = parseAnnotationBlocks(
        '<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td><mark>2</mark></td></tr></table>',
      );
      expect(htmlBlocks.single, isA<AnnotationTableBlock>());
      final htmlTable = htmlBlocks.single as AnnotationTableBlock;
      expect(htmlTable.rows[1][1], '==2==');
    });

    test('convertTabularTextToMarkdownTable recognizes TSV automatically and screenshot-style space table heuristically', () {
      // Automatic paste converts TSV immediately
      const tsv = '普通表达\t六级推荐表达\t中文\nfind mistakes\tidentify mistakes\t发现错误';
      final autoTsv = convertTabularTextToMarkdownTable(tsv);
      expect(autoTsv, contains('| 普通表达 | 六级推荐表达 | 中文 |'));
      expect(autoTsv, contains('| find mistakes | identify mistakes | 发现错误 |'));

      // Heuristic conversion handles space-flattened bilingual 3-column table from screenshot
      const screenshotText =
          '普通表达 六级推荐表达 中文\n'
          'learn new things acquire new knowledge 获取新知识\n'
          'find mistakes identify mistakes 发现错误\n'
          'tell me my mistakes point out my mistakes 指出我的错误';
      expect(
        convertTabularTextToMarkdownTable(screenshotText, allowHeuristic: false),
        isNull,
      );
      final converted = convertTabularTextToMarkdownTable(
        screenshotText,
        allowHeuristic: true,
      );
      expect(converted, isNotNull);
      final parsed = parseAnnotationBlocks(converted!);
      expect(parsed.single, isA<AnnotationTableBlock>());
      final rows = (parsed.single as AnnotationTableBlock).rows;
      expect(rows.length, 4);
      expect(rows[0], ['普通表达', '六级推荐表达', '中文']);
      expect(rows[1][2], '获取新知识');
      expect(rows[2][0], 'find mistakes');
      expect(rows[2][1], 'identify mistakes');
      expect(rows[2][2], '发现错误');
      expect(rows[3][2], '指出我的错误');
    });

    test('annotationPlainPreview strips syntax markers and summarizes tables cleanly', () {
      final preview = annotationPlainPreview(
        '==重要==\n| 普通表达 | 六级推荐表达 | 中文 |\n| --- | --- | --- |\n| a | b | c |',
        chinese: true,
      );
      expect(preview, contains('重要'));
      expect(preview, isNot(contains('==')));
      expect(preview, contains('[表格 2×3] 普通表达 · 六级推荐表达 · 中文'));
    });
  });

  group('Annotation rich composer & viewer widgets', () {
    Widget wrap(Widget child) {
      return MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: recordingTheme(Brightness.light),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: SingleChildScrollView(child: child),
          ),
        ),
      );
    }

    testWidgets(
      'AnnotationRichComposer highlights selected text, detects tabular text, converts to table, and previews cleanly',
      (tester) async {
        final ctrl = AnnotationRichTextController(
          text:
              '普通表达 六级推荐表达 中文\n'
              'learn new things acquire new knowledge 获取新知识\n'
              'find mistakes identify mistakes 发现错误',
        );
        addTearDown(ctrl.dispose);

        await tester.pumpWidget(
          wrap(
            AnnotationRichComposer(
              controller: ctrl,
              chinese: true,
              showCtrlEnterHint: true,
              autofocus: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Heuristic banner detects the pasted tabular text immediately
        final detectBanner = find.byKey(
          const ValueKey('annotation-detect-table-banner'),
        );
        expect(detectBanner, findsOneWidget);

        // Tap banner to convert into Markdown table
        await tester.tap(detectBanner);
        await tester.pumpAndSettle();
        expect(ctrl.text, contains('| 普通表达 | 六级推荐表达 | 中文 |'));
        expect(ctrl.text, contains('| --- | --- | --- |'));

        // Select a phrase inside the converted table and apply green fluorescent highlight
        final phrase = 'identify mistakes';
        final idx = ctrl.text.indexOf(phrase);
        expect(idx, greaterThan(0));
        ctrl.selection = TextSelection(
          baseOffset: idx,
          extentOffset: idx + phrase.length,
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('annotation-hl-green')));
        await tester.pumpAndSettle();
        expect(ctrl.text, contains('==[green]identify mistakes=='));

        // Verify live controller TextSpan keeps exact 1:1 text length
        final ctx = tester.element(find.byType(AnnotationRichComposer));
        final builtSpan = ctrl.buildTextSpan(
          context: ctx,
          style: const TextStyle(fontSize: 14),
          withComposing: false,
        );
        expect(builtSpan.toPlainText(), ctrl.text);

        // Toggle preview mode and verify real rendered Table widget appears
        await tester.tap(find.byKey(const ValueKey('annotation-preview-toggle')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('annotation-preview-pane')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('annotation-rendered-table')),
          findsOneWidget,
        );
        expect(find.textContaining('identify mistakes'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('AnnotationBodyView renders both full and compact tables with fluorescent highlights', (
      tester,
    ) async {
      const sample =
          '记住 ==高频替换词==：\n'
          '| 普通表达 | 六级推荐表达 | 中文 |\n'
          '| --- | --- | --- |\n'
          '| learn new things | ==[yellow]acquire new knowledge== | 获取新知识 |\n'
          '| find mistakes | ==[pink]identify mistakes== | 发现错误 |\n'
          '| tell me my mistakes | ==[blue]point out my mistakes== | 指出我的错误 |';

      await tester.pumpWidget(
        wrap(
          const Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnnotationBodyView(sample, chinese: true),
              SizedBox(height: 16),
              AnnotationBodyView(
                sample,
                compact: true,
                selectable: false,
                chinese: true,
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('annotation-rendered-table')),
        findsNWidgets(2),
      );
      expect(find.textContaining('还有 1 行'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
