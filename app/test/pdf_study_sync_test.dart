import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/cloud/cloudglass_vault_sync.dart';
import 'package:recording/cloud/purenote_cloud_backend.dart';
import 'package:recording/pdf/pdf_annotations.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  test('offline PDF edits synchronize and concurrent edit layers remain recoverable', () async {
    final root = await Directory.systemTemp.createTemp('purenote-pdf-sync-');
    addTearDown(() => root.delete(recursive: true));
    final desktopFs = DirectoryVaultFs(Directory('${root.path}/desktop'));
    final phoneFs = DirectoryVaultFs(Directory('${root.path}/phone'));
    final desktopRepo = VaultRepository(desktopFs);
    final phoneRepo = VaultRepository(phoneFs);
    await desktopRepo.ensureIndex();
    await phoneRepo.ensureIndex();
    final desktop = PdfEditStore(desktopRepo);
    final phone = PdfEditStore(phoneRepo);
    final cloud = _MemoryCloud();
    final syncDesktop = CloudGlassVaultSync(fs: desktopFs, backend: cloud);
    final syncPhone = CloudGlassVaultSync(fs: phoneFs, backend: cloud);
    const rect = PdfNormRect(left: .12, top: .2, right: .45, bottom: .31);
    const entry = 'pdf-practice';
    final fromDesktop = PdfEditController(store: desktop, entryId: entry);
    fromDesktop.addTextBox(page: 1, rect: rect, text: 'Windows exam answer');
    await fromDesktop.saveNow();
    fromDesktop.dispose();

    await syncDesktop.sync();
    await syncPhone.sync();
    final phoneBase = (await phone.read(entry)).doc;
    expect(phoneBase.textBoxes.single.text, 'Windows exam answer');
    final fromPhone = PdfEditController(
      store: phone,
      entryId: entry,
      initial: phoneBase,
    );
    fromPhone.addTextBox(page: 1, rect: rect, text: 'Android offline answer');
    await fromPhone.saveNow();
    fromPhone.dispose();
    await syncPhone.sync();
    await syncDesktop.sync();
    expect((await desktop.read(entry)).doc.textBoxes, hasLength(2));

    final fromDesktopOffline = PdfEditController(
      store: desktop,
      entryId: entry,
      initial: (await desktop.read(entry)).doc,
    );
    final fromPhoneOffline = PdfEditController(
      store: phone,
      entryId: entry,
      initial: (await phone.read(entry)).doc,
    );
    fromDesktopOffline.addTextBox(
      page: 1,
      rect: rect,
      text: 'Concurrent Windows',
    );
    fromPhoneOffline.addTextBox(
      page: 1,
      rect: rect,
      text: 'Concurrent Android',
    );
    await Future.wait([
      fromDesktopOffline.saveNow(),
      fromPhoneOffline.saveNow(),
    ]);
    fromDesktopOffline.dispose();
    fromPhoneOffline.dispose();
    await syncDesktop.sync();
    final conflict = await syncPhone.sync();
    expect(conflict.conflictsSaved, 1);
    await syncDesktop.sync();
    for (final fs in [desktopFs, phoneFs]) {
      final layers = await fs.list(PdfEditStore.root);
      final recovery = layers.singleWhere(
        (node) => node.name.startsWith('$entry.edits ('),
      );
      final active = await fs.readString(
        '${PdfEditStore.root}/$entry.edits.json',
      );
      final preserved = await fs.readString(
        '${PdfEditStore.root}/${recovery.name}',
      );
      expect(active, contains('Concurrent Windows'));
      expect(preserved, contains('Concurrent Android'));
    }
  });
}

class _MemoryCloud implements PureNoteCloudBackend {
  final _files = <String, Uint8List>{};

  @override
  PureNoteSyncMode get mode => PureNoteSyncMode.googleDrive;

  @override
  String get syncRootId => 'google_drive:$kPureNoteDisplayDirectPath';

  @override
  String get displaySyncPath => kPureNoteDisplayDirectPath;

  @override
  Future<PureNoteBackendStatus> probeAndEnsurePureSeriesTree({
    bool ensureTree = true,
  }) async => PureNoteBackendStatus(
    mode: mode,
    reachable: true,
    displayPath: displaySyncPath,
    message: 'Test',
  );

  @override
  Future<Uint8List?> readNoteFileBytes(
    String relativePath, {
    bool Function()? isCancelled,
  }) async => _files[relativePath];

  @override
  Future<void> writeNoteFileBytes(String relativePath, List<int> bytes) async {
    _files[relativePath] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> deleteNoteFile(String relativePath) async {
    _files.remove(relativePath);
  }

  @override
  Future<int?> notifyRemoteChanged({String? sourceDevice}) async => null;

  @override
  void close() {}
}
