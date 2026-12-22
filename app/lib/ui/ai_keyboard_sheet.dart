import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The IME owns its animation. Keep the sheet's outer height stable and apply
/// its reported inset once, without starting another animation on every tick.
class AiKeyboardSheet extends StatelessWidget {
  const AiKeyboardSheet({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => SizedBox(
    height: MediaQuery.sizeOf(context).height * .96,
    child: _KeyboardInset(child: child),
  );
}

class _KeyboardInset extends StatelessWidget {
  const _KeyboardInset({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return Padding(
      padding: EdgeInsets.only(
        bottom: math.max(media.viewInsets.bottom, media.viewPadding.bottom),
      ),
      child: MediaQuery(
        data: media.copyWith(
          viewInsets: EdgeInsets.zero,
          padding: media.padding.copyWith(bottom: 0),
          viewPadding: media.viewPadding.copyWith(bottom: 0),
        ),
        child: child,
      ),
    );
  }
}
