import 'package:flutter/services.dart';

class FocusForeground {
  static const _channel = MethodChannel('app.recording/focuswork');

  static Future<bool> requestNotificationPermission() async {
    try {
      return await _channel.invokeMethod<bool>('permission') ?? true;
    } on MissingPluginException {
      return true;
    } on PlatformException {
      return false;
    }
  }

  static Future<void> openSettings() async {
    try {
      await _channel.invokeMethod<bool>('settings');
    } on MissingPluginException {
      // Desktop does not use Android foreground notification settings.
    } on PlatformException {
      // Ignore unavailable settings intent.
    }
  }

  static Future<void> sync(
    Map<String, dynamic>? active, {
    bool requestPermission = false,
  }) async {
    try {
      if (requestPermission) {
        await requestNotificationPermission();
      }
      await _channel.invokeMethod<Object?>('sync', {
        'id': active?['id'],
        'status': active?['status'],
        'startedAt': DateTime.tryParse('${active?['startedAt']}')
            ?.millisecondsSinceEpoch,
        'elapsedMs': active?['elapsedMs'] ?? 0,
        'targetMs': active?['targetMs'],
      });
    } on MissingPluginException {
      // Desktop timing uses the same persistent timestamps without a service.
    } on PlatformException {
      // A notification failure must never lose the durable focus session.
    }
  }
}
