import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/calendar/calendar_controller.dart';
import 'package:recording/calendar/calendar_event.dart';
import 'package:recording/scan/scan_service.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/settings/text_scaling.dart';
import 'package:recording/ui/calendar_home_button.dart';
import 'package:recording/ui/calendar_page.dart';
import 'package:recording/ui/calendar_split_view.dart';
import 'package:recording/ui/scan_page.dart';
import 'package:recording/util/ids.dart';
import 'package:recording/vault/directory_vault_fs.dart';

class _Memory extends AppSettings {
  int writes = 0;
  @override
  Future<void> save() async {
    writes++;
  }
}

class _Ocr extends ScanService {
  int calls = 0;
  bool fail = false;
  @override
  Future<OcrText> recognize(ScanImage image, {bool latin = false}) async {
    calls++;
    if (fail) throw StateError('本地 OCR 测试错误');
    return const OcrText('中文 English 123\n\n第二段', 'local test engine');
  }
}

class _SlowOcr extends ScanService {
  final result = Completer<OcrText>();
  @override
  Future<OcrText> recognize(ScanImage image, {bool latin = false}) =>
      result.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('recording-scan-test-');
  });
  tearDown(() async {
    await temp.delete(recursive: true);
  });

  test('legacy preferences retain old values unknown fields and use safe additive defaults', () {
    final settings = AppSettings.fromJson({
      'vaultPath': 'Old/Folder',
      'vaultUri': 'old-uri',
      'aiCustomPrompt': '保留',
      'retainChats': false,
      'futureOption': {'x': 1},
    });
    expect(settings.fontScale, 1);
    expect(settings.calendarFraction, .53);
    settings.fontScale = 1.15;
    settings.calendarDateScale = 1.3;
    settings.calendarAgendaScale = .9;
    settings.calendarFraction = .6;
    final loaded = AppSettings.fromJson(
      jsonDecode(jsonEncode(settings.toJson())),
    );
    expect(loaded.vaultUri, 'old-uri');
    expect(loaded.aiCustomPrompt, '保留');
    expect(loaded.retainChats, false);
    expect(loaded.fontScale, 1.15);
    expect(loaded.calendarDateScale, 1.3);
    expect(loaded.calendarAgendaScale, .9);
    expect(loaded.calendarFraction, .6);
    expect(loaded.toJson()['futureOption'], {'x': 1});
  });
  test(
    'non-finite and out-of-range view preferences cannot produce broken layout',
    () {
      final s = AppSettings.fromJson({
        'fontScale': double.nan,
        'calendarDateScale': 99,
        'calendarAgendaScale': -7,
        'calendarFraction': 'bad',
      });
      expect(s.fontScale, 1);
      expect(s.calendarDateScale, 1.5);
      expect(s.calendarAgendaScale, .8);
      expect(s.calendarFraction, .53);
      expect(
        const RecordingTextScaler(TextScaler.linear(2), 1.15).scale(20),
        46,
      );
    },
  );
  test('only documented official model routes are image-capable; unknown routes use OCR', () {
    expect(
      scanSupportsVision('https://api.deepseek.com', 'deepseek-flash'),
      true,
    );
    expect(
      scanSupportsVision(
        'https://api.deepseek.com/v1',
        'deepseek-v4-flash-vision-exp',
      ),
      true,
    );
    for (final model in ['deepseek-chat', 'deepseek-v4-pro', 'unknown']) {
      expect(scanSupportsVision('https://api.deepseek.com', model), false);
    }
    expect(
      scanSupportsVision(
        'https://api.deepseek.com.evil.test',
        'deepseek-flash',
      ),
      false,
    );
    expect(
      scanSupportsVision('http://api.deepseek.com', 'deepseek-flash'),
      false,
    );
  });
  test('real preferences atomic save/reload recovers prior file after interruption', () async {
    const path = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(path, (call) async => temp.path);
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(path, null),
    );
    final target = await AppSettings.file();
    expect(target.path, startsWith(temp.path));
    final s = AppSettings(
      vaultPath: 'Original',
      fontScale: 1.15,
      calendarFraction: .65,
    );
    await s.save();
    final reloaded = await AppSettings.load();
    expect(reloaded.fontScale, 1.15);
    expect(reloaded.calendarFraction, .65);
    await target.rename('${target.path}.bak');
    final recovered = await AppSettings.load();
    expect(recovered.vaultPath, 'Original');
    expect(recovered.fontScale, 1.15);
  });
  test('upcoming preview excludes completed occurrences and respects repeats exclusions year boundary', () async {
    final c = CalendarController(
      DirectoryVaultFs(temp),
      now: () => DateTime(2026, 12, 31, 23, 59),
    );
    addTearDown(c.dispose);
    await c.save(
      CalendarEvent(
        id: newId(),
        title: 'done',
        date: c.today,
        allDay: true,
        completedDates: {'${c.today}'},
      ),
    );
    await c.save(
      CalendarEvent(
        id: newId(),
        title: 'daily',
        date: c.today,
        allDay: true,
        repeat: CalendarRepeat.daily,
        excludedDates: {'2027-01-01'},
      ),
    );
    await c.save(
      CalendarEvent(
        id: newId(),
        title: 'future',
        date: CalendarDay(2027, 1, 1),
        startMinute: 9 * 60,
        endMinute: 10 * 60,
      ),
    );
    final items = c.upcoming();
    expect(items.length, 5);
    expect(items.any((i) => i.event.title == 'done'), false);
    expect(items[0].event.title, 'daily');
    expect(items[1].event.title, 'future');
    expect(items[1].day, CalendarDay(2027, 1, 1));
    expect(
      items.any(
        (i) => i.event.title == 'daily' && i.day == CalendarDay(2027, 1, 1),
      ),
      false,
    );
  });
  Future<ScanImage> image() async {
    final file = File('${temp.path}/source.png');
    await file.writeAsBytes(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=',
      ),
    );
    return ScanImage(file.path, 1, 1, previewBytes: await file.readAsBytes());
  }

  Future<void> finishIo(WidgetTester t) async {
    for (var i = 0; i < 30; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await t.pump(const Duration(milliseconds: 20));
    }
    await t.pumpAndSettle();
  }

  testWidgets(
    'OCR is opt-in editable and append returns text without invoking AI',
    (t) async {
      final source = (await t.runAsync(image))!;
      final service = _Ocr();
      ScanResult? result;
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ScanPage(
                      image: source,
                      service: service,
                      vision: false,
                    ),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(service.calls, 0);
      expect(result, isNull);
      await t.tap(find.text('Extract Text'));
      await finishIo(t);
      expect(service.calls, 1);
      await t.enterText(
        find.byKey(const ValueKey('ocr-result-text')),
        '修改后中文\nEnglish',
      );
      await t.ensureVisible(find.text('Append to Note'));
      await t.tap(find.text('Append to Note'));
      await t.pumpAndSettle();
      expect(result!.text, '修改后中文\nEnglish');
      expect(result!.append, true);
      expect(result!.ai, isNull);
      await t.pumpWidget(const SizedBox());
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
    },
  );
  testWidgets('OCR errors are visible and never become fake recognized text', (
    t,
  ) async {
    final source = (await t.runAsync(image))!;
    final service = _Ocr()..fail = true;
    await t.pumpWidget(
      MaterialApp(
        home: ScanPage(image: source, service: service, vision: false),
      ),
    );
    await t.tap(find.text('Extract Text'));
    await finishIo(t);
    expect(find.textContaining('本地 OCR 测试错误'), findsOneWidget);
    expect(find.byKey(const ValueKey('ocr-result-text')), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
  });

  testWidgets(
    'Ask AI on a text-only model returns OCR context and no image upload',
    (t) async {
      final source = (await t.runAsync(image))!;
      final service = _Ocr();
      ScanResult? result;
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ScanPage(
                      image: source,
                      service: service,
                      vision: false,
                    ),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      await t.tap(find.text('Ask AI'));
      await finishIo(t);
      expect(service.calls, 1);
      expect(result!.ai!.text, contains('中文 English'));
      expect(result!.ai!.image, isNull);
      expect(result!.ai!.imageDataUrl, isNull);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Ask AI for a vision model prepares actual bytes without invoking OCR or sending',
    (t) async {
      final source = (await t.runAsync(image))!;
      final service = _Ocr();
      ScanResult? result;
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        ScanPage(image: source, service: service, vision: true),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      await t.tap(find.text('Ask AI'));
      await finishIo(t);
      expect(service.calls, 0);
      expect(
        result,
        isNotNull,
        reason: 'Background image encoding must not capture widget state',
      );
      expect(result!.ai!.image, source.previewBytes);
      // Request preparation is deferred to the AI panel so Scan can close
      // immediately. Actual encoding/HTTP pixels are covered in ai_image_151.
      expect(result!.ai!.imageDataUrl, isNull);
      expect(result!.ai!.text, isEmpty);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'calendar resize mouse/vertical drag persists once and restores saved ratio',
    (t) async {
      final c = CalendarController(DirectoryVaultFs(temp));
      final prefs = _Memory();
      addTearDown(c.dispose);
      t.view.physicalSize = const Size(520, 1000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(
        MaterialApp(
          home: CalendarPage(controller: c, settings: prefs),
        ),
      );
      await finishIo(t);
      final handle = find.byKey(const ValueKey('calendar-resize-handle'));
      final before = t.getCenter(handle).dy;
      await t.drag(handle, const Offset(0, 90));
      await t.pumpAndSettle();
      expect(t.getCenter(handle).dy, greaterThan(before + 30));
      expect(prefs.writes, 1);
      final ratio = prefs.calendarFraction;
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(
        MaterialApp(
          home: CalendarPage(controller: c, settings: prefs),
        ),
      );
      await finishIo(t);
      expect(
        t.widget<CalendarSplitView>(find.byType(CalendarSplitView)).fraction,
        ratio,
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'cancel during OCR returns immediately and late recognition cannot pop or insert into the Note',
    (t) async {
      final source = (await t.runAsync(image))!;
      final service = _SlowOcr();
      var returned = false;
      ScanResult? result;
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ScanPage(
                      image: source,
                      service: service,
                      vision: false,
                    ),
                  ),
                );
                returned = true;
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      await t.tap(find.text('Extract Text'));
      await t.pump();
      await t.pageBack();
      await t.pumpAndSettle();
      expect(returned, true);
      expect(result, isNull);
      service.result.complete(
        const OcrText('This late result must be ignored', 'test'),
      );
      await t.pump();
      await t.pumpAndSettle();
      expect(find.byType(ScanPage), findsNothing);
      expect(find.text('open'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'long calendar press previews real events and opens their actual date',
    (t) async {
      final c = CalendarController(DirectoryVaultFs(temp));
      addTearDown(c.dispose);
      await t.runAsync(
        () => c.save(
          CalendarEvent(
            id: newId(),
            title: 'Actual schedule',
            date: c.today.addDays(1),
            allDay: true,
          ),
        ),
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(
              actions: [CalendarHomeButton(controller: c, settings: _Memory())],
            ),
          ),
        ),
      );
      await t.longPress(find.byType(CalendarHomeButton));
      await finishIo(t);
      expect(find.text('Upcoming Events'), findsOneWidget);
      expect(find.text('Actual schedule'), findsOneWidget);
      await t.tap(find.text('Actual schedule'));
      await finishIo(t);
      expect(find.byType(CalendarPage), findsOneWidget);
      expect(
        t.widget<CalendarPage>(find.byType(CalendarPage)).initialDay,
        c.today.addDays(1),
      );
    },
  );
  testWidgets(
    'large calendar fonts and a small landscape viewport remain scrollable without overflow',
    (t) async {
      final c = CalendarController(DirectoryVaultFs(temp));
      addTearDown(c.dispose);
      t.view.physicalSize = const Size(600, 360);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final prefs = _Memory()
        ..calendarDateScale = 1.5
        ..calendarAgendaScale = 1.5;
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: CalendarPage(controller: c, settings: prefs),
        ),
      );
      await finishIo(t);
      expect(t.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('calendar-resize-handle')),
        findsOneWidget,
      );
    },
  );
  testWidgets('calendar font controls open, change both independent scales and save', (t) async {
    final c=CalendarController(DirectoryVaultFs(temp));addTearDown(c.dispose);final prefs=_Memory();
    await t.pumpWidget(MaterialApp(home:CalendarPage(controller:c,settings:prefs)));await finishIo(t);
    await t.tap(find.byTooltip('Calendar Display Settings'));await t.pumpAndSettle();
    expect(find.text('Date Text Size'),findsOneWidget);expect(find.byType(Slider),findsNWidgets(2));
    await t.tapAt(t.getCenter(find.byType(Slider).first)+const Offset(45,0));await t.pump();
    await t.tapAt(t.getCenter(find.byType(Slider).last)+const Offset(25,0));await t.pump();
    await t.tap(find.text('Done'));await t.pumpAndSettle();
    expect(prefs.calendarDateScale,greaterThan(1));expect(prefs.calendarAgendaScale,greaterThan(1));expect(prefs.writes,1);expect(t.takeException(),isNull);
  });
}
