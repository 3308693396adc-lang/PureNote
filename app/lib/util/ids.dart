import 'dart:math';

import '../l10n/app_text.dart';

String newId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

String sanitizeFileName(String input) {
  var name = input.trim().replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), ' ');
  name = name.replaceAll(RegExp(r'\s+'), ' ').trim();
  name = name.replaceAll(RegExp(r'[. ]+$'), '');
  if (name.isEmpty || name == '.' || name == '..') return AppText.untitled;
  const reserved = {'CON', 'PRN', 'AUX', 'NUL', 'COM1', 'COM2', 'LPT1', 'LPT2'};
  if (reserved.contains(name.toUpperCase())) name = "$name-Note";
  if (name.length > 80) name = name.substring(0, 80).trimRight();
  return name.isEmpty ? AppText.untitled : name;
}
