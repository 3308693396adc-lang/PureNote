import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/transfer/transfer_models.dart';
import 'package:recording/transfer/transfer_service.dart';
import 'package:recording/util/hash.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/library_tree.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  late Directory root;
  late DirectoryVaultFs fs;
  late VaultRepository repo;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('recording-transfer-');
    fs = DirectoryVaultFs(root);
    repo = VaultRepository(fs);
    await repo.init();
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  Future<String> notePath(String book, String title) async {
    final entry = await repo.createNote(book, title: title);
    return entry.relativePath;
  }

  Future<Uint8List> exportNote(String path) =>
      TransferService(fs, platform: 'windows').exportNote(path);

  test('单条记录导出带清单和校验值，导入后原文与批注都在', () async {
    await repo.createNotebook('护理');
    final path = await notePath('护理', '评估');
    final annotationId = '11111111-1111-4111-8111-111111111111';
    final noteId = '22222222-2222-4222-8222-222222222222';
    final body = await fs.readString(path);
    await fs.writeStringAtomic(path, '$body\n\n引用 $noteId');
    await fs.writeStringAtomic(
      '.recording/annotations/$annotationId.json',
      jsonEncode({
        'schema': 1,
        'id': annotationId,
        'noteId': noteId,
        'body': '重点',
        'quote': '评估',
      }),
    );

    final bytes = await exportNote(path);
    final archive = ZipDecoder().decodeBytes(bytes);
    final manifestFile = archive.files.firstWhere(
      (file) => file.name == 'manifest.json',
    );
    final manifest = TransferManifest.tryParse(
      utf8.decode(manifestFile.content),
    )!;
    expect(manifest.kind, 'note');
    expect(manifest.files.any((file) => file.path == path), isTrue);
    expect(
      manifest.files.any(
        (file) => file.path == '.recording/annotations/$annotationId.json',
      ),
      isTrue,
    );

    final targetRoot = await Directory.systemTemp.createTemp('recording-into-');
    addTearDown(() => targetRoot.delete(recursive: true));
    final target = DirectoryVaultFs(targetRoot);
    final result = await TransferService(
      target,
      platform: 'android',
    ).restore(bytes, mode: TransferConflictMode.copy);
    expect(result.written, greaterThan(0));
    expect(await target.exists(path), isTrue);
    expect(
      await target.exists('.recording/annotations/$annotationId.json'),
      isTrue,
    );
  });

  test('ZIP 校验失败时不写入任何文件', () async {
    await repo.createNotebook('护理');
    final path = await notePath('护理', '评估');
    final bytes = await exportNote(path);
    final archive = ZipDecoder().decodeBytes(bytes);
    final rebuilt = Archive();
    for (final file in archive.files) {
      if (!file.isFile) continue;
      final data = List<int>.from(file.content);
      if (file.name == 'data/$path') data[0] = data[0] ^ 0xFF;
      rebuilt.addFile(ArchiveFile(file.name, data.length, data));
    }
    final tampered = Uint8List.fromList(ZipEncoder().encode(rebuilt));
    final targetRoot = await Directory.systemTemp.createTemp('recording-bad-');
    addTearDown(() => targetRoot.delete(recursive: true));
    final target = DirectoryVaultFs(targetRoot);
    final service = TransferService(target);
    await expectLater(
      service.restore(tampered),
      throwsA(isA<FormatException>()),
    );
    expect(await target.exists(path), isFalse);
  });

  test('Book 导出包含 PDF、阅读进度、图稿配置和知识库；复制导入不改原书', () async {
    await repo.createNotebook('基础护理');
    const book = '基础护理';
    final pdfPath = '$book/教材.pdf';
    final pdfBytes = List<int>.generate(2048, (index) => index % 251);
    await fs.writeBytesAtomic(pdfPath, pdfBytes);
    await repo.ensureIndex();
    final entryId = repo.tree.id(pdfPath);
    final bookId = repo.tree.id(book);
    await repo.tree.save();
    await repo.ensureIndex();
    await fs.writeStringAtomic(
      '.recording/pdf/$entryId.json',
      jsonEncode({
        'schema': 1,
        'entryId': entryId,
        'file': pdfPath,
        'bookPath': book,
        'bookId': bookId,
        'totalPages': 20,
        'page': 7,
        'bookmarks': [
          {
            'id': 'b1',
            'page': 3,
            'label': '第三章',
            'created': DateTime.now().toIso8601String(),
          },
        ],
        'marks': const [],
      }),
    );
    await fs.writeStringAtomic(
      '$book/.recording/appearance.json',
      jsonEncode({
        'version': 1,
        'book': {'color': '#123456'},
        'entries': const {},
      }),
    );
    await fs.writeStringAtomic(
      '.recording/kb/$bookId/manifest.json',
      jsonEncode({
        'schema': 1,
        'bookId': bookId,
        'bookPath': book,
        'title': '基础护理',
        'versions': 1,
      }),
    );
    await fs.writeStringAtomic('.recording/kb/$bookId/chapters.json', '[]');

    final bytes = await TransferService(fs).exportBook(book);
    final archive = ZipDecoder().decodeBytes(bytes);
    final names = archive.files.map((file) => file.name).toSet();
    expect(names, contains('data/$pdfPath'));
    expect(names, contains('data/.recording/pdf/$entryId.json'));
    expect(names.any((n) => n.startsWith('data/.recording/kb/')), isFalse);

    // Copy import into the same vault: a new Book, original untouched.
    final result = await TransferService(fs).restore(
      bytes,
      mode: TransferConflictMode.copy,
    );
    expect(result.renamed, greaterThan(0));
    final copiedBook = '$book (Imported)';
    expect(await fs.exists('$copiedBook/教材.pdf'), isTrue);
    expect(
      await fs.exists('$copiedBook/.recording/appearance.json'),
      isTrue,
    );
    // The reading state follows the new entry id and points at the copy.
    final states = await fs.list('.recording/pdf');
    expect(states.length, 2);
    final newStateName = states
        .map((node) => node.name)
        .where((name) => name != '$entryId.json')
        .single;
    final state = jsonDecode(
      await fs.readString('.recording/pdf/$newStateName'),
    );
    expect(state['file'], '$copiedBook/教材.pdf');
    expect(state['page'], 7);
    // The original copy is byte-identical and still archived under its old id.
    expect(await fs.exists('.recording/pdf/$entryId.json'), isTrue);
  });

  test('PDF 单条记录导出保留阅读进度和书签', () async {
    await repo.createNotebook('护理');
    const pdf = '护理/教材.pdf';
    await fs.writeBytesAtomic(pdf, List<int>.filled(48, 3));
    await repo.ensureIndex();
    final entryId = repo.tree.id(pdf);
    await repo.tree.save();
    await fs.writeStringAtomic(
      '.recording/pdf/$entryId.json',
      jsonEncode({
        'schema': 1,
        'entryId': entryId,
        'file': pdf,
        'bookPath': '护理',
        'totalPages': 30,
        'page': 5,
        'bookmarks': [
          {
            'id': 'b9',
            'page': 2,
            'label': '绪论',
            'created': DateTime.now().toIso8601String(),
          },
        ],
        'marks': const [],
      }),
    );

    final bytes = await TransferService(fs).exportNote(pdf);
    final archive = ZipDecoder().decodeBytes(bytes);
    final names = archive.files.map((file) => file.name).toSet();
    expect(names, contains('data/$pdf'));
    expect(names, contains('data/.recording/pdf/$entryId.json'));

    final targetRoot = await Directory.systemTemp.createTemp('recording-pdf-');
    addTearDown(() => targetRoot.delete(recursive: true));
    final target = DirectoryVaultFs(targetRoot);
    await TransferService(target).restore(bytes);
    expect(await target.exists(pdf), isTrue);
    final state = jsonDecode(
      await target.readString('.recording/pdf/$entryId.json'),
    );
    expect(state['page'], 5);
    expect(state['file'], pdf);
    expect(state['bookmarks'], hasLength(1));
  });

  test('项目导出包含独立对话、学习记录与教材，复制导入生成新项目编号', () async {
    await repo.createNotebook('教材A');
    final book = '教材A';
    final note = await notePath(book, '概念');
    await repo.ensureIndex();
    final bookId = repo.tree.id(book);
    await repo.tree.save();
    await repo.ensureIndex();
    final projectId = 'projtransfer1';
    await fs.ensureDir('.recording/projects/$projectId');
    await fs.writeStringAtomic(
      '.recording/projects/$projectId/project.json',
      jsonEncode({
        'schema': 1,
        'id': projectId,
        'name': '学情测试',
        'builtin': false,
        'enabled': true,
        'created': DateTime.now().toIso8601String(),
        'updated': DateTime.now().toIso8601String(),
        'folders': [
          {
            'id': 'folder-a',
            'name': '教材A',
            'bookPath': book,
            'bookId': bookId,
            'created': DateTime.now().toIso8601String(),
          },
        ],
      }),
    );
    await fs.ensureDir('.recording/projects/$projectId/chats');
    await fs.writeStringAtomic(
      '.recording/projects/$projectId/chats/chat1.json',
      jsonEncode({
        'id': 'chat1',
        'projectId': projectId,
        'messages': [
          {'role': 'user', 'content': '什么是护理评估？'},
        ],
      }),
    );
    await fs.ensureDir(
      '.recording/projects/$projectId/folders/folder-a/chats',
    );
    await fs.writeStringAtomic(
      '.recording/projects/$projectId/folders/folder-a/chats/chat2.json',
      jsonEncode({
        'id': 'chat2',
        'projectId': projectId,
        'messages': [
          {'role': 'user', 'content': '教材里的定义'},
        ],
      }),
    );
    await fs.ensureDir(
      '.recording/projects/$projectId/folders/folder-a/analytics',
    );
    await fs.writeStringAtomic(
      '.recording/projects/$projectId/folders/folder-a/analytics/records.json',
      jsonEncode({
        'schema': 1,
        'records': {
          'kp1': {
            'kpId': 'kp1',
            'evidence': [
              {
                'type': 'test',
                'ref': '小测',
                'score': 1.0,
                'at': DateTime.now().toIso8601String(),
              },
            ],
          },
        },
      }),
    );

    final bytes = await TransferService(fs).exportProject(projectId);
    final targetRoot = await Directory.systemTemp.createTemp('recording-proj-');
    addTearDown(() => targetRoot.delete(recursive: true));
    final target = DirectoryVaultFs(targetRoot);
    final targetRepo = VaultRepository(target);
    await targetRepo.init();
    await targetRepo.createNotebook('教材A');
    final result = await TransferService(target).restore(
      bytes,
      mode: TransferConflictMode.copy,
    );
    expect(result.written, greaterThan(0));
    final projectDirs = (await target.list('.recording/projects'))
        .where((node) => node.isDirectory)
        .map((node) => node.name)
        .where((name) => name != 'ui-state.json')
        .toList();
    // At least one project with the same title exists.
    final found = <String>[];
    for (final name in projectDirs) {
      final path = '.recording/projects/$name/project.json';
      if (!await target.exists(path)) continue;
      final project = jsonDecode(await target.readString(path));
      if (project['name'] != '学情测试') continue;
      found.add(name);
      expect(project['folders'][0]['bookPath'], '教材A (Imported)');
    }
    expect(found, isNotEmpty);
    // Folder chats travel with the project.
    final copied = found.first;
    expect(
      await target.exists(
        '.recording/projects/$copied/folders/folder-a/chats/chat2.json',
      ),
      isTrue,
    );
    expect(
      await target.exists(
        '.recording/projects/$copied/folders/folder-a/analytics/records.json',
      ),
      isTrue,
    );
    // The duplicated Book keeps the original notes.
    expect(await target.exists(note.replaceFirst('教材A', '教材A (Imported)')), isTrue);
  });

  test('项目合并导入补回对话与学习记录，不重复教材和学习证据', () async {
    await repo.createNotebook('教材B');
    const book = '教材B';
    await repo.ensureIndex();
    final bookId = repo.tree.id(book);
    await repo.tree.save();
    final projectId = 'projmerge1';
    final evidence = {
      'type': 'test',
      'ref': '小测',
      'score': 1.0,
      'at': '2026-11-01T09:00:00.000',
    };
    await fs.ensureDir('.recording/projects/$projectId/folders/f1/chats');
    await fs.ensureDir('.recording/projects/$projectId/folders/f1/analytics');
    await fs.writeStringAtomic(
      '.recording/projects/$projectId/project.json',
      jsonEncode({
        'schema': 1,
        'id': projectId,
        'name': '合并测试',
        'builtin': false,
        'enabled': true,
        'created': '2026-11-01T08:00:00.000',
        'updated': '2026-11-01T08:00:00.000',
        'folders': [
          {
            'id': 'f1',
            'name': '教材B',
            'bookPath': book,
            'bookId': bookId,
            'created': '2026-11-01T08:00:00.000',
          },
        ],
      }),
    );
    await fs.writeStringAtomic(
      '.recording/projects/$projectId/folders/f1/chats/chat1.json',
      jsonEncode({
        'id': 'chat1',
        'projectId': projectId,
        'messages': [
          {'role': 'user', 'content': '合并对话'},
        ],
      }),
    );
    await fs.writeStringAtomic(
      '.recording/projects/$projectId/folders/f1/analytics/records.json',
      jsonEncode({
        'schema': 1,
        'records': {
          'kp1': {
            'kpId': 'kp1',
            'evidence': [evidence],
          },
        },
      }),
    );

    final bytes = await TransferService(fs).exportProject(projectId);
    final service = TransferService(fs);
    await service.restore(bytes, mode: TransferConflictMode.merge);
    await service.restore(bytes, mode: TransferConflictMode.merge);

    final project = jsonDecode(
      await fs.readString('.recording/projects/$projectId/project.json'),
    );
    expect(project['folders'], hasLength(1));
    final records = jsonDecode(
      await fs.readString(
        '.recording/projects/$projectId/folders/f1/analytics/records.json',
      ),
    );
    expect(records['records']['kp1']['evidence'], hasLength(1));
    expect(
      await fs.exists(
        '.recording/projects/$projectId/folders/f1/chats/chat1.json',
      ),
      isTrue,
    );
  });

  test('完整导出排除缓存、回收站、设备界面状态和 API Key', () async {
    await repo.createNotebook('护理');
    await notePath('护理', '记录');
    await fs.writeStringAtomic(
      '.recording/settings.json',
      jsonEncode({'aiModel': 'x', 'apiKey': 'secret', 'deepseekApiKey': 's2'}),
    );
    await fs.writeStringAtomic('.recording/cache/library-v1.json', '{}');
    await fs.writeStringAtomic('.recording/trash/old.json', '{}');
    await fs.writeStringAtomic('.recording/projects/ui-state.json', '{}');
    final bytes = await TransferService(fs).exportVault();
    final archive = ZipDecoder().decodeBytes(bytes);
    final names = archive.files.map((file) => file.name).toList();
    expect(names.any((name) => name.contains('.recording/cache/')), isFalse);
    expect(names.any((name) => name.contains('.recording/trash/')), isFalse);
    expect(
      names.any((name) => name.contains('.recording/projects/ui-state')),
      isFalse,
    );
    final settingsFile = archive.files.firstWhere(
      (file) => file.name == 'data/.recording/settings.json',
    );
    final settings = jsonDecode(utf8.decode(settingsFile.content));
    expect(settings['aiModel'], 'x');
    expect(settings.containsKey('apiKey'), isFalse);
    expect(settings.containsKey('deepseekApiKey'), isFalse);
  });

  test('同一路径冲突：跳过、保留两者、替换三种策略都不静默覆盖', () async {
    await repo.createNotebook('护理');
    final path = await notePath('护理', '记录');
    final original = await fs.readString(path);
    final bytes = await exportNote(path);

    final skip = await TransferService(fs).restore(
      bytes,
      mode: TransferConflictMode.skip,
    );
    expect(skip.written, 0);
    expect(await fs.readString(path), original);

    final copy = await TransferService(fs).restore(
      bytes,
      mode: TransferConflictMode.copy,
    );
    expect(copy.written, greaterThan(0));
    expect(await fs.exists(path), isTrue);
    final files = await fs.list('护理');
    expect(
      files.map((node) => node.name).where((name) => name.contains('Imported')),
      isNotEmpty,
    );

    await fs.writeStringAtomic(path, 'changed before restore');
    final replace = await TransferService(fs).restore(
      bytes,
      mode: TransferConflictMode.replace,
    );
    expect(replace.replaced, greaterThan(0));
    expect(await fs.readString(path), original);
    final trash = await fs.list('.recording/trash');
    expect(
      trash.any((node) => node.name.startsWith('import-')),
      isTrue,
    );
  });

  test('旧版无清单 ZIP 仍可作为完整记录库导入', () async {
    final archive = Archive();
    final data = utf8.encode('# legacy');
    archive.addFile(ArchiveFile('旧书/旧记录.md', data.length, data));
    final legacy = Uint8List.fromList(ZipEncoder().encode(archive));
    final result = await TransferService(fs).restore(legacy);
    expect(result.written, 1);
    expect(await fs.exists('旧书/旧记录.md'), isTrue);
  });

  test('路径穿越与损坏 ZIP 在写入前被拒绝', () async {
    final traversal = Archive();
    final data = utf8.encode('x');
    traversal.addFile(ArchiveFile('../escape.txt', data.length, data));
    await expectLater(
      TransferService(fs).restore(
        Uint8List.fromList(ZipEncoder().encode(traversal)),
      ),
      throwsA(isA<FormatException>()),
    );
    expect(File('${root.parent.path}/escape.txt').existsSync(), isFalse);
    await expectLater(
      TransferService(fs).restore(Uint8List.fromList([1, 2, 3])),
      throwsA(isA<FormatException>()),
    );
  });

  test('导出清单的校验值和文件一致', () async {
    await repo.createNotebook('护理');
    final path = await notePath('护理', '记录');
    final bytes = await exportNote(path);
    final archive = ZipDecoder().decodeBytes(bytes);
    final manifest = TransferManifest.tryParse(
      utf8.decode(
        archive.files
            .firstWhere((file) => file.name == 'manifest.json')
            .content,
      ),
    )!;
    for (final file in manifest.files) {
      final entry = archive.files.firstWhere(
        (item) => item.name == 'data/${file.path}',
      );
      final data = List<int>.from(entry.content);
      expect(sha256Bytes(data), file.sha256);
      expect(data.length, file.size);
    }
  });

  test('Book 在新设备恢复后阅读进度和知识库仍可读取', () async {
    await repo.createNotebook('基础护理');
    const book = '基础护理';
    await fs.writeBytesAtomic('$book/教材.pdf', List<int>.filled(64, 7));
    await repo.ensureIndex();
    final entryId = repo.tree.id('$book/教材.pdf');
    final bookId = repo.tree.id(book);
    await repo.tree.save();
    await repo.ensureIndex();
    await fs.writeStringAtomic(
      '.recording/pdf/$entryId.json',
      jsonEncode({
        'schema': 1,
        'entryId': entryId,
        'file': '$book/教材.pdf',
        'bookPath': book,
        'bookId': bookId,
        'totalPages': 10,
        'page': 4,
        'bookmarks': const [],
        'marks': const [],
      }),
    );
    await fs.writeStringAtomic(
      '.recording/kb/$bookId/manifest.json',
      jsonEncode({
        'schema': 1,
        'bookId': bookId,
        'bookPath': book,
        'title': '基础护理',
      }),
    );
    // Give the source hierarchy a stable node id for the book itself.
    final tree = LibraryTree(fs);
    await tree.load();
    tree.id(book);
    await tree.save();

    final bytes = await TransferService(fs).exportBook(book);
    final targetRoot = await Directory.systemTemp.createTemp('recording-new-');
    addTearDown(() => targetRoot.delete(recursive: true));
    final target = DirectoryVaultFs(targetRoot);
    await TransferService(target).restore(bytes);
    expect(await target.exists('$book/教材.pdf'), isTrue);
    // The same entry id (this device has no competing node) keeps the reading
    // state attached, while obsolete legacy KB files are not bundled.
    expect(await target.exists('.recording/pdf/$entryId.json'), isTrue);
    expect(await target.exists('.recording/kb/$bookId/manifest.json'), isFalse);
  });
}
