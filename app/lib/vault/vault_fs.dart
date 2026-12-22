class VaultAccessException implements Exception {
  VaultAccessException(this.message);

  final String message;

  @override
  String toString() => message;
}

class VaultNode {
  const VaultNode({
    required this.name,
    required this.isDirectory,
    required this.modified,
    this.size,
  });

  final String name;
  final bool isDirectory;
  final DateTime modified;
  final int? size;
}

abstract class VaultFs {
  Future<bool> exists(String relative);

  Future<List<VaultNode>> list(String relative);

  Future<String> readString(String relative);

  Future<List<int>> readBytes(String relative);

  Future<void> writeStringAtomic(String relative, String data);

  Future<void> writeBytesAtomic(String relative, List<int> data);

  Future<void> delete(String relative);

  Future<void> move(String from, String to);

  Future<void> ensureDir(String relative);

  Future<void> recoverInterruptedWrites();

  String get label;
}

/// Rejects absolute paths and `.` / `..` segments. Empty means the vault root.
String normalizeVaultRelative(String relative) {
  final normalized = relative
      .replaceAll('\\', '/')
      .replaceAll(RegExp(r'/+'), '/');
  if (normalized.startsWith('/') ||
      normalized.split('/').contains('..') ||
      normalized.split('/').contains('.')) {
    throw ArgumentError("Invalid path");
  }
  return normalized;
}
