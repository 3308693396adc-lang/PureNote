import 'dart:convert';

import '../vault/vault_repository.dart';

/// One piece of real evidence that a learner worked on a knowledge point.
/// Nothing here is estimated: every record comes from a finished test, an
/// explicit user confirmation, or an actual chat that cited the point.
class LearningEvidence {
  const LearningEvidence({
    required this.type,
    required this.at,
    this.ref = '',
    this.score,
    this.cause = '',
    this.note = '',
  });

  /// `test`, `confirmation` or `chat`.
  final String type;

  /// Test id, chat id, or empty for confirmations.
  final String ref;

  /// 0..1 for tests; null otherwise.
  final double? score;

  /// Error-cause category for a wrong answer.
  final String cause;
  final String note;
  final DateTime at;

  Map<String, dynamic> toJson() => {
    'type': type,
    'ref': ref,
    if (score != null) 'score': score,
    if (cause.isNotEmpty) 'cause': cause,
    if (note.isNotEmpty) 'note': note,
    'at': at.toIso8601String(),
  };

  static LearningEvidence? fromJson(Object? value) {
    if (value is! Map) return null;
    final type = value['type'];
    final at = DateTime.tryParse('${value['at']}');
    if (type is! String || at == null) return null;
    final score = value['score'];
    return LearningEvidence(
      type: type,
      ref: value['ref'] is String ? value['ref'] as String : '',
      score: score is num ? score.toDouble().clamp(0, 1) : null,
      cause: value['cause'] is String ? value['cause'] as String : '',
      note: value['note'] is String ? value['note'] as String : '',
      at: at,
    );
  }
}

class KpLearningRecord {
  const KpLearningRecord({required this.kpId, required this.evidence});

  final String kpId;
  final List<LearningEvidence> evidence;

  List<LearningEvidence> get tests => [
    for (final item in evidence)
      if (item.type == 'test') item,
  ];

  List<LearningEvidence> get confirmations => [
    for (final item in evidence)
      if (item.type == 'confirmation') item,
  ];

  bool get isEmpty => evidence.isEmpty;

  DateTime get updated => evidence.isEmpty
      ? DateTime.fromMillisecondsSinceEpoch(0)
      : evidence.map((item) => item.at).reduce((a, b) => a.isAfter(b) ? a : b);

  Map<String, dynamic> toJson() => {
    'kpId': kpId,
    'evidence': [for (final item in evidence) item.toJson()],
  };
}

/// An answer given in a generated test, tagged with the knowledge point it
/// checks and (when wrong) an error-cause category.
class TestAnswer {
  const TestAnswer({
    required this.kpId,
    required this.correct,
    this.cause = '',
    this.note = '',
  });

  final String kpId;
  final bool correct;
  final String cause;
  final String note;
}

/// Per-textbook-folder learning records. Stored under the project folder so
/// two folders studying the same textbook never mix their progress.
class FolderLearningStore {
  FolderLearningStore(
    this.repo, {
    required this.projectId,
    required this.folderId,
  });

  final VaultRepository repo;
  final String projectId;
  final String folderId;

  String get dir =>
      '.recording/projects/$projectId/folders/$folderId/analytics';
  String get path => '$dir/records.json';

  Future<Map<String, KpLearningRecord>> readAll() async {
    if (!await repo.fs.exists(path)) return {};
    try {
      final value = jsonDecode(await repo.fs.readString(path));
      if (value is! Map || value['records'] is! Map) return {};
      final records = <String, KpLearningRecord>{};
      (value['records'] as Map).forEach((key, item) {
        if (key is! String || item is! Map) return;
        final evidence = [
          for (final entry
              in (item['evidence'] is List
                  ? item['evidence'] as List
                  : const []))
            ?LearningEvidence.fromJson(entry),
        ];
        records[key] = KpLearningRecord(kpId: key, evidence: evidence);
      });
      return records;
    } catch (_) {
      return {};
    }
  }

  Future<void> _write(Map<String, KpLearningRecord> records) async {
    await repo.fs.ensureDir(dir);
    await repo.fs.writeStringAtomic(
      path,
      const JsonEncoder.withIndent('  ').convert({
        'schema': 1,
        'kind': 'folderLearning',
        'projectId': projectId,
        'folderId': folderId,
        'records': {
          for (final entry in records.entries) entry.key: entry.value.toJson(),
        },
      }),
    );
  }

  Future<KpLearningRecord?> read(String kpId) async => (await readAll())[kpId];

  Future<void> recordTest({
    required String testId,
    required List<TestAnswer> answers,
    DateTime? at,
  }) async {
    final records = await readAll();
    final time = at ?? DateTime.now();
    for (final answer in answers) {
      if (answer.kpId.trim().isEmpty) continue;
      final current =
          records[answer.kpId] ??
          KpLearningRecord(kpId: answer.kpId, evidence: const []);
      final item = LearningEvidence(
        type: 'test',
        ref: testId,
        // A test answer is a real observation: 1.0 correct, 0.0 wrong.
        score: answer.correct ? 1.0 : 0.0,
        cause: answer.correct ? '' : answer.cause,
        note: answer.note,
        at: time,
      );
      records[answer.kpId] = KpLearningRecord(
        kpId: answer.kpId,
        evidence: [...current.evidence, item],
      );
    }
    await _write(records);
  }

  Future<void> confirmMastery(
    String kpId, {
    String note = '',
    DateTime? at,
  }) async {
    if (kpId.trim().isEmpty) return;
    final records = await readAll();
    final current =
        records[kpId] ?? KpLearningRecord(kpId: kpId, evidence: const []);
    records[kpId] = KpLearningRecord(
      kpId: kpId,
      evidence: [
        ...current.evidence,
        LearningEvidence(
          type: 'confirmation',
          note: note,
          at: at ?? DateTime.now(),
        ),
      ],
    );
    await _write(records);
  }

  /// Saves a generated report next to the folder's learning records so it
  /// travels with the project ZIP and can be reviewed later.
  Future<String> saveReport(Map<String, dynamic> report) async {
    final at = DateTime.now().toUtc();
    final id = at.toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    final path = '$dir/reports/$id.json';
    await repo.fs.writeStringAtomic(
      path,
      const JsonEncoder.withIndent('  ')
          .convert({'schema': 1, 'savedAt': at.toIso8601String(), ...report}),
    );
    return path;
  }

  Future<void> touchFromChat(String kpId, String chatId, {DateTime? at}) async {
    if (kpId.trim().isEmpty || chatId.trim().isEmpty) return;
    final records = await readAll();
    final current =
        records[kpId] ?? KpLearningRecord(kpId: kpId, evidence: const []);
    if (current.evidence.any(
      (item) => item.type == 'chat' && item.ref == chatId,
    )) {
      return;
    }
    records[kpId] = KpLearningRecord(
      kpId: kpId,
      evidence: [
        ...current.evidence,
        LearningEvidence(type: 'chat', ref: chatId, at: at ?? DateTime.now()),
      ],
    );
    await _write(records);
  }
}
