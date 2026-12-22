import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/backup/backup_service.dart';
import 'package:recording/model/library_item.dart';
import 'package:recording/model/visual_identity.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/ui/book_navigation.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/library_tree.dart';
import 'package:recording/vault/vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class ObservedFs implements VaultFs {
  ObservedFs(this.inner);
  final VaultFs inner;
  int reads = 0, lists = 0, recoveries = 0;
  bool failAfterMove = false;
  int? failMoveNumber;
  int moves = 0;
  bool strictProviderMove = false;
  Future<void> Function(String)? afterRead;
  String? failWrite;
  @override
  String get label => inner.label;
  @override
  Future<bool> exists(String p) => inner.exists(p);
  @override
  Future<List<VaultNode>> list(String p) {
    lists++;
    return inner.list(p);
  }

  @override
  Future<String> readString(String p) async {
    reads++;
    final value = await inner.readString(p);
    await afterRead?.call(p);
    return value;
  }

  @override
  Future<List<int>> readBytes(String p) {
    reads++;
    return inner.readBytes(p);
  }

  @override
  Future<void> writeStringAtomic(String p, String data) {
    if (p == failWrite) {
      failWrite = null;
      throw const FileSystemException('injected write interruption');
    }
    return inner.writeStringAtomic(p, data);
  }

  @override
  Future<void> writeBytesAtomic(String p, List<int> data) =>
      inner.writeBytesAtomic(p, data);
  @override
  Future<void> ensureDir(String p) => inner.ensureDir(p);
  @override
  Future<void> delete(String p) => inner.delete(p);
  @override
  Future<void> move(String a, String b) async {
    if (strictProviderMove &&
        libraryParent(a) != libraryParent(b) &&
        await inner.exists(libraryJoin(libraryParent(b), libraryName(a)))) {
      throw const FileSystemException(
        'provider target basename already exists',
      );
    }
    await inner.move(a, b);
    moves++;
    if (failAfterMove || moves == failMoveNumber) {
      failAfterMove = false;
      throw const FileSystemException('injected after native move');
    }
  }

  @override
  Future<void> recoverInterruptedWrites() {
    recoveries++;
    return inner.recoverInterruptedWrites();
  }
}

void main() {
  late Directory dir;
  late ObservedFs fs;
  late VaultRepository repo;
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=',
  );
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('recording-tree-');
    fs = ObservedFs(DirectoryVaultFs(dir));
    repo = VaultRepository(fs);
    await repo.init();
  });
  tearDown(() async {
    if (!dir.path.contains('recording-tree-')) throw StateError('unsafe');
    await dir.delete(recursive: true);
  });
  test('save invalidation during an active scan keeps latest contents and siblings', () async {
    await fs.writeStringAtomic(
      'A/Note.md',
      '---\ntitle: Before\n---\n\nBefore',
    );
    await fs.writeStringAtomic('Other/Sibling.md', 'Unrelated body');
    fs.afterRead = (p) async {
      if (p != 'A/Note.md') return;
      fs.afterRead = null;
      await fs.inner.writeStringAtomic(p, '---\ntitle: After\n---\n\nAfter');
      repo.invalidateEntry(p);
    };
    await repo.ensureIndex();
    expect((await repo.entriesIn('A')).single.title, 'After');
    expect((await repo.entriesIn('Other')).single.preview, 'Unrelated body');
    expect((await repo.recent()).length, 2);
  });
  test('preview unwraps recording marks instead of showing their tags', () async {
    await fs.writeStringAtomic(
      'A/Marks.md',
      '---\ntitle: Marks\n---\n\n'
          'Mixed <span data-recording-color="red">color</span> and '
          '<span data-recording-highlight="yellow">highlight</span> with '
          '<span data-recording-comment="e56f7ede-048e-4119-8709-32aa0e0e6993">'
          'comment</span> text',
    );
    await repo.ensureIndex();
    expect(
      (await repo.entriesIn('A')).single.preview,
      'Mixed color and highlight with comment text',
    );
  });
  test('a version-1 preview cache is rebuilt instead of trusting raw tags', () async {
    await fs.writeStringAtomic(
      'A/Marks.md',
      '---\ntitle: Marks\n---\n\n'
          'Mixed <span data-recording-highlight="yellow">tags</span>',
    );
    await repo.ensureIndex();
    const cachePath = '.recording/cache/library-v1.json';
    final cache =
        jsonDecode(await fs.readString(cachePath)) as Map<String, dynamic>;
    cache['version'] = 1;
    for (final entry in (cache['entries'] as List).cast<Map<String, dynamic>>()) {
      if (entry['path'] == 'A/Marks.md') {
        entry['preview'] =
            'Mixed <span data-recording-highlight="yellow">tags</span>';
      }
    }
    await fs.writeStringAtomic(cachePath, jsonEncode(cache));
    final reopened = VaultRepository(fs);
    await reopened.ensureIndex(allowDisk: true);
    expect((await reopened.entriesIn('A')).single.preview, 'Mixed tags');
  });
  test('SAF basename collision uses safe journaled staging', () async {
    await fs.writeStringAtomic('A/Note.md', 'source');
    await fs.writeStringAtomic('B/Note.md', 'destination');
    await repo.ensureIndex();
    final identity = repo.tree.id('A/Note.md');
    fs.strictProviderMove = true;
    final target = await repo.moveEntry('A/Note.md', 'B');
    expect(target, 'B/Note-2.md');
    expect(await fs.readString(target), 'source');
    expect(await fs.readString('B/Note.md'), 'destination');
    expect(repo.tree.id(target), identity);
    expect(await fs.exists(LibraryTree.journal), false);
  });
  for (final step in [1, 2, 3]) {
    test('staged SAF move recovers after native step $step', () async {
      await fs.writeStringAtomic('A/Note.md', 'source');
      await fs.writeStringAtomic('B/Note.md', 'destination');
      await repo.ensureIndex();
      final identity = repo.tree.id('A/Note.md');
      fs.strictProviderMove = true;
      fs.failMoveNumber = fs.moves + step;
      await expectLater(
        repo.moveEntry('A/Note.md', 'B'),
        throwsA(isA<FileSystemException>()),
      );
      final restored = VaultRepository(fs);
      await restored.init();
      await restored.ensureIndex();
      final path = step == 3 ? 'B/Note-2.md' : 'A/Note.md';
      expect(await fs.readString(path), 'source');
      expect(await fs.readString('B/Note.md'), 'destination');
      expect(restored.tree.id(path), identity);
      expect(await fs.exists(LibraryTree.journal), false);
    });
  }
  test('legacy migration leaves Markdown images and settings byte-identical', () async {
    const raw =
        '---\nid: legacy-stable-id\ntitle: 旧记录\ncreated: 2026-01-01T00:00:00\nstarred: true\n---\n\n你好 ![原图](assets/photo.png)\n';
    await fs.writeStringAtomic('English/旧记录.md', raw);
    await fs.writeBytesAtomic('English/assets/photo.png', png);
    final old = await fs.readBytes('English/旧记录.md');
    await repo.ensureIndex();
    expect((await repo.entriesIn('English')).single.id, 'legacy-stable-id');
    expect(await fs.readBytes('English/旧记录.md'), old);
    expect(await fs.readBytes('English/assets/photo.png'), png);
    final id = (await repo.notebooks()).single.id;
    expect((await VaultRepository(fs).notebooks()).single.id, id);
  });
  test('root Notes and thirteen nested levels coexist with Books', () async {
    await repo.createNote('', title: '根 Note');
    var parent = '';
    for (var i = 0; i < 13; i++) {
      parent = (await repo.createNotebook('Level$i', parent: parent)).name;
      await repo.createNote(parent, title: 'Note$i');
    }
    expect((await repo.allNotebooks()).length, 13);
    expect((await repo.recent()).length, 14);
    expect(bookAncestors(parent).length, 14);
    expect(bookAncestors(parent).last, parent);
    expect((await repo.entriesIn('')).single.title, '根 Note');
  });
  test(
    'mixed manual order persists without changing recent order or file bodies',
    () async {
      await repo.createNotebook('English');
      final a = await repo.createNotebook('A', parent: 'English');
      final note = await repo.createNote('English', title: '计划');
      final b = await repo.createNotebook('B', parent: 'English');
      final before = await fs.readBytes(note.relativePath);
      final recent = (await repo.recent()).map((e) => e.relativePath).toList();
      await repo.reorder('English', [b.name, note.relativePath, a.name]);
      final reopened = VaultRepository(fs);
      await reopened.ensureIndex();
      expect(reopened.orderOf('English', [a.name, b.name, note.relativePath]), [
        b.name,
        note.relativePath,
        a.name,
      ]);
      expect((await reopened.recent()).map((e) => e.relativePath), recent);
      expect(await fs.readBytes(note.relativePath), before);
      final added = await reopened.createNote('English', title: '后建');
      await reopened.ensureIndex();
      expect(
        reopened.orderOf('English', [
          a.name,
          b.name,
          note.relativePath,
          added.relativePath,
        ]).last,
        added.relativePath,
      );
    },
  );
  test(
    'subtree move keeps stable IDs Notes covers attachments and favourites',
    () async {
      await repo.createNotebook('English');
      await repo.createNotebook('单词', parent: 'English');
      await repo.createNotebook('护理');
      final n = await repo.createNote('English/单词', title: '高频');
      final bytes = await fs.readBytes(n.relativePath);
      await fs.writeBytesAtomic('English/单词/assets/photo.png', png);
      await repo.appearances.saveBook(
        'English/单词',
        VisualChoice(const VisualIdentity(icon: 'study'), pngBytes: png),
      );
      await repo.toggleBookStar('English/单词');
      final id = (await repo.allNotebooks())
          .singleWhere((b) => b.name == 'English/单词')
          .id;
      await repo.moveNotebook('English/单词', '护理');
      final reopened = VaultRepository(fs);
      final moved = (await reopened.allNotebooks()).singleWhere(
        (b) => b.name == '护理/单词',
      );
      expect(moved.id, id);
      expect(moved.starred, isTrue);
      expect(moved.appearance.icon, 'study');
      expect(await fs.readBytes('护理/单词/高频.md'), bytes);
      expect(await fs.readBytes('护理/单词/assets/photo.png'), png);
      expect((await reopened.entriesIn('护理/单词')).single.id, n.id);
    },
  );
  test('Note moves to root with asset collision keep both originals and valid links', () async {
    await repo.createNotebook('A');
    final n = await repo.createNote('A', title: '带附件');
    final old = await repo.readNote(n.relativePath);
    await repo.saveNote(
      relativePath: n.relativePath,
      expectedHash: old.hash,
      title: n.title,
      html: '<img src="assets/photo.png">',
      starred: true,
    );
    await fs.writeBytesAtomic('A/assets/photo.png', png);
    await fs.writeBytesAtomic('assets/photo.png', [1, 2, 3]);
    await repo.appearances.saveEntry(
      n.relativePath,
      VisualChoice(const VisualIdentity(icon: 'health'), pngBytes: png),
    );
    final moved = await repo.moveEntry(n.relativePath, '');
    final read = await repo.readNote(moved);
    expect(read.id, n.id);
    expect(read.created, old.created);
    expect(read.starred, isTrue);
    expect(read.markdown, contains('assets/moved/'));
    expect(await fs.readBytes('assets/photo.png'), [1, 2, 3]);
    expect(await fs.readBytes('A/assets/photo.png'), png);
    final identity = await repo.appearances.entry(moved);
    expect(identity.icon, 'health');
    expect(await repo.appearances.coverBytes('', identity.cover!), png);
  });
  test(
    'self descendant unknown parent and destination conflicts refuse safely',
    () async {
      await repo.createNotebook('A');
      await repo.createNotebook('B', parent: 'A');
      await repo.createNotebook('C');
      await repo.createNotebook('A', parent: 'C');
      final n = await repo.createNote('A/B', title: '原件');
      final original = await fs.readBytes(n.relativePath);
      for (final target in ['A', 'A/B', 'missing', 'C']) {
        await expectLater(repo.moveNotebook('A', target), throwsStateError);
      }
      expect(await fs.readBytes(n.relativePath), original);
      expect(await fs.exists(LibraryTree.journal), isFalse);
    },
  );
  test(
    'interruption immediately after native folder move recovers idempotently',
    () async {
      await repo.createNotebook('A');
      await repo.createNotebook('B');
      final n = await repo.createNote('A', title: '保存');
      final original = await fs.readBytes(n.relativePath);
      await repo.ensureIndex();
      final id = (await repo.notebooks()).firstWhere((b) => b.name == 'A').id;
      fs.failAfterMove = true;
      await expectLater(
        repo.moveNotebook('A', 'B'),
        throwsA(isA<FileSystemException>()),
      );
      expect(await fs.exists(LibraryTree.journal), isTrue);
      final reopened = VaultRepository(fs);
      await reopened.init();
      expect(await fs.exists(LibraryTree.journal), isFalse);
      expect(await fs.readBytes('B/A/保存.md'), original);
      expect(
        (await reopened.allNotebooks()).singleWhere((b) => b.name == 'B/A').id,
        id,
      );
      await VaultRepository(fs).init();
      expect(await fs.readBytes('B/A/保存.md'), original);
    },
  );
  test('metadata write interruption after Note move recovers icon and source identity', () async {
    await repo.createNotebook('A');
    await repo.createNotebook('B');
    final n = await repo.createNote('A', title: '保存');
    await repo.appearances.saveEntry(
      n.relativePath,
      VisualChoice(const VisualIdentity(icon: 'work'), pngBytes: png),
    );
    await repo.ensureIndex();
    fs.failWrite = 'B/.recording/appearance.json';
    await expectLater(
      repo.moveEntry(n.relativePath, 'B'),
      throwsA(isA<FileSystemException>()),
    );
    await VaultRepository(fs).init();
    expect((await repo.appearances.entry('B/保存.md')).icon, 'work');
    expect((await repo.readNote('B/保存.md')).id, n.id);
  });
  test(
    'future hierarchy blocks mutation without changing old content',
    () async {
      await fs.writeStringAtomic('A/old.md', 'original');
      const future = '{"version":99,"nodes":{},"order":{},"bookStars":[]}';
      await fs.writeStringAtomic(LibraryTree.path, future);
      final next = VaultRepository(fs);
      await expectLater(next.createNotebook('new'), throwsFormatException);
      expect(await fs.readString(LibraryTree.path), future);
      expect(await fs.readString('A/old.md'), 'original');
      expect(await fs.exists('new'), isFalse);
    },
  );
  test(
    'nested backup roundtrip includes empty Book cover order and IDs',
    () async {
      await repo.createNotebook('A');
      await repo.createNotebook('Empty', parent: 'A');
      await repo.createNotebook('B', parent: 'A');
      final n = await repo.createNote('A/B', title: '笔记');
      await repo.appearances.saveEntry(
        n.relativePath,
        VisualChoice(const VisualIdentity(icon: 'health'), pngBytes: png),
      );
      await repo.reorder('A', ['A/B', 'A/Empty']);
      await repo.toggleBookStar('A/B');
      final zip = await const BackupService().exportVault(fs);
      final target = await Directory.systemTemp.createTemp(
        'recording-tree-restore-',
      );
      addTearDown(() => target.delete(recursive: true));
      final destination = DirectoryVaultFs(target);
      await const BackupService().restore(destination, zip, RestoreMode.merge);
      final restored = VaultRepository(destination);
      await restored.ensureIndex();
      expect(await destination.exists('A/Empty'), isTrue);
      expect(restored.orderOf('A', ['A/Empty', 'A/B']), ['A/B', 'A/Empty']);
      expect((await restored.entriesIn('A/B')).single.id, n.id);
      expect(
        (await restored.entriesIn('A/B')).single.appearance.icon,
        'health',
      );
      expect(
        (await restored.allNotebooks())
            .singleWhere((b) => b.name == 'A/B')
            .starred,
        isTrue,
      );
    },
  );
  test(
    'warm navigation performs zero reads listings and recovery scans',
    () async {
      for (var i = 0; i < 5; i++) {
        await repo.createNotebook('B$i');
        for (var j = 0; j < 5; j++) {
          await repo.createNote('B$i', title: 'N$j');
        }
      }
      final controller = LibraryController(repo);
      await controller.refresh();
      final before = [fs.reads, fs.lists, fs.recoveries];
      for (var i = 0; i < 10; i++) {
        controller.section = 'recent';
        controller.notebook = null;
        await controller.refresh();
        await controller.openBook('B${i % 5}');
        await controller.showAll();
      }
      expect([fs.reads, fs.lists, fs.recoveries], before);
      controller.dispose();
    },
  );
  test(
    'external update refresh changes cached title and keeps stable hierarchy',
    () async {
      await repo.createNotebook('A');
      final n = await repo.createNote('A', title: '原题');
      await repo.ensureIndex();
      final raw = await fs.readString(n.relativePath);
      await fs.writeStringAtomic(n.relativePath, raw.replaceAll('原题', '改题'));
      await repo.ensureIndex(verify: true);
      expect((await repo.entriesIn('A')).single.title, '改题');
    },
  );
  test(
    'insertion adjusts same-list index and preserves saved manual order',
    () async {
      await repo.createNotebook('A');
      final x = await repo.createNote('A', title: 'X'),
          y = await repo.createNote('A', title: 'Y');
      final lib = LibraryController(repo);
      await lib.openBook('A');
      await lib.insertItem(LibraryItem.note(x), 'A', 2);
      expect(lib.items.map((i) => i.path), [y.relativePath, x.relativePath]);
      lib.dispose();
    },
  );
  test(
    'parallel Book moves serialize journals and keep both subtrees',
    () async {
      await repo.createNotebook('A');
      await repo.createNotebook('B');
      await repo.createNotebook('Target');
      final a = await repo.createNote('A', title: 'Alpha'),
          b = await repo.createNote('B', title: 'Beta');
      await Future.wait([
        repo.moveNotebook('A', 'Target'),
        repo.moveNotebook('B', 'Target'),
      ]);
      final reopened = VaultRepository(fs);
      expect((await reopened.entriesIn('Target/A')).single.id, a.id);
      expect((await reopened.entriesIn('Target/B')).single.id, b.id);
      expect(await fs.exists(LibraryTree.journal), isFalse);
    },
  );
  test('individual nested Book ZIP carries manual order stable IDs and empty Books', () async {
    await repo.createNotebook('A');
    await repo.createNotebook('B', parent: 'A');
    await repo.createNotebook('Empty', parent: 'A/B');
    final n = await repo.createNote('A/B', title: 'N');
    await repo.reorder('A/B', [n.relativePath, 'A/B/Empty']);
    final zip = await const BackupService().exportVault(fs, prefix: 'A/B');
    final target = await Directory.systemTemp.createTemp(
      'recording-tree-bookzip-',
    );
    addTearDown(() => target.delete(recursive: true));
    final fresh = DirectoryVaultFs(target);
    await const BackupService().restore(fresh, zip, RestoreMode.merge);
    final restored = VaultRepository(fresh);
    await restored.ensureIndex();
    expect(restored.orderOf('A/B', ['A/B/Empty', n.relativePath]), [
      n.relativePath,
      'A/B/Empty',
    ]);
    expect((await restored.entriesIn('A/B')).single.id, n.id);
    expect(await fresh.exists('A/B/Empty'), isTrue);
  });
  test('same-name replacement Book has fresh ID and trash restore keeps old subtree IDs', () async {
    await repo.createNotebook('A');
    await repo.createNotebook('Child', parent: 'A');
    final n = await repo.createNote('A/Child', title: 'Old');
    await repo.toggleBookStar('A');
    final old = (await repo.notebooks()).single.id;
    await repo.trashNotebook('A');
    final trash = (await repo.trash()).single;
    final replacement = await repo.createNotebook('A');
    expect(replacement.id, isNot(old));
    await repo.restoreTrash(trash.id);
    final restored = (await repo.notebooks()).singleWhere(
      (v) => v.name == 'A-Restored',
    );
    expect(restored.id, old);
    expect(restored.starred, isTrue);
    expect((await repo.entriesIn('A-Restored/Child')).single.id, n.id);
    expect(
      (await VaultRepository(
        fs,
      ).notebooks()).singleWhere((v) => v.name == 'A').starred,
      isFalse,
    );
  });
  test('nested covered Note trash restore retains icon and separates same-name identities', () async {
    await repo.createNotebook('A');
    await repo.createNotebook('B', parent: 'A');
    final n = await repo.createNote('A/B', title: 'Old');
    await repo.appearances.saveEntry(
      n.relativePath,
      VisualChoice(const VisualIdentity(icon: 'health'), pngBytes: png),
    );
    await repo.ensureIndex();
    final old = repo.tree.id(n.relativePath);
    await repo.trashEntry(n.relativePath);
    final trash = (await repo.trash()).single;
    final replacement = await repo.createNote('A/B', title: 'Old');
    expect(repo.tree.id(replacement.relativePath), isNot(old));
    await repo.restoreTrash(trash.id);
    await repo.ensureIndex();
    expect(repo.tree.id('A/B/Old-Restored.md'), old);
    expect((await repo.appearances.entry('A/B/Old-Restored.md')).icon, 'health');
    expect((await repo.readNote('A/B/Old-Restored.md')).id, n.id);
  });
  test(
    'restore remains visible after a subsequent local companion write',
    () async {
      await repo.createNotebook('A');
      final note = await repo.createNote('A', title: 'Original');
      await repo.ensureIndex();
      final zip = await const BackupService().exportVault(fs);
      final snapshot = await repo.readNote(note.relativePath);
      await repo.saveNote(
        relativePath: note.relativePath,
        expectedHash: snapshot.hash,
        title: note.title,
        html: '<p>Current changed</p>',
        starred: false,
      );
      await const BackupService().restore(fs, zip, RestoreMode.merge);
      await repo.appearances.saveBook(
        'A',
        const VisualChoice(VisualIdentity(icon: 'work')),
      );
      expect((await repo.entriesIn('A')).length, 2);
      expect((await repo.appearances.book('A')).icon, 'work');
    },
  );
  test('text favourites follow trash identity and never leak to same-name replacements', () async {
    await repo.createNotebook('A');
    final path = await repo.importBytes(
      notebook: 'A',
      fileName: 'plain.txt',
      bytes: utf8.encode('Old text'),
    );
    await repo.toggleStar((await repo.entriesIn('A')).single);
    await repo.trashEntry(path);
    final trash = (await repo.trash()).single;
    await repo.importBytes(
      notebook: 'A',
      fileName: 'plain.txt',
      bytes: utf8.encode('New text'),
    );
    expect((await repo.entriesIn('A')).single.starred, isFalse);
    await repo.restoreTrash(trash.id);
    final values = await repo.entriesIn('A');
    expect(
      values.singleWhere((v) => v.fileName == 'plain-Restored.txt').starred,
      isTrue,
    );
    expect(
      values.singleWhere((v) => v.fileName == 'plain.txt').starred,
      isFalse,
    );
  });
  test('editing a legacy Note retains its migrated stable ID', () async {
    await fs.writeStringAtomic('A/old.md', 'Original legacy text');
    await repo.ensureIndex();
    final id = repo.tree.id('A/old.md');
    final note = await repo.readNote('A/old.md');
    final saved = await repo.saveNote(
      relativePath: note.relativePath,
      expectedHash: note.hash,
      title: 'Renamed',
      html: '<p>Edited text</p>',
      starred: false,
    );
    expect(saved.id, id);
    expect(repo.tree.id(saved.relativePath), id);
    expect((await VaultRepository(fs).readNote(saved.relativePath)).id, id);
  });
  test('editing one Note never rereads all sibling bodies', () async {
    for (var i = 0; i < 60; i++) {
      await fs.writeStringAtomic('A/N$i.md', 'Legacy text $i');
    }
    await repo.ensureIndex();
    final note = await repo.readNote('A/N0.md');
    final before = fs.reads;
    await repo.saveNote(
      relativePath: note.relativePath,
      expectedHash: note.hash,
      title: 'N0',
      html: '<p>Changed</p>',
      starred: false,
    );
    await repo.entriesIn('A');
    expect(fs.reads - before, lessThan(20));
    expect(
      (await repo.readNote('A/N1.md')).markdown,
      contains('Legacy text 1'),
    );
  });
  test(
    'heals V1 hierarchy.json duplicate node IDs on load without losing notes or annotations',
    () async {
      await repo.createNotebook('作文练习');
      final note = await repo.createNote('作文练习', title: '11.30练习');
      final extra = await repo.createNote('作文练习', title: '副本记录');
      final bookId = repo.tree.id('作文练习');
      final noteId = repo.tree.id(note.relativePath);
      final extraId = repo.tree.id(extra.relativePath);

      // Simulate a broken V1 hierarchy.json created by cross-device sync merge:
      // 1) Same noteId mapped to both stale renamed path and real path on disk.
      // 2) Same extraId mapped to two real files (conflict copy).
      // 3) Duplicate IDs inside order array.
      final conflicting = jsonEncode({
        'version': 1,
        'nodes': {
          '作文练习': bookId,
          '作文练习/未命名.md': noteId,
          note.relativePath: noteId,
          extra.relativePath: extraId,
          '作文练习/另一个副本.md': extraId,
        },
        'order': {
          '': [bookId, bookId],
          '作文练习': [noteId, extraId, noteId],
        },
        'bookStars': [bookId, bookId],
      });
      await fs.writeStringAtomic('作文练习/另一个副本.md', '独立文件内容');
      await fs.writeStringAtomic(LibraryTree.path, conflicting);

      // Strict decode still detects the conflict.
      expect(() => LibraryTree.decode(conflicting), throwsFormatException);

      // Opening the vault heals V1 conflicts seamlessly without locking out the user.
      final freshRepo = VaultRepository(fs);
      await freshRepo.ensureIndex();
      final decodedAfter = LibraryTree.decode(
        await fs.readString(LibraryTree.path),
      );
      final nodesAfter = decodedAfter['nodes'] as Map;
      expect(nodesAfter.containsKey('作文练习/未命名.md'), isFalse);
      expect(nodesAfter[note.relativePath], noteId);
      expect(nodesAfter.containsKey(extra.relativePath), isTrue);
      expect(nodesAfter.containsKey('作文练习/另一个副本.md'), isTrue);
      expect(
        nodesAfter[extra.relativePath],
        isNot(nodesAfter['作文练习/另一个副本.md']),
      );
      expect((await freshRepo.entriesIn('作文练习')).length, 3);

      // Original conflicting file was preserved as a backup in .recording/trash.
      final trashNodes = await fs.list('.recording/trash');
      expect(
        trashNodes.any((n) => n.name.startsWith('hierarchy-conflict-')),
        isTrue,
      );
    },
  );
}
