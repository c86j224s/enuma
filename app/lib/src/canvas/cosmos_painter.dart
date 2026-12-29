import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../datasource/cosmos_models.dart';
import '../theme/enuma_tokens.dart';
import 'camera_2d.dart';
import 'star_atlas_baker.dart';

/// Pre-allocated scratch buffers reused across frames to guarantee zero GC churn at 120fps.
class CosmosRenderScratch {
  int _capacity = 0;
  Float32List rstTransforms = Float32List(0);
  Float32List rects = Float32List(0);
  Int32List colors = Int32List(0);
  int lastVisibleStars = 0;

  final Map<int, ui.Paragraph> _constellationParagraphs = <int, ui.Paragraph>{};

  void ensureCapacity(int starCount) {
    if (starCount <= _capacity) {
      return;
    }
    _capacity = starCount;
    rstTransforms = Float32List(starCount * 4);
    rects = Float32List(starCount * 4);
    colors = Int32List(starCount);
  }

  ui.Paragraph getConstellationLabel(ConstellationItem item) {
    return _constellationParagraphs.putIfAbsent(item.id, () {
      final int rgb = EnumaTokens
          .constellationRgb[item.id.abs() % EnumaTokens.constellationRgb.length];
      final ui.Color labelColor = ui.Color(0xB8000000 | rgb);
      final ui.ParagraphBuilder builder = ui.ParagraphBuilder(
        ui.ParagraphStyle(
          fontFamily: EnumaTokens.monoFont,
          fontSize: 12.0,
          maxLines: 1,
          textAlign: TextAlign.center,
        ),
      )
        ..pushStyle(
          ui.TextStyle(
            color: labelColor,
            fontFamily: EnumaTokens.monoFont,
            fontFamilyFallback: EnumaTokens.monoFallback,
            fontSize: 12.0,
            letterSpacing: 0.6,
          ),
        )
        ..addText('◈ ${item.name}');
      final ui.Paragraph paragraph = builder.build()
        ..layout(const ui.ParagraphConstraints(width: 220.0));
      return paragraph;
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

    // Pass 1: Synapses — contiguous [x1, y1, x2, y2] Float32List drawn in 1 GPU call
    if (frame.edgeBuffer.isNotEmpty) {
      final int synapseAlpha = (zoom * 56.0).round().clamp(14, 46);
      final Paint synapsePaint = Paint()
        ..color = Color.fromARGB(synapseAlpha, 148, 163, 184)
        ..strokeWidth = 1.0 / zoom
        ..style = PaintingStyle.stroke;

      canvas.save();
      canvas.translate(cx, cy);
      canvas.scale(zoom, zoom);
      canvas.drawRawPoints(
        ui.PointMode.lines,
        frame.edgeBuffer,
        synapsePaint,
      );
      canvas.restore();
    }

    // Pass 2: Stars — single Canvas.drawRawAtlas instanced GPU batch
    final ui.Image? atlas = shaders?.starAtlas;
    if (atlas != null && frame.starCount > 0) {
      scratch.ensureCapacity(frame.starCount);
      final Float32List stars = frame.starBuffer;
      final Float32List rst = scratch.rstTransforms;
      final Float32List rects = scratch.rects;
      final Int32List colors = scratch.colors;

      final Rect worldBounds = camera.visibleWorldRect(size, screenMargin: 48.0);
      final double minX = worldBounds.left;
      final double maxX = worldBounds.right;
      final double minY = worldBounds.top;
      final double maxY = worldBounds.bottom;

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

        // Sprite diameter in screen pixels (corona extends ~3.4x core radius)
        final double spriteDiameter =
            (radius * zoom * 7.2).clamp(3.6, 58.0);
        final double scos = spriteDiameter / _tile;

        final int rOff = visible * 4;
        rst[rOff] = scos;
        rst[rOff + 1] = 0.0;
        rst[rOff + 2] = sx - scos * _halfTile;
        rst[rOff + 3] = sy - scos * _halfTile;

        // Select tile from 2x2 procedural star atlas:
        // (0,0) standard | (1,0) document star | (0,1) hub diffraction | (1,1) distant pinpoint
        double u0 = 0.0;
        double v0 = 0.0;
        if (spriteDiameter < 5.2) {
          u0 = _tile;
          v0 = _tile;
        } else if (radius >= 4.2) {
          u0 = 0.0;
          v0 = _tile;
        } else if (radius >= 2.6) {
          u0 = _tile;
          v0 = 0.0;
        }
        rects[rOff] = u0;
        rects[rOff + 1] = v0;
        rects[rOff + 2] = u0 + _tile;
        rects[rOff + 3] = v0 + _tile;

        colors[visible] = EnumaTokens.packModulateColor(clusterId, energy);
        visible++;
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

    // Pass 3: LOD Constellation Labels (Macro view: cached ui.Paragraphs, zero per-frame layout)
    if (zoom < 1.15 && frame.constellations.isNotEmpty) {
      for (final ConstellationItem c in frame.constellations) {
        final double sx = cx + c.centerX * zoom;
        final double sy = cy + c.centerY * zoom;
        if (sx < -120 ||
            sx > size.width + 120 ||
            sy < -60 ||
            sy > size.height + 60) {
          continue;
        }
        final ui.Paragraph p = scratch.getConstellationLabel(c);
        canvas.drawParagraph(p, Offset(sx - 110.0, sy - 24.0));
      }
    }
  }

  @override
  bool shouldRepaint(covariant CosmosCustomPainter oldDelegate) {
    return oldDelegate.repaintEpoch != repaintEpoch ||
        oldDelegate.shaders != shaders;
  }
}
