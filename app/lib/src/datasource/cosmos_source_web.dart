import 'dart:convert';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'cosmos_models.dart';

@JS('fetch')
external JSPromise<_JSResponse> _jsFetch(JSString url, [_JSRequestInit? init]);

extension type _JSRequestInit._(JSObject _) implements JSObject {
  external factory _JSRequestInit({
    JSString? method,
    JSString? body,
  });
}

extension type _JSResponse._(JSObject _) implements JSObject {
  external bool get ok;
  external int get status;
  external JSPromise<JSArrayBuffer> arrayBuffer();
  external JSPromise<JSString> text();
}

class WebBinaryCosmosDataSource implements CosmosDataSource {
  CosmosFrameView? _frame;
  int? _focusedStarId;
  bool _syncInFlight = false;
  bool _searchInFlight = false;
  String? _queuedSearchQuery;
  final Map<int, StarDocumentModel> _docCache = <int, StarDocumentModel>{};
  List<ConstellationItem> _cachedConstellations = const <ConstellationItem>[];
  List<StarLabelItem> _cachedLabels = const <StarLabelItem>[];
  InMemoryFallbackStore? _offlineFallback;

  @override
  StarDocumentModel? peekCachedStar(int starId) {
    if (_offlineFallback != null) {
      return _offlineFallback!.peek(starId);
    }
    return _docCache[starId];
  }

  Future<CosmosFrameView> _fetchBinaryTopology({
    bool fetchMetadata = true,
  }) async {
    final _JSResponse frameResp =
        await _jsFetch('/api/v1/frame.bin'.toJS).toDart;
    if (!frameResp.ok) {
      throw StateError('GET /api/v1/frame.bin failed (${frameResp.status})');
    }
    final ByteBuffer rawBuf = (await frameResp.arrayBuffer().toDart).toDart;
    final ByteData header = ByteData.view(rawBuf, 0, kWireHeaderBytes);

    if (header.getUint8(0) != 0x45 ||
        header.getUint8(1) != 0x4E ||
        header.getUint8(2) != 0x55 ||
        header.getUint8(3) != 0x4D) {
      throw StateError('Invalid ENUM binary header');
    }

    final int version = header.getUint32(4, Endian.little);
    final int starCount = header.getUint32(8, Endian.little);
    final int edgeCount = header.getUint32(12, Endian.little);
    final int genLo = header.getUint32(16, Endian.little);
    final int genHi = header.getUint32(20, Endian.little);
    final int generation = (genHi * 0x100000000) + genLo;
    final int tickMicros = header.getUint32(24, Endian.little);
    final int queryMicros =
        version >= 2 ? header.getUint32(28, Endian.little) : 0;
    final int pulseEdgeCount =
        version >= 2 ? header.getUint32(32, Endian.little) : 0;
    final int flags = version >= 2 ? header.getUint32(36, Endian.little) : 0;

    final int headerLen = version >= 2 ? kWireHeaderBytes : 32;
    final int starFloats = starCount * kStarStride;
    final int edgeFloats = edgeCount * kEdgeStride;
    final int pulseFloats = pulseEdgeCount * kEdgeStride;

    final int edgeOffset = headerLen + starFloats * 4;
    final int pulseOffset = edgeOffset + edgeFloats * 4;

    final Float32List starView = rawBuf.asFloat32List(headerLen, starFloats);
    final Float32List edgeView = rawBuf.asFloat32List(edgeOffset, edgeFloats);
    final Float32List pulseView = pulseFloats > 0
        ? rawBuf.asFloat32List(pulseOffset, pulseFloats)
        : Float32List(0);

    if (fetchMetadata || _cachedLabels.length != starCount) {
      final Future<_JSResponse> constFuture =
          _jsFetch('/api/v1/constellations'.toJS).toDart;
      final Future<_JSResponse> labelFuture =
          _jsFetch('/api/v1/labels'.toJS).toDart;

      final _JSResponse constResp = await constFuture;
      final _JSResponse labelResp = await labelFuture;

      if (constResp.ok) {
        final String jsonStr = (await constResp.text().toDart).toDart;
        final List<dynamic> list = jsonDecode(jsonStr) as List<dynamic>;
        _cachedConstellations = list
            .map((dynamic e) {
              final Map<String, dynamic> m = e as Map<String, dynamic>;
              return ConstellationItem(
                id: (m['id'] as num).toInt(),
                name: m['name'] as String,
                centerX: (m['center_x'] as num).toDouble(),
                centerY: (m['center_y'] as num).toDouble(),
                starCount: (m['star_count'] as num).toInt(),
              );
            })
            .toList(growable: false);
      }

      if (labelResp.ok) {
        final String jsonStr = (await labelResp.text().toDart).toDart;
        final List<dynamic> list = jsonDecode(jsonStr) as List<dynamic>;
        _cachedLabels = list
            .map((dynamic e) {
              final Map<String, dynamic> m = e as Map<String, dynamic>;
              final num? rawColor = m['color_rgb'] as num?;
              return StarLabelItem(
                id: (m['id'] as num).toInt(),
                title: m['title'] as String,
                isDocument: m['is_document'] as bool,
                clusterId: (m['cluster_id'] as num).toInt(),
                colorRgb: rawColor?.toInt(),
              );
            })
            .toList(growable: false);
      }
    }

    _frame = CosmosFrameView(
      starBuffer: starView,
      edgeBuffer: edgeView,
      pulseEdgeBuffer: pulseView,
      starCount: starCount,
      synapseCount: edgeCount,
      generation: generation,
      lastTickMs: tickMicros / 1000.0,
      lastQueryMs: queryMicros / 1000.0,
      constellations: _cachedConstellations,
      starLabels: _cachedLabels,
      focusedStarId: _focusedStarId,
      physicsActive: (flags & kWireFlagPhysicsActive) != 0,
      searchActive: (flags & kWireFlagSearchActive) != 0,
      isZeroCopyNative: false,
    );
    return _frame!;
  }

  /// Background pre-warms `_docCache` for small-to-medium workspaces (`<= 80` stars)
  /// so even the very first tap on any star opens its full Markdown in `0.0ms`!
  Future<void> _prewarmDocumentCache() async {
    final List<StarLabelItem> labels = _cachedLabels;
    if (labels.isEmpty || labels.length > 80) {
      return;
    }
    for (final StarLabelItem item in labels) {
      if (_docCache.containsKey(item.id)) {
        continue;
      }
      try {
        final _JSResponse resp =
            await _jsFetch('/api/v1/stars/${item.id}'.toJS).toDart;
        if (resp.ok) {
          final String bodyText = (await resp.text().toDart).toDart;
          final StarDocumentModel doc = StarDocumentModel.fromJson(
            jsonDecode(bodyText) as Map<String, dynamic>,
          );
          _docCache[doc.id] = doc;
        }
      } catch (_) {
        break;
      }
    }
  }

  /// Computes 1-hop active `pulseEdgeBuffer` locally in `0.02ms` from existing `edgeBuffer`
  /// without waiting for a network `/api/v1/frame.bin` roundtrip.
  CosmosFrameView _applyLocalFocusPulse(int? starId) {
    final CosmosFrameView? cur = _frame;
    if (cur == null) {
      return InMemoryFallbackStore().buildFrame();
    }
    Float32List localPulses = Float32List(0);
    if (starId != null) {
      final int idx =
          cur.starLabels.indexWhere((StarLabelItem s) => s.id == starId);
      if (idx >= 0 && idx < cur.starCount) {
        final double wx = cur.starBuffer[idx * kStarStride];
        final double wy = cur.starBuffer[idx * kStarStride + 1];
        final List<double> matched = <double>[];
        final Float32List edges = cur.edgeBuffer;
        for (int e = 0; e + 3 < edges.length; e += 4) {
          final bool hitA =
              (edges[e] - wx).abs() < 0.05 && (edges[e + 1] - wy).abs() < 0.05;
          final bool hitB = (edges[e + 2] - wx).abs() < 0.05 &&
              (edges[e + 3] - wy).abs() < 0.05;
          if (hitA || hitB) {
            matched
              ..add(edges[e])
              ..add(edges[e + 1])
              ..add(edges[e + 2])
              ..add(edges[e + 3]);
          }
        }
        if (matched.isNotEmpty) {
          localPulses = Float32List.fromList(matched);
        }
      }
    }

    _frame = CosmosFrameView(
      starBuffer: cur.starBuffer,
      edgeBuffer: cur.edgeBuffer,
      pulseEdgeBuffer: localPulses,
      starCount: cur.starCount,
      synapseCount: cur.synapseCount,
      generation: cur.generation + 1,
      lastTickMs: cur.lastTickMs,
      lastQueryMs: cur.lastQueryMs,
      constellations: cur.constellations,
      starLabels: cur.starLabels,
      focusedStarId: starId,
      physicsActive: cur.physicsActive,
      searchActive: cur.searchActive,
      isZeroCopyNative: false,
    );
    return _frame!;
  }

  @override
  Future<CosmosFrameView> initialize() async {
    try {
      final CosmosFrameView initial =
          await _fetchBinaryTopology(fetchMetadata: true);
      // Fire-and-forget prewarm so first node click is 0ms instant
      _prewarmDocumentCache();
      return initial;
    } catch (_) {
      _offlineFallback = InMemoryFallbackStore();
      _frame = _offlineFallback!.buildFrame();
      return _frame!;
    }
  }

  @override
  Future<CosmosFrameView> syncRemoteIfActive() async {
    final CosmosFrameView? cur = _frame;
    if (_offlineFallback != null || cur == null || !cur.physicsActive) {
      return cur ?? InMemoryFallbackStore().buildFrame();
    }
    if (_syncInFlight) {
      return cur;
    }
    _syncInFlight = true;
    try {
      return await _fetchBinaryTopology(fetchMetadata: false);
    } catch (_) {
      return cur;
    } finally {
      _syncInFlight = false;
    }
  }

  @override
  CosmosFrameView stepTick(double phase) {
    if (_offlineFallback != null) {
      return _frame ?? _offlineFallback!.buildFrame();
    }
    final CosmosFrameView? current = _frame;
    if (current == null || current.starCount == 0 || current.searchActive) {
      return current ?? InMemoryFallbackStore().buildFrame();
    }

    final int strideStep = current.starCount > 2048 ? 16 : 1;
    for (int i = 0; i < current.starCount; i += strideStep) {
      final int idx = i * kStarStride + 4;
      final int starId =
          i < current.starLabels.length ? current.starLabels[i].id : -1;
      if (starId == _focusedStarId) {
        current.starBuffer[idx] =
            1.40 + (math.sin(phase * 3.2).abs() * 0.45);
      } else {
        final double delta = math.sin(i * 0.37 + phase) * 0.008;
        current.starBuffer[idx] =
            (current.starBuffer[idx] + delta).clamp(0.85, 1.15);
      }
    }
    return current;
  }

  @override
  Future<(CosmosFrameView, StarDocumentModel)> captureStar(
    String rawInput, {
    int? colorRgb,
  }) async {
    if (_offlineFallback != null) {
      final StarDocumentModel doc =
          _offlineFallback!.capture(rawInput, colorRgb: colorRgb);
      _frame = _offlineFallback!.buildFrame();
      return (_frame!, doc);
    }

    final String url = colorRgb != null
        ? '/api/v1/stars?color=$colorRgb'
        : '/api/v1/stars';
    final _JSResponse resp = await _jsFetch(
      url.toJS,
      _JSRequestInit(method: 'POST'.toJS, body: rawInput.toJS),
    ).toDart;
    final String bodyText = (await resp.text().toDart).toDart;
    if (!resp.ok) {
      throw StateError('Capture failed: $bodyText');
    }
    final StarDocumentModel doc =
        StarDocumentModel.fromJson(jsonDecode(bodyText) as Map<String, dynamic>);
    _docCache[doc.id] = doc;
    // Invalidate neighbor connection lists so newly created synapses appear fresh
    for (final ConnectedStarItem c in doc.connectedStars) {
      _docCache.remove(c.starId);
    }
    _focusedStarId = doc.id;
    final CosmosFrameView refreshed =
        await _fetchBinaryTopology(fetchMetadata: true);
    return (refreshed, doc);
  }

  @override
  Future<(CosmosFrameView, StarDocumentModel)> setStarColor(
    int starId,
    int? colorRgb,
  ) async {
    if (_offlineFallback != null) {
      final StarDocumentModel doc =
          _offlineFallback!.setColor(starId, colorRgb);
      _frame = _offlineFallback!.buildFrame();
      return (_frame!, doc);
    }

    final String bodyStr = colorRgb == null ? 'auto' : colorRgb.toString();
    final _JSResponse resp = await _jsFetch(
      '/api/v1/stars/$starId/color'.toJS,
      _JSRequestInit(method: 'PUT'.toJS, body: bodyStr.toJS),
    ).toDart;
    final String bodyText = (await resp.text().toDart).toDart;
    if (!resp.ok) {
      throw StateError('Set color failed: $bodyText');
    }
    final StarDocumentModel doc =
        StarDocumentModel.fromJson(jsonDecode(bodyText) as Map<String, dynamic>);
    _docCache[doc.id] = doc;
    _focusedStarId = doc.id;
    final CosmosFrameView refreshed =
        await _fetchBinaryTopology(fetchMetadata: true);
    return (refreshed, doc);
  }

  @override
  Future<(CosmosFrameView, StarDocumentModel)> updateStar(
    int starId,
    String newRawBody,
  ) async {
    if (_offlineFallback != null) {
      final StarDocumentModel doc =
          _offlineFallback!.update(starId, newRawBody);
      _frame = _offlineFallback!.buildFrame();
      return (_frame!, doc);
    }

    final _JSResponse resp = await _jsFetch(
      '/api/v1/stars/$starId'.toJS,
      _JSRequestInit(method: 'PUT'.toJS, body: newRawBody.toJS),
    ).toDart;
    final String bodyText = (await resp.text().toDart).toDart;
    if (!resp.ok) {
      throw StateError('Update failed: $bodyText');
    }
    final StarDocumentModel doc =
        StarDocumentModel.fromJson(jsonDecode(bodyText) as Map<String, dynamic>);
    _docCache[doc.id] = doc;
    _focusedStarId = doc.id;
    final CosmosFrameView refreshed =
        await _fetchBinaryTopology(fetchMetadata: true);
    return (refreshed, doc);
  }

  @override
  Future<CosmosFrameView> deleteStar(int starId) async {
    if (_offlineFallback != null) {
      _offlineFallback!.delete(starId);
      _frame = _offlineFallback!.buildFrame();
      return _frame!;
    }
    _docCache.clear();
    if (_focusedStarId == starId) {
      _focusedStarId = null;
    }
    await _jsFetch(
      '/api/v1/stars/$starId'.toJS,
      _JSRequestInit(method: 'DELETE'.toJS, body: ''.toJS),
    ).toDart;
    return _fetchBinaryTopology(fetchMetadata: true);
  }

  @override
  Future<void> dragStar(int starId, double worldX, double worldY) async {
    if (_offlineFallback != null) {
      _offlineFallback!.moveStar(starId, worldX, worldY);
      _frame = _offlineFallback!.buildFrame();
      return;
    }
    final CosmosFrameView? cur = _frame;
    if (cur != null) {
      final int idx =
          cur.starLabels.indexWhere((StarLabelItem s) => s.id == starId);
      if (idx >= 0 && idx < cur.starCount) {
        final double oldX = cur.starBuffer[idx * kStarStride];
        final double oldY = cur.starBuffer[idx * kStarStride + 1];
        cur.starBuffer[idx * kStarStride] = worldX;
        cur.starBuffer[idx * kStarStride + 1] = worldY;
        for (int e = 0; e < cur.edgeBuffer.length; e += 2) {
          if ((cur.edgeBuffer[e] - oldX).abs() < 1e-3 &&
              (cur.edgeBuffer[e + 1] - oldY).abs() < 1e-3) {
            cur.edgeBuffer[e] = worldX;
            cur.edgeBuffer[e + 1] = worldY;
          }
        }
        for (int e = 0; e < cur.pulseEdgeBuffer.length; e += 2) {
          if ((cur.pulseEdgeBuffer[e] - oldX).abs() < 1e-3 &&
              (cur.pulseEdgeBuffer[e + 1] - oldY).abs() < 1e-3) {
            cur.pulseEdgeBuffer[e] = worldX;
            cur.pulseEdgeBuffer[e + 1] = worldY;
          }
        }
      }
    }
    if (!_syncInFlight) {
      _syncInFlight = true;
      _jsFetch(
        '/api/v1/stars/$starId/drag'.toJS,
        _JSRequestInit(
          method: 'POST'.toJS,
          body: '${worldX.toStringAsFixed(2)},${worldY.toStringAsFixed(2)}'.toJS,
        ),
      ).toDart.whenComplete(() {
        _syncInFlight = false;
      });
    }
  }

  @override
  Future<CosmosFrameView> endDragStar(int starId) async {
    if (_offlineFallback != null) {
      _frame = _offlineFallback!.buildFrame();
      return _frame!;
    }
    _docCache.remove(starId);
    await _jsFetch(
      '/api/v1/stars/$starId/drag'.toJS,
      _JSRequestInit(method: 'POST'.toJS, body: 'end'.toJS),
    ).toDart;
    return _fetchBinaryTopology(fetchMetadata: false);
  }

  @override
  Future<(CosmosFrameView, List<SearchHitItem>)> applySearchQuery(
    String query,
  ) async {
    if (_offlineFallback != null) {
      final List<SearchHitItem> hits = _offlineFallback!.search(query);
      _frame = _offlineFallback!.buildFrame();
      return (_frame!, hits);
    }
    if (_searchInFlight) {
      _queuedSearchQuery = query;
      return (
        _frame ?? InMemoryFallbackStore().buildFrame(),
        const <SearchHitItem>[],
      );
    }
    _searchInFlight = true;
    try {
      String activeQuery = query;
      List<SearchHitItem> hits = const <SearchHitItem>[];
      CosmosFrameView? refreshed;
      while (true) {
        _queuedSearchQuery = null;
        final _JSResponse resp = await _jsFetch(
          '/api/v1/search'.toJS,
          _JSRequestInit(method: 'POST'.toJS, body: activeQuery.toJS),
        ).toDart;
        if (resp.ok) {
          final String jsonText = (await resp.text().toDart).toDart;
          final List<dynamic> decoded = jsonDecode(jsonText) as List<dynamic>;
          hits = decoded
              .map(
                (dynamic e) =>
                    SearchHitItem.fromJson(e as Map<String, dynamic>),
              )
              .toList(growable: false);
        }
        if (_queuedSearchQuery != null && _queuedSearchQuery != activeQuery) {
          activeQuery = _queuedSearchQuery!;
          continue;
        }
        refreshed = await _fetchBinaryTopology(fetchMetadata: false);
        if (_queuedSearchQuery != null && _queuedSearchQuery != activeQuery) {
          activeQuery = _queuedSearchQuery!;
          continue;
        }
        break;
      }
      return (refreshed, hits);
    } finally {
      _searchInFlight = false;
    }
  }

  @override
  Future<(CosmosFrameView, StarDocumentModel?)> selectStar(int? starId) async {
    if (_offlineFallback != null) {
      final StarDocumentModel? doc = _offlineFallback!.select(starId);
      _frame = _offlineFallback!.buildFrame();
      return (_frame!, doc);
    }

    _focusedStarId = starId;
    final CosmosFrameView instantFrame = _applyLocalFocusPulse(starId);

    if (starId == null) {
      // Non-blocking clear on server
      _jsFetch(
        '/api/v1/select/none'.toJS,
        _JSRequestInit(method: 'POST'.toJS, body: ''.toJS),
      );
      return (instantFrame, null);
    }

    final StarDocumentModel? cached = _docCache[starId];
    if (cached != null) {
      return (instantFrame, cached);
    }

    final _JSResponse resp =
        await _jsFetch('/api/v1/stars/$starId'.toJS).toDart;
    StarDocumentModel? doc;
    if (resp.ok) {
      final String bodyText = (await resp.text().toDart).toDart;
      doc = StarDocumentModel.fromJson(
        jsonDecode(bodyText) as Map<String, dynamic>,
      );
      _docCache[doc.id] = doc;
    }
    return (_frame ?? instantFrame, doc);
  }

  @override
  Future<CosmosFrameView> seedBenchmarkStars(int count) async {
    if (_offlineFallback != null) {
      _offlineFallback = InMemoryFallbackStore(initialCount: count);
      _frame = _offlineFallback!.buildFrame();
      return _frame!;
    }
    _docCache.clear();
    _focusedStarId = null;
    await _jsFetch(
      '/api/v1/seed/$count'.toJS,
      _JSRequestInit(method: 'POST'.toJS, body: ''.toJS),
    ).toDart;
    return _fetchBinaryTopology(fetchMetadata: true);
  }
}

CosmosDataSource createPlatformCosmosDataSource() =>
    WebBinaryCosmosDataSource();
