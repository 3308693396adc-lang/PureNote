import 'dart:io';

import 'package:flutter/material.dart';

/// Supported clock styles for the home page header.
const homeClockStyles = <String>[
  'atelier',
  'roman',
  'bauhaus',
  'flip',
  'ring',
];

/// Supported layout templates for the home page artistic motto block.
const homeMottoLayouts = <String>['mixed', 'horizontal', 'vertical'];

/// Supported font styles for the home page artistic motto block.
const homeMottoFontStyles = <String>[
  'serif',
  'handwriting',
  'calligraphy',
  'sans',
];

const homeMottoPrimaryWeights = <int>[400, 500, 600, 700];
const homeMottoSecondaryWeights = <int>[300, 400, 500, 600];

/// Curated preset quote shown in the home motto picker for one-tap selection.
@immutable
class HomeMottoPreset {
  const HomeMottoPreset({
    required this.zhText,
    required this.enText,
  });

  final String zhText;
  final String enText;

  String text({required bool chinese}) => chinese ? zhText : enText;
}

const homeMottoPresets = <HomeMottoPreset>[
  HomeMottoPreset(
    zhText: '愿你今天，心之所向，无问西东',
    enText: 'Today, Follow Your Heart, Without Hesitation',
  ),
  HomeMottoPreset(
    zhText: '慢慢来，比较快',
    enText: 'Slow Down, Go Far',
  ),
  HomeMottoPreset(
    zhText: '日拱一卒，功不唐捐',
    enText: 'Step by Step, Nothing Is Wasted',
  ),
  HomeMottoPreset(
    zhText: '山高路远，但见风光无限',
    enText: 'Long Road Ahead, Endless Scenery',
  ),
  HomeMottoPreset(
    zhText: '保持热爱，奔赴山海',
    enText: 'Keep the Spark, Chase the Horizon',
  ),
  HomeMottoPreset(
    zhText: '静水流深，行稳致远',
    enText: 'Still Waters, Run Deep',
  ),
  HomeMottoPreset(
    zhText: '凡是过往，皆为序章',
    enText: 'What Is Past, Is Prologue',
  ),
  HomeMottoPreset(
    zhText: '追风赶月莫停留，平芜尽处是春山',
    enText: 'Keep Moving Forward, Spring Awaits Ahead',
  ),
  HomeMottoPreset(
    zhText: '知行合一，止于至善',
    enText: 'Know and Act, Strive for Excellence',
  ),
  HomeMottoPreset(
    zhText: '心有山海，静而不争',
    enText: 'Calm Mind, Quiet Strength',
  ),
];

/// Persisted customization settings for the home page clock & artistic motto.
@immutable
class HomeMottoPref {
  const HomeMottoPref({
    this.phrases = defaultPhrases,
    this.rawText = '',
    this.primaryIndex = 1,
    this.clockStyle = defaultClockStyle,
    this.layout = 'mixed',
    this.fontStyle = 'serif',
    this.scale = 0.95,
    this.scatter = 0.55,
    this.primaryWeight = 600,
    this.secondaryWeight = 400,
    this.inkOpacity = 0.84,
  });

  static const String defaultClockStyle = 'atelier';
  static const List<String> defaultPhrases = ['愿你今天', '心之所向', '无问西东'];
  static const String defaultRawText = '愿你今天，心之所向，无问西东';
  static const int maxPhrases = 3;
  static const int maxPhraseChars = 28;
  static const int maxRawTextChars = 84;

  final List<String> phrases;
  final String rawText;
  final int primaryIndex;
  final String clockStyle;
  final String layout;
  final String fontStyle;
  final double scale;
  final double scatter;
  final int primaryWeight;
  final int secondaryWeight;
  final double inkOpacity;

  /// Human-editable combined sentence shown in the single-box motto editor.
  String get displayText {
    final trimmed = rawText.trim();
    if (trimmed.isNotEmpty) return trimmed;
    final clean = sanitizePhrases(phrases);
    if (clean.length == 1) return clean.first;
    final hasCjk = clean.any((s) => RegExp(r'[\u4e00-\u9fff]').hasMatch(s));
    return clean.join(hasCjk ? '，' : ', ');
  }

  /// Intelligently parses a single pasted or typed quote into 1-3 balanced
  /// phrases and automatically picks the visual focus phrase.
  static ({List<String> phrases, int primaryIndex}) parseText(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      return (phrases: defaultPhrases, primaryIndex: 1);
    }

    final clippedInput = trimmed.characters.take(maxRawTextChars).toString();

    // 1. Prefer explicit line breaks first.
    var rawSegments = clippedInput
        .split(RegExp(r'[\r\n]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    // 2. Split single-line prose by Chinese/English punctuation or pipes/slashes.
    if (rawSegments.length == 1) {
      final punctSplit = rawSegments.first
          .split(RegExp(r'[，,。\.！!？\?；;、—–…·\|/]+'))
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      if (punctSplit.length >= 2) {
        rawSegments = punctSplit;
      } else {
        // Double spaces or spaced Chinese clauses (e.g. "心之所向 无问西东").
        final multiSpaceSplit = rawSegments.first
            .split(RegExp(r'\s{2,}'))
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList();
        if (multiSpaceSplit.length >= 2) {
          rawSegments = multiSpaceSplit;
        } else if (RegExp(r'[\u4e00-\u9fff]').hasMatch(rawSegments.first)) {
          final singleSpaceSplit = rawSegments.first
              .split(RegExp(r'\s+'))
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList();
          if (singleSpaceSplit.length >= 2) {
            rawSegments = singleSpaceSplit;
          }
        }
      }
    }

    // 3. If still 1 long unpunctuated segment, gracefully break into 2 balanced lines.
    if (rawSegments.length == 1) {
      final single = rawSegments.first;
      final chars = single.characters.toList();
      final isCjk = RegExp(r'[\u4e00-\u9fff]').hasMatch(single);
      final breakThreshold = isCjk ? 9 : 22;
      if (chars.length > breakThreshold) {
        if (!isCjk && single.contains(' ')) {
          final words = single.split(RegExp(r'\s+'));
          if (words.length >= 3) {
            final halfLen = single.length / 2;
            final first = <String>[];
            final second = <String>[];
            var acc = 0;
            for (final w in words) {
              if (first.isEmpty || acc + w.length / 2 <= halfLen) {
                first.add(w);
                acc += w.length + 1;
              } else {
                second.add(w);
              }
            }
            if (second.isNotEmpty) {
              rawSegments = [first.join(' '), second.join(' ')];
            }
          }
        } else {
          final splitAt = (chars.length / 2).ceil();
          rawSegments = [
            chars.take(splitAt).join(),
            chars.skip(splitAt).join(),
          ];
        }
      }
    }

    // 4. If more than 3 segments, merge tail segments gracefully into 3 groups.
    if (rawSegments.length > maxPhrases) {
      final hasCjk = rawSegments.any(
        (s) => RegExp(r'[\u4e00-\u9fff]').hasMatch(s),
      );
      final sep = hasCjk ? '，' : ', ';
      final third = rawSegments.skip(2).join(sep);
      rawSegments = [rawSegments[0], rawSegments[1], third];
    }

    final clean = sanitizePhrases(rawSegments);

    // 5. Pick visual emphasis index automatically.
    final int primaryIdx;
    if (clean.length == 1) {
      primaryIdx = 0;
    } else if (clean.length == 2) {
      final firstLen = clean[0].characters.length;
      final secondLen = clean[1].characters.length;
      // Short lead-in like "愿你今天 / 心之所向" emphasizes the second phrase;
      // balanced couplets like "慢慢来 / 比较快" emphasize the first phrase.
      primaryIdx = (firstLen <= 4 && secondLen >= firstLen + 2) ? 1 : 0;
    } else {
      // 3 phrases: classic editorial emphasis on middle phrase (index 1).
      primaryIdx = 1;
    }

    return (phrases: clean, primaryIndex: primaryIdx);
  }

  /// Creates an updated copy from a single user-pasted or typed string.
  HomeMottoPref withAutoParsedText(String input) {
    final parsed = parseText(input);
    final trimmed = input.trim();
    return copyWith(
      phrases: parsed.phrases,
      rawText: trimmed.characters.take(maxRawTextChars).toString(),
      primaryIndex: parsed.primaryIndex,
    ).normalized();
  }

  static List<String> sanitizePhrases(Iterable<String> raw) {
    final clean = <String>[];
    for (final item in raw) {
      final trimmed = item.trim();
      if (trimmed.isEmpty) continue;
      final clipped = trimmed.characters.take(maxPhraseChars).toString();
      if (clipped.isNotEmpty) {
        clean.add(clipped);
      }
      if (clean.length >= maxPhrases) break;
    }
    return clean.isEmpty ? defaultPhrases : List<String>.unmodifiable(clean);
  }

  static double _clampDouble(
    Object? value,
    double fallback,
    double min,
    double max,
  ) {
    if (value is num && value.isFinite) {
      return value.toDouble().clamp(min, max);
    }
    return fallback;
  }

  static int _pickAllowedWeight(Object? value, int fallback, List<int> allowed) {
    if (value is int && allowed.contains(value)) return value;
    if (value is num && value.isFinite) {
      final rounded = value.round();
      if (allowed.contains(rounded)) return rounded;
    }
    return fallback;
  }

  /// Returns a safely clamped & normalized copy suitable for rendering/saving.
  HomeMottoPref normalized() {
    final cleanPhrases = sanitizePhrases(phrases);
    final clampedPrimary = primaryIndex.clamp(0, cleanPhrases.length - 1);
    final validClock = homeClockStyles.contains(clockStyle)
        ? clockStyle
        : defaultClockStyle;
    final validLayout = homeMottoLayouts.contains(layout) ? layout : 'mixed';
    final validFont =
        homeMottoFontStyles.contains(fontStyle) ? fontStyle : 'serif';
    final cleanRaw = rawText.trim().characters.take(maxRawTextChars).toString();
    return HomeMottoPref(
      phrases: cleanPhrases,
      rawText: cleanRaw,
      primaryIndex: clampedPrimary,
      clockStyle: validClock,
      layout: validLayout,
      fontStyle: validFont,
      scale: scale.isFinite ? scale.clamp(0.82, 1.08) : 0.95,
      scatter: scatter.isFinite ? scatter.clamp(0.0, 1.0) : 0.55,
      primaryWeight: _pickAllowedWeight(
        primaryWeight,
        600,
        homeMottoPrimaryWeights,
      ),
      secondaryWeight: _pickAllowedWeight(
        secondaryWeight,
        400,
        homeMottoSecondaryWeights,
      ),
      inkOpacity: inkOpacity.isFinite ? inkOpacity.clamp(0.45, 1.0) : 0.84,
    );
  }

  factory HomeMottoPref.fromJson(Object? raw) {
    if (raw is! Map) return const HomeMottoPref();
    final rawPhrases = raw['phrases'];
    final rawTextVal = raw['rawText'] is String ? (raw['rawText'] as String).trim() : '';
    final parsedPhrases = rawPhrases is List
        ? sanitizePhrases([
            for (final item in rawPhrases)
              if (item is String) item,
          ])
        : (rawTextVal.isNotEmpty ? parseText(rawTextVal).phrases : defaultPhrases);
    final rawPrimary = raw['primaryIndex'];
    final primaryIndex = rawPrimary is int
        ? rawPrimary.clamp(0, parsedPhrases.length - 1)
        : (parsedPhrases.length > 1 ? 1 : 0);
    final rawClock = raw['clockStyle'];
    final clockStyle =
        rawClock is String && homeClockStyles.contains(rawClock)
        ? rawClock
        : defaultClockStyle;
    final rawLayout = raw['layout'];
    final layout = rawLayout is String && homeMottoLayouts.contains(rawLayout)
        ? rawLayout
        : 'mixed';
    final rawFont = raw['fontStyle'];
    final fontStyle = rawFont is String && homeMottoFontStyles.contains(rawFont)
        ? rawFont
        : 'serif';
    return HomeMottoPref(
      phrases: parsedPhrases,
      rawText: rawTextVal.characters.take(maxRawTextChars).toString(),
      primaryIndex: primaryIndex,
      clockStyle: clockStyle,
      layout: layout,
      fontStyle: fontStyle,
      scale: _clampDouble(raw['scale'], 0.95, 0.82, 1.08),
      scatter: _clampDouble(raw['scatter'], 0.55, 0.0, 1.0),
      primaryWeight: _pickAllowedWeight(
        raw['primaryWeight'],
        600,
        homeMottoPrimaryWeights,
      ),
      secondaryWeight: _pickAllowedWeight(
        raw['secondaryWeight'],
        400,
        homeMottoSecondaryWeights,
      ),
      inkOpacity: _clampDouble(raw['inkOpacity'], 0.84, 0.45, 1.0),
    );
  }

  Map<String, Object?> toJson() {
    final norm = normalized();
    return {
      'phrases': norm.phrases,
      if (norm.rawText.isNotEmpty) 'rawText': norm.rawText,
      'primaryIndex': norm.primaryIndex,
      'clockStyle': norm.clockStyle,
      'layout': norm.layout,
      'fontStyle': norm.fontStyle,
      'scale': double.parse(norm.scale.toStringAsFixed(3)),
      'scatter': double.parse(norm.scatter.toStringAsFixed(3)),
      'primaryWeight': norm.primaryWeight,
      'secondaryWeight': norm.secondaryWeight,
      'inkOpacity': double.parse(norm.inkOpacity.toStringAsFixed(3)),
    };
  }

  HomeMottoPref copyWith({
    List<String>? phrases,
    String? rawText,
    int? primaryIndex,
    String? clockStyle,
    String? layout,
    String? fontStyle,
    double? scale,
    double? scatter,
    int? primaryWeight,
    int? secondaryWeight,
    double? inkOpacity,
  }) => HomeMottoPref(
    phrases: phrases ?? this.phrases,
    rawText: rawText ?? this.rawText,
    primaryIndex: primaryIndex ?? this.primaryIndex,
    clockStyle: clockStyle ?? this.clockStyle,
    layout: layout ?? this.layout,
    fontStyle: fontStyle ?? this.fontStyle,
    scale: scale ?? this.scale,
    scatter: scatter ?? this.scatter,
    primaryWeight: primaryWeight ?? this.primaryWeight,
    secondaryWeight: secondaryWeight ?? this.secondaryWeight,
    inkOpacity: inkOpacity ?? this.inkOpacity,
  );

  static String clockStyleLabel(String style, {bool chinese = true}) =>
      switch (style) {
        'roman' => chinese ? '复古罗马' : 'Vintage Roman',
        'bauhaus' => chinese ? '现代包豪斯' : 'Bauhaus Minimal',
        'flip' => chinese ? '翻页数字' : 'Flip Digital',
        'ring' => chinese ? '极简光环' : 'Orbit Ring',
        _ => chinese ? '暖纸经典' : 'Atelier Classic',
      };

  String layoutLabel({bool chinese = true}) => switch (layout) {
    'horizontal' => chinese ? '优雅横排' : 'Horizontal',
    'vertical' => chinese ? '书卷竖排' : 'Vertical',
    _ => chinese ? '横竖混排' : 'Mixed',
  };

  String fontLabel({bool chinese = true}) => switch (fontStyle) {
    'handwriting' => chinese ? '清秀手写' : 'Handwriting',
    'calligraphy' => chinese ? '书卷行楷' : 'Calligraphy',
    'sans' => chinese ? '极简无衬线' : 'Minimal Sans',
    _ => chinese ? '现代宋体' : 'Modern Serif',
  };

  String summary({bool chinese = true}) {
    final norm = normalized();
    final mainPhrase = norm.phrases[norm.primaryIndex];
    return '${clockStyleLabel(norm.clockStyle, chinese: chinese)} · $mainPhrase';
  }

  static FontWeight weightFromInt(int value) => switch (value) {
    300 => FontWeight.w300,
    500 => FontWeight.w500,
    600 => FontWeight.w600,
    700 => FontWeight.w700,
    _ => FontWeight.w400,
  };

  /// Cross-platform typography mapping for the 4 curated editorial styles.
  static TextStyle resolveTextStyle({
    required String fontStyle,
    required double fontSize,
    required Color color,
    required FontWeight fontWeight,
    double letterSpacing = 0.0,
    double height = 1.25,
  }) {
    final isWindows = Platform.isWindows;
    switch (fontStyle) {
      case 'handwriting':
        return TextStyle(
          fontSize: fontSize,
          color: color,
          fontWeight: fontWeight,
          letterSpacing: letterSpacing,
          height: height,
          fontStyle: isWindows ? FontStyle.normal : FontStyle.italic,
          fontFamily: isWindows ? 'FangSong' : 'LXGW WenKai',
          fontFamilyFallback: isWindows
              ? const ['STFangsong', 'KaiTi', 'Segoe Print', 'cursive']
              : const [
                  'Kaiti SC',
                  'FangSong',
                  'cursive',
                  'Noto Serif CJK SC',
                  'serif',
                ],
        );
      case 'calligraphy':
        return TextStyle(
          fontSize: fontSize * 1.08,
          color: color,
          fontWeight: fontWeight,
          letterSpacing: letterSpacing,
          height: height,
          fontFamily: isWindows ? 'STXingkai' : 'Xingkai SC',
          fontFamilyFallback: isWindows
              ? const ['STKaiti', 'KaiTi', 'STXinwei', 'serif']
              : const ['STXingkai', 'Kaiti SC', 'Noto Serif CJK SC', 'serif'],
        );
      case 'sans':
        return TextStyle(
          fontSize: fontSize,
          color: color,
          fontWeight: fontWeight,
          letterSpacing: letterSpacing,
          height: height,
          fontFamily: isWindows ? 'DengXian' : 'Noto Sans CJK SC',
          fontFamilyFallback: isWindows
              ? const ['Microsoft YaHei UI', 'Segoe UI', 'sans-serif']
              : const ['Roboto', 'sans-serif'],
        );
      case 'serif':
      default:
        return TextStyle(
          fontSize: fontSize,
          color: color,
          fontWeight: fontWeight,
          letterSpacing: letterSpacing,
          height: height,
          fontFamily: isWindows ? 'STSong' : 'Noto Serif CJK SC',
          fontFamilyFallback: isWindows
              ? const ['STZhongsong', 'SimSun', 'Georgia', 'serif']
              : const ['Source Han Serif CN', 'Songti SC', 'Noto Serif', 'serif'],
        );
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HomeMottoPref &&
          _listEquals(phrases, other.phrases) &&
          rawText == other.rawText &&
          primaryIndex == other.primaryIndex &&
          clockStyle == other.clockStyle &&
          layout == other.layout &&
          fontStyle == other.fontStyle &&
          scale == other.scale &&
          scatter == other.scatter &&
          primaryWeight == other.primaryWeight &&
          secondaryWeight == other.secondaryWeight &&
          inkOpacity == other.inkOpacity;

  @override
  int get hashCode => Object.hash(
    Object.hashAll(phrases),
    rawText,
    primaryIndex,
    clockStyle,
    layout,
    fontStyle,
    scale,
    scatter,
    primaryWeight,
    secondaryWeight,
    inkOpacity,
  );

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
