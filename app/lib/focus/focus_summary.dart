import 'dart:math' as math;

class FocusDayEntry {
  const FocusDayEntry(this.record, this.seconds, {this.legacy = false});
  final Map<String, dynamic> record;
  final int seconds;
  final bool legacy;
}

class FocusDay {
  FocusDay(this.date);
  final DateTime date;
  final List<FocusDayEntry> entries = [];
  int get seconds => entries.fold(0, (sum, entry) => sum + entry.seconds);
}

String focusDurationText(int seconds) {
  final value = math.max(0, seconds);
  return '${(value ~/ 3600).toString().padLeft(2, '0')}:${((value ~/ 60) % 60).toString().padLeft(2, '0')}:${(value % 60).toString().padLeft(2, '0')}';
}

/// Complete seconds are credited once per session, when that accumulated second
/// finishes. Raw milliseconds/segments are retained unchanged on disk. This
/// avoids carrying fractions from different sessions into an extra second.
List<FocusDay> focusDays(Iterable<Map<String, dynamic>> records) {
  final days = <DateTime, FocusDay>{};
  final seen = <String>{};
  for (final record in records) {
    final id = record['id'];
    if (id is String && !seen.add(id)) continue;
    final elapsed = record['elapsedMs'];
    if (elapsed is! int || elapsed < 0) continue;
    var consumed = 0;
    final credits = <DateTime, int>{};
    final segments = record['segments'];
    if (segments is List) {
      for (final segment in segments) {
        if (segment is! Map || segment['durationMs'] is! int) continue;
        final parsedStart = DateTime.tryParse('${segment['start']}')?.toLocal();
        var remaining = math.min(
          segment['durationMs'] as int,
          elapsed - consumed,
        );
        if (parsedStart == null || remaining <= 0) continue;
        var start = parsedStart;
        while (remaining > 0) {
          final date = DateTime(start.year, start.month, start.day);
          final midnight = DateTime(start.year, start.month, start.day + 1);
          final portion = math.min(
            remaining,
            midnight.difference(start).inMilliseconds,
          );
          if (portion <= 0) break;
          final seconds = (consumed + portion) ~/ 1000 - consumed ~/ 1000;
          credits[date] = (credits[date] ?? 0) + seconds;
          consumed += portion;
          remaining -= portion;
          start = start.add(Duration(milliseconds: portion));
        }
      }
    }
    final end = DateTime.tryParse('${record['endedAt'] ?? record['createdAt']}')
        ?.toLocal();
    final legacy = consumed < elapsed;
    // Old files without segments have no reliable pause/midnight chronology.
    // Retain their measured total, assign the unplaced seconds to the end date,
    // and expose that provenance instead of inventing an interval.
    if (end != null && (legacy || credits.isEmpty)) {
      final date = DateTime(end.year, end.month, end.day);
      credits[date] = (credits[date] ?? 0) + elapsed ~/ 1000 - consumed ~/ 1000;
    }
    for (final entry in credits.entries) {
      final day = days.putIfAbsent(entry.key, () => FocusDay(entry.key));
      day.entries.add(FocusDayEntry(record, entry.value, legacy: legacy));
    }
  }
  return days.values.toList()..sort((a, b) => b.date.compareTo(a.date));
}
