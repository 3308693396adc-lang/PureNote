import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:recording/editor/vault_server.dart';
import 'package:recording/main.dart';
import 'package:recording/secrets/secret_store.dart';
import 'package:recording/settings/app_settings.dart';
import 'package:recording/state/app_host.dart';
import 'package:recording/state/library_controller.dart';
import 'package:recording/sync/tsnet_ffi.dart';
import 'package:recording/sync/tsnet_service.dart';
import 'package:recording/theme/app_theme.dart';
import 'package:recording/ui/ai_panel.dart';
import 'package:recording/ui/app_shell.dart';
import 'package:recording/vault/directory_vault_fs.dart';
import 'package:recording/vault/vault_fs.dart';
import 'package:recording/vault/vault_repository.dart';

class _MemSettings extends AppSettings {
  _MemSettings(String path) : super(vaultPath: path, language: 'zh');

  @override
  Future<void> save() async {}
}

class _NoSecrets extends SecretStore {
  @override
  Future<String?> read() async => null;
}

class _SpyVaultFs implements VaultFs {
  _SpyVaultFs(this.inner);

  final VaultFs inner;
  final List<String> ops = [];
  bool libraryDoneSnapshot = false;
  bool deleteCalledBeforeLibraryReady = false;
  bool focusReadBeforeLibraryReady = false;
  bool chatOrProjectReadBeforeLibraryReady = false;

  void _record(String op, String relative) {
    ops.add('$op:$relative');
    if (!libraryDoneSnapshot) {
      if (op == 'delete' && relative.startsWith('.recording/kb')) {
        deleteCalledBeforeLibraryReady = true;
      }
      if (relative.startsWith('.recording/focus')) {
        focusReadBeforeLibraryReady = true;
      }
      if (relative.startsWith('.recording/chats') ||
          relative.startsWith('.recording/projects')) {
        chatOrProjectReadBeforeLibraryReady = true;
      }
    }
  }

  @override
  String get label => inner.label;

  @override
  Future<bool> exists(String relative) {
    _record('exists', relative);
    return inner.exists(relative);
  }

  @override
  Future<List<VaultNode>> list(String relative) {
    _record('list', relative);
    return inner.list(relative);
  }

  @override
  Future<String> readString(String relative) {
    _record('readString', relative);
    return inner.readString(relative);
  }

  @override
  Future<List<int>> readBytes(String relative) {
    _record('readBytes', relative);
    return inner.readBytes(relative);
  }

  @override
  Future<void> writeStringAtomic(String relative, String data) {
    _record('writeString', relative);
    return inner.writeStringAtomic(relative, data);
  }

  @override
  Future<void> writeBytesAtomic(String relative, List<int> data) {
    _record('writeBytes', relative);
    return inner.writeBytesAtomic(relative, data);
  }

  @override
  Future<void> delete(String relative) {
    _record('delete', relative);
    return inner.delete(relative);
  }

  @override
  Future<void> move(String from, String to) {
    _record('move', '$from->$to');
    return inner.move(from, to);
  }

  @override
  Future<void> ensureDir(String relative) {
    _record('ensureDir', relative);
    return inner.ensureDir(relative);
  }

  @override
  Future<void> recoverInterruptedWrites() {
    _record('recover', '');
    return inner.recoverInterruptedWrites();
  }
}

void main() {
  test('TsnetService lazy-loads native library and never dlopens at cold start', () async {
    final lazyBridge = NativeTsnetBridge(
      explicitLibraryPath: '/nonexistent/should_not_be_loaded.so',
      eager: false,
    );
    expect(lazyBridge.isLoaded, isFalse);
    expect(lazyBridge.loadAttempted, isFalse);

    final svc = TsnetService(backend: lazyBridge);
    addTearDown(svc.dispose);

    // Cold start status check, endpoint resolution, refresh and stop must NOT
    // trigger DynamicLibrary.open().
    expect(svc.isNativeLoaded, isFalse);
    expect(lazyBridge.loadAttempted, isFalse);
    expect(svc.status.backendState, 'Stopped');
    expect(svc.resolveEndpointUrl('http://100.88.1.3:5245/v1/health'),
        'http://100.88.1.3:5245/v1/health');
    expect(svc.refreshStatus().backendState, 'Stopped');
    expect((await svc.refreshStatusAsync()).backendState, 'Stopped');
    await svc.stop();

    expect(lazyBridge.isLoaded, isFalse);
    expect(lazyBridge.loadAttempted, isFalse);
  });

  test('DirectoryVaultFs.recoverFile recovers target file without walking sibling subtrees', () async {
    final root = await Directory.systemTemp.createTemp('recording_recover_file_');
    addTearDown(() => root.delete(recursive: true));

    // Place a valid .bak for app.json and a sibling directory with a .bak that
    // must NOT be touched by recoverFile('app.json').
    final appBak = File(p.join(root.path, 'app.json.bak'));
    await appBak.writeAsString('{"vaultPath":"C:/ok"}');

    final siblingDir = Directory(p.join(root.path, 'kb-cache'));
    await siblingDir.create(recursive: true);
    final siblingBak = File(p.join(siblingDir.path, 'other.json.bak'));
    await siblingBak.writeAsString('{"unrelated":true}');

    final fs = DirectoryVaultFs(root);
    await fs.recoverFile('app.json');

    expect(await File(p.join(root.path, 'app.json')).exists(), isTrue);
    expect(await File(p.join(siblingDir.path, 'other.json')).exists(), isFalse);
    expect(await siblingBak.exists(), isTrue);
  });

  testWidgets('AppShell lazily mounts AiPanel only after user opens AI tab', (tester) async {
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('recording_lazy_ai_'),
    ))!;
    final spy = _SpyVaultFs(DirectoryVaultFs(dir));
    final repo = VaultRepository(spy);
    final lib = LibraryController(repo);
    final settings = _MemSettings(dir.path);
    final server = VaultServer(spy);
    final host = AppHost(
      library: lib,
      openAi: () {},
      themeMode: ThemeMode.light,
      setThemeMode: (_) {},
      settings: settings,
      secrets: _NoSecrets(),
      server: server,
      onSettingsChanged: () async {},
    );
    addTearDown(() async {
      await tester.runAsync(() async {
        host.dispose();
        await server.stop();
        lib.dispose();
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
    });

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: recordingTheme(Brightness.light),
        home: AppShell(library: lib, host: host),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    // On initial Records view, AiPanel must not be mounted and must not flood
    // the vault queue with chat/project scans.
    expect(find.byType(AiPanel), findsNothing);
    expect(spy.chatOrProjectReadBeforeLibraryReady, isFalse);

    // Tapping top-right AI icon mounts AiPanel on demand.
    await tester.tap(find.byKey(const ValueKey('nav-assistant')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byType(AiPanel), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('RecordingApp prioritizes initial library load before Focus init and LegacyKbCleanup', (tester) async {
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('recording_startup_order_'),
    ))!;
    final inner = DirectoryVaultFs(dir);
    await tester.runAsync(() async {
      final prep = VaultRepository(inner);
      await prep.createNotebook('临床医学');
      await prep.ensureIndex(verify: true);
      await inner.writeStringAtomic('.recording/kb/old_pack/manifest.json', '{"v":1}');
    });

    final spy = _SpyVaultFs(inner);
    final repo = VaultRepository(spy);
    final lib = LibraryController(repo);
    lib.addListener(() {
      if (!lib.loading) spy.libraryDoneSnapshot = true;
    });
    final settings = _MemSettings(dir.path);
    final server = VaultServer(spy);

    addTearDown(() async {
      await tester.runAsync(() async {
        await server.stop();
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
    });

    await tester.pumpWidget(
      RecordingApp(
        settings: settings,
        library: lib,
        server: server,
        secrets: _NoSecrets(),
      ),
    );

    for (var i = 0; i < 60 && lib.loading; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(lib.loading, isFalse);
    expect(find.text('临床医学'), findsOneWidget);
    expect(spy.deleteCalledBeforeLibraryReady, isFalse);
    expect(spy.focusReadBeforeLibraryReady, isFalse);
    expect(spy.chatOrProjectReadBeforeLibraryReady, isFalse);

    // Advance past the 2-second delayed cleanup timer and confirm legacy KB is
    // cleaned up cleanly after startup without blocking initial rendering.
    await tester.pump(const Duration(seconds: 3));
    for (var i = 0; i < 40 && await tester.runAsync(() => inner.exists('.recording/kb')) == true; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(await tester.runAsync(() => inner.exists('.recording/kb')), isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
