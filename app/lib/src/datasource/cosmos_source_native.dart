import 'dart:ffi' as ffi;
import 'dart:typed_data';

import '../rust/api/cosmos_api.dart' as rust_api;
import '../rust/frb_generated.dart';
import 'cosmos_models.dart';

class NativeFfiCosmosDataSource implements CosmosDataSource {
  static bool _frbInitialized = false;

  CosmosFrameView? _cachedFrame;
  int _cachedGeneration = -1;
  int? _focusedStarId;

  int _cachedStarPtr = 0;
  int _cachedStarLen = 0;
  Float32List _starView = Float32List(0);

  int _cachedEdgePtr = 0;
  int _cachedEdgeLen = 0;
  Float32List _edgeView = Float32List(0);

  int _cachedPulsePtr = 0;
  int _cachedPulseLen = 0;
  Float32List _pulseView = Float32List(0);

  List<ConstellationItem> _constellations = const <ConstellationItem>[];
  List<StarLabelItem> _starLabels = const <StarLabelItem>[];
  final Map<int, StarDocumentModel> _docCache = <int, StarDocumentModel>{};

  InMemoryFallbackStore? _fallbackStore;

  @override
  Future<CosmosFrameView> initialize() async {
    try {
      if (!_frbInitialized) {
        await RustLib.init();
        _frbInitialized = true;
      }
      final rust_api.TelemetryDto telemetry = rust_api.initCosmos();
      _cachedFrame = _syncNativeViews(telemetry, forceMetadata: true);
      return _cachedFrame!;
    } catch (_) {
      _fallbackStore = InMemoryFallbackStore();
      _cachedFrame = _fallbackStore!.buildFrame();
      return _cachedFrame!;
    }
  }

  Float32List _bindFloatView(
    rust_api.FlatBufferDescriptor desc, {
    required int prevPtr,
    required int prevLen,
    required Float32List prevView,
    required void Function(int ptr, int len, Float32List view) save,
  }) {
    final int len = desc.floatLen.toInt();
    if (len <= 0) {
      final Float32List empty = Float32List(0);
      save(0, 0, empty);
      return empty;
    }
    final int ptr = desc.ptrAddr.toInt();
    if (ptr == prevPtr && len == prevLen && prevView.length == len) {
      return prevView;
    }
    final Float32List next =
        ffi.Pointer<ffi.Float>.fromAddress(ptr).asTypedList(len);
    save(ptr, len, next);
    return next;
  }

  CosmosFrameView _syncNativeViews(
    rust_api.TelemetryDto telemetry, {
    bool forceMetadata = false,
  }) {
    final int gen = telemetry.generation.toInt();
    final bool topologyChanged = forceMetadata || gen != _cachedGeneration;

    if (topologyChanged) {
      _cachedGeneration = gen;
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

      _starLabels = rust_api
          .getStarLabels()
          .map(
            (rust_api.StarLabelDto s) => StarLabelItem(
              id: s.id,
              title: s.title,
              isDocument: s.isDocument,
              clusterId: s.clusterId,
              colorRgb: s.colorRgb,
            ),
          )
          .toList(growable: false);
    }

    final Float32List stars = _bindFloatView(
      rust_api.getStarBufferDescriptor(),
      prevPtr: _cachedStarPtr,
      prevLen: _cachedStarLen,
      prevView: _starView,
      save: (int ptr, int len, Float32List v) {
        _cachedStarPtr = ptr;
        _cachedStarLen = len;
        _starView = v;
      },
    );

    final Float32List edges = _bindFloatView(
      rust_api.getEdgeBufferDescriptor(),
      prevPtr: _cachedEdgePtr,
      prevLen: _cachedEdgeLen,
      prevView: _edgeView,
      save: (int ptr, int len, Float32List v) {
        _cachedEdgePtr = ptr;
        _cachedEdgeLen = len;
        _edgeView = v;
      },
    );

    final Float32List pulseEdges = _bindFloatView(
      rust_api.getPulseEdgeBufferDescriptor(),
      prevPtr: _cachedPulsePtr,
      prevLen: _cachedPulseLen,
      prevView: _pulseView,
      save: (int ptr, int len, Float32List v) {
        _cachedPulsePtr = ptr;
        _cachedPulseLen = len;
        _pulseView = v;
      },
    );

    return CosmosFrameView(
      starBuffer: stars,
      edgeBuffer: edges,
      pulseEdgeBuffer: pulseEdges,
      starCount: telemetry.starCount,
      synapseCount: telemetry.synapseCount,
      generation: gen,
      lastTickMs: telemetry.lastTickMicros / 1000.0,
      lastQueryMs: telemetry.lastQueryMicros / 1000.0,
      constellations: _constellations,
      starLabels: _starLabels,
      focusedStarId: _focusedStarId,
      physicsActive: telemetry.physicsActive,
      searchActive: telemetry.searchActive,
      isZeroCopyNative: true,
    );
  }

  static StarDocumentModel _mapRustDoc(rust_api.StarDocumentDto d) {
    return StarDocumentModel(
      id: d.id,
      title: d.title,
      body: d.body,
      charCount: d.charCount,
      isDocument: d.isDocument,
      clusterId: d.clusterId,
      constellationName: d.constellationName,
      posX: d.posX,
      posY: d.posY,
      radius: d.radius,
      energy: d.energy,
      colorRgb: d.colorRgb,
      tags: d.tags,
      links: d.links,
      connectedStars: d.connectedStars
          .map(
            (rust_api.ConnectedStarDto c) => ConnectedStarItem(
              starId: c.starId,
              title: c.title,
              constellationName: c.constellationName,
              synapseKind: c.synapseKind,
              weight: c.weight,
            ),
          )
          .toList(growable: false),
      createdEpochMs: d.createdEpochMs,
      updatedEpochMs: d.updatedEpochMs,
    );
  }

  @override
  CosmosFrameView stepTick(double phase) {
    if (_fallbackStore != null) {
      return _cachedFrame ?? _fallbackStore!.buildFrame();
    }
    final rust_api.TelemetryDto telemetry =
        rust_api.stepCosmosTick(phase: phase);
    _cachedFrame = _syncNativeViews(telemetry);
    return _cachedFrame!;
  }

  @override
  Future<CosmosFrameView> syncRemoteIfActive() async =>
      _cachedFrame ?? await initialize();

  @override
  StarDocumentModel? peekCachedStar(int starId) {
    if (_fallbackStore != null) {
      return _fallbackStore!.peek(starId);
    }
    return _docCache[starId];
  }

  @override
  Future<(CosmosFrameView, StarDocumentModel)> captureStar(
    String rawInput, {
    int? colorRgb,
  }) async {
    if (_fallbackStore != null) {
      final StarDocumentModel doc =
          _fallbackStore!.capture(rawInput, colorRgb: colorRgb);
      _cachedFrame = _fallbackStore!.buildFrame();
      return (_cachedFrame!, doc);
    }
    final rust_api.StarDocumentDto dto = rust_api.captureStar(
      rawInput: rawInput,
      colorRgb: colorRgb,
    );
    final StarDocumentModel doc = _mapRustDoc(dto);
    _docCache[doc.id] = doc;
    _focusedStarId = doc.id;
    final rust_api.TelemetryDto telemetry = rust_api.stepCosmosTick(phase: 0.0);
    _cachedFrame = _syncNativeViews(telemetry, forceMetadata: true);
    return (_cachedFrame!, doc);
  }

  @override
  Future<(CosmosFrameView, StarDocumentModel)> setStarColor(
    int starId,
    int? colorRgb,
  ) async {
    if (_fallbackStore != null) {
      final StarDocumentModel doc = _fallbackStore!.setColor(starId, colorRgb);
      _cachedFrame = _fallbackStore!.buildFrame();
      return (_cachedFrame!, doc);
    }
    final rust_api.StarDocumentDto dto = rust_api.setStarColor(
      starId: starId,
      colorRgb: colorRgb,
    );
    final StarDocumentModel doc = _mapRustDoc(dto);
    _docCache[doc.id] = doc;
    _focusedStarId = doc.id;
    final rust_api.TelemetryDto telemetry = rust_api.stepCosmosTick(phase: 0.0);
    _cachedFrame = _syncNativeViews(telemetry, forceMetadata: true);
    return (_cachedFrame!, doc);
  }

  @override
  Future<(CosmosFrameView, StarDocumentModel)> updateStar(
    int starId,
    String newRawBody,
  ) async {
    if (_fallbackStore != null) {
      final StarDocumentModel doc = _fallbackStore!.update(starId, newRawBody);
      _cachedFrame = _fallbackStore!.buildFrame();
      return (_cachedFrame!, doc);
    }
    final rust_api.StarDocumentDto dto =
        rust_api.updateStar(starId: starId, newRawBody: newRawBody);
    final StarDocumentModel doc = _mapRustDoc(dto);
    _docCache[doc.id] = doc;
    _focusedStarId = doc.id;
    final rust_api.TelemetryDto telemetry = rust_api.stepCosmosTick(phase: 0.0);
    _cachedFrame = _syncNativeViews(telemetry, forceMetadata: true);
    return (_cachedFrame!, doc);
  }

  @override
  Future<CosmosFrameView> deleteStar(int starId) async {
    if (_fallbackStore != null) {
      _fallbackStore!.delete(starId);
      _cachedFrame = _fallbackStore!.buildFrame();
      return _cachedFrame!;
    }
    _docCache.remove(starId);
    if (_focusedStarId == starId) {
      _focusedStarId = null;
    }
    final rust_api.TelemetryDto telemetry =
        rust_api.deleteStar(starId: starId);
    _cachedFrame = _syncNativeViews(telemetry, forceMetadata: true);
    return _cachedFrame!;
  }

  @override
  Future<void> dragStar(int starId, double worldX, double worldY) async {
    if (_fallbackStore != null) {
      _fallbackStore!.moveStar(starId, worldX, worldY);
      _cachedFrame = _fallbackStore!.buildFrame();
      return;
    }
    rust_api.dragStar(starId: starId, worldX: worldX, worldY: worldY);
  }

  @override
  Future<CosmosFrameView> endDragStar(int starId) async {
    if (_fallbackStore != null) {
      _cachedFrame = _fallbackStore!.buildFrame();
      return _cachedFrame!;
    }
    rust_api.endDragStar(starId: starId);
    final rust_api.TelemetryDto telemetry = rust_api.stepCosmosTick(phase: 0.0);
    _cachedFrame = _syncNativeViews(telemetry);
    return _cachedFrame!;
  }

  @override
  Future<(CosmosFrameView, List<SearchHitItem>)> applySearchQuery(
    String query,
  ) async {
    if (_fallbackStore != null) {
      final List<SearchHitItem> hits = _fallbackStore!.search(query);
      _cachedFrame = _fallbackStore!.buildFrame();
      return (_cachedFrame!, hits);
    }
    final List<rust_api.SearchHitDto> dtos =
        rust_api.applySearchQuery(query: query);
    final List<SearchHitItem> hits = dtos
        .map(
          (rust_api.SearchHitDto h) => SearchHitItem(
            starId: h.starId,
            title: h.title,
            constellationName: h.constellationName,
            posX: h.posX,
            posY: h.posY,
          ),
        )
        .toList(growable: false);
    final rust_api.TelemetryDto telemetry = rust_api.stepCosmosTick(phase: 0.0);
    _cachedFrame = _syncNativeViews(telemetry);
    return (_cachedFrame!, hits);
  }

  @override
  Future<(CosmosFrameView, StarDocumentModel?)> selectStar(int? starId) async {
    if (_fallbackStore != null) {
      final StarDocumentModel? doc = _fallbackStore!.select(starId);
      _cachedFrame = _fallbackStore!.buildFrame();
      return (_cachedFrame!, doc);
    }
    _focusedStarId = starId;
    final rust_api.StarDocumentDto? dto = rust_api.selectStar(starId: starId);
    final StarDocumentModel? doc = dto == null ? null : _mapRustDoc(dto);
    if (doc != null) {
      _docCache[doc.id] = doc;
    }
    final rust_api.TelemetryDto telemetry = rust_api.stepCosmosTick(phase: 0.0);
    _cachedFrame = _syncNativeViews(telemetry, forceMetadata: false);
    return (_cachedFrame!, doc);
  }

  @override
  Future<CosmosFrameView> seedBenchmarkStars(int count) async {
    if (_fallbackStore != null) {
      _fallbackStore = InMemoryFallbackStore(initialCount: count);
      _cachedFrame = _fallbackStore!.buildFrame();
      return _cachedFrame!;
    }
    _docCache.clear();
    _focusedStarId = null;
    final rust_api.TelemetryDto telemetry =
        rust_api.seedBenchmarkStars(count: count);
    _cachedFrame = _syncNativeViews(telemetry, forceMetadata: true);
    return _cachedFrame!;
  }
}

CosmosDataSource createPlatformCosmosDataSource() =>
    NativeFfiCosmosDataSource();
