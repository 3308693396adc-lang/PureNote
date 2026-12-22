import 'package:flutter/material.dart';

/// Compose the app preference with Android's nonlinear/accessibility scaler.
class RecordingTextScaler extends TextScaler {
  const RecordingTextScaler(this.system, this.factor);
  final TextScaler system;
  final double factor;
  @override
  double scale(double fontSize) => system.scale(fontSize) * factor;
  @override
  double get textScaleFactor => scale(14) / 14;
}
