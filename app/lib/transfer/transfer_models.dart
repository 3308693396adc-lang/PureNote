import 'dart:convert';

/// Versioned, checksummed exchange format used by every ZIP export.
///
/// Layout:
///   manifest.json          this description
///   data/`vault path`      files exactly as they live in the vault
///
/// The format is additive: newer readers may ignore unknown manifest keys, and
/// older versions (a plain vault ZIP without manifest.json) remain importable.
const transferFormat = 'recording-transfer';
const transferVersion = 2;

class TransferFile {
  const TransferFile({
    required this.path,
    required this.sha256,
    required this.size,
  });

  /// Vault-relative path (without the `data/` prefix).
  final String path;
  final String sha256;
  final int size;

  Map<String, dynamic> toJson() => {
    'path': path,
    'sha256': sha256,
    'size': size,
  };

  static TransferFile? fromJson(Object? value) {
    if (value is! Map) return null;
    final path = value['path'];
    final hash = value['sha256'];
    final size = value['size'];
    if (path is! String || hash is! String || size is! int) return null;
    return TransferFile(path: path, sha256: hash, size: size);
  }
}

class TransferManifest {
  const TransferManifest({
    required this.version,
    required this.kind,
    required this.createdAt,
    required this.appVersion,
    required this.platform,
    required this.root,
    required this.files,
    this.warnings = const [],
  });

  final int version;

  /// `note`, `book`, `project` or `vault`.
  final String kind;
  final DateTime createdAt;
  final String appVersion;
  final String platform;

  /// What the archive contains, e.g. `notePath`, `bookPath`, `projectId`,
  /// `projectTitle`, `books`, `bookIds`.
  final Map<String, dynamic> root;
  final List<TransferFile> files;
  final List<String> warnings;

  int get totalBytes => files.fold(0, (sum, file) => sum + file.size);

  Map<String, dynamic> toJson() => {
    'format': transferFormat,
    'version': version,
    'kind': kind,
    'createdAt': createdAt.toIso8601String(),
    'appVersion': appVersion,
    'platform': platform,
    'root': root,
    'files': [for (final file in files) file.toJson()],
    if (warnings.isNotEmpty) 'warnings': warnings,
    'excluded': const ['apiKey', '令牌', '密码', '缓存', '回收站'],
  };

  String encode() => const JsonEncoder.withIndent('  ').convert(toJson());

  static TransferManifest? tryParse(String source) {
    try {
      final value = jsonDecode(source);
      if (value is! Map || value['format'] != transferFormat) return null;
      final version = value['version'];
      final kind = value['kind'];
      final files = value['files'];
      if (version is! int || kind is! String || files is! List) return null;
      if (version < 1 || version > transferVersion) {
        throw const FormatException(
          "This ZIP uses a newer version. Update the app first.",
        );
      }
      return TransferManifest(
        version: version,
        kind: kind,
        createdAt: DateTime.tryParse('${value['createdAt']}') ?? DateTime.now(),
        appVersion: '${value['appVersion'] ?? ''}',
        platform: '${value['platform'] ?? ''}',
        root: value['root'] is Map
            ? Map<String, dynamic>.from(value['root'] as Map)
            : const {},
        files: [for (final item in files) ?TransferFile.fromJson(item)],
        warnings: [
          for (final item
              in (value['warnings'] is List
                  ? value['warnings'] as List
                  : const []))
            if (item is String) item,
        ],
      );
    } on FormatException {
      rethrow;
    } catch (_) {
      return null;
    }
  }

  String get kindLabel => switch (kind) {
    'note' => "Single Note",
    'book' => 'Book',
    'project' => "AI Project",
    _ => "Full Vault",
  };

  String get subject {
    final value = switch (kind) {
      'note' => root['notePath'],
      'book' => root['bookPath'],
      'project' => root['projectTitle'] ?? root['projectId'],
      _ => null,
    };
    return value is String && value.isNotEmpty ? value : kindLabel;
  }
}

class TransferPreview {
  const TransferPreview({
    required this.manifest,
    required this.conflicts,
    required this.notebooks,
    required this.missing,
    this.legacy = false,
    this.warnings = const [],
  });

  final TransferManifest manifest;
  final List<String> conflicts;
  final List<String> notebooks;
  final List<String> missing;
  final bool legacy;
  final List<String> warnings;

  bool get hasConflicts => conflicts.isNotEmpty;
  int get files => manifest.files.length;
  int get bytes => manifest.totalBytes;
}

class TransferResult {
  const TransferResult({
    required this.written,
    required this.skipped,
    required this.renamed,
    required this.replaced,
    this.warnings = const [],
  });

  final int written;
  final int skipped;
  final int renamed;
  final int replaced;
  final List<String> warnings;

  String get summary =>
      "Wrote $written files"
      '${renamed > 0 ? ", renamed $renamed" : ''}'
      '${replaced > 0 ? ", replaced $replaced (originals in Trash)" : ''}'
      '${skipped > 0 ? ", skipped $skipped" : ''}';
}

/// Conflict policy chosen by the user before importing.
enum TransferConflictMode {
  /// Keep the existing file/unit untouched.
  skip,

  /// Import the incoming one under a new name/id; nothing is overwritten.
  copy,

  /// Merge into the existing Book/project: colliding files get new names,
  /// structured metadata (hierarchy, chats, annotations) is merged.
  merge,

  /// Move the existing one to the trash, then write the incoming one.
  replace,
}
