import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/cloud/direct/direct_sync_session.dart';
import 'package:recording/cloud/purenote_cloud_backend.dart';

class _SlowDrive extends Fake implements PureNoteCloudBackend {
  final pending = Completer<Uint8List?>();
  bool interruptFirst = false;
  int requests = 0;
  int closes = 0;

  @override
  Future<Uint8List?> readNoteFileBytes(
    String relativePath, {
    bool Function()? isCancelled,
  }) {
    requests++;
    if (interruptFirst && requests == 1) {
      throw const HandshakeException('disconnected');
    }
    return pending.future;
  }

  @override
  void close() => closes++;
}

void main() {
  test(
    'PN-019 retries a disconnected read once and verifies the response',
    () async {
      final drive = _SlowDrive()..interruptFirst = true;
      drive.pending.complete(Uint8List.fromList([5, 6]));
      final session = DirectSyncSession(drive);
      expect(await session.readNoteFileBytes('objects/x'), [5, 6]);
      expect(drive.requests, 2);
      session.close();
    },
  );
  test('PN-019 blocked metadata times out without a successful read', () async {
    final drive = _SlowDrive();
    final session = DirectSyncSession(
      drive,
      timeout: const Duration(milliseconds: 20),
    );
    await expectLater(
      session.readNoteFileBytes('manifest'),
      throwsA(isA<TimeoutException>()),
    );
    expect(drive.requests, 1);
    session.close();
    drive.pending.completeError(StateError('late'));
    await Future<void>.delayed(Duration.zero);
    expect(drive.closes, 1);
  });

  test('PN-019 cancellation releases in-flight operations and prevents later requests', () async {
    final drive = _SlowDrive();
    final session = DirectSyncSession(drive);
    final read = session.readNoteFileBytes('objects/x');
    session.cancel();
    await expectLater(read, throwsStateError);
    await expectLater(session.readNoteFileBytes('manifest'), throwsStateError);
    drive.pending.complete(Uint8List(1));
    session.close();
    expect(drive.requests, 1);
    expect(drive.closes, 1);
  });
}
