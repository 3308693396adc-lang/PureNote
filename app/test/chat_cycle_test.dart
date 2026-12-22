import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/projects/chat_cycle.dart';
import 'package:recording/projects/chat_store.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  final start = DateTime.utc(2026, 11, 6, 12);
  Map<String, dynamic> chat({DateTime? at}) => {
    'cycleStartedAt': (at ?? start).toIso8601String(),
    'lastActiveAt': (at ?? start).add(const Duration(minutes: 10)).toIso8601String(),
    'messages': [
      {'role': 'user', 'content': '保留原始问题'},
      {'role': 'assistant', 'content': 'Keep this answer'},
    ],
  };

  test('five-hour automatic rollover is disabled even after days of inactivity', () {
    final value = chat();
    value['updated'] = start.add(const Duration(hours: 4)).toIso8601String();
    expect(
      chatCycleExpired(value, start.add(const Duration(hours: 5))),
      isFalse,
    );
    expect(
      chatCycleExpired(value, start.add(const Duration(days: 30))),
      isFalse,
    );
    expect(
      chatAutoRefreshExpired(value, start.add(const Duration(hours: 5))),
      isFalse,
    );
    expect(
      chatAutoRefreshExpired(value, start.add(const Duration(days: 365))),
      isFalse,
    );
  });

  test('generation, clock rollback, and empty drafts never trigger rollover', () {
    expect(
      chatCycleExpired(
        chat(),
        start.add(const Duration(hours: 8)),
        generating: true,
      ),
      isFalse,
    );
    expect(
      chatCycleExpired(chat(), start.subtract(const Duration(days: 1))),
      isFalse,
    );
    expect(
      chatCycleExpired({
        'cycleStartedAt': start.toIso8601String(),
        'messages': [],
      }, start.add(const Duration(days: 5))),
      isFalse,
    );
    expect(
      chatCycleStartedAt({
        'messages': [
          {'role': 'assistant', 'content': 'reply'},
        ],
      }),
      isNull,
    );
  });

  test(
    'legacy cycleStartedAt, lastActiveAt, and message timestamps remain readable for compatibility',
    () {
      final value = {
        'updated': '2026-11-07T18:00:00Z',
        'messages': [
          {
            'role': 'user',
            'content': '问题',
            'createdAt': '2026-11-06T20:00:00+08:00',
          },
          {
            'role': 'assistant',
            'content': 'answer',
            'createdAt': '2026-11-06T23:00:00+08:00',
          },
        ],
      };
      expect(chatCycleStartedAt(value), start);
      expect(
        chatCycleExpired(value, start.add(const Duration(hours: 5))),
        isFalse,
      );
      expect(
        chatLastActiveAt(chat()),
        start.add(const Duration(minutes: 10)),
      );
    },
  );

  test('legacy undated messages use only existing chat metadata', () {
    final value = {
      'updated': start.toIso8601String(),
      'messages': [
        {'role': 'user', 'content': 'old'},
      ],
    };
    expect(chatCycleStartedAt(value), start);
    expect(
      chatCycleStartedAt({
        'messages': [
          {'role': 'user'},
        ],
      }),
      isNull,
    );
  });

  test(
    'manual empty drafts and legacy cycle metadata are preserved and isolated by persisted scope',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'recording-chat-cycle-',
      );
      addTearDown(() => root.delete(recursive: true));
      final repo = VaultRepository(DirectoryVaultFs(root));
      final scopes = <ChatScope>[
        const LegacyChatScope(),
        const ProjectChatScope('project1'),
        const FolderChatScope('project1', 'bookA'),
        const FolderChatScope('project1', 'bookB'),
      ];
      for (var i = 0; i < scopes.length; i++) {
        final value = {
          ...chat(at: start.add(Duration(hours: i))),
          'id': 'chat_$i',
          'schema': 1,
        };
        await saveScopedChat(repo, scopes[i], value);
        await writeChatPointer(repo, scopes[i], 'chat_$i', {});
      }
      await writeNewChatPointer(repo, scopes[2], {});
      await writeNewChatPointer(repo, scopes[2], {});
      expect((await readChatPointer(repo, scopes[2])).extra['newChat'], isTrue);
      expect((await readChatPointer(repo, scopes[3])).id, 'chat_3');
      final reopened = VaultRepository(DirectoryVaultFs(root));
      for (var i = 0; i < scopes.length; i++) {
        final saved = (await loadScopedChats(reopened, scopes[i])).single;
        expect(saved['id'], 'chat_$i');
        expect(chatCycleStartedAt(saved), start.add(Duration(hours: i)));
        expect(
          chatLastActiveAt(saved),
          start.add(Duration(hours: i, minutes: 10)),
        );
      }
      expect((await loadScopedChats(repo, scopes[2])).length, 1);
    },
  );
}
