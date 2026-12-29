import 'dart:ui' as ui;

class CosmosShaderAssets {
  final ui.Image starAtlas;
  final ui.FragmentProgram? deepSpaceProgram;

  const CosmosShaderAssets({
    required this.starAtlas,
    required this.deepSpaceProgram,
  });

  static const int atlasSize = 256;
  static const double tileSize = 128.0;

  static Future<CosmosShaderAssets> load() async {
    ui.FragmentProgram? bgProgram;
    try {
      bgProgram = await ui.FragmentProgram.fromAsset('shaders/deep_space.frag');
    } catch (_) {
      bgProgram = null;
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
        const ui.Rect.fromLTWH(0, 0, 256, 256),
        ui.Paint()..shader = shader,
      );
      final ui.Picture picture = recorder.endRecording();
      atlas = await picture.toImage(atlasSize, atlasSize);
      picture.dispose();
    } catch (_) {
      atlas = await _bakeFallbackAtlas();
    }

    return CosmosShaderAssets(
      starAtlas: atlas,
      deepSpaceProgram: bgProgram,
    );
  }

  static Future<ui.Image> _bakeFallbackAtlas() async {
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final ui.Canvas canvas = ui.Canvas(recorder);

    for (int ty = 0; ty < 2; ty++) {
      for (int tx = 0; tx < 2; tx++) {
        final ui.Offset center = ui.Offset(
          tx * tileSize + tileSize * 0.5,
          ty * tileSize + tileSize * 0.5,
        );
        final ui.Paint glowPaint = ui.Paint()
          ..shader = ui.Gradient.radial(
            center,
            tileSize * 0.46,
            const <ui.Color>[
              ui.Color(0xFFFFFFFF),
              ui.Color(0x66FFFFFF),
              ui.Color(0x00FFFFFF),
            ],
            const <double>[0.0, 0.25, 1.0],
          );
        canvas.drawCircle(center, tileSize * 0.46, glowPaint);

        if (tx == 1 && ty == 0) {
          // Document star subtle orbital halo ring
          canvas.drawCircle(
            center,
            tileSize * 0.24,
            ui.Paint()
              ..style = ui.PaintingStyle.stroke
              ..strokeWidth = 2.0
              ..color = const ui.Color(0x66FFFFFF),
          );
        }
      }
    }

    final ui.Picture picture = recorder.endRecording();
    final ui.Image img = await picture.toImage(atlasSize, atlasSize);
    picture.dispose();
    return img;
  }
}
