import 'dart:ffi' as ffi;
import 'dart:math' as math;
import 'dart:typed_data';

import '../rust/api/cosmos_api.dart' as rust_api;
import '../rust/frb_generated.dart';
import 'cosmos_models.dart';

/// Native Desktop/Mobile Zero-Copy FFI data source backed by `enuma_core` (`flutter_rust_bridge` v2).
class NativeFfiCosmosDataSource implements CosmosDataSource {
  static bool _frbInitialized = false;

  CosmosFrameView? _cachedFrame;
  int _cachedStarPtr = 0;
  int _cachedStarLen = 0;
  int _cachedEdgePtr = 0;
  int _cachedEdgeLen = 0;
  Float32List? _starView;
  Float32List? _edgeView;
  List<ConstellationItem> _constellations = const <ConstellationItem>[];
  bool _usingFallback = false;

  @override
  Future<CosmosFrameView> initialize({int starCount = 10000}) async {
    try {
      if (!_frbInitialized) {
        await RustLib.init();
        _frbInitialized = true;
      }
      final rust_api.TelemetryDto telemetry =
          rust_api.initCosmos(starCount: starCount);
      _constellations = rust_api
          .getConstellations()
          .map(
            (rust_api.ConstellationDto c) => ConstellationItem(
              id: c.id,
              name: c.name,
              centerX: c.centerX,
              centerY: c.centerY,
              starCount: c.starCount,
            ),
          )
          .toList(growable: false);

      _cachedFrame = _refreshZeroCopyViews(telemetry);
      return _cachedFrame!;
    } catch (_) {
      // Headless `flutter test` on host VM without bundled dylib falls back cleanly.
      _usingFallback = true;
      _cachedFrame = buildFallbackFlatCosmos(starCount);
      return _cachedFrame!;
    }
  }

  CosmosFrameView _refreshZeroCopyViews(rust_api.TelemetryDto telemetry) {
    final rust_api.FlatBufferDescriptor starDesc =
        rust_api.getStarBufferDescriptor();
    final rust_api.FlatBufferDescriptor edgeDesc =
        rust_api.getEdgeBufferDescriptor();

    final int starPtr = starDesc.ptrAddr.toInt();
    final int starLen = starDesc.floatLen.toInt();
    if (_starView == null ||
        starPtr != _cachedStarPtr ||
        starLen != _cachedStarLen) {
      _cachedStarPtr = starPtr;
      _cachedStarLen = starLen;
      _starView = ffi.Pointer<ffi.Float>.fromAddress(starPtr).asTypedList(starLen);
    }

    final int edgePtr = edgeDesc.ptrAddr.toInt();
    final int edgeLen = edgeDesc.floatLen.toInt();
    if (_edgeView == null ||
        edgePtr != _cachedEdgePtr ||
        edgeLen != _cachedEdgeLen) {
      _cachedEdgePtr = edgePtr;
      _cachedEdgeLen = edgeLen;
      _edgeView = ffi.Pointer<ffi.Float>.fromAddress(edgePtr).asTypedList(edgeLen);
    }

    return CosmosFrameView(
      starBuffer: _starView!,
      edgeBuffer: _edgeView!,
      starCount: telemetry.starCount,
      synapseCount: telemetry.synapseCount,
      generation: telemetry.generation.toInt(),
      lastTickMs: telemetry.lastTickMicros / 1000.0,
      constellations: _constellations,
      isZeroCopyNative: true,
    );
  }

  @override
  CosmosFrameView stepTick(double phase) {
    if (_usingFallback) {
      final CosmosFrameView fallback =
          _cachedFrame ?? buildFallbackFlatCosmos(10000);
      for (int i = 0; i < fallback.starCount; i += 16) {
        final int idx = i * kStarStride + 4;
        final double delta = math.sin(i * 0.13 + phase) * 0.015;
        fallback.starBuffer[idx] =
            (fallback.starBuffer[idx] + delta).clamp(0.2, 1.35);
      }
      return fallback;
    }

    final rust_api.TelemetryDto telemetry =
        rust_api.stepCosmosTick(phase: phase);
    _cachedFrame = _refreshZeroCopyViews(telemetry);
    return _cachedFrame!;
  }
}

CosmosDataSource createPlatformCosmosDataSource() =>
    NativeFfiCosmosDataSource();
