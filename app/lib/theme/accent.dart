import 'package:flutter/material.dart';

import 'pure_theme_tokens.dart';

export 'pure_theme_tokens.dart' show PureAccentPreset, kPureAccentPresets;

/// Unified Pure Series 6 accent presets (`docs/PURE_SERIES_THEME_AND_APPEARANCE_SPEC.md` §3).
/// Legacy `'mono'` seamlessly maps to `'obsidian'` (`#09090B`) for zero-loss upgrades.
const accentPresets = <String, Color>{
  'obsidian': Color(0xFF09090B),
  'glacier': Color(0xFF2563EB),
  'aurora': Color(0xFF0284C7),
  'lavender': Color(0xFF6366F1),
  'emerald': Color(0xFF10B981),
  'amber': Color(0xFFF59E0B),
};

const _legacyAccentAliases = <String, Color>{
  'mono': Color(0xFF09090B),
  'blue': Color(0xFF09090B),
  'orange': Color(0xFF09090B),
  'red': Color(0xFF28354D),
  'green': Color(0xFF10B981),
  'violet': Color(0xFF6366F1),
  'graphite': Color(0xFF28354D),
  'slate': Color(0xFF3E5278),
  'silver': Color(0xFF3B6E75),
};

const accentLabels = <String, String>{
  'obsidian': '黑色',
  'glacier': '蓝色',
  'aurora': '青色',
  'lavender': '紫色',
  'emerald': '绿色',
  'amber': '橙色',
  'custom': '自定义',
};

/// Normalizes persisted/legacy accent IDs to canonical Pure Series IDs.
String normalizeAccentId(String? id, {String? hex}) {
  final raw = (id ?? '').trim().toLowerCase();
  if (raw == 'custom') {
    final clean = normalizeAccentHex(hex);
    if (clean != null) {
      final presetMatch = presetIdForHex('#$clean');
      if (presetMatch != null) return presetMatch;
      return 'custom';
    }
    return 'obsidian';
  }
  if (raw.isEmpty || raw == 'mono' || raw == 'blue' || raw == 'orange') {
    return 'obsidian';
  }
  if (raw == 'green') return 'emerald';
  if (raw == 'violet') return 'lavender';
  if (accentPresets.containsKey(raw)) return raw;
  return 'obsidian';
}

/// Returns the canonical preset ID if [rawHex] matches one of the 6 standard
/// Pure Series presets, otherwise null.
String? presetIdForHex(String? rawHex) {
  final clean = normalizeAccentHex(rawHex);
  if (clean == null) return null;
  final full = '#$clean';
  for (final preset in kPureAccentPresets) {
    if (preset.hex == full) return preset.id;
  }
  return null;
}

/// Returns whether the stored settings represent an active custom accent color
/// distinct from the 6 built-in presets.
bool isCustomAccentActive(String? id, String? hex) {
  if ((id ?? '').trim().toLowerCase() != 'custom') return false;
  final clean = normalizeAccentHex(hex);
  if (clean == null) return false;
  return presetIdForHex(clean) == null;
}

/// Extended curated theme palette (6 families × 8 tones = 48 colors) for the
/// Custom Accent Color picker. Every entry keeps a concise bilingual label and
/// uppercase `#RRGGBB` hex value.
@immutable
class AccentPaletteGroup {
  const AccentPaletteGroup({
    required this.id,
    required this.zhTitle,
    required this.enTitle,
    required this.colors,
  });

  final String id;
  final String zhTitle;
  final String enTitle;
  final List<PureAccentPreset> colors;
}

const List<AccentPaletteGroup> kExtendedAccentGroups = <AccentPaletteGroup>[
  AccentPaletteGroup(
    id: 'berry',
    zhTitle: '红粉莓果',
    enTitle: 'Rose & Berry',
    colors: <PureAccentPreset>[
      PureAccentPreset(id: 'custom:EC4899', zhLabel: '樱花粉', enLabel: 'Sakura', hex: '#EC4899', color: Color(0xFFEC4899)),
      PureAccentPreset(id: 'custom:E11D48', zhLabel: '玫瑰红', enLabel: 'Rose', hex: '#E11D48', color: Color(0xFFE11D48)),
      PureAccentPreset(id: 'custom:FB7185', zhLabel: '珊瑚粉', enLabel: 'Coral', hex: '#FB7185', color: Color(0xFFFB7185)),
      PureAccentPreset(id: 'custom:F472B6', zhLabel: '蜜桃粉', enLabel: 'Peach Pink', hex: '#F472B6', color: Color(0xFFF472B6)),
      PureAccentPreset(id: 'custom:BE123C', zhLabel: '山茶红', enLabel: 'Camellia', hex: '#BE123C', color: Color(0xFFBE123C)),
      PureAccentPreset(id: 'custom:DC2626', zhLabel: '绯红', enLabel: 'Crimson', hex: '#DC2626', color: Color(0xFFDC2626)),
      PureAccentPreset(id: 'custom:B85C7A', zhLabel: '干枯玫瑰', enLabel: 'Dusty Rose', hex: '#B85C7A', color: Color(0xFFB85C7A)),
      PureAccentPreset(id: 'custom:881337', zhLabel: '酒红', enLabel: 'Burgundy', hex: '#881337', color: Color(0xFF881337)),
    ],
  ),
  AccentPaletteGroup(
    id: 'warm',
    zhTitle: '橙黄琥珀',
    enTitle: 'Amber & Gold',
    colors: <PureAccentPreset>[
      PureAccentPreset(id: 'custom:EA580C', zhLabel: '落日橙', enLabel: 'Sunset', hex: '#EA580C', color: Color(0xFFEA580C)),
      PureAccentPreset(id: 'amber', zhLabel: '橙色', enLabel: 'Orange', hex: '#F59E0B', color: Color(0xFFF59E0B)),
      PureAccentPreset(id: 'custom:C2410C', zhLabel: '赤陶', enLabel: 'Terracotta', hex: '#C2410C', color: Color(0xFFC2410C)),
      PureAccentPreset(id: 'custom:FB923C', zhLabel: '杏仁橘', enLabel: 'Apricot', hex: '#FB923C', color: Color(0xFFFB923C)),
      PureAccentPreset(id: 'custom:FACC15', zhLabel: '柠檬黄', enLabel: 'Lemon', hex: '#FACC15', color: Color(0xFFFACC15)),
      PureAccentPreset(id: 'custom:EAB308', zhLabel: '蜂蜜金', enLabel: 'Honey', hex: '#EAB308', color: Color(0xFFEAB308)),
      PureAccentPreset(id: 'custom:CA8A04', zhLabel: '姜黄', enLabel: 'Ochre', hex: '#CA8A04', color: Color(0xFFCA8A04)),
      PureAccentPreset(id: 'custom:9A3412', zhLabel: '焦糖棕', enLabel: 'Caramel', hex: '#9A3412', color: Color(0xFF9A3412)),
    ],
  ),
  AccentPaletteGroup(
    id: 'botanical',
    zhTitle: '绿茵青翠',
    enTitle: 'Green & Botanical',
    colors: <PureAccentPreset>[
      PureAccentPreset(id: 'emerald', zhLabel: '绿色', enLabel: 'Green', hex: '#10B981', color: Color(0xFF10B981)),
      PureAccentPreset(id: 'custom:14B8A6', zhLabel: '薄荷绿', enLabel: 'Mint', hex: '#14B8A6', color: Color(0xFF14B8A6)),
      PureAccentPreset(id: 'custom:15803D', zhLabel: '森林绿', enLabel: 'Forest', hex: '#15803D', color: Color(0xFF15803D)),
      PureAccentPreset(id: 'custom:65A30D', zhLabel: '抹茶绿', enLabel: 'Matcha', hex: '#65A30D', color: Color(0xFF65A30D)),
      PureAccentPreset(id: 'custom:5C7C67', zhLabel: '鼠尾草', enLabel: 'Sage', hex: '#5C7C67', color: Color(0xFF5C7C67)),
      PureAccentPreset(id: 'custom:4D7C0F', zhLabel: '橄榄绿', enLabel: 'Olive', hex: '#4D7C0F', color: Color(0xFF4D7C0F)),
      PureAccentPreset(id: 'custom:0D9488', zhLabel: '松石绿', enLabel: 'Teal', hex: '#0D9488', color: Color(0xFF0D9488)),
      PureAccentPreset(id: 'custom:059669', zhLabel: '青玉', enLabel: 'Jade', hex: '#059669', color: Color(0xFF059669)),
    ],
  ),
  AccentPaletteGroup(
    id: 'sky',
    zhTitle: '蔚蓝天空',
    enTitle: 'Blue & Sky',
    colors: <PureAccentPreset>[
      PureAccentPreset(id: 'glacier', zhLabel: '蓝色', enLabel: 'Blue', hex: '#2563EB', color: Color(0xFF2563EB)),
      PureAccentPreset(id: 'aurora', zhLabel: '青色', enLabel: 'Cyan', hex: '#0284C7', color: Color(0xFF0284C7)),
      PureAccentPreset(id: 'custom:5B7FA6', zhLabel: '雾霾蓝', enLabel: 'Mist Blue', hex: '#5B7FA6', color: Color(0xFF5B7FA6)),
      PureAccentPreset(id: 'custom:06B6D4', zhLabel: '湖水蓝', enLabel: 'Lagoon', hex: '#06B6D4', color: Color(0xFF06B6D4)),
      PureAccentPreset(id: 'custom:1D4ED8', zhLabel: '钴蓝', enLabel: 'Cobalt', hex: '#1D4ED8', color: Color(0xFF1D4ED8)),
      PureAccentPreset(id: 'custom:1E40AF', zhLabel: '深海蓝', enLabel: 'Deep Sea', hex: '#1E40AF', color: Color(0xFF1E40AF)),
      PureAccentPreset(id: 'custom:334155', zhLabel: '午夜蓝', enLabel: 'Midnight', hex: '#334155', color: Color(0xFF334155)),
      PureAccentPreset(id: 'custom:3B82F6', zhLabel: '晴空蓝', enLabel: 'Sky', hex: '#3B82F6', color: Color(0xFF3B82F6)),
    ],
  ),
  AccentPaletteGroup(
    id: 'iris',
    zhTitle: '紫罗兰鸢尾',
    enTitle: 'Violet & Iris',
    colors: <PureAccentPreset>[
      PureAccentPreset(id: 'lavender', zhLabel: '紫色', enLabel: 'Purple', hex: '#6366F1', color: Color(0xFF6366F1)),
      PureAccentPreset(id: 'custom:7C3AED', zhLabel: '电光紫', enLabel: 'Violet', hex: '#7C3AED', color: Color(0xFF7C3AED)),
      PureAccentPreset(id: 'custom:A855F7', zhLabel: '丁香紫', enLabel: 'Lilac', hex: '#A855F7', color: Color(0xFFA855F7)),
      PureAccentPreset(id: 'custom:9333EA', zhLabel: '葡萄紫', enLabel: 'Grape', hex: '#9333EA', color: Color(0xFF9333EA)),
      PureAccentPreset(id: 'custom:8B5CF6', zhLabel: '芋泥紫', enLabel: 'Taro', hex: '#8B5CF6', color: Color(0xFF8B5CF6)),
      PureAccentPreset(id: 'custom:7E22CE', zhLabel: '梅子紫', enLabel: 'Plum', hex: '#7E22CE', color: Color(0xFF7E22CE)),
      PureAccentPreset(id: 'custom:C026D3', zhLabel: '洋红', enLabel: 'Magenta', hex: '#C026D3', color: Color(0xFFC026D3)),
      PureAccentPreset(id: 'custom:6D28D9', zhLabel: '暮色紫', enLabel: 'Dusk', hex: '#6D28D9', color: Color(0xFF6D28D9)),
    ],
  ),
  AccentPaletteGroup(
    id: 'neutral',
    zhTitle: '中性与大地',
    enTitle: 'Neutral & Earth',
    colors: <PureAccentPreset>[
      PureAccentPreset(id: 'obsidian', zhLabel: '黑色', enLabel: 'Black', hex: '#09090B', color: Color(0xFF09090B)),
      PureAccentPreset(id: 'custom:374151', zhLabel: '石墨灰', enLabel: 'Graphite', hex: '#374151', color: Color(0xFF374151)),
      PureAccentPreset(id: 'custom:64748B', zhLabel: '铅灰', enLabel: 'Slate', hex: '#64748B', color: Color(0xFF64748B)),
      PureAccentPreset(id: 'custom:78716C', zhLabel: '暖灰', enLabel: 'Stone', hex: '#78716C', color: Color(0xFF78716C)),
      PureAccentPreset(id: 'custom:6B4F3A', zhLabel: '摩卡棕', enLabel: 'Mocha', hex: '#6B4F3A', color: Color(0xFF6B4F3A)),
      PureAccentPreset(id: 'custom:854D0E', zhLabel: '可可褐', enLabel: 'Cocoa', hex: '#854D0E', color: Color(0xFF854D0E)),
      PureAccentPreset(id: 'custom:A16207', zhLabel: '奶茶棕', enLabel: 'Milk Tea', hex: '#A16207', color: Color(0xFFA16207)),
      PureAccentPreset(id: 'custom:92400E', zhLabel: '青铜', enLabel: 'Bronze', hex: '#92400E', color: Color(0xFF92400E)),
    ],
  ),
];

final List<PureAccentPreset> kExtendedAccentPalette = <PureAccentPreset>[
  for (final group in kExtendedAccentGroups) ...group.colors,
];

PureAccentPreset? lookupAccentByHex(String? rawHex) {
  final clean = normalizeAccentHex(rawHex);
  if (clean == null) return null;
  final full = '#$clean';
  for (final preset in kPureAccentPresets) {
    if (preset.hex == full) return preset;
  }
  for (final entry in kExtendedAccentPalette) {
    if (entry.hex == full) return entry;
  }
  return null;
}

String _slotTokenForPresetOrHex(String rawToken) {
  final token = rawToken.trim();
  if (token.isEmpty) return '';
  final lower = token.toLowerCase();
  for (final preset in kPureAccentPresets) {
    if (preset.id == lower) return preset.id;
  }
  final clean = normalizeAccentHex(token);
  if (clean == null) return '';
  final matched = presetIdForHex(clean);
  return matched ?? '#$clean';
}

PureAccentPreset _resolveSlotToken(String token) {
  final canonical = _slotTokenForPresetOrHex(token);
  for (final preset in kPureAccentPresets) {
    if (preset.id == canonical) return preset;
  }
  final clean = normalizeAccentHex(canonical)!;
  final known = lookupAccentByHex(clean);
  if (known != null) return known;
  return PureAccentPreset(
    id: 'custom:$clean',
    zhLabel: '#$clean',
    enLabel: '#$clean',
    hex: '#$clean',
    color: Color(int.parse('FF$clean', radix: 16)),
  );
}

/// Resolves the 6 visible appearance swatches, preserving the user's most
/// recently replaced colors first and backfilling with [kPureAccentPresets].
List<PureAccentPreset> resolveRecentAccentSlots(List<String> rawRecent) {
  final tokens = <String>[];
  final seen = <String>{};
  for (final raw in rawRecent) {
    final canonical = _slotTokenForPresetOrHex(raw);
    if (canonical.isNotEmpty && seen.add(canonical)) {
      tokens.add(canonical);
      if (tokens.length == 6) break;
    }
  }
  for (final preset in kPureAccentPresets) {
    if (tokens.length == 6) break;
    if (seen.add(preset.id)) {
      tokens.add(preset.id);
    }
  }
  return tokens.map(_resolveSlotToken).toList(growable: false);
}

/// Canonical slot token list to persist after applying an accent color.
///
/// If the chosen color is already visible among the 6 slots, keeps the slot
/// order stable so tapping swatches never makes buttons jump around. Otherwise
/// inserts it at the front and evicts the oldest 6th slot.
List<String> recordRecentAccent(
  List<String> currentRecent, {
  required String id,
  String? hex,
}) {
  final visibleTokens = resolveRecentAccentSlots(currentRecent)
      .map((slot) => _slotTokenForPresetOrHex(slot.id.startsWith('custom:') ? slot.hex : slot.id))
      .toList();
  final matchedPreset =
      id.trim().toLowerCase() == 'custom' ? presetIdForHex(hex) : normalizeAccentId(id, hex: hex);
  final nextToken = (matchedPreset != null && matchedPreset != 'custom')
      ? matchedPreset
      : (normalizeAccentHex(hex) != null ? '#${normalizeAccentHex(hex)!}' : 'obsidian');
  if (visibleTokens.contains(nextToken)) {
    return visibleTokens;
  }
  return <String>[nextToken, ...visibleTokens.take(5)];
}

/// Calm cool-mist tones used deterministically for project/book accents.
const atelierBookPalette = <Color>[
  Color(0xFF161E2E),
  Color(0xFF2A3A59),
  Color(0xFF3B527A),
  Color(0xFF37686F),
  Color(0xFF47577C),
  Color(0xFF2B4B64),
  Color(0xFF535D82),
  Color(0xFF3B6478),
];

Color atelierBookColor(String seed, {int? customColor}) {
  if (customColor != null) return Color(customColor);
  var hash = 0;
  for (final code in seed.codeUnits) {
    hash = (hash * 31 + code) & 0x7FFFFFFF;
  }
  return atelierBookPalette[hash % atelierBookPalette.length];
}

Color accentColor(String id, String? hex) {
  final key = id.trim().toLowerCase();
  if (key == 'custom' && hex != null) {
    final parsed = _parseHex(hex);
    if (parsed != null) return parsed;
  }
  return accentPresets[key] ??
      _legacyAccentAliases[key] ??
      accentPresets['obsidian']!;
}

/// Normalizes `#RRGGBB`, `RRGGBB`, `#RGB`, or `RGB` into uppercase `RRGGBB`.
String? normalizeAccentHex(String? input) {
  if (input == null) return null;
  var text = input.trim();
  if (text.startsWith('#')) text = text.substring(1);
  if (RegExp(r'^[0-9A-Fa-f]{3}$').hasMatch(text)) {
    text = '${text[0]}${text[0]}${text[1]}${text[1]}${text[2]}${text[2]}';
  }
  if (!RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(text)) return null;
  return text.toUpperCase();
}

Color? _parseHex(String hex) {
  final clean = normalizeAccentHex(hex);
  if (clean == null) return null;
  return Color(int.parse('FF$clean', radix: 16));
}
