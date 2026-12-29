import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../datasource/cosmos_models.dart';
import '../theme/enuma_tokens.dart';
import 'camera_2d.dart';
import 'star_atlas_baker.dart';

/// Pre-allocated scratch buffers + cached `TextPainter`s (using bundled JetBrainsMono + IBMPlexSansKR)
/// reused across frames to guarantee zero GC churn and crisp Korean glyphs on both Impeller & CanvasKit.
class CosmosRenderScratch {
  int _capacity = 0;
  Float32List rstTransforms = Float32List(0);
  Float32List rects = Float32List(0);
  Int32List colors = Int32List(0);
  int lastVisibleStars = 0;

  final Map<String, TextPainter> _constellationLabels = <String, TextPainter>{};
  final Map<String, TextPainter> _starLabels = <String, TextPainter>{};

  void ensureCapacity(int starCount) {
    if (starCount <= _capacity) {
      return;
    }
    _capacity = starCount;
    rstTransforms = Float32List(starCount * 4);
    rects = Float32List(starCount * 4);
    colors = Int32List(starCount);
  }

  TextPainter getConstellationLabel(ConstellationItem item) {
    final String key = '${item.id}:${item.name}:${item.starCount}';
    return _constellationLabels.putIfAbsent(key, () {
      if (_constellationLabels.length > 64) {
        _constellationLabels.clear();
      }
      final Color color =
          EnumaTokens.constellationColor(item.id, alpha: 0xCC);
      final TextPainter tp = TextPainter(
        text: TextSpan(
          text: '◈ ${item.name} (${item.starCount})',
          style: TextStyle(
            color: color,
            fontFamily: EnumaTokens.monoFont,
            fontFamilyFallback: EnumaTokens.monoFallback,
            fontSize: 12.0,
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
          : (item.isDocument
              ? const Color(0xE6E2E8F0)
              : const Color(0xB8CBD5E1));
      final String prefix = item.isDocument ? '◆ ' : '';
      final TextPainter tp = TextPainter(
        text: TextSpan(
          text: '$prefix${item.title}',
          style: TextStyle(
            color: textColor,
            fontFamily: EnumaTokens.monoFont,
            fontFamilyFallback: EnumaTokens.monoFallback,
            fontSize: highlighted ? 12.5 : 11.5,
            fontWeight: highlighted ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: 230.0);
      return tp;
    });
  }
}

/// Guardrail #2: Single-pass GPU renderer (`Canvas.drawRawAtlas` + `Canvas.drawRawPoints` + GLSL Shader).
/// Zero Flutter Widgets are ever created for individual Stars or Synapses.
class CosmosCustomPainter extends CustomPainter {
  final CosmosFrameView frame;
  final Camera2D camera;
  final CosmosShaderAssets? shaders;
  final CosmosRenderScratch scratch;
  final int repaintEpoch;

  static const double _tile = CosmosShaderAssets.tileSize;
  static const double _halfTile = _tile * 0.5;
  static const int _maxVisibleStarLabels = 64;

  CosmosCustomPainter({
    required this.frame,
    required this.camera,
    required this.shaders,
    required this.scratch,
    required this.repaintEpoch,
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

    // Pass 1: Passive Synapses & Active Ignition/Focus Synapses (1 GPU draw call each)
    if (frame.edgeBuffer.isNotEmpty || frame.pulseEdgeBuffer.isNotEmpty) {
      canvas.save();
      canvas.translate(cx, cy);
      canvas.scale(zoom, zoom);

      if (frame.edgeBuffer.isNotEmpty) {
        final int synapseAlpha = (zoom * 72.0).round().clamp(24, 68);
        final Paint synapsePaint = Paint()
          ..color = Color.fromARGB(synapseAlpha, 148, 163, 184)
          ..strokeWidth = 1.0 / zoom
          ..style = PaintingStyle.stroke;
        canvas.drawRawPoints(
          ui.PointMode.lines,
          frame.edgeBuffer,
          synapsePaint,
        );
      }

      if (frame.pulseEdgeBuffer.isNotEmpty) {
        final Paint pulsePaint = Paint()
          ..color = const Color(0xCCF59E0B)
          ..strokeWidth = 1.65 / zoom
          ..style = PaintingStyle.stroke;
        canvas.drawRawPoints(
          ui.PointMode.lines,
          frame.pulseEdgeBuffer,
          pulsePaint,
        );
      }

      canvas.restore();
    }

    // Pass 2: Stars — single Canvas.drawRawAtlas instanced GPU batch
    final ui.Image? atlas = shaders?.starAtlas;
    final List<int> labelCandidates = <int>[];
    final int? focusedId = frame.focusedStarId;

    if (atlas != null && frame.starCount > 0) {
      scratch.ensureCapacity(frame.starCount);
      final Float32List stars = frame.starBuffer;
      final Float32List rst = scratch.rstTransforms;
      final Float32List rects = scratch.rects;
      final Int32List colors = scratch.colors;
      final List<StarLabelItem> labels = frame.starLabels;

      final Rect worldBounds =
          camera.visibleWorldRect(size, screenMargin: 56.0);
      final double minX = worldBounds.left;
      final double maxX = worldBounds.right;
      final double minY = worldBounds.top;
      final double maxY = worldBounds.bottom;

      final bool drawStarText =
          zoom >= 0.56 || frame.starCount <= 48;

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

        final double radius = stars[base + 2];
        final int clusterId = stars[base + 3].toInt();
        final double energy = stars[base + 4];

        final double sx = cx + wx * zoom;
        final double sy = cy + wy * zoom;

        final bool isFocused =
            focusedId != null && i < labels.length && labels[i].id == focusedId;
        final double sizeBoost = isFocused ? 1.35 : 1.0;
        final double spriteDiameter =
            (radius * zoom * 9.0 * sizeBoost).clamp(4.4, 64.0);
        final double scos = spriteDiameter / _tile;

        final int rOff = visible * 4;
        rst[rOff] = scos;
        rst[rOff + 1] = 0.0;
        rst[rOff + 2] = sx - scos * _halfTile;
        rst[rOff + 3] = sy - scos * _halfTile;

        double u0 = 0.0;
        double v0 = 0.0;
        if (spriteDiameter < 5.2 && !isFocused) {
          u0 = _tile;
          v0 = _tile;
        } else if (isFocused || radius >= 4.2) {
          u0 = 0.0;
          v0 = _tile;
        } else if (radius >= 2.75) {
          u0 = _tile;
          v0 = 0.0;
        }
        rects[rOff] = u0;
        rects[rOff + 1] = v0;
        rects[rOff + 2] = u0 + _tile;
        rects[rOff + 3] = v0 + _tile;

        colors[visible] = EnumaTokens.packModulateColor(clusterId, energy);
        visible++;

        if (i < labels.length &&
            (isFocused ||
                (drawStarText &&
                    labelCandidates.length < _maxVisibleStarLabels))) {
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
          ..blendMode = BlendMode.plus
          ..filterQuality = FilterQuality.low;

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

    // Pass 3A: LOD Constellation Headers (visible in Macro / Meso view)
    if (zoom < 1.10 && frame.constellations.isNotEmpty) {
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
        final TextPainter tp = scratch.getConstellationLabel(c);
        tp.paint(canvas, Offset(sx - tp.width * 0.5, sy - 32.0));
      }
    }

    // Pass 3B: LOD Frustum-Culled Star Title Labels (bundled Korean + Mono fonts)
    if (labelCandidates.isNotEmpty) {
      final Float32List stars = frame.starBuffer;
      final List<StarLabelItem> labels = frame.starLabels;
      for (final int idx in labelCandidates) {
        final StarLabelItem item = labels[idx];
        final int base = idx * kStarStride;
        final double sx = cx + stars[base] * zoom;
        final double sy = cy + stars[base + 1] * zoom;
        final bool isFocused = focusedId == item.id;

        final TextPainter tp =
            scratch.getStarTitleLabel(item, highlighted: isFocused);
        tp.paint(canvas, Offset(sx + 8.0, sy - tp.height * 0.5));
      }
    }
  }

  @override
  bool shouldRepaint(covariant CosmosCustomPainter oldDelegate) {
    return oldDelegate.repaintEpoch != repaintEpoch ||
        oldDelegate.shaders != shaders;
  }
}
