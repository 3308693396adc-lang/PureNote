import 'dart:convert';

import '../l10n/app_text.dart';

enum CalendarRepeat { none, daily, weekly }

/// A floating local civil date. UTC is used only for calendar arithmetic, never
/// to convert a saved schedule into another timezone or add 24 local hours.
class CalendarDay implements Comparable<CalendarDay> {
  CalendarDay(this.year, this.month, this.day) {
    if (year < 1 ||
        year > 9999 ||
        month < 1 ||
        month > 12 ||
        day < 1 ||
        day > 31) {
      throw const FormatException("Invalid date");
    }
    final check = DateTime.utc(year, month, day);
    if (year < 1 ||
        year > 9999 ||
        check.year != year ||
        check.month != month ||
        check.day != day) {
      throw const FormatException("Invalid date");
    }
  }
  factory CalendarDay.fromLocal(DateTime local) =>
      CalendarDay(local.year, local.month, local.day);
  factory CalendarDay.parse(String value) {
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
      throw const FormatException("Invalid event date format");
    }
    final parts = value.split('-').map(int.parse).toList();
    return CalendarDay(parts[0], parts[1], parts[2]);
  }
  final int year, month, day;
  DateTime get _civil => DateTime.utc(year, month, day);
  int get weekday => _civil.weekday;
  int get daysInMonth => DateTime.utc(year, month + 1, 0).day;
  DateTime get localDateTime => DateTime(year, month, day);
  CalendarDay addDays(int days) =>
      CalendarDay.fromLocal(_civil.add(Duration(days: days)));
  @override
  int compareTo(CalendarDay other) => _civil.compareTo(other._civil);
  @override
  bool operator ==(Object other) =>
      other is CalendarDay &&
      year == other.year &&
      month == other.month &&
      day == other.day;
  @override
  int get hashCode => Object.hash(year, month, day);
  @override
  String toString() =>
      '${year.toString().padLeft(4, '0')}-'
      '${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';
}

class CalendarEvent {
  CalendarEvent({
    required this.id,
    required this.title,
    required this.date,
    this.allDay = false,
    this.startMinute,
    this.endMinute,
    this.note = '',
    this.repeat = CalendarRepeat.none,
    Set<String> completedDates = const {},
    Set<String> excludedDates = const {},
    this.updated = '',
    this.revision,
    Map<String, dynamic> original = const {},
  }) : completedDates = Set.unmodifiable(completedDates),
       excludedDates = Set.unmodifiable(excludedDates),
       original = Map.unmodifiable(original);

  static final idPattern = RegExp(
    r'^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$',
  );
  final String id, title, note, updated;
  final CalendarDay date;
  final bool allDay;
  final int? startMinute, endMinute;
  final CalendarRepeat repeat;
  final Set<String> completedDates, excludedDates;
  final String? revision;
  final Map<String, dynamic> original;

  factory CalendarEvent.decode(String text, {String? revision}) {
    if (text.length > 2 * 1024 * 1024) {
      throw const FormatException(
        "Event file is too large. Original is retained.",
      );
    }
    final value = jsonDecode(text);
    if (value is! Map<String, dynamic> || value['version'] != 1) {
      throw const FormatException(
        "Unsupported event version. Original is retained.",
      );
    }
    final id = value['id'], title = value['title'], date = value['date'];
    final note = value['note'] ?? '', allDay = value['allDay'];
    final start = value['startMinute'], end = value['endMinute'];
    final repeat = CalendarRepeat.values.where(
      (r) => r.name == value['repeat'],
    );
    if (id is! String ||
        title is! String ||
        date is! String ||
        note is! String ||
        allDay is! bool ||
        repeat.length != 1 ||
        (start != null && start is! int) ||
        (end != null && end is! int) ||
        (value['updated'] != null && value['updated'] is! String)) {
      throw const FormatException(
        "Invalid event format. Original is retained.",
      );
    }
    Set<String> dates(String key) {
      final list = value[key] ?? <String>[];
      if (list is! List || list.any((d) => d is! String)) {
        throw const FormatException("Invalid event status format");
      }
      for (final d in list) {
        CalendarDay.parse(d as String);
      }
      return list.cast<String>().toSet();
    }

    final result = CalendarEvent(
      id: id,
      title: title,
      date: CalendarDay.parse(date),
      note: note,
      allDay: allDay,
      startMinute: start as int?,
      endMinute: end as int?,
      repeat: repeat.single,
      completedDates: dates('completedDates'),
      excludedDates: dates('excludedDates'),
      updated: value['updated'] as String? ?? '',
      revision: revision,
      original: value,
    );
    result.validate();
    return result;
  }

  void validate() {
    if (!idPattern.hasMatch(id) ||
        title.trim().isEmpty ||
        title.length > 200 ||
        note.length > 10000) {
      throw const FormatException(
        "Title must be at most 200 characters; notes at most 10,000 characters",
      );
    }
    if (allDay) {
      if (startMinute != null || endMinute != null) {
        throw const FormatException(
          "All-day events cannot include start or end times",
        );
      }
    } else if (startMinute == null ||
        endMinute == null ||
        startMinute! < 0 ||
        startMinute! > 1439 ||
        endMinute! > 1439 ||
        endMinute! <= startMinute!) {
      throw const FormatException(
        "End time must follow start time on the same day",
      );
    }
    for (final d in {...completedDates, ...excludedDates}) {
      CalendarDay.parse(d);
    }
  }

  bool occursOn(CalendarDay day) {
    if (day.compareTo(date) < 0 || excludedDates.contains(day.toString())) {
      return false;
    }
    return switch (repeat) {
      CalendarRepeat.none => day == date,
      CalendarRepeat.daily => true,
      CalendarRepeat.weekly => day.weekday == date.weekday,
    };
  }

  bool completedOn(CalendarDay day) => completedDates.contains(day.toString());
  String get repeatLabel => switch (repeat) {
    CalendarRepeat.none => "Does Not Repeat",
    CalendarRepeat.daily => AppText.daily,
    CalendarRepeat.weekly => AppText.weekly,
  };
  String get timeLabel => allDay
      ? "All Day"
      : '${formatMinute(startMinute!)}–${formatMinute(endMinute!)}';
  static String formatMinute(int minute) =>
      '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}';

  Map<String, dynamic> toJson() => {
    ...original,
    'version': 1,
    'id': id,
    'title': title,
    'date': '$date',
    'allDay': allDay,
    'startMinute': startMinute,
    'endMinute': endMinute,
    'note': note,
    'repeat': repeat.name,
    'updated': updated,
    'completedDates': completedDates.toList()..sort(),
    'excludedDates': excludedDates.toList()..sort(),
  };
  String encode() {
    validate();
    return jsonEncode(toJson());
  }

  CalendarEvent copyWith({
    String? id,
    String? title,
    CalendarDay? date,
    bool? allDay,
    int? startMinute,
    int? endMinute,
    String? note,
    CalendarRepeat? repeat,
    Set<String>? completedDates,
    Set<String>? excludedDates,
    String? updated,
    String? revision,
  }) {
    final nextAllDay = allDay ?? this.allDay;
    return CalendarEvent(
      id: id ?? this.id,
      title: title ?? this.title,
      date: date ?? this.date,
      allDay: nextAllDay,
      startMinute: nextAllDay ? null : startMinute ?? this.startMinute,
      endMinute: nextAllDay ? null : endMinute ?? this.endMinute,
      note: note ?? this.note,
      repeat: repeat ?? this.repeat,
      completedDates: completedDates ?? this.completedDates,
      excludedDates: excludedDates ?? this.excludedDates,
      updated: updated ?? this.updated,
      revision: revision ?? this.revision,
      original: original,
    );
  }
}
