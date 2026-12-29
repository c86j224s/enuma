import 'dart:ui';

/// 2D Astronomical Viewport Camera with focal-point zoom invariance.
///
/// Screen projection:
///   `screen = viewportCenter + pan + world * zoom`
/// Inverse world projection:
///   `world = (screen - viewportCenter - pan) / zoom`
class Camera2D {
  static const double minZoom = 0.14;
  static const double maxZoom = 6.50;
  static const double defaultZoom = 0.34;

  Offset pan;
  double zoom;

  Camera2D({
    this.pan = Offset.zero,
    this.zoom = defaultZoom,
  });

  Offset worldToScreen(Offset world, Size viewport) {
    final double cx = viewport.width * 0.5 + pan.dx;
    final double cy = viewport.height * 0.5 + pan.dy;
    return Offset(cx + world.dx * zoom, cy + world.dy * zoom);
  }

  Offset screenToWorld(Offset screen, Size viewport) {
    final double cx = viewport.width * 0.5 + pan.dx;
    final double cy = viewport.height * 0.5 + pan.dy;
    return Offset((screen.dx - cx) / zoom, (screen.dy - cy) / zoom);
  }

  void panBy(Offset screenDelta) {
    pan += screenDelta;
  }

  /// Zooms around `focalScreenPoint` so the world coordinate under the cursor/pinch stays fixed.
  void zoomAt({
    required Offset focalScreenPoint,
    required Size viewport,
    required double nextZoom,
  }) {
    final double clamped = nextZoom.clamp(minZoom, maxZoom);
    if ((clamped - zoom).abs() < 1e-6) {
      return;
    }
    final Offset anchorWorld = screenToWorld(focalScreenPoint, viewport);
    zoom = clamped;
    final Offset center = Offset(viewport.width * 0.5, viewport.height * 0.5);
    pan = focalScreenPoint - center - anchorWorld * zoom;
  }

  Rect visibleWorldRect(Size viewport, {double screenMargin = 64.0}) {
    final Offset topLeft =
        screenToWorld(Offset(-screenMargin, -screenMargin), viewport);
    final Offset bottomRight = screenToWorld(
      Offset(viewport.width + screenMargin, viewport.height + screenMargin),
      viewport,
    );
    return Rect.fromPoints(topLeft, bottomRight);
  }

  void lerpTowards({
    required Offset targetPan,
    required double targetZoom,
    required double t,
  }) {
    pan = Offset.lerp(pan, targetPan, t) ?? targetPan;
    zoom = lerpDouble(zoom, targetZoom, t) ?? targetZoom;
  }
}
