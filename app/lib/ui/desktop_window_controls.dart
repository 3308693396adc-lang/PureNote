import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, kIsWeb;
import 'package:flutter/gestures.dart' show kPrimaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodCall, MethodChannel;

import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';

/// Windows 桌面端原生无边框窗口控制桥接服务（零外部 CMake 插件依赖）。
class DesktopWindowController {
  DesktopWindowController({
    MethodChannel? windowChannel,
    MethodChannel? systemChannel,
    this.invokeWindowOverride,
    this.isDesktopOverride,
  }) : _windowChannel =
           windowChannel ?? const MethodChannel('app.recording/window'),
       _systemChannel =
           systemChannel ?? const MethodChannel('app.recording/system');

  static final DesktopWindowController instance = DesktopWindowController();

  /// 测试专用覆盖开关：默认 `flutter test` 环境隐藏桌面窗口控制按钮以避免影响移动端尺寸用例；
  /// 在桌面窗口专项回归测试中置为 `true` 即可完整验证按钮布局与交互流水。
  static bool? debugEnableForTest;

  final MethodChannel _windowChannel;
  final MethodChannel _systemChannel;
  final Future<Object?> Function(String method, [Object? arguments])?
  invokeWindowOverride;
  final bool? isDesktopOverride;

  final ValueNotifier<bool> _maximized = ValueNotifier<bool>(false);
  bool _initialized = false;

  ValueListenable<bool> get isMaximizedListenable => _maximized;
  bool get isMaximized => _maximized.value;

  bool get isAvailable {
    if (isDesktopOverride != null) return isDesktopOverride!;
    if (debugEnableForTest != null) return debugEnableForTest!;
    if (kIsWeb) return false;
    if (!Platform.isWindows) return false;
    if (Platform.environment.containsKey('FLUTTER_TEST')) return false;
    return true;
  }

  void ensureInitialized() {
    if (_initialized || !isAvailable) return;
    _initialized = true;
    if (invokeWindowOverride == null) {
      _windowChannel.setMethodCallHandler(_handleNativeCall);
    }
    unawaited(refreshMaximizedState());
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onWindowMaximizedChanged') {
      final arg = call.arguments;
      if (arg is bool) {
        _maximized.value = arg;
      } else if (arg is Map && arg['maximized'] is bool) {
        _maximized.value = arg['maximized'] as bool;
      }
    }
    return null;
  }

  Future<Object?> _invoke(String method, [Object? arguments]) async {
    if (!isAvailable) return null;
    try {
      if (invokeWindowOverride != null) {
        return await invokeWindowOverride!(method, arguments);
      }
      return await _windowChannel.invokeMethod<Object?>(method, arguments);
    } catch (_) {
      return null;
    }
  }

  Future<bool> refreshMaximizedState() async {
    final res = await _invoke('isMaximized');
    if (res is bool) {
      _maximized.value = res;
    }
    return _maximized.value;
  }

  Future<void> minimize() async {
    await _invoke('minimize');
  }

  Future<void> toggleMaximize() async {
    final res = await _invoke('toggleMaximize');
    if (res is bool) {
      _maximized.value = res;
    } else {
      await refreshMaximizedState();
    }
  }

  Future<void> close() async {
    await _invoke('close');
  }

  Future<void> startDrag() async {
    await _invoke('startDrag');
  }

  Future<void> startResizeTop() async {
    if (_maximized.value) return;
    await _invoke('startResize', const <String, Object>{'hitCode': 12});
  }

  Future<void> startResize(int hitCode) async {
    if (_maximized.value) return;
    await _invoke('startResize', <String, Object>{'hitCode': hitCode});
  }

  void syncWindowDarkMode(bool isDark) {
    if (kIsWeb || !Platform.isWindows) return;
    if (Platform.environment.containsKey('FLUTTER_TEST') &&
        debugEnableForTest != true) {
      return;
    }
    unawaited(
      _systemChannel
          .invokeMethod<void>('setWindowDarkMode', <String, Object>{
            'dark': isDark,
          })
          .catchError((Object _) {}),
    );
  }

  void setMaximizedForTest(bool value) {
    _maximized.value = value;
  }

  void resetForTest() {
    _initialized = false;
    _maximized.value = false;
  }
}

/// 顶栏空白区域窗口拖拽与双击最大化/还原包装器：
/// 子级按钮自身的手势识别器在竞技场中优先胜出，仅当点击或拖拽纯空白区域时触发窗口移动或最大化。
class DesktopTitleBarDragRegion extends StatelessWidget {
  const DesktopTitleBarDragRegion({
    super.key,
    this.child,
    this.controller,
  });

  final Widget? child;
  final DesktopWindowController? controller;

  @override
  Widget build(BuildContext context) {
    final ctrl = controller ?? DesktopWindowController.instance;
    if (!ctrl.isAvailable) {
      return child ?? const SizedBox.shrink();
    }
    ctrl.ensureInitialized();
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => unawaited(ctrl.startDrag()),
      onDoubleTap: () => unawaited(ctrl.toggleMaximize()),
      child: child ?? const SizedBox.expand(),
    );
  }
}

/// 窗口四周 5dp 透明 8 向缩放热区（仅在 Windows 未最大化状态激活）。
class DesktopWindowTopResizeStrip extends StatelessWidget {
  const DesktopWindowTopResizeStrip({
    super.key,
    required this.child,
    this.controller,
  });

  final Widget child;
  final DesktopWindowController? controller;

  static const int _htLeft = 10;
  static const int _htRight = 11;
  static const int _htTop = 12;
  static const int _htTopLeft = 13;
  static const int _htTopRight = 14;
  static const int _htBottom = 15;
  static const int _htBottomLeft = 16;
  static const int _htBottomRight = 17;

  Widget _edgeZone({
    required DesktopWindowController ctrl,
    required MouseCursor cursor,
    required int hitCode,
    double? left,
    double? right,
    double? top,
    double? bottom,
    double? width,
    double? height,
  }) {
    return Positioned(
      left: left,
      right: right,
      top: top,
      bottom: bottom,
      width: width,
      height: height,
      child: MouseRegion(
        cursor: cursor,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) {
            if (event.buttons == kPrimaryMouseButton) {
              unawaited(ctrl.startResize(hitCode));
            }
          },
          child: const SizedBox.expand(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = controller ?? DesktopWindowController.instance;
    if (!ctrl.isAvailable) return child;
    ctrl.ensureInitialized();
    const edge = 5.0;
    const corner = 10.0;
    return ValueListenableBuilder<bool>(
      valueListenable: ctrl.isMaximizedListenable,
      builder: (context, maximized, body) {
        if (maximized) return body!;
        return Stack(
          fit: StackFit.expand,
          children: [
            body!,
            _edgeZone(
              ctrl: ctrl,
              cursor: SystemMouseCursors.resizeUpDown,
              hitCode: _htTop,
              top: 0,
              left: corner,
              right: corner,
              height: edge,
            ),
            _edgeZone(
              ctrl: ctrl,
              cursor: SystemMouseCursors.resizeUpDown,
              hitCode: _htBottom,
              bottom: 0,
              left: corner,
              right: corner,
              height: edge,
            ),
            _edgeZone(
              ctrl: ctrl,
              cursor: SystemMouseCursors.resizeLeftRight,
              hitCode: _htLeft,
              left: 0,
              top: corner,
              bottom: corner,
              width: edge,
            ),
            _edgeZone(
              ctrl: ctrl,
              cursor: SystemMouseCursors.resizeLeftRight,
              hitCode: _htRight,
              right: 0,
              top: corner,
              bottom: corner,
              width: edge,
            ),
            _edgeZone(
              ctrl: ctrl,
              cursor: SystemMouseCursors.resizeUpLeftDownRight,
              hitCode: _htTopLeft,
              left: 0,
              top: 0,
              width: corner,
              height: corner,
            ),
            _edgeZone(
              ctrl: ctrl,
              cursor: SystemMouseCursors.resizeUpRightDownLeft,
              hitCode: _htTopRight,
              right: 0,
              top: 0,
              width: corner,
              height: corner,
            ),
            _edgeZone(
              ctrl: ctrl,
              cursor: SystemMouseCursors.resizeUpRightDownLeft,
              hitCode: _htBottomLeft,
              left: 0,
              bottom: 0,
              width: corner,
              height: corner,
            ),
            _edgeZone(
              ctrl: ctrl,
              cursor: SystemMouseCursors.resizeUpLeftDownRight,
              hitCode: _htBottomRight,
              right: 0,
              bottom: 0,
              width: corner,
              height: corner,
            ),
          ],
        );
      },
      child: child,
    );
  }
}

/// 桌面端右上角一体化内嵌窗口控制栏（`— □ ×`，100% 对齐 PureCloud 家族规范）：
/// - 左侧 1px 柔和竖向分割线（`ml: 4dp, pl: 6dp`，浅 `#2482A5DC` / 深 `#14FFFFFF`）；
/// - 三枚按钮间距 `2dp`，标准 `34×34dp`（紧凑 `32×32dp`），圆角 `12dp`；
/// - 图标尺寸：最小化 `14dp`、最大化/还原 `12dp`（同步双框态）、关闭 `16dp`
///   （Hover 玫红底 `#F43F5E` + 纯白图标，按压 `scale(0.92)`）；
/// - Android 与非桌面环境自动隐藏为零尺寸。
class DesktopWindowControls extends StatelessWidget {
  const DesktopWindowControls({
    super.key,
    this.compact = false,
    this.inAppBar = false,
    this.controller,
  });

  final bool compact;
  final bool inAppBar;
  final DesktopWindowController? controller;

  @override
  Widget build(BuildContext context) {
    final ctrl = controller ?? DesktopWindowController.instance;
    if (!ctrl.isAvailable) return const SizedBox.shrink();
    ctrl.ensureInitialized();

    final paper = PaperPalette.of(context);
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final btnSize = compact ? 32.0 : 34.0;

    final row = ValueListenableBuilder<bool>(
      valueListenable: ctrl.isMaximizedListenable,
      builder: (context, maximized, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              width: 1.0,
              height: 16.0,
              margin: const EdgeInsets.only(left: 4.0, right: 6.0),
              color: paper.rowDivider,
            ),
            _WindowControlButton(
              buttonKey: const ValueKey('desktop-window-minimize'),
              size: btnSize,
              tooltip: zh ? '最小化' : 'Minimize',
              kind: _WindowGlyphKind.minimize,
              glyphBoxSize: 14.0,
              onTap: () => unawaited(ctrl.minimize()),
            ),
            const SizedBox(width: 2.0),
            _WindowControlButton(
              buttonKey: const ValueKey('desktop-window-maximize'),
              size: btnSize,
              tooltip: maximized
                  ? (zh ? '还原窗口' : 'Restore')
                  : (zh ? '最大化窗口' : 'Maximize'),
              kind: maximized
                  ? _WindowGlyphKind.restore
                  : _WindowGlyphKind.maximize,
              glyphBoxSize: 12.0,
              onTap: () => unawaited(ctrl.toggleMaximize()),
            ),
            const SizedBox(width: 2.0),
            _WindowControlButton(
              buttonKey: const ValueKey('desktop-window-close'),
              size: btnSize,
              tooltip: zh ? '关闭窗口' : 'Close',
              kind: _WindowGlyphKind.close,
              glyphBoxSize: 16.0,
              isClose: true,
              onTap: () => unawaited(ctrl.close()),
            ),
          ],
        );
      },
    );

    if (!inAppBar) return row;
    return Padding(
      padding: const EdgeInsets.only(right: 10.0),
      child: Center(child: row),
    );
  }
}

enum _WindowGlyphKind { minimize, maximize, restore, close }

class _WindowControlButton extends StatefulWidget {
  const _WindowControlButton({
    required this.buttonKey,
    required this.size,
    required this.tooltip,
    required this.kind,
    required this.glyphBoxSize,
    required this.onTap,
    this.isClose = false,
  });

  final Key buttonKey;
  final double size;
  final String tooltip;
  final _WindowGlyphKind kind;
  final double glyphBoxSize;
  final VoidCallback onTap;
  final bool isClose;

  @override
  State<_WindowControlButton> createState() => _WindowControlButtonState();
}

class _WindowControlButtonState extends State<_WindowControlButton> {
  static const Color _closeHoverBg = Color(0xFFF43F5E);
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = PaperPalette.of(context);
    final dark = theme.brightness == Brightness.dark;

    final Color bg;
    final Color fg;
    final normalHoverBase = dark ? Colors.white : const Color(0xFF182032);
    if (widget.isClose && _hovered) {
      bg = _closeHoverBg;
      fg = Colors.white;
    } else if (_hovered) {
      bg = normalHoverBase.withValues(alpha: dark ? 0.09 : 0.065);
      fg = paper.ink;
    } else {
      bg = (widget.isClose ? _closeHoverBg : normalHoverBase).withValues(
        alpha: 0.0,
      );
      fg = paper.inkMuted;
    }

    return Semantics(
      button: true,
      label: widget.tooltip,
      child: Tooltip(
        message: widget.tooltip,
        waitDuration: const Duration(milliseconds: 450),
        child: SpringPressScale(
          pressedScale: 0.95,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) {
              if (!_hovered) setState(() => _hovered = true);
            },
            onExit: (_) {
              if (_hovered) setState(() => _hovered = false);
            },
            child: GestureDetector(
              key: widget.buttonKey,
              behavior: HitTestBehavior.opaque,
              onTap: widget.onTap,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                curve: Curves.easeOutCubic,
                width: widget.size,
                height: widget.size,
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(12.0),
                ),
                child: Center(
                  child: SizedBox(
                    width: widget.glyphBoxSize,
                    height: widget.glyphBoxSize,
                    child: CustomPaint(
                      painter: _WindowGlyphPainter(
                        kind: widget.kind,
                        color: fg,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _WindowGlyphPainter extends CustomPainter {
  const _WindowGlyphPainter({
    required this.kind,
    required this.color,
  });

  final _WindowGlyphKind kind;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.45
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    switch (kind) {
      case _WindowGlyphKind.minimize:
        final y = size.height * 0.52;
        canvas.drawLine(
          Offset(size.width * 0.14, y),
          Offset(size.width * 0.86, y),
          paint,
        );
      case _WindowGlyphKind.maximize:
        final r = RRect.fromRectAndRadius(
          Rect.fromLTWH(
            size.width * 0.10,
            size.height * 0.10,
            size.width * 0.80,
            size.height * 0.80,
          ),
          const Radius.circular(2.0),
        );
        canvas.drawRRect(r, paint);
      case _WindowGlyphKind.restore:
        // 前景左下还原框 + 背景右上叠框（对齐 PureCloud Copy -scale-x-100 形态）
        final front = RRect.fromRectAndRadius(
          Rect.fromLTWH(
            size.width * 0.08,
            size.height * 0.28,
            size.width * 0.64,
            size.height * 0.64,
          ),
          const Radius.circular(1.8),
        );
        canvas.drawRRect(front, paint);
        final backPath = Path()
          ..moveTo(size.width * 0.28, size.height * 0.28)
          ..lineTo(size.width * 0.28, size.height * 0.14)
          ..arcToPoint(
            Offset(size.width * 0.42, size.height * 0.08),
            radius: const Radius.circular(1.8),
          )
          ..lineTo(size.width * 0.78, size.height * 0.08)
          ..arcToPoint(
            Offset(size.width * 0.92, size.height * 0.22),
            radius: const Radius.circular(1.8),
          )
          ..lineTo(size.width * 0.92, size.height * 0.58)
          ..arcToPoint(
            Offset(size.width * 0.78, size.height * 0.72),
            radius: const Radius.circular(1.8),
          )
          ..lineTo(size.width * 0.72, size.height * 0.72);
        canvas.drawPath(backPath, paint);
      case _WindowGlyphKind.close:
        final inset = size.width * 0.22;
        canvas.drawLine(
          Offset(inset, inset),
          Offset(size.width - inset, size.height - inset),
          paint,
        );
        canvas.drawLine(
          Offset(size.width - inset, inset),
          Offset(inset, size.height - inset),
          paint,
        );
    }
  }

  @override
  bool shouldRepaint(covariant _WindowGlyphPainter oldDelegate) =>
      oldDelegate.kind != kind || oldDelegate.color != color;
}
