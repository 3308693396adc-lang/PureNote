import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/reading_position_store.dart';

class _ReadFailure extends DirectoryVaultFs {
  _ReadFailure(super.root);

  int reads = 0;

  @override
  Future<String> readString(String relative) async {
    if (relative == ReadingPositionStore.storagePath) {
      reads++;
      throw const FileSystemException('temporary read failure');
    }
    return super.readString(relative);
  }
}

void main() {
  const file = ReadingPositionStore.storagePath;
  const path = 'Diary/today.md';
  const first = NoteReadingPosition(scrollY: 150);
  const second = NoteReadingPosition(scrollY: 320);
  late Directory root;
  late DirectoryVaultFs fs;
  late ReadingPositionStore store;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('pn010-');
    fs = DirectoryVaultFs(root);
    store = ReadingPositionStore(fs);
  });
  tearDown(() => root.delete(recursive: true));

  Future<void> editInMemory(ReadingPositionStore session) async {
    await session.saveListOffset('books', 87);
    await session.saveNote(entryId: 'b', relativePath: path, position: second);
    expect(await session.readListOffset('books'), 87);
    expect(
      (await session.readNote(entryId: 'b', relativePath: path))?.scrollY,
      320,
    );
    await session.removeNote(entryId: 'b', relativePath: path);
    await session.flush();
  }

  for (final sample in {
    'truncated JSON': '{"schema":1,',
    'legacy list': '[{"scrollY":153}]',
    'unversioned data': '{"positions":{"keep":true}}',
    'invalid collection': '{"schema":1,"notes":[],"pathIndex":{},"lists":{}}',
    'invalid note':
        '{"schema":1,"notes":{"a":false},"pathIndex":{},"lists":{}}',
    'malformed index':
        '{"schema":1,"notes":{},"pathIndex":{"a":42},"lists":{}}',
    'invalid list offset': '{"schema":1,"notes":{},"pathIndex":{},"lists":{"books":{"offset":-1}}}',
    'unknown schema': '{"schema":2,"keep":"future"}',
  }.entries) {
    test('preserve original bytes for ${sample.key}', () async {
      await fs.ensureDir(ReadingPositionStore.cacheDir);
      await fs.writeStringAtomic(file, sample.value);
      await editInMemory(store);
      expect(await fs.readBytes(file), utf8.encode(sample.value));
    });
  }

  test('an unreadable cache cannot be replaced by an empty session', () async {
    await store.saveNote(entryId: 'a', relativePath: path, position: first);
    final oldBytes = await fs.readBytes(file);
    final unavailable = _ReadFailure(root);
    await editInMemory(ReadingPositionStore(unavailable));
    expect(unavailable.reads, 1);
    expect(await fs.readBytes(file), oldBytes);
    final reopened = ReadingPositionStore(DirectoryVaultFs(root));
    expect(
      (await reopened.readNote(entryId: 'a', relativePath: path))?.scrollY,
      150,
    );
  });

  test(
    'a new ID at the same path never inherits the old scroll position',
    () async {
      await store.saveNote(entryId: 'a', relativePath: path, position: first);
      expect(await store.readNote(entryId: 'b', relativePath: path), isNull);
      expect((await store.readNote(relativePath: path))?.scrollY, 150);
    },
  );

  test(
    'late cleanup of an old ID leaves the new owner intact after restart',
    () async {
      await store.saveNote(entryId: 'a', relativePath: path, position: first);
      await store.saveNote(entryId: 'b', relativePath: path, position: second);
      await store.removeNote(entryId: 'a', relativePath: path);
      final reopened = ReadingPositionStore(DirectoryVaultFs(root));
      expect(
        (await reopened.readNote(entryId: 'b', relativePath: path))?.scrollY,
        320,
      );
      expect((await reopened.readNote(relativePath: path))?.scrollY, 320);
      expect(await reopened.readNote(entryId: 'a', relativePath: path), isNull);
    },
  );

  test('path-only fallback migrates to ID and follows a rename', () async {
    await store.saveNote(relativePath: path, position: first);
    expect(
      (await store.readNote(entryId: 'b', relativePath: path))?.scrollY,
      150,
    );
    await store.saveNote(entryId: 'b', relativePath: path, position: second);
    await store.saveNote(
      entryId: 'b',
      relativePath: 'new.md',
      position: second,
    );
    final reopened = ReadingPositionStore(DirectoryVaultFs(root));
    expect(await reopened.readNote(relativePath: path), isNull);
    expect(
      (await reopened.readNote(entryId: 'b', relativePath: 'new.md'))?.scrollY,
      320,
    );
    await reopened.removeNote(relativePath: 'new.md');
    expect(
      await reopened.readNote(entryId: 'b', relativePath: 'new.md'),
      isNull,
    );
  });
}
