import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/backup/backup_service.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/note_images.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  test('old Note, multiple images, shared reference, unlink, backup and restore', () async {
    final root = await Directory.systemTemp.createTemp('note-images-151');
    final restored = await Directory.systemTemp.createTemp(
      'note-images-restore-151',
    );
    addTearDown(() async {
      await root.delete(recursive: true);
      await restored.delete(recursive: true);
    });
    final fs = DirectoryVaultFs(root), other = DirectoryVaultFs(restored);
    final repo = VaultRepository(fs);
    await repo.init();
    await repo.createNotebook('Book');
    final note = await repo.createNote('Book', title: 'Existing Note');
    final snapshot = await repo.readNote(note.relativePath);
    final store = NoteImages(fs, 'Book');
    final png = Uint8List.fromList(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=',
      ),
    );
    final first = await store.add(png);
    final second = await store.add(png, original: png);
    expect(first, isNot(second));
    final saved = await repo.saveNote(
      relativePath: note.relativePath,
      expectedHash: snapshot.hash,
      title: snapshot.title,
      starred: false,
      html:
          '<p>Old text 保留</p><img src="$first" data-vault-src="$first"><img src="$second" data-vault-src="$second"><p>After</p>',
    );
    final reopened = await VaultRepository(fs).readNote(saved.relativePath);
    expect(reopened.protected, false);
    expect(reopened.html, contains(first));
    expect(reopened.html, contains(second));
    await fs.writeStringAtomic('Book/shared.md', '![shared]($first)\n');
    final unlinked = await repo.saveNote(
      relativePath: reopened.relativePath,
      expectedHash: reopened.hash,
      title: reopened.title,
      starred: false,
      html:
          '<p>Old text 保留</p><img src="$second" data-vault-src="$second"><p>After</p>',
    );
    expect(unlinked.html, isNot(contains(first)));
    expect(await store.read(first), png);
    final backup = await const BackupService().exportVault(fs);
    await const BackupService().restore(other, backup, RestoreMode.merge);
    expect(await NoteImages(other, 'Book').read(first), png);
    expect(await NoteImages(other, 'Book').read(second), png);
    expect(await other.readString('Book/shared.md'), contains(first));
    final entries = await fs.list('Book/assets');
    final original = entries.singleWhere((e) => e.name.contains('-original.'));
    expect(await other.readBytes('Book/assets/${original.name}'), png);
    expect(
      (await VaultRepository(other).readNote(unlinked.relativePath)).html,
      contains(second),
    );
  });
  test('attachment path traversal and unsupported files are refused', () async {
    final root = await Directory.systemTemp.createTemp('image-path-151');
    addTearDown(() => root.delete(recursive: true));
    final images = NoteImages(DirectoryVaultFs(root), 'Book');
    for (final path in [
      '../other.png',
      '/assets/a.png',
      'assets/../../x',
      'https://example.com/a.png',
      'assets/a/b.png',
    ]) {
      expect(() => images.resolve(path), throwsArgumentError);
    }
    await expectLater(images.add([1, 2, 3]), throwsStateError);
  });
}
