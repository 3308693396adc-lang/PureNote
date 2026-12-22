import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';
import 'package:pdfrx/pdfrx.dart';

/// Standard 100% actual-size zoom factor mapping PDF 72pt units to 96 CSS px.
const double kPdfActualSizeZoom = 96.0 / 72.0;

/// User-controllable PDF zoom bounds in percentage of actual size (25%..400%).
const double kPdfMinZoomPercent = 25.0;
const double kPdfMaxZoomPercent = 400.0;
const double kPdfMinZoomScale =
    kPdfActualSizeZoom * (kPdfMinZoomPercent / 100.0);
const double kPdfMaxZoomScale =
    kPdfActualSizeZoom * (kPdfMaxZoomPercent / 100.0);
const List<int> kPdfZoomPresets = [50, 75, 100, 125, 150, 200, 300];

/// Converts an internal `pdfrx` zoom scale into a display percentage (100% = actual size).
int pdfZoomToPercent(double zoom) {
  if (!zoom.isFinite || zoom <= 0) return 100;
  return (zoom / kPdfActualSizeZoom * 100.0)
      .round()
      .clamp(kPdfMinZoomPercent.round(), kPdfMaxZoomPercent.round());
}

/// Converts a user percentage (25..400) into the internal `pdfrx` zoom scale.
double pdfPercentToZoom(double percent) {
  final clamped = percent.isFinite
      ? percent.clamp(kPdfMinZoomPercent, kPdfMaxZoomPercent)
      : 100.0;
  return (clamped / 100.0) * kPdfActualSizeZoom;
}

/// Fit-width zoom for the whole document column. One zoom keeps every page's
/// full width on screen. It does not follow the current page, so vertical
/// scrolling cannot change the horizontal scale.
double documentFitWidthZoom(Size viewSize, Size documentSize) {
  if (viewSize.width <= 1 || documentSize.width <= 1) return 1;
  return (viewSize.width / documentSize.width).clamp(0.05, 8.0);
}

/// Fit-page zoom that displays the entire [pageRect] inside [viewSize] with a
/// comfortable breathing margin, never forcing the page back to fit-width.
double documentFitPageZoom(
  Size viewSize,
  Rect pageRect, {
  double padding = 24.0,
}) {
  if (viewSize.width <= 1 ||
      viewSize.height <= 1 ||
      pageRect.width <= 1 ||
      pageRect.height <= 1) {
    return kPdfActualSizeZoom;
  }
  final availW = math.max(1.0, viewSize.width - padding);
  final availH = math.max(1.0, viewSize.height - padding);
  return math
      .min(availW / pageRect.width, availH / pageRect.height)
      .clamp(kPdfMinZoomScale, kPdfMaxZoomScale);
}

Matrix4 readingMatrix({
  required double zoom,
  required Size viewSize,
  required double centerX,
  required double centerY,
}) {
  return Matrix4.identity()
    ..setEntry(0, 0, zoom)
    ..setEntry(1, 1, zoom)
    ..setEntry(2, 2, zoom)
    ..setEntry(0, 3, -centerX * zoom + viewSize.width / 2)
    ..setEntry(1, 3, -centerY * zoom + viewSize.height / 2);
}

/// Free-zoom matrix stabilizer used by the PDF study workbench.
///
/// Unlike [stabilizeReadingMatrix], this never snaps zoomed-out pages back to
/// fit-width: users can freely scale between 25% and 400% (including fit-page
/// and actual-size 100%). When the scaled document is narrower or shorter than
/// the viewport, it centers cleanly; when wider or taller, translation is
/// clamped to document bounds so pages cannot drift into blank void.
Matrix4 stabilizeFreeZoomMatrix(
  Matrix4 matrix,
  Size viewSize,
  PdfPageLayout layout,
) {
  final doc = layout.documentSize;
  if (doc.width <= 1 ||
      doc.height <= 1 ||
      viewSize.width <= 1 ||
      viewSize.height <= 1) {
    return matrix;
  }
  final rawZoom = matrix.zoom;
  if (!rawZoom.isFinite || rawZoom <= 0) return matrix;
  final zoom = rawZoom.clamp(kPdfMinZoomScale, kPdfMaxZoomScale);
  final visible = matrix.calcVisibleRect(viewSize);
  if (!visible.left.isFinite || !visible.top.isFinite) return matrix;

  final visibleWidth = viewSize.width / zoom;
  final visibleHeight = viewSize.height / zoom;

  final double targetCenterX;
  if (visibleWidth >= doc.width - 0.5) {
    targetCenterX = doc.width / 2;
  } else {
    final maxLeft = math.max(0.0, doc.width - visibleWidth);
    final clampedLeft = visible.left.clamp(0.0, maxLeft);
    targetCenterX = clampedLeft + visibleWidth / 2;
  }

  final double targetCenterY;
  if (visibleHeight >= doc.height - 0.5) {
    targetCenterY = doc.height / 2;
  } else {
    final maxTop = math.max(0.0, doc.height - visibleHeight);
    final clampedTop = visible.top.clamp(0.0, maxTop);
    targetCenterY = clampedTop + visibleHeight / 2;
  }

  final currentCenterX = visible.left + visible.width / 2;
  final currentCenterY = visible.top + visible.height / 2;
  if ((zoom - rawZoom).abs() < 0.0005 &&
      (targetCenterX - currentCenterX).abs() * zoom < 0.5 &&
      (targetCenterY - currentCenterY).abs() * zoom < 0.5) {
    return matrix;
  }

  return readingMatrix(
    zoom: zoom,
    viewSize: viewSize,
    centerX: targetCenterX,
    centerY: targetCenterY,
  );
}

/// Low-friction smooth scrolling physics reused from PureRead's PDF viewer
/// (`PureReadPdfScrollPhysics`), keeping long exam/textbook scrolling fluid
/// while locking sideways jitter when the page fits horizontally.
class PurePdfScrollPhysics extends BouncingScrollPhysics {
  const PurePdfScrollPhysics({
    super.parent,
    this.flingDrag = 0.56,
    this.constantDeceleration = 140.0,
    this.maxFlingVelocityOverride = 16000.0,
  }) : super(decelerationRate: ScrollDecelerationRate.normal);

  final double flingDrag;
  final double constantDeceleration;
  final double maxFlingVelocityOverride;

  @override
  PurePdfScrollPhysics applyTo(ScrollPhysics? ancestor) => PurePdfScrollPhysics(
    parent: buildParent(ancestor),
    flingDrag: flingDrag,
    constantDeceleration: constantDeceleration,
    maxFlingVelocityOverride: maxFlingVelocityOverride,
  );

  @override
  double get maxFlingVelocity => maxFlingVelocityOverride;

  @override
  double get minFlingVelocity => 35.0;

  bool _isLockedHorizontalAxis(ScrollMetrics position) =>
      position.axis == Axis.horizontal &&
      (position.maxScrollExtent - position.minScrollExtent).abs() < 1.0;

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) {
    if (_isLockedHorizontalAxis(position)) return false;
    return super.shouldAcceptUserOffset(position);
  }

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) {
    if (_isLockedHorizontalAxis(position)) {
      if (value < position.minScrollExtent) {
        return value - position.minScrollExtent;
      }
      if (value > position.maxScrollExtent) {
        return value - position.maxScrollExtent;
      }
      return 0.0;
    }
    return super.applyBoundaryConditions(position, value);
  }

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if (_isLockedHorizontalAxis(position) && !position.outOfRange) {
      return null;
    }
    final tolerance = toleranceFor(position);
    if (velocity.abs() >= tolerance.velocity || position.outOfRange) {
      return _PurePdfBallisticSimulation(
        position: position.pixels,
        velocity: velocity,
        leadingExtent: position.minScrollExtent,
        trailingExtent: math.max(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
        spring: spring,
        drag: flingDrag,
        constantDeceleration: constantDeceleration,
        tolerance: tolerance,
      );
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is PurePdfScrollPhysics &&
          other.parent == parent &&
          other.flingDrag == flingDrag &&
          other.constantDeceleration == constantDeceleration &&
          other.maxFlingVelocityOverride == maxFlingVelocityOverride);

  @override
  int get hashCode => Object.hash(
    parent,
    flingDrag,
    constantDeceleration,
    maxFlingVelocityOverride,
  );
}

class _PurePdfBallisticSimulation extends Simulation {
  _PurePdfBallisticSimulation({
    required double position,
    required double velocity,
    required this.leadingExtent,
    required this.trailingExtent,
    required this.spring,
    required double drag,
    required double constantDeceleration,
    super.tolerance,
  }) {
    if (position < leadingExtent) {
      _springSimulation = _underscroll(position, velocity);
      _springTime = double.negativeInfinity;
    } else if (position > trailingExtent) {
      _springSimulation = _overscroll(position, velocity);
      _springTime = double.negativeInfinity;
    } else if (velocity.abs() < tolerance.velocity) {
      _springSimulation = ScrollSpringSimulation(
        spring,
        position,
        position.clamp(leadingExtent, trailingExtent),
        0.0,
        tolerance: tolerance,
      );
      _springTime = double.negativeInfinity;
    } else {
      _frictionSimulation = FrictionSimulation(
        drag,
        position,
        velocity,
        constantDeceleration: constantDeceleration,
        tolerance: tolerance,
      );
      final finalX = _frictionSimulation!.finalX;
      if (velocity > 0.0 && finalX > trailingExtent) {
        final hitTime = _frictionSimulation!.timeAtX(trailingExtent);
        if (hitTime.isFinite && hitTime >= 0.0) {
          _springTime = hitTime;
          _springSimulation = _overscroll(
            trailingExtent,
            math.min(_frictionSimulation!.dx(hitTime), _maxSpringVelocity),
          );
        } else {
          _springTime = double.infinity;
        }
      } else if (velocity < 0.0 && finalX < leadingExtent) {
        final hitTime = _frictionSimulation!.timeAtX(leadingExtent);
        if (hitTime.isFinite && hitTime >= 0.0) {
          _springTime = hitTime;
          _springSimulation = _underscroll(
            leadingExtent,
            math.max(_frictionSimulation!.dx(hitTime), -_maxSpringVelocity),
          );
        } else {
          _springTime = double.infinity;
        }
      } else {
        _springTime = double.infinity;
      }
    }
  }

  static const double _maxSpringVelocity = 4500.0;

  final double leadingExtent;
  final double trailingExtent;
  final SpringDescription spring;

  FrictionSimulation? _frictionSimulation;
  late Simulation _springSimulation;
  late double _springTime;
  double _timeOffset = 0.0;

  Simulation _underscroll(double x, double dx) =>
      ScrollSpringSimulation(spring, x, leadingExtent, dx, tolerance: tolerance);

  Simulation _overscroll(double x, double dx) =>
      ScrollSpringSimulation(spring, x, trailingExtent, dx, tolerance: tolerance);

  Simulation _select(double time) {
    if (_frictionSimulation == null || time > _springTime) {
      _timeOffset = _springTime.isFinite ? _springTime : 0.0;
      return _springSimulation..tolerance = tolerance;
    }
    _timeOffset = 0.0;
    return _frictionSimulation!..tolerance = tolerance;
  }

  @override
  double x(double time) => _select(time).x(time - _timeOffset);

  @override
  double dx(double time) => _select(time).dx(time - _timeOffset);

  @override
  bool isDone(double time) => _select(time).isDone(time - _timeOffset);
}

/// At fit-width, lock the horizontal position and keep vertical reading.
/// While zoomed, keep the gesture matrix, including the pinch focal point.
/// Only the translation is clamped, so the page cannot slide into empty space
/// and a zoom does not rebuild the whole document canvas.
Matrix4 stabilizeReadingMatrix(
  Matrix4 matrix,
  Size viewSize,
  PdfPageLayout layout,
) {
  final doc = layout.documentSize;
  if (doc.width <= 1 ||
      doc.height <= 1 ||
      viewSize.width <= 1 ||
      viewSize.height <= 1) {
    return matrix;
  }
  final zoom = matrix.zoom;
  if (!zoom.isFinite || zoom <= 0) return matrix;
  final fit = documentFitWidthZoom(viewSize, doc);
  final visible = matrix.calcVisibleRect(viewSize);
  if (!visible.left.isFinite || !visible.top.isFinite) return matrix;
  final atFit = zoom <= fit * 1.04;
  if (atFit) {
    final nextZoom = fit;
    final visibleHeight = viewSize.height / nextZoom;
    final top = visibleHeight >= doc.height
        ? 0.0
        : visible.top.clamp(0.0, doc.height - visibleHeight);
    if ((nextZoom - zoom).abs() < 0.001 &&
        visible.left.abs() < 0.5 &&
        (top - visible.top).abs() < 0.5) {
      return matrix;
    }
    return readingMatrix(
      zoom: nextZoom,
      viewSize: viewSize,
      centerX: doc.width / 2,
      centerY: top + visibleHeight / 2,
    );
  }
  final visibleWidth = viewSize.width / zoom;
  final visibleHeight = viewSize.height / zoom;
  final maxLeft = math.max(0.0, doc.width - visibleWidth);
  final maxTop = math.max(0.0, doc.height - visibleHeight);
  final left = visibleWidth >= doc.width - 0.5
      ? 0.0
      : visible.left.clamp(0.0, maxLeft);
  final top = visibleHeight >= doc.height
      ? 0.0
      : visible.top.clamp(0.0, maxTop);
  if ((left - visible.left).abs() < 0.5 && (top - visible.top).abs() < 0.5) {
    return matrix;
  }
  final next = matrix.clone();
  next.xZoomed = matrix.xZoomed - (left - visible.left) * zoom;
  next.yZoomed = matrix.yZoomed - (top - visible.top) * zoom;
  return next;
}
