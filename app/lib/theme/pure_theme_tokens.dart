import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Standard Pure Series preset accent metadata (strict order, ID, Chinese label & HEX
/// per `docs/PURE_SERIES_THEME_AND_APPEARANCE_SPEC.md` v1.0 §3).
@immutable
class PureAccentPreset {
  const PureAccentPreset({
    required this.id,
    required this.zhLabel,
    required this.enLabel,
    required this.hex,
    required this.color,
  });

  final String id;
  final String zhLabel;
  final String enLabel;
  final String hex;
  final Color color;
}

const List<PureAccentPreset> kPureAccentPresets = <PureAccentPreset>[
  PureAccentPreset(
    id: 'obsidian',
    zhLabel: '黑色',
    enLabel: 'Black',
    hex: '#09090B',
    color: Color(0xFF09090B),
  ),
  PureAccentPreset(
    id: 'glacier',
    zhLabel: '蓝色',
    enLabel: 'Blue',
    hex: '#2563EB',
    color: Color(0xFF2563EB),
  ),
  PureAccentPreset(
    id: 'aurora',
    zhLabel: '青色',
    enLabel: 'Cyan',
    hex: '#0284C7',
    color: Color(0xFF0284C7),
  ),
  PureAccentPreset(
    id: 'lavender',
    zhLabel: '紫色',
    enLabel: 'Purple',
    hex: '#6366F1',
    color: Color(0xFF6366F1),
  ),
  PureAccentPreset(
    id: 'emerald',
    zhLabel: '绿色',
    enLabel: 'Green',
    hex: '#10B981',
    color: Color(0xFF10B981),
  ),
  PureAccentPreset(
    id: 'amber',
    zhLabel: '橙色',
    enLabel: 'Orange',
    hex: '#F59E0B',
    color: Color(0xFFF59E0B),
  ),
];

/// Cross-app mathematically equivalent global theme surface & accent tokens
/// implementing `docs/PURE_SERIES_THEME_AND_APPEARANCE_SPEC.md` v1.0 §4.1–§4.7.
@immutable
class PureThemeTokens {
  const PureThemeTokens({
    required this.brightness,
    required this.inputColor,
    required this.isNeutral,
    required this.isObsidian,
    required this.autoAdjustedLight,
    required this.accent,
    required this.accentText,
    required this.onAccent,
    required this.canvasTop,
    required this.canvasMid,
    required this.canvasBottom,
    required this.auroraA,
    required this.auroraB,
    required this.auroraC,
    required this.tintSeed,
    required this.surfaceCardTopSolid,
    required this.surfaceCardBottomSolid,
    required this.surfacePanelTopSolid,
    required this.surfacePanelBottomSolid,
    required this.surfaceElevatedTopSolid,
    required this.surfaceElevatedBottomSolid,
    required this.surfacePillTop,
    required this.surfacePillBottom,
    required this.wellBgSolid,
    required this.slotTrackTint,
    required this.slotThumbSolid,
    required this.borderRgb,
    required this.refractRgb,
    required this.shadowRgb,
    required this.iconTrayBg,
    required this.selectedFill,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
  });

  final Brightness brightness;
  final Color inputColor;
  final bool isNeutral;
  final bool isObsidian;
  final bool autoAdjustedLight;

  final Color accent;
  final Color accentText;
  final Color onAccent;

  final Color canvasTop;
  final Color canvasMid;
  final Color canvasBottom;

  final Color auroraA;
  final Color auroraB;
  final Color auroraC;

  final Color tintSeed;

  final Color surfaceCardTopSolid;
  final Color surfaceCardBottomSolid;
  final Color surfacePanelTopSolid;
  final Color surfacePanelBottomSolid;
  final Color surfaceElevatedTopSolid;
  final Color surfaceElevatedBottomSolid;
  final Color surfacePillTop;
  final Color surfacePillBottom;
  final Color wellBgSolid;
  final Color slotTrackTint;
  final Color slotThumbSolid;

  final Color borderRgb;
  final Color refractRgb;
  final Color shadowRgb;
  final Color iconTrayBg;
  final Color selectedFill;

  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;

  bool get isDark => brightness == Brightness.dark;

  // Translucent optical surface tokens with spec-defined opacities (§4.4 & §4.5).
  Color get surfaceCardTop =>
      surfaceCardTopSolid.withValues(alpha: isDark ? 0.86 : 0.94);
  // The library sits on a tinted stage. Use Cloud's quiet card gradient
  // here while keeping the brighter editor and document surface intact.
  Color get libraryCardTop => isDark || isNeutral
      ? surfaceCardTop
      : _mixRgb(Colors.white, tintSeed, .115).withValues(alpha: .94);
  Color get surfaceCardBottom =>
      surfaceCardBottomSolid.withValues(alpha: isDark ? 0.80 : 0.88);
  Color get surfacePanelTop =>
      surfacePanelTopSolid.withValues(alpha: isDark ? 0.84 : 0.91);
  Color get surfacePanelBottom =>
      surfacePanelBottomSolid.withValues(alpha: isDark ? 0.78 : 0.84);
  Color get surfaceElevatedTop =>
      surfaceElevatedTopSolid.withValues(alpha: isDark ? 0.98 : 0.985);
  Color get surfaceElevatedBottom =>
      surfaceElevatedBottomSolid.withValues(alpha: isDark ? 0.96 : 0.965);
  Color get wellBg => wellBgSolid.withValues(alpha: isDark ? 0.72 : 0.82);
  Color get slotTrack => isDark
      ? slotTrackTint.withValues(alpha: 0.62)
      : Color.alphaBlend(
          const Color(0x57FFFFFF),
          slotTrackTint.withValues(alpha: 0.38),
        );
  Color get slotThumb =>
      slotThumbSolid.withValues(alpha: isDark ? 0.94 : 0.98);
  Color get border => borderRgb.withValues(alpha: isDark ? 0.14 : 0.18);
  Color get borderStrong => borderRgb.withValues(alpha: isDark ? 0.24 : 0.30);
  Color get refractBorder =>
      refractRgb.withValues(alpha: isDark ? 0.22 : 0.58);

  static final PureThemeTokens obsidianLight = PureThemeTokens.derive(
    const Color(0xFF09090B),
    Brightness.light,
  );

  static final PureThemeTokens obsidianDark = PureThemeTokens.derive(
    const Color(0xFF09090B),
    Brightness.dark,
  );

  /// Derives the complete token set from any input [Color] and [Brightness]
  /// using exact §4.1–§4.5 sRGB/HSL equations.
  factory PureThemeTokens.derive(Color input, Brightness brightness) {
    final r = _chan(input.r);
    final g = _chan(input.g);
    final b = _chan(input.b);
    final opaqueInput = Color.fromARGB(255, r, g, b);
    final inputHex = formatHexColor(opaqueInput);

    final hsl = _rgbToHsl(r, g, b);
    final h = hsl.$1;
    final s = hsl.$2;
    final maxC = math.max(r, math.max(g, b));
    final minC = math.min(r, math.min(g, b));
    final chroma = (maxC - minC) / 255.0;
    final origLum = relativeLuminance(opaqueInput);

    final isNeutral = (chroma <= 0.085) || (s < 0.12);
    final isObsidian = (inputHex == '#09090B') || (isNeutral && origLum < 0.03);
    final autoAdjustedLight = !isObsidian && (origLum > 0.45);

    final lightAccent = isObsidian
        ? const Color(0xFF141923)
        : (autoAdjustedLight
              ? _ensureMaxLum(opaqueInput, 0.36)
              : opaqueInput);
    final lightAccentText = isObsidian
        ? const Color(0xFF141923)
        : _ensureMaxLum(lightAccent, 0.125);

    final darkAccent = isObsidian
        ? const Color(0xFFF1F5FF)
        : _ensureMinLum(opaqueInput, 0.30, isNeutral);
    final darkAccentText = isObsidian
        ? const Color(0xFFF1F5FF)
        : _ensureMinLum(opaqueInput, 0.48, isNeutral);

    final isDark = brightness == Brightness.dark;
    final accent = isDark ? darkAccent : lightAccent;
    final accentText = isDark ? darkAccentText : lightAccentText;
    final onAccent = _pickOnAccent(accent);

    final sEnv = isNeutral ? 0.06 : _clampDouble(s, 0.56, 0.92);
    final hueA = isNeutral ? 218.0 : h;
    final hueB = isNeutral ? 226.0 : (h + 26.0) % 360.0;
    final hueC = isNeutral ? 204.0 : (h + 336.0) % 360.0;

    if (!isDark) {
      // §4.4 Light Mode
      final canvasTop = isNeutral
          ? _hslToRgb(218, 0.09, 0.895)
          : _hslToRgb(hueA, _clampDouble(sEnv * 0.86, 0.58, 0.84), 0.860);
      final canvasMid = isNeutral
          ? _hslToRgb(218, 0.08, 0.928)
          : _hslToRgb(hueA, _clampDouble(sEnv * 0.80, 0.52, 0.78), 0.900);
      final canvasBottom = isNeutral
          ? _hslToRgb(214, 0.07, 0.952)
          : _hslToRgb(hueC, _clampDouble(sEnv * 0.72, 0.46, 0.74), 0.930);

      final auroraA = isNeutral
          ? _hslToRgb(218, 0.10, 0.80)
          : _hslToRgb(hueA, _clampDouble(sEnv * 0.94, 0.68, 0.94), 0.72);
      final auroraB = isNeutral
          ? _hslToRgb(228, 0.08, 0.84)
          : _hslToRgb(hueB, _clampDouble(sEnv * 0.84, 0.58, 0.86), 0.76);
      final auroraC = isNeutral
          ? _hslToRgb(205, 0.09, 0.83)
          : _hslToRgb(hueC, _clampDouble(sEnv * 0.88, 0.62, 0.88), 0.75);

      final tintSeed = isNeutral
          ? _hslToRgb(218, 0.09, 0.54)
          : _hslToRgb(hueA, _clampDouble(sEnv * 0.88, 0.58, 0.88), 0.52);

      const white = Color(0xFFFFFFFF);
      final surfaceCardTopSolid = _mixRgb(
        white,
        tintSeed,
        isNeutral ? 0.012 : 0.045,
      );
      final surfaceCardBottomSolid = _mixRgb(
        white,
        tintSeed,
        isNeutral ? 0.042 : 0.125,
      );
      final surfacePanelTopSolid = _mixRgb(
        white,
        tintSeed,
        isNeutral ? 0.022 : 0.145,
      );
      final surfacePanelBottomSolid = _mixRgb(
        white,
        tintSeed,
        isNeutral ? 0.055 : 0.245,
      );
      final surfaceElevatedTopSolid = _mixRgb(
        white,
        tintSeed,
        isNeutral ? 0.008 : 0.030,
      );
      final surfaceElevatedBottomSolid = _mixRgb(
        white,
        tintSeed,
        isNeutral ? 0.034 : 0.095,
      );
      const surfacePillTop = white;
      final surfacePillBottom = _mixRgb(
        white,
        tintSeed,
        isNeutral ? 0.036 : 0.095,
      );
      final wellBgSolid = _mixRgb(white, tintSeed, isNeutral ? 0.075 : 0.175);
      final slotTrackTint = _mixRgb(white, tintSeed, isNeutral ? 0.130 : 0.300);
      final slotThumbSolid = _mixRgb(
        white,
        tintSeed,
        isNeutral ? 0.000 : 0.015,
      );

      final borderRgb = isNeutral
          ? const Color.fromARGB(255, 118, 126, 140)
          : tintSeed;
      final refractRgb = isNeutral
          ? _hslToRgb(218, 0.11, 0.78)
          : _hslToRgb(hueA, _clampDouble(sEnv * 0.88, 0.60, 0.88), 0.70);
      final shadowRgb = isNeutral
          ? const Color.fromARGB(255, 64, 72, 86)
          : _hslToRgb(hueA, _clampDouble(sEnv * 0.68, 0.44, 0.70), 0.45);
      final iconTrayBg = _mixRgb(white, tintSeed, isNeutral ? 0.080 : 0.165);
      final selectedFill = _mixRgb(white, tintSeed, isNeutral ? 0.065 : 0.225);

      const ink = Color(0xFF182032);
      final textPrimary = isNeutral ? ink : _mixRgb(ink, accentText, .45);
      final textSecondary = isNeutral
          ? const Color.fromARGB(255, 96, 104, 118)
          : _mixRgb(const Color.fromARGB(255, 94, 106, 126), shadowRgb, 0.22);
      final textMuted = isNeutral
          ? const Color.fromARGB(255, 138, 146, 160)
          : _mixRgb(const Color.fromARGB(255, 138, 150, 170), shadowRgb, 0.18);

      return PureThemeTokens(
        brightness: brightness,
        inputColor: opaqueInput,
        isNeutral: isNeutral,
        isObsidian: isObsidian,
        autoAdjustedLight: autoAdjustedLight,
        accent: accent,
        accentText: accentText,
        onAccent: onAccent,
        canvasTop: canvasTop,
        canvasMid: canvasMid,
        canvasBottom: canvasBottom,
        auroraA: auroraA,
        auroraB: auroraB,
        auroraC: auroraC,
        tintSeed: tintSeed,
        surfaceCardTopSolid: surfaceCardTopSolid,
        surfaceCardBottomSolid: surfaceCardBottomSolid,
        surfacePanelTopSolid: surfacePanelTopSolid,
        surfacePanelBottomSolid: surfacePanelBottomSolid,
        surfaceElevatedTopSolid: surfaceElevatedTopSolid,
        surfaceElevatedBottomSolid: surfaceElevatedBottomSolid,
        surfacePillTop: surfacePillTop,
        surfacePillBottom: surfacePillBottom,
        wellBgSolid: wellBgSolid,
        slotTrackTint: slotTrackTint,
        slotThumbSolid: slotThumbSolid,
        borderRgb: borderRgb,
        refractRgb: refractRgb,
        shadowRgb: shadowRgb,
        iconTrayBg: iconTrayBg,
        selectedFill: selectedFill,
        textPrimary: textPrimary,
        textSecondary: textSecondary,
        textMuted: textMuted,
      );
    }

    // §4.5 Dark Mode
    final canvasTop = isNeutral
        ? _hslToRgb(220, 0.08, 0.048)
        : _hslToRgb(hueA, _clampDouble(sEnv * 0.56, 0.36, 0.56), 0.066);
    final canvasMid = isNeutral
        ? _hslToRgb(220, 0.07, 0.072)
        : _hslToRgb(hueA, _clampDouble(sEnv * 0.52, 0.34, 0.52), 0.094);
    final canvasBottom = isNeutral
        ? _hslToRgb(216, 0.06, 0.098)
        : _hslToRgb(hueC, _clampDouble(sEnv * 0.46, 0.30, 0.48), 0.120);

    final auroraA = isNeutral
        ? _hslToRgb(220, 0.07, 0.28)
        : _hslToRgb(hueA, _clampDouble(sEnv * 0.88, 0.62, 0.88), 0.44);
    final auroraB = isNeutral
        ? _hslToRgb(228, 0.06, 0.24)
        : _hslToRgb(hueB, _clampDouble(sEnv * 0.80, 0.54, 0.80), 0.42);
    final auroraC = isNeutral
        ? _hslToRgb(208, 0.06, 0.23)
        : _hslToRgb(hueC, _clampDouble(sEnv * 0.80, 0.54, 0.82), 0.38);

    final tintSeed = isNeutral
        ? _hslToRgb(220, 0.06, 0.32)
        : _hslToRgb(hueA, _clampDouble(sEnv * 0.70, 0.44, 0.70), 0.34);

    final darkBaseTop = isNeutral
        ? const Color.fromARGB(255, 26, 28, 34)
        : _mixRgb(const Color.fromARGB(255, 22, 26, 34), tintSeed, 0.22);
    final darkBaseBottom = isNeutral
        ? const Color.fromARGB(255, 16, 18, 23)
        : _mixRgb(const Color.fromARGB(255, 13, 16, 23), tintSeed, 0.15);

    const white = Color(0xFFFFFFFF);
    const black = Color(0xFF000000);

    final surfaceCardTopSolid = _mixRgb(darkBaseTop, white, 0.025);
    final surfaceCardBottomSolid = darkBaseBottom;
    final surfacePanelTopSolid = darkBaseTop;
    final surfacePanelBottomSolid = _mixRgb(darkBaseBottom, black, 0.12);
    final surfaceElevatedTopSolid = _mixRgb(darkBaseTop, black, 0.06);
    final surfaceElevatedBottomSolid = _mixRgb(darkBaseBottom, black, 0.18);
    final surfacePillTop = _mixRgb(darkBaseTop, white, 0.075);
    final surfacePillBottom = _mixRgb(darkBaseTop, black, 0.04);
    final wellBgSolid = _mixRgb(
      const Color.fromARGB(255, 10, 12, 17),
      tintSeed,
      isNeutral ? 0.03 : 0.13,
    );
    final slotTrackTint = _mixRgb(
      const Color.fromARGB(255, 9, 11, 16),
      tintSeed,
      isNeutral ? 0.04 : 0.15,
    );
    final slotThumbSolid = _mixRgb(
      darkBaseTop,
      tintSeed,
      isNeutral ? 0.14 : 0.28,
    );

    final borderRgb = isNeutral
        ? const Color.fromARGB(255, 216, 222, 232)
        : _hslToRgb(hueA, _clampDouble(sEnv * 0.76, 0.52, 0.78), 0.66);
    final refractRgb = isNeutral
        ? const Color.fromARGB(255, 184, 192, 206)
        : _hslToRgb(hueA, _clampDouble(sEnv * 0.84, 0.58, 0.84), 0.62);
    const shadowRgb = Color.fromARGB(255, 0, 0, 0);
    final iconTrayBg = _mixRgb(
      darkBaseBottom,
      tintSeed,
      isNeutral ? 0.14 : 0.22,
    );
    final selectedFill = _mixRgb(
      darkBaseTop,
      tintSeed,
      isNeutral ? 0.12 : 0.22,
    );

    const ink = Color(0xFFF1F5FF);
    final textPrimary = isNeutral ? ink : _mixRgb(ink, accentText, .24);
    final textSecondary = isNeutral
        ? const Color.fromARGB(255, 156, 163, 175)
        : _mixRgb(const Color.fromARGB(255, 150, 162, 180), borderRgb, 0.18);
    final textMuted = isNeutral
        ? const Color.fromARGB(255, 107, 114, 128)
        : _mixRgb(const Color.fromARGB(255, 104, 116, 134), borderRgb, 0.14);

    return PureThemeTokens(
      brightness: brightness,
      inputColor: opaqueInput,
      isNeutral: isNeutral,
      isObsidian: isObsidian,
      autoAdjustedLight: autoAdjustedLight,
      accent: accent,
      accentText: accentText,
      onAccent: onAccent,
      canvasTop: canvasTop,
      canvasMid: canvasMid,
      canvasBottom: canvasBottom,
      auroraA: auroraA,
      auroraB: auroraB,
      auroraC: auroraC,
      tintSeed: tintSeed,
      surfaceCardTopSolid: surfaceCardTopSolid,
      surfaceCardBottomSolid: surfaceCardBottomSolid,
      surfacePanelTopSolid: surfacePanelTopSolid,
      surfacePanelBottomSolid: surfacePanelBottomSolid,
      surfaceElevatedTopSolid: surfaceElevatedTopSolid,
      surfaceElevatedBottomSolid: surfaceElevatedBottomSolid,
      surfacePillTop: surfacePillTop,
      surfacePillBottom: surfacePillBottom,
      wellBgSolid: wellBgSolid,
      slotTrackTint: slotTrackTint,
      slotThumbSolid: slotThumbSolid,
      borderRgb: borderRgb,
      refractRgb: refractRgb,
      shadowRgb: shadowRgb,
      iconTrayBg: iconTrayBg,
      selectedFill: selectedFill,
      textPrimary: textPrimary,
      textSecondary: textSecondary,
      textMuted: textMuted,
    );
  }

  PureThemeTokens lerp(PureThemeTokens other, double t) {
    return PureThemeTokens(
      brightness: t < 0.5 ? brightness : other.brightness,
      inputColor: Color.lerp(inputColor, other.inputColor, t)!,
      isNeutral: t < 0.5 ? isNeutral : other.isNeutral,
      isObsidian: t < 0.5 ? isObsidian : other.isObsidian,
      autoAdjustedLight: t < 0.5 ? autoAdjustedLight : other.autoAdjustedLight,
      accent: Color.lerp(accent, other.accent, t)!,
      accentText: Color.lerp(accentText, other.accentText, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      canvasTop: Color.lerp(canvasTop, other.canvasTop, t)!,
      canvasMid: Color.lerp(canvasMid, other.canvasMid, t)!,
      canvasBottom: Color.lerp(canvasBottom, other.canvasBottom, t)!,
      auroraA: Color.lerp(auroraA, other.auroraA, t)!,
      auroraB: Color.lerp(auroraB, other.auroraB, t)!,
      auroraC: Color.lerp(auroraC, other.auroraC, t)!,
      tintSeed: Color.lerp(tintSeed, other.tintSeed, t)!,
      surfaceCardTopSolid:
          Color.lerp(surfaceCardTopSolid, other.surfaceCardTopSolid, t)!,
      surfaceCardBottomSolid:
          Color.lerp(surfaceCardBottomSolid, other.surfaceCardBottomSolid, t)!,
      surfacePanelTopSolid:
          Color.lerp(surfacePanelTopSolid, other.surfacePanelTopSolid, t)!,
      surfacePanelBottomSolid: Color.lerp(
        surfacePanelBottomSolid,
        other.surfacePanelBottomSolid,
        t,
      )!,
      surfaceElevatedTopSolid: Color.lerp(
        surfaceElevatedTopSolid,
        other.surfaceElevatedTopSolid,
        t,
      )!,
      surfaceElevatedBottomSolid: Color.lerp(
        surfaceElevatedBottomSolid,
        other.surfaceElevatedBottomSolid,
        t,
      )!,
      surfacePillTop: Color.lerp(surfacePillTop, other.surfacePillTop, t)!,
      surfacePillBottom:
          Color.lerp(surfacePillBottom, other.surfacePillBottom, t)!,
      wellBgSolid: Color.lerp(wellBgSolid, other.wellBgSolid, t)!,
      slotTrackTint: Color.lerp(slotTrackTint, other.slotTrackTint, t)!,
      slotThumbSolid: Color.lerp(slotThumbSolid, other.slotThumbSolid, t)!,
      borderRgb: Color.lerp(borderRgb, other.borderRgb, t)!,
      refractRgb: Color.lerp(refractRgb, other.refractRgb, t)!,
      shadowRgb: Color.lerp(shadowRgb, other.shadowRgb, t)!,
      iconTrayBg: Color.lerp(iconTrayBg, other.iconTrayBg, t)!,
      selectedFill: Color.lerp(selectedFill, other.selectedFill, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
    );
  }

  /// Formats an opaque [Color] as uppercase `#RRGGBB`.
  static String formatHexColor(Color color) {
    final r = _chan(color.r).toRadixString(16).padLeft(2, '0');
    final g = _chan(color.g).toRadixString(16).padLeft(2, '0');
    final b = _chan(color.b).toRadixString(16).padLeft(2, '0');
    return '#$r$g$b'.toUpperCase();
  }

  /// WCAG 2.1 relative luminance using §4.1 threshold `0.03928`.
  static double relativeLuminance(Color color) {
    final r = _toLinear(_chan(color.r));
    final g = _toLinear(_chan(color.g));
    final b = _toLinear(_chan(color.b));
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
  }

  /// WCAG 2.1 contrast ratio between two opaque colors.
  static double contrastRatio(Color a, Color b) {
    final la = relativeLuminance(a);
    final lb = relativeLuminance(b);
    final hi = math.max(la, lb);
    final lo = math.min(la, lb);
    return (hi + 0.05) / (lo + 0.05);
  }

  /// Evaluates whether [color] triggers automatic light-mode contrast darkening
  /// per §2.4 & §4.2 (`origLum > 0.45`).
  static bool needsLightContrastAdjustment(Color color) {
    final opaque = Color.fromARGB(
      255,
      _chan(color.r),
      _chan(color.g),
      _chan(color.b),
    );
    final hex = formatHexColor(opaque);
    final lum = relativeLuminance(opaque);
    final maxC = math.max(
      _chan(opaque.r),
      math.max(_chan(opaque.g), _chan(opaque.b)),
    );
    final minC = math.min(
      _chan(opaque.r),
      math.min(_chan(opaque.g), _chan(opaque.b)),
    );
    final chroma = (maxC - minC) / 255.0;
    final s = _rgbToHsl(_chan(opaque.r), _chan(opaque.g), _chan(opaque.b)).$2;
    final isNeutral = (chroma <= 0.085) || (s < 0.12);
    final isObsidian = (hex == '#09090B') || (isNeutral && lum < 0.03);
    return !isObsidian && lum > 0.45;
  }

  static int _chan(double unit) => (unit * 255.0).round().clamp(0, 255);

  static double _clampDouble(double v, double lo, double hi) =>
      math.max(lo, math.min(hi, v));

  static double _toLinear(int c) {
    final n = c / 255.0;
    if (n <= 0.03928) return n / 12.92;
    return math.pow((n + 0.055) / 1.055, 2.4).toDouble();
  }

  static Color _mixRgb(Color a, Color b, double t) {
    final ar = _chan(a.r);
    final ag = _chan(a.g);
    final ab = _chan(a.b);
    final br = _chan(b.r);
    final bg = _chan(b.g);
    final bb = _chan(b.b);
    return Color.fromARGB(
      255,
      (ar * (1.0 - t) + br * t).round().clamp(0, 255),
      (ag * (1.0 - t) + bg * t).round().clamp(0, 255),
      (ab * (1.0 - t) + bb * t).round().clamp(0, 255),
    );
  }

  static (double, double, double) _rgbToHsl(int r, int g, int b) {
    final rn = r / 255.0;
    final gn = g / 255.0;
    final bn = b / 255.0;
    final maxV = math.max(rn, math.max(gn, bn));
    final minV = math.min(rn, math.min(gn, bn));
    final l = (maxV + minV) / 2.0;
    if (maxV == minV) {
      return (0.0, 0.0, l);
    }
    final d = maxV - minV;
    final s = l > 0.5 ? d / (2.0 - maxV - minV) : d / (maxV + minV);
    double h;
    if (maxV == rn) {
      h = (gn - bn) / d + (gn < bn ? 6.0 : 0.0);
    } else if (maxV == gn) {
      h = (bn - rn) / d + 2.0;
    } else {
      h = (rn - gn) / d + 4.0;
    }
    h *= 60.0;
    if (h >= 360.0) h -= 360.0;
    if (h < 0.0) h += 360.0;
    return (h, s, l);
  }

  static double _hueToChannel(double p, double q, double t) {
    var tt = t;
    if (tt < 0.0) tt += 1.0;
    if (tt > 1.0) tt -= 1.0;
    if (tt < 1.0 / 6.0) return p + (q - p) * 6.0 * tt;
    if (tt < 1.0 / 2.0) return q;
    if (tt < 2.0 / 3.0) return p + (q - p) * (2.0 / 3.0 - tt) * 6.0;
    return p;
  }

  static Color _hslToRgb(double hDeg, double s, double l) {
    final hn = ((hDeg % 360.0) + 360.0) % 360.0 / 360.0;
    final sc = _clampDouble(s, 0.0, 1.0);
    final lc = _clampDouble(l, 0.0, 1.0);
    if (sc == 0.0) {
      final v = (lc * 255.0).round().clamp(0, 255);
      return Color.fromARGB(255, v, v, v);
    }
    final q = lc < 0.5 ? lc * (1.0 + sc) : lc + sc - lc * sc;
    final p = 2.0 * lc - q;
    final r = (_hueToChannel(p, q, hn + 1.0 / 3.0).clamp(0.0, 1.0) * 255.0)
        .round()
        .clamp(0, 255);
    final g = (_hueToChannel(p, q, hn).clamp(0.0, 1.0) * 255.0)
        .round()
        .clamp(0, 255);
    final b = (_hueToChannel(p, q, hn - 1.0 / 3.0).clamp(0.0, 1.0) * 255.0)
        .round()
        .clamp(0, 255);
    return Color.fromARGB(255, r, g, b);
  }

  static Color _ensureMaxLum(Color rgb, double maxLum) {
    if (relativeLuminance(rgb) <= maxLum) return rgb;
    final hsl = _rgbToHsl(_chan(rgb.r), _chan(rgb.g), _chan(rgb.b));
    final h = hsl.$1;
    final sat = math.min(0.95, hsl.$2);
    var lo = 0.0;
    var hi = hsl.$3;
    var best = const Color.fromARGB(255, 24, 32, 50);
    for (var i = 0; i < 18; i++) {
      final mid = (lo + hi) * 0.5;
      final cand = _hslToRgb(h, sat, mid);
      if (relativeLuminance(cand) <= maxLum) {
        best = cand;
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return best;
  }

  static Color _ensureMinLum(Color rgb, double minLum, bool isNeutral) {
    if (relativeLuminance(rgb) >= minLum) return rgb;
    final hsl = _rgbToHsl(_chan(rgb.r), _chan(rgb.g), _chan(rgb.b));
    final h = hsl.$1;
    final sat = isNeutral
        ? math.min(0.08, hsl.$2)
        : _clampDouble(hsl.$2, 0.48, 0.90);
    var lo = hsl.$3;
    var hi = 0.90;
    var best = const Color.fromARGB(255, 226, 232, 240);
    for (var i = 0; i < 18; i++) {
      final mid = (lo + hi) * 0.5;
      final cand = _hslToRgb(h, sat, mid);
      if (relativeLuminance(cand) >= minLum) {
        best = cand;
        hi = mid;
      } else {
        lo = mid;
      }
    }
    return best;
  }

  static Color _pickOnAccent(Color bgRgb) {
    const white = Color(0xFFFFFFFF);
    const ink = Color(0xFF0B101B);
    final whiteContrast = contrastRatio(white, bgRgb);
    if (whiteContrast >= 4.0) return white;
    final inkContrast = contrastRatio(ink, bgRgb);
    return whiteContrast >= inkContrast ? white : ink;
  }
}
