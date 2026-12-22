// Internal profile harness. Never the production entry point; no user settings,
// secrets or documents are edited. adb forward tcp:39721 tcp:39721 for QA only.
import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:recording/editor/vault_server.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/home_page.dart';
import 'package:recording/ui/note_editor_page.dart';
import 'package:recording/ui/settings_page.dart';
import 'package:recording/ui/calendar_page.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/vault/vault_fs.dart';
import 'package:recording/vault/saf_vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class ScopedFs implements VaultFs {
  ScopedFs(this.inner);
  final VaultFs inner;
  static const prefix = '.recording/performance-fixture-v1';
  int reads = 0, lists = 0, recovery = 0;
  String p(String s) =>
      s.isEmpty ? prefix : '$prefix/${normalizeVaultRelative(s)}';
  @override
  String get label => 'QA only';
  @override
  Future<bool> exists(String s) => inner.exists(p(s));
  @override
  Future<List<VaultNode>> list(String s) {
    lists++;
    return inner.list(p(s));
  }

  @override
  Future<String> readString(String s) {
    reads++;
    return inner.readString(p(s));
  }

  @override
  Future<List<int>> readBytes(String s) {
    reads++;
    return inner.readBytes(p(s));
  }

  @override
  Future<void> writeStringAtomic(String s, String v) =>
      inner.writeStringAtomic(p(s), v);
  @override
  Future<void> writeBytesAtomic(String s, List<int> v) =>
      inner.writeBytesAtomic(p(s), v);
  @override
  Future<void> ensureDir(String s) => inner.ensureDir(p(s));
  @override
  Future<void> delete(String s) {
    if (s.isEmpty) throw StateError('root');
    return inner.delete(p(s));
  }

  @override
  Future<void> move(String s, String t) => inner.move(p(s), p(t));
  // Production SAF recovery walks the whole granted tree. Count it, but do not
  // run recovery on unrelated real documents from this isolated fixture.
  @override
  Future<void> recoverInterruptedWrites() async {
    recovery++;
  }
}

class QaSettings extends AppSettings {
  QaSettings() : super(vaultPath: 'QA only');
  @override
  Future<void> save() async {}
}

class QaSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final fs = ScopedFs(
    SafVaultFs(
      uri: 'content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FRecording',
      labelText: 'QA',
    ),
  );
  final library = LibraryController(VaultRepository(fs));
  final server = VaultServer(fs);
  await server.start();
  final navigator = GlobalKey<NavigatorState>();
  late AppHost host;
  host = AppHost(
    library: library,
    server: server,
    settings: QaSettings(),
    secrets: QaSecrets(),
    themeMode: ThemeMode.light,
    setThemeMode: (_) {},
    onSettingsChanged: () async {},
    openAi: () {
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            appBar: AppBar(title: const Text('AI')),
            body: AiPanel(
              host: host,
              onClose: () => navigator.currentState!.pop(),
            ),
          ),
        ),
      );
    },
  );
  final frames = <Map<String, num>>[];
  SchedulerBinding.instance.addTimingsCallback((values) {
    for (final f in values) {
      frames.add({
        'ui_us': f.buildDuration.inMicroseconds,
        'raster_us': f.rasterDuration.inMicroseconds,
        'total_us': f.totalSpan.inMicroseconds,
        'vsync_us': f.timestampInMicroseconds(FramePhase.vsyncStart),
      });
    }
    if (frames.length > 20000) frames.removeRange(0, frames.length - 20000);
  });
  runApp(
    MaterialApp(
      navigatorKey: navigator,
      theme: recordingTheme(Brightness.light),
      locale: const Locale('zh', 'CN'),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      showPerformanceOverlay: const bool.fromEnvironment('PERF_OVERLAY'),
      home: HomePage(library: library, host: host),
    ),
  );
  unawaited(library.refresh());
  final api = await HttpServer.bind(InternetAddress.loopbackIPv4, 39721);
  api.listen((request) async {
    final startUs = Timeline.now;
    final watch = Stopwatch()..start();
    final task = TimelineTask()..start('qa:${request.uri.path}');
    try {
      final p = request.uri.queryParameters;
      switch (request.uri.path) {
        case '/reset':
          frames.clear();
          fs.reads = 0;
          fs.lists = 0;
          fs.recovery = 0;
        case '/section':
          library.notebook = null;
          library.query = '';
          library.section = p['value'] ?? 'all';
          await library.refresh();
        case '/book':
          library.notebook = p['path'];
          library.query = '';
          library.section = 'notebook';
          await library.refresh();
        case '/search':
          library.notebook = null;
          library.query = p['q'] ?? 'Note';
          await library.refresh();
        case '/note':
          unawaited(
            navigator.currentState!.push(
              MaterialPageRoute<void>(
                builder: (_) => NoteEditorPage(
                  library: library,
                  host: host,
                  relativePath: p['path']!,
                ),
              ),
            ),
          );
        case '/back':
          if (navigator.currentState!.canPop()) {
            navigator.currentState!.pop();
          } else {
            library.notebook = null;
            library.section = 'all';
            library.query = '';
            await library.refresh();
          }
        case '/settings':
          unawaited(
            navigator.currentState!.push(
              MaterialPageRoute<void>(builder: (_) => SettingsPage(host: host)),
            ),
          );
        case '/calendar':
          unawaited(
            navigator.currentState!.push(
              MaterialPageRoute<void>(
                builder: (_) => CalendarPage(controller: library.calendar),
              ),
            ),
          );
        case '/ai':
          host.openAi();
      }
      SchedulerBinding.instance.scheduleFrame();
      await SchedulerBinding.instance.endOfFrame;
      watch.stop();
      task.finish();
      final display = PlatformDispatcher.instance.views.first.display;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'action': request.uri.path,
          'response_us': watch.elapsedMicroseconds,
          'start_us': startUs,
          'loading': library.loading,
          'books': library.notebooks.length,
          'entries': library.entries.length,
          'reads': fs.reads,
          'lists': fs.lists,
          'recovery': fs.recovery,
          'refresh_hz': display.refreshRate,
          'frames': request.uri.path == '/stats' ? frames : frames.length,
          'error': library.error,
        }),
      );
    } catch (e) {
      request.response.statusCode = 500;
      request.response.write('$e');
    }
    await request.response.close();
  });
}
