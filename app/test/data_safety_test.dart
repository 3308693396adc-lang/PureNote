import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/backup/backup_service.dart';
import 'package:recording/docx/ooxml_codec.dart';
import 'package:recording/markdown/html_codec.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';
import 'package:recording/state/library_controller.dart';

Uint8List pack(Map<String, String> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    final bytes = utf8.encode(entry.value);
    archive.addFile(ArchiveFile(entry.key, bytes.length, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  test('header images and unknown Word inline content are never silently dropped', () {
    const ns = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main';
    for (final header in [
      '<x:hdr xmlns:x="$ns"><x:p><x:r><x:drawing/></x:r></x:p></x:hdr>',
      '<x:hdr xmlns:x="$ns"><x:p><x:r><x:t>header text</x:t></x:r></x:p></x:hdr>',
    ]) {
      expect(readDocx(pack({'word/document.xml': '<w:document xmlns:w="$ns"><w:body><w:p><w:r><w:t>body</w:t></w:r></w:p></w:body></w:document>', 'word/header1.xml': header})).restricted, isTrue);
    }
    for (final body in [
      '<w:p><w:customXml><w:r><w:t>must not disappear</w:t></w:r></w:customXml></w:p>',
      '<w:p><w:r><w:drawing/></w:r></w:p>',
      '<w:p><w:r><w:unknown><w:t>must not disappear</w:t></w:unknown></w:r></w:p>',
    ]) {
      expect(readDocx(pack({'word/document.xml':'<w:document xmlns:w="$ns"><w:body>$body</w:body></w:document>'})).restricted, isTrue);
    }
  });
  test('Office lock files stay on disk but are excluded from entries and backups', () async {
    final root = await Directory.systemTemp.createTemp('recording-office-lock-');
    addTearDown(() => root.delete(recursive: true));
    final fs = DirectoryVaultFs(root);
    final repo = VaultRepository(fs);
    await repo.init();
    await repo.createNotebook('book');
    await repo.createNote('book', title: 'note');
    await fs.writeStringAtomic(r'book/~$report.docx', 'temporary Office lock');
    expect((await repo.entriesIn('book')).single.title, 'note');
    final archive = ZipDecoder().decodeBytes(await const BackupService().exportVault(fs));
    expect(archive.files.any((file) => file.name.contains(r'~$')), isFalse);
    expect(await fs.exists(r'book/~$report.docx'), isTrue);
  });
  test('returning from a notebook restores the all-notebooks view and settings entry', () async {
    final root = await Directory.systemTemp.createTemp('recording-navigation-');
    addTearDown(() => root.delete(recursive: true));
    final controller = LibraryController(VaultRepository(DirectoryVaultFs(root)));
    addTearDown(controller.dispose);
    await controller.createNotebook('test');
    await controller.createNote(title: 'note');
    expect(controller.section, 'notebook');
    await controller.showAll();
    expect(controller.notebook, isNull);
    expect(controller.section, 'all');
    expect(controller.query, isEmpty);
    expect(controller.notebooks.single.name, 'test');
  });
  test('pasted table and list images fail safely instead of disappearing on save', () {
    expect(() => htmlToBlocks('<table><tr><td><p>x<img src="assets/a.png"></p></td></tr></table>'), throwsUnsupportedError);
    expect(() => htmlToBlocks('<ul><li><p>x<img src="assets/a.png"></p></li></ul>'), throwsUnsupportedError);
    expect(htmlToBlocks('<table><tr><td><p>x</p></td></tr></table><img src="assets/a.png">'), hasLength(2));
  });
  test('exported backup removes legacy plaintext key fields', () async {
    final root = await Directory.systemTemp.createTemp('recording-scrub-');
    addTearDown(() => root.delete(recursive: true));
    final fs = DirectoryVaultFs(root);
    await fs.writeStringAtomic(
      '.recording/settings.json',
      jsonEncode({
        'apiKey': 'fake-secret',
        'deepseekApiKey': 'fake-secret',
        'token': 'fake-secret',
        'theme': 'dark',
      }),
    );
    final zip = await const BackupService().exportVault(fs);
    final archive = ZipDecoder().decodeBytes(zip);
    final text = utf8.decode(archive.files.singleWhere((f)=>f.name=='.recording/settings.json').content as List<int>);
    expect(text, isNot(contains('fake-secret')));
    expect(jsonDecode(text)['theme'], 'dark');
  });

  test('duplicate backup names fail before any disk writes', () async {
    final root = await Directory.systemTemp.createTemp('recording-duplicate-');
    addTearDown(() => root.delete(recursive: true));
    final fs = DirectoryVaultFs(root);
    final zip = pack({
      'book/first.md': 'first',
      'book/NOTE.md': 'one',
      'book/note.md': 'two',
    });
    await expectLater(
      const BackupService().restore(fs, zip, RestoreMode.replace),
      throwsFormatException,
    );
    expect(await root.list().toList(), isEmpty);
  });

  test('footnotes, simple fields, alternate namespace objects and table images are protected', () {
    for (final content in [
      '<x:p><x:r><x:footnoteReference x:id="1"/></x:r></x:p>',
      '<x:p><x:fldSimple x:instr="PAGE"/></x:p>',
      '<x:p><x:r><x:object/></x:r></x:p>',
      '<x:tbl><x:tr><x:tc><x:p><x:r><x:drawing/></x:r></x:p></x:tc></x:tr></x:tbl>',
    ]) {
      final read = readDocx(
        pack({
          'word/document.xml':
              '<x:document xmlns:x="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><x:body>$content</x:body></x:document>',
        }),
      );
      expect(read.restricted, isTrue);
    }
  });
}
