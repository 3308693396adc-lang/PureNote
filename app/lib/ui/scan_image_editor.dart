import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../scan/image_edit.dart';
import '../l10n/app_text.dart';
import '../l10n/ui_text.dart';
import '../theme/app_theme.dart';
import '../theme/glass_surface.dart';
import 'desktop_window_controls.dart';
import 'page_backdrop.dart';

class ScanImageEditResult {
  const ScanImageEditResult(this.bytes, this.state);
  final Uint8List bytes;
  final ImageEditState state;
}

class ScanImageEditor extends StatefulWidget {
  const ScanImageEditor({
    super.key,
    required this.bytes,
    this.initialState = const ImageEditState(),
  });
  final Uint8List bytes;
  final ImageEditState initialState;
  @override
  State<ScanImageEditor> createState() => _ScanImageEditorState();
}

class _ScanImageEditorState extends State<ScanImageEditor> {
  ui.Image? _image;
  late ImageEditState _edit = widget.initialState;
  ImageEditState? _beforeGesture, _beforeTilt;
  final _undo = <ImageEditState>[];
  final _redo = <ImageEditState>[];
  String _mode = 'crop';
  bool _busy = false;
  String? _error;
  double _zoom = 1, _startZoom = 1, _scaleBase = 1;
  Offset _pan = Offset.zero, _startPan = Offset.zero;
  Offset _startFocal = Offset.zero, _startPoint = Offset.zero;
  String _handle = '';
  int _pointers = 0;
  bool _changed = false;
  bool _everPinched = false;
  Size? _viewport;
  Rect? _bounds;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  Future<void> _decode() async {
    try {
      final codec = await ui.instantiateImageCodec(widget.bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() => _image = frame.image);
    } catch (_) {
      if (mounted) {
        setState(() => _error = "Unable to read this image. Choose it again.");
      }
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  void _commit(ImageEditState state) {
    setState(() {
      _undo.add(_edit);
      _edit = state;
      _redo.clear();
    });
  }

  Offset _point(Offset p, Rect bounds) => Offset(
    (p.dx - bounds.left - _pan.dx) / (bounds.width * _zoom),
    (p.dy - bounds.top - _pan.dy) / (bounds.height * _zoom),
  );
  Offset _clampPoint(Offset p) => Offset(p.dx.clamp(0, 1), p.dy.clamp(0, 1));

  String _hit(Offset point, Rect bounds) {
    final r = _edit.crop;
    final dx = 24 / (bounds.width * _zoom), dy = 24 / (bounds.height * _zoom);
    // Corners win over edges. Hit targets remain 48 logical pixels at any zoom.
    for (final item in [
      ('tl', r.topLeft),
      ('tr', r.topRight),
      ('bl', r.bottomLeft),
      ('br', r.bottomRight),
    ]) {
      if ((point.dx - item.$2.dx).abs() <= dx &&
          (point.dy - item.$2.dy).abs() <= dy) {
        return item.$1;
      }
    }
    if (point.dx >= r.left - dx && point.dx <= r.right + dx) {
      if ((point.dy - r.top).abs() <= dy) return 't';
      if ((point.dy - r.bottom).abs() <= dy) return 'b';
    }
    if (point.dy >= r.top - dy && point.dy <= r.bottom + dy) {
      if ((point.dx - r.left).abs() <= dx) return 'l';
      if ((point.dx - r.right).abs() <= dx) return 'r';
    }
    return r.contains(point) ? 'move' : 'pan';
  }

  void _begin(Offset focal, int pointers, Rect bounds, [double scale = 1]) {
    if (pointers > 1) _everPinched = true;
    _beforeGesture = _edit;
    _changed = false;
    _startFocal = focal;
    _startPan = _pan;
    _startZoom = _zoom;
    _scaleBase = scale;
    _startPoint = _point(focal, bounds);
    _pointers = pointers;
    _handle = _everPinched || _mode == 'view'
        ? 'pan'
        : _mode == 'crop'
        ? _hit(_startPoint, bounds)
        : 'mask';
    if (_mode == 'block' && !_everPinched) _handle = 'block';
    if (_handle == 'block') {
      _changed = false;
      final p = _clampPoint(_startPoint);
      setState(
        () => _edit = _edit.copyWith(
          regions: [..._edit.regions, Rect.fromPoints(p, p)],
        ),
      );
    } else if (_handle == 'mask') {
      _changed = true;
      setState(
        () => _edit = _edit.copyWith(
          strokes: [
            ..._edit.strokes,
            [_clampPoint(_startPoint)],
          ],
        ),
      );
    }
  }

  void _update(ScaleUpdateDetails detail, Rect bounds) {
    if (_pointers != detail.pointerCount) {
      _finish();
      _begin(detail.localFocalPoint, detail.pointerCount, bounds, detail.scale);
      return;
    }
    if (_handle == 'pan') {
      setState(() {
        _zoom = (_startZoom * detail.scale / _scaleBase).clamp(1, 6);
        final relative = _startFocal - bounds.topLeft - _startPan;
        _pan =
            detail.localFocalPoint -
            bounds.topLeft -
            relative * (_zoom / _startZoom);
        // Keep the image over the viewport's fitted image bounds.
        _pan = Offset(
          _pan.dx.clamp(bounds.width * (1 - _zoom), 0),
          _pan.dy.clamp(bounds.height * (1 - _zoom), 0),
        );
      });
      return;
    }
    final point = _clampPoint(_point(detail.localFocalPoint, bounds));
    if (_handle == 'block') {
      final regions = [..._edit.regions];
      regions[regions.length - 1] = Rect.fromPoints(
        _clampPoint(_startPoint),
        point,
      );
      _changed = regions.last.width > 0 && regions.last.height > 0;
      setState(() => _edit = _edit.copyWith(regions: regions));
      return;
    }
    if (_handle == 'mask') {
      final strokes = [..._edit.strokes];
      strokes[strokes.length - 1] = [...strokes.last, point];
      setState(() => _edit = _edit.copyWith(strokes: strokes));
      return;
    }
    final before = _beforeGesture;
    if (before == null) return;
    final r = before.crop;
    var left = r.left, right = r.right, top = r.top, bottom = r.bottom;
    final delta = point - _startPoint;
    final minWidth = math.min(
      r.width,
      math.min(.1, math.max(.01, 24 / (bounds.width * _zoom))),
    );
    final minHeight = math.min(
      r.height,
      math.min(.1, math.max(.01, 24 / (bounds.height * _zoom))),
    );
    if (_handle == 'move') {
      final dx = delta.dx.clamp(-r.left, 1 - r.right),
          dy = delta.dy.clamp(-r.top, 1 - r.bottom);
      left += dx;
      right += dx;
      top += dy;
      bottom += dy;
    } else {
      if (_handle.contains('l')) {
        left = (r.left + delta.dx).clamp(0, right - minWidth);
      }
      if (_handle.contains('r')) {
        right = (r.right + delta.dx).clamp(left + minWidth, 1);
      }
      if (_handle.contains('t')) {
        top = (r.top + delta.dy).clamp(0, bottom - minHeight);
      }
      if (_handle.contains('b')) {
        bottom = (r.bottom + delta.dy).clamp(top + minHeight, 1);
      }
    }
    final crop = Rect.fromLTRB(left, top, right, bottom);
    _changed = crop != before.crop;
    setState(() => _edit = _edit.copyWith(crop: crop));
  }

  void _finish({bool cancel = false}) {
    final before = _beforeGesture;
    if (before != null) {
      setState(() {
        if (cancel || !_changed) {
          _edit = before;
        } else if (_changed) {
          _undo.add(before);
          _redo.clear();
        }
      });
    }
    _beforeGesture = null;
    _changed = false;
    _pointers = 0;
  }

  void _resetView() {
    _zoom = 1;
    _pan = Offset.zero;
  }

  void _setZoom(double value) {
    final bounds = _bounds;
    if (bounds == null) return;
    final next = value.clamp(1.0, 6.0);
    final center = Offset(bounds.width / 2, bounds.height / 2);
    _pan = center - (center - _pan) * (next / _zoom);
    _pan = Offset(
      _pan.dx.clamp(bounds.width * (1 - next), 0),
      _pan.dy.clamp(bounds.height * (1 - next), 0),
    );
    _zoom = next;
  }

  Future<void> _done() async {
    if (_image == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await renderEditedImage(_image!, _edit);
      if (!mounted) return;
      setState(() => _busy = false);
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const UiText("Review Edited Image"),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: InteractiveViewer(
                  child: Image.memory(result, fit: BoxFit.contain),
                ),
              ),
              const SizedBox(height: 12),
              const UiText(
                "OCR and AI will use this image. Check the crop and redacted areas.",
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const UiText(AppText.continueEditing),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const UiText(AppText.useImage),
            ),
          ],
        ),
      );
      if (confirmed == true && mounted) {
        Navigator.pop(context, ScanImageEditResult(result, _edit));
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = "Image processing failed. Try a smaller crop.");
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final paper = PaperPalette.of(context);
    return PageBackdrop(
      slot: 'records',
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          flexibleSpace: const DesktopTitleBarDragRegion(),
          title: const UiText(AppText.imageEditor),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  foregroundColor: Theme.of(context).colorScheme.onPrimary,
                  side: BorderSide.none,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: _busy || _image == null ? null : _done,
                child: const UiText(AppText.useImage),
              ),
            ),
            const DesktopWindowControls(inAppBar: true),
          ],
        ),
        body: SafeArea(
          child: AbsorbPointer(
            absorbing: _busy,
            child: Column(
              children: [
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 4,
                    ),
                    child: UiText(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                Expanded(
                  flex: 3,
                  // Keep visible handles clear of Android's edge-back gestures.
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: const Color(0xFF0E121B),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: paper.specularTopColor.withValues(
                              alpha: 0.45,
                            ),
                          ),
                        ),
                        child: _image == null
                            ? const Center(child: CircularProgressIndicator())
                            : LayoutBuilder(
                                builder: (context, box) {
                                  final viewport = Size(
                                    box.maxWidth,
                                    box.maxHeight,
                                  );
                                  if (_viewport != viewport) {
                                    _resetView();
                                    _viewport = viewport;
                                  }
                                  final imageSize = orientedImageSize(
                                    _image!,
                                    _edit.turns,
                                    _edit.tilt,
                                  );
                                  final scale = math.min(
                                    (box.maxWidth - 48) / imageSize.width,
                                    (box.maxHeight - 48) / imageSize.height,
                                  );
                                  final size =
                                      imageSize * math.max(.001, scale);
                                  final bounds = Rect.fromLTWH(
                                    (box.maxWidth - size.width) / 2,
                                    (box.maxHeight - size.height) / 2,
                                    size.width,
                                    size.height,
                                  );
                                  _bounds = bounds;
                                  return ClipRect(
                                    child: Semantics(
                                      label: uiLabel(
                                        context,
                                        AppText.imageCropArea,
                                      ),
                                      image: true,
                                      child: GestureDetector(
                                        key: const ValueKey('crop-canvas'),
                                        behavior: HitTestBehavior.opaque,
                                        onScaleStart: (d) {
                                          _everPinched = false;
                                          _begin(
                                            d.localFocalPoint,
                                            d.pointerCount,
                                            bounds,
                                          );
                                        },
                                        onScaleUpdate: (d) =>
                                            _update(d, bounds),
                                        onScaleEnd: (_) => _finish(),
                                        onTapUp: _mode != 'mask'
                                            ? null
                                            : (d) => _commit(
                                                _edit.copyWith(
                                                  strokes: [
                                                    ..._edit.strokes,
                                                    [
                                                      _clampPoint(
                                                        _point(
                                                          d.localPosition,
                                                          bounds,
                                                        ),
                                                      ),
                                                    ],
                                                  ],
                                                ),
                                              ),
                                        child: CustomPaint(
                                          size: Size(
                                            box.maxWidth,
                                            box.maxHeight,
                                          ),
                                          painter: _PreviewPainter(
                                            _image!,
                                            _edit,
                                            bounds,
                                            _zoom,
                                            _pan,
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ),
                    ),
                  ),
                ),
                Flexible(
                  flex: 2,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
                    child: LiquidCard(
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                      radius: 16,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              for (final (key, label, icon) in [
                                ('view', AppText.zoomAndPan, Icons.zoom_in),
                                ('crop', AppText.crop, Icons.crop),
                                ('mask', AppText.redact, Icons.brush_outlined),
                                (
                                  'block',
                                  AppText.redactArea,
                                  Icons.rectangle_outlined,
                                ),
                              ])
                                ChoiceChip(
                                  avatar: Icon(icon, size: 18),
                                  label: UiText(label),
                                  selected: _mode == key,
                                  onSelected: (_) =>
                                      setState(() => _mode = key),
                                ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          UiText(
                            switch (_mode) {
                              'crop' =>
                                "Drag an edge or corner to resize, or drag inside to move the crop. Pinch to zoom and pan.",
                              'mask' =>
                                "Paint over text to exclude it. Pinch to zoom and pan.",
                              'block' =>
                                "Drag a black rectangle to fully cover unwanted text. Pinch to zoom.",
                              _ =>
                                "Drag to pan. Pinch or use the zoom buttons.",
                            },
                            style: TextStyle(
                              fontSize: 12.5,
                              color: paper.inkMuted,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 4,
                            children: [
                              IconButton(
                                tooltip: uiLabel(context, AppText.zoomOut),
                                onPressed: () =>
                                    setState(() => _setZoom(_zoom - .5)),
                                icon: const Icon(Icons.zoom_out),
                              ),
                              IconButton(
                                tooltip: uiLabel(context, AppText.zoomIn),
                                onPressed: () =>
                                    setState(() => _setZoom(_zoom + .5)),
                                icon: const Icon(Icons.zoom_in),
                              ),
                              TextButton(
                                onPressed: () => setState(_resetView),
                                child: const UiText(AppText.fitToScreen),
                              ),
                              TextButton.icon(
                                onPressed: _edit.hasRedactions
                                    ? null
                                    : () {
                                        _commit(_edit.rotate());
                                        setState(_resetView);
                                      },
                                icon: const Icon(Icons.rotate_right),
                                label: const UiText(AppText.rotate),
                              ),
                              TextButton.icon(
                                onPressed: _undo.isEmpty
                                    ? null
                                    : () => setState(() {
                                        _redo.add(_edit);
                                        _edit = _undo.removeLast();
                                        _resetView();
                                      }),
                                icon: const Icon(Icons.undo),
                                label: const UiText(AppText.undo),
                              ),
                              TextButton.icon(
                                onPressed: _redo.isEmpty
                                    ? null
                                    : () => setState(() {
                                        _undo.add(_edit);
                                        _edit = _redo.removeLast();
                                        _resetView();
                                      }),
                                icon: const Icon(Icons.redo),
                                label: const UiText(AppText.redo),
                              ),
                              TextButton(
                                onPressed: () {
                                  _commit(const ImageEditState());
                                  setState(_resetView);
                                },
                                child: const UiText(AppText.restoreOriginal),
                              ),
                              FilterChip(
                                label: const UiText(AppText.enhanceContrast),
                                selected: _edit.enhance,
                                onSelected: (value) =>
                                    _commit(_edit.copyWith(enhance: value)),
                              ),
                            ],
                          ),
                          Row(
                            children: [
                              const UiText(AppText.straighten),
                              Expanded(
                                child: Slider(
                                  value: _edit.tilt,
                                  min: -10,
                                  max: 10,
                                  divisions: 40,
                                  label: '${_edit.tilt.toStringAsFixed(1)}°',
                                  onChangeStart: _edit.hasRedactions
                                      ? null
                                      : (_) => _beforeTilt = _edit,
                                  onChanged:
                                      _edit.hasRedactions || _image == null
                                      ? null
                                      : (v) => setState(() {
                                          _edit = _edit.deskew(_image!, v);
                                          _resetView();
                                        }),
                                  onChangeEnd: _edit.hasRedactions
                                      ? null
                                      : (_) {
                                          if (_beforeTilt != null) {
                                            setState(() {
                                              _undo.add(_beforeTilt!);
                                              _redo.clear();
                                            });
                                            _beforeTilt = null;
                                          }
                                        },
                                ),
                              ),
                              SizedBox(
                                width: 48,
                                child: Text(
                                  '${_edit.tilt.toStringAsFixed(1)}°',
                                  style: EditorialStyle.tabular(
                                    const TextStyle(fontSize: 12.5),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (_edit.hasRedactions)
                            const UiText(
                              "Undo redactions before rotating to keep their alignment correct.",
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (_busy) const LinearProgressIndicator(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PreviewPainter extends CustomPainter {
  _PreviewPainter(this.image, this.state, this.bounds, this.zoom, this.pan);
  final ui.Image image;
  final ImageEditState state;
  final Rect bounds;
  final double zoom;
  final Offset pan;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawColor(const Color(0xFF0E121B), BlendMode.src);
    canvas.save();
    canvas.translate(bounds.left + pan.dx, bounds.top + pan.dy);
    canvas.scale(zoom);
    paintEditedImage(canvas, image, state, bounds.size);
    final rect = Rect.fromLTRB(
      state.crop.left * bounds.width,
      state.crop.top * bounds.height,
      state.crop.right * bounds.width,
      state.crop.bottom * bounds.height,
    );
    canvas.drawPath(
      Path()
        ..addRect(Offset.zero & bounds.size)
        ..addRect(rect)
        ..fillType = PathFillType.evenOdd,
      Paint()..color = Colors.black.withValues(alpha: .55),
    );
    final line = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2 / zoom;
    canvas.drawRect(rect, line);
    for (var i = 1; i < 3; i++) {
      final grid = Paint()
        ..color = Colors.white.withValues(alpha: .45)
        ..strokeWidth = 1 / zoom;
      canvas.drawLine(
        Offset(rect.left + rect.width * i / 3, rect.top),
        Offset(rect.left + rect.width * i / 3, rect.bottom),
        grid,
      );
      canvas.drawLine(
        Offset(rect.left, rect.top + rect.height * i / 3),
        Offset(rect.right, rect.top + rect.height * i / 3),
        grid,
      );
    }
    for (final point in [
      rect.topLeft,
      rect.topRight,
      rect.bottomLeft,
      rect.bottomRight,
      rect.topCenter,
      rect.bottomCenter,
      rect.centerLeft,
      rect.centerRight,
    ]) {
      canvas.drawCircle(point, 6 / zoom, Paint()..color = Colors.white);
      canvas.drawCircle(
        point,
        6 / zoom,
        Paint()
          ..color = Colors.black54
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1 / zoom,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PreviewPainter old) =>
      old.state != state ||
      old.image != image ||
      old.bounds != bounds ||
      old.zoom != zoom ||
      old.pan != pan;
}
