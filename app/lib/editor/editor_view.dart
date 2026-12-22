import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_windows/webview_windows.dart' as win;

import '../l10n/ui_text.dart';

class EditorHandle {
  Future<void> Function(String script)? run;
  Future<void> Function(String script)? eval;
  Future<String> Function(String expression)? read;
  Future<String> Function()? readHtml;
  Future<void> Function()? releaseNativeFocus;
  Future<void> Function({bool hideKeyboard})? dismissNativeSelection;
  bool ready = false;
  bool nativeBoundsParked = false;
}

class EditorMessage {
  const EditorMessage(this.type, this.data);
  final String type;
  final Map<String, dynamic> data;
}

class EditorView extends StatefulWidget {
  const EditorView({
    super.key,
    required this.url,
    required this.handle,
    required this.onMessage,
  });

  static final StreamController<bool> _androidRenderProcessGone =
      StreamController<bool>.broadcast();

  /// Called by [RecordingApp] when Android reports that the WebView sandboxed
  /// renderer process crashed or was reclaimed by the OS.
  static void notifyAndroidRenderProcessGone({bool didCrash = false}) {
    if (!_androidRenderProcessGone.isClosed) {
      _androidRenderProcessGone.add(didCrash);
    }
  }

  final String url;
  final EditorHandle handle;
  final ValueChanged<EditorMessage> onMessage;

  @override
  State<EditorView> createState() => _EditorViewState();
}

class _EditorViewState extends State<EditorView> {
  static const _systemChannel = MethodChannel('app.recording/system');
  final _webviewBoxKey = GlobalKey();
  WebViewController? _mobile;
  win.WebviewController? _windows;
  StreamSubscription<dynamic>? _messages;
  StreamSubscription<win.LoadingState>? _loading;
  StreamSubscription<bool>? _renderProcessGoneSub;
  var _mobileViewGeneration = 0;
  var _failed = false;
  var _surfaceReady = false;
  var _probing = false;
  var _routeCurrent = true;
  var _boundsSyncScheduled = false;
  (Size, Offset, double)? _lastParkedGeometry;
  var _language = 'en';
  var _editorTheme = 'light';
  var _pendingThemeSync = false;
  var _themeSyncScheduled = false;
  var _lastAndroidHasSelection = false;
  String? _failedDetail;

  static String _parseThemeFromUrl(String url) =>
      url.contains('theme=dark') ? 'dark' : 'light';

  @override
  void initState() {
    super.initState();
    _editorTheme = _parseThemeFromUrl(widget.url);
    if (Platform.isWindows) {
      _startWindows();
    } else {
      _renderProcessGoneSub = EditorView._androidRenderProcessGone.stream
          .listen((_) => _recoverMobileWebView());
      _startMobile();
    }
  }

  @override
  void didUpdateWidget(covariant EditorView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextTheme = _parseThemeFromUrl(widget.url);
    if (nextTheme != _editorTheme) {
      _editorTheme = nextTheme;
      _pendingThemeSync = true;
      if (_routeCurrent) {
        _scheduleDeferredThemeSync();
      }
    }
  }

  void _scheduleDeferredThemeSync() {
    if (_themeSyncScheduled || !_pendingThemeSync) return;
    _themeSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _themeSyncScheduled = false;
      if (!mounted || !_pendingThemeSync || !_routeCurrent) return;
      _pendingThemeSync = false;
      unawaited(_syncThemeAsync());
    });
  }

  Future<void> _syncThemeAsync() async {
    final dark = _editorTheme == 'dark';
    final script =
        'if (window.recordingEditor && window.recordingEditor.theme) { '
        'window.recordingEditor.theme(${jsonEncode(_editorTheme)}); '
        '} else { '
        'document.documentElement.dataset.theme = ${jsonEncode(_editorTheme)}; '
        '}';
    try {
      if (Platform.isWindows) {
        final ctrl = _windows;
        if (ctrl != null && ctrl.value.isInitialized) {
          await ctrl.setBackgroundColor(
            dark ? const Color(0xFF141414) : const Color(0xFFFFFFFF),
          );
          if (widget.handle.ready) {
            await ctrl.executeScript(script);
          }
        }
      } else {
        final ctrl = _mobile;
        if (ctrl != null && widget.handle.ready) {
          await ctrl.runJavaScript(script);
        }
      }
    } catch (_) {
      // Ignore if platform view is detaching during a rapid route/theme transition.
    }
  }

  void _recoverMobileWebView() {
    if (!mounted || Platform.isWindows) return;
    _probing = false;
    _failed = false;
    _failedDetail = null;
    widget.handle.ready = false;
    _mobile = null;
    _mobileViewGeneration++;
    _startMobile();
    widget.onMessage(const EditorMessage('renderer-recovered', {}));
    if (mounted) setState(() {});
  }

  void _installAndroidCrashGuard() {
    if (!Platform.isAndroid || !mounted) return;
    unawaited(
      _systemChannel
          .invokeMethod<void>('installWebViewCrashGuard')
          .catchError((Object _) {}),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = Localizations.localeOf(context).languageCode == 'zh'
        ? 'zh-CN'
        : 'en';
    if (_language != next) {
      _language = next;
      if (widget.handle.ready) unawaited(_syncLanguage());
    }
    final isCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    final parked = !isCurrent;
    if (_routeCurrent != isCurrent || widget.handle.nativeBoundsParked != parked) {
      _routeCurrent = isCurrent;
      widget.handle.nativeBoundsParked = parked;
      if (isCurrent && _pendingThemeSync) {
        _scheduleDeferredThemeSync();
      }
      if (Platform.isWindows) {
        if (!isCurrent) {
          _lastParkedGeometry = null;
          unawaited(
            win.WebviewController.releaseFocus().catchError((Object _) {}),
          );
        }
        _scheduleNativeBoundsSync();
      }
    }
  }

  void _scheduleNativeBoundsSync() {
    if (_boundsSyncScheduled || !Platform.isWindows) return;
    _boundsSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback(_maintainNativeBounds);
  }

  void _maintainNativeBounds(Duration _) {
    _boundsSyncScheduled = false;
    if (!mounted || !Platform.isWindows) return;
    if (!_routeCurrent) {
      // Keep watching geometry only while a modal route/dialog covers the
      // editor; stops immediately once _routeCurrent returns true.
      _scheduleNativeBoundsSync();
    }
    final controller = _windows;
    if (controller == null || !controller.value.isInitialized) return;
    final box =
        _webviewBoxKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || box.size.isEmpty) return;
    final size = box.size;
    final screenOffset = box.localToGlobal(Offset.zero);
    final dpr = View.of(context).devicePixelRatio;
    if (_routeCurrent) {
      _lastParkedGeometry = null;
      unawaited(
        controller
            .setSize(size, scaleFactor: dpr, offset: screenOffset)
            .catchError((Object _) {}),
      );
      return;
    }
    final current = (size, screenOffset, dpr);
    if (_lastParkedGeometry == current) return;
    _lastParkedGeometry = current;
    // Queue behind win.Webview._reportSurfaceGeometry (which awaits
    // controller.ready) so offscreen parking always wins in channel order.
    unawaited(() async {
      try {
        await controller.ready;
        await Future<void>.delayed(Duration.zero);
        if (!mounted || _routeCurrent || !controller.value.isInitialized) return;
        await controller.setSize(
          size,
          scaleFactor: dpr,
          offset: const Offset(-32000, -32000),
        );
      } catch (_) {}
    }());
  }

  Future<void> _syncLanguage() async {
    final placeholder = _language == 'zh-CN' ? '开始记录' : 'Start writing';
    final script =
        'document.documentElement.lang = ${jsonEncode(_language)}; '
        'if (window.recordingEditor && window.recordingEditor.setContextMenuEnabled) { '
        'window.recordingEditor.setContextMenuEnabled(${Platform.isWindows || Platform.isLinux || Platform.isMacOS}); '
        '} '
        'document.querySelectorAll("[data-placeholder]").forEach((node) => '
        'node.setAttribute("data-placeholder", ${jsonEncode(placeholder)}));';
    try {
      if (Platform.isWindows) {
        await _windows?.executeScript(script);
      } else {
        await _mobile?.runJavaScript(script);
      }
    } catch (_) {
      // The platform view may be closing during a locale change.
    }
  }

  @override
  void dispose() {
    _renderProcessGoneSub?.cancel();
    _renderProcessGoneSub = null;
    _messages?.cancel();
    _loading?.cancel();
    final windows = _windows;
    _windows = null;
    try {
      windows?.dispose();
    } catch (_) {}
    widget.handle.ready = false;
    widget.handle.nativeBoundsParked = false;
    widget.handle.run = null;
    widget.handle.eval = null;
    widget.handle.read = null;
    widget.handle.readHtml = null;
    widget.handle.releaseNativeFocus = null;
    widget.handle.dismissNativeSelection = null;
    // Do not issue asynchronous loadHtmlString/setNavigationDelegate calls
    // after dispose: Android WebViewPlatformView is already tearing down and
    // mutating a destroying WebView races with Chromium native teardown.
    if (Platform.isAndroid) {
      unawaited(
        _systemChannel
            .invokeMethod<void>('setWebViewSelectionMenuGuard', {
              'enabled': false,
              'hasSelection': false,
            })
            .catchError((Object _) {}),
      );
    }
    _mobile = null;
    super.dispose();
  }

  void _startMobile() {
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0x00000000))
      ..addJavaScriptChannel(
        'RecordingBridge',
        onMessageReceived: (message) {
          _emitPayload(message.message);
        },
      );
    _mobile = controller;
    widget.handle.run = (script) async {
      if (_routeCurrent) {
        FocusManager.instance.primaryFocus?.unfocus();
      }
      await controller.runJavaScript(script);
    };
    widget.handle.eval = (script) => controller.runJavaScript(script);
    widget.handle.releaseNativeFocus = () async {
      if (Platform.isAndroid) {
        try {
          await _systemChannel.invokeMethod<void>('clearWebViewFocus');
        } catch (_) {}
      }
    };
    widget.handle.dismissNativeSelection = ({bool hideKeyboard = true}) async {
      if (Platform.isAndroid) {
        try {
          await _systemChannel.invokeMethod<void>(
            'dismissWebViewSelection',
            {'hideKeyboard': hideKeyboard},
          );
        } catch (_) {}
      }
    };
    widget.handle.read = (expression) async {
      final raw = await controller.runJavaScriptReturningResult(expression);
      return _unwrap(raw);
    };
    widget.handle.readHtml = () {
      final read = widget.handle.read;
      if (read == null) return Future<String>.value('');
      return read('window.recordingEditor.getHtml()');
    };
    controller.setNavigationDelegate(
      NavigationDelegate(
        onPageStarted: (_) => _installAndroidCrashGuard(),
        onPageFinished: (_) {
          _installAndroidCrashGuard();
          _announceReady(
            () => controller.runJavaScriptReturningResult(
              'Boolean(window.recordingEditor)',
            ),
          );
        },
        onWebResourceError: (error) {
          if (error.isForMainFrame == true) _fail(null);
        },
      ),
    );
    controller.loadRequest(Uri.parse(widget.url));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(_mobile, controller)) {
        _installAndroidCrashGuard();
        if (Platform.isAndroid) {
          unawaited(
            _systemChannel
                .invokeMethod<void>('setWebViewSelectionMenuGuard', {
                  'enabled': true,
                  'hasSelection': false,
                })
                .catchError((Object _) {}),
          );
        }
      }
    });
  }

  Future<void> _startWindows() async {
    final controller = win.WebviewController();
    _windows = controller;
    widget.handle.eval = (script) async {
      await controller.executeScript(script);
    };
    widget.handle.releaseNativeFocus = () =>
        win.WebviewController.releaseFocus();
    widget.handle.dismissNativeSelection = ({bool hideKeyboard = true}) =>
        win.WebviewController.releaseFocus();
    widget.handle.run = (script) async {
      // DOM focus alone cannot hand keyboard input back from a Flutter button
      // or TextField to the native WebView2 surface. Run the editor command
      // first so MoveFocus(PROGRAMMATIC) cannot perturb the cached selection
      // or caret, then hand Win32 keyboard focus back to WebView2 (only when
      // no modal dialog/sheet/menu route is covering the editor).
      if (_routeCurrent) {
        FocusManager.instance.primaryFocus?.unfocus();
      }
      await controller.executeScript(script);
      if (_routeCurrent) {
        await controller.focus();
      }
    };
    widget.handle.read = (expression) async {
      final raw = await controller.executeScript(expression);
      if (raw == null) return '';
      return raw is String ? raw : raw.toString();
    };
    widget.handle.readHtml = () {
      final read = widget.handle.read;
      if (read == null) return Future<String>.value('');
      return read('window.recordingEditor.getHtml()');
    };
    try {
      await controller.initialize();
      final dark = _editorTheme == 'dark';
      await controller.setBackgroundColor(
        dark ? const Color(0xFF141414) : const Color(0xFFFFFFFF),
      );
      await controller.addScriptToExecuteOnDocumentCreated(_bridgeScript);
      _messages = controller.webMessage.listen(_emitPayload);
      _loading = controller.loadingState.listen((state) {
        if (state == win.LoadingState.navigationCompleted) {
          _announceReady(
            () => controller.executeScript('Boolean(window.recordingEditor)'),
          );
        }
      });
      if (!mounted) return;
      setState(() => _surfaceReady = true);
      if (!_routeCurrent) _scheduleNativeBoundsSync();
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted || !identical(_windows, controller)) return;
        try {
          await controller.loadUrl(widget.url);
        } catch (error) {
          _fail('$error');
        }
      });
    } catch (error) {
      _fail('$error');
    }
  }

  void _emitPayload(dynamic message) {
    if (!mounted) return;
    dynamic decoded = message;
    if (decoded is String) {
      try {
        decoded = jsonDecode(decoded);
      } catch (_) {
        return;
      }
    }
    if (decoded is! Map) return;
    final map = Map<String, dynamic>.from(decoded);
    if (map['type'] == 'ready') {
      widget.handle.ready = true;
      unawaited(_syncLanguage());
    } else if (map['type'] == 'state' && Platform.isAndroid) {
      final hasSel = '${map['selection'] ?? ''}'.trim().isNotEmpty;
      if (_lastAndroidHasSelection != hasSel) {
        _lastAndroidHasSelection = hasSel;
        unawaited(
          _systemChannel
              .invokeMethod<void>('setWebViewSelectionMenuGuard', {
                'enabled': true,
                'hasSelection': hasSel,
              })
              .catchError((Object _) {}),
        );
      }
    }
    widget.onMessage(EditorMessage('${map['type']}', map));
  }

  Future<void> _announceReady(Future<Object?> Function() probe) async {
    if (_probing || widget.handle.ready) return;
    _probing = true;
    for (var i = 0; i < 40; i++) {
      if (!mounted) return;
      try {
        final raw = await probe();
        if (raw == true || raw.toString() == 'true') {
          widget.handle.ready = true;
          unawaited(_syncLanguage());
          _probing = false;
          if (mounted) setState(() {});
          return;
        }
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    _probing = false;
    _fail(null);
  }

  void _fail(String? detail) {
    if (!mounted) return;
    setState(() {
      _failed = true;
      if (detail != null && detail.isNotEmpty) {
        _failedDetail = detail;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      final header = uiLabel(
        context,
        "Visual editor did not start. Close this page and retry. Saved files remain unchanged.",
      );
      final message = _failedDetail == null || _failedDetail!.isEmpty
          ? header
          : '$header\n$_failedDetail';
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Center(child: Text(message, textAlign: TextAlign.center)),
      );
    }
    if (Platform.isWindows) {
      final controller = _windows;
      if (!_surfaceReady || controller == null) return const SizedBox.expand();
      return SizedBox.expand(
        key: _webviewBoxKey,
        child: win.Webview(controller),
      );
    }
    return WebViewWidget(
      key: ValueKey('mobile-editor-webview-$_mobileViewGeneration'),
      controller: _mobile!,
    );
  }
}

const _bridgeScript = '''
window.RecordingBridge = window.RecordingBridge || {
  postMessage: function (message) {
    if (!(window.chrome && window.chrome.webview)) return;
    try { window.chrome.webview.postMessage(JSON.parse(message)); }
    catch (e) { window.chrome.webview.postMessage(String(message)); }
  }
};
''';

String _unwrap(Object raw) {
  final text = raw.toString();
  if (text.startsWith('"') && text.endsWith('"')) {
    try {
      return jsonDecode(text) as String;
    } catch (_) {
      return text;
    }
  }
  return text;
}
