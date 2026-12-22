import 'dart:convert';

import '../calendar/calendar_event.dart';
import '../focus/focus_controller.dart';
import '../markdown/html_codec.dart';
import '../markdown/markdown_codec.dart';
import '../state/library_controller.dart';
import '../util/ids.dart';
import '../vault/vault_fs.dart';
import '../vault/vault_repository.dart';
import 'phone_agent_bridge.dart';
import 'sse.dart';

/// Kinds of actions that must be approved by the user in the chat before
/// the executor touches the phone or rewrites/deletes existing data.
enum AgentConfirmKind {
  sms,
  call,
  noteReplace,
  noteTrash,
  calendarUpdate,
  calendarDelete,
}

class AgentConfirmRequest {
  const AgentConfirmRequest({
    required this.kind,
    required this.title,
    this.lines = const [],
    this.editableText,
    this.candidates = const [],
    this.recipientQuery = '',
  });

  final AgentConfirmKind kind;
  final String title;
  final List<String> lines;

  /// SMS body: the user may edit it inside the confirmation card.
  final String? editableText;

  /// Phone numbers resolved locally from contacts. They never leave the
  /// device: the AI model only learns the name the user already typed.
  final List<ContactMatch> candidates;
  final String recipientQuery;
}

class AgentConfirmDecision {
  const AgentConfirmDecision({
    required this.approved,
    this.text,
    this.phone,
    this.contactName,
  });

  const AgentConfirmDecision.rejected()
    : approved = false,
      text = null,
      phone = null,
      contactName = null;

  final bool approved;
  final String? text;
  final String? phone;
  final String? contactName;
}

typedef AgentConfirm =
    Future<AgentConfirmDecision> Function(AgentConfirmRequest request);

class AgentToolResult {
  const AgentToolResult({
    required this.toolContent,
    required this.status,
    required this.title,
    this.detail = '',
    this.tool = '',
  });

  /// JSON returned to the model as the `tool` message.
  final String toolContent;

  /// done | cancelled | error | info
  final String status;
  final String title;
  final String detail;
  final String tool;

  Map<String, dynamic> toCard() => {
    'tool': tool,
    'status': status,
    'title': title,
    if (detail.isNotEmpty) 'detail': detail,
  };

  AgentToolResult withTool(String name) => AgentToolResult(
    toolContent: toolContent,
    status: status,
    title: title,
    detail: detail,
    tool: name,
  );
}

class AgentToolException implements Exception {
  const AgentToolException(this.message);
  final String message;
  @override
  String toString() => message;
}

const _weekdayNames = ['一', '二', '三', '四', '五', '六', '日'];
const maxAgentToolRounds = 6;

Map<String, dynamic> _fn(
  String name,
  String description,
  Map<String, dynamic> properties, [
  List<String> required = const [],
]) => {
  'type': 'function',
  'function': {
    'name': name,
    'description': description,
    'parameters': {
      'type': 'object',
      'properties': properties,
      if (required.isNotEmpty) 'required': required,
    },
  },
};

const _str = {'type': 'string'};
Map<String, dynamic> _s(String d) => {'type': 'string', 'description': d};
Map<String, dynamic> _i(String d) => {'type': 'integer', 'description': d};
Map<String, dynamic> _b(String d) => {'type': 'boolean', 'description': d};

/// Tool schemas offered to the model. Phone tools are only offered when the
/// native Android bridge is available.
List<Map<String, dynamic>> agentToolDefinitions({required bool phone}) => [
  _fn(
    'calendar_list_events',
    '查询 PureNote 日历中某个日期区间的日程（含重复日程的每次发生）。',
    {
      'start_date': _s('开始日期 YYYY-MM-DD，默认今天'),
      'end_date': _s('结束日期 YYYY-MM-DD，默认与开始日期相同，最多 62 天'),
    },
  ),
  _fn(
    'calendar_create_event',
    '在 PureNote 日历新建日程。可选同步写入手机系统日历以获得系统提醒。',
    {
      'title': _s('日程标题，最多 200 字'),
      'date': _s('日期 YYYY-MM-DD（按用户当地日期）'),
      'all_day': _b('是否全天，默认 false'),
      'start_time': _s('开始时间 HH:mm，非全天时必填'),
      'end_time': _s('结束时间 HH:mm，默认开始后 1 小时，须同一天'),
      'note': _s('备注'),
      'repeat': {
        'type': 'string',
        'enum': ['none', 'daily', 'weekly'],
        'description': '重复规则',
      },
      'sync_system_calendar': _b('同时写入手机系统日历提醒（仅 Android）'),
      'reminder_minutes': _i('系统日历提前提醒分钟数，默认 15'),
    },
    ['title', 'date'],
  ),
  _fn(
    'calendar_update_event',
    '修改已有日程（需要用户在聊天中确认）。先用 calendar_list_events 获得 event_id。',
    {
      'event_id': _str,
      'title': _str,
      'date': _s('YYYY-MM-DD'),
      'all_day': {'type': 'boolean'},
      'start_time': _s('HH:mm'),
      'end_time': _s('HH:mm'),
      'note': _str,
      'repeat': {
        'type': 'string',
        'enum': ['none', 'daily', 'weekly'],
      },
    },
    ['event_id'],
  ),
  _fn(
    'calendar_delete_event',
    '删除日程（需要用户确认）。重复日程默认只删除 date 这一天，entire_series=true 删除整个系列。',
    {
      'event_id': _str,
      'date': _s('YYYY-MM-DD，重复日程要删除的那一天'),
      'entire_series': {'type': 'boolean'},
    },
    ['event_id'],
  ),
  _fn(
    'calendar_set_completed',
    '把某天的日程标记为完成或未完成。',
    {
      'event_id': _str,
      'date': _s('YYYY-MM-DD，默认今天'),
      'completed': {'type': 'boolean'},
    },
    ['event_id', 'completed'],
  ),
  _fn(
    'notes_list_books',
    '列出 PureNote 记录库中的所有小册子（Book）路径。',
    {},
  ),
  _fn(
    'notes_search',
    '按关键词搜索记录（标题与正文），返回路径、标题和简短预览。',
    {
      'query': _s('关键词，留空返回最近记录'),
      'limit': _i('最多返回条数，默认 10，最多 30'),
    },
  ),
  _fn(
    'notes_read',
    '读取一篇 Markdown 记录的正文（过长会截断）。',
    {'path': _s('notes_search 返回的路径')},
    ['path'],
  ),
  _fn(
    'notes_create',
    '新建一篇记录，可指定小册子（不存在时自动创建）和 Markdown 正文。',
    {
      'title': _str,
      'book': _s('小册子路径，留空放在根目录'),
      'content_markdown': _s('Markdown 正文'),
    },
    ['title'],
  ),
  _fn(
    'notes_append',
    '在已有记录末尾追加 Markdown 内容（不改动原有正文）。',
    {'path': _str, 'content_markdown': _str},
    ['path', 'content_markdown'],
  ),
  _fn(
    'notes_replace_content',
    '用新 Markdown 替换记录的全部正文（需要用户确认）。',
    {'path': _str, 'content_markdown': _str, 'title': _s('可选的新标题')},
    ['path', 'content_markdown'],
  ),
  _fn(
    'notes_trash',
    '把记录移入记录库回收站，可恢复（需要用户确认）。',
    {'path': _str},
    ['path'],
  ),
  _fn(
    'books_create',
    '新建小册子（Book）。',
    {'name': _str, 'parent': _s('父级小册子路径，留空为根目录')},
    ['name'],
  ),
  _fn(
    'focus_status',
    '查询 PureNote 专注计时的当前状态和今日累计。',
    {},
  ),
  _fn(
    'focus_start',
    '开始专注计时。给出 minutes 为倒计时，否则为正计时。',
    {'minutes': _i('倒计时分钟数，1-1440'), 'activity': _s('专注内容')},
  ),
  _fn(
    'focus_finish',
    '结束当前专注计时并保存记录。',
    {},
  ),
  if (phone) ...[
    _fn(
      'phone_set_alarm',
      '在手机系统时钟设置闹钟（会真实响铃）。',
      {
        'time': _s('HH:mm，24 小时制'),
        'label': _s('闹钟标签'),
        'weekdays': {
          'type': 'array',
          'items': {'type': 'integer'},
          'description': '重复的星期，1=周一 … 7=周日；留空为单次',
        },
      },
      ['time'],
    ),
    _fn(
      'phone_set_timer',
      '在手机系统时钟启动倒计时提醒。',
      {'minutes': _i('分钟'), 'seconds': _i('秒，可与分钟相加'), 'label': _str},
    ),
    _fn(
      'phone_send_sms',
      '给联系人或号码发送短信。App 会在本机通讯录中匹配号码，并在聊天中显示确认卡片，用户确认后才发送。'
          '不要向用户索要号码，直接传联系人姓名。',
      {
        'recipient': _s('联系人姓名或手机号'),
        'message': _s('短信正文'),
      },
      ['recipient', 'message'],
    ),
    _fn(
      'phone_call',
      '拨打电话。App 会在本机通讯录中匹配号码，并在聊天中显示确认卡片，用户确认后才拨出。',
      {'recipient': _s('联系人姓名或电话号码')},
      ['recipient'],
    ),
  ],
];

String agentSystemPrompt(DateTime now, {required bool phone}) {
  final local = now.toLocal();
  final offset = local.timeZoneOffset;
  final sign = offset.isNegative ? '-' : '+';
  final hh = offset.inHours.abs().toString().padLeft(2, '0');
  final mm = (offset.inMinutes.abs() % 60).toString().padLeft(2, '0');
  final date = CalendarDay.fromLocal(local);
  final time =
      '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  return '\n\n【可执行操作】你可以调用工具真正操作 PureNote'
      '${phone ? '和这台手机' : ''}。现在是 $date 星期${_weekdayNames[local.weekday - 1]} $time（UTC$sign$hh:$mm）。'
      '“明天”“下周三”等相对日期请据此换算为 YYYY-MM-DD。\n'
      '规则：1. 用户要求设日程、记笔记、计时'
      '${phone ? '、定闹钟、发短信、打电话' : ''}时直接调用对应工具，不要只给文字建议。'
      '2. 只有工具返回 ok=true 才能说已完成；返回 cancelled 表示用户取消，error 时如实说明原因。'
      '3. 修改、删除已有内容和发短信、打电话由 App 弹出确认卡片，你只需调用工具，不要再追问“确定吗”。'
      '4. 信息缺失且无法合理推断时（如没有时间）再简短追问；日程默认 1 小时。'
      '5. 执行后用一两句话说明结果。'
      '${phone ? '6. 发短信/打电话直接传联系人姓名，号码在本机匹配，不会提供给你。' : ''}';
}

/// Executes model tool calls against the existing stores. All writes reuse
/// the vault's own APIs so formats, conflicts and history stay unchanged.
class AgentToolExecutor {
  AgentToolExecutor({
    required this.library,
    required this.focus,
    required this.phone,
    required this.confirm,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final LibraryController library;
  final FocusController Function() focus;
  final PhoneAgentBridge phone;
  final AgentConfirm confirm;
  final DateTime Function() _now;

  VaultRepository get _repo => library.repo;

  Future<AgentToolResult> run(AiToolCall call) async {
    Map<String, dynamic> args;
    try {
      final decoded = call.arguments.trim().isEmpty
          ? const <String, dynamic>{}
          : jsonDecode(call.arguments);
      if (decoded is! Map) throw const FormatException();
      args = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return _error('参数格式不正确', '无法解析工具参数').withTool(call.name);
    }
    try {
      final result = await _dispatch(call.name, args);
      return result.withTool(call.name);
    } on AgentToolException catch (e) {
      return _error(e.message, e.message).withTool(call.name);
    } on FormatException catch (e) {
      return _error('参数无效：${e.message}', e.message).withTool(call.name);
    } on SaveConflict {
      return _error(
        '记录刚被其他地方修改，未覆盖',
        'Note changed elsewhere; nothing was overwritten',
      ).withTool(call.name);
    } catch (e) {
      final text = '$e'
          .replaceFirst('Bad state: ', '')
          .replaceFirst('StateError: ', '');
      return _error('操作未完成：$text', text).withTool(call.name);
    }
  }

  Future<AgentToolResult> _dispatch(String name, Map<String, dynamic> a) {
    switch (name) {
      case 'calendar_list_events':
        return _calendarList(a);
      case 'calendar_create_event':
        return _calendarCreate(a);
      case 'calendar_update_event':
        return _calendarUpdate(a);
      case 'calendar_delete_event':
        return _calendarDelete(a);
      case 'calendar_set_completed':
        return _calendarCompleted(a);
      case 'notes_list_books':
        return _listBooks();
      case 'notes_search':
        return _notesSearch(a);
      case 'notes_read':
        return _notesRead(a);
      case 'notes_create':
        return _notesCreate(a);
      case 'notes_append':
        return _notesAppend(a);
      case 'notes_replace_content':
        return _notesReplace(a);
      case 'notes_trash':
        return _notesTrash(a);
      case 'books_create':
        return _booksCreate(a);
      case 'focus_status':
        return _focusStatus();
      case 'focus_start':
        return _focusStart(a);
      case 'focus_finish':
        return _focusFinish();
      case 'phone_set_alarm':
        return _phoneAlarm(a);
      case 'phone_set_timer':
        return _phoneTimer(a);
      case 'phone_send_sms':
        return _phoneSms(a);
      case 'phone_call':
        return _phoneCall(a);
    }
    throw AgentToolException('未知操作：$name');
  }

  // ---------------------------------------------------------------- helpers

  static AgentToolResult _ok(
    String title,
    Map<String, dynamic> data, {
    String detail = '',
    String status = 'done',
  }) => AgentToolResult(
    toolContent: jsonEncode({'ok': true, ...data}),
    status: status,
    title: title,
    detail: detail,
  );

  static AgentToolResult _error(String title, String reason) =>
      AgentToolResult(
        toolContent: jsonEncode({'ok': false, 'error': reason}),
        status: 'error',
        title: title,
      );

  static AgentToolResult _cancelled(String title) => AgentToolResult(
    toolContent: jsonEncode({
      'ok': false,
      'cancelled': true,
      'error': 'User cancelled this action in the confirmation card',
    }),
    status: 'cancelled',
    title: title,
  );

  static String _text(Map<String, dynamic> a, String key) {
    final v = a[key];
    return v == null ? '' : '$v'.trim();
  }

  static bool? _bool(Map<String, dynamic> a, String key) {
    final v = a[key];
    if (v is bool) return v;
    if (v is String) {
      if (v == 'true') return true;
      if (v == 'false') return false;
    }
    return null;
  }

  static int? _int(Map<String, dynamic> a, String key) {
    final v = a[key];
    if (v is int) return v;
    if (v is num && v.isFinite) return v.round();
    if (v is String) return int.tryParse(v.trim());
    return null;
  }

  static String _clip(String text, int max) =>
      text.length <= max ? text : '${text.substring(0, max)}…（已截断）';

  CalendarDay get _today => CalendarDay.fromLocal(_now());

  CalendarDay _day(Map<String, dynamic> a, String key, {CalendarDay? fallback}) {
    final raw = _text(a, key);
    if (raw.isEmpty) {
      if (fallback != null) return fallback;
      throw FormatException('缺少日期 $key');
    }
    return CalendarDay.parse(raw);
  }

  static int? parseMinute(String raw) {
    final m = RegExp(r'^(\d{1,2})[:：](\d{2})$').firstMatch(raw.trim());
    if (m == null) return null;
    final h = int.parse(m[1]!), min = int.parse(m[2]!);
    if (h > 23 || min > 59) return null;
    return h * 60 + min;
  }

  static CalendarRepeat _repeat(String raw) => switch (raw) {
    'daily' => CalendarRepeat.daily,
    'weekly' => CalendarRepeat.weekly,
    _ => CalendarRepeat.none,
  };

  static String _eventLine(CalendarEvent e, [CalendarDay? day]) {
    final repeat = switch (e.repeat) {
      CalendarRepeat.daily => ' · 每天',
      CalendarRepeat.weekly => ' · 每周',
      CalendarRepeat.none => '',
    };
    final time = e.allDay
        ? '全天'
        : '${CalendarEvent.formatMinute(e.startMinute!)}–${CalendarEvent.formatMinute(e.endMinute!)}';
    return '${day ?? e.date} $time ${e.title}$repeat';
  }

  static Map<String, dynamic> _eventJson(CalendarEvent e, [CalendarDay? day]) =>
      {
        'event_id': e.id,
        'title': e.title,
        'date': '${day ?? e.date}',
        if (day != null && day != e.date) 'series_start': '${e.date}',
        'all_day': e.allDay,
        if (!e.allDay) 'start_time': CalendarEvent.formatMinute(e.startMinute!),
        if (!e.allDay) 'end_time': CalendarEvent.formatMinute(e.endMinute!),
        'repeat': e.repeat.name,
        if (e.note.isNotEmpty) 'note': _clip(e.note, 300),
        if (day != null) 'completed': e.completedOn(day),
      };

  Future<CalendarEvent> _event(String id) async {
    if (!CalendarEvent.idPattern.hasMatch(id)) {
      throw const AgentToolException('日程 ID 无效，请先查询日程');
    }
    await library.calendar.refresh();
    final found = library.calendar.snapshot.events.where((e) => e.id == id);
    if (found.isEmpty) throw const AgentToolException('找不到这个日程');
    return found.first;
  }

  // --------------------------------------------------------------- calendar

  Future<AgentToolResult> _calendarList(Map<String, dynamic> a) async {
    final start = _day(a, 'start_date', fallback: _today);
    final end = _day(a, 'end_date', fallback: start);
    if (end.compareTo(start) < 0) {
      throw const AgentToolException('结束日期早于开始日期');
    }
    await library.calendar.refresh();
    final items = <Map<String, dynamic>>[];
    final lines = <String>[];
    var day = start;
    for (var i = 0; i <= 62 && day.compareTo(end) <= 0; i++) {
      for (final e in library.calendar.on(day)) {
        items.add(_eventJson(e, day));
        lines.add(_eventLine(e, day));
      }
      day = day.addDays(1);
    }
    return _ok(
      '查询日程 $start${end == start ? '' : ' ~ $end'} · ${items.length} 项',
      {'events': items},
      detail: lines.take(8).join('\n'),
      status: 'info',
    );
  }

  Future<AgentToolResult> _calendarCreate(Map<String, dynamic> a) async {
    final title = _text(a, 'title');
    if (title.isEmpty) throw const AgentToolException('日程标题不能为空');
    final date = _day(a, 'date');
    final allDay = _bool(a, 'all_day') ?? false;
    int? start, end;
    if (!allDay) {
      start = parseMinute(_text(a, 'start_time'));
      if (start == null) {
        throw const AgentToolException('缺少开始时间（HH:mm），或设为全天');
      }
      end = parseMinute(_text(a, 'end_time')) ?? (start + 60).clamp(0, 1439);
      if (end <= start) {
        if (start >= 1439) throw const AgentToolException('开始时间太晚，无法在当天结束');
        end = (start + 60).clamp(start + 1, 1439);
      }
    }
    final event = CalendarEvent(
      id: newId(),
      title: title.length > 200 ? title.substring(0, 200) : title,
      date: date,
      allDay: allDay,
      startMinute: start,
      endMinute: end,
      note: _text(a, 'note'),
      repeat: _repeat(_text(a, 'repeat')),
    );
    event.validate();
    await library.calendar.save(event);
    var detail = _eventLine(event);
    final data = <String, dynamic>{'event': _eventJson(event)};
    if (_bool(a, 'sync_system_calendar') == true) {
      final outcome = await phone.insertSystemCalendar(
        title: event.title,
        year: date.year,
        month: date.month,
        day: date.day,
        allDay: allDay,
        startMinute: start ?? 0,
        endMinute: end ?? 1,
        description: event.note,
        reminderMinutes: (_int(a, 'reminder_minutes') ?? 15).clamp(0, 10080),
        rrule: switch (event.repeat) {
          CalendarRepeat.daily => 'FREQ=DAILY',
          CalendarRepeat.weekly => 'FREQ=WEEKLY',
          CalendarRepeat.none => '',
        },
      );
      data['system_calendar'] = {
        'ok': outcome.ok,
        'mode': outcome.mode,
        'message': outcome.message,
      };
      detail = '$detail\n${outcome.message}';
    }
    return _ok('已添加日程', data, detail: detail);
  }

  Future<AgentToolResult> _calendarUpdate(Map<String, dynamic> a) async {
    final current = await _event(_text(a, 'event_id'));
    final allDay = _bool(a, 'all_day') ?? current.allDay;
    var start = current.startMinute, end = current.endMinute;
    if (_text(a, 'start_time').isNotEmpty) {
      start = parseMinute(_text(a, 'start_time'));
      if (start == null) throw const FormatException('开始时间格式应为 HH:mm');
    }
    if (_text(a, 'end_time').isNotEmpty) {
      end = parseMinute(_text(a, 'end_time'));
      if (end == null) throw const FormatException('结束时间格式应为 HH:mm');
    } else if (start != current.startMinute && start != null) {
      final length = (current.endMinute != null && current.startMinute != null)
          ? current.endMinute! - current.startMinute!
          : 60;
      end = (start + length).clamp(start + 1, 1439);
    }
    if (!allDay && (start == null || end == null)) {
      start ??= 540;
      end ??= (start + 60).clamp(start + 1, 1439);
    }
    final next = current.copyWith(
      title: _text(a, 'title').isEmpty ? null : _text(a, 'title'),
      date: _text(a, 'date').isEmpty ? null : _day(a, 'date'),
      allDay: allDay,
      startMinute: start,
      endMinute: end,
      note: a.containsKey('note') ? _text(a, 'note') : null,
      repeat: _text(a, 'repeat').isEmpty ? null : _repeat(_text(a, 'repeat')),
    );
    next.validate();
    final decision = await confirm(
      AgentConfirmRequest(
        kind: AgentConfirmKind.calendarUpdate,
        title: '修改日程',
        lines: ['原：${_eventLine(current)}', '改为：${_eventLine(next)}'],
      ),
    );
    if (!decision.approved) return _cancelled('已取消修改日程');
    await library.calendar.save(next);
    return _ok(
      '已修改日程',
      {'event': _eventJson(next)},
      detail: _eventLine(next),
    );
  }

  Future<AgentToolResult> _calendarDelete(Map<String, dynamic> a) async {
    final current = await _event(_text(a, 'event_id'));
    final series =
        current.repeat == CalendarRepeat.none ||
        (_bool(a, 'entire_series') ?? false);
    final day = _day(a, 'date', fallback: current.date);
    final decision = await confirm(
      AgentConfirmRequest(
        kind: AgentConfirmKind.calendarDelete,
        title: series ? '删除日程' : '删除这一天的重复日程',
        lines: [
          _eventLine(current, series ? null : day),
          if (!series) '只删除 $day，其他日期保留',
        ],
      ),
    );
    if (!decision.approved) return _cancelled('已取消删除日程');
    await library.calendar.delete(current, day, entireSeries: series);
    return _ok(
      series ? '已删除日程' : '已删除 $day 的这次日程',
      {'deleted': current.id, 'entire_series': series},
      detail: current.title,
    );
  }

  Future<AgentToolResult> _calendarCompleted(Map<String, dynamic> a) async {
    final current = await _event(_text(a, 'event_id'));
    final day = _day(a, 'date', fallback: _today);
    if (!current.occursOn(day)) {
      throw AgentToolException('这个日程在 $day 没有安排');
    }
    final done = _bool(a, 'completed') ?? true;
    await library.calendar.setCompleted(current, day, done);
    return _ok(
      done ? '已标记完成' : '已标记未完成',
      {'event_id': current.id, 'date': '$day', 'completed': done},
      detail: _eventLine(current, day),
    );
  }

  // ------------------------------------------------------------------ notes

  static String _safeRelative(String raw, String error) {
    try {
      var path = normalizeVaultRelative(raw.trim());
      while (path.endsWith('/')) {
        path = path.substring(0, path.length - 1);
      }
      if (path.split('/').any((part) => part.startsWith('.'))) {
        throw AgentToolException(error);
      }
      return path;
    } on ArgumentError {
      throw AgentToolException(error);
    }
  }

  Future<String> _notePath(String raw) async {
    final path = _safeRelative(raw, '记录路径无效');
    if (path.isEmpty) throw const AgentToolException('记录路径无效');
    if (!path.toLowerCase().endsWith('.md')) {
      throw const AgentToolException('只能操作 Markdown 记录');
    }
    if (!await _repo.fs.exists(path)) {
      throw const AgentToolException('找不到这篇记录，请先搜索');
    }
    return path;
  }

  Future<AgentToolResult> _listBooks() async {
    await _repo.init();
    final books = await _repo.allNotebooks();
    return _ok(
      '查看小册子 · ${books.length} 个',
      {
        'books': [
          for (final b in books.take(200)) {'path': b.name, 'notes': b.count},
        ],
      },
      detail: books.take(8).map((b) => b.name).join('、'),
      status: 'info',
    );
  }

  Future<AgentToolResult> _notesSearch(Map<String, dynamic> a) async {
    await _repo.init();
    final query = _text(a, 'query');
    final limit = (_int(a, 'limit') ?? 10).clamp(1, 30);
    final hits = (await _repo.search(query))
        .where((e) => e.kind == EntryKind.markdown || e.kind == EntryKind.text)
        .take(limit)
        .toList();
    return _ok(
      query.isEmpty ? '查看最近记录 · ${hits.length} 篇' : '搜索“$query” · ${hits.length} 篇',
      {
        'notes': [
          for (final e in hits)
            {
              'path': e.relativePath,
              'title': e.title,
              'book': e.notebook,
              'modified': e.modified.toIso8601String(),
              if (e.preview.isNotEmpty) 'preview': _clip(e.preview, 80),
            },
        ],
      },
      detail: hits.take(8).map((e) => e.title).join('、'),
      status: 'info',
    );
  }

  Future<AgentToolResult> _notesRead(Map<String, dynamic> a) async {
    final path = await _notePath(_text(a, 'path'));
    final note = await _repo.readNote(path);
    return _ok(
      '读取记录「${note.title}」',
      {
        'path': path,
        'title': note.title,
        'content': _clip(note.markdown, 6000),
      },
      status: 'info',
    );
  }

  Future<String> _ensureBook(String raw) async {
    final book = _safeRelative(raw, '小册子路径无效');
    if (book.isEmpty) return '';
    if (await _repo.fs.exists(book)) return book;
    // Create missing levels one by one using the repository's own API.
    var current = '';
    for (final part in book.split('/')) {
      final next = current.isEmpty ? part : '$current/$part';
      if (!await _repo.fs.exists(next)) {
        current = (await _repo.createNotebook(part, parent: current)).name;
      } else {
        current = next;
      }
    }
    return current;
  }

  Future<AgentToolResult> _notesCreate(Map<String, dynamic> a) async {
    await _repo.init();
    final title = _text(a, 'title');
    if (title.isEmpty) throw const AgentToolException('标题不能为空');
    final book = await _ensureBook(_text(a, 'book'));
    final entry = await _repo.createNote(book, title: title);
    var path = entry.relativePath;
    final body = _text(a, 'content_markdown');
    if (body.isNotEmpty) {
      final saved = await _repo.saveNote(
        relativePath: path,
        expectedHash: (await _repo.readNote(path)).hash,
        title: title,
        html: blocksToHtml(parseMarkdown(body).blocks),
        starred: false,
      );
      path = saved.relativePath;
    }
    await library.refresh();
    return _ok(
      '已新建记录「$title」',
      {'path': path, 'book': book},
      detail: book.isEmpty ? '位置：根目录' : '位置：$book',
    );
  }

  Future<AgentToolResult> _notesAppend(Map<String, dynamic> a) async {
    final path = await _notePath(_text(a, 'path'));
    final addition = _text(a, 'content_markdown');
    if (addition.isEmpty) throw const AgentToolException('追加内容为空');
    final note = await _repo.readNote(path);
    if (note.protected) {
      throw const AgentToolException('这篇记录含有无法安全改写的格式，请手动编辑');
    }
    final merged = '${note.markdown.trimRight()}\n\n$addition';
    final saved = await _repo.saveNote(
      relativePath: path,
      expectedHash: note.hash,
      title: note.title,
      html: blocksToHtml(parseMarkdown(merged).blocks),
      starred: note.starred,
    );
    await library.refresh();
    return _ok(
      '已追加到「${note.title}」',
      {'path': saved.relativePath},
      detail: _clip(addition, 120),
    );
  }

  Future<AgentToolResult> _notesReplace(Map<String, dynamic> a) async {
    final path = await _notePath(_text(a, 'path'));
    final body = _text(a, 'content_markdown');
    final note = await _repo.readNote(path);
    if (note.protected) {
      throw const AgentToolException('这篇记录含有无法安全改写的格式，请手动编辑');
    }
    final title = _text(a, 'title').isEmpty ? note.title : _text(a, 'title');
    final decision = await confirm(
      AgentConfirmRequest(
        kind: AgentConfirmKind.noteReplace,
        title: '改写记录「${note.title}」',
        lines: [
          if (title != note.title) '新标题：$title',
          '原正文 ${note.markdown.length} 字 → 新正文 ${body.length} 字',
          _clip(body, 300),
        ],
      ),
    );
    if (!decision.approved) return _cancelled('已取消改写记录');
    final saved = await _repo.saveNote(
      relativePath: path,
      expectedHash: note.hash,
      title: title,
      html: blocksToHtml(parseMarkdown(body).blocks),
      starred: note.starred,
    );
    await library.refresh();
    return _ok('已改写记录「$title」', {'path': saved.relativePath});
  }

  Future<AgentToolResult> _notesTrash(Map<String, dynamic> a) async {
    final path = await _notePath(_text(a, 'path'));
    final note = await _repo.readNote(path);
    final decision = await confirm(
      AgentConfirmRequest(
        kind: AgentConfirmKind.noteTrash,
        title: '移入回收站',
        lines: ['「${note.title}」', '可在回收站恢复'],
      ),
    );
    if (!decision.approved) return _cancelled('已取消删除记录');
    await _repo.trashEntry(path);
    await library.refresh();
    return _ok('已移入回收站', {'path': path}, detail: note.title);
  }

  Future<AgentToolResult> _booksCreate(Map<String, dynamic> a) async {
    await _repo.init();
    final name = _text(a, 'name');
    if (name.isEmpty) throw const AgentToolException('小册子名称不能为空');
    final parent = await _ensureBook(_text(a, 'parent'));
    final created = await _repo.createNotebook(name, parent: parent);
    await library.refresh();
    return _ok('已新建小册子「${created.title}」', {'path': created.name});
  }

  // ------------------------------------------------------------------ focus

  Future<AgentToolResult> _focusStatus() async {
    final f = focus();
    final now = _now();
    final today = DateTime(now.year, now.month, now.day);
    final todayMs = focusMillisecondsBetween(
      f.records,
      today,
      today.add(const Duration(days: 1)),
    );
    final state = f.running ? 'running' : (f.paused ? 'paused' : 'idle');
    final target = f.active?['targetMs'] as int?;
    return _ok(
      '专注状态',
      {
        'state': state,
        'elapsed_minutes': f.elapsed.inMinutes,
        if (target != null && state != 'idle') 'target_minutes': target ~/ 60000,
        if (state != 'idle') 'activity': '${f.active?['activity'] ?? ''}',
        'today_finished_minutes': todayMs ~/ 60000,
      },
      detail: state == 'idle'
          ? '当前没有进行中的专注；今日已完成 ${todayMs ~/ 60000} 分钟'
          : '已专注 ${f.elapsed.inMinutes} 分钟',
      status: 'info',
    );
  }

  Future<AgentToolResult> _focusStart(Map<String, dynamic> a) async {
    final f = focus();
    if (f.running || f.paused) {
      throw const AgentToolException('已有进行中的专注计时，请先结束');
    }
    final minutes = _int(a, 'minutes');
    if (minutes != null && (minutes < 1 || minutes > 1440)) {
      throw const AgentToolException('倒计时需在 1-1440 分钟之间');
    }
    final activity = _text(a, 'activity');
    await f.start(
      target: minutes == null ? null : Duration(minutes: minutes),
      activity: activity,
    );
    return _ok(
      minutes == null ? '已开始正计时专注' : '已开始 $minutes 分钟专注',
      {'minutes': minutes, 'activity': activity},
      detail: activity,
    );
  }

  Future<AgentToolResult> _focusFinish() async {
    final f = focus();
    if (!f.running && !f.paused) {
      throw const AgentToolException('当前没有进行中的专注');
    }
    final minutes = f.elapsed.inMinutes;
    await f.finish();
    return _ok('已结束专注', {'minutes': minutes}, detail: '本次 $minutes 分钟');
  }

  // ------------------------------------------------------------------ phone

  Future<AgentToolResult> _phoneAlarm(Map<String, dynamic> a) async {
    final minute = parseMinute(_text(a, 'time'));
    if (minute == null) throw const FormatException('时间格式应为 HH:mm');
    final rawDays = a['weekdays'];
    final days = <int>[
      if (rawDays is List)
        for (final d in rawDays)
          if (d is num && d >= 1 && d <= 7) d.toInt(),
    ];
    final outcome = await phone.setSystemAlarm(
      hour: minute ~/ 60,
      minute: minute % 60,
      message: _text(a, 'label'),
      weekdays: days.toSet().toList()..sort(),
    );
    if (!outcome.ok) return _error(outcome.message, outcome.message);
    return _ok(
      outcome.message,
      {'mode': outcome.mode},
      detail: [
        if (_text(a, 'label').isNotEmpty) _text(a, 'label'),
        if (days.isNotEmpty) '每周${days.map((d) => _weekdayNames[d - 1]).join('、')}',
      ].join(' · '),
    );
  }

  Future<AgentToolResult> _phoneTimer(Map<String, dynamic> a) async {
    final seconds = (_int(a, 'minutes') ?? 0) * 60 + (_int(a, 'seconds') ?? 0);
    if (seconds <= 0 || seconds > 86400) {
      throw const AgentToolException('倒计时时长无效');
    }
    final outcome = await phone.setSystemTimer(
      seconds: seconds,
      message: _text(a, 'label'),
    );
    if (!outcome.ok) return _error(outcome.message, outcome.message);
    final mm = seconds ~/ 60, ss = seconds % 60;
    return _ok(
      outcome.message,
      {'seconds': seconds},
      detail: '${mm > 0 ? '$mm 分' : ''}${ss > 0 ? '$ss 秒' : ''}',
    );
  }

  static final _phonePattern = RegExp(r'^\+?[\d\s\-()]{3,20}$');

  Future<List<ContactMatch>> _resolve(String recipient) async {
    if (_phonePattern.hasMatch(recipient)) {
      return [
        ContactMatch(
          name: recipient,
          phone: recipient.replaceAll(RegExp(r'[\s\-()]'), ''),
        ),
      ];
    }
    final found = await phone.searchContacts(recipient, limit: 10);
    if (!found.granted) {
      throw const AgentToolException('未获得通讯录权限，请允许读取联系人，或直接告诉我手机号');
    }
    if (found.contacts.isEmpty) {
      throw AgentToolException('通讯录中没有找到“$recipient”');
    }
    final exact = found.contacts.where((c) => c.name == recipient).toList();
    return exact.isNotEmpty ? [...exact, ...found.contacts.where((c) => c.name != recipient)] : found.contacts;
  }

  Future<AgentToolResult> _phoneSms(Map<String, dynamic> a) async {
    if (!phone.isSupported) throw const AgentToolException('当前设备不支持发送短信');
    final recipient = _text(a, 'recipient');
    final message = _text(a, 'message');
    if (recipient.isEmpty || message.isEmpty) {
      throw const AgentToolException('缺少收件人或短信内容');
    }
    final candidates = await _resolve(recipient);
    final decision = await confirm(
      AgentConfirmRequest(
        kind: AgentConfirmKind.sms,
        title: '发送短信',
        editableText: message,
        candidates: candidates,
        recipientQuery: recipient,
      ),
    );
    if (!decision.approved || decision.phone == null) {
      return _cancelled('已取消发送短信');
    }
    final body = (decision.text ?? message).trim();
    if (body.isEmpty) return _cancelled('短信内容为空，未发送');
    final outcome = await phone.sendSms(phone: decision.phone!, message: body);
    final name = decision.contactName ?? recipient;
    if (!outcome.ok) return _error(outcome.message, outcome.message);
    return _ok(
      outcome.mode == 'direct' ? '短信已发给 $name' : '已打开短信，待你点发送',
      {'mode': outcome.mode, 'recipient': name, 'sent': outcome.mode == 'direct'},
      detail: '${outcome.message}\n${_clip(body, 120)}',
    );
  }

  Future<AgentToolResult> _phoneCall(Map<String, dynamic> a) async {
    if (!phone.isSupported) throw const AgentToolException('当前设备不支持拨打电话');
    final recipient = _text(a, 'recipient');
    if (recipient.isEmpty) throw const AgentToolException('缺少联系人');
    final candidates = await _resolve(recipient);
    final decision = await confirm(
      AgentConfirmRequest(
        kind: AgentConfirmKind.call,
        title: '拨打电话',
        candidates: candidates,
        recipientQuery: recipient,
      ),
    );
    if (!decision.approved || decision.phone == null) {
      return _cancelled('已取消拨打电话');
    }
    final outcome = await phone.makeCall(phone: decision.phone!);
    final name = decision.contactName ?? recipient;
    if (!outcome.ok) return _error(outcome.message, outcome.message);
    return _ok(
      outcome.mode == 'direct' ? '正在呼叫 $name' : '已打开拨号盘',
      {'mode': outcome.mode, 'recipient': name},
      detail: outcome.message,
    );
  }
}
