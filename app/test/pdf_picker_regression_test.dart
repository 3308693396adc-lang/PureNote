import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/ui/library_transfer.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _Picker extends FilePicker {
  bool fail = false;
  int calls = 0;
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    calls++;
    // withData=true caused StandardMessageCodec/ByteArrayOutputStream to kill
    // Android's main thread for a 63 MB PDF. This must never regress.
    expect(withData, isFalse);
    expect(allowedExtensions, contains('pdf'));
    if (fail) throw PlatformException(code: 'provider', message: '测试提供方拒绝读取');
    return null;
  }
}

void main() {
  FilePicker.platform = _Picker();
  for (final fail in [false, true]) {
    testWidgets(
      'PDF picker uses file paths; provider failure=$fail is contained',
      (tester) async {
        late Directory dir;
        late LibraryController library;
        await tester.runAsync(() async {
          dir = await Directory.systemTemp.createTemp('recording-picker-');
          final repo = VaultRepository(DirectoryVaultFs(dir));
          await repo.createNotebook('QA Book');
          library = LibraryController(repo)..notebook = 'QA Book';
        });
        final previous = FilePicker.platform;
        final picker = _Picker()..fail = fail;
        FilePicker.platform = picker;
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () =>
                        LibraryTransfer(library).importFiles(context),
                    child: const Text('Import'),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Import'));
          for (
            var i = 0;
            i < 50 && find.text('Choose This Book').evaluate().isEmpty;
            i++
          ) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump();
          }
          await tester.pumpAndSettle();
          await tester.tap(find.text('Choose This Book'));
          for (var i = 0; i < 50 && picker.calls == 0; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump();
          }
          await tester.pumpAndSettle();
          expect(picker.calls, 1);
          if (fail) expect(find.textContaining('Unable to choose or import files'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        } finally {
          FilePicker.platform = previous;
          library.dispose();
          await tester.runAsync(() => dir.delete(recursive: true));
        }
      },
    );
  }
}
