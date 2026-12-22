import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' show FramePhase, FrameTiming, PlatformDispatcher;

import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, immutable, kIsWeb;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/services.dart' show MethodChannel;

/// 原生显示器刷新率与按需实时渲染帧率快照。
@immutable
class DisplayRefreshSnapshot {
  const DisplayRefreshSnapshot({
    this.nativeCurrentHz = 60.0,
    this.nativeMaxHz = 60.0,
    this.dwmHz = 60.0,
    this.supportedHz = const [60.0],
    this.liveFps = 0.0,
    this.isActiveRendering = false,
    this.platform = 'unknown',
  });

  final double nativeCurrentHz;
  final double nativeMaxHz;
  final double dwmHz;
  final List<double> supportedHz;
  final double liveFps;
  final bool isActiveRendering;
  final String platform;

  /// 设置页低调实时显示用的刷新率数值：
  /// 有活跃渲染帧时展示平滑实测帧率，静止无重绘时展示当前原生屏幕物理刷新率（零空转）。
  double get displayHz =>
      (isActiveRendering && liveFps > 0.5) ? liveFps : nativeCurrentHz;

  int get roundedDisplayHz => displayHz.round().clamp(1, 1000);
  int get roundedNativeCurrentHz => nativeCurrentHz.round().clamp(1, 1000);
  int get roundedNativeMaxHz => nativeMaxHz.round().clamp(1, 1000);

  String get subtleHzLabel => '$roundedDisplayHz Hz';

  DisplayRefreshSnapshot copyWith({
    double? nativeCurrentHz,
    double? nativeMaxHz,
    double? dwmHz,
    List<double>? supportedHz,
    double? liveFps,
    bool? isActiveRendering,
    String? platform,
  }) {
    return DisplayRefreshSnapshot(
      nativeCurrentHz: nativeCurrentHz ?? this.nativeCurrentHz,
      nativeMaxHz: nativeMaxHz ?? this.nativeMaxHz,
      dwmHz: dwmHz ?? this.dwmHz,
      supportedHz: supportedHz ?? this.supportedHz,
      liveFps: liveFps ?? this.liveFps,
      isActiveRendering: isActiveRendering ?? this.isActiveRendering,
      platform: platform ?? this.platform,
    );
  }
}

@immutable
class _FrameSample {
  const _FrameSample({required this.vsyncStartUs});
  final int vsyncStartUs;
}

/// PureNote 双端原生最高刷新率自适应与设置页按需实时采样服务：
/// - 启动与恢复前台时调用原生 `enableMaxRefreshRate`（Android 120Hz/144Hz/165Hz/185Hz+
///   `preferredDisplayModeId` + `Surface.setFrameRate`，Windows 跑满显示器最高物理刷新率）；
/// - 实时帧间隔采样**仅在设置页挂载期间按需启用**（`acquireLiveSampling` / `releaseLiveSampling`），
///   离开设置页立即注销 `TimingsCallback` 并停止计时器，确保主页与编辑页 100% 零后台重绘。
class DisplayRefreshService {
  DisplayRefreshService({
    MethodChannel? systemChannel,
    this.invokeNativeOverride,
    DateTime Function()? clock,
    this.isDesktopOverride,
  }) : _channel = systemChannel ?? const MethodChannel('app.recording/system'),
       _clock = clock ?? DateTime.now;

  static final DisplayRefreshService instance = DisplayRefreshService();

  static const int _windowMicros = 550000;
  static const int _minPublishIntervalMs = 200;
  static const Duration _idleTimeout = Duration(milliseconds: 650);

  final MethodChannel _channel;
  final Future<Map<Object?, Object?>?> Function(String method)?
  invokeNativeOverride;
  final DateTime Function() _clock;
  final bool? isDesktopOverride;

  final ValueNotifier<DisplayRefreshSnapshot> _notifier =
      ValueNotifier<DisplayRefreshSnapshot>(const DisplayRefreshSnapshot());

  final List<_FrameSample> _samples = <_FrameSample>[];
  int _liveSubscribers = 0;
  bool _timingsRegistered = false;
  DateTime _lastPublishAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _idleTimer;

  ValueListenable<DisplayRefreshSnapshot> get listenable => _notifier;
  DisplayRefreshSnapshot get snapshot => _notifier.value;
  bool get isLiveSamplingActive => _timingsRegistered && _liveSubscribers > 0;

  bool get _isDesktop {
    if (isDesktopOverride != null) return isDesktopOverride!;
    if (kIsWeb) return false;
    return Platform.isWindows || Platform.isMacOS || Platform.isLinux;
  }

  /// 解锁硬件最高刷新率并同步原生显示器信息（不开启常驻帧回调，主页零开销）。
  Future<DisplayRefreshSnapshot> ensureMaxRefreshRate() async {
    _seedFromPlatformDispatcher();
    return refreshNativeDisplayInfo(requestMaxRate: true);
  }

  /// 仅当设置页可见时挂载实时刷新率采样。
  void acquireLiveSampling({bool registerSchedulerCallback = true}) {
    _liveSubscribers++;
    if (_liveSubscribers == 1) {
      _seedFromPlatformDispatcher();
      if (registerSchedulerCallback && !_timingsRegistered) {
        _timingsRegistered = true;
        SchedulerBinding.instance.addTimingsCallback(_handleFrameTimings);
      }
      unawaited(
        refreshNativeDisplayInfo(requestMaxRate: true).catchError(
          (Object _) => _notifier.value,
        ),
      );
    }
  }

  /// 离开设置页时立即停止实时采样，恢复零回调静默状态。
  void releaseLiveSampling() {
    if (_liveSubscribers > 0) {
      _liveSubscribers--;
    }
    if (_liveSubscribers == 0) {
      _detachLiveCallbacks();
    }
  }

  void _detachLiveCallbacks() {
    _idleTimer?.cancel();
    _idleTimer = null;
    _samples.clear();
    if (_timingsRegistered) {
      _timingsRegistered = false;
      try {
        SchedulerBinding.instance.removeTimingsCallback(_handleFrameTimings);
      } catch (_) {}
    }
    if (_notifier.value.isActiveRendering || _notifier.value.liveFps != 0.0) {
      _notifier.value = _notifier.value.copyWith(
        liveFps: 0.0,
        isActiveRendering: false,
      );
    }
  }

  void handleNativeDisplayChanged(Object? arguments) {
    if (arguments is Map) {
      _applyDisplayInfoMap(arguments);
    }
  }

  Future<DisplayRefreshSnapshot> refreshNativeDisplayInfo({
    bool requestMaxRate = true,
  }) async {
    final method = requestMaxRate ? 'enableMaxRefreshRate' : 'displayInfo';
    Map<Object?, Object?>? raw;
    try {
      if (invokeNativeOverride != null) {
        raw = await invokeNativeOverride!(method);
      } else {
        final res = await _channel.invokeMethod<Object?>(method);
        if (res is Map) raw = res;
      }
    } catch (_) {
      if (requestMaxRate) {
        try {
          if (invokeNativeOverride != null) {
            raw = await invokeNativeOverride!('displayInfo');
          } else {
            final res = await _channel.invokeMethod<Object?>('displayInfo');
            if (res is Map) raw = res;
          }
        } catch (_) {}
      }
    }

    if (raw != null && raw.isNotEmpty) {
      _applyDisplayInfoMap(raw);
    } else {
      _seedFromPlatformDispatcher();
    }
    return _notifier.value;
  }

  void _seedFromPlatformDispatcher() {
    try {
      double bestHz = 0.0;
      for (final display in PlatformDispatcher.instance.displays) {
        final hz = display.refreshRate;
        if (hz.isFinite && hz > bestHz) {
          bestHz = hz;
        }
      }
      if (bestHz <= 1.0) return;
      final cur = _notifier.value;
      final nextCurrent = cur.nativeCurrentHz <= 60.0
          ? bestHz
          : cur.nativeCurrentHz;
      final nextMax = math.max(cur.nativeMaxHz, bestHz);
      if ((nextCurrent - cur.nativeCurrentHz).abs() >= 0.2 ||
          (nextMax - cur.nativeMaxHz).abs() >= 0.2) {
        _notifier.value = cur.copyWith(
          nativeCurrentHz: nextCurrent,
          nativeMaxHz: nextMax,
          dwmHz: _isDesktop ? nextCurrent : cur.dwmHz,
          supportedHz: <double>{...cur.supportedHz, bestHz}.toList()
            ..sort((a, b) => b.compareTo(a)),
        );
      }
    } catch (_) {}
  }

  void _applyDisplayInfoMap(Map<Object?, Object?> raw) {
    double toValidHz(Object? v, double fallback) {
      if (v is num) {
        final d = v.toDouble();
        if (d.isFinite && d > 1.0 && d <= 1000.0) return d;
      }
      return fallback;
    }

    final cur = _notifier.value;
    final currentHz = toValidHz(raw['currentHz'], cur.nativeCurrentHz);
    final dwmHz = toValidHz(raw['dwmHz'], currentHz);
    final supported = <double>[];
    final rawSupported = raw['supportedHz'];
    if (rawSupported is Iterable) {
      for (final item in rawSupported) {
        final hz = toValidHz(item, -1);
        if (hz > 1.0) supported.add(hz);
      }
    }
    if (supported.isEmpty) {
      supported.add(currentHz);
    }
    supported.sort((a, b) => b.compareTo(a));
    final deduped = <double>[];
    for (final hz in supported) {
      if (deduped.every((existing) => (existing - hz).abs() > 0.25)) {
        deduped.add(hz);
      }
    }

    final maxFromList = deduped.isNotEmpty ? deduped.first : currentHz;
    final maxHz = math.max(
      toValidHz(raw['maxHz'], maxFromList),
      math.max(currentHz, maxFromList),
    );
    final platformName = raw['platform'] is String
        ? raw['platform'] as String
        : cur.platform;

    _notifier.value = cur.copyWith(
      nativeCurrentHz: currentHz,
      nativeMaxHz: maxHz,
      dwmHz: dwmHz,
      supportedHz: deduped,
      platform: platformName,
    );
  }

  /// 供测试或帧调度回调注入帧时间样本。
  void recordFrameSamplesForTest(List<int> vsyncTimestampsUs) {
    for (final ts in vsyncTimestampsUs) {
      _samples.add(_FrameSample(vsyncStartUs: ts));
    }
    _recomputeLiveFps(forcePublish: true);
  }

  void _handleFrameTimings(List<FrameTiming> timings) {
    if (_liveSubscribers <= 0 || timings.isEmpty) return;
    for (final t in timings) {
      final vsyncUs = t.timestampInMicroseconds(FramePhase.vsyncStart);
      if (vsyncUs > 0) {
        _samples.add(_FrameSample(vsyncStartUs: vsyncUs));
      }
    }
    _recomputeLiveFps(forcePublish: false);
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleTimeout, () {
      if (_liveSubscribers <= 0) return;
      _samples.clear();
      if (_notifier.value.isActiveRendering) {
        _notifier.value = _notifier.value.copyWith(
          liveFps: 0.0,
          isActiveRendering: false,
        );
      }
    });
  }

  void _recomputeLiveFps({required bool forcePublish}) {
    if (_samples.length < 2) return;
    _samples.sort((a, b) => a.vsyncStartUs.compareTo(b.vsyncStartUs));
    final latestUs = _samples.last.vsyncStartUs;
    _samples.removeWhere((s) => latestUs - s.vsyncStartUs > _windowMicros);
    if (_samples.length < 2) return;

    final intervals = <int>[];
    final maxAllowedGapUs = 120000; // 忽略 >120ms 的静止间断间隔，只统计连续渲染帧间隔
    for (var i = 1; i < _samples.length; i++) {
      final dt = _samples[i].vsyncStartUs - _samples[i - 1].vsyncStartUs;
      if (dt >= 500 && dt <= maxAllowedGapUs) {
        intervals.add(dt);
      }
    }
    if (intervals.isEmpty) return;

    final avgIntervalUs =
        intervals.reduce((a, b) => a + b) / intervals.length.toDouble();
    if (avgIntervalUs <= 0) return;

    final ceiling = math.max(_notifier.value.nativeMaxHz, 60.0) * 1.04;
    final rawFps = (1000000.0 / avgIntervalUs).clamp(1.0, ceiling);
    final now = _clock();
    if (!forcePublish &&
        now.difference(_lastPublishAt).inMilliseconds < _minPublishIntervalMs) {
      return;
    }
    _lastPublishAt = now;

    final cur = _notifier.value;
    final smoothed = cur.isActiveRendering && cur.liveFps > 1.0
        ? (cur.liveFps * 0.35 + rawFps * 0.65)
        : rawFps;
    if (!cur.isActiveRendering ||
        smoothed.round() != cur.roundedDisplayHz ||
        forcePublish) {
      _notifier.value = cur.copyWith(
        liveFps: smoothed,
        isActiveRendering: true,
      );
    }
  }

  void resetForTest() {
    _liveSubscribers = 0;
    _detachLiveCallbacks();
    _notifier.value = const DisplayRefreshSnapshot();
    _lastPublishAt = DateTime.fromMillisecondsSinceEpoch(0);
  }
}
