import 'dart:math' as math;
import 'dart:ui' as ui;

class CosmosShaderAssets {
  final ui.Image starAtlas;
  final ui.FragmentProgram? deepSpaceProgram;
  final ui.FragmentProgram? synapsePulseProgram;
  final ui.FragmentShader? deepSpaceShader;
  final ui.FragmentShader? synapsePulseShader;

  const CosmosShaderAssets({
    required this.starAtlas,
    required this.deepSpaceProgram,
    required this.synapsePulseProgram,
    required this.deepSpaceShader,
    required this.synapsePulseShader,
  });

  /// 8x8 = 64 3D inclination tiles (`128x128` each -> `1024x1024` atlas).
  static const int gridCount = 8;
  static const int totalTiles = 64;
  static const int atlasSize = 1024;
  static const double tileSize = 128.0;

  static CosmosShaderAssets? _cachedAssets;

  static Future<CosmosShaderAssets> load() async {
    final CosmosShaderAssets? existing = _cachedAssets;
    if (existing != null) {
      return existing;
    }
    final CosmosShaderAssets loaded = await _loadInternal();
    _cachedAssets = loaded;
    return loaded;
  }

  static Future<CosmosShaderAssets> _loadInternal() async {
    ui.FragmentProgram? bgProgram;
    ui.FragmentShader? bgShader;
    try {
      bgProgram = await ui.FragmentProgram.fromAsset('shaders/deep_space.frag');
      bgShader = bgProgram.fragmentShader();
    } catch (_) {
      bgProgram = null;
      bgShader = null;
    }

    ui.FragmentProgram? pulseProgram;
    ui.FragmentShader? pulseShader;
    try {
      pulseProgram =
          await ui.FragmentProgram.fromAsset('shaders/synapse_pulse.frag');
      pulseShader = pulseProgram.fragmentShader();
    } catch (_) {
      pulseProgram = null;
      pulseShader = null;
    }

    ui.Image atlas;
    try {
      final ui.FragmentProgram atlasProgram =
          await ui.FragmentProgram.fromAsset('shaders/star_atlas.frag');
      final ui.FragmentShader shader = atlasProgram.fragmentShader()
        ..setFloat(0, atlasSize.toDouble())
        ..setFloat(1, atlasSize.toDouble());

      final ui.PictureRecorder recorder = ui.PictureRecorder();
      final ui.Canvas canvas = ui.Canvas(recorder);
      canvas.drawRect(
        ui.Rect.fromLTWH(0, 0, atlasSize.toDouble(), atlasSize.toDouble()),
        ui.Paint()..shader = shader,
      );
      final ui.Picture picture = recorder.endRecording();
      atlas = await picture.toImage(atlasSize, atlasSize);
      picture.dispose();
    } catch (_) {
      atlas = await _bakeFallback3dSphereRingAtlas();
    }

    return CosmosShaderAssets(
      starAtlas: atlas,
      deepSpaceProgram: bgProgram,
      synapsePulseProgram: pulseProgram,
      deepSpaceShader: bgShader,
      synapsePulseShader: pulseShader,
    );
  }

  static Future<ui.Image> _bakeFallback3dSphereRingAtlas() async {
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final ui.Canvas canvas = ui.Canvas(recorder);

    const double half = tileSize * 0.5;
    const double sphereR = half * 0.34;
    const double ringR = half * 0.70;

    for (int id = 0; id < totalTiles; id++) {
      final int tx = id % gridCount;
      final int ty = id ~/ gridCount;
      final double cx = tx * tileSize + half;
      final double cy = ty * tileSize + half;
      final double nz = (id / 63.0) * 2.0 - 1.0;

      final ui.Path backPath = ui.Path();
      for (int k = 0; k <= 20; k++) {
        final double th = math.pi + (k / 20.0) * math.pi;
        final double px = cx + ringR * math.cos(th);
        final double py = cy - nz * ringR * math.sin(th);
        if (k == 0) {
          backPath.moveTo(px, py);
        } else {
          backPath.lineTo(px, py);
        }
      }
      canvas.drawPath(
        backPath,
        ui.Paint()
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = 2.6
          ..color = const ui.Color(0x99FFFFFF),
      );

      canvas.drawCircle(
        ui.Offset(cx, cy),
        sphereR,
        ui.Paint()..blendMode = ui.BlendMode.clear,
      );
      canvas.drawCircle(
        ui.Offset(cx, cy),
        sphereR,
        ui.Paint()
          ..shader = ui.Gradient.radial(
            ui.Offset(cx, cy),
            sphereR,
            const <ui.Color>[
              ui.Color(0xF0FFFFFF),
              ui.Color(0xC8FFFFFF),
              ui.Color(0xFFFFFFFF),
            ],
            const <double>[0.0, 0.78, 1.0],
          ),
      );

      final ui.Path frontPath = ui.Path();
      for (int k = 0; k <= 20; k++) {
        final double th = (k / 20.0) * math.pi;
        final double px = cx + ringR * math.cos(th);
        final double py = cy - nz * ringR * math.sin(th);
        if (k == 0) {
          frontPath.moveTo(px, py);
        } else {
          frontPath.lineTo(px, py);
        }
      }
      canvas.drawPath(
        frontPath,
        ui.Paint()
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = 3.0
          ..color = const ui.Color(0xFFFFFFFF),
      );
    }

    final ui.Picture picture = recorder.endRecording();
    final ui.Image img = await picture.toImage(atlasSize, atlasSize);
    picture.dispose();
    return img;
  }
}
