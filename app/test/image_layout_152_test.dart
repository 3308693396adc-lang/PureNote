import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/vault/note_image_layout.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/backup/backup_service.dart';
import 'package:recording/markdown/markdown_codec.dart';
import 'package:recording/markdown/html_codec.dart';

void main() {
  test('sizes persist separately, identical references remain independent, backups restore', () async {
    final dir = await Directory.systemTemp.createTemp('image-layout-152-'),
        restored = await Directory.systemTemp.createTemp(
          'image-layout-152-restore-',
        );
    addTearDown(() async {
      await dir.delete(recursive: true);
      await restored.delete(recursive: true);
    });
    final fs = DirectoryVaultFs(dir), other = DirectoryVaultFs(restored);
    const html =
        '<p>Original text</p><img src="assets/a.png" data-vault-src="assets/a.png" data-recording-width="200"><img src="assets/a.png" data-vault-src="assets/a.png" data-recording-width="350"><p>After</p>';
    final store = NoteImageLayout(fs, 'note-one');
    await store.load();
    await store.save(html);
    final markdown = writeMarkdown(htmlToBlocks(html));
    expect(markdown, contains('![](assets/a.png)'));
    expect(markdown, isNot(contains('recording-width')));
    await fs.writeStringAtomic('Book/Note.md', markdown);
    await fs.writeBytesAtomic('Book/assets/a.png', [1, 2, 3]);
    final reload = NoteImageLayout(fs, 'note-one');
    await reload.load();
    final applied = reload.apply(blocksToHtml(parseMarkdown(markdown).blocks));
    expect(applied, contains('data-recording-width="200.0"'));
    expect(applied, contains('data-recording-width="350.0"'));
    await const BackupService().restore(
      other,
      await const BackupService().exportVault(fs),
      RestoreMode.merge,
    );
    final back = NoteImageLayout(other, 'note-one');
    await back.load();
    expect(back.apply(blocksToHtml(parseMarkdown(markdown).blocks)), applied);
    await reload.save('<p>Image removed</p>');
    expect(await fs.readBytes('Book/assets/a.png'), [1, 2, 3]);
    expect(jsonDecode(await fs.readString(reload.path))['images'], isEmpty);
  });
  test('future layout and unknown fields are preserved', () async {
    final dir = await Directory.systemTemp.createTemp('future-layout-152-');
    addTearDown(() => dir.delete(recursive: true));
    final fs = DirectoryVaultFs(dir);
    final s = NoteImageLayout(fs, 'one');
    const raw = '{"schema":999,"future":"retain"}';
    await fs.writeStringAtomic(s.path, raw);
    await s.load();
    expect(s.writable, false);
    await expectLater(s.save('<p>x</p>'), throwsStateError);
    expect(await fs.readString(s.path), raw);
  });
}
