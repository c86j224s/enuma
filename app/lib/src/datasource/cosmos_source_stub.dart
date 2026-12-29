import 'dart:math' as math;

import 'cosmos_models.dart';

class _StubCosmosDataSource implements CosmosDataSource {
  CosmosFrameView? _frame;

  @override
  Future<CosmosFrameView> initialize({int starCount = 10000}) async {
    _frame = buildFallbackFlatCosmos(starCount);
    return _frame!;
  }

  @override
  CosmosFrameView stepTick(double phase) {
    final CosmosFrameView current = _frame ?? buildFallbackFlatCosmos(10000);
    for (int i = 0; i < current.starCount; i += 16) {
      final int idx = i * kStarStride + 4;
      final double delta = math.sin(i * 0.13 + phase) * 0.015;
      current.starBuffer[idx] = (current.starBuffer[idx] + delta).clamp(0.2, 1.35);
    }
    return current;
  }
}

CosmosDataSource createPlatformCosmosDataSource() => _StubCosmosDataSource();
