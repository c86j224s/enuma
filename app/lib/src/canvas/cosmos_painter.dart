import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../datasource/cosmos_models.dart';
import '../theme/enuma_tokens.dart';
import 'camera_2d.dart';
import 'star_atlas_baker.dart';

/// Computes the uniform screen-space sprite box diameter for all sphere+ring nodes.
double computeUniformNodeSpriteDiameter(double zoom, int starCount) {
  if (starCount > 500) {
    return (46.0 * zoom).clamp(14.0, 96.0);
  }
  return (78.0 * zoom).clamp(46.0, 118.0);
}

/// Mutable render state notifier driving `CosmosCustomPainter` directly at 60/120Hz
/// WITHOUT triggering `setState` widget rebuilds on the surrounding Flutter page.
class CosmosCanvasNotifier extends ChangeNotifier {
  CosmosFrameView? frame;
  CosmosShaderAssets? shaders;
  double elapsedSeconds = 0.0;
  List<VimiumHintOverlay> vimiumHints = const <VimiumHintOverlay>[];
  String vimiumPrefix = '';

  void notifyFrame() {
    notifyListeners();
  }
}

/// Pre-allocated scratch buffers + flat per-node 3D gyroscopic ring rotation arrays
/// + reusable `Paint` objects + cached `TextPainter`s (zero per-frame heap allocations).
class CosmosRenderScratch {
  int _capacity = 0;
  Float32List rstTransforms = Float32List(0);
  Float32List rects = Float32List(0);
  Int32List colors = Int32List(0);
  int lastVisibleStars = 0;

  // Per-node 3D ring orientation state & stationary caches
  Float32List _baseNx = Float32List(0);
  Float32List _baseNy = Float32List(0);
  Float32List _baseNz = Float32List(0);
  Float32List _axisX = Float32List(0);
  Float32List _axisY = Float32List(0);
  Float32List _axisZ = Float32List(0);
  Float32List _totalAngle = Float32List(0);
  Float32List _segStartSec = Float32List(0);
  Float32List _moveDurSec = Float32List(0);
  Float32List _holdDurSec = Float32List(0);
  Uint32List _rngState = Uint32List(0);

  Uint8List _curTileId = Uint8List(0);
  Uint8List _isRestingCached = Uint8List(0);
  Float32List _curCosPsi = Float32List(0);
  Float32List _curSinPsi = Float32List(0);

  // Cached O(1) focus lookup
  int _cachedFocusGen = -1;
  int? _cachedFocusStarId;
  int _cachedFocusIndex = -1;

  // Reusable Paint instances (0 allocations per frame)
  final Paint bgPaint = Paint();
  final Paint fallbackBgPaint = Paint()..color = EnumaTokens.voidBlack;
  final Paint synapsePaint = Paint()..style = PaintingStyle.stroke;
  final Paint pulsePaint = Paint()
    ..strokeCap = StrokeCap.round
    ..style = PaintingStyle.stroke;
  final Paint atlasPaint = Paint()
    ..blendMode = BlendMode.srcOver
    ..filterQuality = FilterQuality.low;
  final Paint focusRingPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.1
    ..color = const Color(0x99FDE68A);
  final Paint vimiumFillPaint = Paint()..color = const Color(0xF20F1622);
  final Paint vimiumBorderPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.2
    ..color = const Color(0xDCF59E0B);

  final Map<String, TextPainter> _starLabels = <String, TextPainter>{};
  final Map<String, TextPainter> _vimiumLabels = <String, TextPainter>{};

  void clearLabelCaches() {
    _starLabels.clear();
    _vimiumLabels.clear();
  }

  int resolveFocusedIndex(CosmosFrameView frame) {
    final int? fid = frame.focusedStarId;
    if (fid == null) {
      return -1;
    }
    if (_cachedFocusGen == frame.generation && _cachedFocusStarId == fid) {
      return _cachedFocusIndex;
    }
    _cachedFocusGen = frame.generation;
    _cachedFocusStarId = fid;
    final List<StarLabelItem> labels = frame.starLabels;
    final int limit = math.min(frame.starCount, labels.length);
    for (int i = 0; i < limit; i++) {
      if (labels[i].id == fid) {
        _cachedFocusIndex = i;
        return i;
      }
    }
    _cachedFocusIndex = -1;
    return -1;
  }

  static int _xorshift32(int state) {
    int x = state & 0xFFFFFFFF;
    if (x == 0) {
      x = 0x9E3779B9;
    }
    x ^= (x << 13) & 0xFFFFFFFF;
    x ^= (x >>> 17);
    x ^= (x << 5) & 0xFFFFFFFF;
    return x & 0xFFFFFFFF;
  }

  void ensureCapacity(int starCount) {
    if (starCount <= _capacity) {
      return;
    }
    final int prevCap = _capacity;
    _capacity = starCount;
    rstTransforms = Float32List(starCount * 4);
    rects = Float32List(starCount * 4);
    colors = Int32List(starCount);

    final Float32List nextBaseNx = Float32List(starCount);
    final Float32List nextBaseNy = Float32List(starCount);
    final Float32List nextBaseNz = Float32List(starCount);
    final Float32List nextAxisX = Float32List(starCount);
    final Float32List nextAxisY = Float32List(starCount);
    final Float32List nextAxisZ = Float32List(starCount);
    final Float32List nextAngle = Float32List(starCount);
    final Float32List nextStart = Float32List(starCount);
    final Float32List nextMove = Float32List(starCount);
    final Float32List nextHold = Float32List(starCount);
    final Uint32List nextRng = Uint32List(starCount);
    final Uint8List nextTile = Uint8List(starCount);
    final Uint8List nextRest = Uint8List(starCount);
    final Float32List nextCos = Float32List(starCount);
    final Float32List nextSin = Float32List(starCount);

    if (prevCap > 0) {
      nextBaseNx.setRange(0, prevCap, _baseNx);
      nextBaseNy.setRange(0, prevCap, _baseNy);
      nextBaseNz.setRange(0, prevCap, _baseNz);
      nextAxisX.setRange(0, prevCap, _axisX);
      nextAxisY.setRange(0, prevCap, _axisY);
      nextAxisZ.setRange(0, prevCap, _axisZ);
      nextAngle.setRange(0, prevCap, _totalAngle);
      nextStart.setRange(0, prevCap, _segStartSec);
      nextMove.setRange(0, prevCap, _moveDurSec);
      nextHold.setRange(0, prevCap, _holdDurSec);
      nextRng.setRange(0, prevCap, _rngState);
      nextTile.setRange(0, prevCap, _curTileId);
      nextRest.setRange(0, prevCap, _isRestingCached);
      nextCos.setRange(0, prevCap, _curCosPsi);
      nextSin.setRange(0, prevCap, _curSinPsi);
    }

    _baseNx = nextBaseNx;
    _baseNy = nextBaseNy;
    _baseNz = nextBaseNz;
    _axisX = nextAxisX;
    _axisY = nextAxisY;
    _axisZ = nextAxisZ;
    _totalAngle = nextAngle;
    _segStartSec = nextStart;
    _moveDurSec = nextMove;
    _holdDurSec = nextHold;
    _rngState = nextRng;
    _curTileId = nextTile;
    _isRestingCached = nextRest;
    _curCosPsi = nextCos;
    _curSinPsi = nextSin;

    for (int i = prevCap; i < starCount; i++) {
      int s = _xorshift32(0xE40A1229 ^ ((i + 1) * 2654435761));
      final double u1 = (s & 0xFFFF) / 65535.0;
      s = _xorshift32(s);
      final double u2 = (s & 0xFFFF) / 65535.0;
      final double z = u1 * 1.5 - 0.75;
      final double phi = u2 * math.pi * 2.0;
      final double rxy = math.sqrt(math.max(0.0, 1.0 - z * z));

      _baseNx[i] = rxy * math.cos(phi);
      _baseNy[i] = rxy * math.sin(phi);
      _baseNz[i] = z;
      _rngState[i] = s;
      _scheduleNextRotationSegment(i, 0.0, staggerInitial: true);
      _writeProjectedOrientation(i, _baseNx[i], _baseNy[i], _baseNz[i]);
    }
  }

  /// Algebraic `atan2`-free screen projection of 3D unit ring normal `(nx, ny, nz)`:
  /// Since `psi = atan2(ny, nx) - pi/2`, `cos(psi) = ny / rxy` and `sin(psi) = -nx / rxy`!
  @pragma('vm:prefer-inline')
  void _writeProjectedOrientation(int i, double nx, double ny, double nz) {
    _curTileId[i] =
        (((nz.clamp(-1.0, 1.0) + 1.0) * 0.5) * 63.0).round().clamp(0, 63);
    final double rxySq = nx * nx + ny * ny;
    if (rxySq > 1e-6) {
      final double invRxy = 1.0 / math.sqrt(rxySq);
      _curCosPsi[i] = ny * invRxy;
      _curSinPsi[i] = -nx * invRxy;
    } else {
      _curCosPsi[i] = 1.0;
      _curSinPsi[i] = 0.0;
    }
  }

  void _commitAndAdvanceSegment(int i, double elapsedSec) {
    final double theta = _totalAngle[i];
    final double c = math.cos(theta);
    final double s = math.sin(theta);
    final double vx = _baseNx[i];
    final double vy = _baseNy[i];
    final double vz = _baseNz[i];
    final double kx = _axisX[i];
    final double ky = _axisY[i];
    final double kz = _axisZ[i];

    final double dot = kx * vx + ky * vy + kz * vz;
    final double cx = ky * vz - kz * vy;
    final double cy = kz * vx - kx * vz;
    final double cz = kx * vy - ky * vx;

    double rx = vx * c + cx * s + kx * dot * (1.0 - c);
    double ry = vy * c + cy * s + ky * dot * (1.0 - c);
    double rz = vz * c + cz * s + kz * dot * (1.0 - c);
    final double norm = math.sqrt(rx * rx + ry * ry + rz * rz);
    if (norm > 1e-6) {
      final double inv = 1.0 / norm;
      rx *= inv;
      ry *= inv;
      rz *= inv;
    }
    _baseNx[i] = rx;
    _baseNy[i] = ry;
    _baseNz[i] = rz;
    _scheduleNextRotationSegment(i, elapsedSec);
  }

  void _scheduleNextRotationSegment(
    int i,
    double nowSec, {
    bool staggerInitial = false,
  }) {
    int s = _xorshift32(_rngState[i]);
    final int mode = s % 5; // 0,1 = Up/Down Pitch | 2,3 = Left/Right Yaw | 4 = Diagonal Gimbal
    s = _xorshift32(s);
    final double jitter = ((s & 0xFFFF) / 65535.0 - 0.5) * 0.28;

    double ax;
    double ay;
    double az;
    if (mode <= 1) {
      ax = 1.0;
      ay = jitter;
      az = jitter * 0.4;
    } else if (mode <= 3) {
      ax = jitter;
      ay = 1.0;
      az = jitter * 0.4;
    } else {
      ax = 0.72;
      ay = jitter >= 0 ? 0.68 : -0.68;
      az = jitter;
    }
    final double invAnorm = 1.0 / math.sqrt(ax * ax + ay * ay + az * az);
    _axisX[i] = ax * invAnorm;
    _axisY[i] = ay * invAnorm;
    _axisZ[i] = az * invAnorm;

    s = _xorshift32(s);
    final double dir = (s & 1) == 0 ? 1.0 : -1.0;
    final double mag = 1.25 + ((s >>> 1) & 0xFFFF) / 65535.0 * 1.65;
    _totalAngle[i] = dir * mag;

    s = _xorshift32(s);
    final double moveDur = 1.9 + (s & 0xFFFF) / 65535.0 * 1.9;
    s = _xorshift32(s);
    final double holdDur = 0.45 + (s & 0xFFFF) / 65535.0 * 1.35;

    if (staggerInitial) {
      s = _xorshift32(s);
      final double phaseOffset = ((s & 0xFFFF) / 65535.0) * (moveDur + holdDur);
      _segStartSec[i] = nowSec - phaseOffset;
    } else {
      _segStartSec[i] = nowSec;
    }
    _moveDurSec[i] = moveDur;
    _holdDurSec[i] = holdDur;
    _isRestingCached[i] = 0;
    _rngState[i] = s;
  }

  /// Updates `_curTileId[i]`, `_curCosPsi[i]`, `_curSinPsi[i]` in-place with zero allocations
  /// and skips all trig during the stationary interval hold window.
  @pragma('vm:prefer-inline')
  void updateRingProjection(int i, double elapsedSec) {
    final double start = _segStartSec[i];
    final double moveDur = _moveDurSec[i];
    final double moveEnd = start + moveDur;

    if (elapsedSec >= moveEnd) {
      if (elapsedSec < moveEnd + _holdDurSec[i]) {
        if (_isRestingCached[i] != 0) {
          return; // 0 trig calls while resting!
        }
        _isRestingCached[i] = 1;
      } else {
        _commitAndAdvanceSegment(i, elapsedSec);
      }
    }

    final double localT =
        ((elapsedSec - _segStartSec[i]) / _moveDurSec[i]).clamp(0.0, 1.0);
    final double eased = localT * localT * (3.0 - 2.0 * localT);
    final double theta = _totalAngle[i] * eased;
    final double c = math.cos(theta);
    final double s = math.sin(theta);

    final double vx = _baseNx[i];
    final double vy = _baseNy[i];
    final double vz = _baseNz[i];
    final double kx = _axisX[i];
    final double ky = _axisY[i];
    final double kz = _axisZ[i];

    final double dot = kx * vx + ky * vy + kz * vz;
    final double cx = ky * vz - kz * vy;
    final double cy = kz * vx - kx * vz;
    final double cz = kx * vy - ky * vx;

    final double rx = vx * c + cx * s + kx * dot * (1.0 - c);
    final double ry = vy * c + cy * s + ky * dot * (1.0 - c);
    final double rz = vz * c + cz * s + kz * dot * (1.0 - c);

    _writeProjectedOrientation(i, rx, ry, rz);
  }

  @pragma('vm:prefer-inline')
  int tileIdAt(int i) => _curTileId[i];

  @pragma('vm:prefer-inline')
  double cosPsiAt(int i) => _curCosPsi[i];

  @pragma('vm:prefer-inline')
  double sinPsiAt(int i) => _curSinPsi[i];

  TextPainter getStarTitleLabel(StarLabelItem item, {required bool highlighted}) {
    final String key =
        '${item.id}:${highlighted ? 1 : 0}:${item.isDocument ? 1 : 0}:${item.title}';
    return _starLabels.putIfAbsent(key, () {
      if (_starLabels.length > 512) {
        _starLabels.clear();
      }
      final Color textColor = highlighted
          ? EnumaTokens.starGold
          : const Color(0xF0E2E8F0);
      final String prefix = item.isDocument ? '◆ ' : '';
      final TextPainter tp = TextPainter(
        text: TextSpan(
          text: '$prefix${item.title}',
          style: TextStyle(
            color: textColor,
            fontFamily: EnumaTokens.monoFont,
            fontFamilyFallback: EnumaTokens.monoFallback,
            fontSize: highlighted ? 13.0 : 12.0,
            fontWeight: highlighted ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: 240.0);
      return tp;
    });
  }

  TextPainter getVimiumHintLabel(String code, String matchedPrefix) {
    final String key = '$code:$matchedPrefix';
    return _vimiumLabels.putIfAbsent(key, () {
      if (_vimiumLabels.length > 256) {
        _vimiumLabels.clear();
      }
      final int prefixLen = matchedPrefix.length.clamp(0, code.length);
      final String head = code.substring(0, prefixLen);
      final String tail = code.substring(prefixLen);

      final TextPainter tp = TextPainter(
        text: TextSpan(
          children: <InlineSpan>[
            if (head.isNotEmpty)
              TextSpan(
                text: head,
                style: const TextStyle(
                  color: Color(0x88FDE68A),
                  fontFamily: EnumaTokens.monoFont,
                  fontSize: 11.0,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.6,
                ),
              ),
            TextSpan(
              text: tail,
              style: const TextStyle(
                color: EnumaTokens.starGold,
                fontFamily: EnumaTokens.monoFont,
                fontSize: 11.0,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.6,
              ),
            ),
          ],
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      return tp;
    });
  }
}

/// Guardrail #2: Single-pass GPU renderer (`Canvas.drawRawAtlas` + `Canvas.drawRawPoints` + cached GLSL Shaders).
/// Zero Flutter Widgets are ever created for individual Sphere+Ring nodes, Synapses, or Vimium badges.
class CosmosCustomPainter extends CustomPainter {
  final CosmosCanvasNotifier canvasState;
  final Camera2D camera;
  final CosmosRenderScratch scratch;

  static const double _tile = CosmosShaderAssets.tileSize;
  static const double _halfTile = _tile * 0.5;
  static const int _gridCount = CosmosShaderAssets.gridCount;
  static const int _maxVisibleStarLabels = 64;

  CosmosCustomPainter({
    required this.canvasState,
    required this.camera,
    required this.scratch,
  }) : super(repaint: canvasState);

  @override
  void paint(Canvas canvas, Size size) {
    final Rect viewportRect = Offset.zero & size;
    final CosmosFrameView? frame = canvasState.frame;
    final CosmosShaderAssets? shaders = canvasState.shaders;
    final double elapsedSeconds = canvasState.elapsedSeconds;

    // Pass 0: Deep Space Background (#05070A + cached GLSL fragment shader)
    final ui.FragmentShader? bgShader = shaders?.deepSpaceShader;
    if (bgShader != null) {
      bgShader
        ..setFloat(0, size.width)
        ..setFloat(1, size.height)
        ..setFloat(2, camera.pan.dx)
        ..setFloat(3, camera.pan.dy)
        ..setFloat(4, camera.zoom);
      scratch.bgPaint.shader = bgShader;
      canvas.drawRect(viewportRect, scratch.bgPaint);
    } else {
      canvas.drawRect(viewportRect, scratch.fallbackBgPaint);
    }

    if (frame == null) {
      return;
    }

    final double cx = size.width * 0.5 + camera.pan.dx;
    final double cy = size.height * 0.5 + camera.pan.dy;
    final double zoom = camera.zoom;
    final double rot = camera.rotation;
    final bool isRotated = rot.abs() > 1e-6;
    final double cosR = isRotated ? math.cos(rot) : 1.0;
    final double sinR = isRotated ? math.sin(rot) : 0.0;

    final int focusedIdx = scratch.resolveFocusedIndex(frame);

    // Resolve Action Potential wave origin in world coordinates
    double pulseOriginWx;
    double pulseOriginWy;
    if (focusedIdx >= 0 && focusedIdx < frame.starCount) {
      pulseOriginWx = frame.starBuffer[focusedIdx * kStarStride];
      pulseOriginWy = frame.starBuffer[focusedIdx * kStarStride + 1];
    } else {
      final Offset centerWorld =
          camera.screenToWorld(Offset(size.width * 0.5, size.height * 0.5), size);
      pulseOriginWx = centerWorld.dx;
      pulseOriginWy = centerWorld.dy;
    }

    // Pass 1: Passive Synapses & GLSL Action Potential Pulse Synapses (1 GPU draw call each)
    if (frame.edgeBuffer.isNotEmpty || frame.pulseEdgeBuffer.isNotEmpty) {
      canvas.save();
      canvas.translate(cx, cy);
      if (isRotated) {
        canvas.rotate(rot);
      }
      canvas.scale(zoom, zoom);

      if (frame.edgeBuffer.isNotEmpty) {
        final int baseAlpha = (zoom * 95.0).round().clamp(38, 92);
        final int synapseAlpha = frame.searchActive
            ? (baseAlpha * 0.42).round().clamp(16, 48)
            : baseAlpha;
        scratch.synapsePaint
          ..color = Color.fromARGB(synapseAlpha, 148, 163, 184)
          ..strokeWidth = 1.15 / zoom;
        canvas.drawRawPoints(
          ui.PointMode.lines,
          frame.edgeBuffer,
          scratch.synapsePaint,
        );
      }

      if (frame.pulseEdgeBuffer.isNotEmpty) {
        scratch.pulsePaint.strokeWidth = 2.15 / zoom;
        final ui.FragmentShader? pulseShader = shaders?.synapsePulseShader;
        if (pulseShader != null) {
          pulseShader
            ..setFloat(0, pulseOriginWx)
            ..setFloat(1, pulseOriginWy)
            ..setFloat(2, elapsedSeconds);
          scratch.pulsePaint.shader = pulseShader;
        } else {
          scratch.pulsePaint.shader = null;
          scratch.pulsePaint.color = const Color(0xE6F59E0B);
        }

        canvas.drawRawPoints(
          ui.PointMode.lines,
          frame.pulseEdgeBuffer,
          scratch.pulsePaint,
        );
      }

      canvas.restore();
    }

    // Pass 2: Uniform 3D Spheres + 3D Gyroscopic Rotating Rings (`Canvas.drawRawAtlas`)
    final ui.Image? atlas = shaders?.starAtlas;
    final List<int> labelCandidates = <int>[];
    final double uniformDiameter =
        computeUniformNodeSpriteDiameter(zoom, frame.starCount);
    final double baseScale = uniformDiameter / _tile;

    if (atlas != null && frame.starCount > 0) {
      scratch.ensureCapacity(frame.starCount);
      final Float32List stars = frame.starBuffer;
      final Float32List rst = scratch.rstTransforms;
      final Float32List rects = scratch.rects;
      final Int32List colors = scratch.colors;
      final List<StarLabelItem> labels = frame.starLabels;

      final Rect worldBounds =
          camera.visibleWorldRect(size, screenMargin: 84.0);
      final double minX = worldBounds.left;
      final double maxX = worldBounds.right;
      final double minY = worldBounds.top;
      final double maxY = worldBounds.bottom;
      final double screenMargin = 84.0;

      final bool drawStarText =
          frame.searchActive || zoom >= 0.45 || frame.starCount <= 64;

      int visible = 0;
      final int total = frame.starCount;
      for (int i = 0; i < total; i++) {
        final int base = i * kStarStride;
        final double wx = stars[base];
        if (wx < minX || wx > maxX) {
          continue;
        }
        final double wy = stars[base + 1];
        if (wy < minY || wy > maxY) {
          continue;
        }

        final double rx = isRotated ? (wx * cosR - wy * sinR) : wx;
        final double ry = isRotated ? (wx * sinR + wy * cosR) : wy;
        final double sx = cx + rx * zoom;
        final double sy = cy + ry * zoom;
        if (sx < -screenMargin ||
            sx > size.width + screenMargin ||
            sy < -screenMargin ||
            sy > size.height + screenMargin) {
          continue;
        }

        final double colorSlot = stars[base + 3];
        final double energy = stars[base + 4];
        final bool isFocused = i == focusedIdx;

        scratch.updateRingProjection(i, elapsedSeconds);
        final int tileId = scratch.tileIdAt(i);
        final double scos = baseScale * scratch.cosPsiAt(i);
        final double ssin = baseScale * scratch.sinPsiAt(i);

        final int rOff = visible * 4;
        rst[rOff] = scos;
        rst[rOff + 1] = ssin;
        rst[rOff + 2] = sx - (scos * _halfTile - ssin * _halfTile);
        rst[rOff + 3] = sy - (ssin * _halfTile + scos * _halfTile);

        final double u0 = (tileId % _gridCount) * _tile;
        final double v0 = (tileId ~/ _gridCount) * _tile;
        rects[rOff] = u0;
        rects[rOff + 1] = v0;
        rects[rOff + 2] = u0 + _tile;
        rects[rOff + 3] = v0 + _tile;

        colors[visible] = EnumaTokens.packSphereModulateColor(
          colorSlot,
          energy,
          isFocused: isFocused,
        );
        visible++;

        final bool eligibleForLabel = frame.searchActive
            ? (isFocused || energy >= 0.75)
            : (isFocused || drawStarText);
        if (i < labels.length &&
            eligibleForLabel &&
            labelCandidates.length < _maxVisibleStarLabels) {
          labelCandidates.add(i);
        }
      }

      scratch.lastVisibleStars = visible;
      if (visible > 0) {
        final Float32List rstView =
            Float32List.sublistView(rst, 0, visible * 4);
        final Float32List rectView =
            Float32List.sublistView(rects, 0, visible * 4);
        final Int32List colorView = Int32List.sublistView(colors, 0, visible);

        canvas.drawRawAtlas(
          atlas,
          rstView,
          rectView,
          colorView,
          BlendMode.modulate,
          viewportRect,
          scratch.atlasPaint,
        );
      }
    }

    // Subtle crisp selection ring around focused node
    if (focusedIdx >= 0 && focusedIdx < frame.starCount) {
      final int base = focusedIdx * kStarStride;
      final double wx = frame.starBuffer[base];
      final double wy = frame.starBuffer[base + 1];
      final double rx = isRotated ? (wx * cosR - wy * sinR) : wx;
      final double ry = isRotated ? (wx * sinR + wy * cosR) : wy;
      canvas.drawCircle(
        Offset(cx + rx * zoom, cy + ry * zoom),
        uniformDiameter * 0.46,
        scratch.focusRingPaint,
      );
    }

    // Pass 3: LOD Frustum-Culled Node Title Labels (upright even when camera rotates; zero constellation clutter)
    if (labelCandidates.isNotEmpty) {
      final Float32List stars = frame.starBuffer;
      final List<StarLabelItem> labels = frame.starLabels;
      final double labelOffsetX = uniformDiameter * 0.42 + 4.0;
      for (final int idx in labelCandidates) {
        final StarLabelItem item = labels[idx];
        final int base = idx * kStarStride;
        final double wx = stars[base];
        final double wy = stars[base + 1];
        final double rx = isRotated ? (wx * cosR - wy * sinR) : wx;
        final double ry = isRotated ? (wx * sinR + wy * cosR) : wy;
        final double sx = cx + rx * zoom;
        final double sy = cy + ry * zoom;
        final double energy = stars[base + 4];
        final bool isHighlighted =
            idx == focusedIdx || (frame.searchActive && energy > 1.45);

        final TextPainter tp =
            scratch.getStarTitleLabel(item, highlighted: isHighlighted);
        tp.paint(canvas, Offset(sx + labelOffsetX, sy - tp.height * 0.5));
      }
    }

    // Pass 4: Vimium 2-Char Jump Hint Rounded Pill Badges (rendered directly on Canvas)
    final List<VimiumHintOverlay> vimiumHints = canvasState.vimiumHints;
    final String vimiumPrefix = canvasState.vimiumPrefix;
    if (vimiumHints.isNotEmpty) {
      for (final VimiumHintOverlay hint in vimiumHints) {
        if (vimiumPrefix.isNotEmpty && !hint.code.startsWith(vimiumPrefix)) {
          continue;
        }
        final double rx = isRotated
            ? (hint.worldX * cosR - hint.worldY * sinR)
            : hint.worldX;
        final double ry = isRotated
            ? (hint.worldX * sinR + hint.worldY * cosR)
            : hint.worldY;
        final double sx = cx + rx * zoom;
        final double sy = cy + ry * zoom;
        if (sx < -40 ||
            sx > size.width + 40 ||
            sy < -40 ||
            sy > size.height + 40) {
          continue;
        }

        final TextPainter tp =
            scratch.getVimiumHintLabel(hint.code, vimiumPrefix);
        const double padX = 7.0;
        const double padY = 3.5;
        final double bw = tp.width + padX * 2.0;
        final double bh = tp.height + padY * 2.0;
        final double bx = sx - uniformDiameter * 0.30 - bw * 0.5;
        final double by = sy - uniformDiameter * 0.30 - bh * 0.5;

        final RRect badgeRRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(bx, by, bw, bh),
          const Radius.circular(9.0),
        );
        canvas.drawRRect(badgeRRect, scratch.vimiumFillPaint);
        canvas.drawRRect(badgeRRect, scratch.vimiumBorderPaint);
        tp.paint(canvas, Offset(bx + padX, by + padY));
      }
    }
  }

  @override
  bool shouldRepaint(covariant CosmosCustomPainter oldDelegate) {
    return oldDelegate.canvasState != canvasState ||
        oldDelegate.camera != camera;
  }
}
