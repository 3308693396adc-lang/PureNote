import '../util/hash.dart';
import '../vault/vault_changes.dart';
import '../vault/vault_fs.dart';
import 'calendar_event.dart';

class CalendarSnapshot {
  const CalendarSnapshot(this.events, this.issues);
  final List<CalendarEvent> events;
  final List<String> issues;
  List<CalendarEvent> on(CalendarDay day) {
    final result = events.where((e) => e.occursOn(day)).toList();
    result.sort((a, b) {
      final time = (a.allDay ? -1 : a.startMinute!).compareTo(
        b.allDay ? -1 : b.startMinute!,
      );
      if (time != 0) return time;
      final title = a.title.compareTo(b.title);
      return title == 0 ? a.id.compareTo(b.id) : title;
    });
    return result;
  }
}

class _CalendarQueue {
  Future<void> tail = Future.value();
}

class CalendarStore {
  CalendarStore(this.fs);
  final VaultFs fs;
  static const directory = '.recording/calendar/events';
  static final _queues = Expando<_CalendarQueue>();
  static String path(String id) {
    if (!CalendarEvent.idPattern.hasMatch(id)) {
      throw const FormatException("Invalid event ID");
    }
    return '$directory/$id.json';
  }

  static bool isEventPath(String name) =>
      name.toLowerCase().startsWith('$directory/') &&
      name.split('/').length == 4 &&
      name.toLowerCase().endsWith('.json');
  static CalendarEvent decodeFile(String name, String text) {
    final event = CalendarEvent.decode(text, revision: sha256Text(text));
    if (name != path(event.id)) {
      throw const FormatException("Event file name and ID do not match");
    }
    return event;
  }

  Future<T> _serial<T>(Future<T> Function() action) {
    final queue = _queues[fs] ??= _CalendarQueue();
    final next = queue.tail.then((_) => action());
    queue.tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<CalendarSnapshot> load() async {
    if (!await fs.exists(directory)) return const CalendarSnapshot([], []);
    final nodes = (await fs.list(directory))
        .where(
          (n) =>
              !n.isDirectory &&
              !n.name.startsWith('.') &&
              !n.name.endsWith('.tmp') &&
              !n.name.endsWith('.bak') &&
              !n.name.endsWith('.lock'),
        )
        .toList();
    final events = <CalendarEvent>[];
    final issues = <String>[];
    // Bound concurrent SAF reads, without serially blocking on every event.
    for (var offset = 0; offset < nodes.length; offset += 8) {
      await Future.wait(
        nodes.skip(offset).take(8).map((node) async {
          final relative = '$directory/${node.name}';
          try {
            events.add(decodeFile(relative, await fs.readString(relative)));
          } catch (_) {
            issues.add("Unable to read ${node.name}. Original is retained.");
          }
        }),
      );
    }
    return CalendarSnapshot(
      List.unmodifiable(events),
      List.unmodifiable(issues),
    );
  }

  Future<CalendarEvent> save(CalendarEvent event) => _serial(() async {
    event.validate();
    final relative = path(event.id);
    await _checkRevision(event, relative);
    final saved = event.copyWith(
      updated: DateTime.now().toUtc().toIso8601String(),
    );
    final text = saved.encode();
    await fs.writeStringAtomic(relative, text);
    VaultChanges.bump(fs);
    return decodeFile(relative, text);
  });
  Future<void> delete(CalendarEvent event) => _serial(() async {
    final relative = path(event.id);
    await _checkRevision(event, relative);
    await fs.delete(relative);
    VaultChanges.bump(fs);
  });
  Future<void> _checkRevision(CalendarEvent event, String relative) async {
    final exists = await fs.exists(relative);
    if (!exists && event.revision == null) return;
    if (exists) {
      final text = await fs.readString(relative);
      decodeFile(
        relative,
        text,
      ); // Protect future/corrupt data even during delete.
      if (event.revision != null && sha256Text(text) == event.revision) return;
    }
    throw StateError("Event was changed elsewhere. Reopen it before editing.");
  }
}
