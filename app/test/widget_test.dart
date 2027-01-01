import 'dart:math' as math;

import 'package:enuma_app/main.dart';
import 'package:enuma_app/src/canvas/camera_2d.dart';
import 'package:enuma_app/src/datasource/cosmos_models.dart';
import 'package:enuma_app/src/datasource/draft_store_stub.dart';
import 'package:enuma_app/src/theme/enuma_tokens.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  StarDocumentModel? peekCachedStar(int starId) => _store.peek(starId);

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

  test('Camera2D focal-point zoom + rotation preserves world coordinate under cursor', () {
    final Camera2D camera =
        Camera2D(pan: const Offset(40, -25), zoom: 0.5, rotation: 0.25);
    const Size viewport = Size(1280, 800);
    const Offset cursor = Offset(920, 260);

    final Offset beforeWorld = camera.screenToWorld(cursor, viewport);
    camera.transformAt(
      focalScreenPoint: cursor,
      viewport: viewport,
      nextZoom: 2.25,
      nextRotation: -0.85,
    );
    final Offset afterWorld = camera.screenToWorld(cursor, viewport);

    expect((beforeWorld.dx - afterWorld.dx).abs(), lessThan(1e-5));
    expect((beforeWorld.dy - afterWorld.dy).abs(), lessThan(1e-5));
  });

  testWidgets('Enter key opens centered Markdown Quick Capture with draft auto-save & restore', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final _TestCosmosSource source = _TestCosmosSource();
    final InMemoryDraftStore drafts = InMemoryDraftStore();
    await tester.pumpWidget(
      EnumaApp(dataSourceOverride: source, draftStoreOverride: drafts),
    );
    await tester.pump(const Duration(milliseconds: 60));

    // Hidden by default on boot (clean void canvas)
    expect(
      find.byKey(const ValueKey<String>('enuma-quick-capture-shell')),
      findsNothing,
    );

    // Press Enter key -> opens centered rounded QuickCaptureBar
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 30));

    final Finder shellFinder =
        find.byKey(const ValueKey<String>('enuma-quick-capture-shell'));
    expect(shellFinder, findsOneWidget);

    // Verify centered on screen
    final Offset center = tester.getCenter(shellFinder);
    expect((center.dx - 640.0).abs(), lessThan(2.0));
    expect((center.dy - 400.0).abs(), lessThan(45.0));

    final Container shell = tester.widget<Container>(shellFinder);
    final BoxDecoration deco = shell.decoration! as BoxDecoration;
    expect(
      deco.borderRadius,
      BorderRadius.circular(EnumaTokens.barRadius),
    );

    // Type unfinished Markdown and close modal (simulating interruption / backgrounding)
    final Finder inputFinder =
        find.byKey(const ValueKey<String>('enuma-quick-capture-input'));
    await tester.enterText(
      inputFinder,
      '# 자동 저장 마크다운 초안\n- 백그라운드 전환 후에도 유지',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('enuma-capture-close')));
    await tester.pump(const Duration(milliseconds: 30));

    expect(shellFinder, findsNothing);
    expect(find.text('+ 점화 · 초안'), findsOneWidget);

    // Re-open Quick Capture -> draft is automatically restored!
    await tester.tap(
      find.byKey(const ValueKey<String>('enuma-capture-trigger')),
    );
    await tester.pump(const Duration(milliseconds: 30));
    expect(find.text('초안 복원됨 · 자동 저장 중'), findsOneWidget);

    // Ignite restored draft -> modal closes, draft clears, Document Sheet opens
    await tester.tap(find.byKey(const ValueKey<String>('enuma-ignite-button')));
    await tester.pump(const Duration(milliseconds: 60));

    expect(source._frame.starCount, 4);
    expect(drafts.loadCaptureDraft(), isNull);
    final Finder docSheetFinder =
        find.byKey(const ValueKey<String>('enuma-document-sheet'));
    expect(docSheetFinder, findsOneWidget);

    // Verify Document Sheet on Desktop Cosmos View is centered horizontally (x = 640) and spacious (760px wide)
    final Rect docRect = tester.getRect(docSheetFinder);
    expect((docRect.center.dx - 640.0).abs(), lessThan(2.0));
    expect(docRect.width, greaterThanOrEqualTo(720.0));

    // Edit document and verify debounced auto-save persists without manual save click
    await tester.tap(
      find.byKey(const ValueKey<String>('enuma-doc-edit-button')),
    );
    await tester.pump(const Duration(milliseconds: 30));
    await tester.enterText(
      find.byKey(const ValueKey<String>('enuma-doc-editor-input')),
      '# 자동 저장 마크다운 초안\n- 실시간 본문 자동 저장 완료',
    );
    await tester.pump(const Duration(milliseconds: 650));
    expect(find.textContaining('자동 저장됨'), findsOneWidget);

    // Finish editing & delete created document node
    await tester.tap(
      find.byKey(const ValueKey<String>('enuma-doc-save-button')),
    );
    await tester.pump(const Duration(milliseconds: 30));
    await tester.tap(
      find.byKey(const ValueKey<String>('enuma-doc-delete-button')),
    );
    await tester.pump(const Duration(milliseconds: 60));
    expect(source._frame.starCount, 3);
  });

  testWidgets('View toggle switches between Cosmos Graph View and File Explorer View', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final _TestCosmosSource source = _TestCosmosSource();
    await tester.pumpWidget(
      EnumaApp(
        dataSourceOverride: source,
        draftStoreOverride: InMemoryDraftStore(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 60));

    // Default view is Cosmos Graph View
    expect(
      find.byKey(const ValueKey<String>('enuma-cosmos-canvas')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('enuma-file-explorer-view')),
      findsNothing,
    );

    // Switch to File Explorer View
    await tester.tap(
      find.byKey(const ValueKey<String>('enuma-view-explorer')),
    );
    await tester.pump(const Duration(milliseconds: 30));

    expect(
      find.byKey(const ValueKey<String>('enuma-file-explorer-view')),
      findsOneWidget,
    );

    // Select a file row in Explorer View -> opens Document Sheet
    await tester.tap(
      find.byKey(const ValueKey<String>('enuma-explorer-item-2')),
    );
    await tester.pump(const Duration(milliseconds: 40));
    expect(
      find.byKey(const ValueKey<String>('enuma-document-sheet')),
      findsOneWidget,
    );

    // Click '◎ 우주' locate button -> switches back to Cosmos Graph View!
    await tester.tap(
      find.byKey(const ValueKey<String>('enuma-doc-locate-cosmos')),
    );
    await tester.pump(const Duration(milliseconds: 40));
    expect(
      find.byKey(const ValueKey<String>('enuma-cosmos-canvas')),
      findsOneWidget,
    );
  });

  testWidgets('Mouse wheel rotation rotates canvas and shows reset badge', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final _TestCosmosSource source = _TestCosmosSource();
    await tester.pumpWidget(
      EnumaApp(
        dataSourceOverride: source,
        draftStoreOverride: InMemoryDraftStore(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 60));

    expect(
      find.byKey(const ValueKey<String>('enuma-reset-rotation')),
      findsNothing,
    );

    final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
    pointer.hover(const Offset(640, 400));
    await tester.sendEventToBinding(
      pointer.scroll(Offset(40.0 * (math.pi / 180.0) / 0.0045, 0.0)),
    );
    await tester.pump(const Duration(milliseconds: 30));

    expect(
      find.byKey(const ValueKey<String>('enuma-reset-rotation')),
      findsOneWidget,
    );

    // Verify tapping a node directly on canvas opens Document Sheet in 1 frame (< 16ms, zero 300ms double-tap delay!)
    final double star0Wx = source._frame.starBuffer[0];
    final double star0Wy = source._frame.starBuffer[1];
    // Reset rotation first so screen coords are trivial
    await tester.tap(
      find.byKey(const ValueKey<String>('enuma-reset-rotation')),
    );
    for (int i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 32));
    }
    final Offset star0Screen =
        Offset(640.0 + star0Wx * 0.68, 400.0 + star0Wy * 0.68);
    await tester.tapAt(star0Screen);
    // Pump ONLY 1 millisecond (NOT 300ms!) — Document Sheet must already be open!
    await tester.pump(const Duration(milliseconds: 1));
    expect(
      find.byKey(const ValueKey<String>('enuma-document-sheet')),
      findsOneWidget,
    );
  });
}
