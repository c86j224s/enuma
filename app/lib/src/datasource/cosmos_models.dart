import 'dart:math' as math;
import 'dart:typed_data';

/// Node buffer stride: `[x, y, radius, color_or_cluster_slot, energy]` (5 floats).
const int kStarStride = 5;

/// Edge buffer stride: `[x1, y1, x2, y2]` (4 floats).
const int kEdgeStride = 4;

/// Binary wire v2 header length in bytes (40 bytes, 8-byte aligned).
const int kWireHeaderBytes = 40;

const int kWireFlagPhysicsActive = 1 << 0;
const int kWireFlagSearchActive = 1 << 1;

/// Uniform sphere radius for all nodes.
const double kUniformStarRadius = 3.2;

double encodeColorSlot(int clusterId, int? customRgb) {
  if (customRgb != null) {
    return -(((customRgb & 0x00FFFFFF) + 1).toDouble());
  }
  return clusterId.toDouble();
}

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

class StarLabelItem {
  final int id;
  final String title;
  final bool isDocument;
  final int clusterId;
  final int? colorRgb;

  const StarLabelItem({
    required this.id,
    required this.title,
    required this.isDocument,
    required this.clusterId,
    this.colorRgb,
  });
}

class SearchHitItem {
  final int starId;
  final String title;
  final String constellationName;
  final double posX;
  final double posY;

  const SearchHitItem({
    required this.starId,
    required this.title,
    required this.constellationName,
    required this.posX,
    required this.posY,
  });

  factory SearchHitItem.fromJson(Map<String, dynamic> map) {
    return SearchHitItem(
      starId: (map['star_id'] as num).toInt(),
      title: map['title'] as String,
      constellationName: map['constellation_name'] as String,
      posX: (map['pos_x'] as num).toDouble(),
      posY: (map['pos_y'] as num).toDouble(),
    );
  }
}

class VimiumHintOverlay {
  final String code;
  final int starId;
  final double worldX;
  final double worldY;

  const VimiumHintOverlay({
    required this.code,
    required this.starId,
    required this.worldX,
    required this.worldY,
  });
}

class ConnectedStarItem {
  final int starId;
  final String title;
  final String constellationName;
  final int synapseKind;
  final double weight;

  const ConnectedStarItem({
    required this.starId,
    required this.title,
    required this.constellationName,
    required this.synapseKind,
    required this.weight,
  });

  String get kindLabel {
    switch (synapseKind) {
      case 0:
        return 'LINK';
      case 1:
        return 'TAG';
      case 3:
        return 'AUTO';
      default:
        return 'CLUSTER';
    }
  }
}

class StarDocumentModel {
  final int id;
  final String title;
  final String body;
  final int charCount;
  final bool isDocument;
  final int clusterId;
  final String constellationName;
  final double posX;
  final double posY;
  final double radius;
  final double energy;
  final int? colorRgb;
  final List<String> tags;
  final List<String> links;
  final List<ConnectedStarItem> connectedStars;
  final int createdEpochMs;
  final int updatedEpochMs;

  const StarDocumentModel({
    required this.id,
    required this.title,
    required this.body,
    required this.charCount,
    required this.isDocument,
    required this.clusterId,
    required this.constellationName,
    required this.posX,
    required this.posY,
    required this.radius,
    required this.energy,
    this.colorRgb,
    required this.tags,
    required this.links,
    required this.connectedStars,
    required this.createdEpochMs,
    required this.updatedEpochMs,
  });

  factory StarDocumentModel.fromJson(Map<String, dynamic> map) {
    final List<dynamic> rawTags =
        (map['tags'] as List<dynamic>?) ?? const <dynamic>[];
    final List<dynamic> rawLinks =
        (map['links'] as List<dynamic>?) ?? const <dynamic>[];
    final List<dynamic> rawConn =
        (map['connected_stars'] as List<dynamic>?) ?? const <dynamic>[];
    final num? rawColor = map['color_rgb'] as num?;

    return StarDocumentModel(
      id: (map['id'] as num).toInt(),
      title: map['title'] as String,
      body: map['body'] as String,
      charCount: (map['char_count'] as num).toInt(),
      isDocument: map['is_document'] as bool,
      clusterId: (map['cluster_id'] as num).toInt(),
      constellationName: map['constellation_name'] as String,
      posX: (map['pos_x'] as num).toDouble(),
      posY: (map['pos_y'] as num).toDouble(),
      radius: (map['radius'] as num).toDouble(),
      energy: (map['energy'] as num).toDouble(),
      colorRgb: rawColor?.toInt(),
      tags: rawTags.map((dynamic e) => e.toString()).toList(growable: false),
      links: rawLinks.map((dynamic e) => e.toString()).toList(growable: false),
      connectedStars: rawConn
          .map((dynamic item) {
            final Map<String, dynamic> c = item as Map<String, dynamic>;
            return ConnectedStarItem(
              starId: (c['star_id'] as num).toInt(),
              title: c['title'] as String,
              constellationName: c['constellation_name'] as String,
              synapseKind: (c['synapse_kind'] as num).toInt(),
              weight: (c['weight'] as num).toDouble(),
            );
          })
          .toList(growable: false),
      createdEpochMs: (map['created_epoch_ms'] as num).toInt(),
      updatedEpochMs: (map['updated_epoch_ms'] as num).toInt(),
    );
  }
}

class CosmosFrameView {
  final Float32List starBuffer;
  final Float32List edgeBuffer;
  final Float32List pulseEdgeBuffer;
  final int starCount;
  final int synapseCount;
  final int generation;
  final double lastTickMs;
  final double lastQueryMs;
  final List<ConstellationItem> constellations;
  final List<StarLabelItem> starLabels;
  final int? focusedStarId;
  final bool physicsActive;
  final bool searchActive;
  final bool isZeroCopyNative;

  const CosmosFrameView({
    required this.starBuffer,
    required this.edgeBuffer,
    required this.pulseEdgeBuffer,
    required this.starCount,
    required this.synapseCount,
    required this.generation,
    required this.lastTickMs,
    required this.lastQueryMs,
    required this.constellations,
    required this.starLabels,
    this.focusedStarId,
    this.physicsActive = false,
    this.searchActive = false,
    required this.isZeroCopyNative,
  });
}

abstract interface class CosmosDataSource {
  Future<CosmosFrameView> initialize();
  CosmosFrameView stepTick(double phase);
  Future<CosmosFrameView> syncRemoteIfActive();
  StarDocumentModel? peekCachedStar(int starId);
  Future<(CosmosFrameView, StarDocumentModel)> captureStar(
    String rawInput, {
    int? colorRgb,
  });
  Future<(CosmosFrameView, StarDocumentModel)> setStarColor(
    int starId,
    int? colorRgb,
  );
  Future<(CosmosFrameView, StarDocumentModel)> updateStar(
    int starId,
    String newRawBody,
  );
  Future<CosmosFrameView> deleteStar(int starId);
  Future<void> dragStar(int starId, double worldX, double worldY);
  Future<CosmosFrameView> endDragStar(int starId);
  Future<(CosmosFrameView, List<SearchHitItem>)> applySearchQuery(String query);
  Future<(CosmosFrameView, StarDocumentModel?)> selectStar(int? starId);
  Future<CosmosFrameView> seedBenchmarkStars(int count);
}

/// In-memory fallback cosmos store used in headless `flutter test` environments.
class InMemoryFallbackStore {
  final List<StarDocumentModel> _docs = <StarDocumentModel>[];
  final List<ConstellationItem> _clusters = <ConstellationItem>[];
  final List<(int, int)> _edges = <(int, int)>[];
  Set<int> _searchMatches = <int>{};
  bool _searchActive = false;
  int? _focusedId;
  int _generation = 1;

  InMemoryFallbackStore({int initialCount = 12}) {
    if (initialCount >= 100) {
      _seedBulk(initialCount);
    } else {
      capture('러스트 FFI 제로카피 검토 [[아키텍처]] #메모', colorRgb: 0x38BDF8);
      capture(
        '# 에누마 멀티라인 문서 가이드 [[일기 · 사유]] #가이드\n- Shift+Enter로 확장\n- 별을 탭해 문서를 열람·수정',
        colorRgb: 0xA78BFA,
      );
      capture('GLSL 구체·고리 아틀라스 렌더링 [[그래픽스 · 셰이더]] #셰이더', colorRgb: 0xFBBF24);
      _focusedId = null;
    }
  }

  void _seedBulk(int count) {
    const List<String> names = <String>[
      '아키텍처',
      '그래픽스 · 셰이더',
      '러스트 · FFI',
      '일기 · 사유',
    ];
    for (int i = 0; i < names.length; i++) {
      final double angle = i * (math.pi * 0.5);
      _clusters.add(
        ConstellationItem(
          id: i,
          name: names[i],
          centerX: math.cos(angle) * 480.0,
          centerY: math.sin(angle) * 380.0,
          starCount: 0,
        ),
      );
    }
    for (int i = 0; i < count; i++) {
      final int cid = i % names.length;
      final ConstellationItem c = _clusters[cid];
      final double a = i * 2.39996;
      final double d = 48.0 + math.sqrt(i) * 20.0;
      final int id = i + 1;
      final bool isDoc = i % 6 == 0;
      _docs.add(
        StarDocumentModel(
          id: id,
          title: '노트 #$id',
          body: isDoc ? '# 노트 #$id\n- 상세 본문' : '노트 #$id',
          charCount: 18,
          isDocument: isDoc,
          clusterId: cid,
          constellationName: c.name,
          posX: c.centerX + math.cos(a) * d,
          posY: c.centerY + math.sin(a) * d,
          radius: kUniformStarRadius,
          energy: 0.92,
          tags: const <String>['메모'],
          links: <String>[c.name],
          connectedStars: const <ConnectedStarItem>[],
          createdEpochMs: 1767000000000,
          updatedEpochMs: 1767000000000,
        ),
      );
      if (i >= names.length) {
        _edges.add((id - names.length, id));
      }
    }
  }

  static (String title, List<String> links, List<String> tags, bool isDoc)
      parseSimple(String raw) {
    final String body = raw.trim();
    final List<String> links = <String>[];
    final RegExp linkRe = RegExp(r'\[\[([^\[\]\n]+)\]\]');
    for (final RegExpMatch m in linkRe.allMatches(body)) {
      final String t = m.group(1)!.trim();
      if (t.isNotEmpty && !links.contains(t)) {
        links.add(t);
      }
    }
    final List<String> tags = <String>[];
    final RegExp tagRe = RegExp(r'(?:^|\s)#([^\s#\[\]]+)');
    for (final RegExpMatch m in tagRe.allMatches(body)) {
      final String t = m.group(1)!.trim();
      if (t.isNotEmpty && !tags.contains(t)) {
        tags.add(t);
      }
    }
    String first = body.split('\n').first.trim();
    while (first.startsWith('>')) {
      first = first.substring(1).trimLeft();
    }
    first = first.replaceFirst(RegExp(r'^#{1,6}\s+'), '');
    first = first.replaceFirst(RegExp(r'^[-*+]\s+\[[ xX]\]\s+'), '');
    first = first.replaceFirst(RegExp(r'^([-*+]|\d+\.)\s+'), '');
    first = first
        .replaceAll(linkRe, '')
        .replaceAll(tagRe, '')
        .replaceAll('**', '')
        .replaceAll('__', '')
        .replaceAll('`', '')
        .trim();
    if (first.isEmpty) {
      first = links.isNotEmpty ? links.first : body.split('\n').first.trim();
    }
    final bool isDoc = body.contains('\n') || body.length > 85;
    return (first, links, tags, isDoc);
  }

  StarDocumentModel capture(String raw, {int? colorRgb}) {
    final (String title, List<String> links, List<String> tags, bool isDoc) =
        parseSimple(raw);
    final String cname = links.isNotEmpty ? links.first : '일기 · 사유';
    int cid = _clusters.indexWhere((ConstellationItem c) => c.name == cname);
    if (cid < 0) {
      cid = _clusters.length;
      final double angle = cid * 2.1;
      final double dist = cid == 0 ? 0.0 : 420.0;
      _clusters.add(
        ConstellationItem(
          id: cid,
          name: cname,
          centerX: math.cos(angle) * dist,
          centerY: math.sin(angle) * dist * 0.8,
          starCount: 0,
        ),
      );
    }
    final ConstellationItem cluster = _clusters[cid];
    final int id =
        _docs.isEmpty ? 1 : (_docs.map((StarDocumentModel d) => d.id).reduce(math.max) + 1);
    final double theta = id * 2.39996;
    final double r = 105.0 + math.sqrt(id) * 75.0;
    final double px = cluster.centerX + math.cos(theta) * r;
    final double py = cluster.centerY + math.sin(theta) * r;

    final List<ConnectedStarItem> connected = <ConnectedStarItem>[];
    for (final StarDocumentModel prev in _docs.reversed) {
      if (prev.clusterId == cid ||
          prev.tags.any((String t) => tags.contains(t))) {
        _edges.add((prev.id, id));
        connected.add(
          ConnectedStarItem(
            starId: prev.id,
            title: prev.title,
            constellationName: prev.constellationName,
            synapseKind: 0,
            weight: 0.9,
          ),
        );
        if (connected.length >= 3) {
          break;
        }
      }
    }

    final int now = DateTime.now().millisecondsSinceEpoch;
    final StarDocumentModel doc = StarDocumentModel(
      id: id,
      title: title,
      body: raw.trim(),
      charCount: raw.trim().length,
      isDocument: isDoc,
      clusterId: cid,
      constellationName: cname,
      posX: px,
      posY: py,
      radius: kUniformStarRadius,
      energy: 1.7,
      colorRgb: colorRgb,
      tags: tags,
      links: links,
      connectedStars: connected,
      createdEpochMs: now,
      updatedEpochMs: now,
    );
    _docs.add(doc);
    _focusedId = id;
    _searchActive = false;
    _searchMatches.clear();
    _generation++;
    return doc;
  }

  StarDocumentModel setColor(int starId, int? colorRgb) {
    final int idx = _docs.indexWhere((StarDocumentModel d) => d.id == starId);
    final StarDocumentModel old = _docs[idx];
    final StarDocumentModel updated = StarDocumentModel(
      id: old.id,
      title: old.title,
      body: old.body,
      charCount: old.charCount,
      isDocument: old.isDocument,
      clusterId: old.clusterId,
      constellationName: old.constellationName,
      posX: old.posX,
      posY: old.posY,
      radius: kUniformStarRadius,
      energy: old.energy,
      colorRgb: colorRgb,
      tags: old.tags,
      links: old.links,
      connectedStars: old.connectedStars,
      createdEpochMs: old.createdEpochMs,
      updatedEpochMs: DateTime.now().millisecondsSinceEpoch,
    );
    _docs[idx] = updated;
    _focusedId = starId;
    _generation++;
    return updated;
  }

  StarDocumentModel update(int starId, String newBody) {
    final int idx = _docs.indexWhere((StarDocumentModel d) => d.id == starId);
    if (idx < 0) {
      return capture(newBody);
    }
    final StarDocumentModel old = _docs[idx];
    final (String title, List<String> links, List<String> tags, bool isDoc) =
        parseSimple(newBody);
    final StarDocumentModel updated = StarDocumentModel(
      id: old.id,
      title: title,
      body: newBody.trim(),
      charCount: newBody.trim().length,
      isDocument: isDoc,
      clusterId: old.clusterId,
      constellationName: old.constellationName,
      posX: old.posX,
      posY: old.posY,
      radius: kUniformStarRadius,
      energy: 1.5,
      colorRgb: old.colorRgb,
      tags: tags,
      links: links,
      connectedStars: old.connectedStars,
      createdEpochMs: old.createdEpochMs,
      updatedEpochMs: DateTime.now().millisecondsSinceEpoch,
    );
    _docs[idx] = updated;
    _focusedId = starId;
    _generation++;
    return updated;
  }

  void delete(int starId) {
    _docs.removeWhere((StarDocumentModel d) => d.id == starId);
    _edges.removeWhere(((int, int) e) => e.$1 == starId || e.$2 == starId);
    if (_focusedId == starId) {
      _focusedId = null;
    }
    _generation++;
  }

  void moveStar(int starId, double wx, double wy) {
    final int idx = _docs.indexWhere((StarDocumentModel d) => d.id == starId);
    if (idx < 0) {
      return;
    }
    final StarDocumentModel old = _docs[idx];
    _docs[idx] = StarDocumentModel(
      id: old.id,
      title: old.title,
      body: old.body,
      charCount: old.charCount,
      isDocument: old.isDocument,
      clusterId: old.clusterId,
      constellationName: old.constellationName,
      posX: wx,
      posY: wy,
      radius: old.radius,
      energy: old.energy,
      colorRgb: old.colorRgb,
      tags: old.tags,
      links: old.links,
      connectedStars: old.connectedStars,
      createdEpochMs: old.createdEpochMs,
      updatedEpochMs: old.updatedEpochMs,
    );
    _generation++;
  }

  List<SearchHitItem> search(String query) {
    final String q = query.trim().toLowerCase();
    if (q.isEmpty) {
      _searchActive = false;
      _searchMatches = <int>{};
      _generation++;
      return const <SearchHitItem>[];
    }
    _searchActive = true;
    final List<SearchHitItem> hits = <SearchHitItem>[];
    final Set<int> matchIds = <int>{};
    for (final StarDocumentModel d in _docs) {
      if (d.title.toLowerCase().contains(q) ||
          d.body.toLowerCase().contains(q) ||
          d.constellationName.toLowerCase().contains(q)) {
        matchIds.add(d.id);
        hits.add(
          SearchHitItem(
            starId: d.id,
            title: d.title,
            constellationName: d.constellationName,
            posX: d.posX,
            posY: d.posY,
          ),
        );
      }
    }
    _searchMatches = matchIds;
    _generation++;
    return hits;
  }

  StarDocumentModel? peek(int starId) {
    for (final StarDocumentModel d in _docs) {
      if (d.id == starId) {
        return d;
      }
    }
    return null;
  }

  StarDocumentModel? select(int? starId) {
    _focusedId = starId;
    _generation++;
    if (starId == null) {
      return null;
    }
    for (final StarDocumentModel d in _docs) {
      if (d.id == starId) {
        return d;
      }
    }
    return null;
  }

  CosmosFrameView buildFrame() {
    final Float32List starBuf = Float32List(_docs.length * kStarStride);
    final Map<int, int> idToIdx = <int, int>{};
    final List<StarLabelItem> labels = <StarLabelItem>[];
    final Map<int, int> counts = <int, int>{};

    for (int i = 0; i < _docs.length; i++) {
      final StarDocumentModel d = _docs[i];
      idToIdx[d.id] = i;
      counts[d.clusterId] = (counts[d.clusterId] ?? 0) + 1;
      final int base = i * kStarStride;
      starBuf[base] = d.posX;
      starBuf[base + 1] = d.posY;
      starBuf[base + 2] = kUniformStarRadius;
      starBuf[base + 3] = encodeColorSlot(d.clusterId, d.colorRgb);
      if (_searchActive) {
        starBuf[base + 4] = _searchMatches.contains(d.id) ? 1.85 : 0.14;
      } else {
        starBuf[base + 4] = d.id == _focusedId ? 1.75 : 0.96;
      }
      labels.add(
        StarLabelItem(
          id: d.id,
          title: d.title,
          isDocument: d.isDocument,
          clusterId: d.clusterId,
          colorRgb: d.colorRgb,
        ),
      );
    }

    final List<double> edgeFloats = <double>[];
    final List<double> pulseFloats = <double>[];
    for (final (int a, int b) in _edges) {
      final int? ia = idToIdx[a];
      final int? ib = idToIdx[b];
      if (ia == null || ib == null) {
        continue;
      }
      final double ax = starBuf[ia * kStarStride];
      final double ay = starBuf[ia * kStarStride + 1];
      final double bx = starBuf[ib * kStarStride];
      final double by = starBuf[ib * kStarStride + 1];
      edgeFloats
        ..add(ax)
        ..add(ay)
        ..add(bx)
        ..add(by);
      final bool firing = _searchActive
          ? (_searchMatches.contains(a) || _searchMatches.contains(b))
          : (a == _focusedId || b == _focusedId);
      if (firing) {
        pulseFloats
          ..add(ax)
          ..add(ay)
          ..add(bx)
          ..add(by);
      }
    }

    final List<ConstellationItem> clusters = _clusters
        .map(
          (ConstellationItem c) => ConstellationItem(
            id: c.id,
            name: c.name,
            centerX: c.centerX,
            centerY: c.centerY,
            starCount: counts[c.id] ?? 0,
          ),
        )
        .toList(growable: false);

    return CosmosFrameView(
      starBuffer: starBuf,
      edgeBuffer: Float32List.fromList(edgeFloats),
      pulseEdgeBuffer: Float32List.fromList(pulseFloats),
      starCount: _docs.length,
      synapseCount: edgeFloats.length ~/ kEdgeStride,
      generation: _generation,
      lastTickMs: 0.04,
      lastQueryMs: 0.09,
      constellations: clusters,
      starLabels: labels,
      focusedStarId: _focusedId,
      physicsActive: false,
      searchActive: _searchActive,
      isZeroCopyNative: false,
    );
  }
}
