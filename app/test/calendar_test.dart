import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/backup/backup_service.dart';
import 'package:recording/calendar/calendar_controller.dart';
import 'package:recording/calendar/calendar_event.dart';
import 'package:recording/calendar/calendar_store.dart';
import 'package:recording/util/hash.dart';
import 'package:recording/util/ids.dart';
import 'package:recording/vault/directory_vault_fs.dart';

class PausedCalendarRead extends DirectoryVaultFs {
  PausedCalendarRead(super.root);
  bool armed = false;
  final entered = Completer<void>(),
      release = Completer<void>(),
      written = Completer<void>();
  @override
  Future<String> readString(String relative) async {
    final text = await super.readString(relative);
    if (armed && relative.startsWith(CalendarStore.directory)) {
      armed = false;
      entered.complete();
      await release.future;
    }
    return text;
  }

  @override
  Future<void> writeStringAtomic(String relative, String data) async {
    await super.writeStringAtomic(relative, data);
    if (relative.startsWith(CalendarStore.directory) && !written.isCompleted) {
      written.complete();
    }
  }
}

void main() {
  late Directory root;
  late DirectoryVaultFs fs;
  late CalendarStore store;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('recording-calendar-');
    fs = DirectoryVaultFs(root);
    store = CalendarStore(fs);
  });
  tearDown(() async {
    if (!root.path.startsWith(Directory.systemTemp.path) ||
        !root.path.contains('recording-calendar-')) {
      throw StateError('Unsafe test cleanup');
    }
    if (await root.exists()) await root.delete(recursive: true);
  });
  CalendarEvent event({
    String title = '复诊安排',
    CalendarDay? day,
    CalendarRepeat repeat = CalendarRepeat.none,
    bool allDay = false,
    int start = 540,
  }) => CalendarEvent(
    id: newId(),
    title: title,
    date: day ?? CalendarDay(2026, 11, 4),
    allDay: allDay,
    startMinute: allDay ? null : start,
    endMinute: allDay ? null : start + 30,
    repeat: repeat,
  );

  test(
    'a save racing an older read finishes with a fresh calendar snapshot',
    () async {
      final initial = await store.save(event());
      final delayed = PausedCalendarRead(root)..armed = true;
      final controller = CalendarController(delayed);
      addTearDown(controller.dispose);
      final oldLoad = controller.refresh();
      await delayed.entered.future.timeout(const Duration(seconds: 5));
      final save = controller.save(initial.copyWith(title: '已保存的新内容'));
      await delayed.written.future.timeout(const Duration(seconds: 5));
      delayed.release.complete();
      await Future.wait([oldLoad, save]);
      expect(controller.snapshot.events.single.title, '已保存的新内容');
    },
  );

  test('an old vault read cannot overwrite a newly selected vault', () async {
    await store.save(event(title: '旧库内容'));
    final delayed = PausedCalendarRead(root)..armed = true;
    final controller = CalendarController(delayed);
    addTearDown(controller.dispose);
    final oldLoad = controller.refresh();
    await delayed.entered.future.timeout(const Duration(seconds: 5));
    final other = DirectoryVaultFs(
      await Directory('${root.path}/other-vault').create(),
    );
    await CalendarStore(other).save(event(title: '新库内容'));
    controller.useVault(other);
    await controller.refresh();
    delayed.release.complete();
    await oldLoad;
    expect(controller.snapshot.events.single.title, '新库内容');
  });

  test('today status follows local wall date changes while saved dates stay floating', () async {
    var now = DateTime(2026, 11, 4, 23, 59);
    final controller = CalendarController(fs, now: () => now);
    addTearDown(controller.dispose);
    await controller.save(event(allDay: true));
    expect(controller.hasToday, isTrue);
    now = DateTime(2026, 11, 5, 0, 1);
    controller.updateToday();
    expect(controller.hasToday, isFalse);
    now = DateTime(2026, 11, 4, 18);
    controller.updateToday();
    expect(controller.hasToday, isTrue);
    expect('${controller.snapshot.events.single.date}', '2026-11-04');
  });

  test('civil dates handle leap years, DST transition days and year boundaries without timezone shifts', () {
    expect(CalendarDay(2024, 2, 28).addDays(1), CalendarDay(2024, 2, 29));
    expect(CalendarDay(2024, 2, 29).addDays(1), CalendarDay(2024, 3, 1));
    expect(() => CalendarDay(1900, 2, 29), throwsFormatException);
    expect(CalendarDay(2000, 2, 29).daysInMonth, 29);
    expect(CalendarDay(2026, 12, 31).addDays(1), CalendarDay(2027, 1, 1));
    expect(CalendarDay(2026, 3, 8).addDays(1), CalendarDay(2026, 3, 9));
    expect(CalendarDay(2026, 11, 1).addDays(-1), CalendarDay(2026, 10, 31));
    expect('${CalendarDay.parse('0001-01-01')}', '0001-01-01');
    expect(
      () => CalendarDay.parse('2026-11-04T00:00:00Z'),
      throwsFormatException,
    );
    expect(() => CalendarDay(2026, 13, 1), throwsFormatException);
  });

  test('daily and weekly recurrence starts at its civil anchor and excludes only the selected day', () {
    final daily = event(
      day: CalendarDay(2026, 12, 31),
      repeat: CalendarRepeat.daily,
    );
    expect(daily.occursOn(CalendarDay(2026, 12, 30)), isFalse);
    expect(daily.occursOn(CalendarDay(2027, 1, 1)), isTrue);
    final weekly = daily.copyWith(
      repeat: CalendarRepeat.weekly,
      excludedDates: {'2027-01-07'},
      completedDates: {'2026-12-31'},
    );
    expect(weekly.occursOn(CalendarDay(2027, 1, 1)), isFalse);
    expect(weekly.occursOn(CalendarDay(2027, 1, 7)), isFalse);
    expect(weekly.occursOn(CalendarDay(2027, 1, 14)), isTrue);
    expect(weekly.completedOn(CalendarDay(2026, 12, 31)), isTrue);
    expect(weekly.completedOn(CalendarDay(2027, 1, 14)), isFalse);
  });

  test('old vault loads empty without creating files; calendar CRUD never rewrites old Markdown', () async {
    await fs.writeStringAtomic('旧册子/历史.md', '原始中文\r\n![](assets/原图.png)\r\n');
    final original = await fs.readBytes('旧册子/历史.md');
    expect((await store.load()).events, isEmpty);
    expect(await fs.exists(CalendarStore.directory), isFalse);
    final saved = await store.save(event());
    final edited = await store.save(
      saved.copyWith(title: '复诊安排已修改', note: '带上既往资料'),
    );
    final reopened = (await CalendarStore(
      DirectoryVaultFs(root),
    ).load()).events.single;
    expect(reopened.title, '复诊安排已修改');
    expect(reopened.note, '带上既往资料');
    expect(reopened.revision, edited.revision);
    expect(await fs.readBytes('旧册子/历史.md'), original);
    await store.delete(reopened);
    expect((await store.load()).events, isEmpty);
    expect(await fs.readBytes('旧册子/历史.md'), original);
  });

  test('stale edits and deletes cannot overwrite a newer version', () async {
    final old = await store.save(event());
    final next = await store.save(old.copyWith(title: '另一处的新内容'));
    await expectLater(
      store.save(old.copyWith(title: '旧窗口内容')),
      throwsStateError,
    );
    await expectLater(store.delete(old), throwsStateError);
    expect((await store.load()).events.single.title, next.title);
  });

  test('unknown versions, invalid dates and damaged files remain intact and do not hide good schedules', () async {
    await store.save(event());
    final future = event();
    final raw = jsonEncode({...future.toJson(), 'version': 2});
    await fs.writeStringAtomic(CalendarStore.path(future.id), raw);
    final loaded = await store.load();
    expect(loaded.events.length, 1);
    expect(loaded.issues.length, 1);
    await expectLater(store.save(future), throwsFormatException);
    await expectLater(
      store.delete(future.copyWith(revision: sha256Text(raw))),
      throwsFormatException,
    );
    expect(await fs.readString(CalendarStore.path(future.id)), raw);
    expect(
      () => CalendarEvent.decode(
        jsonEncode({...future.toJson(), 'date': '2026-02-30'}),
      ),
      throwsFormatException,
    );
    expect(
      () => CalendarEvent.decode(
        jsonEncode({...future.toJson(), 'repeat': 'monthly'}),
      ),
      throwsFormatException,
    );
  });

  test(
    'required title and same-day time range are validated before any write',
    () async {
      await expectLater(store.save(event(title: '  ')), throwsFormatException);
      await expectLater(
        store.save(event().copyWith(endMinute: 1)),
        throwsFormatException,
      );
      expect(await fs.exists(CalendarStore.directory), isFalse);
      final allDay = await store.save(event(allDay: true));
      expect(allDay.timeLabel, 'All Day');
      expect(allDay.startMinute, isNull);
    },
  );

  test(
    'agenda orders all-day first, then start time independent of completion',
    () {
      final a = event(title: '下午', start: 900);
      final b = event(
        title: '早上',
        start: 480,
      ).copyWith(completedDates: {'2026-11-04'});
      final c = event(title: '全天事项', allDay: true);
      final snapshot = CalendarSnapshot([a, b, c], []);
      expect(snapshot.on(CalendarDay(2026, 11, 4)).map((e) => e.title), [
        '全天事项',
        '早上',
        '下午',
      ]);
    },
  );

  test('controller updates today badge on save, complete, exclude, delete and local date changes', () async {
    var now = DateTime(2026, 12, 31, 23, 59, 59);
    final controller = CalendarController(fs, now: () => now);
    addTearDown(controller.dispose);
    await controller.refresh();
    expect(controller.hasToday, isFalse);
    await controller.save(
      event(day: controller.today, repeat: CalendarRepeat.daily),
    );
    expect(controller.hasToday, isTrue);
    await controller.setCompleted(
      controller.snapshot.events.single,
      controller.today,
      true,
    );
    expect(controller.hasToday, isTrue);
    now = DateTime(2027, 1, 1, 0, 0, 1);
    controller.updateToday();
    expect(controller.today, CalendarDay(2027, 1, 1));
    expect(
      controller.on(controller.today).single.completedOn(controller.today),
      isFalse,
    );
    await controller.delete(
      controller.snapshot.events.single,
      controller.today,
    );
    expect(controller.hasToday, isFalse);
    expect(controller.on(CalendarDay(2027, 1, 2)).length, 1);
    await controller.delete(
      controller.snapshot.events.single,
      controller.today,
      entireSeries: true,
    );
    expect(controller.snapshot.events, isEmpty);
  });

  test('whole-vault backup restores schedules, unknown v1 fields and per-day states; book export stays scoped', () async {
    await fs.writeStringAtomic('小册子/旧记录.md', '仍是原格式');
    final item = await store.save(
      event(
        repeat: CalendarRepeat.weekly,
      ).copyWith(completedDates: {'2026-11-04'}, excludedDates: {'2026-11-11'}),
    );
    final raw = jsonDecode(
      await fs.readString(CalendarStore.path(item.id)),
    ) as Map<String, dynamic>;
    await fs.writeStringAtomic(
      CalendarStore.path(item.id),
      jsonEncode({...raw, 'futureDisplayHint': 'keep'}),
    );
    final backup = await const BackupService().exportVault(fs);
    expect((await const BackupService().inspect(backup)).calendarEvents, 1);
    final scoped = await const BackupService().exportVault(fs, prefix: '小册子');
    expect((await const BackupService().inspect(scoped)).calendarEvents, 0);
    final other = DirectoryVaultFs(
      await Directory('${root.path}/fresh').create(),
    );
    await const BackupService().restore(other, backup, RestoreMode.merge);
    final restored = (await CalendarStore(other).load()).events.single;
    expect(restored.original['futureDisplayHint'], 'keep');
    expect(restored.completedOn(CalendarDay(2026, 11, 4)), isTrue);
    expect(restored.occursOn(CalendarDay(2026, 11, 11)), isFalse);
    expect(await other.readString('小册子/旧记录.md'), '仍是原格式');
  });

  test('backup conflict policies keep readable unique event IDs rather than filename siblings', () async {
    final item = await store.save(event());
    final backup = await const BackupService().exportVault(fs);
    await store.save(item.copyWith(title: '当前版本'));
    await const BackupService().restore(fs, backup, RestoreMode.skip);
    expect((await store.load()).events.single.title, '当前版本');
    await const BackupService().restore(fs, backup, RestoreMode.merge);
    final merged = await store.load();
    expect(merged.issues, isEmpty);
    expect(merged.events.map((e) => e.title).toSet(), {'当前版本', '复诊安排'});
    expect(merged.events.map((e) => e.id).toSet().length, 2);
    await const BackupService().restore(fs, backup, RestoreMode.replace);
    expect(
      (await store.load()).events.firstWhere((e) => e.id == item.id).title,
      '复诊安排',
    );
  });

  test(
    'noncanonical calendar backup paths cannot bypass preflight on Windows',
    () async {
      final item = await store.save(event());
      final before = await fs.readString(CalendarStore.path(item.id));
      final archive = Archive();
      final data = utf8.encode(item.copyWith(title: '不得覆盖').encode());
      archive.addFile(
        ArchiveFile(
          CalendarStore.path(item.id).replaceFirst('.recording', '.RECORDING'),
          data.length,
          data,
        ),
      );
      final bytes = Uint8List.fromList(ZipEncoder().encode(archive));
      await expectLater(
        const BackupService().restore(fs, bytes, RestoreMode.replace),
        throwsFormatException,
      );
      expect(await fs.readString(CalendarStore.path(item.id)), before);
    },
  );

  test('old backups do not erase calendars, future calendar data rejects restore before record writes', () async {
    final item = await store.save(event());
    Uint8List zip(Map<String, String> files) {
      final archive = Archive();
      for (final f in files.entries) {
        final data = utf8.encode(f.value);
        archive.addFile(ArchiveFile(f.key, data.length, data));
      }
      return Uint8List.fromList(ZipEncoder().encode(archive));
    }

    await const BackupService().restore(
      fs,
      zip({'旧册子/a.md': '旧备份'}),
      RestoreMode.replace,
    );
    expect((await store.load()).events.length, 1);
    final invalid = zip({
      '旧册子/不得写入.md': 'new',
      CalendarStore.path(item.id): jsonEncode({...item.toJson(), 'version': 2}),
    });
    await expectLater(
      const BackupService().restore(fs, invalid, RestoreMode.replace),
      throwsFormatException,
    );
    expect(await fs.exists('旧册子/不得写入.md'), isFalse);
    expect((await store.load()).events.single.title, item.title);
  });
}
