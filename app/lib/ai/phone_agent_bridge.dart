import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class ContactMatch {
  const ContactMatch({
    required this.name,
    required this.phone,
    this.type = '',
  });

  final String name;
  final String phone;
  final String type;

  Map<String, dynamic> toJson() => {
    'name': name,
    'phone': phone,
    if (type.isNotEmpty) 'type': type,
  };
}

class ContactsLookupResult {
  const ContactsLookupResult({
    required this.supported,
    required this.granted,
    required this.contacts,
  });

  final bool supported;
  final bool granted;
  final List<ContactMatch> contacts;
}

class PhoneActionOutcome {
  const PhoneActionOutcome({
    required this.ok,
    required this.mode,
    required this.message,
  });

  final bool ok;
  final String mode;
  final String message;
}

class PhoneAgentBridge {
  PhoneAgentBridge({bool? forceAndroidChannel})
    : _forceAndroid = forceAndroidChannel;

  static const MethodChannel channel = MethodChannel(
    'app.recording/phone_agent',
  );

  @visibleForTesting
  static bool debugForceAndroid = false;

  final bool? _forceAndroid;

  bool get isSupported =>
      _forceAndroid ?? (debugForceAndroid || (!kIsWeb && Platform.isAndroid));

  Future<ContactsLookupResult> searchContacts(
    String query, {
    int limit = 15,
  }) async {
    if (!isSupported) {
      return const ContactsLookupResult(
        supported: false,
        granted: false,
        contacts: [],
      );
    }
    final raw = await channel.invokeMethod<dynamic>('searchContacts', {
      'query': query.trim(),
      'limit': limit.clamp(1, 50),
    });
    if (raw is! Map) {
      return const ContactsLookupResult(
        supported: true,
        granted: false,
        contacts: [],
      );
    }
    final granted = raw['granted'] == true;
    final list = <ContactMatch>[];
    final items = raw['contacts'];
    if (items is List) {
      for (final item in items) {
        if (item is! Map) continue;
        final phone = '${item['phone'] ?? ''}'.trim();
        if (phone.isEmpty) continue;
        final name = '${item['name'] ?? ''}'.trim();
        final type = '${item['type'] ?? ''}'.trim();
        list.add(
          ContactMatch(
            name: name.isEmpty ? phone : name,
            phone: phone,
            type: type,
          ),
        );
      }
    }
    return ContactsLookupResult(
      supported: true,
      granted: granted,
      contacts: list,
    );
  }

  Future<PhoneActionOutcome> sendSms({
    required String phone,
    required String message,
    bool preferDirect = true,
  }) async {
    if (!isSupported) {
      return const PhoneActionOutcome(
        ok: false,
        mode: 'unsupported',
        message: '发送手机短信仅在 Android 设备上可用。',
      );
    }
    try {
      final raw = await channel.invokeMethod<dynamic>('sendSms', {
        'phone': phone.trim(),
        'message': message,
        'preferDirect': preferDirect,
      });
      final map = raw is Map ? raw : const {};
      final mode = '${map['mode'] ?? 'composer'}';
      final sent = map['sent'] == true;
      if (sent || mode == 'direct') {
        return const PhoneActionOutcome(
          ok: true,
          mode: 'direct',
          message: '短信已通过手机系统直接发出',
        );
      }
      if (mode == 'composer_fallback') {
        return const PhoneActionOutcome(
          ok: true,
          mode: 'composer_fallback',
          message: '未授予直发权限或需双卡选择，已打开系统短信并预填内容',
        );
      }
      return const PhoneActionOutcome(
        ok: true,
        mode: 'composer',
        message: '已打开手机系统短信并预填收件人与正文',
      );
    } on PlatformException catch (e) {
      return PhoneActionOutcome(
        ok: false,
        mode: 'error',
        message: '短信发送失败：${e.message ?? e.code}',
      );
    }
  }

  Future<PhoneActionOutcome> makeCall({
    required String phone,
    bool preferDirect = true,
  }) async {
    if (!isSupported) {
      return const PhoneActionOutcome(
        ok: false,
        mode: 'unsupported',
        message: '拨打电话仅在 Android 设备上可用。',
      );
    }
    try {
      final raw = await channel.invokeMethod<dynamic>('makeCall', {
        'phone': phone.trim(),
        'preferDirect': preferDirect,
      });
      final map = raw is Map ? raw : const {};
      final mode = '${map['mode'] ?? 'dialer'}';
      final called = map['called'] == true;
      if (called || mode == 'direct') {
        return const PhoneActionOutcome(
          ok: true,
          mode: 'direct',
          message: '已发起电话呼叫',
        );
      }
      if (mode == 'dialer_fallback') {
        return const PhoneActionOutcome(
          ok: true,
          mode: 'dialer_fallback',
          message: '未授予直拨权限，已打开手机拨号盘并填好号码',
        );
      }
      return const PhoneActionOutcome(
        ok: true,
        mode: 'dialer',
        message: '已打开手机拨号盘并填好号码',
      );
    } on PlatformException catch (e) {
      return PhoneActionOutcome(
        ok: false,
        mode: 'error',
        message: '无法发起通话：${e.message ?? e.code}',
      );
    }
  }

  Future<PhoneActionOutcome> insertSystemCalendar({
    required String title,
    required int year,
    required int month,
    required int day,
    required bool allDay,
    int startMinute = 540,
    int endMinute = 600,
    String description = '',
    int reminderMinutes = 15,
    String rrule = '',
  }) async {
    if (!isSupported) {
      return const PhoneActionOutcome(
        ok: false,
        mode: 'unsupported',
        message: '手机系统日历同步仅在 Android 设备上可用（已保存在 PureNote 日历中）。',
      );
    }
    try {
      final raw = await channel.invokeMethod<dynamic>('insertSystemCalendar', {
        'title': title,
        'description': description,
        'year': year,
        'month': month,
        'day': day,
        'allDay': allDay,
        'startMinute': startMinute,
        'endMinute': endMinute,
        'reminderMinutes': reminderMinutes,
        'rrule': rrule,
      });
      final map = raw is Map ? raw : const {};
      final inserted = map['inserted'] == true;
      final mode = '${map['mode'] ?? ''}';
      if (inserted || mode == 'direct') {
        return const PhoneActionOutcome(
          ok: true,
          mode: 'direct',
          message: '已同步写入手机系统日历并开启提醒',
        );
      }
      return const PhoneActionOutcome(
        ok: true,
        mode: 'intent_fallback',
        message: '已打开手机系统日历新建页并预填日程',
      );
    } on PlatformException catch (e) {
      return PhoneActionOutcome(
        ok: false,
        mode: 'error',
        message: '同步手机系统日历失败：${e.message ?? e.code}',
      );
    }
  }

  Future<PhoneActionOutcome> setSystemAlarm({
    required int hour,
    required int minute,
    String message = '',
    List<int> weekdays = const [],
    bool skipUi = true,
  }) async {
    if (!isSupported) {
      return const PhoneActionOutcome(
        ok: false,
        mode: 'unsupported',
        message: '设置手机系统闹钟仅在 Android 设备上可用。',
      );
    }
    try {
      final raw = await channel.invokeMethod<dynamic>('setSystemAlarm', {
        'hour': hour,
        'minute': minute,
        'message': message,
        'weekdays': weekdays,
        'skipUi': skipUi,
      });
      final map = raw is Map ? raw : const {};
      final usedSkipUi = map['skipUi'] == true;
      final hh = hour.toString().padLeft(2, '0');
      final mm = minute.toString().padLeft(2, '0');
      return PhoneActionOutcome(
        ok: true,
        mode: usedSkipUi ? 'silent' : 'clock_ui',
        message: usedSkipUi
            ? '已在手机系统时钟设好 $hh:$mm 闹钟'
            : '已拉起手机系统时钟设置 $hh:$mm 闹钟',
      );
    } on PlatformException catch (e) {
      return PhoneActionOutcome(
        ok: false,
        mode: 'error',
        message: '设置系统闹钟失败：${e.message ?? e.code}',
      );
    }
  }

  Future<PhoneActionOutcome> setSystemTimer({
    required int seconds,
    String message = '',
    bool skipUi = true,
  }) async {
    if (!isSupported) {
      return const PhoneActionOutcome(
        ok: false,
        mode: 'unsupported',
        message: '设置手机系统倒计时仅在 Android 设备上可用（你也可以让我启动 PureNote 专注倒计时）。',
      );
    }
    try {
      await channel.invokeMethod<dynamic>('setSystemTimer', {
        'seconds': seconds,
        'message': message,
        'skipUi': skipUi,
      });
      return const PhoneActionOutcome(
        ok: true,
        mode: 'timer',
        message: '已在手机系统时钟启动倒计时',
      );
    } on PlatformException catch (e) {
      return PhoneActionOutcome(
        ok: false,
        mode: 'error',
        message: '设置系统倒计时失败：${e.message ?? e.code}',
      );
    }
  }
}
