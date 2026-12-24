import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:html/dom.dart' as dom;

import 'vault_fs.dart';

/// Optional Note-ID metadata. Markdown and original attachment bytes stay
/// unchanged, so older Recording releases can still read the same Note.
class NoteImageLayout {
  NoteImageLayout(this.fs, this.noteId);
  final VaultFs fs;
  final String noteId;
  Map<String, dynamic> _extra = {};
  List<Map<String, dynamic>> _images = [];
  bool writable = true;

  String get path {
    final safeId = RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(noteId)
        ? noteId
        : sha256.convert(utf8.encode(noteId)).toString();
    return '.recording/note-image-layout/$safeId.json';
  }

  Future<void> load() async {
    if (!await fs.exists(path)) return;
    try {
      final data = jsonDecode(await fs.readString(path));
      if (data is! Map || data['schema'] != 1 || data['images'] is! List) {
        writable = false;
        return;
      }
      _extra = Map<String, dynamic>.from(data);
      _images = [
        for (final entry in data['images'] as List)
          if (entry is Map &&
              entry['src'] is String &&
              entry['ordinal'] is int &&
              entry['width'] is num &&
              (entry['width'] as num).isFinite &&
              (entry['width'] as num) >= 48 &&
              (entry['width'] as num) <= 8192)
            Map<String, dynamic>.from(entry),
      ];
      if (_images.length != (data['images'] as List).length) writable = false;
    } catch (_) {
      writable = false;
    }
  }

  String apply(String html) {
    if (_images.isEmpty) return html;
    final root = dom.Element.tag('div')..innerHtml = html;
    final ordinals = <String, int>{};
    for (final media in root.querySelectorAll('img, video')) {
      final src =
          media.attributes['data-vault-src'] ?? media.attributes['src'] ?? '';
      final ordinal = ordinals.update(src, (n) => n + 1, ifAbsent: () => 0);
      final saved = _images
          .where((entry) => entry['src'] == src && entry['ordinal'] == ordinal)
          .firstOrNull;
      if (saved != null) {
        media.attributes['data-recording-width'] = '${saved['width']}';
      }
    }
    return root.innerHtml;
  }

  Future<void> save(String html) async {
    if (!writable) {
      throw StateError(
        'Image layout uses an unknown version. Original metadata is retained.',
      );
    }
    // Fast path: skip full HTML DOM parsing on every auto-save when the note
    // contains no <img> or <video> tags at all.
    if (!html.contains('<img') &&
        !html.contains('<IMG') &&
        !html.contains('<video') &&
        !html.contains('<VIDEO')) {
      if (_images.isEmpty) return;
      final data = {..._extra, 'schema': 1, 'images': const <Map<String, dynamic>>[]};
      await fs.writeStringAtomic(path, jsonEncode(data));
      _extra = data;
      _images = [];
      return;
    }
    final root = dom.Element.tag('div')..innerHtml = html;
    final ordinals = <String, int>{};
    final next = <Map<String, dynamic>>[];
    for (final media in root.querySelectorAll('img, video')) {
      final src =
          media.attributes['data-vault-src'] ?? media.attributes['src'] ?? '';
      final ordinal = ordinals.update(src, (n) => n + 1, ifAbsent: () => 0);
      final width = double.tryParse(
        media.attributes['data-recording-width'] ?? '',
      );
      if (width == null || !width.isFinite || width < 48 || width > 8192) {
        continue;
      }
      final old = _images
          .where((entry) => entry['src'] == src && entry['ordinal'] == ordinal)
          .firstOrNull;
      next.add({...?old, 'src': src, 'ordinal': ordinal, 'width': width});
    }
    if (jsonEncode(next) == jsonEncode(_images)) return;
    final data = {..._extra, 'schema': 1, 'images': next};
    await fs.writeStringAtomic(path, jsonEncode(data));
    _extra = data;
    _images = next;
  }
}
