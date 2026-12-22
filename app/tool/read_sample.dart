import 'dart:io';

import 'package:recording/docx/ooxml_codec.dart';
import 'package:recording/model/document.dart';

void main() {
  final root = Directory('..\\samples');
  for (final name in ['simple.docx', 'complex.docx', 'corrupt.docx']) {
    final bytes = File('${root.path}\\$name').readAsBytesSync();
    final doc = readDocx(bytes);
    stdout.writeln('$name restricted=${doc.restricted} reasons=${doc.reasons.join('；')} blocks=${doc.blocks.length} preview=${doc.preview.replaceAll('\n', ' | ')}');
  }
  final simple = readDocx(File('${root.path}\\simple.docx').readAsBytesSync());
  if (simple.restricted) {
    stderr.writeln('simple.docx was restricted');
    exitCode = 1;
    return;
  }
  final images = simple.images;
  final out = writeDocx(simple.blocks, images);
  final target = File('${root.path}\\simple-roundtrip.docx');
  target.writeAsBytesSync(out);
  final again = readDocx(out);
  stdout.writeln('roundtrip restricted=${again.restricted} headings=${again.blocks.whereType<ParagraphBlock>().where((b) => b.level > 0).length} tables=${again.blocks.whereType<TableBlock>().length} images=${again.images.length}');
  if (again.restricted || again.blocks.whereType<TableBlock>().isEmpty) {
    exitCode = 2;
  }
}
