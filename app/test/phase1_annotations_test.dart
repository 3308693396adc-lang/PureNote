import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/annotations/annotation_store.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  test('annotations use stable IDs, preserve unknown fields and archive safely', () async {
    final dir = await Directory.systemTemp.createTemp('recording-annotation-');
    final fs = DirectoryVaultFs(dir);
    final store = AnnotationStore(fs);
    final a = await store.create('note-1', '中文句子', '第一条');
    final b = await store.create('note-1', 'English', '第二条');
    await store.create('other-note', '别的记录', '不会混入');
    expect((await store.list('note-1')).items.length, 2);
    final id = a['id'] as String;
    final path = '${AnnotationStore.root}/$id.json';
    final data = jsonDecode(await fs.readString(path)) as Map<String, dynamic>;
    data['future'] = {'keep': true};
    await fs.writeStringAtomic(path, jsonEncode(data));
    await store.update(id, body: '已编辑');
    expect((await store.read(id))?['future'], {'keep': true});
    await store.archive(id);
    expect(await store.read(id), isNull);
    expect((await store.list('note-1')).items.single['id'], b['id']);
    expect((await fs.list('.recording/trash/annotations')).length, 1);
    await dir.delete(recursive: true);
  });

  test('future metadata is never rewritten or removed', () async {
    final dir = await Directory.systemTemp.createTemp('recording-annotation-');
    final fs = DirectoryVaultFs(dir);
    final store = AnnotationStore(fs);
    const id = '9c4165ad-e95f-4b34-b234-1ae627dce006';
    const raw = '{"schema":2,"id":"$id","opaque":"keep"}';
    await fs.writeStringAtomic('${AnnotationStore.root}/$id.json', raw);
    expect((await store.list('note')).unreadable, 1);
    await expectLater(store.update(id, body: 'x'), throwsFormatException);
    await expectLater(store.archive(id), throwsFormatException);
    expect(await fs.readString('${AnnotationStore.root}/$id.json'), raw);
    await dir.delete(recursive: true);
  });

  test('a marked Note and its annotations survive a real save, reopen and Book move', () async {
    final dir = await Directory.systemTemp.createTemp('recording-annotation-roundtrip-');
    final fs = DirectoryVaultFs(dir);
    final repo = VaultRepository(fs);
    await repo.createNotebook('学习');
    await repo.createNotebook('归档');
    final created = await repo.createNote('学习', title: '原记录');
    final before = await repo.readNote(created.relativePath);
    final store = AnnotationStore(fs);
    final annotation = await store.create(before.id, '重要句子', '这是一条批注');
    final saved = await repo.saveNote(relativePath: created.relativePath, expectedHash: before.hash,
      title: '原记录', starred: false,
      html: '<p><span data-recording-color="blue" data-recording-highlight="yellow" data-recording-comment="${annotation['id']}"><strong>重要句子</strong></span> 和正文</p>');
    final other = VaultRepository(DirectoryVaultFs(dir));
    final reopened = await other.readNote(saved.relativePath);
    expect(reopened.id, before.id);
    expect(reopened.protected, isFalse);
    expect(reopened.html, contains('data-recording-comment="${annotation['id']}"'));
    expect(reopened.html, contains('data-recording-color="blue"'));
    expect(reopened.html, contains('data-recording-highlight="yellow"'));
    final moved = await repo.moveEntry(saved.relativePath, '归档');
    final afterMove = await repo.readNote(moved);
    expect(afterMove.id, before.id);
    expect((await store.list(afterMove.id)).items.single['body'], '这是一条批注');
    await dir.delete(recursive: true);
  });
}
