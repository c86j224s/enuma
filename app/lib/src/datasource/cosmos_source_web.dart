import 'dart:convert';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'cosmos_models.dart';

@JS('fetch')
external JSPromise<_JSResponse> _jsFetch(JSString url);

extension type _JSResponse._(JSObject _) implements JSObject {
  external bool get ok;
  external JSPromise<JSArrayBuffer> arrayBuffer();
  external JSPromise<JSString> text();
}

/// Tailnet Web data source that consumes `enuma-server`'s binary IEEE-754
/// flat buffer (`/api/v1/frame.bin`) directly into `Float32List` views (zero JSON coordinates).
class WebBinaryCosmosDataSource implements CosmosDataSource {
  CosmosFrameView? _frame;

  @override
  Future<CosmosFrameView> initialize({int starCount = 10000}) async {
    try {
      final _JSResponse frameResp =
          await _jsFetch('/api/v1/frame.bin'.toJS).toDart;
      if (!frameResp.ok) {
        throw StateError('frame.bin status not ok');
      }
      final ByteBuffer rawBuf = (await frameResp.arrayBuffer().toDart).toDart;
      final ByteData header = ByteData.view(rawBuf, 0, kWireHeaderBytes);

      // Verify "ENUM" magic header
      if (header.getUint8(0) != 0x45 ||
          header.getUint8(1) != 0x4E ||
          header.getUint8(2) != 0x55 ||
          header.getUint8(3) != 0x4D) {
        throw StateError('Invalid ENUM wire magic');
      }

      final int remoteStars = header.getUint32(8, Endian.little);
      final int remoteEdges = header.getUint32(12, Endian.little);
      final int generation = header.getUint64(16, Endian.little);
      final int tickMicros = header.getUint32(24, Endian.little);

      final int starFloatLen = remoteStars * kStarStride;
      final int edgeFloatLen = remoteEdges * kEdgeStride;
      final int edgeByteOffset = kWireHeaderBytes + starFloatLen * 4;

      final Float32List starView =
          rawBuf.asFloat32List(kWireHeaderBytes, starFloatLen);
      final Float32List edgeView =
          rawBuf.asFloat32List(edgeByteOffset, edgeFloatLen);

      List<ConstellationItem> constellations = const <ConstellationItem>[];
      final _JSResponse constResp =
          await _jsFetch('/api/v1/constellations'.toJS).toDart;
      if (constResp.ok) {
        final String jsonText = (await constResp.text().toDart).toDart;
        final List<dynamic> decoded = jsonDecode(jsonText) as List<dynamic>;
        constellations = decoded
            .map((dynamic item) {
              final Map<String, dynamic> map = item as Map<String, dynamic>;
              return ConstellationItem(
                id: (map['id'] as num).toInt(),
                name: map['name'] as String,
                centerX: (map['center_x'] as num).toDouble(),
                centerY: (map['center_y'] as num).toDouble(),
                starCount: (map['star_count'] as num).toInt(),
              );
            })
            .toList(growable: false);
      }

      _frame = CosmosFrameView(
        starBuffer: starView,
        edgeBuffer: edgeView,
        starCount: remoteStars,
        synapseCount: remoteEdges,
        generation: generation,
        lastTickMs: tickMicros / 1000.0,
        constellations: constellations,
        isZeroCopyNative: false,
      );
      return _frame!;
    } catch (_) {
      _frame = buildFallbackFlatCosmos(starCount);
      return _frame!;
    }
  }

  @override
  CosmosFrameView stepTick(double phase) {
    final CosmosFrameView current = _frame ?? buildFallbackFlatCosmos(10000);
    final Stopwatch sw = Stopwatch()..start();
    for (int i = 0; i < current.starCount; i += 16) {
      final int idx = i * kStarStride + 4;
      final double delta = math.sin(i * 0.13 + phase) * 0.015;
      current.starBuffer[idx] =
          (current.starBuffer[idx] + delta).clamp(0.2, 1.35);
    }
    sw.stop();
    _frame = CosmosFrameView(
      starBuffer: current.starBuffer,
      edgeBuffer: current.edgeBuffer,
      starCount: current.starCount,
      synapseCount: current.synapseCount,
      generation: current.generation + 1,
      lastTickMs: sw.elapsedMicroseconds / 1000.0,
      constellations: current.constellations,
      isZeroCopyNative: false,
    );
    return _frame!;
  }
}

CosmosDataSource createPlatformCosmosDataSource() =>
    WebBinaryCosmosDataSource();
