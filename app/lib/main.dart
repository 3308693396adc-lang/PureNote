import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'ai/local_llm/local_llm_runtime_manager.dart';
import 'ai/local_llm/local_model_manager.dart';
import 'editor/editor_view.dart';
import 'editor/vault_server.dart';
import 'pdf/pdf_file_access.dart';
import 'secrets/secret_store.dart';
import 'services/display_refresh_service.dart';
import 'settings/app_settings.dart';
import 'settings/legacy_data_migration.dart';
import 'settings/text_scaling.dart';
import 'state/app_host.dart';
import 'state/library_controller.dart';
import 'theme/app_theme.dart';
import 'theme/glass_surface.dart';
import 'ui/ai_panel.dart';
import 'ui/ai_keyboard_sheet.dart';
import 'ui/app_shell.dart';
import 'ui/desktop_book_cover.dart';
import 'ui/desktop_window_controls.dart';
import 'ui/settings_page.dart';
import 'vault/directory_vault_fs.dart';
import 'vault/legacy_kb_cleanup.dart';
import 'vault/saf_vault_fs.dart';
import 'vault/vault_fs.dart';
import 'vault/vault_repository.dart';
import 'l10n/ui_text.dart';

/// Records sanitized crash diagnostics (exception type + top stack frames,
/// never user note content or credentials) without crashing the app process.
void _recordSanitizedCrash(String source, Object error, StackTrace? stack) {
  if (kDebugMode) {
    debugPrint('[PureNote][$source] ${error.runtimeType}: $error');
    if (stack != null) debugPrint('$stack');
  }
  unawaited(() async {
    try {
      final settingsFile = await AppSettings.file();
      final logFile = File(
        '${settingsFile.parent.path}${Platform.pathSeparator}crash_diagnostics.log',
      );
      await logFile.parent.create(recursive: true);
      final frames = (stack?.toString() ?? '')
          .split('\n')
          .where((l) => l.trim().isNotEmpty)
          .take(8)
          .join('\n');
      final entry =
          '=== ${DateTime.now().toUtc().toIso8601String()} [$source] ${error.runtimeType} ===\n'
          '$frames\n\n';
      if (await logFile.exists() && await logFile.length() > 256 * 1024) {
        await logFile.writeAsString(entry, flush: true);
      } else {
        await logFile.writeAsString(entry, mode: FileMode.append, flush: true);
      }
    } catch (_) {
      // Never fail while recording diagnostics.
    }
  }());
}

Future<void> main() async {
  runZonedGuarded(
    () async {
      WidgetsFlutterBinding.ensureInitialized();
      // Keep decoded image cache bounded so long-lived desktop/mobile sessions
      // do not retain excessive GPU/RAM textures while idle (PN-BUG-040).
      PaintingBinding.instance.imageCache.maximumSizeBytes = 64 * 1024 * 1024;
      PaintingBinding.instance.imageCache.maximumSize = 240;
      FlutterError.onError = (details) {
        _recordSanitizedCrash('FlutterError', details.exception, details.stack);
        if (kDebugMode) {
          FlutterError.presentError(details);
        }
      };
      PlatformDispatcher.instance.onError = (error, stack) {
        _recordSanitizedCrash('PlatformDispatcher', error, stack);
        return true;
      };
      if (Platform.isAndroid || Platform.isIOS) {
        // Resample asynchronous high-rate touch events (240Hz-720Hz) onto display
        // VSync timestamps so 120Hz/185Hz scrolling stays silky and jitter-free.
        GestureBinding.instance.resamplingEnabled = true;
      }
      _startProfileMeasurement();
      if (Platform.isAndroid) {
        LicenseRegistry.addLicense(() async* {
          yield const LicenseEntryWithLineBreaks(
            ['Google ML Kit Text Recognition'],
            'Bundled Chinese and Latin text-recognition models. ML Kit APIs and related models are subject to Google APIs and ML Kit Terms of Service, not a blanket Apache license.\nhttps://developers.google.com/ml-kit/terms\n\nImage/text processing occurs on-device; input images and recognized outputs are not sent to Google. The SDK may contact Google for updates/compatibility and send performance/utilization metrics. See the linked privacy terms.',
          );
        });
      }
      try {
        await LegacyDataMigration.migrateWindowsSupportDirIfNeeded();
      } catch (_) {
        // Migration errors must never prevent startup.
      }
      final settings = await AppSettings.load();
      if (Platform.isAndroid) {
        try {
          settings.lowMemoryDevice =
              await const MethodChannel('app.recording/system')
                  .invokeMethod<bool>('isLowRamDevice') ??
              false;
        } on PlatformException {
          // Keep the selected lightweight mode if the platform cannot report it.
        } on MissingPluginException {
          // Older platform implementations continue to work.
        }
      }
      final fs = await _openVault(settings);
      final server = VaultServer(fs);
      await server.start();
      // P0-4: temporary PDF copies orphaned by a crash are removed in the
      // background. Only the app's own temp directory is touched.
      unawaited(sweepStaleTemporaryPdfs().catchError((Object _) => 0));
      final library = LibraryController(VaultRepository(fs));
      final secrets = SecretStore();
      runApp(
        RecordingApp(
          settings: settings,
          library: library,
          server: server,
          secrets: secrets,
        ),
      );
    },
    (error, stack) {
      _recordSanitizedCrash('ZoneGuard', error, stack);
    },
  );
}

/// Explicitly enabled for local profile acceptance; compiled out in release.
void _startProfileMeasurement() {
  const configuredPath = String.fromEnvironment('RECORDING_TEST_FRAME_LOG');
  const requested = int.fromEnvironment(
    'RECORDING_TEST_FRAME_SECONDS',
    defaultValue: 45,
  );
  if (!kProfileMode) return;
  final path =
      Platform.environment['RECORDING_TEST_FRAME_LOG'] ?? configuredPath;
  if (path.isEmpty) return;
  final seconds =
      int.tryParse(
        Platform.environment['RECORDING_TEST_FRAME_SECONDS'] ?? '',
      ) ??
      requested;
  final frames = <Map<String, int>>[];
  void collect(List<ui.FrameTiming> batch) {
    for (final frame in batch) {
      if (frames.length >= 12000) return;
      frames.add({
        'wallUs': frame.timestampInMicroseconds(
          ui.FramePhase.rasterFinishWallTime,
        ),
        'buildUs': frame.buildDuration.inMicroseconds,
        'rasterUs': frame.rasterDuration.inMicroseconds,
        'totalUs': frame.totalSpan.inMicroseconds,
      });
    }
  }

  WidgetsBinding.instance.addTimingsCallback(collect);
  Timer(Duration(seconds: seconds.clamp(10, 120)), () async {
    WidgetsBinding.instance.removeTimingsCallback(collect);
    try {
      await File(path).writeAsString(jsonEncode({'frames': frames}));
    } catch (_) {
      // Profiling output is optional and must not affect normal interaction.
    }
  });
}

Future<VaultFs> _openVault(AppSettings settings) async {
  const testVault = String.fromEnvironment('RECORDING_TEST_VAULT_DIR');
  if (!kReleaseMode && testVault.isNotEmpty) {
    return DirectoryVaultFs(Directory(testVault));
  }
  if (Platform.isAndroid && settings.vaultUri.isNotEmpty) {
    final label = settings.vaultLabel.isEmpty
        ? "Selected folder"
        : settings.vaultLabel;
    try {
      final status = await const SafBridge().status(settings.vaultUri);
      if (status == 'ok') {
        settings.vaultAccessError = null;
        return SafVaultFs(uri: settings.vaultUri, labelText: label);
      }
      settings.vaultAccessError = status == 'revoked'
          ? "Access to folder \"$label\" has expired. Its files have not been deleted. Select it again in Settings. New records will not be written elsewhere before access is restored."
          : "Folder \"$label\" is currently unavailable. Files in the folder have not been deleted. Select it again in Settings. New records will not be written elsewhere before access is restored.";
    } catch (error) {
      settings.vaultAccessError =
          "Unable to check folder \"$label\": $error. Its files have not been deleted. New records will not be written elsewhere before access is restored.";
    }
    return UnavailableVaultFs(settings.vaultAccessError!, labelText: label);
  }
  late final String path;
  if (Platform.isAndroid) {
    path = await AppSettings.androidPrivateVaultPath();
    settings.vaultAccessError = null;
  } else if (settings.vaultPath.trim().isEmpty) {
    path = AppSettings.defaultVaultPath();
  } else {
    path = settings.vaultPath;
  }
  if (settings.vaultPath != path) {
    settings.vaultPath = path;
    try {
      await settings.save();
    } catch (_) {}
  }
  final root = Directory(path);
  try {
    await root.create(recursive: true);
    return DirectoryVaultFs(root);
  } catch (error) {
    settings.vaultAccessError =
        "Folder \"$path\" is currently unavailable: $error. Select another folder in Settings.";
    return UnavailableVaultFs(settings.vaultAccessError!, labelText: path);
  }
}

class RecordingApp extends StatefulWidget {
  const RecordingApp({
    super.key,
    required this.settings,
    required this.library,
    required this.server,
    required this.secrets,
  });

  final AppSettings settings;
  final LibraryController library;
  final VaultServer server;
  final SecretStore secrets;

  @override
  State<RecordingApp> createState() => _RecordingAppState();
}

class _RecordingAppState extends State<RecordingApp>
    with WidgetsBindingObserver {
  final _navigatorKey = GlobalKey<NavigatorState>();
  final _shellKey = GlobalKey<AppShellState>();
  late final AppHost _host;
  late ThemeMode _themeMode;
  late ThemeData _lightTheme;
  late ThemeData _darkTheme;
  String _cachedGlassEffects = '';
  String _cachedAccent = '';
  String _cachedAccentHex = '';
  String _cachedLanguage = '';
  double _cachedFontScale = 1.0;
  Timer? _legacyCleanupTimer;
  Timer? _autoVaultSyncTimer;
  Timer? _silentAgentTimer;
  static const _systemChannel = MethodChannel('app.recording/system');

  bool _syncThemeCache({bool force = false}) {
    final s = widget.settings;
    final nextMode = _modeOf(s.theme);
    final nextGlass = s.effectiveGlassEffects;
    final nextAccent = s.accent;
    final nextHex = s.accentHex;
    final nextLang = s.language;
    final nextScale = s.fontScale;

    final tokensChanged =
        force ||
        nextGlass != _cachedGlassEffects ||
        nextAccent != _cachedAccent ||
        nextHex != _cachedAccentHex;
    final anyChanged =
        tokensChanged ||
        nextMode != _themeMode ||
        nextLang != _cachedLanguage ||
        nextScale != _cachedFontScale;

    _themeMode = nextMode;
    _cachedGlassEffects = nextGlass;
    _cachedAccent = nextAccent;
    _cachedAccentHex = nextHex;
    _cachedLanguage = nextLang;
    _cachedFontScale = nextScale;

    if (tokensChanged) {
      _lightTheme = recordingTheme(
        Brightness.light,
        glassEffects: nextGlass,
        accent: nextAccent,
        accentHex: nextHex,
      );
      _darkTheme = recordingTheme(
        Brightness.dark,
        glassEffects: nextGlass,
        accent: nextAccent,
        accentHex: nextHex,
      );
    }

    final platformDark =
        WidgetsBinding.instance.platformDispatcher.platformBrightness ==
        Brightness.dark;
    final effectiveDark = switch (_themeMode) {
      ThemeMode.dark => true,
      ThemeMode.light => false,
      ThemeMode.system => platformDark,
    };
    DesktopWindowController.instance.syncWindowDarkMode(effectiveDark);
    return anyChanged;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (Platform.isAndroid || Platform.isWindows) {
      _systemChannel.setMethodCallHandler((call) async {
        if (call.method == 'onTrimMemory') {
          PaintingBinding.instance.imageCache.clear();
          PaintingBinding.instance.imageCache.clearLiveImages();
          clearBookCoverImageCache();
          unawaited(
            LocalLlmRuntimeManager.instance
                .handleMemoryPressure()
                .catchError((Object _) {}),
          );
        } else if (call.method == 'onWebViewRenderProcessGone') {
          final args = call.arguments;
          final didCrash = args is Map && args['didCrash'] == true;
          EditorView.notifyAndroidRenderProcessGone(didCrash: didCrash);
        } else if (call.method == 'onDisplayChanged') {
          DisplayRefreshService.instance.handleNativeDisplayChanged(
            call.arguments,
          );
        }
      });
    }
    _syncThemeCache(force: true);
    _host = AppHost(
      library: widget.library,
      openAi: _openAi,
      themeMode: _themeMode,
      setThemeMode: (mode) {
        if (mounted && _themeMode != mode) {
          setState(() => _themeMode = mode);
        }
      },
      onAppearanceChangedImmediate: () {
        if (mounted && _syncThemeCache()) {
          setState(() {});
        }
      },
      settings: widget.settings,
      secrets: widget.secrets,
      server: widget.server,
      onSettingsChanged: () async {
        _host.cloudMirrorIfInitialized?.notifySettingsChanged();
        await _host.pureCloudSyncIfInitialized?.notifyAppearanceChanged();
        if (mounted) {
          _syncThemeCache();
          setState(() {});
        }
      },
    );
    unawaited(
      DisplayRefreshService.instance.ensureMaxRefreshRate().catchError(
        (Object _) => const DisplayRefreshSnapshot(),
      ),
    );
    unawaited(_bootstrapStartup());
  }

  Future<void> _bootstrapStartup() async {
    try {
      // Give the home Books list exclusive first access to the serial Android
      // SAF / filesystem queue before starting secondary background tasks.
      await widget.library.refresh();
      if (mounted && widget.settings.librarySortMode == 'name' &&
          await widget.library.preserveNamedShelf()) {
        widget.settings.librarySortMode = 'manual';
        await widget.settings.save();
      }
    } catch (_) {
      // Errors are surfaced through LibraryController.error.
    }
    if (!mounted) return;
    _host.initializeFocus();
    _host.cloudMirror.onAppStarted();
    _host.pureCloudSync.rebindVaultIfNeeded();
    unawaited(widget.server.warmEditor().catchError((Object _) {}));
    unawaited(LocalModelManager.instance.refresh().catchError((Object _) {}));
    final screenshotRoute =
        Platform.environment['PURENOTE_SCREENSHOT_ROUTE']?.trim() ?? '';
    if (screenshotRoute == 'settings' ||
        screenshotRoute == 'settings_switch_dark') {
      unawaited(() async {
        await Future<void>.delayed(const Duration(milliseconds: 350));
        final nav = _navigatorKey.currentState;
        if (!mounted || nav == null) return;
        unawaited(
          nav.push(
            MaterialPageRoute<void>(
              builder: (_) => SettingsPage(host: _host),
            ),
          ),
        );
        if (screenshotRoute == 'settings_switch_dark') {
          await Future<void>.delayed(const Duration(milliseconds: 550));
          if (!mounted) return;
          widget.settings.theme = 'dark';
          _host.notifyAppearanceImmediate();
          unawaited(_host.persistAppearanceInBackground());
        }
      }());
    }
    _legacyCleanupTimer?.cancel();
    _legacyCleanupTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted) return;
      unawaited(
        LegacyKbCleanupService.cleanSilently(
          fs: widget.library.repo.fs,
          settings: widget.settings,
        ).catchError((Object _) => const LegacyKbCleanupReport()),
      );
    });
    _autoVaultSyncTimer?.cancel();
    _autoVaultSyncTimer = Timer(const Duration(milliseconds: 1200), () {
      if (!mounted) return;
      unawaited(_host.pureCloudSync.start().catchError((Object _) {}));
    });
    _silentAgentTimer?.cancel();
    _silentAgentTimer = Timer(const Duration(milliseconds: 900), () {
      if (!mounted) return;
      if (Platform.environment.containsKey('FLUTTER_TEST')) return;
      unawaited(
        _host.agentAccounts
            .initialize(
              probeLocalClis: true,
              startSilentBridge: widget.settings.silentAutoConnectDesktopAgents,
            )
            .catchError((Object _) {}),
      );
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    final isDesktop =
        Platform.isWindows || Platform.isMacOS || Platform.isLinux;
    if (state == AppLifecycleState.resumed) {
      unawaited(widget.server.ensureRunning().catchError((Object _) {}));
      unawaited(
        DisplayRefreshService.instance.ensureMaxRefreshRate().catchError(
          (Object _) => const DisplayRefreshSnapshot(),
        ),
      );
      _host.pureCloudSyncIfInitialized?.onAppResumed();
      _host.cloudMirrorIfInitialized?.onAppResumed();
      if (widget.settings.silentAutoConnectDesktopAgents &&
          !Platform.environment.containsKey('FLUTTER_TEST')) {
        unawaited(
          _host.agentAccounts.startSilentConnection().catchError((Object _) {}),
        );
      }
    } else if (state == AppLifecycleState.inactive) {
      _host.cloudMirrorIfInitialized?.onAppPaused();
      if (isDesktop) {
        _host.pureCloudSyncIfInitialized?.flushPendingLocalChanges();
      }
    } else if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _host.cloudMirrorIfInitialized?.onAppPaused();
      if (isDesktop) {
        // Keep desktop watch/poll active when minimized or unfocused so notes
        // pushed from mobile appear immediately without waiting for re-focus.
        _host.pureCloudSyncIfInitialized?.flushPendingLocalChanges();
      } else if (state == AppLifecycleState.paused) {
        _host.pureCloudSyncIfInitialized?.onAppPaused();
      }
    }
  }

  @override
  void didHaveMemoryPressure() {
    super.didHaveMemoryPressure();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearBookCoverImageCache();
    unawaited(
      LocalLlmRuntimeManager.instance
          .handleMemoryPressure()
          .catchError((Object _) {}),
    );
  }

  @override
  void dispose() {
    _legacyCleanupTimer?.cancel();
    _legacyCleanupTimer = null;
    _autoVaultSyncTimer?.cancel();
    _autoVaultSyncTimer = null;
    _silentAgentTimer?.cancel();
    _silentAgentTimer = null;
    WidgetsBinding.instance.removeObserver(this);
    if (Platform.isAndroid || Platform.isWindows) {
      _systemChannel.setMethodCallHandler(null);
    }
    _host.dispose();
    widget.server.stop();
    widget.library.dispose();
    super.dispose();
  }

  ThemeMode _modeOf(String theme) {
    return switch (theme) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  void _openAi() {
    final context = _navigatorKey.currentContext;
    if (context == null) return;
    if (!widget.settings.aiEnabled) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: UiText("AI is disabled. Enable it in Settings."),
        ),
      );
      return;
    }
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final covered = _navigatorKey.currentState?.canPop() ?? false;
    // A pushed editor covers the shell. Keep AI above that route so a Note
    // can still insert the answer.
    if (covered && wide) {
      showDialog<void>(
        context: context,
        barrierColor: Colors.black.withValues(alpha: 0.14),
        builder: (dialogContext) => Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          shape: const RoundedRectangleBorder(),
          alignment: Alignment.centerRight,
          insetPadding: const EdgeInsets.fromLTRB(24, 10, 10, 10),
          child: SizedBox(
            width: 452,
            height: MediaQuery.sizeOf(dialogContext).height - 20,
            child: PureCloudOpticalSurface(
              radius: 26,
              elevated: true,
              child: AiPanel(
                host: _host,
                onClose: () => Navigator.pop(dialogContext),
              ),
            ),
          ),
        ),
      );
      return;
    }
    if (covered) {
      Widget? sheet;
      showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        elevation: 0,
        shape: const RoundedRectangleBorder(),
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: false,
        constraints: const BoxConstraints(maxWidth: 600),
        builder: (sheetContext) => sheet ??= AiKeyboardSheet(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
            child: PureCloudOpticalSurface(
              radius: 26,
              elevated: true,
              child: AiPanel(
                host: _host,
                onClose: () => Navigator.pop(sheetContext),
              ),
            ),
          ),
        ),
      );
      return;
    }
    _shellKey.currentState?.showAssistant();
  }

  @override
  void didChangePlatformBrightness() {
    super.didChangePlatformBrightness();
    if (_themeMode == ThemeMode.system) {
      final isDark =
          WidgetsBinding.instance.platformDispatcher.platformBrightness ==
          Brightness.dark;
      DesktopWindowController.instance.syncWindowDarkMode(isDark);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navigatorKey,
      title: 'PureNote',
      debugShowCheckedModeBanner: false,
      themeAnimationDuration: Duration.zero,
      builder: (context, child) {
        final routeOverlay = recordingSystemOverlayStyle(
          Theme.of(context).brightness,
        );
        final framed = DesktopWindowTopResizeStrip(
          child: child ?? const SizedBox.shrink(),
        );
        final screenshotOut = kIsWeb
            ? ''
            : (Platform.environment['PURENOTE_SCREENSHOT_OUT']?.trim() ?? '');
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: routeOverlay,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: RecordingTextScaler(
                MediaQuery.textScalerOf(context),
                widget.settings.fontScale,
              ),
            ),
            child: screenshotOut.isEmpty
                ? framed
                : _DesktopWindowFrameCapture(
                    outputPath: screenshotOut,
                    child: framed,
                  ),
          ),
        );
      },
      locale: switch (widget.settings.language) {
        'en' => const Locale('en'),
        'zh' => const Locale('zh', 'CN'),
        _ => null,
      },
      supportedLocales: const [Locale('en'), Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: _lightTheme,
      darkTheme: _darkTheme,
      themeMode: _themeMode,
      scrollBehavior: const _PureNoteScrollBehavior(),
      home: AppShell(
        key: _shellKey,
        library: widget.library,
        host: _host,
      ),
    );
  }
}

/// 允许触屏、鼠标与触控板拖拽，确保双端丝滑下拉刷新同步
class _PureNoteScrollBehavior extends MaterialScrollBehavior {
  const _PureNoteScrollBehavior();

  @override
  Set<ui.PointerDeviceKind> get dragDevices => const {
    ui.PointerDeviceKind.touch,
    ui.PointerDeviceKind.mouse,
    ui.PointerDeviceKind.trackpad,
    ui.PointerDeviceKind.stylus,
    ui.PointerDeviceKind.unknown,
  };
}

class _DesktopWindowFrameCapture extends StatefulWidget {
  const _DesktopWindowFrameCapture({
    required this.outputPath,
    required this.child,
  });

  final String outputPath;
  final Widget child;

  @override
  State<_DesktopWindowFrameCapture> createState() =>
      _DesktopWindowFrameCaptureState();
}

class _DesktopWindowFrameCaptureState
    extends State<_DesktopWindowFrameCapture> {
  final GlobalKey _boundaryKey = GlobalKey();
  bool _captured = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_captureWhenSettled());
    });
  }

  Future<void> _captureWhenSettled() async {
    await Future<void>.delayed(const Duration(milliseconds: 1600));
    if (!mounted || _captured) return;
    WidgetsBinding.instance.scheduleFrame();
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || _captured) return;
    final boundary = _boundaryKey.currentContext?.findRenderObject()
        as RenderRepaintBoundary?;
    if (boundary == null) return;
    _captured = true;
    final dpr = View.of(context).devicePixelRatio.clamp(1.0, 2.5);
    final image = await boundary.toImage(pixelRatio: dpr);
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return;
      final bytes = byteData.buffer.asUint8List();
      final outFile = File(widget.outputPath);
      await outFile.parent.create(recursive: true);
      final tmpFile = File('${widget.outputPath}.tmp');
      await tmpFile.writeAsBytes(bytes, flush: true);
      if (await outFile.exists()) {
        await outFile.delete();
      }
      await tmpFile.rename(outFile.path);
    } finally {
      image.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      key: _boundaryKey,
      child: widget.child,
    );
  }
}
