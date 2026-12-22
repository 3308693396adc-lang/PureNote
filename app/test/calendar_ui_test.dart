import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/calendar/calendar_event.dart';
import 'package:recording/calendar/calendar_controller.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/ui/calendar_page.dart';
import 'package:recording/ui/components.dart';
import 'package:recording/util/ids.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _Settings extends AppSettings {
  _Settings(String path) : super(vaultPath: path);
  @override
  Future<void> save() async {}
}

class _Secrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

void main() {
  late Directory root;
  late LibraryController library;
  late AppHost host;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('recording-calendar-ui-');
    library = LibraryController(VaultRepository(DirectoryVaultFs(root)));
    await library.refresh();
    host = AppHost(
      library: library,
      openAi: () {},
      themeMode: ThemeMode.light,
      setThemeMode: (_) {},
      settings: _Settings(root.path),
      secrets: _Secrets(),
      server: VaultServer(library.repo.fs),
      onSettingsChanged: () async {},
    );
  });
  tearDown(() async {
    library.dispose();
    if (root.existsSync()) await root.delete(recursive: true);
  });
  Future<void> viewport(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
  }

  Future<void> settleIo(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 160; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (done()) return;
    }
    expect(done(), isTrue);
  }

  Widget home({double scale = 1}) => MaterialApp(
    theme: recordingTheme(Brightness.light),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: AppShell(library: library, host: host),
  );

  testWidgets('clock lease updates the local day automatically at midnight', (
    tester,
  ) async {
    var now = DateTime(2026, 12, 31, 23, 59, 59, 800);
    final controller = CalendarController(library.repo.fs, now: () => now);
    await tester.runAsync(
      () => controller.save(
        CalendarEvent(
          id: newId(),
          title: '跨日提示',
          date: CalendarDay(2026, 12, 31),
          allDay: true,
        ),
      ),
    );
    final detach = controller.watchClock();
    expect(controller.hasToday, isTrue);
    now = DateTime(2027, 1, 1, 0, 0, 0, 101);
    await tester.pump(const Duration(milliseconds: 301));
    expect(controller.today, CalendarDay(2027, 1, 1));
    expect(controller.hasToday, isFalse);
    detach();
    controller.dispose();
  });

  testWidgets(
    'Books, Recent and Favorites show distinct correct data and + keeps only creation actions',
    (tester) async {
      await viewport(tester, const Size(360, 800));
      final entries = await tester.runAsync(() async {
        await library.repo.createNotebook('界面验收');
        final old = await library.repo.createNote('界面验收', title: '较早记录');
        final recent = await library.repo.createNote('界面验收', title: '最新记录');
        await library.repo.toggleStar(recent);
        await File('${root.path}/${old.relativePath}')
            .setLastModified(DateTime(2025, 1, 1));
        await File('${root.path}/${recent.relativePath}')
            .setLastModified(DateTime(2026, 1, 1));
        await library.refresh();
        return [old, recent];
      });
      expect(entries, isNotNull);
      await tester.pumpWidget(home());
      await tester.pumpAndSettle();
      final segPill = find.byKey(const ValueKey('home-section-pill'));
      expect(
        find.descendant(of: segPill, matching: find.text('Recent')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: segPill, matching: find.text('Books')),
        findsOneWidget,
      );
      expect(find.text('我的小册子'), findsNothing);
      expect(find.textContaining('收纳你的日常'), findsNothing);
      // Home opens directly on Books first; switching to Recent shows latest records in descending order.
      await settleIo(tester, () => library.notebooks.length == 1);
      expect(library.section, 'all');
      expect(find.text('界面验收'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('home-tab-recent')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home-tab-recent')));
      await settleIo(
        tester,
        () => library.entries.length == 2 && library.section == 'recent',
      );
      expect(library.entries.map((e) => e.title), ['最新记录', '较早记录']);
      expect(find.text('最新记录'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('home-tab-starred')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home-tab-starred')));
      await settleIo(
        tester,
        () => library.entries.length == 1 && library.section == 'starred',
      );
      expect(library.entries.single.title, '最新记录');
      expect(find.text('较早记录'), findsNothing);
      await tester.ensureVisible(find.byKey(const ValueKey('home-tab-books')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home-tab-books')));
      await settleIo(
        tester,
        () => library.entries.isEmpty && library.section == 'all',
      );
      expect(find.text('最新记录'), findsNothing);
      expect(find.text('界面验收'), findsOneWidget);
      expect(
        find.descendant(of: segPill, matching: find.text('Books')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('home-fab-add')),
          matching: find.byType(StudioCircleFab),
          matchRoot: true,
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('home-fab-add')));
      await tester.pumpAndSettle();
      for (final title in [
        'Quick Note',
        'New Book',
        'Import Mind Map',
      ]) {
        expect(find.text(title), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('top-import-btn')), findsOneWidget);
      for (final title in [
        'AI / Import Mind Map',
        'Scan OCR',
        'Import Files',
        'Sort',
        'Export Backup',
      ]) {
        expect(find.text(title), findsNothing);
      }
      expect(find.text('Record'), findsNothing);
      expect(find.text('Trash'), findsNothing);
      // Dismiss bottom sheet cleanly
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'home header fits 320dp large text with Search, AI Assistant, and Settings on top-right',
    (tester) async {
      await viewport(tester, const Size(320, 640));
      await tester.runAsync(() async {
        await library.repo.createNotebook('小屏');
        await library.refresh();
      });
      await tester.pumpWidget(home(scale: 1.8));
      await tester.pumpAndSettle();
      // Top bar is minimal: no left menu, Search / AI Assistant / Settings on top-right
      for (final title in ['Search', 'AI Assistant', 'Settings']) {
        final control = find.byTooltip(title);
        expect(control, findsOneWidget);
        final rect = tester.getRect(control);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(320));
      }
      expect(find.byKey(const ValueKey('shell-menu-btn')), findsNothing);
      expect(find.byKey(const ValueKey('home-focus-shortcut')), findsNothing);
      expect(find.byKey(const ValueKey('top-calendar-btn')), findsNothing);
      expect(find.byType(RecordingBrandMark), findsNothing);
      expect(find.text('Recording'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'calendar form creates daily all-day event above keyboard, completes one date and deletes series',
    (tester) async {
      await viewport(tester, const Size(360, 800));
      final day = library.calendar.today;
      await tester.pumpWidget(
        MaterialApp(
          theme: recordingTheme(Brightness.light),
          home: CalendarPage(controller: library.calendar),
        ),
      );
      await settleIo(tester, () => !library.calendar.loading);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('New Event'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Enter an event title.'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('event-title')),
        '跨版本日程',
      );
      await tester.tap(find.text('All Day'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('event-repeat-daily')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('event-repeat-daily')));
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();
      expect(tester.getBottomLeft(find.text('Save')).dy, lessThan(500));
      await tester.runAsync(() => tester.tap(find.text('Save')));
      await settleIo(tester, () => library.calendar.snapshot.events.isNotEmpty);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      final saved = library.calendar.snapshot.events.single;
      expect(saved.repeat, CalendarRepeat.daily);
      expect(saved.allDay, isTrue);
      expect(find.byKey(ValueKey('calendar-dot-$day')), findsOneWidget);
      final checkbox = find.byType(Checkbox);
      await tester.ensureVisible(checkbox);
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(checkbox));
      await settleIo(
        tester,
        () => library.calendar.on(day).single.completedOn(day),
      );
      expect(
        library.calendar.on(day.addDays(1)).single.completedOn(day.addDays(1)),
        isFalse,
      );
      await tester.tap(find.byTooltip('Event actions: 跨版本日程'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete Event'));
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('Entire Series')));
      await settleIo(tester, () => library.calendar.snapshot.events.isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'calendar navigates December to January and remains usable with large text on a small phone',
    (tester) async {
      await viewport(tester, const Size(320, 640));
      await tester.pumpWidget(
        MaterialApp(
          theme: recordingTheme(Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(1.8)),
            child: child!,
          ),
          home: CalendarPage(controller: library.calendar),
        ),
      );
      await settleIo(tester, () => !library.calendar.loading);
      await tester.pumpAndSettle();
      // Reach December of the current year through actual month controls.
      final shifts = 12 - library.calendar.today.month;
      for (var i = 0; i < shifts; i++) {
        await tester.tap(find.byTooltip('Next Month'));
        await tester.pumpAndSettle();
      }
      expect(find.text('${library.calendar.today.year}-12'), findsOneWidget);
      await tester.tap(find.byTooltip('Next Month'));
      await tester.pumpAndSettle();
      expect(find.text('${library.calendar.today.year + 1}-1'), findsOneWidget);
      await tester.tap(
        find.byKey(
          ValueKey('calendar-day-${library.calendar.today.year + 1}-01-01'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Today'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          '${library.calendar.today.year}-${library.calendar.today.month}',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
