import 'dart:convert';

import '../l10n/legacy_labels.dart';

import '../vault/vault_repository.dart';
import 'chat_store.dart';

/// Learning progress is derived from evidence only. Reading time and number
/// of opened pages are deliberately excluded from mastery, and a folder with
/// no tests or confirmations reports "data insufficient" instead of guessing.
class FolderProgress {
  const FolderProgress({
    required this.chats,
    required this.messages,
    required this.userMessages,
    required this.tests,
    required this.answers,
    required this.mastery,
    required this.hasAnalytics,
    required this.limitations,
    this.lastActive,
  });

  final int chats;
  final int messages;
  final int userMessages;
  final int tests;
  final int answers;
  final Map<String, int> mastery;
  final bool hasAnalytics;
  final List<String> limitations;
  final DateTime? lastActive;

  int get masteryTotal => mastery.values.fold(0, (sum, value) => sum + value);

  static const masteryLabels = [
    "Not Assessed",
    "Introduced",
    "Needs Practice",
    "Assessment Passed",
    "Retained Mastery",
  ];

  String get summary {
    if (chats == 0 && tests == 0) {
      return "No learning records yet. Progress appears after chats, assessments, or confirmations.";
    }
    final parts = <String>["$chats chats", "$messages messages"];
    if (tests > 0) parts.add("$tests assessments");
    if (hasAnalytics && masteryTotal > 0) {
      parts.add("$masteryTotal knowledge points assessed");
    } else {
      parts.add("Learning analysis not generated");
    }
    return parts.join(' · ');
  }
}

Future<FolderProgress> loadFolderProgress(
  VaultRepository repo,
  ChatScope scope, {
  String? folderDirectory,
}) async {
  var chats = 0, messages = 0, userMessages = 0;
  DateTime? lastActive;
  final limitations = <String>[];
  try {
    final loaded = await loadScopedChatsResilient(repo, scope);
    final list = loaded.chats;
    chats = list.length;
    for (final chat in list) {
      final raw = chat['messages'];
      if (raw is List) {
        for (final item in raw) {
          messages++;
          if (item is Map && item['role'] == 'user') userMessages++;
        }
      }
      final updated = DateTime.tryParse('${chat['updated']}');
      if (updated != null &&
          (lastActive == null || updated.isAfter(lastActive))) {
        lastActive = updated;
      }
    }
    if (loaded.skippedCount > 0) {
      limitations.add(
        "Some chats could not be read and are excluded from progress",
      );
    }
  } catch (_) {
    limitations.add(
      "Some chats could not be read and are excluded from progress",
    );
  }

  var tests = 0, answers = 0;
  var hasAnalytics = false;
  final mastery = <String, int>{};
  if (folderDirectory != null) {
    try {
      final nodes = await repo.fs.list('$folderDirectory/tests');
      for (final node in nodes.where(
        (node) => !node.isDirectory && node.name.endsWith('.json'),
      )) {
        try {
          final value = jsonDecode(
            await repo.fs.readString('$folderDirectory/tests/${node.name}'),
          );
          if (value is! Map || value['kind'] != 'learningTest') continue;
          tests++;
          final results = value['results'];
          if (results is List) answers += results.length;
        } catch (_) {
          limitations.add("Assessment file could not be read: ${node.name}");
        }
      }
    } catch (_) {
      /* no tests folder yet */
    }
    try {
      final path = '$folderDirectory/analytics/analytics.json';
      if (await repo.fs.exists(path)) {
        final value = jsonDecode(await repo.fs.readString(path));
        if (value is Map && value['schema'] == 1) {
          hasAnalytics = true;
          final raw = value['mastery'];
          if (raw is Map) {
            for (final entry in raw.entries) {
              final count = entry.value is Map
                  ? (entry.value as Map)['count']
                  : null;
              final label = LegacyLabels.masteryState('${entry.key}');
              mastery.update(
                label,
                (previous) => previous + (count is num ? count.toInt() : 1),
                ifAbsent: () => count is num ? count.toInt() : 1,
              );
            }
          }
        }
      }
    } catch (_) {
      limitations.add(
        "Learning analysis cache could not be read. Rebuild it from evidence.",
      );
    }
  }
  if (tests == 0 && answers == 0) {
    limitations.add(
      "No assessments or user confirmations. Mastery shows insufficient data.",
    );
  }
  return FolderProgress(
    chats: chats,
    messages: messages,
    userMessages: userMessages,
    tests: tests,
    answers: answers,
    mastery: mastery,
    hasAnalytics: hasAnalytics,
    limitations: limitations,
    lastActive: lastActive,
  );
}
