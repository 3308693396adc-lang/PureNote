import 'dart:async';

/// Controls floating `+` button visibility: appears on scroll/tap and
/// automatically hides after [hold] of inactivity.
class PlusVisibility {
  PlusVisibility({
    this.hold = const Duration(milliseconds: 2500),
    this.hideWhenNotScrollable = false,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Duration hold;
  final bool hideWhenNotScrollable;
  final DateTime Function() _clock;
  Timer? _timer;
  bool menuOpen = false;
  bool scrollable = false;
  bool visible = true;
  int generation = 0;

  bool get _canHide => !menuOpen && (hideWhenNotScrollable || scrollable);

  void attach(void Function() listener) {
    _listener = listener;
  }

  void Function() _listener = () {};

  void startIdleTimer() {
    if (!_canHide) return;
    _timer?.cancel();
    _timer = Timer(hold, () {
      if (_canHide) _set(false);
    });
  }

  void onUserInteraction() {
    _timer?.cancel();
    _set(true);
    if (_canHide) {
      _timer = Timer(hold, () {
        if (_canHide) _set(false);
      });
    }
  }

  void onScroll() {
    _timer?.cancel();
    _set(true);
  }

  void onScrollEnd() {
    if (!_canHide) return;
    _timer?.cancel();
    _timer = Timer(hold, () {
      if (_canHide) _set(false);
    });
  }

  void setScrollable(bool value) {
    scrollable = value;
    if (!value && !hideWhenNotScrollable) {
      _timer?.cancel();
      _set(true);
    } else if (_canHide) {
      startIdleTimer();
    }
  }

  void setMenuOpen(bool value) {
    menuOpen = value;
    if (value) {
      _timer?.cancel();
      _set(true);
    } else if (_canHide) {
      onScrollEnd();
    }
  }

  void dispose() => _timer?.cancel();

  void _set(bool value) {
    if (visible == value) return;
    visible = value;
    generation++;
    _listener();
  }

  DateTime get now => _clock();
}
