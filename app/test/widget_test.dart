import 'package:enuma_app/main.dart';
import 'package:enuma_app/src/canvas/camera_2d.dart';
import 'package:enuma_app/src/datasource/cosmos_models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestCosmosSource implements CosmosDataSource {
  late CosmosFrameView _frame;

  @override
  Future<CosmosFrameView> initialize({int starCount = 10000}) async {
    _frame = buildFallbackFlatCosmos(starCount);
    return _frame;
  }

  @override
  CosmosFrameView stepTick(double phase) => _frame;
}

void main() {
  test('Flat buffer contract matches 5-float star stride and 4-float edge stride', () {
    final CosmosFrameView frame = buildFallbackFlatCosmos(10000);
    expect(frame.starCount, 10000);
    expect(frame.starBuffer.length, 10000 * kStarStride);
    expect(frame.edgeBuffer.length % kEdgeStride, 0);
    expect(frame.constellations.length, 12);
  });

  test('Camera2D focal-point zoom preserves world coordinate under cursor', () {
    final Camera2D camera = Camera2D(pan: const Offset(40, -25), zoom: 0.5);
    const Size viewport = Size(1280, 800);
    const Offset cursor = Offset(920, 260);

    final Offset beforeWorld = camera.screenToWorld(cursor, viewport);
    camera.zoomAt(
      focalScreenPoint: cursor,
      viewport: viewport,
      nextZoom: 2.25,
    );
    final Offset afterWorld = camera.screenToWorld(cursor, viewport);

    expect((beforeWorld.dx - afterWorld.dx).abs(), lessThan(1e-5));
    expect((beforeWorld.dy - afterWorld.dy).abs(), lessThan(1e-5));
  });

  testWidgets('CosmosViewportPage renders single CustomPaint and Telemetry HUD', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(EnumaApp(dataSourceOverride: _TestCosmosSource()));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(const ValueKey<String>('enuma-cosmos-canvas')), findsOneWidget);
    expect(find.textContaining('NODES 10,000'), findsOneWidget);
  });
}
