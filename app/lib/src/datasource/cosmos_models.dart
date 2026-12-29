import 'dart:math' as math;
import 'dart:typed_data';

/// Node buffer stride: `[x, y, radius, cluster_id, energy]` (5 floats).
const int kStarStride = 5;

/// Edge buffer stride: `[x1, y1, x2, y2]` (4 floats).
const int kEdgeStride = 4;

/// Binary wire header length in bytes (8-byte aligned).
const int kWireHeaderBytes = 32;

class ConstellationItem {
  final int id;
  final String name;
  final double centerX;
  final double centerY;
  final int starCount;

  const ConstellationItem({
    required this.id,
    required this.name,
    required this.centerX,
    required this.centerY,
    required this.starCount,
  });
}

class CosmosFrameView {
  final Float32List starBuffer;
  final Float32List edgeBuffer;
  final int starCount;
  final int synapseCount;
  final int generation;
  final double lastTickMs;
  final List<ConstellationItem> constellations;
  final bool isZeroCopyNative;

  const CosmosFrameView({
    required this.starBuffer,
    required this.edgeBuffer,
    required this.starCount,
    required this.synapseCount,
    required this.generation,
    required this.lastTickMs,
    required this.constellations,
    required this.isZeroCopyNative,
  });
}

abstract interface class CosmosDataSource {
  Future<CosmosFrameView> initialize({int starCount = 10000});
  CosmosFrameView stepTick(double phase);
}

/// Deterministic fallback flat-buffer generator used in headless widget tests
/// or standalone offline web previews when native FFI / HTTP server isn't mounted.
CosmosFrameView buildFallbackFlatCosmos(int starCount) {
  const List<String> names = <String>[
    '아키텍처',
    '그래픽스 · 셰이더',
    '러스트 · FFI',
    '일기 · 사유',
    '시스템 설계',
    '알고리즘',
    '제품 · UX',
    '독서 · 인사이트',
    '물리 시뮬레이션',
    '데이터베이스',
    '네트워크 · 테일넷',
    '아이디어 파편',
  ];

  final int count = math.max(1, starCount);
  final Float32List stars = Float32List(count * kStarStride);
  final List<double> cx = List<double>.filled(names.length, 0);
  final List<double> cy = List<double>.filled(names.length, 0);
  final List<int> counts = List<int>.filled(names.length, 0);

  for (int i = 0; i < names.length; i++) {
    final double arm = (i % 3).toDouble();
    final double rank = (i ~/ 3).toDouble();
    final double angle = arm * (math.pi * 2.0 / 3.0) + rank * 0.62;
    final double radial = 360.0 + rank * 440.0;
    cx[i] = math.cos(angle) * radial;
    cy[i] = math.sin(angle) * radial * 0.78;
  }

  int seed = 0x20261229;
  double nextUnit() {
    seed = (seed * 1664525 + 1013904223) & 0x7FFFFFFF;
    return seed / 0x7FFFFFFF;
  }

  final List<int> prevInCluster = List<int>.filled(names.length, -1);
  final List<double> edgeBuilder = <double>[];

  for (int i = 0; i < count; i++) {
    final int cluster = (i * 7) % names.length;
    counts[cluster]++;
    final double g1 = (nextUnit() + nextUnit() + nextUnit() - 1.5) * 210.0;
    final double g2 = (nextUnit() + nextUnit() + nextUnit() - 1.5) * 155.0;
    final double x = cx[cluster] + g1;
    final double y = cy[cluster] + g2;
    final double roll = nextUnit();
    final double radius = roll > 0.96
        ? 4.4 + nextUnit() * 1.4
        : (roll > 0.85 ? 2.8 + nextUnit() : 1.2 + nextUnit() * 1.1);
    final double energy = 0.36 + nextUnit() * 0.64;

    final int base = i * kStarStride;
    stars[base] = x;
    stars[base + 1] = y;
    stars[base + 2] = radius;
    stars[base + 3] = cluster.toDouble();
    stars[base + 4] = energy;

    final int prev = prevInCluster[cluster];
    if (prev >= 0) {
      final int pOff = prev * kStarStride;
      final double dx = stars[pOff] - x;
      final double dy = stars[pOff + 1] - y;
      if (dx * dx + dy * dy < 240.0 * 240.0) {
        edgeBuilder
          ..add(stars[pOff])
          ..add(stars[pOff + 1])
          ..add(x)
          ..add(y);
      }
    }
    prevInCluster[cluster] = i;
  }

  final Float32List edges = Float32List.fromList(edgeBuilder);
  final List<ConstellationItem> constellations = <ConstellationItem>[
    for (int i = 0; i < names.length; i++)
      ConstellationItem(
        id: i,
        name: names[i],
        centerX: cx[i],
        centerY: cy[i],
        starCount: counts[i],
      ),
  ];

  return CosmosFrameView(
    starBuffer: stars,
    edgeBuffer: edges,
    starCount: count,
    synapseCount: edges.length ~/ kEdgeStride,
    generation: 1,
    lastTickMs: 0.05,
    constellations: constellations,
    isZeroCopyNative: false,
  );
}
