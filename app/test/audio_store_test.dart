import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:recording/ai/ai_preferences.dart';
import 'package:recording/backup/backup_service.dart';
import 'package:recording/calendar/calendar_event.dart';
import 'package:recording/calendar/calendar_store.dart';
import 'package:recording/mindmap/mindmap_models.dart';
import 'package:recording/mindmap/mindmap_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

Directory _appRoot() {
  final cwd = Directory.current;
  if (File(p.join(cwd.path, 'pubspec.yaml')).existsSync()) return cwd;
  return Directory(p.join(cwd.path, 'app'));
}

void main() {
  late Directory dir;
  late DirectoryVaultFs fs;
  late VaultRepository repo;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('purenote-audio-removal-test-');
    fs = DirectoryVaultFs(Directory('${dir.path}/vault'));
    await fs.ensureDir('');
    repo = VaultRepository(fs);
    await repo.init();
  });

  tearDown(() async => dir.delete(recursive: true));

  test('recording source directories and pages are completely removed from app/lib', () {
    final app = _appRoot();
    expect(Directory(p.join(app.path, 'lib', 'recordings')).existsSync(), isFalse);
    expect(Directory(p.join(app.path, 'lib', 'video')).existsSync(), isFalse);
    expect(File(p.join(app.path, 'lib', 'ui', 'recordings_page.dart')).existsSync(), isFalse);
    expect(File(p.join(app.path, 'lib', 'ui', 'audio_detail_page.dart')).existsSync(), isFalse);
    expect(File(p.join(app.path, 'lib', 'ui', 'speech_model_page.dart')).existsSync(), isFalse);
    expect(File(p.join(app.path, 'lib', 'ai', 'voice_call_controller.dart')).existsSync(), isFalse);
  });

  test('Android and Windows native recording/capture bridges are completely removed', () {
    final app = _appRoot();
    const ktDir = 'android/app/src/main/kotlin/app/recording/recording';
    expect(File(p.join(app.path, ktDir, 'AudioRouteBridge.kt')).existsSync(), isFalse);
    expect(File(p.join(app.path, ktDir, 'VideoMediaBridge.kt')).existsSync(), isFalse);
    expect(File(p.join(app.path, ktDir, 'SystemTtsBridge.kt')).existsSync(), isFalse);
    expect(File(p.join(app.path, 'windows/runner/audio_route_win.cpp')).existsSync(), isFalse);
    expect(File(p.join(app.path, 'windows/runner/video_media_win.cpp')).existsSync(), isFalse);
    expect(File(p.join(app.path, 'windows/runner/system_tts_win.cpp')).existsSync(), isFalse);
  });

  test('AndroidManifest removes microphone, bluetooth audio and AudioCaptureService while preserving identity', () {
    final manifest = File(
      p.join(_appRoot().path, 'android/app/src/main/AndroidManifest.xml'),
    ).readAsStringSync();
    expect(manifest, isNot(contains('RECORD_AUDIO')));
    expect(manifest, isNot(contains('MODIFY_AUDIO_SETTINGS')));
    expect(manifest, isNot(contains('FOREGROUND_SERVICE_MICROPHONE')));
    expect(manifest, isNot(contains('FOREGROUND_SERVICE_MEDIA_PROJECTION')));
    expect(manifest, isNot(contains('AudioCaptureService')));
    expect(manifest, contains('android:label="PureNote"'));
    expect(manifest, contains('FocusForegroundService'));
  });

  test('pubspec removes record, audioplayers, sherpa_onnx and SenseVoice license while keeping core deps', () {
    final pubspec = File(p.join(_appRoot().path, 'pubspec.yaml')).readAsStringSync();
    expect(pubspec, contains('name: recording'));
    expect(pubspec, contains('uses-material-design: true'));
    expect(pubspec, isNot(contains('record:')));
    expect(pubspec, isNot(contains('audioplayers:')));
    expect(pubspec, isNot(contains('sherpa_onnx:')));
    expect(pubspec, isNot(contains('SENSEVOICE_MODEL_LICENSE')));
    expect(pubspec, contains('pdfrx:'));
    expect(pubspec, contains('llamadart:'));
  });

  test('loading legacy vault with historical .recording/recordings files writes nothing and preserves user notes', () async {
    await fs.writeStringAtomic('旧小册子/原记录.md', '旧内容');
    await fs.writeStringAtomic('.recording/recordings/items/legacy.json', '{"version":1,"id":"legacy"}');
    await fs.writeBytesAtomic('.recording/recordings/audio/legacy.wav', [82, 73, 70, 70]);
    final entries = await repo.entriesIn('旧小册子');
    expect(entries.map((e) => e.relativePath), contains('旧小册子/原记录.md'));
    expect(await fs.exists('.recording/recordings/items/legacy.json'), isTrue);
    expect(await fs.exists('.recording/recordings/audio/legacy.wav'), isTrue);
    expect(await fs.readString('旧小册子/原记录.md'), '旧内容');
  });

  test('BackupService exports and restores notes, calendar, mindmaps and inert legacy files without loss', () async {
    await repo.createNotebook('课程笔记');
    final note = await repo.createNote('课程笔记', title: '复习提纲');
    final calStore = CalendarStore(fs);
    await calStore.save(
      CalendarEvent(
        id: '11111111-2222-4333-8444-555555555555',
        title: '考试提醒',
        date: CalendarDay(2026, 12, 10),
        allDay: true,
      ),
    );
    await fs.writeStringAtomic('.recording/recordings/items/old.json', '{"legacy":true}');
    const backups = BackupService();
    final zip = await backups.exportVault(fs);
    final preview = await backups.inspect(zip);
    expect(preview.notebooks, contains('课程笔记'));
    expect(preview.calendarEvents, 1);

    final restored = DirectoryVaultFs(Directory('${dir.path}/restored'));
    await restored.ensureDir('');
    final count = await backups.restore(restored, zip, RestoreMode.merge);
    expect(count, greaterThan(0));
    expect(await restored.exists(note.relativePath), isTrue);
    expect(await restored.exists('.recording/recordings/items/old.json'), isTrue);
  });

  test('BackupService merge mode preserves both conflicting notes and calendar identities', () async {
    await fs.writeStringAtomic('合集/第一篇.md', '# A\n旧版本');
    const backups = BackupService();
    final zip = await backups.exportVault(fs);
    await fs.writeStringAtomic('合集/第一篇.md', '# A\n新版本');
    await backups.restore(fs, zip, RestoreMode.merge);
    expect(await fs.readString('合集/第一篇.md'), '# A\n新版本');
    expect(await fs.exists('合集/第一篇 (Restored).md'), isTrue);
    expect(await fs.readString('合集/第一篇 (Restored).md'), '# A\n旧版本');
  });

  test('BackupService skips path traversal file entries and rejects unsafe directory entries before writing', () async {
    final safeWithTraversalFile = Archive()
      ..addFile(ArchiveFile('合法文件.md', 3, [65, 66, 67]))
      ..addFile(ArchiveFile('../escape.md', 3, [68, 69, 70]));
    final fileZip = Uint8List.fromList(ZipEncoder().encode(safeWithTraversalFile));
    final restoredCount = await const BackupService().restore(
      fs,
      fileZip,
      RestoreMode.replace,
    );
    expect(restoredCount, 1);
    expect(await fs.exists('合法文件.md'), isTrue);
    expect(File(p.join(dir.path, 'escape.md')).existsSync(), isFalse);

    final unsafeDirArchive = Archive()
      ..addFile(ArchiveFile('后续文件.md', 3, [65, 66, 67]))
      ..addFile(ArchiveFile('../evil/', 0, <int>[])..isFile = false);
    final dirZip = Uint8List.fromList(ZipEncoder().encode(unsafeDirArchive));
    await expectLater(
      const BackupService().restore(fs, dirZip, RestoreMode.replace),
      throwsFormatException,
    );
    expect(await fs.exists('后续文件.md'), isFalse);
  });

  test('BackupService rejects duplicate case-insensitive file names atomically', () async {
    final archive = Archive()
      ..addFile(ArchiveFile('Notes/Doc.md', 2, [65, 66]))
      ..addFile(ArchiveFile('notes/doc.md', 2, [67, 68]));
    final zip = Uint8List.fromList(ZipEncoder().encode(archive));
    await expectLater(
      const BackupService().restore(fs, zip, RestoreMode.replace),
      throwsFormatException,
    );
    expect(await fs.exists('Notes/Doc.md'), isFalse);
  });

  test('BackupService scrubs secrets from .recording/settings.json during export', () async {
    await fs.writeStringAtomic(
      '.recording/settings.json',
      jsonEncode({'theme': 'light', 'apiKey': 'sk-secret', 'token': 'tok-1'}),
    );
    final zip = await const BackupService().exportVault(fs);
    final decoded = ZipDecoder().decodeBytes(zip);
    final settingsEntry = decoded.files.firstWhere((f) => f.name == '.recording/settings.json');
    final parsed = jsonDecode(utf8.decode(settingsEntry.content as List<int>)) as Map<String, dynamic>;
    expect(parsed['theme'], 'light');
    expect(parsed.containsKey('apiKey'), isFalse);
    expect(parsed.containsKey('token'), isFalse);
  });

  test('MindMapStore and MindMapSourceAnchor preserve legacy audio fields on roundtrip without recording dependency', () async {
    final anchor = MindMapSourceAnchor.fromJson({
      'notePath': 'Book/ch1.md',
      'audioId': 'legacy-aud-1',
      'audioPath': '.recording/recordings/audio/old.wav',
      'customMeta': 42,
    });
    expect(anchor, isNotNull);
    expect(anchor!.notePath, 'Book/ch1.md');
    final json = anchor.toJson();
    expect(json['audioId'], 'legacy-aud-1');
    expect(json['audioPath'], '.recording/recordings/audio/old.wav');
    expect(json['customMeta'], 42);
    final store = MindMapStore(fs);
    final saved = await store.create(title: '导图', bookPath: 'Book');
    expect(await fs.exists(MindMapStore.path(saved.id)), isTrue);
  });

  test('Windows runner CMakeLists and flutter_window exclude removed audio/video/tts sources', () {
    final app = _appRoot();
    final cmake = File(p.join(app.path, 'windows/runner/CMakeLists.txt')).readAsStringSync();
    final winCpp = File(p.join(app.path, 'windows/runner/flutter_window.cpp')).readAsStringSync();
    expect(cmake, isNot(contains('audio_route_win.cpp')));
    expect(cmake, isNot(contains('video_media_win.cpp')));
    expect(cmake, isNot(contains('system_tts_win.cpp')));
    expect(cmake, isNot(contains('video_media_test')));
    expect(winCpp, isNot(contains('AudioRouteWin')));
    expect(winCpp, isNot(contains('SystemTtsWin')));
    expect(winCpp, isNot(contains('RecordingVideoEnsureLinked')));
  });

  test('style defaults and custom prompt are real system instructions and legacy recordingPrompt passes through untouched', () {
    final settings = AppSettings.fromJson({'recordingPrompt': '历史只读保留'});
    expect(settings.aiStyle, 'balanced');
    settings.aiStyle = 'concise';
    settings.aiCustomPrompt = '先给三点';
    expect(settings.toJson()['recordingPrompt'], '历史只读保留');
    expect(
      buildSystemPrompt(
        style: settings.aiStyle,
        custom: settings.aiCustomPrompt,
      ),
      contains('先给三点'),
    );
    expect(
      buildSystemPrompt(style: 'concise'),
      isNot(buildSystemPrompt(style: 'detailed')),
    );
    expect(buildSystemPrompt(style: 'future'), buildSystemPrompt());
  });
}
