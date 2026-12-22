import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/focus/focus_controller.dart';
import 'package:recording/focus/focus_summary.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/backup/backup_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'displayed sessions and daily/week totals use the same complete seconds',
    () {
      final start = DateTime(2026, 11, 7, 10);
      final records = [
        for (final seconds in [3993, 1871, 2163])
          <String, dynamic>{
            'elapsedMs': seconds * 1000 + 400,
            'endedAt': start
                .add(Duration(seconds: seconds))
                .toUtc()
                .toIso8601String(),
            'segments': [
              {
                'start': start.toUtc().toIso8601String(),
                'durationMs': seconds * 1000 + 400,
              },
            ],
          },
      ];
      final original = jsonEncode(records);
      final days = focusDays(records);
      expect(focusDurationText(days.single.seconds), '02:13:47');
      expect(days.single.entries.map((e) => focusDurationText(e.seconds)), [
        '01:06:33',
        '00:31:11',
        '00:36:03',
      ]);
      expect(
        days.single.seconds,
        days.single.entries.fold<int>(0, (a, b) => a + b.seconds),
      );
      expect(
        focusMillisecondsBetween(
              records,
              DateTime(2026, 11, 7),
              DateTime(2026, 11, 8),
            ) ~/
            1000,
        8028,
      );
      expect(jsonEncode(records), original);
    },
  );
  test('midnight split, fractional carry, missing segments and duplicates are safe', () {
    final start = DateTime(2026, 12, 31, 23, 59, 50);
    final record = <String, dynamic>{
      'id': 'one',
      'elapsedMs': 30000,
      'endedAt': start
          .add(const Duration(seconds: 30))
          .toUtc()
          .toIso8601String(),
      'segments': [
        {'start': start.toUtc().toIso8601String(), 'durationMs': 30000},
      ],
    };
    final days = focusDays([record, record]);
    expect(days.map((d) => d.seconds), [20, 10]);
    expect(days.every((d) => d.entries.length == 1), true);
    final fractional = focusDays([
      {
        'elapsedMs': 1400,
        'endedAt': DateTime(2027, 1, 1).toUtc().toIso8601String(),
        'segments': [
          {
            'start': DateTime(
              2026,
              12,
              31,
              23,
              59,
              59,
              500,
            ).toUtc().toIso8601String(),
            'durationMs': 1400,
          },
        ],
      },
    ]);
    expect(fractional.fold<int>(0, (sum, d) => sum + d.seconds), 1);
    final legacy = focusDays([
      {
        'elapsedMs': 61000,
        'endedAt': DateTime(2026, 11, 7, 15, 56).toUtc().toIso8601String(),
      },
    ]);
    expect(legacy.single.seconds, 61);
    expect(legacy.single.entries.single.legacy, true);
  });
  test('independent focus, metadata edits, restart, trash and backup retain original timing', () async {
    final dir = await Directory.systemTemp.createTemp('focus-152-');
    final restore = await Directory.systemTemp.createTemp('focus-152-restore-');
    addTearDown(() async {
      await dir.delete(recursive: true);
      await restore.delete(recursive: true);
    });
    final fs = DirectoryVaultFs(dir);
    var now = DateTime(2026, 11, 7, 23, 59, 50);
    final c = FocusController(() => fs, clock: () => now);
    await c.initialize();
    await c.start();
    expect(c.active!['book'], null);
    expect(c.active!['note'], null);
    now = now.add(const Duration(seconds: 30, milliseconds: 400));
    await c.finish();
    await c.finish();
    expect(c.records.length, 1);
    final first = Map<String, dynamic>.from(c.records.single);
    final id = first['id'] as String;
    final source = '${FocusController.recordsPath}/$id.json';
    final withExtra = {
      ...first,
      'futureField': {'untouched': true},
    };
    await fs.writeStringAtomic(source, jsonEncode(withExtra));
    await c.updateRecord(
      id,
      activity: '背六级单词',
      book: 'Book',
      note: 'Book/note.md',
    );
    var saved = jsonDecode(await fs.readString(source)) as Map;
    expect(saved['elapsedMs'], first['elapsedMs']);
    expect(saved['segments'], first['segments']);
    expect(saved['futureField'], {'untouched': true});
    expect(saved['activity'], '背六级单词');
    await c.updateRecord(id, activity: '新备注');
    saved = jsonDecode(await fs.readString(source)) as Map;
    expect(saved['book'], null);
    expect(saved['note'], null);
    final backup = await const BackupService().exportVault(fs);
    final other = DirectoryVaultFs(restore);
    await const BackupService().restore(other, backup, RestoreMode.merge);
    final restored = FocusController(() => other, clock: () => now);
    await restored.initialize();
    expect(restored.records.single['activity'], '新备注');
    expect(restored.records.single['elapsedMs'], 30400);
    await c.deleteRecord(id);
    expect(c.records, isEmpty);
    expect((await fs.list('.recording/trash/focus')).length, 1);
    await c.start(activity: '独立事项');
    now = now.add(const Duration(seconds: 15));
    await c.checkpoint();
    c.dispose();
    final recovered = FocusController(
      () => fs,
      clock: () => now.add(const Duration(hours: 3)),
    );
    await recovered.initialize();
    expect(recovered.running, true);
    expect(recovered.elapsed.inSeconds, 3 * 60 * 60 + 15);
    expect(recovered.active!['activity'], '独立事项');
    await recovered.finish();
    await recovered.finish();
    expect(recovered.records.length, 1);
    recovered.dispose();
    restored.dispose();
  });
}
