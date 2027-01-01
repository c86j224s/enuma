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

/// Pre-allocated scratch buffers + flat per-node 3D gyroscopic ring rotation arrays
/// + cached `TextPainter`s (bundled JetBrainsMono + IBMPlexSansKR).
class CosmosRenderScratch {
  int _capacity = 0;
  Float32List rstTransforms = Float32List(0);
  Float32List rects = Float32List(0);
  Int32List colors = Int32List(0);
  int lastVisibleStars = 0;

  // Per-node 3D ring orientation state (zero per-frame heap allocations)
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

  final Map<String, TextPainter> _constellationLabels = <String, TextPainter>{};
  final Map<String, TextPainter> _starLabels = <String, TextPainter>{};
  final Map<String, TextPainter> _vimiumLabels = <String, TextPainter>{};

  void clearLabelCaches() {
    _constellationLabels.clear();
    _starLabels.clear();
    _vimiumLabels.clear();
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

    for (int i = prevCap; i < starCount; i++) {
      int s = _xorshift32(0xE40A1229 ^ ((i + 1) * 2654435761));
      final double u1 = (s & 0xFFFF) / 65535.0;
      s = _xorshift32(s);
      final double u2 = (s & 0xFFFF) / 65535.0;
      final double z = u1 * 1.5 - 0.75; // tilted initial 3D ring orientation
      final double phi = u2 * math.pi * 2.0;
      final double rxy = math.sqrt(math.max(0.0, 1.0 - z * z));

      _baseNx[i] = rxy * math.cos(phi);
      _baseNy[i] = rxy * math.sin(phi);
      _baseNz[i] = z;
      _rngState[i] = s;
      _scheduleNextRotationSegment(i, 0.0, staggerInitial: true);
    }
  }

  static (double, double, double) _rodriguesRotate(
    double vx,
    double vy,
    double vz,
    double kx,
    double ky,
    double kz,
    double theta,
  ) {
    final double c = math.cos(theta);
    final double s = math.sin(theta);
    final double dot = kx * vx + ky * vy + kz * vz;
    final double cx = ky * vz - kz * vy;
    final double cy = kz * vx - kx * vz;
    final double cz = kx * vy - ky * vx;

    double rx = vx * c + cx * s + kx * dot * (1.0 - c);
    double ry = vy * c + cy * s + ky * dot * (1.0 - c);
    double rz = vz * c + cz * s + kz * dot * (1.0 - c);
    final double norm = math.sqrt(rx * rx + ry * ry + rz * rz);
    if (norm > 1e-6) {
      rx /= norm;
      ry /= norm;
      rz /= norm;
    }
    return (rx, ry, rz);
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
    final double anorm = math.sqrt(ax * ax + ay * ay + az * az);
    _axisX[i] = ax / anorm;
    _axisY[i] = ay / anorm;
    _axisZ[i] = az / anorm;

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
    _rngState[i] = s;
  }

  /// Evaluates current 3D ring normal `(nx, ny, nz)` at `elapsedSec` for node `i`.
  (double, double, double) sampleRingNormal(int i, double elapsedSec) {
    final double segEnd = _segStartSec[i] + _moveDurSec[i] + _holdDurSec[i];
    if (elapsedSec >= segEnd) {
      final (double nx, double ny, double nz) = _rodriguesRotate(
        _baseNx[i],
        _baseNy[i],
        _baseNz[i],
        _axisX[i],
        _axisY[i],
        _axisZ[i],
        _totalAngle[i],
      );
      _baseNx[i] = nx;
      _baseNy[i] = ny;
      _baseNz[i] = nz;
      _scheduleNextRotationSegment(i, elapsedSec);
    }

    final double localT =
        ((elapsedSec - _segStartSec[i]) / _moveDurSec[i]).clamp(0.0, 1.0);
    final double eased = localT * localT * (3.0 - 2.0 * localT);
    return _rodriguesRotate(
      _baseNx[i],
      _baseNy[i],
      _baseNz[i],
      _axisX[i],
      _axisY[i],
      _axisZ[i],
      _totalAngle[i] * eased,
    );
  }

  TextPainter getConstellationLabel(ConstellationItem item, {required bool dimmed}) {
    final String key = '${item.id}:${dimmed ? 1 : 0}:${item.name}:${item.starCount}';
    return _constellationLabels.putIfAbsent(key, () {
      if (_constellationLabels.length > 96) {
        _constellationLabels.clear();
      }
      final Color color = EnumaTokens.constellationColor(
        item.id,
        alpha: dimmed ? 0x4A : 0xD8,
      );
      final TextPainter tp = TextPainter(
        text: TextSpan(
          text: '◈ ${item.name} (${item.starCount})',
          style: TextStyle(
            color: color,
            fontFamily: EnumaTokens.monoFont,
            fontFamilyFallback: EnumaTokens.monoFallback,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.4,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: 260.0);
      return tp;
    });
  }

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

/// Guardrail #2: Single-pass GPU renderer (`Canvas.drawRawAtlas` + `Canvas.drawRawPoints` + GLSL Shaders).
/// Zero Flutter Widgets are ever created for individual Sphere+Ring nodes, Synapses, or Vimium badges.
class CosmosCustomPainter extends CustomPainter {
  final CosmosFrameView frame;
  final Camera2D camera;
  final CosmosShaderAssets? shaders;
  final CosmosRenderScratch scratch;
  final double elapsedSeconds;
  final int repaintEpoch;
  final List<VimiumHintOverlay> vimiumHints;
  final String vimiumPrefix;

  static const double _tile = CosmosShaderAssets.tileSize;
  static const double _halfTile = _tile * 0.5;
  static const int _gridCount = CosmosShaderAssets.gridCount;
  static const int _maxVisibleStarLabels = 64;

  CosmosCustomPainter({
    required this.frame,
    required this.camera,
    required this.shaders,
    required this.scratch,
    required this.elapsedSeconds,
    required this.repaintEpoch,
    this.vimiumHints = const <VimiumHintOverlay>[],
    this.vimiumPrefix = '',
  });

  @override
  void paint(Canvas canvas, Size size) {
    final Rect viewportRect = Offset.zero & size;

    // Pass 0: Deep Space Background (#05070A + custom GLSL fragment shader)
    final ui.FragmentProgram? bgProgram = shaders?.deepSpaceProgram;
    if (bgProgram != null) {
      final ui.FragmentShader shader = bgProgram.fragmentShader()
        ..setFloat(0, size.width)
        ..setFloat(1, size.height)
        ..setFloat(2, camera.pan.dx)
        ..setFloat(3, camera.pan.dy)
        ..setFloat(4, camera.zoom);
      canvas.drawRect(viewportRect, Paint()..shader = shader);
    } else {
      canvas.drawRect(
        viewportRect,
        Paint()..color = EnumaTokens.voidBlack,
      );
    }

    final double cx = size.width * 0.5 + camera.pan.dx;
    final double cy = size.height * 0.5 + camera.pan.dy;
    final double zoom = camera.zoom;
    final int? focusedId = frame.focusedStarId;

    // Resolve Action Potential wave origin in world coordinates
    double pulseOriginWx = -camera.pan.dx / zoom;
    double pulseOriginWy = -camera.pan.dy / zoom;
    if (focusedId != null && frame.starLabels.isNotEmpty) {
      final int fIdx =
          frame.starLabels.indexWhere((StarLabelItem s) => s.id == focusedId);
      if (fIdx >= 0 && fIdx < frame.starCount) {
        pulseOriginWx = frame.starBuffer[fIdx * kStarStride];
        pulseOriginWy = frame.starBuffer[fIdx * kStarStride + 1];
      }
    }

    // Pass 1: Passive Synapses & GLSL Action Potential Pulse Synapses (1 GPU draw call each)
    if (frame.edgeBuffer.isNotEmpty || frame.pulseEdgeBuffer.isNotEmpty) {
      canvas.save();
      canvas.translate(cx, cy);
      canvas.scale(zoom, zoom);

      if (frame.edgeBuffer.isNotEmpty) {
        final int baseAlpha = (zoom * 95.0).round().clamp(38, 92);
        final int synapseAlpha =
            frame.searchActive ? (baseAlpha * 0.42).round().clamp(16, 48) : baseAlpha;
        final Paint synapsePaint = Paint()
          ..color = Color.fromARGB(synapseAlpha, 148, 163, 184)
          ..strokeWidth = 1.15 / zoom
          ..style = PaintingStyle.stroke;
        canvas.drawRawPoints(
          ui.PointMode.lines,
          frame.edgeBuffer,
          synapsePaint,
        );
      }

      if (frame.pulseEdgeBuffer.isNotEmpty) {
        final Paint pulsePaint = Paint()
          ..strokeWidth = 2.15 / zoom
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke;

        final ui.FragmentProgram? pulseProg = shaders?.synapsePulseProgram;
        if (pulseProg != null) {
          final ui.FragmentShader pulseShader = pulseProg.fragmentShader()
            ..setFloat(0, pulseOriginWx)
            ..setFloat(1, pulseOriginWy)
            ..setFloat(2, elapsedSeconds);
          pulsePaint.shader = pulseShader;
        } else {
          pulsePaint.color = const Color(0xE6F59E0B);
        }

        canvas.drawRawPoints(
          ui.PointMode.lines,
          frame.pulseEdgeBuffer,
          pulsePaint,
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

        final double colorSlot = stars[base + 3];
        final double energy = stars[base + 4];

        final double sx = cx + wx * zoom;
        final double sy = cy + wy * zoom;

        final bool isFocused =
            focusedId != null && i < labels.length && labels[i].id == focusedId;

        final (double nx, double ny, double nz) =
            scratch.sampleRingNormal(i, elapsedSeconds);
        final int tileId =
            (((nz.clamp(-1.0, 1.0) + 1.0) * 0.5) * 63.0).round().clamp(0, 63);
        final double psi = (nx * nx + ny * ny) > 1e-6
            ? (math.atan2(ny, nx) - math.pi * 0.5)
            : 0.0;

        final double scos = baseScale * math.cos(psi);
        final double ssin = baseScale * math.sin(psi);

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

        final Paint atlasPaint = Paint()
          ..blendMode = BlendMode.srcOver
          ..filterQuality = FilterQuality.medium;

        canvas.drawRawAtlas(
          atlas,
          rstView,
          rectView,
          colorView,
          BlendMode.modulate,
          viewportRect,
          atlasPaint,
        );
      }
    }

    // Subtle crisp selection ring around focused node
    if (focusedId != null && frame.starLabels.isNotEmpty) {
      final int idx =
          frame.starLabels.indexWhere((StarLabelItem s) => s.id == focusedId);
      if (idx >= 0 && idx < frame.starCount) {
        final int base = idx * kStarStride;
        final double sx = cx + frame.starBuffer[base] * zoom;
        final double sy = cy + frame.starBuffer[base + 1] * zoom;
        canvas.drawCircle(
          Offset(sx, sy),
          uniformDiameter * 0.46,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.1
            ..color = const Color(0x99FDE68A),
        );
      }
    }

    // Pass 3A: LOD Constellation Headers
    if (zoom < 1.05 && frame.constellations.isNotEmpty) {
      for (final ConstellationItem c in frame.constellations) {
        if (c.starCount == 0) {
          continue;
        }
        final double sx = cx + c.centerX * zoom;
        final double sy = cy + c.centerY * zoom;
        if (sx < -140 ||
            sx > size.width + 140 ||
            sy < -60 ||
            sy > size.height + 60) {
          continue;
        }
        final TextPainter tp =
            scratch.getConstellationLabel(c, dimmed: frame.searchActive);
        tp.paint(
          canvas,
          Offset(sx - tp.width * 0.5, sy - uniformDiameter * 0.58 - 18.0),
        );
      }
    }

    // Pass 3B: LOD Frustum-Culled Node Title Labels
    if (labelCandidates.isNotEmpty) {
      final Float32List stars = frame.starBuffer;
      final List<StarLabelItem> labels = frame.starLabels;
      final double labelOffsetX = uniformDiameter * 0.42 + 4.0;
      for (final int idx in labelCandidates) {
        final StarLabelItem item = labels[idx];
        final int base = idx * kStarStride;
        final double sx = cx + stars[base] * zoom;
        final double sy = cy + stars[base + 1] * zoom;
        final double energy = stars[base + 4];
        final bool isHighlighted =
            focusedId == item.id || (frame.searchActive && energy > 1.45);

        final TextPainter tp =
            scratch.getStarTitleLabel(item, highlighted: isHighlighted);
        tp.paint(canvas, Offset(sx + labelOffsetX, sy - tp.height * 0.5));
      }
    }

    // Pass 4: Vimium 2-Char Jump Hint Rounded Pill Badges (rendered directly on Canvas)
    if (vimiumHints.isNotEmpty) {
      final Paint pillFill = Paint()..color = const Color(0xF20F1622);
      final Paint pillBorder = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = const Color(0xDCF59E0B);

      for (final VimiumHintOverlay hint in vimiumHints) {
        if (vimiumPrefix.isNotEmpty && !hint.code.startsWith(vimiumPrefix)) {
          continue;
        }
        final double sx = cx + hint.worldX * zoom;
        final double sy = cy + hint.worldY * zoom;
        if (sx < -40 ||
            sx > size.width + 40 ||
            sy < -40 ||
            sy > size.height + 40) {
          continue;
        }

        final TextPainter tp =
            scratch.getVimiumHintLabel(hint.code, vimiumPrefix);
        final double padX = 7.0;
        final double padY = 3.5;
        final double bw = tp.width + padX * 2.0;
        final double bh = tp.height + padY * 2.0;
        final double bx = sx - uniformDiameter * 0.30 - bw * 0.5;
        final double by = sy - uniformDiameter * 0.30 - bh * 0.5;

        final RRect badgeRRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(bx, by, bw, bh),
          const Radius.circular(9.0),
        );
        canvas.drawRRect(badgeRRect, pillFill);
        canvas.drawRRect(badgeRRect, pillBorder);
        tp.paint(canvas, Offset(bx + padX, by + padY));
      }
    }
  }

  @override
  bool shouldRepaint(covariant CosmosCustomPainter oldDelegate) {
    return oldDelegate.repaintEpoch != repaintEpoch ||
        oldDelegate.shaders != shaders ||
        oldDelegate.vimiumHints != vimiumHints ||
        oldDelegate.vimiumPrefix != vimiumPrefix;
  }
}
