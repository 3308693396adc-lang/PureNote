import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:recording/projects/chat_store.dart';
import 'package:recording/projects/folder_mentions.dart';
import 'package:recording/projects/folder_progress.dart';
import 'package:recording/projects/project_models.dart';
import 'package:recording/projects/project_store.dart';
import 'package:recording/projects/start_scope.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

void main() {
  late Directory dir;
  late VaultRepository repo;
  late ProjectStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('recording-phase2-project-');
    repo = VaultRepository(DirectoryVaultFs(dir));
    store = ProjectStore(repo);
    await repo.ensureIndex();
  });

  tearDown(() async {
    await dir.delete(recursive: true);
  });

  test('legacy Chinese mastery labels remain readable without rewriting saved analytics', () async {
    const folder = '.recording/projects/qa/folders/legacy';
    await repo.fs.ensureDir('$folder/analytics');
    final original = jsonEncode({
      'schema': 1,
      'mastery': {
        '需要巩固': {'count': 2},
        'Needs Practice': {'count': 3},
        '未评估': {'count': 1},
        'future-state': {'count': 4},
      },
    });
    await repo.fs.writeStringAtomic(
      '$folder/analytics/analytics.json',
      original,
    );
    final progress = await loadFolderProgress(
      repo,
      const LegacyChatScope(),
      folderDirectory: folder,
    );
    expect(progress.mastery['Needs Practice'], 5);
    expect(progress.mastery['Not Assessed'], 1);
    expect(progress.mastery['future-state'], 4);
    expect(
      await repo.fs.readString('$folder/analytics/analytics.json'),
      original,
    );
  });

  test(
    'built-in learning analytics project is created once and reused',
    () async {
      final first = await store.ensureDefaultProject();
      expect(first, isNotNull);
      expect(first!.builtin, isTrue);
      expect(first.enabled, isTrue);
      expect(first.id, ProjectStore.defaultProjectId);

      final again = await store.ensureDefaultProject();
      expect(again!.id, first.id);

      // A fresh store on the same vault must not create a second default.
      final reopened = ProjectStore(VaultRepository(DirectoryVaultFs(dir)));
      final restored = await reopened.ensureDefaultProject();
      expect(restored!.id, first.id);
      final list = await reopened.listProjects();
      expect(list.projects.where((p) => p.builtin).length, 1);
    },
  );

  test(
    'projects can be created, renamed, disabled and deleted to trash',
    () async {
      final created = await store.createProject('内科项目');
      expect(created.builtin, isFalse);
      final renamed = await store.renameProject(created.id, '外科项目');
      expect(renamed.name, '外科项目');

      await store.setProjectEnabled(created.id, false);
      final enabled = await store.listProjects(enabledOnly: true);
      expect(enabled.projects.any((p) => p.id == created.id), isFalse);
      final all = await store.listProjects();
      expect(
        all.projects.firstWhere((p) => p.id == created.id).enabled,
        isFalse,
      );
      await store.setProjectEnabled(created.id, true);
      expect(
        (await store.listProjects(enabledOnly: true)).projects
            .any((p) => p.id == created.id),
        isTrue,
      );

      await store.deleteProject(created.id);
      final after = await store.listProjects();
      expect(after.projects.any((p) => p.id == created.id), isFalse);
      final trash = await repo.fs.list('.recording/trash/projects');
      expect(
        trash.where((node) => node.name.startsWith(created.id)),
        isNotEmpty,
      );
    },
  );

  test('built-in project cannot be deleted', () async {
    final project = await store.ensureDefaultProject();
    expect(() => store.deleteProject(project!.id), throwsA(isA<StateError>()));
  });

  test('folder links a Book, deduplicates, and survives Book rename', () async {
    final project = await store.ensureDefaultProject();
    await repo.createNotebook('内科护理学');
    await repo.ensureIndex();
    final folder = await store.addFolder(project!.id, '内科护理学');
    expect(folder.name, '内科护理学');
    expect(folder.bookId, isNotEmpty);

    final duplicate = await store.addFolder(project.id, '内科护理学');
    expect(duplicate.id, folder.id);
    expect((await store.readProject(project.id)).folders.length, 1);

    await repo.renameNotebook('内科护理学', '内科学');
    final stale = (await store.readProject(project.id)).folder(folder.id)!;
    final resolved = await store.resolveBookPath(stale);
    expect(resolved, '内科学');

    // A rebuild must bind the same Book ID even before the old path is healed.
    final rebuilt = await store.addFolder(project.id, '内科学');
    expect(rebuilt.id, folder.id);
    expect(rebuilt.bookId, folder.bookId);
    expect((await store.readProject(project.id)).folders, hasLength(1));

    await store.healFolderPath(project.id, folder.id, resolved!);
    final healed = (await store.readProject(project.id)).folder(folder.id)!;
    expect(healed.bookPath, '内科学');
  });

  test('chats are isolated by project and folder scope', () async {
    final project = await store.ensureDefaultProject();
    await repo.createNotebook('内科护理学');
    await repo.createNotebook('外科护理学');
    await repo.ensureIndex();
    final a = await store.addFolder(project!.id, '内科护理学');
    final b = await store.addFolder(project.id, '外科护理学');

    final scopeA = FolderChatScope(project.id, a.id);
    final scopeB = FolderChatScope(project.id, b.id);
    final projectScope = ProjectChatScope(project.id);
    const legacy = LegacyChatScope();

    Future<void> write(ChatScope scope, String id, String title) =>
        saveScopedChat(repo, scope, {
          'id': id,
          'schema': 1,
          'title': title,
          'updated': '2026-11-05T10:00:00.000',
          'messages': [
            {'role': 'user', 'content': title},
          ],
        });

    await write(scopeA, 'chat_a', '内科对话');
    await write(scopeB, 'chat_b', '外科对话');
    await write(projectScope, 'chat_p', '综合对话');
    await write(legacy, 'chat_l', '普通对话');

    expect((await loadScopedChats(repo, scopeA)).single['title'], '内科对话');
    expect((await loadScopedChats(repo, scopeB)).single['title'], '外科对话');
    expect((await loadScopedChats(repo, projectScope)).single['title'], '综合对话');
    expect((await loadScopedChats(repo, legacy)).single['title'], '普通对话');

    // Pointers are independent files.
    await writeChatPointer(repo, scopeA, 'chat_a', const {});
    await writeChatPointer(repo, scopeB, 'chat_b', const {});
    expect((await readChatPointer(repo, scopeA)).id, 'chat_a');
    expect((await readChatPointer(repo, scopeB)).id, 'chat_b');
    expect((await readChatPointer(repo, legacy)).id, isNull);
  });

  test(
    'project chat files carry scope metadata and survive unknown fields',
    () async {
      final project = await store.ensureDefaultProject();
      expect(project, isNotNull);
      const scope = ProjectChatScope('proj_demo');
      await saveScopedChat(repo, scope, {
        'id': 'chat_demo',
        'schema': 1,
        'title': '标题',
        'updated': '2026-11-05',
        'future': {'keep': true},
        'messages': [
          {'role': 'user', 'content': '问'},
        ],
      });
      final path = '.recording/projects/proj_demo/chats/chat_demo.json';
      var saved = jsonDecode(await repo.fs.readString(path)) as Map;
      expect(saved['projectId'], 'proj_demo');
      expect(saved['future'], {'keep': true});

      await saveScopedChat(repo, scope, {
        'id': 'chat_demo',
        'title': '新标题',
        'upstream': 1,
      });
      saved = jsonDecode(await repo.fs.readString(path)) as Map;
      expect(saved['title'], '新标题');
      expect(saved['future'], {'keep': true});
      expect(saved['upstream'], 1);
    },
  );

  test('folder mention switches only on an exact textbook name', () {
    final folders = [
      ProjectFolder(
        id: 'fold_1',
        name: '内科护理学',
        bookPath: '内科护理学',
        bookId: 'b1',
        created: DateTime(2026),
      ),
      ProjectFolder(
        id: 'fold_2',
        name: '外科护理学',
        bookPath: '外科护理学',
        bookId: 'b2',
        created: DateTime(2026),
      ),
    ];
    final match = parseFolderMention('@内科护理学 第 3 章讲什么？', folders);
    expect(match!.folder.name, '内科护理学');
    expect(match.rest, '第 3 章讲什么？');

    expect(parseFolderMention('@内科 讲什么', folders), isNull);
    expect(parseFolderMention('你好 @内科护理学', folders), isNull);
    expect(parseFolderMention('@内科护理学', folders)!.rest, isEmpty);

    final suggestions = folderMentionSuggestions('@内', folders);
    expect(suggestions.map((f) => f.name), ['内科护理学']);
    expect(completeFolderMention('@内', folders.first, folders), '@内科护理学');
    expect(
      completeFolderMention('@内科护理学 第三章', folders.first, folders),
      '@内科护理学 第三章',
    );
  });

  test('start scope resumes the remembered folder and falls back safely', () {
    final folder = ProjectFolder(
      id: 'fold_1',
      name: '内科护理学',
      bookPath: '内科护理学',
      bookId: 'b1',
      created: DateTime(2026),
    );
    final project = Project(
      id: 'proj_1',
      name: '项目',
      builtin: false,
      enabled: true,
      created: DateTime(2026),
      updated: DateTime(2026),
      folders: [folder],
    );
    final projects = [project];

    expect(resolveStartScope(projects, null).project, isNull);
    expect(resolveStartScope(projects, null).scope, isA<LegacyChatScope>());

    // A hidden or deleted project never resumes someone else's history.
    expect(
      resolveStartScope(projects, {'activeProjectId': 'proj_gone'}).scope,
      isA<LegacyChatScope>(),
    );
    expect(
      resolveStartScope(projects, {'activeProjectId': 7}).scope,
      isA<LegacyChatScope>(),
    );

    // Project-level conversation.
    final projectStart = resolveStartScope(projects, {
      'activeProjectId': 'proj_1',
    });
    expect(projectStart.project!.id, 'proj_1');
    expect(projectStart.scope, isA<ProjectChatScope>());
    expect((projectStart.scope as ProjectChatScope).projectId, 'proj_1');

    // Folder-level conversation.
    final folderStart = resolveStartScope(projects, {
      'activeProjectId': 'proj_1',
      'activeFolderId': 'fold_1',
    });
    expect(folderStart.scope, isA<FolderChatScope>());
    expect((folderStart.scope as FolderChatScope).folderId, 'fold_1');

    // A folder removed from the project falls back to the project chat, not
    // to a directory that no longer exists.
    final staleFolder = resolveStartScope(projects, {
      'activeProjectId': 'proj_1',
      'activeFolderId': 'fold_gone',
    });
    expect(staleFolder.scope, isA<ProjectChatScope>());
    expect(staleFolder.project!.id, 'proj_1');
  });

  test('progress without tests is reported as data-insufficient', () async {
    final project = await store.ensureDefaultProject();
    const scope = ProjectChatScope(ProjectStore.defaultProjectId);
    await saveScopedChat(repo, scope, {
      'id': 'chat_progress',
      'schema': 1,
      'title': '对话',
      'updated': '2026-11-05T10:00:00.000',
      'messages': [
        {'role': 'user', 'content': '问题'},
        {'role': 'assistant', 'content': '回答'},
      ],
    });
    final progress = await loadFolderProgress(
      repo,
      scope,
      folderDirectory: '.recording/projects/${project!.id}/folders/fold_test',
    );
    expect(progress.chats, 1);
    expect(progress.messages, 2);
    expect(progress.tests, 0);
    expect(progress.hasAnalytics, isFalse);
    expect(progress.masteryTotal, 0);
    expect(progress.limitations.join('、'), contains('insufficient data'));
  });
}
