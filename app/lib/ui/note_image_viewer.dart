import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../theme/app_theme.dart';

class NoteImageViewer extends StatefulWidget {
  const NoteImageViewer({super.key, required this.bytes, this.title});
  final Uint8List bytes;
  final String? title;

  @override
  State<NoteImageViewer> createState() => _NoteImageViewerState();
}

class _NoteImageViewerState extends State<NoteImageViewer> {
  final _transform = TransformationController();
  final _viewportKey = GlobalKey();
  Offset _tap = Offset.zero;
  (int, int)? _dimensions;
  bool _chromeVisible = true;

  @override
  void initState() {
    super.initState();
    _dimensions = _probeImageDimensions(widget.bytes);
    _transform.addListener(_onTransformChanged);
  }

  @override
  void didUpdateWidget(covariant NoteImageViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.bytes, widget.bytes)) {
      _dimensions = _probeImageDimensions(widget.bytes);
    }
  }

  @override
  void dispose() {
    _transform.removeListener(_onTransformChanged);
    _transform.dispose();
    super.dispose();
  }

  void _onTransformChanged() {
    if (mounted) setState(() {});
  }

  double get _scale => _transform.value.getMaxScaleOnAxis().clamp(1.0, 16.0);

  void _resetZoom() {
    _transform.value = Matrix4.identity();
  }

  void _zoom() {
    _transform.value = _transform.value.getMaxScaleOnAxis() > 1.1
        ? Matrix4.identity()
        : (Matrix4.identity()
            ..setEntry(0, 0, 3)
            ..setEntry(1, 1, 3)
            ..setEntry(0, 3, -_tap.dx * 2)
            ..setEntry(1, 3, -_tap.dy * 2));
  }

  void _stepZoom(double factor) {
    final current = _scale;
    final next = (current * factor).clamp(1.0, 16.0);
    if ((next - 1.0).abs() < 0.03) {
      _resetZoom();
      return;
    }
    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    final center = box == null
        ? const Offset(200, 200)
        : Offset(box.size.width / 2, box.size.height / 2);
    final ratio = next / current;
    final matrix = _transform.value.clone();
    final tx = matrix.entry(0, 3);
    final ty = matrix.entry(1, 3);
    matrix
      ..setEntry(0, 0, next)
      ..setEntry(1, 1, next)
      ..setEntry(0, 3, center.dx - (center.dx - tx) * ratio)
      ..setEntry(1, 3, center.dy - (center.dy - ty) * ratio);
    _transform.value = matrix;
  }

  String _metaBadge() {
    final kb = widget.bytes.length / 1024.0;
    final sizeText = kb >= 1024
        ? '${(kb / 1024.0).toStringAsFixed(1)} MB'
        : '${math.max(0.1, kb).toStringAsFixed(kb >= 10 ? 0 : 1)} KB';
    final dims = _dimensions;
    if (dims == null) return sizeText;
    return '${dims.$1} × ${dims.$2} px · $sizeText';
  }

  @override
  Widget build(BuildContext context) {
    const obsidianBg = Color(0xFF090B10);
    const capsuleBg = Color(0xE6141822);
    const capsuleBorder = Color(0xFF262E40);
    const crispInk = Color(0xFFF1F5F9);
    const mutedInk = Color(0xFF94A3B8);
    const accentGlow = Color(0xFF60A5FA);

    final pct = '${(_scale * 100).round()}%';
    final rawTitle = widget.title?.trim() ?? '';

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).maybePop(),
        const SingleActivator(LogicalKeyboardKey.equal): () => _stepZoom(1.5),
        const SingleActivator(LogicalKeyboardKey.equal, shift: true): () =>
            _stepZoom(1.5),
        const SingleActivator(LogicalKeyboardKey.numpadAdd): () =>
            _stepZoom(1.5),
        const SingleActivator(LogicalKeyboardKey.minus): () =>
            _stepZoom(1 / 1.5),
        const SingleActivator(LogicalKeyboardKey.numpadSubtract): () =>
            _stepZoom(1 / 1.5),
        const SingleActivator(LogicalKeyboardKey.digit0): _resetZoom,
        const SingleActivator(LogicalKeyboardKey.numpad0): _resetZoom,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: obsidianBg,
          body: AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle.light,
            child: SafeArea(
              child: Stack(
                children: [
                  // Subtle studio optical radial vignette
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          radius: 0.92,
                          colors: [
                            const Color(0xFF141B29).withValues(alpha: 0.62),
                            obsidianBg,
                          ],
                        ),
                      ),
                    ),
                  ),

                  // Main Interactive Lightbox Stage
                  Positioned.fill(
                    child: GestureDetector(
                      key: _viewportKey,
                      behavior: HitTestBehavior.opaque,
                      onTap: () =>
                          setState(() => _chromeVisible = !_chromeVisible),
                      onDoubleTapDown: (detail) => _tap = detail.localPosition,
                      onDoubleTap: _zoom,
                      child: InteractiveViewer(
                        transformationController: _transform,
                        minScale: 1,
                        maxScale: 16,
                        child: SizedBox.expand(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              16,
                              _chromeVisible ? 64 : 16,
                              16,
                              _chromeVisible ? 72 : 16,
                            ),
                            child: Image.memory(
                              widget.bytes,
                              fit: BoxFit.contain,
                              errorBuilder: (_, _, _) => const Center(
                                child: UiText(
                                  'Image preview unavailable. Choose it again.',
                                  style: TextStyle(color: crispInk),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                  // Top Floating Return & File/Dimension Capsule Bar
                  if (_chromeVisible)
                    Positioned(
                      top: 12,
                      left: 14,
                      right: 14,
                      child: Row(
                        children: [
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: capsuleBg,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: capsuleBorder),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.40),
                                  blurRadius: 16,
                                  offset: const Offset(0, 4),
                                ),
                              ],
                            ),
                            child: IconButton(
                              key: const ValueKey('lightbox-back-button'),
                              tooltip: uiLabel(context, AppText.close),
                              color: crispInk,
                              onPressed: () =>
                                  Navigator.of(context).maybePop(),
                              icon: const Icon(
                                Icons.arrow_back_rounded,
                                size: 20,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Flexible(
                            child: Container(
                              key: const ValueKey('lightbox-meta-capsule'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: capsuleBg,
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: capsuleBorder),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.36),
                                    blurRadius: 16,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.photo_outlined,
                                    size: 15.5,
                                    color: accentGlow,
                                  ),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: rawTitle.isEmpty
                                        ? const UiText(
                                            'View Image',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: crispInk,
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          )
                                        : Text(
                                            rawTitle,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: crispInk,
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                  ),
                                  const SizedBox(width: 10),
                                  Flexible(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.white.withValues(
                                          alpha: 0.07,
                                        ),
                                        borderRadius: BorderRadius.circular(
                                          999,
                                        ),
                                      ),
                                      child: Text(
                                        _metaBadge(),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: EditorialStyle.tabular(
                                          const TextStyle(
                                            color: mutedInk,
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),

                  // Bottom Floating Zoom Loupe Island
                  if (_chromeVisible)
                    Positioned(
                      left: 14,
                      right: 14,
                      bottom: 14,
                      child: Center(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Container(
                            key: const ValueKey('lightbox-zoom-island'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: capsuleBg,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: capsuleBorder),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.45),
                                  blurRadius: 20,
                                  offset: const Offset(0, 6),
                                ),
                              ],
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  key: const ValueKey('lightbox-zoom-out'),
                                  visualDensity: VisualDensity.compact,
                                  tooltip: uiLabel(context, 'Zoom Out'),
                                  color: _scale > 1.01 ? crispInk : mutedInk,
                                  onPressed: _scale > 1.01
                                      ? () => _stepZoom(1 / 1.5)
                                      : null,
                                  icon: const Icon(
                                    Icons.remove_rounded,
                                    size: 19,
                                  ),
                                ),
                                GestureDetector(
                                  onTap: _resetZoom,
                                  child: Container(
                                    key: const ValueKey('lightbox-zoom-label'),
                                    constraints: const BoxConstraints(
                                      minWidth: 58,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: _scale > 1.01
                                          ? accentGlow.withValues(alpha: 0.16)
                                          : Colors.white.withValues(
                                              alpha: 0.06,
                                            ),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    alignment: Alignment.center,
                                    child: Text(
                                      pct,
                                      style: EditorialStyle.tabular(
                                        TextStyle(
                                          color: _scale > 1.01
                                              ? accentGlow
                                              : crispInk,
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                IconButton(
                                  key: const ValueKey('lightbox-zoom-in'),
                                  visualDensity: VisualDensity.compact,
                                  tooltip: uiLabel(context, 'Zoom In'),
                                  color: _scale < 15.99 ? crispInk : mutedInk,
                                  onPressed: _scale < 15.99
                                      ? () => _stepZoom(1.5)
                                      : null,
                                  icon: const Icon(Icons.add_rounded, size: 19),
                                ),
                                Container(
                                  width: 1,
                                  height: 18,
                                  margin: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                  color: capsuleBorder,
                                ),
                                IconButton(
                                  key: const ValueKey('lightbox-fit-screen'),
                                  visualDensity: VisualDensity.compact,
                                  tooltip: uiLabel(context, 'Fit to Screen'),
                                  color: crispInk,
                                  onPressed: _resetZoom,
                                  icon: const Icon(Icons.fit_screen, size: 19),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

(int, int)? _probeImageDimensions(Uint8List b) {
  // PNG
  if (b.length >= 24 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4E &&
      b[3] == 0x47) {
    final data = ByteData.sublistView(b);
    final w = data.getUint32(16);
    final h = data.getUint32(20);
    if (w > 0 && h > 0) return (w, h);
  }
  // GIF
  if (b.length >= 10 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) {
    final data = ByteData.sublistView(b);
    final w = data.getUint16(6, Endian.little);
    final h = data.getUint16(8, Endian.little);
    if (w > 0 && h > 0) return (w, h);
  }
  // WebP (RIFF....WEBP)
  if (b.length >= 30 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x45 &&
      b[10] == 0x42 &&
      b[11] == 0x50) {
    // VP8X extended format
    if (b[12] == 0x56 && b[13] == 0x50 && b[14] == 0x38 && b[15] == 0x58) {
      final w = 1 + (b[24] | (b[25] << 8) | (b[26] << 16));
      final h = 1 + (b[27] | (b[28] << 8) | (b[29] << 16));
      if (w > 0 && h > 0) return (w, h);
    }
    // VP8L lossless format
    if (b[12] == 0x56 &&
        b[13] == 0x50 &&
        b[14] == 0x38 &&
        b[15] == 0x4C &&
        b[20] == 0x2F) {
      final bits = b[21] | (b[22] << 8) | (b[23] << 16) | (b[24] << 24);
      final w = (bits & 0x3FFF) + 1;
      final h = ((bits >> 14) & 0x3FFF) + 1;
      if (w > 0 && h > 0) return (w, h);
    }
    // VP8 lossy format
    if (b[12] == 0x56 &&
        b[13] == 0x50 &&
        b[14] == 0x38 &&
        b[15] == 0x20 &&
        b[23] == 0x9D &&
        b[24] == 0x01 &&
        b[25] == 0x2A) {
      final w = (b[26] | (b[27] << 8)) & 0x3FFF;
      final h = (b[28] | (b[29] << 8)) & 0x3FFF;
      if (w > 0 && h > 0) return (w, h);
    }
  }
  // BMP
  if (b.length >= 26 && b[0] == 0x42 && b[1] == 0x4D) {
    final data = ByteData.sublistView(b);
    final w = data.getInt32(18, Endian.little);
    final h = data.getInt32(22, Endian.little).abs();
    if (w > 0 && h > 0) return (w, h);
  }
  // JPEG
  if (b.length >= 4 && b[0] == 0xFF && b[1] == 0xD8) {
    var i = 2;
    while (i + 3 < b.length) {
      if (b[i] != 0xFF) {
        i++;
        continue;
      }
      final marker = b[i + 1];
      if (marker == 0xFF) {
        i++;
        continue;
      }
      if (marker == 0x01 ||
          marker == 0xD8 ||
          (marker >= 0xD0 && marker <= 0xD7)) {
        i += 2;
        continue;
      }
      if (marker == 0xD9 || marker == 0xDA) break;
      final len = (b[i + 2] << 8) | b[i + 3];
      if (len < 2 || i + 2 + len > b.length) break;
      if (((marker >= 0xC0 && marker <= 0xC3) ||
              (marker >= 0xC5 && marker <= 0xC7) ||
              (marker >= 0xC9 && marker <= 0xCB) ||
              (marker >= 0xCD && marker <= 0xCF)) &&
          i + 8 < b.length) {
        final h = (b[i + 5] << 8) | b[i + 6];
        final w = (b[i + 7] << 8) | b[i + 8];
        if (w > 0 && h > 0) return (w, h);
      }
      i += 2 + len;
    }
  }
  return null;
}
