import 'package:flutter_test/flutter_test.dart';
import 'package:recording/markdown/html_codec.dart';
import 'package:recording/markdown/markdown_codec.dart';
import 'package:recording/model/document.dart';

void main() {
  test('color, highlight, annotation and bold survive HTML and Markdown cycles', () {
    const id = '9c4165ad-e95f-4b34-b234-1ae627dce006';
    const html = '<p><span data-recording-color="red" data-recording-highlight="yellow" data-recording-comment="$id"><strong>中文 English</strong></span> 正文 <span data-recording-highlight="blue">blue</span></p>';
    final blocks = htmlToBlocks(html);
    final markdown = writeMarkdown(blocks);
    final parsed = parseMarkdown(markdown);
    expect(parsed.protected, isFalse);
    final runs = (parsed.blocks.single as ParagraphBlock).inlines.whereType<TextRun>().toList();
    expect(runs.first.text, '中文 English');
    expect(runs.first.marks, contains(Mark.bold));
    expect(runs.first.color, 'red');
    expect(runs.first.highlight, 'yellow');
    expect(runs.first.commentId, id);
    expect(runs.last.highlight, 'blue');
    final restored = blocksToHtml(parsed.blocks);
    expect(restored, contains('data-recording-comment="$id"'));
    expect(restored, contains('data-recording-color="red"'));
    expect(restored, contains('<strong>中文 English</strong>'));
  });

  test('unknown or broken recording spans protect the source from rewriting', () {
    expect(parseMarkdown('<span data-recording-color="future">x</span>').protected, isTrue);
    expect(parseMarkdown('prefix <span data-recording-color="red">missing').protected, isTrue);
    expect(parseMarkdown('`<span class="code">x</span>`').protected, isFalse);
    expect(parseMarkdown('plain old **text**').protected, isFalse);
  });
}
