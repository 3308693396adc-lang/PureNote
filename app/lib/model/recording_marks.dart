const recordingTextColors = {
  'red',
  'orange',
  'green',
  'blue',
  'purple',
  'gray',
};
const recordingHighlightColors = {'yellow', 'green', 'blue', 'pink'};
const recordingTableStyles = {
  'modern',
  'minimal',
  'academic',
  'striped',
  'tinted',
};
final recordingCommentIdPattern = RegExp(r'^[0-9a-fA-F-]{36}$');

bool isValidRecordingTableStyle(String? value) {
  if (value == null) return false;
  return recordingTableStyles.contains(value.trim().toLowerCase());
}

String? normalizeRecordingTableStyle(String? value) {
  if (value == null) return null;
  final clean = value.trim().toLowerCase();
  return recordingTableStyles.contains(clean) ? clean : null;
}

bool isValidRecordingFontSize(String value) {
  final parsed = double.tryParse(value.trim());
  if (parsed == null || !parsed.isFinite) return false;
  return parsed >= 6 && parsed <= 120;
}

String formatRecordingFontSize(double value) {
  final clamped = value.clamp(6.0, 120.0);
  final rounded = (clamped * 10).round() / 10;
  if (rounded == rounded.roundToDouble()) return '${rounded.round()}';
  return rounded.toStringAsFixed(1);
}

/// Parses `data-recording-comment` attribute value into an ordered, deduplicated
/// list of UUIDs. Supports both legacy single UUID (`uuid`) and stacked/nested
/// comma-separated UUIDs (`uuid1,uuid2`).
List<String> parseRecordingCommentIds(String? raw) {
  if (raw == null) return const [];
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return const [];
  final out = <String>[];
  final seen = <String>{};
  for (final part in trimmed.split(',')) {
    final id = part.trim();
    if (!recordingCommentIdPattern.hasMatch(id)) return const [];
    if (seen.add(id)) out.add(id);
  }
  return out;
}

bool isValidRecordingCommentAttr(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return false;
  final parts = trimmed.split(',');
  for (final part in parts) {
    if (!recordingCommentIdPattern.hasMatch(part.trim())) return false;
  }
  return true;
}

/// Normalizes and merges two `data-recording-comment` attribute strings while
/// preserving order and removing duplicates.
String? mergeRecordingCommentAttrs(String? primary, String? secondary) {
  final out = <String>[];
  final seen = <String>{};
  for (final raw in [primary, secondary]) {
    for (final id in parseRecordingCommentIds(raw)) {
      if (seen.add(id)) out.add(id);
    }
  }
  return out.isEmpty ? null : out.join(',');
}

/// Validates a font family name stored in `data-recording-font`.
/// Preserves arbitrary real Word/system font names (Chinese & Latin) while
/// rejecting HTML/CSS injection characters.
bool isValidRecordingFont(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty || trimmed.length > 120) return false;
  return !RegExp(r'[<>"\x27;:\\/{}()\[\]\r\n\t]').hasMatch(trimmed);
}

/// Normalizes a CSS/OOXML hex color like `1F4E79` or `#1f4e79` to `#1F4E79`.
String? normalizeHexColor(String? raw) {
  if (raw == null) return null;
  var value = raw.trim();
  if (value.isEmpty) return null;
  final lower = value.toLowerCase();
  if (lower == 'auto' || lower == 'none' || lower == 'transparent') return null;
  if (value.startsWith('#')) value = value.substring(1);
  if (value.length == 3 && RegExp(r'^[0-9a-fA-F]{3}$').hasMatch(value)) {
    value =
        '${value[0]}${value[0]}${value[1]}${value[1]}${value[2]}${value[2]}';
  }
  if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(value)) return null;
  return '#${value.toUpperCase()}';
}

/// Builds a cross-platform CSS `font-family` stack that always puts the exact
/// original font name(s) first and adds intelligent serif/kaiti/fangsong/sans/
/// mono fallbacks for both Windows and Android WebView.
String cssFontStackFor(String fontFamily) {
  final raw = fontFamily.trim();
  if (raw.isEmpty) return '';
  final parts = raw
      .split(',')
      .map((p) => p.trim().replaceAll('"', '').replaceAll("'", ''))
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.isEmpty) return '';
  final lower = parts.join(' ').toLowerCase();
  final quoted = parts.map((p) => '"$p"').toList();

  List<String> fallback;
  if (lower.contains('consolas') ||
      lower.contains('courier') ||
      lower.contains('mono') ||
      lower.contains('menlo') ||
      lower.contains('fira code')) {
    fallback = const [
      '"Cascadia Mono"',
      'Consolas',
      '"Courier New"',
      'monospace',
    ];
  } else if (lower.contains('楷') ||
      lower.contains('kaiti') ||
      lower.contains('kai') ||
      lower.contains('wenkai') ||
      lower.contains('行楷')) {
    fallback = const [
      '"KaiTi"',
      '"STKaiti"',
      '"Kaiti SC"',
      '"LXGW WenKai"',
      '"Noto Serif CJK SC"',
      'serif',
    ];
  } else if (lower.contains('仿宋') || lower.contains('fangsong')) {
    fallback = const [
      '"FangSong"',
      '"STFangsong"',
      '"Songti SC"',
      '"Noto Serif CJK SC"',
      'serif',
    ];
  } else if (lower.contains('宋') ||
      lower.contains('simsun') ||
      lower.contains('song') ||
      lower.contains('ming') ||
      lower.contains('times') ||
      lower.contains('georgia') ||
      lower.contains('cambria') ||
      lower.contains('serif')) {
    fallback = const [
      '"SimSun"',
      '"STSong"',
      '"Songti SC"',
      '"Noto Serif CJK SC"',
      '"Source Han Serif SC"',
      'Georgia',
      'serif',
    ];
  } else {
    fallback = const [
      '"Microsoft YaHei UI"',
      '"Microsoft YaHei"',
      '"MiSans"',
      '"PingFang SC"',
      '"Noto Sans CJK SC"',
      'sans-serif',
    ];
  }

  final out = <String>[...quoted];
  final seen = parts.map((e) => e.toLowerCase()).toSet();
  for (final fb in fallback) {
    final clean = fb.replaceAll('"', '').toLowerCase();
    if (seen.add(clean)) out.add(fb);
  }
  return out.join(', ');
}

bool validRecordingAttributes(Map<String, String> values) {
  if (values.isEmpty ||
      values.keys.any(
        (k) => !{
          'data-recording-color',
          'data-recording-highlight',
          'data-recording-comment',
          'data-recording-font',
          'data-recording-size',
        }.contains(k),
      )) {
    return false;
  }
  final color = values['data-recording-color'];
  final highlight = values['data-recording-highlight'];
  final comment = values['data-recording-comment'];
  final font = values['data-recording-font'];
  final size = values['data-recording-size'];
  return (color == null || recordingTextColors.contains(color)) &&
      (highlight == null || recordingHighlightColors.contains(highlight)) &&
      (comment == null || isValidRecordingCommentAttr(comment)) &&
      (font == null || isValidRecordingFont(font)) &&
      (size == null || isValidRecordingFontSize(size));
}

/// Note cards show a plain-text preview; recording marks are editor-only
/// wrappers, so their tags are removed while the annotated text remains.
String stripRecordingMarks(String text) {
  final span = RegExp(
    r'<span\s[^>]*data-recording-(?:color|highlight|comment|font|size)="[^"]*"[^>]*>(.*?)</span>',
    dotAll: true,
  );
  var stripped = text;
  while (true) {
    final next = stripped.replaceAllMapped(span, (match) => match[1]!);
    if (next == stripped) return stripped;
    stripped = next;
  }
}

Map<String, String>? parseRecordingSpan(String tag) {
  if (!tag.startsWith('<span ') || !tag.endsWith('>')) return null;
  var rest = tag.substring(6, tag.length - 1).trim();
  final result = <String, String>{};
  final attr = RegExp(r'^([a-z-]+)="([^"]+)"(?:\s+|$)');
  while (rest.isNotEmpty) {
    final match = attr.firstMatch(rest);
    if (match == null || result.containsKey(match[1])) return null;
    result[match[1]!] = match[2]!;
    rest = rest.substring(match.end).trimLeft();
  }
  return validRecordingAttributes(result) ? result : null;
}
