import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../release_info.dart';
import 'accent.dart';
import 'glass_surface.dart';
import 'pure_theme_tokens.dart';

export 'pure_theme_tokens.dart' show PureAccentPreset, PureThemeTokens, kPureAccentPresets;

const accentAmber = Color(0xFFB78343);
const accentBlue = Color(0xFF111827);
const accentViolet = Color(0xFF4B5F96);

/// Shared geometry and spacing tokens for Precision Studio UI.
/// Interactive touch targets remain >= 48 dp on touch surfaces.
abstract final class RecordingStyle {
  static const pagePadding = 20.0;
  static const radius = 14.0;
  static const subCardRadius = 14.0;
  static const cardRadius = 18.0;
  static const sheetRadius = 24.0;
  static const contentWidth = 1120.0;
  static const innerPageMaxWidth = 720.0;
  static const version = releaseVersion;
  static const build = releaseBuild;
}

/// System status bar and navigation bar overlay style tuned for Alabaster
/// (light) and Carbon Studio (dark) canvases.
SystemUiOverlayStyle recordingSystemOverlayStyle(Brightness brightness) {
  final isDark = brightness == Brightness.dark;
  final base = isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark;
  return base.copyWith(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
    statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
    systemStatusBarContrastEnforced: false,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarDividerColor: Colors.transparent,
    systemNavigationBarIconBrightness:
        isDark ? Brightness.light : Brightness.dark,
    systemNavigationBarContrastEnforced: false,
  );
}

/// Smooth continuous superellipse (squircle) border helper.
OutlinedBorder squircleShape(
  double radius, {
  BorderSide side = BorderSide.none,
}) {
  if (radius <= 0) {
    return RoundedRectangleBorder(side: side);
  }
  if (radius >= 400) {
    return StadiumBorder(side: side);
  }
  return RoundedSuperellipseBorder(
    borderRadius: BorderRadius.circular(radius),
    side: side,
  );
}

/// Luminous Mist Pastel White semantic surface & ink tokens.
/// - Light: Clean luminous mist-white canvas (`#F6F8FD`) infused with subtle
///   lavender-blue (`#E8EEFC`) and ice-mint (`#E9F6F4`) ambient blooms, pure
///   floating white cards (`#FFFFFF`), refined cool-mist borders (`#E3E9F5`),
///   soft indigo-slate shadows (`#2B3B6B`), and deep ocean ink (`#131B2E`).
/// - Dark: Midnight Mist Obsidian (`#0C1018`) with refined deep-slate surfaces
///   (`#151B28` / `#1A2232`), cool crisp edges, and luminous soft-white ink.
@immutable
class PaperPalette extends ThemeExtension<PaperPalette> {
  const PaperPalette({
    required this.canvas,
    required this.sidebar,
    required this.surface,
    required this.elevated,
    required this.subtleFill,
    required this.hairline,
    required this.hairlineStrong,
    required this.ink,
    required this.inkMuted,
    required this.inkSubtle,
    required this.cinnabar,
    required this.jade,
    required this.amberGlow,
    this.explicitTokens,
  });

  factory PaperPalette.fromTokens(PureThemeTokens tokens) {
    final dark = tokens.isDark;
    return PaperPalette(
      canvas: tokens.canvasMid,
      sidebar: tokens.canvasBottom,
      surface: tokens.surfaceCardTopSolid,
      elevated: tokens.surfaceElevatedTopSolid,
      subtleFill: tokens.wellBgSolid,
      hairline: tokens.border,
      hairlineStrong: tokens.borderStrong,
      ink: tokens.textPrimary,
      inkMuted: tokens.textSecondary,
      inkSubtle: tokens.textMuted,
      cinnabar: dark ? const Color(0xFFE07A88) : const Color(0xFFB84B59),
      jade: dark ? const Color(0xFF4ADE80) : const Color(0xFF15803D),
      amberGlow: dark ? const Color(0xFFFBBF24) : const Color(0xFFF59E0B),
      explicitTokens: tokens,
    );
  }

  final Color canvas;
  final Color sidebar;
  final Color surface;
  final Color elevated;
  final Color subtleFill;
  final Color hairline;
  final Color hairlineStrong;
  final Color ink;
  final Color inkMuted;
  final Color inkSubtle;
  final Color cinnabar;
  final Color jade;
  final Color amberGlow;
  final PureThemeTokens? explicitTokens;

  bool get _isDark =>
      explicitTokens != null
          ? explicitTokens!.isDark
          : canvas.computeLuminance() < 0.2;

  PureThemeTokens get tokens =>
      explicitTokens ??
      (_isDark ? PureThemeTokens.obsidianDark : PureThemeTokens.obsidianLight);

  Color get sheet => surface;
  Color get linen => sidebar;
  Color get sage => jade;
  Color get success => jade;
  Color get terracotta => cinnabar;

  /// Theme-tinted soft surfaces shared across navigation, chips & AI.
  Color get mistLavender => tokens.iconTrayBg;
  Color get mistMint =>
      Color.lerp(tokens.iconTrayBg, tokens.canvasBottom, 0.35)!;
  Color get mistIce => tokens.selectedFill;

  /// Clean, high-opacity floating menu tokens derived from the active accent.
  Color get menuSurface => tokens.surfaceElevatedTop;
  Color get menuSurfaceTint => tokens.surfaceElevatedBottom;
  Color get menuBorder => tokens.refractBorder;
  Color get menuActiveFill => tokens.selectedFill;
  Color get menuActiveBorder =>
      tokens.accent.withValues(alpha: _isDark ? 0.32 : 0.26);
  Color get menuActiveInk => tokens.accentText;

  Color get rowDivider => tokens.border;
  Color get iconBoxFill => tokens.iconTrayBg;
  Color get accentSoft => tokens.selectedFill;
  Color get amberSoft => amberGlow.withValues(alpha: _isDark ? 0.20 : 0.14);
  Color get shadow =>
      tokens.shadowRgb.withValues(alpha: _isDark ? 0.48 : 0.16);

  /// Water-Drop Micro-Crystal Optical Tokens driven by active theme accent.
  Color get surfaceCardTop => tokens.surfaceCardTop;
  Color get surfaceCardBottom => tokens.surfaceCardBottom;
  Color get surfacePanelTop => tokens.surfacePanelTop;
  Color get surfacePanelBottom => tokens.surfacePanelBottom;
  Color get surfacePillWhiteTop => tokens.surfacePillTop;
  Color get surfacePillWhiteBottom => tokens.surfacePillBottom;
  Color get surfacePillPrimaryTop =>
      Color.lerp(tokens.accent, Colors.white, _isDark ? 0.04 : 0.10)!;
  Color get surfacePillPrimaryBottom => tokens.accent;

  /// CNC recessed slot track & spring-elevated thumb tokens.
  Color get slotTrackFill => tokens.slotTrack;
  Color get slotThumbFill => tokens.slotThumb;

  /// Optical specular crescent highlight (top) and theme refraction rim (bottom).
  Color get specularTopColor => _isDark
      ? const Color(0x2AFFFFFF)
      : Color.lerp(Colors.white, tokens.borderRgb, 0.35)!.withValues(alpha: 0.36);
  Color get refractBottomColor => tokens.refractBorder;

  /// Pure Optical Liquid Glass v3 / Water-Drop compatibility tokens.
  Color get glassBorder => refractBottomColor;
  Color get glassBorderHover =>
      tokens.accent.withValues(alpha: _isDark ? 0.38 : 0.34);
  Color get glassTopSheen => specularTopColor;
  Color get glassSurfaceFill => surfacePanelBottom;
  Color get glassSurfaceElevated => surfacePanelTop;
  Color get islandTrackFill => slotTrackFill;
  Color get islandBorder => specularTopColor;
  Color get islandOuterHairline => refractBottomColor;
  Color get islandThumbFill => slotThumbFill;
  Color get countBadgeFill => tokens.wellBg;
  Color get listDividerSoft => tokens.border;

  /// Subtle book-spine crease shadow & specular highlight tokens.
  Color get spineShadow =>
      _isDark ? const Color(0x66000000) : tokens.shadowRgb.withValues(alpha: 0.11);
  Color get spineHighlight =>
      _isDark ? const Color(0x1EE8F1FF) : const Color(0xE8FFFFFF);

  /// Refined PDF micro-pill badge tokens.
  Color get pdfBadgeBg =>
      _isDark ? tokens.selectedFill : tokens.iconTrayBg;
  Color get pdfBadgeInk => tokens.accentText;
  Color get pdfBadgeBorder =>
      tokens.accent.withValues(alpha: _isDark ? 0.34 : 0.28);

  /// Warm luminous star gold tailored for book covers.
  Color get coverStarGold =>
      _isDark ? const Color(0xFFFBBF24) : const Color(0xFFF59E0B);

  /// Six curated low-saturation hardcover subtle washes tinted with current theme.
  List<Color> get hardcoverWashPalette => _isDark
      ? [
          tokens.surfaceCardTopSolid,
          tokens.iconTrayBg,
          tokens.selectedFill,
          Color.lerp(tokens.surfaceCardTopSolid, tokens.auroraA, 0.18)!,
          Color.lerp(tokens.surfaceCardTopSolid, tokens.auroraB, 0.16)!,
          Color.lerp(tokens.surfaceCardTopSolid, tokens.auroraC, 0.16)!,
        ]
      : [
          tokens.surfaceCardBottomSolid,
          tokens.iconTrayBg,
          tokens.selectedFill,
          Color.lerp(tokens.surfaceCardTopSolid, tokens.auroraA, 0.14)!,
          Color.lerp(tokens.surfaceCardTopSolid, tokens.auroraB, 0.14)!,
          Color.lerp(tokens.surfaceCardTopSolid, tokens.auroraC, 0.14)!,
        ];

  /// Deterministically maps a book title/path to a serene hardcover mist wash.
  Color hardcoverWashFor(String seed) {
    final palette = hardcoverWashPalette;
    if (seed.isEmpty) return palette.first;
    var hash = 2166136261;
    for (final unit in seed.codeUnits) {
      hash ^= unit;
      hash = (hash * 16777619) & 0x7fffffff;
    }
    return palette[hash % palette.length];
  }

  List<BoxShadow> get waterDropCardShadows => _isDark
      ? const [
          BoxShadow(
            color: Color(0x7A000000),
            blurRadius: 34,
            spreadRadius: -4,
            offset: Offset(0, 14),
          ),
          BoxShadow(
            color: Color(0x59050A19),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ]
      : [
          BoxShadow(
            color: tokens.shadowRgb.withValues(alpha: 0.16),
            blurRadius: 28,
            spreadRadius: -4,
            offset: const Offset(0, 12),
          ),
          BoxShadow(
            color: tokens.shadowRgb.withValues(alpha: 0.09),
            blurRadius: 10,
            spreadRadius: -2,
            offset: const Offset(0, 4),
          ),
        ];

  List<BoxShadow> get waterDropPillShadows => _isDark
      ? const [
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 18,
            spreadRadius: -2,
            offset: Offset(0, 6),
          ),
          BoxShadow(
            color: Color(0x40050A19),
            blurRadius: 6,
            offset: Offset(0, 2),
          ),
        ]
      : [
          BoxShadow(
            color: tokens.shadowRgb.withValues(alpha: 0.16),
            blurRadius: 16,
            spreadRadius: -2,
            offset: const Offset(0, 6),
          ),
          BoxShadow(
            color: tokens.shadowRgb.withValues(alpha: 0.09),
            blurRadius: 5,
            offset: const Offset(0, 2),
          ),
        ];

  List<BoxShadow> get waterDropThumbShadows => _isDark
      ? const [
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 10,
            offset: Offset(0, 3),
          ),
        ]
      : [
          BoxShadow(
            color: tokens.shadowRgb.withValues(alpha: 0.18),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ];

  List<BoxShadow> get islandShadows => waterDropPillShadows;

  List<BoxShadow> get shelfBookShadows => waterDropCardShadows;

  List<BoxShadow> get shelfBookHoverShadows => _isDark
      ? [
          const BoxShadow(
            color: Color(0x8C000000),
            blurRadius: 36,
            spreadRadius: -4,
            offset: Offset(0, 16),
          ),
          BoxShadow(
            color: tokens.accent.withValues(alpha: 0.16),
            blurRadius: 18,
            offset: const Offset(0, 4),
          ),
        ]
      : [
          BoxShadow(
            color: tokens.shadowRgb.withValues(alpha: 0.21),
            blurRadius: 34,
            spreadRadius: -4,
            offset: const Offset(0, 16),
          ),
          BoxShadow(
            color: tokens.shadowRgb.withValues(alpha: 0.11),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ];

  List<BoxShadow> get crystalPanelShadows => waterDropCardShadows;

  Color tintWash(Color color, {double? alpha}) =>
      color.withValues(alpha: alpha ?? (_isDark ? 0.16 : 0.08));

  List<BoxShadow> get cardShadows => waterDropCardShadows;

  List<BoxShadow> get floatingShadows => _isDark
      ? const [
          BoxShadow(
            color: Color(0x8A000000),
            blurRadius: 34,
            offset: Offset(0, 14),
          ),
        ]
      : [
          BoxShadow(
            color: tokens.shadowRgb.withValues(alpha: 0.10),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
          BoxShadow(
            color: tokens.shadowRgb.withValues(alpha: 0.16),
            blurRadius: 30,
            offset: const Offset(0, 14),
          ),
        ];

  List<BoxShadow> get menuShadows => floatingShadows;

  static const light = PaperPalette(
    canvas: Color(0xFFEBECEE),
    sidebar: Color(0xFFF2F3F4),
    surface: Color(0xFFFDFEFE),
    elevated: Color(0xFFFEFEFF),
    subtleFill: Color(0xFFF5F6F7),
    hairline: Color(0x2E767E8C),
    hairlineStrong: Color(0x4D767E8C),
    ink: Color(0xFF182032),
    inkMuted: Color(0xFF606876),
    inkSubtle: Color(0xFF8A92A0),
    cinnabar: Color(0xFFB84B59),
    jade: Color(0xFF15803D),
    amberGlow: Color(0xFFF59E0B),
  );

  static const dark = PaperPalette(
    canvas: Color(0xFF111214),
    sidebar: Color(0xFF17191A),
    surface: Color(0xFF202228),
    elevated: Color(0xFF181A20),
    subtleFill: Color(0xFF0C0E13),
    hairline: Color(0x24D8DEE8),
    hairlineStrong: Color(0x3DD8DEE8),
    ink: Color(0xFFF1F5FF),
    inkMuted: Color(0xFF9CA3AF),
    inkSubtle: Color(0xFF6B7280),
    cinnabar: Color(0xFFE07A88),
    jade: Color(0xFF4ADE80),
    amberGlow: Color(0xFFFBBF24),
  );

  static PaperPalette of(BuildContext context) =>
      Theme.of(context).extension<PaperPalette>() ??
      (Theme.of(context).brightness == Brightness.dark ? dark : light);

  @override
  PaperPalette copyWith({
    Color? canvas,
    Color? sidebar,
    Color? surface,
    Color? elevated,
    Color? subtleFill,
    Color? hairline,
    Color? hairlineStrong,
    Color? ink,
    Color? inkMuted,
    Color? inkSubtle,
    Color? cinnabar,
    Color? jade,
    Color? amberGlow,
    PureThemeTokens? tokens,
  }) {
    return PaperPalette(
      canvas: canvas ?? this.canvas,
      sidebar: sidebar ?? this.sidebar,
      surface: surface ?? this.surface,
      elevated: elevated ?? this.elevated,
      subtleFill: subtleFill ?? this.subtleFill,
      hairline: hairline ?? this.hairline,
      hairlineStrong: hairlineStrong ?? this.hairlineStrong,
      ink: ink ?? this.ink,
      inkMuted: inkMuted ?? this.inkMuted,
      inkSubtle: inkSubtle ?? this.inkSubtle,
      cinnabar: cinnabar ?? this.cinnabar,
      jade: jade ?? this.jade,
      amberGlow: amberGlow ?? this.amberGlow,
      explicitTokens: tokens ?? explicitTokens,
    );
  }

  @override
  PaperPalette lerp(ThemeExtension<PaperPalette>? other, double t) {
    if (other is! PaperPalette) return this;
    return PaperPalette(
      canvas: Color.lerp(canvas, other.canvas, t)!,
      sidebar: Color.lerp(sidebar, other.sidebar, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      elevated: Color.lerp(elevated, other.elevated, t)!,
      subtleFill: Color.lerp(subtleFill, other.subtleFill, t)!,
      hairline: Color.lerp(hairline, other.hairline, t)!,
      hairlineStrong: Color.lerp(hairlineStrong, other.hairlineStrong, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      inkMuted: Color.lerp(inkMuted, other.inkMuted, t)!,
      inkSubtle: Color.lerp(inkSubtle, other.inkSubtle, t)!,
      cinnabar: Color.lerp(cinnabar, other.cinnabar, t)!,
      jade: Color.lerp(jade, other.jade, t)!,
      amberGlow: Color.lerp(amberGlow, other.amberGlow, t)!,
      explicitTokens: tokens.lerp(other.tokens, t),
    );
  }
}

/// Elastic liquid-glass page transition: crisp slight lift + spring settle on
/// enter, airy recede on exit. Honors `disableAnimations`.
class LiquidSpringPageTransitionsBuilder extends PageTransitionsBuilder {
  const LiquidSpringPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final enterCurve = CurvedAnimation(
      parent: animation,
      curve: LiquidCurves.springSettle,
      reverseCurve: Curves.easeInCubic,
    );
    final fade = CurvedAnimation(
      parent: animation,
      curve: const Interval(0.0, 0.72, curve: Curves.easeOutCubic),
      reverseCurve: Curves.easeInCubic,
    );
    return FadeTransition(
      opacity: fade,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0.032, 0.0),
          end: Offset.zero,
        ).animate(enterCurve),
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.982, end: 1.0).animate(enterCurve),
          child: child,
        ),
      ),
    );
  }
}

ThemeData recordingTheme(
  Brightness brightness, {
  String glassEffects = 'light',
  String? accent = 'obsidian',
  String accentHex = '',
}) {
  final dark = brightness == Brightness.dark;
  final resolvedAccent = normalizeAccentId(accent, hex: accentHex);
  final seed = accentColor(resolvedAccent, accentHex);
  final tokens = PureThemeTokens.derive(seed, brightness);
  final paper = PaperPalette.fromTokens(tokens);
  final primary = tokens.accent;
  final onPrimary = tokens.onAccent;
  final secondary = tokens.textSecondary;

  final baseScheme = ColorScheme(
    brightness: brightness,
    primary: primary,
    onPrimary: onPrimary,
    secondary: secondary,
    onSecondary: dark ? const Color(0xFF080C16) : const Color(0xFFF9FBFF),
    error: paper.cinnabar,
    onError: dark ? const Color(0xFF080C16) : const Color(0xFFFFFFFF),
    surface: paper.surface,
    onSurface: paper.ink,
  );

  final scheme = baseScheme.copyWith(
    primary: primary,
    onPrimary: onPrimary,
    primaryContainer: tokens.iconTrayBg,
    onPrimaryContainer: tokens.accentText,
    secondary: secondary,
    onSecondary: dark ? const Color(0xFF0C1018) : const Color(0xFFF9FBFF),
    secondaryContainer: tokens.selectedFill,
    onSecondaryContainer: tokens.accentText,
    surface: paper.surface,
    surfaceContainerLowest: paper.elevated,
    surfaceContainerLow: paper.surface,
    surfaceContainer: paper.sidebar,
    surfaceContainerHigh: paper.subtleFill,
    surfaceContainerHighest: paper.subtleFill,
    onSurface: paper.ink,
    onSurfaceVariant: paper.inkMuted,
    outline: paper.hairlineStrong,
    outlineVariant: paper.hairline,
    error: paper.cinnabar,
    errorContainer: dark
        ? const Color(0xFF331D24)
        : const Color(0xFFFCEEEF),
    onErrorContainer: dark
        ? const Color(0xFFF9D0D5)
        : const Color(0xFF7D2532),
  );

  return ThemeData(
    useMaterial3: true,
    extensions: [GlassStyle(mode: glassEffects), paper],
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: LiquidSpringPageTransitionsBuilder(),
        TargetPlatform.windows: LiquidSpringPageTransitionsBuilder(),
        TargetPlatform.linux: LiquidSpringPageTransitionsBuilder(),
        TargetPlatform.macOS: LiquidSpringPageTransitionsBuilder(),
        TargetPlatform.iOS: LiquidSpringPageTransitionsBuilder(),
      },
    ),
    colorScheme: scheme,
    scaffoldBackgroundColor: paper.canvas,
    dividerColor: paper.hairline,
    dividerTheme: DividerThemeData(
      color: paper.rowDivider,
      thickness: 1.0,
      space: 1.0,
    ),
    splashFactory: NoSplash.splashFactory,
    splashColor: Colors.transparent,
    highlightColor: Colors.transparent,
    textTheme: TextTheme(
      displaySmall: TextStyle(
        fontSize: 32,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.8,
        height: 1.16,
        color: paper.ink,
      ),
      headlineSmall: TextStyle(
        fontSize: 22.5,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.45,
        height: 1.24,
        color: paper.ink,
      ),
      titleLarge: TextStyle(
        fontSize: 18.5,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
        height: 1.3,
        color: paper.ink,
      ),
      titleMedium: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.15,
        height: 1.36,
        color: paper.ink,
      ),
      titleSmall: TextStyle(
        fontSize: 13.8,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.05,
        height: 1.38,
        color: paper.ink,
      ),
      bodyLarge: TextStyle(fontSize: 15.5, height: 1.65, color: paper.ink),
      bodyMedium: TextStyle(fontSize: 14, height: 1.56, color: paper.ink),
      bodySmall: TextStyle(fontSize: 12.5, height: 1.46, color: paper.inkMuted),
      labelLarge: TextStyle(
        fontSize: 13.2,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.02,
        color: paper.ink,
      ),
      labelMedium: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.06,
        color: paper.inkMuted,
      ),
      labelSmall: TextStyle(
        fontSize: 11.2,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.1,
        color: paper.inkMuted,
      ),
    ),
    appBarTheme: AppBarTheme(
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      backgroundColor: Colors.transparent,
      foregroundColor: paper.ink,
      systemOverlayStyle: recordingSystemOverlayStyle(brightness),
      iconTheme: IconThemeData(color: paper.ink, size: 20),
      actionsIconTheme: IconThemeData(color: paper.inkMuted, size: 20),
      titleTextStyle: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
        color: paper.ink,
        fontFamily: Platform.isWindows ? 'Microsoft YaHei UI' : null,
      ),
      centerTitle: false,
      toolbarHeight: 52,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      surfaceTintColor: Colors.transparent,
      color: paper.surface,
      shape: squircleShape(
        20,
        side: BorderSide(color: paper.hairline, width: 1),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      elevation: dark ? 14 : 10,
      shadowColor: dark
          ? Colors.black.withValues(alpha: 0.52)
          : tokens.shadowRgb.withValues(alpha: 0.16),
      surfaceTintColor: Colors.transparent,
      color: paper.menuSurface,
      menuPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          fontSize: 13.8,
          fontWeight: FontWeight.w500,
          color: states.contains(WidgetState.disabled)
              ? paper.inkSubtle
              : paper.ink,
        ),
      ),
      shape: squircleShape(
        16,
        side: BorderSide(color: paper.menuBorder, width: 1),
      ),
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(paper.menuSurface),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: WidgetStatePropertyAll(dark ? 14 : 10),
        shadowColor: WidgetStatePropertyAll(
          dark
              ? Colors.black.withValues(alpha: 0.52)
              : tokens.shadowRgb.withValues(alpha: 0.16),
        ),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        ),
        shape: WidgetStatePropertyAll(
          squircleShape(16, side: BorderSide(color: paper.menuBorder, width: 1)),
        ),
      ),
    ),
    dropdownMenuTheme: DropdownMenuThemeData(
      menuStyle: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(paper.menuSurface),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: WidgetStatePropertyAll(dark ? 14 : 10),
        shadowColor: WidgetStatePropertyAll(
          dark
              ? Colors.black.withValues(alpha: 0.52)
              : tokens.shadowRgb.withValues(alpha: 0.16),
        ),
        shape: WidgetStatePropertyAll(
          squircleShape(16, side: BorderSide(color: paper.menuBorder, width: 1)),
        ),
      ),
    ),
    chipTheme: ChipThemeData(
      surfaceTintColor: Colors.transparent,
      backgroundColor: tokens.wellBg,
      selectedColor: tokens.selectedFill,
      side: BorderSide.none,
      labelStyle: TextStyle(
        fontSize: 12.8,
        fontWeight: FontWeight.w500,
        color: paper.ink,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: tokens.wellBg,
      hintStyle: TextStyle(color: paper.inkSubtle, fontSize: 14),
      labelStyle: TextStyle(color: paper.inkMuted, fontSize: 13.5),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: tokens.border, width: 1),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: tokens.border, width: 1),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(
          color: primary.withValues(alpha: dark ? 0.88 : 0.78),
          width: 1.5,
        ),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: paper.menuSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 12,
      shadowColor: dark
          ? Colors.black.withValues(alpha: 0.56)
          : tokens.shadowRgb.withValues(alpha: 0.16),
      modalBarrierColor: const Color(0xFF131D36).withValues(
        alpha: dark ? 0.56 : 0.18,
      ),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(RecordingStyle.sheetRadius),
        ),
      ),
      dragHandleColor: paper.hairlineStrong,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: paper.menuSurface,
      surfaceTintColor: Colors.transparent,
      elevation: 14,
      shadowColor: dark
          ? Colors.black.withValues(alpha: 0.56)
          : tokens.shadowRgb.withValues(alpha: 0.16),
      shape: squircleShape(
        22,
        side: BorderSide(color: paper.menuBorder, width: 1),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return onPrimary;
        return dark ? const Color(0xFFD5DCE8) : Colors.white;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return primary;
        return tokens.wellBg;
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return Colors.transparent;
        return tokens.borderStrong;
      }),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: primary,
      linearTrackColor: tokens.wellBg,
      circularTrackColor: tokens.wellBg,
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStatePropertyAll(
        tokens.borderRgb.withValues(alpha: dark ? 0.34 : 0.30),
      ),
      radius: const Radius.circular(999),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        elevation: 0,
        minimumSize: const Size(0, 42),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        backgroundColor: primary,
        foregroundColor: onPrimary,
        textStyle: const TextStyle(fontSize: 13.8, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        elevation: 0,
        minimumSize: const Size(0, 42),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        foregroundColor: paper.ink,
        side: BorderSide.none,
        backgroundColor: dark ? tokens.wellBg : paper.mistIce,
        textStyle: const TextStyle(fontSize: 13.8, fontWeight: FontWeight.w500),
        shape: const StadiumBorder(),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 38),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        foregroundColor: tokens.accentText,
        textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      elevation: 2,
      highlightElevation: 5,
      backgroundColor: primary,
      foregroundColor: onPrimary,
      shape: squircleShape(16),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: paper.inkMuted,
      textColor: paper.ink,
      selectedColor: paper.menuActiveInk,
      selectedTileColor: paper.menuActiveFill,
      shape: squircleShape(13),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: primary,
      inactiveTrackColor: paper.hairlineStrong,
      thumbColor: primary,
      overlayColor: primary.withValues(alpha: 0.14),
      trackHeight: 4,
    ),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      side: BorderSide(color: paper.hairlineStrong, width: 1.5),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? const Color(0xFF1F2A3E) : const Color(0xFF131B2E),
      contentTextStyle: const TextStyle(
        color: Color(0xFFF6F9FF),
        fontSize: 13.5,
        fontWeight: FontWeight.w500,
      ),
      shape: squircleShape(14),
    ),
    fontFamily: Platform.isWindows ? 'Microsoft YaHei UI' : null,
    fontFamilyFallback: const [
      'Noto Sans CJK SC',
      'Microsoft YaHei UI',
      'sans-serif',
    ],
  );
}

DateTime _sanitizeDisplayTime(DateTime time) {
  final local = time.toLocal();
  if (time.millisecondsSinceEpoch <= 86400000 || local.year <= 1970) {
    return DateTime.now();
  }
  return local;
}

String formatDateCompact(DateTime time) {
  final local = _sanitizeDisplayTime(time);
  return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
}

String formatDateShort(DateTime time, {DateTime? now}) {
  final local = _sanitizeDisplayTime(time);
  final ref = (now ?? DateTime.now()).toLocal();
  final mm = local.month.toString().padLeft(2, '0');
  final dd = local.day.toString().padLeft(2, '0');
  if (local.year == ref.year) return '$mm-$dd';
  return '${local.year}-$mm-$dd';
}

String formatWhen(DateTime time, {bool chinese = false}) {
  final local = _sanitizeDisplayTime(time);
  final now = DateTime.now();
  final day = DateTime(local.year, local.month, local.day);
  final today = DateTime(now.year, now.month, now.day);
  final clock =
      '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  if (day == today) return chinese ? '今天 $clock' : 'Today $clock';
  if (day == today.subtract(const Duration(days: 1))) {
    return chinese ? '昨天 $clock' : 'Yesterday $clock';
  }
  return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
}

/// Precision Editorial typography scale.
abstract final class EditorialStyle {
  static List<String> get _sansFallback => Platform.isWindows
      ? const ['Microsoft YaHei UI', 'Segoe UI', 'sans-serif']
      : const ['Noto Sans CJK SC', 'sans-serif'];

  static TextStyle mastheadTitle(BuildContext context, {double size = 24}) {
    final paper = PaperPalette.of(context);
    return TextStyle(
      fontSize: size,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.5,
      height: 1.2,
      color: paper.ink,
      fontFamilyFallback: _sansFallback,
    );
  }

  static TextStyle eyebrow(BuildContext context, {Color? color}) {
    final paper = PaperPalette.of(context);
    return TextStyle(
      fontSize: 11.0,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.65,
      height: 1.2,
      color: color ?? paper.inkMuted,
      fontFamilyFallback: _sansFallback,
    );
  }

  static TextStyle bookCoverTitle(BuildContext context, {double size = 15}) {
    final paper = PaperPalette.of(context);
    return TextStyle(
      fontSize: size,
      fontWeight: FontWeight.w600,
      letterSpacing: -0.2,
      height: 1.3,
      color: paper.ink,
      fontFamilyFallback: _sansFallback,
    );
  }

  static TextStyle stationeryExcerpt(BuildContext context) {
    final paper = PaperPalette.of(context);
    return TextStyle(
      fontSize: 13.0,
      fontWeight: FontWeight.w400,
      height: 1.54,
      color: paper.inkMuted,
    );
  }

  static TextStyle tabular([TextStyle? base]) =>
      (base ?? const TextStyle()).copyWith(
        fontFeatures: const [FontFeature.tabularFigures()],
      );
}
