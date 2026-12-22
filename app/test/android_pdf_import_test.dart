import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/pdf/pdf_import.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _FailingMove extends DirectoryVaultFs {
  _FailingMove(super.root);
  @override
  Future<void> move(String from, String to) async =>
      throw const FileSystemException('provider move failed');
}

void main() {
  late Directory root, temp;
  late VaultRepository repo;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('recording-pdf-import-');
    temp = await Directory.systemTemp.createTemp('recording-pdf-stage-');
    repo = VaultRepository(DirectoryVaultFs(root));
    await repo.createNotebook('Existing Book');
  });
  tearDown(() async {
    await root.delete(recursive: true);
    await temp.delete(recursive: true);
  });

  test('streamed PDF creates one independent Note only after validation; duplicate names preserve original', () async {
    final data = Uint8List.fromList(List.generate(128 * 1024, (i) => i % 251));
    var validated = false;
    Future<String> upload() => importPdfStream(
      repo: repo,
      book: 'Existing Book',
      fileName: '中文 # & textbook.pdf',
      source: Stream.fromIterable([
        data.sublist(0, 65536),
        data.sublist(65536),
      ]),
      temporaryDirectory: temp,
      validate: (f) async {
        expect(await f.readAsBytes(), data);
        expect(
          (await repo.entriesIn('Existing Book')).length,
          validated ? 1 : 0,
        );
        validated = true;
      },
    );
    final a = await upload(), b = await upload();
    expect(a, isNot(b));
    expect(await repo.fs.readBytes(a), data);
    expect(await repo.fs.readBytes(b), data);
    await repo.ensureIndex(verify: true);
    final entries = await repo.entriesIn('Existing Book');
    expect(entries.length, 2);
    expect(entries.every((e) => e.kind == EntryKind.pdf), isTrue);
    expect(await temp.list().isEmpty, isTrue);
  });

  test(
    'corrupt PDF validation leaves no Note or partial staging file',
    () async {
      await expectLater(
        importPdfStream(
          repo: repo,
          book: 'Existing Book',
          fileName: 'bad.pdf',
          source: Stream.value([1, 2, 3]),
          temporaryDirectory: temp,
          validate: (_) async => throw const FormatException('broken PDF'),
        ),
        throwsFormatException,
      );
      expect(await repo.entriesIn('Existing Book'), isEmpty);
      expect(await temp.list().isEmpty, isTrue);
    },
  );

  test('interrupted provider stream leaves existing Notes intact', () async {
    final old = await repo.createNote('Existing Book', title: 'Keep me');
    final before = await repo.fs.readBytes(old.relativePath);
    Stream<List<int>> broken() async* {
      yield [1, 2, 3];
      throw const FileSystemException('provider disconnected');
    }

    await expectLater(
      importPdfStream(
        repo: repo,
        book: 'Existing Book',
        fileName: 'partial.pdf',
        source: broken(),
        temporaryDirectory: temp,
        validate: (_) async => fail('incomplete stream must not be validated'),
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(await repo.fs.readBytes(old.relativePath), before);
    expect(await temp.list().isEmpty, isTrue);
    expect((await repo.entriesIn('Existing Book')).length, 1);
  });

  test(
    'destination failure cleans hidden staging and creates no PDF Note',
    () async {
      final failing = VaultRepository(_FailingMove(root));
      await expectLater(
        importPdfStream(
          repo: failing,
          book: 'Existing Book',
          fileName: 'failure.pdf',
          source: Stream.value([1, 2, 3]),
          temporaryDirectory: temp,
          validate: (_) async {},
        ),
        throwsA(isA<FileSystemException>()),
      );
      final files = await root
          .list(recursive: true)
          .where((e) => e is File && e.path.endsWith('.pending'))
          .toList();
      expect(files, isEmpty);
      expect(await temp.list().isEmpty, isTrue);
      expect(await repo.entriesIn('Existing Book'), isEmpty);
    },
  );
}
