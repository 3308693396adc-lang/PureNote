import 'dart:typed_data';

/// Optional companion metadata. Record bodies and their existing front matter
/// are deliberately unchanged. Cover paths are relative to their notebook.
class VisualIdentity {
  const VisualIdentity({
    this.icon,
    this.color,
    this.cover,
    this.unavailable = false,
  });
  final String? icon;
  final int? color;
  final String? cover;
  final bool unavailable;
  bool get isDefault => icon == null && color == null && cover == null;
  static final coverPattern = RegExp(r'^\.recording/covers/[a-f0-9]{64}\.png$');

  factory VisualIdentity.fromJson(Object? value) {
    if (value == null) return const VisualIdentity();
    if (value is! Map) throw const FormatException("Invalid icon metadata");
    final icon = value['icon'];
    final color = value['color'];
    final cover = value['cover'];
    if (icon != null && (icon is! String || icon.length > 64)) {
      throw const FormatException("Invalid icon name");
    }
    if (color != null && (color is! int || color < 0 || color > 0xffffffff)) {
      throw const FormatException("Invalid icon color");
    }
    if (cover != null && (cover is! String || !coverPattern.hasMatch(cover))) {
      throw const FormatException("Unsafe cover reference");
    }
    return VisualIdentity(
      icon: icon as String?,
      color: color as int?,
      cover: cover as String?,
    );
  }
  Map<String, Object> toJson() => {
    'icon': ?icon,
    'color': ?color,
    'cover': ?cover,
  };
}

class VisualChoice {
  const VisualChoice(this.identity, {this.pngBytes});
  final VisualIdentity identity;
  final Uint8List? pngBytes;
}

class AppearanceIndex {
  AppearanceIndex(this.raw);
  factory AppearanceIndex.empty() =>
      AppearanceIndex({'version': 1, 'entries': <String, dynamic>{}});
  factory AppearanceIndex.parse(Object? value) {
    if (value is! Map || value['version'] != 1 || value['entries'] is! Map) {
      throw const FormatException(
        "Unsupported icon settings version. Original was not overwritten.",
      );
    }
    final raw = Map<String, dynamic>.from(value);
    VisualIdentity.fromJson(raw['book']);
    for (final entry in (raw['entries'] as Map).entries) {
      if (entry.key is! String ||
          (entry.key as String).isEmpty ||
          (entry.key as String).contains(RegExp(r'[/\\]')) ||
          entry.key == '.' ||
          entry.key == '..') {
        throw const FormatException("Unsafe icon settings file name");
      }
      VisualIdentity.fromJson(entry.value);
    }
    return AppearanceIndex(raw);
  }
  final Map<String, dynamic> raw;
  VisualIdentity get book => VisualIdentity.fromJson(raw['book']);
  Map<String, dynamic> get entries =>
      Map<String, dynamic>.from(raw['entries'] as Map);
  VisualIdentity entry(String fileName) =>
      VisualIdentity.fromJson(entries[fileName]);
}
