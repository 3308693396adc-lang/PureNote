import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/focus/focus_controller.dart';
import 'package:recording/vault/directory_vault_fs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('process death keeps running time and unknown fields without duplicate sessions', () async {
    final dir = await Directory.systemTemp.createTemp('recording-focus-');
    final fs = DirectoryVaultFs(dir);
    var now = DateTime(2026, 11, 5, 10);
    final first = FocusController(() => fs, clock: () => now);
    await first.initialize();
    await first.start(book: '学习', note: '学习/笔记.md');
    now = now.add(const Duration(minutes: 3));
    await first.checkpoint();
    final json = jsonDecode(
      await fs.readString(FocusController.activePath),
    ) as Map<String, dynamic>;
    json['futureField'] = {'retain': true};
    await fs.writeStringAtomic(FocusController.activePath, jsonEncode(json));
    now = now.add(const Duration(hours: 2));
    first.dispose();

    final restored = FocusController(() => fs, clock: () => now);
    await restored.initialize();
    expect(restored.running, isTrue);
    expect(restored.active?['interrupted'], isFalse);
    expect(restored.elapsed, const Duration(hours: 2, minutes: 3));
    now = now.add(const Duration(minutes: 2));
    await restored.finish();
    await restored.finish();
    expect(restored.records.length, 1);
    expect(
      restored.records.single['elapsedMs'],
      const Duration(hours: 2, minutes: 5).inMilliseconds,
    );
    expect(restored.records.single['futureField'], {'retain': true});
    expect(restored.records.single['note'], '学习/笔记.md');
    await restored.deleteRecord(restored.records.single['id'] as String);
    expect(restored.records, isEmpty);
    expect((await fs.list('.recording/trash/focus')).length, 1);
    restored.dispose();
    await dir.delete(recursive: true);
  });

  test(
    'countdown caps elapsed and a malformed future state is never overwritten',
    () async {
      final dir = await Directory.systemTemp.createTemp('recording-focus-');
      final fs = DirectoryVaultFs(dir);
      var now = DateTime(2026, 12, 31, 23, 50);
      final c = FocusController(() => fs, clock: () => now);
      await c.initialize();
      await c.start(target: const Duration(minutes: 25));
      now = now.add(const Duration(hours: 3));
      expect(c.elapsed, const Duration(minutes: 25));
      await c.finish();
      expect(
        c.records.single['elapsedMs'],
        const Duration(minutes: 25).inMilliseconds,
      );
      c.dispose();
      const future = '{"schema":999,"opaque":"keep"}';
      await fs.writeStringAtomic(FocusController.activePath, future);
      final newer = FocusController(() => fs, clock: () => now);
      await newer.initialize();
      expect(newer.error, isNotNull);
      await expectLater(newer.start(), throwsStateError);
      expect(await fs.readString(FocusController.activePath), future);
      newer.dispose();
      await dir.delete(recursive: true);
    },
  );

  test('background lifecycle writes a durable checkpoint', () async {
    final dir = await Directory.systemTemp.createTemp('recording-focus-life-');
    final fs = DirectoryVaultFs(dir);
    var now = DateTime(2026, 11, 5, 23, 58);
    final c = FocusController(() => fs, clock: () => now);
    await c.initialize();
    await c.start();
    now = now.add(const Duration(minutes: 3));
    c.didChangeAppLifecycleState(AppLifecycleState.paused);
    // The checkpoint is serialized behind the controller's operation queue.
    for (var i = 0; i < 20 && c.active?['elapsedMs'] != 180000; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(c.active?['elapsedMs'], const Duration(minutes: 3).inMilliseconds);
    final stored = jsonDecode(await fs.readString(FocusController.activePath)) as Map;
    expect(stored['elapsedMs'], const Duration(minutes: 3).inMilliseconds);
    expect(stored['status'], 'running');
    c.dispose();
    await dir.delete(recursive: true);
  });

  test('cold-start countdown completes at its target and paused time stays excluded', () async {
    final dir = await Directory.systemTemp.createTemp('focus-cold-countdown-');
    final fs = DirectoryVaultFs(dir);
    var now = DateTime(2026, 11, 15, 23, 50);
    final first = FocusController(() => fs, clock: () => now);
    await first.initialize();
    await first.start(target: const Duration(minutes: 25));
    now = now.add(const Duration(minutes: 10));
    await first.pause();
    first.dispose();
    now = now.add(const Duration(hours: 2));
    final paused = FocusController(() => fs, clock: () => now);
    await paused.initialize();
    expect(paused.paused, isTrue);
    expect(paused.elapsed, const Duration(minutes: 10));
    await paused.resume();
    paused.dispose();
    now = now.add(const Duration(hours: 1));
    final recovered = FocusController(() => fs, clock: () => now);
    await recovered.initialize();
    expect(recovered.running, isFalse);
    expect(recovered.records.single['elapsedMs'], 25 * 60 * 1000);
    expect((recovered.records.single['segments'] as List).length, 2);
    await recovered.finish();
    expect(recovered.records, hasLength(1));
    recovered.dispose();
    await dir.delete(recursive: true);
  });

  test(
    'daily totals split a confirmed session at midnight across the year',
    () {      final record = <String, dynamic>{
        'segments': [
          {
            'start': DateTime.utc(2026, 12, 31, 23, 50).toIso8601String(),
            'durationMs': const Duration(minutes: 30).inMilliseconds,
          },
        ],
      };
      expect(
        focusMillisecondsBetween(
          [record],
          DateTime.utc(2026, 12, 31),
          DateTime.utc(2027),
        ),
        const Duration(minutes: 10).inMilliseconds,
      );
      expect(
        focusMillisecondsBetween(
          [record],
          DateTime.utc(2027),
          DateTime.utc(2027, 1, 2),
        ),
        const Duration(minutes: 20).inMilliseconds,
      );
    },
  );
}
