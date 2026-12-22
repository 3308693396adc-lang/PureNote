import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/ai/sse.dart';
import 'package:recording/secrets/dpapi.dart';
import 'package:recording/backup/backup_service.dart';
import 'package:recording/docx/ooxml_codec.dart';
import 'package:recording/markdown/html_codec.dart';
import 'package:recording/markdown/markdown_codec.dart';
import 'package:recording/model/document.dart';
import 'package:recording/ui/plus_visibility.dart';
import 'package:recording/util/ids.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  test('markdown keeps headings, marks, nested numbers, tasks and tables', () {
    const source = '''
# 标题

正文 **粗** *斜* <u>下</u> ~~删~~ [链接](https://example.com)

1. 甲
   1. 子项
2. 乙

- 圆点
  - 缩进

- [x] 完成
- [ ] 未完成

> 引用

| 列 | 值 |
| --- | --- |
| 甲 | 乙 |

![图](assets/a.png)
''';
    final body = parseMarkdown(source);
    expect(body.protected, isFalse);
    final written = writeMarkdown(body.blocks);
    final again = parseMarkdown(written);
    expect(again.protected, isFalse);
    expect(written, contains('2. 乙'));
    expect(written, contains('1. 子项'));
    expect(written, contains('<u>下</u>'));
    expect(written, contains('- [x] 完成'));
    expect(written, contains('- [ ] 未完成'));
    expect(written, contains('| 列 | 值 |'));
    expect(written, contains('assets/a.png'));
    final link = again.blocks.whereType<ParagraphBlock>().firstWhere((block) => plainInlines(block.inlines).contains('链接'));
    final linked = link.inlines.whereType<TextRun>().firstWhere((run) => run.text.contains('链接'));
    expect(linked.link, 'https://example.com');
    expect(linked.text, contains('链接'));
  });

  test('ordered counters resume after a nested item', () {
    final blocks = [
      const ListItemBlock(kind: ListKind.ordered, inlines: [TextRun('甲')]),
      const ListItemBlock(kind: ListKind.ordered, indent: 1, inlines: [TextRun('子')]),
      const ListItemBlock(kind: ListKind.ordered, inlines: [TextRun('乙')]),
      const ListItemBlock(kind: ListKind.bullet, inlines: [TextRun('点')]),
      const ListItemBlock(kind: ListKind.ordered, inlines: [TextRun('再')]),
    ];
    final written = writeMarkdown(blocks);
    expect(written, contains('1. 甲'));
    expect(written, contains('1. 子'));
    expect(written, contains('2. 乙'));
    expect(written, contains('1. 再'));
  });

  test('wikilink stays protected and is not rewritten', () {
    const source = '[[内部链接]]\n';
    final parsed = parseNoteSource(source);
    expect(parsed.protected, isTrue);
  });

  test('html round trip matches TipTap task and table markup', () {
    const html = '<h1>标题</h1><p>普通 <strong>粗</strong> <em>斜</em> <u>下</u> <s>删</s> <a href="https://example.com" target="_blank">链接</a></p>'
        '<ul><li><p>圆点</p><ul><li><p>缩进</p></li></ul></li></ul>'
        '<ol><li><p>序号</p></li></ol>'
        '<ul data-type="taskList"><li data-type="taskItem" data-checked="true"><label><input type="checkbox" checked="checked"><span></span></label><div><p>完成</p></div></li></ul>'
        '<blockquote><p>引用</p></blockquote>'
        '<table><colgroup><col></colgroup><tbody><tr><th><p>列</p></th><th><p>值</p></th></tr><tr><td><p>甲</p></td><td><p>乙</p></td></tr></tbody></table>';
    final blocks = htmlToBlocks(html);
    expect(blocks.whereType<TableBlock>(), isNotEmpty);
    expect(blocks.whereType<ListItemBlock>().any((item) => item.kind == ListKind.task && item.checked), isTrue);
    final back = blocksToHtml(blocks);
    final again = htmlToBlocks(back);
    expect(again.whereType<TableBlock>().single.rows.length, 2);
    expect(plainInlines((again.first as ParagraphBlock).inlines), '标题');
    final shown = htmlForEditor(back, (src) => 'http://127.0.0.1/vault/$src');
    expect(shown.contains('data:'), isFalse);
  });

  test('illegal file names are sanitized', () {
    expect(sanitizeFileName('a/b:c'), 'a b c');
    expect(sanitizeFileName('a/b:c').contains(RegExp(r'[\\/:*?"<>|]')), isFalse);
    expect(sanitizeFileName('CON'), 'CON-Note');
    expect(sanitizeFileName('  '), 'Untitled');
    expect(sanitizeFileName('..'), 'Untitled');
  });

  test('docx round trip keeps heading, list and table', () {
    final blocks = [
      const ParagraphBlock(level: 1, inlines: [TextRun('标题')]),
      const ParagraphBlock(inlines: [TextRun('粗', marks: {Mark.bold}), TextRun('常')]),
      const ListItemBlock(kind: ListKind.ordered, inlines: [TextRun('一')]),
      const ListItemBlock(kind: ListKind.ordered, inlines: [TextRun('二')]),
      const ListItemBlock(kind: ListKind.bullet, inlines: [TextRun('点')]),
      const TableBlock(rows: [
        [TableCell(inlines: [TextRun('A')]), TableCell(inlines: [TextRun('B')])],
        [TableCell(inlines: [TextRun('1')]), TableCell(inlines: [TextRun('2')])],
      ]),
    ];
    final read = readDocx(writeDocx(blocks, const {}));
    expect(read.restricted, isFalse);
    expect((read.blocks.first as ParagraphBlock).level, 1);
    expect(plainInlines((read.blocks.first as ParagraphBlock).inlines), '标题');
    final items = read.blocks.whereType<ListItemBlock>().toList();
    expect(items.where((item) => item.kind == ListKind.ordered).length, 2);
    expect(items.where((item) => item.kind == ListKind.bullet).length, 1);
    expect(read.blocks.whereType<TableBlock>().single.rows.length, 2);
  });

  test('paragraph list styles from Word stay lists', () {
    const document = '''
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
<w:p><w:pPr><w:pStyle w:val="ListNumber"/></w:pPr><w:r><w:t>第一项</w:t></w:r></w:p>
<w:p><w:pPr><w:pStyle w:val="ListBullet"/></w:pPr><w:r><w:t>圆点</w:t></w:r></w:p>
</w:body></w:document>''';
    final archive = Archive()..addFile(ArchiveFile('word/document.xml', utf8.encode(document).length, utf8.encode(document)));
    final read = readDocx(Uint8List.fromList(ZipEncoder().encode(archive)));
    final items = read.blocks.whereType<ListItemBlock>().toList();
    expect(items.map((item) => item.kind).toList(), [ListKind.ordered, ListKind.bullet]);
    final packed = ZipDecoder().decodeBytes(writeDocx(read.blocks, const {}));
    final xml = utf8.decode(packed.files.firstWhere((file) => file.name == 'word/document.xml').content as List<int>);
    expect(xml, contains('numPr'));
  });

  test('formula docx is restricted and corrupt bytes are rejected', () {
    final archive = Archive()
      ..addFile(ArchiveFile(
        'word/document.xml',
        0,
        utf8.encode('<w:document><w:body><w:p><m:oMath/><w:r><w:t>公式</w:t></w:r></w:p></w:body></w:document>'),
      ));
    final file = archive.files.single;
    file.size = (file.content as List<int>).length;
    final bytes = Uint8List.fromList(ZipEncoder().encode(archive));
    final restricted = readDocx(bytes);
    expect(restricted.restricted, isTrue);
    expect(restricted.reasons.join(), contains('equations'));
    expect(readDocx(Uint8List.fromList([1, 2, 3, 4])).restricted, isTrue);
  });

  test('dpapi round trip does not leave the key in plaintext', () {
    final blob = protectData(utf8.encode('sk-test-value'));
    expect(utf8.decode(blob, allowMalformed: true).contains('sk-test-value'), isFalse);
    expect(utf8.decode(unprotectData(blob)), 'sk-test-value');
  });

  test('sse extracts content and redacts keys', () {
    final parser = SseParser();
    final events = parser.add('data: {"choices":[{"delta":{"content":"你好"}}]}\n\ndata: [DONE]\n');
    expect(parseDelta(events.first.data).content, '你好');
    expect(parseDelta(events.last.data).done, isTrue);
    expect(publicAiError(401, '{"error":{"message":"bad sk-abcdef"}}'), 'API key is invalid or expired');
  });

  test('plus button hides after scrolling stops and stays for a short list', () async {
    final plus = PlusVisibility(hold: const Duration(milliseconds: 40));
    plus.setScrollable(true);
    plus.onScroll();
    expect(plus.visible, isTrue);
    plus.onScrollEnd();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(plus.visible, isFalse);
    plus.setScrollable(false);
    expect(plus.visible, isTrue);
    plus.dispose();
  });

  test('vault survives restart, conflict and trash', () async {
    final root = await Directory.systemTemp.createTemp('recording-vault');
    final repo = VaultRepository(DirectoryVaultFs(root));
    await repo.init();
    final book = await repo.createNotebook('日常');
    final note = await repo.createNote(book.name, title: '今天');
    final saved = await repo.saveNote(
      relativePath: note.relativePath,
      expectedHash: (await repo.readNote(note.relativePath)).hash,
      title: '今天',
      html: '<p>你好 <strong>世界</strong></p>',
      starred: false,
    );
    final reopened = VaultRepository(DirectoryVaultFs(root));
    final again = await reopened.readNote(saved.relativePath);
    expect(again.markdown, contains('你好'));
    expect(again.markdown, contains('**世界**'));
    expect(() => reopened.saveNote(relativePath: saved.relativePath, expectedHash: 'stale', title: '今天', html: '<p>新</p>', starred: false), throwsA(isA<SaveConflict>()));
    await reopened.trashEntry(saved.relativePath);
    expect(await reopened.entriesIn(book.name), isEmpty);
    final trash = await reopened.trash();
    await reopened.restoreTrash(trash.single.id);
    expect((await reopened.entriesIn(book.name)).single.title, '今天');
    await root.delete(recursive: true);
  });

  test('backup rejects path traversal and restores a note', () async {
    final root = await Directory.systemTemp.createTemp('recording-zip');
    final fs = DirectoryVaultFs(root);
    final repo = VaultRepository(fs);
    await repo.init();
    final book = await repo.createNotebook('护理');
    await repo.createNote(book.name, title: '记录');
    final zip = await const BackupService().exportVault(fs);
    final other = await Directory.systemTemp.createTemp('recording-zip-out');
    final dest = DirectoryVaultFs(other);
    await const BackupService().restore(dest, zip, RestoreMode.replace);
    expect(await dest.exists('护理'), isTrue);

    final evil = Archive();
    final payload = utf8.encode('nope');
    evil.addFile(ArchiveFile('../nope.txt', payload.length, payload));
    final evilBytes = Uint8List.fromList(ZipEncoder().encode(evil));
    final written = await const BackupService().restore(dest, evilBytes, RestoreMode.replace);
    expect(written, 0);
    expect(await File('${other.path}${Platform.pathSeparator}nope.txt').exists(), isFalse);
    await root.delete(recursive: true);
    await other.delete(recursive: true);
  });
}
