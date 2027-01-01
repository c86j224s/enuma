import 'dart:math' as math;
import 'dart:ui';

/// 2D Astronomical Viewport Camera with focal-point zoom & 360-degree rotation invariance.
///
/// Screen projection:
///   `screen = viewportCenter + pan + rotate(world, rotation) * zoom`
/// Inverse world projection:
///   `world = rotate((screen - viewportCenter - pan) / zoom, -rotation)`
class Camera2D {
  static const double minZoom = 0.14;
  static const double maxZoom = 6.50;
  static const double defaultZoom = 0.34;

  Offset pan;
  double zoom;
  double rotation;

  Camera2D({
    this.pan = Offset.zero,
    this.zoom = defaultZoom,
    this.rotation = 0.0,
  });

  static double normalizeAngle(double radians) {
    double a = radians % (math.pi * 2.0);
    if (a > math.pi) {
      a -= math.pi * 2.0;
    } else if (a < -math.pi) {
      a += math.pi * 2.0;
    }
    return a;
  }

  static Offset rotateVector(Offset v, double radians) {
    if (radians == 0.0) {
      return v;
    }
    final double c = math.cos(radians);
    final double s = math.sin(radians);
    return Offset(v.dx * c - v.dy * s, v.dx * s + v.dy * c);
  }

  Offset worldToScreen(Offset world, Size viewport) {
    final double cx = viewport.width * 0.5 + pan.dx;
    final double cy = viewport.height * 0.5 + pan.dy;
    final Offset r = rotateVector(world, rotation);
    return Offset(cx + r.dx * zoom, cy + r.dy * zoom);
  }

  Offset screenToWorld(Offset screen, Size viewport) {
    final double cx = viewport.width * 0.5 + pan.dx;
    final double cy = viewport.height * 0.5 + pan.dy;
    final Offset scaled = Offset((screen.dx - cx) / zoom, (screen.dy - cy) / zoom);
    return rotateVector(scaled, -rotation);
  }

  void panBy(Offset screenDelta) {
    pan += screenDelta;
  }

  /// Simultaneously updates `zoom` and `rotation` around `focalScreenPoint`
  /// so the world coordinate under the cursor / 2-finger gesture stays fixed.
  void transformAt({
    required Offset focalScreenPoint,
    required Size viewport,
    required double nextZoom,
    required double nextRotation,
  }) {
    final double clampedZoom = nextZoom.clamp(minZoom, maxZoom);
    final double wrappedRot = normalizeAngle(nextRotation);
    if ((clampedZoom - zoom).abs() < 1e-6 &&
        (wrappedRot - rotation).abs() < 1e-6) {
      return;
    }
    final Offset anchorWorld = screenToWorld(focalScreenPoint, viewport);
    zoom = clampedZoom;
    rotation = wrappedRot;
    final Offset center = Offset(viewport.width * 0.5, viewport.height * 0.5);
    final Offset rotatedAnchor = rotateVector(anchorWorld, rotation);
    pan = focalScreenPoint - center - rotatedAnchor * zoom;
  }

  /// Zooms around `focalScreenPoint` so the world coordinate under the cursor/pinch stays fixed.
  void zoomAt({
    required Offset focalScreenPoint,
    required Size viewport,
    required double nextZoom,
  }) {
    transformAt(
      focalScreenPoint: focalScreenPoint,
      viewport: viewport,
      nextZoom: nextZoom,
      nextRotation: rotation,
    );
  }

  /// Rotates around `focalScreenPoint` by `deltaRadians`.
  void rotateAt({
    required Offset focalScreenPoint,
    required Size viewport,
    required double deltaRadians,
  }) {
    if (deltaRadians.abs() < 1e-6) {
      return;
    }
    transformAt(
      focalScreenPoint: focalScreenPoint,
      viewport: viewport,
      nextZoom: zoom,
      nextRotation: rotation + deltaRadians,
    );
  }

  /// Axis-aligned world bounding box enclosing all 4 rotated viewport corners.
  Rect visibleWorldRect(Size viewport, {double screenMargin = 64.0}) {
    final Offset p0 =
        screenToWorld(Offset(-screenMargin, -screenMargin), viewport);
    final Offset p1 = screenToWorld(
      Offset(viewport.width + screenMargin, -screenMargin),
      viewport,
    );
    final Offset p2 = screenToWorld(
      Offset(-screenMargin, viewport.height + screenMargin),
      viewport,
    );
    final Offset p3 = screenToWorld(
      Offset(viewport.width + screenMargin, viewport.height + screenMargin),
      viewport,
    );

    final double minX = math.min(math.min(p0.dx, p1.dx), math.min(p2.dx, p3.dx));
    final double maxX = math.max(math.max(p0.dx, p1.dx), math.max(p2.dx, p3.dx));
    final double minY = math.min(math.min(p0.dy, p1.dy), math.min(p2.dy, p3.dy));
    final double maxY = math.max(math.max(p0.dy, p1.dy), math.max(p2.dy, p3.dy));
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  /// Computes `pan` that places `world` at the center of the viewport for `forZoom` and `forRotation`.
  static Offset panForWorldCenter(
    Offset world, {
    required double forZoom,
    required double forRotation,
  }) {
    final Offset r = rotateVector(world, forRotation);
    return Offset(-r.dx * forZoom, -r.dy * forZoom);
  }

  void lerpTowards({
    required Offset targetPan,
    required double targetZoom,
    required double targetRotation,
    required double t,
  }) {
    pan = Offset.lerp(pan, targetPan, t) ?? targetPan;
    zoom = lerpDouble(zoom, targetZoom, t) ?? targetZoom;
    final double angleDiff = normalizeAngle(targetRotation - rotation);
    rotation = normalizeAngle(rotation + angleDiff * t);
  }
}
