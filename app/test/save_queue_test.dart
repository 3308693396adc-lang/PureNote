import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/editor/save_queue.dart';

void main() {
  test(
    'edits arriving during a disk write are persisted before flush completes',
    () async {
      final queue = SaveQueue();
      final firstWrite = Completer<void>();
      var text = 'first';
      final writes = <String>[];
      queue.markDirty();
      final saving = queue.flush(() async {
        writes.add(text);
        if (writes.length == 1) await firstWrite.future;
      });
      text = 'new input';
      queue.markDirty();
      var navigationCompleted = false;
      final navigation = queue
          .flush(() async => fail('must share the current flush'))
          .then((_) => navigationCompleted = true);
      await Future<void>.delayed(Duration.zero);
      expect(navigationCompleted, isFalse);
      firstWrite.complete();
      await Future.wait([saving, navigation]);
      expect(writes, ['first', 'new input']);
      expect(queue.dirty, isFalse);
    },
  );

  test('failed save stays dirty and can be retried', () async {
    final queue = SaveQueue()..markDirty();
    await expectLater(
      queue.flush(() async => throw StateError('disk full')),
      throwsStateError,
    );
    expect(queue.dirty, isTrue);
    await queue.flush(() async {});
    expect(queue.dirty, isFalse);
  });
}
