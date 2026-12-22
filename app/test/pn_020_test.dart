import 'dart:convert';

import 'package:recording/transfer/transfer_service.dart';
import 'package:recording/vault/library_tree.dart';

import 'package:recording/cloud/direct/aliyun_direct_client.dart';
import 'package:recording/cloud/direct/direct_credentials_store.dart';
import 'package:recording/vault/vault_repository.dart';

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/cloud/cloudglass_vault_sync.dart';
import 'package:recording/cloud/purenote_cloud_backend.dart';
import 'package:recording/vault/directory_vault_fs.dart';

class _Drive extends Fake implements DirectNoteBackend {
  final objects = <String, Uint8List>{};
  int writes = 0;
  @override
  PureNoteSyncMode get mode => PureNoteSyncMode.aliyun;
  @override
  String get displaySyncPath => '/Pure Note';
  @override
  String get syncRootId => 'aliyun:/Pure Note';
  @override
  Future<PureNoteBackendStatus> probeAndEnsurePureSeriesTree({
    bool ensureTree = true,
  }) async => PureNoteBackendStatus(
    mode: mode,
    reachable: true,
    displayPath: displaySyncPath,
  );
  @override
  Future<Uint8List?> readNoteFileBytes(
    String path, {
    bool Function()? isCancelled,
    bool legacy = false,
  }) async => legacy ? null : objects[path];
  @override
  Future<void> writeNoteFileBytes(String path, List<int> bytes) async {
    writes++;
    objects[path] = Uint8List.fromList(bytes);
  }

  @override
  Future<int?> notifyRemoteChanged({String? sourceDevice}) async => null;
}

void main() {
  late _Drive drive;
  late DirectoryVaultFs fs;
  late CloudGlassVaultSync sync;
  const key = CloudGlassVaultSync.manifestFileName;
  const path = 'Book/唯一.md';
  setUp(() async {
    drive = _Drive();
    final root = await Directory.systemTemp.createTemp('pn20-');
    addTearDown(() => root.delete(recursive: true));
    fs = DirectoryVaultFs(root);
    await fs.ensureDir('Book');
    await fs.writeStringAtomic(path, 'offline note');
    sync = CloudGlassVaultSync(fs: fs, backend: drive);
    await sync.sync();
    drive.writes = 0;
  });
  test(
    'PN-020 incomplete remote listing must never delete the local notebook',
    () async {
      final map = jsonDecode(utf8.decode(drive.objects[key]!)) as Map;
      map['files'] = {};
      map['revision']++;
      drive.objects[key] = Uint8List.fromList(utf8.encode(jsonEncode(map)));
      await expectLater(sync.sync(), throwsA(isA<StateError>()));
      expect(await fs.readString(path), 'offline note');
      expect(drive.writes, 0);
    },
  );
  test(
    'PN-020 empty local scan without deletion records must not empty the cloud',
    () async {
      final before = drive.objects[key]!;
      await fs.delete(path);
      await expectLater(sync.sync(), throwsA(isA<StateError>()));
      expect(drive.objects[key], before);
      expect(drive.writes, 0);
    },
  );
  test('PN-020 user deletes propagate with matching evidence', () async {
    final other = await Directory.systemTemp.createTemp('pn20-other-');
    addTearDown(() => other.delete(recursive: true));
    final peer = DirectoryVaultFs(other);
    final client = CloudGlassVaultSync(fs: peer, backend: drive);
    await client.sync();
    await VaultRepository.recordLocalDeletion(fs, path, isDirectory: false);
    await fs.delete(path);
    await sync.sync();
    await client.sync();
    expect(await peer.exists(path), isFalse);
    expect(await peer.list('.recording/trash'), isNotEmpty);
  });
  test('PN-020 recovery only fills holes and never writes to cloud', () async {
    await fs.delete(path);
    expect(
      await sync.restoreMissing(cancelled: () => false, progress: (_) {}),
      1,
    );
    expect(await fs.readString(path), 'offline note');
    await fs.writeStringAtomic(path, 'edited');
    expect(
      await sync.restoreMissing(cancelled: () => false, progress: (_) {}),
      0,
    );
    expect(await fs.readString(path), 'edited');
    expect(drive.writes, 0);
  });
  test('PN-020 corrupt downloads cannot be restored', () async {
    await fs.delete(path);
    drive.objects[drive.objects.keys.firstWhere(
      (p) => p.startsWith('objects/'),
    )] = Uint8List.fromList([
      42,
    ]);
    await expectLater(
      sync.restoreMissing(cancelled: () => false, progress: (_) {}),
      throwsStateError,
    );
    expect(await fs.exists(path), isFalse);
    expect(drive.writes, 0);
  });
  test('PN-020 throttled clients respect shared long Retry-After', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requests = <String>[];
    final bodies = <String>[];
    server.listen((req) async {
      requests.add('${req.method} ${req.uri.path}');
      bodies.add(await utf8.decoder.bind(req).join());
      req.response.statusCode = 429;
      req.response.headers.set('Retry-After', '60');
      req.response.write(jsonEncode({'code': 'TooManyRequests'}));
      await req.response.close();
    });
    final origin = 'http://127.0.0.1:${server.port}';
    for (int i = 0; i < 2; i++) {
      final client = AliyunDirectClient(
        credentials: const AliyunDirectCredentials(accessToken: 'fake'),
        apiBaseUrl: origin,
      );
      addTearDown(client.close);
      await expectLater(
        client.verifyAndResolveDrive(),
        throwsA(
          isA<HttpException>().having(
            (e) => e.message,
            'response',
            contains(i == 0 ? 'TooManyRequests' : '429'),
          ),
        ),
      );
    }
    expect(requests, ['POST /adrive/v1.0/user/getDriveInfo']);
    expect(bodies, ['{}']);
    expect(AliyunDirectClient.retryDelay(origin).inSeconds, greaterThan(50));
  });
  test(
    'PN-020 moving a book records the old path after the journal commits',
    () async {
      final repo = VaultRepository(fs);
      await repo.init();
      await repo.renameNotebook('Book', 'Moved');
      await sync.sync();
      final map = jsonDecode(utf8.decode(drive.objects[key]!)) as Map;
      expect(map['files'], contains('Moved/唯一.md'));
      expect(map['deletedFiles'], contains(path));
      expect(await fs.readString('Moved/唯一.md'), 'offline note');
    },
  );
  test(
    'PN-020 an older remote revision cannot supersede a newer baseline',
    () async {
      final map = jsonDecode(utf8.decode(drive.objects[key]!)) as Map;
      map['revision'] = 0;
      drive.objects[key] = Uint8List.fromList(utf8.encode(jsonEncode(map)));
      await expectLater(sync.sync(), throwsStateError);
      expect(drive.writes, 0);
      expect(await fs.readString(path), 'offline note');
    },
  );
  test('PN-020 full vault recovery preserves hierarchy and order', () async {
    final tree = LibraryTree(fs);
    await tree.load();
    final book = tree.id('Book');
    final note = tree.id(path);
    await fs.writeStringAtomic('Book/second.md', 'second');
    final second = tree.id('Book/second.md');
    tree.setBookTimestamp(book, 1789012345678);
    tree.raw = {
      ...tree.raw,
      'order': {
        '': [book],
        'Book': [second, note],
      },
      'bookStars': [book],
    };
    await tree.save();
    final zip = await TransferService(fs).exportVault();
    final target = await Directory.systemTemp.createTemp('pn20-import-');
    addTearDown(() => target.delete(recursive: true));
    final restored = DirectoryVaultFs(target);
    await TransferService(restored).restore(zip);
    final data = jsonDecode(await restored.readString(LibraryTree.path));
    expect(data['nodes'], {'Book': book, path: note, 'Book/second.md': second});
    expect(data['order']['Book'], [second, note]);
    expect(data['bookStars'], [book]);
    expect(data['bookTimestamps'][book], 1789012345678);
    expect(await restored.readString(path), 'offline note');
  });
}
