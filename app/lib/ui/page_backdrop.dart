import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';

import '../settings/app_settings.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';

/// Ambient backdrop for shell tabs and standalone pages. Uses user wallpaper if
/// configured; otherwise renders a clean, zero-ticker luminous pastel-mist
/// white field (`LiquidAmbientCanvas`).
class PageBackdrop extends StatefulWidget {
  const PageBackdrop({
    super.key,
    this.settings,
    this.slot = 'records',
    required this.child,
  });

  final AppSettings? settings;
  final String slot;
  final Widget child;

  @override
  State<PageBackdrop> createState() => _PageBackdropState();
}

class _PageBackdropState extends State<PageBackdrop> {
  String? _checkedPath;
  bool _fileExists = false;

  @override
  void initState() {
    super.initState();
    _syncFileExists();
  }

  @override
  void didUpdateWidget(covariant PageBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncFileExists();
  }

  void _syncFileExists() {
    final pref = widget.settings?.wallpaper(widget.slot);
    if (pref == null || !pref.enabled || pref.file.isEmpty) {
      _checkedPath = null;
      _fileExists = false;
      return;
    }
    if (_checkedPath != pref.file) {
      _checkedPath = pref.file;
      _fileExists = File(pref.file).existsSync();
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeSettings = widget.settings;
    if (activeSettings == null) {
      return LiquidAmbientCanvas(
        slot: widget.slot,
        reduced: MediaQuery.disableAnimationsOf(context),
        child: widget.child,
      );
    }
    final reduced =
        activeSettings.effectiveGlassEffects == 'reduced' ||
        MediaQuery.disableAnimationsOf(context);
    final pref = activeSettings.wallpaper(widget.slot);
    if (!pref.enabled || !_fileExists) {
      return LiquidAmbientCanvas(
        slot: widget.slot,
        reduced: reduced,
        child: widget.child,
      );
    }
    final sigma = reduced ? 0.0 : pref.blur;
    final veilBase = PaperPalette.of(context).canvas;
    final logicalWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final rawCacheWidth = (logicalWidth * dpr).round();
    final cacheWidth = rawCacheWidth > 0 ? rawCacheWidth : null;
    final image = Image.file(
      File(pref.file),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      cacheWidth: cacheWidth,
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        if (sigma > 0)
          RepaintBoundary(
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
              child: image,
            ),
          )
        else
          image,
        ColoredBox(
          color: veilBase.withValues(
            alpha: (1 - pref.opacity).clamp(0.18, 0.92),
          ),
        ),
        widget.child,
      ],
    );
  }
}
