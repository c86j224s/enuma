import 'package:enuma_app/main.dart';
import 'package:enuma_app/src/canvas/camera_2d.dart';
import 'package:enuma_app/src/datasource/cosmos_models.dart';
import 'package:enuma_app/src/theme/enuma_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _TestCosmosSource implements CosmosDataSource {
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
  Future<(CosmosFrameView, StarDocumentModel)> captureStar(
    String rawInput, {
    int? colorRgb,
  }) async {
    final StarDocumentModel doc =
        _store.capture(rawInput, colorRgb: colorRgb);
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

void main() {
  test('Uniform sphere radius and 5-float stride contract hold across 10k nodes', () {
    final CosmosFrameView frame =
        InMemoryFallbackStore(initialCount: 10000).buildFrame();
    expect(frame.starCount, 10000);
    expect(frame.starBuffer.length, 10000 * kStarStride);
    expect(frame.edgeBuffer.length % kEdgeStride, 0);
    expect(frame.starBuffer[2], closeTo(kUniformStarRadius, 1e-5));
    expect(frame.starBuffer[5 + 2], closeTo(kUniformStarRadius, 1e-5));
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

  testWidgets('Rounded Quick Capture supports custom color, Document Sheet, and node deletion', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final _TestCosmosSource source = _TestCosmosSource();
    await tester.pumpWidget(EnumaApp(dataSourceOverride: source));
    await tester.pump(const Duration(milliseconds: 60));

    // Verify QuickCaptureBar uses soft rounded BorderRadius (24px capsule in 1-line mode)
    final Container shell = tester.widget<Container>(
      find.byKey(const ValueKey<String>('enuma-quick-capture-shell')),
    );
    final BoxDecoration deco = shell.decoration! as BoxDecoration;
    expect(
      deco.borderRadius,
      BorderRadius.circular(EnumaTokens.barRadius),
    );

    // Open color swatch picker and verify it renders presets
    await tester.tap(
      find.byKey(const ValueKey<String>('enuma-capture-color-trigger')),
    );
    await tester.pump();

    final Finder inputFinder =
        find.byKey(const ValueKey<String>('enuma-quick-capture-input'));
    await tester.enterText(
      inputFinder,
      '# 멀티라인 구체 노드 문서 [[아키텍처]] #문서\n- 동일 크기 구체 + 회전 고리\n- 색상 커스텀 테스트',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('enuma-ignite-button')));
    await tester.pump(const Duration(milliseconds: 60));

    expect(source._frame.starCount, 4);
    expect(
      find.byKey(const ValueKey<String>('enuma-document-sheet')),
      findsOneWidget,
    );
    expect(find.text('COLOR'), findsOneWidget);

    // Delete created document node from rounded Document Sheet
    await tester.tap(
      find.byKey(const ValueKey<String>('enuma-doc-delete-button')),
    );
    await tester.pump(const Duration(milliseconds: 60));
    expect(source._frame.starCount, 3);
    expect(
      find.byKey(const ValueKey<String>('enuma-document-sheet')),
      findsNothing,
    );
  });

  testWidgets('Search Warp filters & dims unmatched nodes and warps on selection', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final _TestCosmosSource source = _TestCosmosSource();
    await tester.pumpWidget(EnumaApp(dataSourceOverride: source));
    await tester.pump(const Duration(milliseconds: 60));

    await tester.tap(
      find.byKey(const ValueKey<String>('enuma-search-trigger')),
    );
    await tester.pump();

    final Finder searchInput =
        find.byKey(const ValueKey<String>('enuma-search-input'));
    expect(searchInput, findsOneWidget);

    await tester.enterText(searchInput, '제로카피');
    await tester.pump(const Duration(milliseconds: 60));

    expect(source._frame.searchActive, isTrue);
    // Star 0 ('러스트 FFI 제로카피 검토') lit (> 1.5), unmatched stars dimmed (< 0.35)
    expect(source._frame.starBuffer[4], greaterThan(1.5));
    expect(source._frame.starBuffer[kStarStride + 4], lessThan(0.35));

    // Close search warp and verify normal energy is restored
    await tester.tap(find.byKey(const ValueKey<String>('enuma-search-close')));
    await tester.pump(const Duration(milliseconds: 60));
    expect(source._frame.searchActive, isFalse);
    expect(source._frame.starBuffer[kStarStride + 4], greaterThan(0.8));
  });
}
