import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:recording/pdf/pdf_import.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  testWidgets(
    'native PDF import/open: text, Chinese, scan, large and damaged',
    (tester) async {
      await tester.runAsync(() async {
        final work = Platform.environment['RECORDING_QA_OUTPUT']!;
        final temp = await Directory.systemTemp.createTemp(
          'recording-native-pdf-',
        );
        final stage = Directory(p.join(temp.path, 'stage'));
        final vault = Directory(p.join(temp.path, 'vault'));
        final results = <Map<String, Object>>[];
        Pdfrx.cacheDirectoryPath = p.join(temp.path, 'pdfium-cache');
        await Directory(Pdfrx.cacheDirectoryPath!).create(recursive: true);
        final fs = DirectoryVaultFs(vault);
        final repo = VaultRepository(fs);
        await repo.createNotebook('PDF QA');
        try {
          for (final (name, pages) in [
            ('small-native.pdf', 1),
            ('中文教材 # & 课程.pdf', 6),
            ('scanned.pdf', 1),
            ('large-80-pages.pdf', 80),
          ]) {
            final source = File(p.join(work, 'fixtures', name));
            final relative = await importPdfStream(
              repo: repo,
              book: 'PDF QA',
              fileName: name,
              source: source.openRead(),
              temporaryDirectory: stage,
            );
            final target = File(fs.resolve(relative));
            final sourceHash = (await sha256.bind(source.openRead()).first)
                .toString();
            final targetHash = (await sha256.bind(target.openRead()).first)
                .toString();
            expect(targetHash, sourceHash);
            final doc = await PdfDocument.openFile(target.path);
            try {
              expect(doc.pages.length, pages);
              final bitmap = await doc.pages.first.render(
                width: 300,
                height: 400,
              );
              expect(bitmap, isNotNull);
              bitmap?.dispose();
            } finally {
              await doc.dispose();
            }
            results.add({
              'file': name,
              'pages': pages,
              'bytes': await target.length(),
              'sha256': targetHash,
              'status': 'PASS',
            });
          }
          final corrupt = File(p.join(work, 'fixtures', 'damaged.pdf'));
          await expectLater(
            importPdfStream(
              repo: repo,
              book: 'PDF QA',
              fileName: 'damaged.pdf',
              source: corrupt.openRead(),
              temporaryDirectory: stage,
            ),
            throwsFormatException,
          );
          await repo.ensureIndex(verify: true);
          expect((await repo.entriesIn('PDF QA')).length, 4);
          results.add({
            'file': 'damaged.pdf',
            'status': 'PASS',
            'result': 'rejected, no Note created',
          });
        } finally {
          await File(
            p.join(work, 'windows-pdf-native.json'),
          ).writeAsString(const JsonEncoder.withIndent('  ').convert(results));
          await temp.delete(recursive: true);
        }
      });
    },
  );
}
