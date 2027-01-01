import 'cosmos_models.dart';

class _StubCosmosDataSource implements CosmosDataSource {
  final InMemoryFallbackStore _store = InMemoryFallbackStore();
  late CosmosFrameView _frame = _store.buildFrame();

  @override
  Future<CosmosFrameView> initialize() async {
    _frame = _store.buildFrame();
    return _frame;
  }

  @override
  CosmosFrameView stepTick(double phase) => _frame;

  @override
  Future<CosmosFrameView> syncRemoteIfActive() async => _frame;

  @override
  StarDocumentModel? peekCachedStar(int starId) => _store.peek(starId);

  @override
  Future<(CosmosFrameView, StarDocumentModel)> captureStar(
    String rawInput, {
    int? colorRgb,
  }) async {
    final StarDocumentModel doc = _store.capture(rawInput, colorRgb: colorRgb);
    _frame = _store.buildFrame();
    return (_frame, doc);
  }

  @override
  Future<(CosmosFrameView, StarDocumentModel)> setStarColor(
    int starId,
    int? colorRgb,
  ) async {
    final StarDocumentModel doc = _store.setColor(starId, colorRgb);
    _frame = _store.buildFrame();
    return (_frame, doc);
  }

  @override
  Future<(CosmosFrameView, StarDocumentModel)> updateStar(
    int starId,
    String newRawBody,
  ) async {
    final StarDocumentModel doc = _store.update(starId, newRawBody);
    _frame = _store.buildFrame();
    return (_frame, doc);
  }

  @override
  Future<CosmosFrameView> deleteStar(int starId) async {
    _store.delete(starId);
    _frame = _store.buildFrame();
    return _frame;
  }

  @override
  Future<void> dragStar(int starId, double worldX, double worldY) async {
    _store.moveStar(starId, worldX, worldY);
    _frame = _store.buildFrame();
  }

  @override
  Future<CosmosFrameView> endDragStar(int starId) async {
    _frame = _store.buildFrame();
    return _frame;
  }

  @override
  Future<(CosmosFrameView, List<SearchHitItem>)> applySearchQuery(
    String query,
  ) async {
    final List<SearchHitItem> hits = _store.search(query);
    _frame = _store.buildFrame();
    return (_frame, hits);
  }

  @override
  Future<(CosmosFrameView, StarDocumentModel?)> selectStar(int? starId) async {
    final StarDocumentModel? doc = _store.select(starId);
    _frame = _store.buildFrame();
    return (_frame, doc);
  }

  @override
  Future<CosmosFrameView> seedBenchmarkStars(int count) async {
    final InMemoryFallbackStore bulk =
        InMemoryFallbackStore(initialCount: count);
    _frame = bulk.buildFrame();
    return _frame;
  }
}

CosmosDataSource createPlatformCosmosDataSource() => _StubCosmosDataSource();
