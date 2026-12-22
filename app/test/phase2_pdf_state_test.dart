import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/pdf/pdf_reading_state.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  late Directory dir;
  late VaultRepository repo;
  late PdfReadingStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('recording-phase2-pdf-');
    repo = VaultRepository(DirectoryVaultFs(dir));
    await repo.ensureIndex();
    store = PdfReadingStore(repo);
  });

  tearDown(() async {
    await dir.delete(recursive: true);
  });

  test('reading state round-trips with bookmarks, marks and unknown fields', () async {
    final id = await store.entryIdFor('内科护理学/教材.pdf');
    expect(id, isNotEmpty);

    final saved = await store.save(
      PdfReadingState(
        entryId: id,
        file: '内科护理学/教材.pdf',
        bookPath: '内科护理学',
        totalPages: 120,
        page: 37,
        bookmarks: [
          PdfBookmark(
            id: 'bm1',
            page: 12,
            label: '第三章',
            created: DateTime(2026, 11, 5),
          ),
        ],
        marks: [
          PdfMark(
            id: 'mk1',
            page: 37,
            note: '这里没看懂',
            created: DateTime(2026, 11, 5),
          ),
        ],
        extra: const {'future': {'keep': true}},
      ),
    );
    expect(saved.entryId, id);

    final read = await store.read(id);
    expect(read, isNotNull);
    expect(read!.file, '内科护理学/教材.pdf');
    expect(read.bookPath, '内科护理学');
    expect(read.totalPages, 120);
    expect(read.page, 37);
    expect(read.bookmarks.single.label, '第三章');
    expect(read.marks.single.note, '这里没看懂');
    expect(read.extra['future'], {'keep': true});
    expect(read.pageFor(120), 37);
    expect(read.pageFor(10), 10);
    expect(read.pageFor(0), 1);
  });

  test('entry id follows the vault tree and state survives relocation', () async {
    final id = await store.entryIdFor('内科护理学/教材.pdf');
    await store.save(
      PdfReadingState(
        entryId: id,
        file: '内科护理学/教材.pdf',
        bookPath: '内科护理学',
        page: 8,
      ),
    );
    // Same path always resolves to the same stable id.
    expect(await store.entryIdFor('内科护理学/教材.pdf'), id);

    await store.relocate(id, '外科护理学/教材.pdf', '外科护理学');
    final read = await store.read(id);
    expect(read!.file, '外科护理学/教材.pdf');
    expect(read.bookPath, '外科护理学');
    expect(read.page, 8);
  });

  test('deleting a PDF archives its reading state instead of dropping it', () async {
    final id = await store.entryIdFor('内科护理学/教材.pdf');
    await store.save(
      PdfReadingState(
        entryId: id,
        file: '内科护理学/教材.pdf',
        bookPath: '内科护理学',
      ),
    );
    await store.archive(id);
    expect(await store.read(id), isNull);
    final trashed = await repo.fs.list('.recording/trash/pdf');
    expect(trashed.where((node) => node.name.startsWith(id)), isNotEmpty);
  });

  test('corrupt state is ignored and can be rewritten', () async {
    final id = await store.entryIdFor('书/教材.pdf');
    await repo.fs.writeStringAtomic(store.pathFor(id), '{not json');
    expect(await store.read(id), isNull);
    await store.save(
      PdfReadingState(entryId: id, file: '书/教材.pdf', bookPath: '书'),
    );
    expect((await store.read(id))!.bookPath, '书');
  });
}
