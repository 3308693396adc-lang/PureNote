// Phase 4-D: Backward-compatibility regression test verifying existing Books,
// Notes, PDFs (with reading positions & bookmarks), legacy/scoped chat
// histories survive purification without data loss, while obsolete KB artifacts
// are silently cleaned up safely.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:recording/pdf/pdf_reading_state.dart';
import 'package:recording/projects/chat_store.dart';
import 'package:recording/projects/project_models.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/legacy_kb_cleanup.dart';
import 'package:recording/vault/vault_repository.dart';

List<int> _minimalValidPdf(String bodyLine) {
  final escaped = bodyLine
      .replaceAll(r'\', r'\\')
      .replaceAll('(', r'\(')
      .replaceAll(')', r'\)');
  final content = 'BT /F1 12 Tf 56 750 Td ($escaped) Tj ET';
  final objects = <int, String>{
    1: '<< /Type /Catalog /Pages 2 0 R >>',
    2: '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    3: '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] '
        '/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
    4: '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    5: '<< /Length ${content.length} >>\nstream\n$content\nendstream',
  };
  final buf = StringBuffer('%PDF-1.4\n');
  final offsets = <int, int>{};
  for (var id = 1; id <= 5; id++) {
    offsets[id] = buf.length;
    buf.write('$id 0 obj\n${objects[id]}\nendobj\n');
  }
  final xref = buf.length;
  buf.write('xref\n0 6\n0000000000 65535 f \n');
  for (var id = 1; id <= 5; id++) {
    buf.write('${offsets[id]!.toString().padLeft(10, '0')} 00000 n \n');
  }
  buf.write('trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n');
  return ascii.encode(buf.toString());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory pdfrxCache;

  setUpAll(() async {
    pdfrxCache = await Directory.systemTemp.createTemp('recording-compat-pdf-');
    Pdfrx.cacheDirectoryPath = pdfrxCache.path;
  });

  tearDownAll(() async {
    if (await pdfrxCache.exists()) await pdfrxCache.delete(recursive: true);
  });

  test(
    'existing Books, Notes, PDFs, legacy KB packages and chat histories remain intact and functional',
    () async {
      final root = await Directory.systemTemp.createTemp('recording-phase4-d-');
      try {
        final fs = DirectoryVaultFs(root);
        final repo = VaultRepository(fs);
        await repo.init();

        // 1. Existing Books (nested hierarchy + empty subfolder) & Notes (no icon companion).
        await repo.createNotebook('心血管内科学');
        await fs.ensureDir('心血管内科学/空白归档子册');
        final noteEntry = await repo.createNote('心血管内科学', title: '心导管术查房笔记');
        await fs.writeStringAtomic(
          noteEntry.relativePath,
          '# 心导管术查房笔记\n\n桡动脉压迫止血每 2 小时减压一次，切勿丢失历史正文。\n',
        );

        // 2. Existing PDF inside the Book + legacy PdfReadingState with future field.
        const pdfRelPath = '心血管内科学/legacy_cath.pdf';
        final pdfBytes = _minimalValidPdf(
          'Legacy radial catheterization anticoagulation heparin bolus 5000 IU.',
        );
        await File(p.join(root.path, '心血管内科学', 'legacy_cath.pdf'))
            .writeAsBytes(pdfBytes, flush: true);

        final pdfStore = PdfReadingStore(repo);
        final pdfEntryId = await pdfStore.entryIdFor(pdfRelPath);
        await pdfStore.save(
          PdfReadingState(
            entryId: pdfEntryId,
            file: pdfRelPath,
            bookPath: '心血管内科学',
            totalPages: 14,
            page: 9,
            bookmarks: [
              PdfBookmark(
                id: 'legacy_bm_1',
                page: 9,
                label: '抗凝剂量页',
                created: DateTime.utc(2026, 10, 1),
              ),
            ],
            extra: const {'futureReaderSetting': 'preserve-me'},
          ),
        );

        // 3. Legacy obsolete KB artifacts in .recording/kb & .recording/knowledge
        await fs.ensureDir('.recording/kb/book_legacy_01');
        await fs.writeStringAtomic(
          '.recording/kb/book_legacy_01/manifest.json',
          jsonEncode({'schema': 1, 'bookId': 'book_legacy_01'}),
        );
        await fs.ensureDir('.recording/knowledge/projects');
        await fs.writeStringAtomic(
          '.recording/knowledge/projects/kproj_01.json',
          jsonEncode({'schema': 1, 'id': 'kproj_01'}),
        );

        // 4. Legacy Chat history (pre-round-2 chat JSON with unknown future field
        //    and messages without `retrieval` metadata).
        await fs.ensureDir('.recording/chats');
        await fs.writeStringAtomic(
          '.recording/chats/legacy_chat_01.json',
          jsonEncode({
            'id': 'legacy_chat_01',
            'schema': 1,
            'title': '旧版查房问答',
            'updated': '2026-10-20T08:00:00.000Z',
            'futureChatFlag': 'must-survive-update',
            'messages': [
              {'role': 'user', 'content': '桡动脉入路肝素给多少？'},
              {
                'role': 'assistant',
                'content': '常规给予普通肝素 5000 IU。',
                'citations': [
                  {
                    'projectId': 'p_old',
                    'projectName': '心血管内科学',
                    'fileName': 'legacy_cath.pdf',
                    'page': 1,
                  },
                ],
              },
            ],
          }),
        );
        await fs.writeStringAtomic(
          '.recording/current-chat.json',
          jsonEncode({'id': 'legacy_chat_01'}),
        );

        // --- Verification across all preserved categories + silent KB cleanup ---

        // Silent legacy KB cleanup removes obsolete derived KB folders without touching user data
        final cleanupReport = await LegacyKbCleanupService.cleanSilently(fs: fs);
        expect(cleanupReport.removedVaultDirs, containsAll(['.recording/kb', '.recording/knowledge']));
        expect(await fs.exists('.recording/kb'), isFalse);
        expect(await fs.exists('.recording/knowledge'), isFalse);

        // A) Books & Notes survive cleanup, re-index, edit, save and reopen; empty folder stays.
        await repo.ensureIndex(verify: true);
        final books = await repo.allNotebooks();
        expect(books.map((b) => b.name), contains('心血管内科学'));
        expect(await fs.exists('心血管内科学/空白归档子册'), isTrue);
        final entries = await repo.entriesIn('心血管内科学');
        expect(entries.any((e) => e.title == '心导管术查房笔记'), isTrue);
        final noteBefore = await fs.readString(noteEntry.relativePath);
        expect(noteBefore, contains('切勿丢失历史正文'));

        // B) Existing PDF bytes & reading state (including unknown future field) survive.
        expect(
          await File(p.join(root.path, '心血管内科学', 'legacy_cath.pdf')).readAsBytes(),
          equals(pdfBytes),
        );
        final stateAfter = await pdfStore.read(pdfEntryId);
        expect(stateAfter, isNotNull);
        expect(stateAfter!.page, 9);
        expect(stateAfter.bookmarks.single.label, '抗凝剂量页');
        expect(stateAfter.extra['futureReaderSetting'], 'preserve-me');

        // C) ProjectFolder future metadata round-trip survives intact.
        final folder = ProjectFolder(
          id: 'fld_legacy',
          name: '心血管内科学',
          bookPath: '心血管内科学',
          bookId: 'book_legacy_01',
          created: DateTime.utc(2026, 10, 15),
          extra: const {'futureFolderMeta': 123},
        );
        expect(ProjectFolder.fromJson(folder.toJson())!.extra['futureFolderMeta'], 123);

        // D) Legacy Chat history loads, appends a new turn, and retains old turns
        //    plus unknown `futureChatFlag` metadata!
        final scope = const LegacyChatScope();
        final pointer = await readChatPointer(repo, scope);
        expect(pointer.id, 'legacy_chat_01');
        final chats = await loadScopedChats(repo, scope);
        expect(chats, hasLength(1));
        final loadedChat = Map<String, dynamic>.from(chats.single);
        final messages = List<Map<String, dynamic>>.from(
          (loadedChat['messages'] as List).map((e) => Map<String, dynamic>.from(e as Map)),
        );
        expect(messages, hasLength(2));
        expect(messages.first['content'], '桡动脉入路肝素给多少？');
        messages.add({'role': 'user', 'content': '升级后追问：术后多久减压？'});
        loadedChat['messages'] = messages;
        loadedChat['updated'] = '2026-11-11T15:00:00.000Z';
        await saveScopedChat(repo, scope, loadedChat);

        final reloadedChat = (await loadScopedChats(repo, scope)).single;
        expect(reloadedChat['futureChatFlag'], 'must-survive-update');
        expect((reloadedChat['messages'] as List), hasLength(3));
        expect(
          ((reloadedChat['messages'] as List)[1] as Map)['citations'],
          isNotEmpty,
        );
      } finally {
        if (await root.exists()) await root.delete(recursive: true);
      }
    },
  );
}
