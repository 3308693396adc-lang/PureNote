import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:recording/ai/agent_tools.dart';
import 'package:recording/ai/deepseek_client.dart';
import 'package:recording/ai/phone_agent_bridge.dart';
import 'package:recording/ai/sse.dart';
import 'package:recording/calendar/calendar_event.dart';
import 'package:recording/calendar/calendar_store.dart';
import 'package:recording/focus/focus_controller.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('tool-call protocol', () {
    test('streamed tool_call deltas are merged across chunks', () {
      final acc = ToolCallAccumulator();
      for (final data in [
        '{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"calendar_create_event","arguments":"{\\"title\\":\\"开"}}]}}]}',
        '{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"会\\",\\"date\\":\\"2026-11-18\\"}"}}]}}]}',
        '{"choices":[{"delta":{"tool_calls":[{"index":1,"id":"call_b","function":{"name":"focus_status","arguments":""}}]}}]}',
        '{"choices":[{"delta":{},"finish_reason":"tool_calls"}]}',
      ]) {
        final delta = parseDelta(data);
        acc.addAll(delta.toolCalls);
        if (delta.finishReason != null) {
          expect(delta.finishReason, 'tool_calls');
        }
      }
      final calls = acc.build();
      expect(calls.length, 2);
      expect(calls.first.id, 'call_a');
      expect(calls.first.name, 'calendar_create_event');
      expect(jsonDecode(calls.first.arguments), {
        'title': '开会',
        'date': '2026-11-18',
      });
      expect(calls.last.arguments, '{}');
    });

    test('request body carries tools and tool/assistant messages', () {
      final body = buildChatBody(
        model: 'deepseek-flash',
        messages: [
          const AiMessage(
            role: 'assistant',
            content: '',
            toolCalls: [
              AiToolCall(id: 'c1', name: 'focus_status', arguments: '{}'),
            ],
          ).toJson(),
          const AiMessage(
            role: 'tool',
            content: '{"ok":true}',
            toolCallId: 'c1',
          ).toJson(),
        ],
        tools: agentToolDefinitions(phone: true),
      );
      expect(body['tool_choice'], 'auto');
      final names = [
        for (final t in body['tools'] as List) t['function']['name'],
      ];
      expect(names, containsAll(['phone_send_sms', 'calendar_create_event']));
      final messages = body['messages'] as List;
      expect(messages.first['tool_calls'][0]['function']['name'], 'focus_status');
      expect(messages.last, {
        'role': 'tool',
        'tool_call_id': 'c1',
        'content': '{"ok":true}',
      });
      final desktop = [
        for (final t in agentToolDefinitions(phone: false)) t['function']['name'],
      ];
      expect(desktop.any((n) => '$n'.startsWith('phone_')), isFalse);
      expect(buildChatBody(model: 'm', messages: const []).containsKey('tools'), isFalse);
    });

    test('old settings default to tools enabled and round-trip unknown keys', () {
      final old = AppSettings.fromJson({'aiModel': 'deepseek-flash', 'future': 7});
      expect(old.aiAgentTools, isTrue);
      old.aiAgentTools = false;
      final json = old.toJson();
      expect(json['aiAgentTools'], isFalse);
      expect(json['future'], 7);
      expect(AppSettings.fromJson(json).aiAgentTools, isFalse);
    });
  });

  group('AgentToolExecutor', () {
    late Directory root;
    late VaultRepository repo;
    late LibraryController library;
    late FocusController focus;
    late List<AgentConfirmRequest> asked;
    late AgentConfirmDecision Function(AgentConfirmRequest) answer;
    late List<MethodCall> nativeCalls;
    late AgentToolExecutor executor;
    final now = DateTime(2026, 11, 17, 9, 30);

    Future<AgentToolResult> run(String name, Map<String, dynamic> args) =>
        executor.run(
          AiToolCall(id: 'id-$name', name: name, arguments: jsonEncode(args)),
        );
    Map<String, dynamic> body(AgentToolResult r) =>
        jsonDecode(r.toolContent) as Map<String, dynamic>;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('recording-agent-');
      repo = VaultRepository(DirectoryVaultFs(root));
      library = LibraryController(repo);
      focus = FocusController(() => repo.fs, clock: () => now);
      await focus.initialize();
      asked = [];
      answer = (_) => const AgentConfirmDecision.rejected();
      nativeCalls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(PhoneAgentBridge.channel, (call) async {
            nativeCalls.add(call);
            switch (call.method) {
              case 'searchContacts':
                return {
                  'granted': true,
                  'contacts': [
                    {'name': '王小明', 'phone': '13800000001', 'type': '手机'},
                    {'name': '王小明', 'phone': '13900000002', 'type': '工作'},
                  ],
                };
              case 'sendSms':
                return {'mode': 'direct', 'sent': true};
              case 'makeCall':
                return {'mode': 'direct', 'called': true};
              case 'setSystemAlarm':
                return {'ok': true, 'skipUi': true};
              case 'setSystemTimer':
                return {'ok': true};
              case 'insertSystemCalendar':
                return {'mode': 'direct', 'inserted': true, 'eventId': 9};
            }
            return null;
          });
      executor = AgentToolExecutor(
        library: library,
        focus: () => focus,
        phone: PhoneAgentBridge(forceAndroidChannel: true),
        now: () => now,
        confirm: (request) async {
          asked.add(request);
          return answer(request);
        },
      );
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(PhoneAgentBridge.channel, null);
      focus.dispose();
      library.dispose();
      await root.delete(recursive: true);
    });

    test('calendar create is stored in the existing vault format and listed', () async {
      final created = await run('calendar_create_event', {
        'title': '组会',
        'date': '2026-11-18',
        'start_time': '14:00',
        'repeat': 'weekly',
        'sync_system_calendar': true,
        'reminder_minutes': 30,
      });
      expect(created.status, 'done');
      final id = body(created)['event']['event_id'] as String;
      final file = File('${root.path}/.recording/calendar/events/$id.json');
      final stored = CalendarEvent.decode(await file.readAsString());
      expect(stored.title, '组会');
      expect(stored.startMinute, 14 * 60);
      expect(stored.endMinute, 15 * 60);
      expect(stored.repeat, CalendarRepeat.weekly);
      final sync = nativeCalls.singleWhere((c) => c.method == 'insertSystemCalendar');
      expect(sync.arguments['rrule'], 'FREQ=WEEKLY');
      expect(sync.arguments['reminderMinutes'], 30);
      expect(body(created)['system_calendar']['ok'], isTrue);

      final listed = await run('calendar_list_events', {
        'start_date': '2026-11-18',
        'end_date': '2026-11-25',
      });
      final events = body(listed)['events'] as List;
      expect(events.length, 2, reason: 'weekly occurrences on 18th and 25th');
      expect(events.last['date'], '2026-11-25');

      final missingTime = await run('calendar_create_event', {
        'title': '无时间',
        'date': '2026-11-18',
      });
      expect(missingTime.status, 'error');
      expect(body(missingTime)['ok'], isFalse);
    });

    test('calendar update and delete require confirmation', () async {
      final created = await run('calendar_create_event', {
        'title': '复诊',
        'date': '2026-11-20',
        'all_day': true,
      });
      final id = body(created)['event']['event_id'] as String;

      final rejected = await run('calendar_update_event', {
        'event_id': id,
        'title': '改期复诊',
      });
      expect(rejected.status, 'cancelled');
      expect(asked.single.kind, AgentConfirmKind.calendarUpdate);
      final store = CalendarStore(repo.fs);
      expect((await store.load()).events.single.title, '复诊');

      answer = (_) => const AgentConfirmDecision(approved: true);
      final updated = await run('calendar_update_event', {
        'event_id': id,
        'title': '改期复诊',
        'all_day': false,
        'start_time': '08:30',
      });
      expect(updated.status, 'done');
      final event = (await store.load()).events.single;
      expect(event.title, '改期复诊');
      expect(event.allDay, isFalse);
      expect(event.endMinute, 9 * 60 + 30);

      final done = await run('calendar_set_completed', {
        'event_id': id,
        'date': '2026-11-20',
        'completed': true,
      });
      expect(done.status, 'done');
      expect((await store.load()).events.single.completedDates, {'2026-11-20'});

      final deleted = await run('calendar_delete_event', {'event_id': id});
      expect(deleted.status, 'done');
      expect(asked.last.kind, AgentConfirmKind.calendarDelete);
      expect((await store.load()).events, isEmpty);
    });

    test('notes: create, append without confirmation; replace and trash confirmed', () async {
      final created = await run('notes_create', {
        'title': '购物清单',
        'book': '生活/日常',
        'content_markdown': '- 牛奶',
      });
      expect(created.status, 'done');
      final path = body(created)['path'] as String;
      expect(path, startsWith('生活/日常/'));

      final appended = await run('notes_append', {
        'path': path,
        'content_markdown': '- 鸡蛋',
      });
      expect(appended.status, 'done');
      expect(asked, isEmpty);
      var note = await repo.readNote(path);
      expect(note.markdown, contains('牛奶'));
      expect(note.markdown, contains('鸡蛋'));

      final search = await run('notes_search', {'query': '鸡蛋'});
      expect((body(search)['notes'] as List).single['path'], path);
      final read = await run('notes_read', {'path': path});
      expect(body(read)['content'], contains('鸡蛋'));

      final rejected = await run('notes_replace_content', {
        'path': path,
        'content_markdown': '全部清空',
      });
      expect(rejected.status, 'cancelled');
      note = await repo.readNote(path);
      expect(note.markdown, contains('牛奶'));

      answer = (_) => const AgentConfirmDecision(approved: true);
      final replaced = await run('notes_replace_content', {
        'path': path,
        'content_markdown': '# 新清单\n\n- 面包',
      });
      expect(replaced.status, 'done');
      note = await repo.readNote(path);
      expect(note.markdown, contains('面包'));
      expect(note.markdown, isNot(contains('牛奶')));

      final trashed = await run('notes_trash', {'path': path});
      expect(trashed.status, 'done');
      expect(asked.last.kind, AgentConfirmKind.noteTrash);
      expect(File('${root.path}/$path').existsSync(), isFalse);
      expect((await repo.trash()).length, 1, reason: 'recoverable from Trash');

      final escape = await run('notes_read', {'path': '../outside.md'});
      expect(escape.status, 'error');
      final hidden = await run('notes_read', {'path': '.recording/meta.json'});
      expect(hidden.status, 'error');
    });

    test('removed recording tools are excluded from schemas, system prompt and rejected at execution', () async {
      final desktopTools = agentToolDefinitions(phone: false)
          .map((e) => (e['function'] as Map)['name'] as String)
          .toList();
      final phoneTools = agentToolDefinitions(phone: true)
          .map((e) => (e['function'] as Map)['name'] as String)
          .toList();
      expect(desktopTools, isNot(contains('recordings_list')));
      expect(desktopTools, isNot(contains('recordings_read')));
      expect(desktopTools, isNot(contains('recordings_save_summary')));
      expect(phoneTools, isNot(contains('recordings_list')));
      expect(agentSystemPrompt(DateTime(2026, 12, 4, 10), phone: false), isNot(contains('查录音')));
      expect(agentSystemPrompt(DateTime(2026, 12, 4, 10), phone: true), isNot(contains('查录音')));

      // Legacy files on disk remain untouched while removed recording tools fail cleanly.
      const legacyRel = '.recording/recordings/items/11111111-2222-4333-8444-555555555555.json';
      await repo.fs.writeStringAtomic(legacyRel, '{"id":"11111111-2222-4333-8444-555555555555","title":"旧录音"}');
      final listed = await run('recordings_list', {'query': '旧'});
      expect(listed.status, 'error');
      final read = await run('recordings_read', {'recording_id': '11111111-2222-4333-8444-555555555555'});
      expect(read.status, 'error');
      final saved = await run('recordings_save_summary', {
        'recording_id': '11111111-2222-4333-8444-555555555555',
        'summary': '不应写入',
      });
      expect(saved.status, 'error');
      expect(asked, isEmpty);
      expect(await repo.fs.exists(legacyRel), isTrue);
      expect(await repo.fs.readString(legacyRel), contains('旧录音'));
    });

    test('focus start, status and finish use the existing focus records', () async {
      final started = await run('focus_start', {'minutes': 25, 'activity': '背单词'});
      expect(started.status, 'done');
      expect(focus.running, isTrue);
      expect(focus.active!['targetMs'], 25 * 60000);
      final again = await run('focus_start', {});
      expect(again.status, 'error');
      final status = await run('focus_status', {});
      expect(body(status)['state'], 'running');
      final finished = await run('focus_finish', {});
      expect(finished.status, 'done');
      expect(focus.running, isFalse);
      expect(focus.records, isNotEmpty);
    });

    test('SMS: contacts resolve locally, user picks number and edits text', () async {
      answer = (request) => AgentConfirmDecision(
        approved: true,
        phone: request.candidates[1].phone,
        contactName: request.candidates[1].name,
        text: '我晚十分钟到',
      );
      final result = await run('phone_send_sms', {
        'recipient': '王小明',
        'message': '我晚点到',
      });
      expect(result.status, 'done');
      expect(asked.single.kind, AgentConfirmKind.sms);
      expect(asked.single.candidates.length, 2);
      expect(asked.single.editableText, '我晚点到');
      final sms = nativeCalls.singleWhere((c) => c.method == 'sendSms');
      expect(sms.arguments['phone'], '13900000002');
      expect(sms.arguments['message'], '我晚十分钟到');
      expect(result.toolContent, isNot(contains('139')),
          reason: 'phone numbers never go back to the AI model');
      expect(body(result)['sent'], isTrue);
    });

    test('SMS and calls are never sent without approval', () async {
      final sms = await run('phone_send_sms', {
        'recipient': '王小明',
        'message': 'hi',
      });
      final call = await run('phone_call', {'recipient': '13800000001'});
      expect(sms.status, 'cancelled');
      expect(call.status, 'cancelled');
      expect(nativeCalls.where((c) => c.method == 'sendSms'), isEmpty);
      expect(nativeCalls.where((c) => c.method == 'makeCall'), isEmpty);
      expect(asked.last.candidates.single.phone, '13800000001',
          reason: 'literal numbers skip the contacts lookup');

      answer = (r) => AgentConfirmDecision(
        approved: true,
        phone: r.candidates.first.phone,
        contactName: r.candidates.first.name,
      );
      final placed = await run('phone_call', {'recipient': '王小明'});
      expect(placed.status, 'done');
      expect(
        nativeCalls.singleWhere((c) => c.method == 'makeCall').arguments['phone'],
        '13800000001',
      );
    });

    test('alarm and timer map to the system clock', () async {
      final alarm = await run('phone_set_alarm', {
        'time': '07:05',
        'label': '起床',
        'weekdays': [1, 3, 5, 9],
      });
      expect(alarm.status, 'done');
      final a = nativeCalls.singleWhere((c) => c.method == 'setSystemAlarm');
      expect(a.arguments['hour'], 7);
      expect(a.arguments['minute'], 5);
      expect(a.arguments['weekdays'], [1, 3, 5]);
      final timer = await run('phone_set_timer', {'minutes': 2, 'seconds': 30});
      expect(timer.status, 'done');
      expect(
        nativeCalls.singleWhere((c) => c.method == 'setSystemTimer').arguments['seconds'],
        150,
      );
      final bad = await run('phone_set_alarm', {'time': '25:00'});
      expect(bad.status, 'error');
    });

    test('malformed arguments and unknown tools return errors to the model', () async {
      final broken = await executor.run(
        const AiToolCall(id: 'x', name: 'notes_create', arguments: '{oops'),
      );
      expect(broken.status, 'error');
      final unknown = await run('format_disk', {});
      expect(unknown.status, 'error');
      expect(body(unknown)['ok'], isFalse);
    });
  });
}
