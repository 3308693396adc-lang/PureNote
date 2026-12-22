import 'dart:convert';

import '../util/ids.dart';
import '../vault/vault_changes.dart';
import '../vault/vault_fs.dart';

/// Annotation IDs live in the Note text; metadata stays in additive vault files.
class AnnotationStore {
  AnnotationStore(this.fs);
  final VaultFs fs;
  static const root = '.recording/annotations';
  static final _id = RegExp(r'^[0-9a-fA-F-]{36}$');

  String _path(String id) {
    if (!_id.hasMatch(id)) throw ArgumentError("Invalid annotation ID");
    return '$root/$id.json';
  }

  Future<Map<String, dynamic>?> read(String id) async {
    final path = _path(id);
    if (!await fs.exists(path)) return null;
    final data = jsonDecode(await fs.readString(path));
    if (data is! Map ||
        data['schema'] != 1 ||
        data['id'] != id ||
        data['noteId'] is! String ||
        data['body'] is! String ||
        data['quote'] is! String) {
      throw const FormatException(
        "Unknown annotation format. Original file is retained.",
      );
    }
    return Map<String, dynamic>.from(data);
  }

  Future<({List<Map<String, dynamic>> items, int unreadable})> list(
    String noteId,
  ) async {
    final nodes = await fs.list(root);
    final items = <Map<String, dynamic>>[];
    var unreadable = 0;
    for (final node in nodes.where(
      (n) => !n.isDirectory && n.name.endsWith('.json'),
    )) {
      final id = node.name.substring(0, node.name.length - 5);
      try {
        final item = await read(id);
        if (item != null && item['noteId'] == noteId) items.add(item);
      } catch (_) {
        unreadable++;
      }
    }
    items.sort((a, b) => '${a['created']}'.compareTo('${b['created']}'));
    return (items: items, unreadable: unreadable);
  }

  Future<Map<String, dynamic>> create(
    String noteId,
    String quote,
    String body, {
    String? prefix,
    String? suffix,
  }) async {
    final id = newId();
    final path = _path(id);
    if (await fs.exists(path)) throw StateError("Annotation ID already exists");
    final now = DateTime.now().toIso8601String();
    final data = <String, dynamic>{
      'schema': 1,
      'id': id,
      'noteId': noteId,
      'quote': quote,
      'body': body,
      'created': now,
      'updated': now,
    };
    if (prefix != null && prefix.isNotEmpty) {
      data['prefix'] = prefix.length > 96
          ? prefix.substring(prefix.length - 96)
          : prefix;
    }
    if (suffix != null && suffix.isNotEmpty) {
      data['suffix'] = suffix.length > 96 ? suffix.substring(0, 96) : suffix;
    }
    await fs.writeStringAtomic(path, jsonEncode(data));
    VaultChanges.bump(fs);
    return data;
  }

  Future<void> update(
    String id, {
    String? body,
    String? quote,
    String? prefix,
    String? suffix,
  }) async {
    final data = await read(id);
    if (data == null) throw StateError("Annotation does not exist");
    if (body != null) data['body'] = body;
    if (quote != null) data['quote'] = quote;
    if (prefix != null) {
      if (prefix.isEmpty) {
        data.remove('prefix');
      } else {
        data['prefix'] = prefix.length > 96
            ? prefix.substring(prefix.length - 96)
            : prefix;
      }
    }
    if (suffix != null) {
      if (suffix.isEmpty) {
        data.remove('suffix');
      } else {
        data['suffix'] = suffix.length > 96 ? suffix.substring(0, 96) : suffix;
      }
    }
    data['updated'] = DateTime.now().toIso8601String();
    await fs.writeStringAtomic(_path(id), jsonEncode(data));
    VaultChanges.bump(fs);
  }

  Future<void> archive(String id) async {
    final path = _path(id);
    if (!await fs.exists(path)) throw StateError("Annotation does not exist");
    await read(id); // Never overwrite or move an unrecognized future format.
    await fs.ensureDir('.recording/trash/annotations');
    await fs.move(path, '.recording/trash/annotations/$id-${newId()}.json');
    VaultChanges.bump(fs);
  }
}
