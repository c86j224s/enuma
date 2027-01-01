import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'src/canvas/camera_2d.dart';
import 'src/canvas/cosmos_painter.dart';
import 'src/canvas/star_atlas_baker.dart';
import 'src/datasource/cosmos_models.dart';
import 'src/datasource/cosmos_source.dart';
import 'src/datasource/draft_store.dart';
import 'src/hud/file_explorer_view.dart';
import 'src/hud/quick_capture_bar.dart';
import 'src/hud/search_warp_bar.dart';
import 'src/hud/star_document_sheet.dart';
import 'src/hud/telemetry_hud.dart';
import 'src/theme/enuma_tokens.dart';

enum AppViewMode {
  cosmos,
  explorer,
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const EnumaApp());
}

class EnumaApp extends StatelessWidget {
  final CosmosDataSource? dataSourceOverride;
  final DraftStore? draftStoreOverride;

  const EnumaApp({
    super.key,
    this.dataSourceOverride,
    this.draftStoreOverride,
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Enuma',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: EnumaTokens.voidBlack,
        textTheme: ThemeData.dark().textTheme.apply(
              fontFamily: EnumaTokens.monoFont,
              fontFamilyFallback: EnumaTokens.monoFallback,
            ),
      ),
      home: CosmosViewportPage(
        dataSourceOverride: dataSourceOverride,
        draftStoreOverride: draftStoreOverride,
      ),
    );
  }
}

class CosmosViewportPage extends StatefulWidget {
  final CosmosDataSource? dataSourceOverride;
  final DraftStore? draftStoreOverride;

  const CosmosViewportPage({
    super.key,
    this.dataSourceOverride,
    this.draftStoreOverride,
  });

  @override
  State<CosmosViewportPage> createState() => _CosmosViewportPageState();
}

class _CosmosViewportPageState extends State<CosmosViewportPage>
    with SingleTickerProviderStateMixin {
  static const String _kVimiumAlphabet = 'ASDFJKLGHERUIOWCVNMB';

  late final CosmosDataSource _dataSource;
  late final DraftStore _draftStore;
  final Camera2D _camera = Camera2D(zoom: 0.68);
  final CosmosRenderScratch _scratch = CosmosRenderScratch();
  final CosmosCanvasNotifier _canvasState = CosmosCanvasNotifier();
  final ValueNotifier<TelemetrySnapshot> _telemetry =
      ValueNotifier<TelemetrySnapshot>(const TelemetrySnapshot());

  final FocusNode _navFocus = FocusNode();
  final FocusNode _captureFocus = FocusNode();
  final FocusNode _searchFocus = FocusNode();
  final TextEditingController _searchController = TextEditingController();

  AppViewMode _viewMode = AppViewMode.cosmos;
  StarDocumentModel? _selectedDoc;
  bool _openDocInEditMode = false;
  int? _resumableEditingStarId;
  bool _hasCaptureDraft = false;

  Ticker? _ticker;
  bool _ready = false;

  Duration _lastElapsed = Duration.zero;
  double _fps = 120.0;
  double _hudUpdateAccumSec = 0.0;
  double _remoteSyncAccumSec = 0.0;
  double _lastQueryMs = 0.0;

  double _gestureStartZoom = 0.68;
  double _gestureStartRotation = 0.0;
  double _panZoomStartZoom = 0.68;
  double _panZoomStartRotation = 0.0;
  Offset? _lastFocalPoint;
  Offset? _scaleStartFocal;
  int? _draggingStarId;
  bool _dragMoved = false;
  DateTime? _lastEmptyTapAt;
  Offset? _lastEmptyTapPos;
  int _selectRequestSeq = 0;

  bool _animatingCamera = false;
  Offset _targetPan = Offset.zero;
  double _targetZoom = 0.68;
  double _targetRotation = 0.0;

  bool _telemetryExpanded = false;
  bool _hoveringNode = false;

  // On-demand centered Markdown Quick Capture modal (`Enter` key or `+ 점화` button)
  bool _captureMode = false;

  // `/` Instant Search Warp state
  bool _searchMode = false;
  List<SearchHitItem> _searchHits = const <SearchHitItem>[];
  int _selectedSearchIndex = 0;

  // Vimium 2-char Jump Hint state (`f` in nav mode)
  bool _vimiumActive = false;
  Size _lastViewportSize = const Size(1280, 800);

  @override
  void initState() {
    super.initState();
    _dataSource = widget.dataSourceOverride ?? createCosmosDataSource();
    _draftStore = widget.draftStoreOverride ?? createDraftStore();
    _hasCaptureDraft = _draftStore.loadCaptureDraft() != null;
    _resumableEditingStarId = _draftStore.loadActiveEditingStarId();
    _bootCosmos();
    _ticker = createTicker(_onTick)..start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _navFocus.requestFocus();
      }
    });
  }

  static bool _fontsPreloaded = false;

  static Future<void> _ensureBundledFontsLoaded() async {
    if (_fontsPreloaded) {
      return;
    }
    try {
      final FontLoader monoLoader = FontLoader(EnumaTokens.monoFont)
        ..addFont(rootBundle.load('assets/fonts/JetBrainsMono-Regular.ttf'));
      final FontLoader krLoader = FontLoader(EnumaTokens.koreanFont)
        ..addFont(rootBundle.load('assets/fonts/IBMPlexSansKR-Regular.ttf'));
      await Future.wait<void>(<Future<void>>[
        monoLoader.load(),
        krLoader.load(),
      ]);
      _fontsPreloaded = true;
    } catch (_) {
      // Headless unit test environments without binary asset bundle ignore safely.
    }
  }

  double _overviewZoomForCount(int count, {bool isMobile = false}) {
    if (count > 500) {
      return isMobile ? 0.26 : 0.34;
    }
    return isMobile ? 0.50 : 0.68;
  }

  void _refreshDraftIndicator() {
    final bool next = _draftStore.loadCaptureDraft() != null;
    if (next != _hasCaptureDraft && mounted) {
      setState(() {
        _hasCaptureDraft = next;
      });
    }
  }

  void _publishTelemetry() {
    final CosmosFrameView? f = _canvasState.frame;
    _telemetry.value = TelemetrySnapshot(
      starCount: f?.starCount ?? 0,
      synapseCount: f?.synapseCount ?? 0,
      queryMs: _lastQueryMs,
      fps: _fps.clamp(1.0, 240.0),
      rotationRadians: _camera.rotation,
    );
  }

  Future<void> _bootCosmos() async {
    _ensureBundledFontsLoaded().then((_) {
      if (mounted) {
        _scratch.clearLabelCaches();
        _canvasState.notifyFrame();
      }
    });
    final Future<CosmosShaderAssets> shaderFuture = CosmosShaderAssets.load();
    CosmosFrameView initialFrame = await _dataSource.initialize();

    // Auto-recover any pending document edits saved locally before mobile tab eviction
    final List<DocEditDraft> pendingDocDrafts =
        _draftStore.listPendingDocDrafts();
    for (final DocEditDraft pending in pendingDocDrafts) {
      if (pending.body.trim().isNotEmpty) {
        try {
          final (CosmosFrameView updatedFrame, _) =
              await _dataSource.updateStar(pending.starId, pending.body);
          initialFrame = updatedFrame;
          _draftStore.saveDocDraft(pending.starId, null);
        } catch (_) {}
      }
    }

    if (!mounted) {
      return;
    }
    _scratch.clearLabelCaches();
    final ui.FlutterView view =
        WidgetsBinding.instance.platformDispatcher.views.first;
    final double logicalWidth = view.physicalSize.width / view.devicePixelRatio;
    final double fitZoom = _overviewZoomForCount(
      initialFrame.starCount,
      isMobile: logicalWidth < 700.0,
    );

    final int? resumeId = _resumableEditingStarId;
    final bool resumeExists = resumeId != null &&
        initialFrame.starLabels.any((StarLabelItem s) => s.id == resumeId);
    if (!resumeExists) {
      _resumableEditingStarId = null;
      _draftStore.saveActiveEditingStarId(null);
    }

    _camera.zoom = fitZoom;
    _targetZoom = fitZoom;
    _lastQueryMs = initialFrame.lastQueryMs > 0
        ? initialFrame.lastQueryMs
        : initialFrame.lastTickMs;
    _canvasState
      ..frame = initialFrame
      ..notifyFrame();
    _publishTelemetry();

    setState(() {
      _ready = true;
    });

    final CosmosShaderAssets loadedShaders = await shaderFuture;
    if (!mounted) {
      return;
    }
    _canvasState
      ..shaders = loadedShaders
      ..notifyFrame();
  }

  /// 60/120Hz render loop — drives ONLY `CosmosCanvasNotifier` while in Cosmos View
  /// (ZERO page `setState`, and ZERO GPU canvas ticks while browsing File Explorer!).
  void _onTick(Duration elapsed) {
    final double dtSec = _lastElapsed == Duration.zero
        ? (1.0 / 120.0)
        : (elapsed - _lastElapsed).inMicroseconds / 1000000.0;
    _lastElapsed = elapsed;

    if (_viewMode != AppViewMode.cosmos) {
      return;
    }

    _canvasState.elapsedSeconds = elapsed.inMicroseconds / 1000000.0;

    if (dtSec > 0.0005 && dtSec < 0.5) {
      final double instantFps = 1.0 / dtSec;
      _fps = _fps * 0.90 + instantFps * 0.10;
    }

    if (_animatingCamera) {
      _camera.lerpTowards(
        targetPan: _targetPan,
        targetZoom: _targetZoom,
        targetRotation: _targetRotation,
        t: (dtSec * 11.0).clamp(0.08, 0.35),
      );
      final double rotDiff =
          Camera2D.normalizeAngle(_targetRotation - _camera.rotation).abs();
      if ((_camera.pan - _targetPan).distance < 0.6 &&
          (_camera.zoom - _targetZoom).abs() < 0.002 &&
          rotDiff < 0.002) {
        _camera.pan = _targetPan;
        _camera.zoom = _targetZoom;
        _camera.rotation = _targetRotation;
        _animatingCamera = false;
        _publishTelemetry();
      }
    }

    final CosmosFrameView? currentFrame = _canvasState.frame;
    if (currentFrame != null) {
      final double phase = elapsed.inMilliseconds * 0.0018;
      final CosmosFrameView ticked = _dataSource.stepTick(phase);
      _canvasState
        ..frame = ticked
        ..notifyFrame();

      if (ticked.physicsActive && _draggingStarId == null) {
        _remoteSyncAccumSec += dtSec;
        if (_remoteSyncAccumSec >= 0.085) {
          _remoteSyncAccumSec = 0.0;
          _pollRemotePhysics();
        }
      } else {
        _remoteSyncAccumSec = 0.0;
      }
    }

    _hudUpdateAccumSec += dtSec;
    if (_hudUpdateAccumSec >= 0.45) {
      _hudUpdateAccumSec = 0.0;
      final CosmosFrameView? f = _canvasState.frame;
      if (f != null) {
        _lastQueryMs = f.lastQueryMs > 0 ? f.lastQueryMs : f.lastTickMs;
      }
      _publishTelemetry();
    }
  }

  Future<void> _pollRemotePhysics() async {
    final CosmosFrameView synced = await _dataSource.syncRemoteIfActive();
    if (!mounted) {
      return;
    }
    _canvasState
      ..frame = synced
      ..notifyFrame();
  }

  void _setViewMode(AppViewMode nextMode) {
    if (_viewMode == nextMode) {
      return;
    }
    _cancelVimiumMode(silent: true);
    setState(() {
      _viewMode = nextMode;
    });
    if (nextMode == AppViewMode.cosmos) {
      _canvasState.notifyFrame();
      _navFocus.requestFocus();
    }
  }

  Future<void> _locateStarInCosmos(int starId) async {
    setState(() {
      _viewMode = AppViewMode.cosmos;
    });
    await _handleSelectStar(starId, fly: true);
  }

  void _flyToWorld(double wx, double wy, {double? minZoom}) {
    final double nextZoom = minZoom != null
        ? math.max(_camera.zoom, minZoom)
        : _camera.zoom;
    _targetZoom = nextZoom;
    _targetRotation = _camera.rotation;
    _targetPan = Camera2D.panForWorldCenter(
      Offset(wx, wy),
      forZoom: nextZoom,
      forRotation: _camera.rotation,
    );
    _animatingCamera = true;
    _canvasState.notifyFrame();
  }

  void _triggerZoomReset() {
    final bool isMobile = MediaQuery.sizeOf(context).width < 700.0;
    final double overview = _overviewZoomForCount(
      _canvasState.frame?.starCount ?? 12,
      isMobile: isMobile,
    );
    _targetPan = Offset.zero;
    _targetZoom = overview;
    _targetRotation = 0.0;
    _animatingCamera = true;
    _canvasState.notifyFrame();
  }

  void _handleResetRotationOnly() {
    final Offset centerWorld = _camera.screenToWorld(
      Offset(_lastViewportSize.width * 0.5, _lastViewportSize.height * 0.5),
      _lastViewportSize,
    );
    _targetZoom = _camera.zoom;
    _targetRotation = 0.0;
    _targetPan = Camera2D.panForWorldCenter(
      centerWorld,
      forZoom: _camera.zoom,
      forRotation: 0.0,
    );
    _animatingCamera = true;
    _canvasState.notifyFrame();
  }

  // --- Centered On-Demand Markdown Quick Capture ---
  void _openCaptureMode() {
    if (_searchMode) {
      _searchController.clear();
      _dataSource.applySearchQuery('').then((
        (CosmosFrameView, List<SearchHitItem>) res,
      ) {
        if (mounted) {
          _canvasState
            ..frame = res.$1
            ..notifyFrame();
        }
      });
    }
    _cancelVimiumMode(silent: true);
    setState(() {
      _searchMode = false;
      _searchHits = const <SearchHitItem>[];
      _captureMode = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _captureFocus.requestFocus();
      }
    });
  }

  void _closeCaptureMode() {
    if (!_captureMode) {
      return;
    }
    _captureFocus.unfocus();
    setState(() {
      _captureMode = false;
      _hasCaptureDraft = _draftStore.loadCaptureDraft() != null;
    });
    _navFocus.requestFocus();
  }

  Future<void> _handleIgniteThought(String rawMarkdown, int? colorRgb) async {
    final (CosmosFrameView nextFrame, StarDocumentModel createdDoc) =
        await _dataSource.captureStar(rawMarkdown, colorRgb: colorRgb);
    if (!mounted) {
      return;
    }
    _lastQueryMs = nextFrame.lastQueryMs;
    _canvasState
      ..frame = nextFrame
      ..notifyFrame();
    _publishTelemetry();

    setState(() {
      _captureMode = false;
      _hasCaptureDraft = false;
      _openDocInEditMode = false;
      if (createdDoc.isDocument || _viewMode == AppViewMode.explorer) {
        _selectedDoc = createdDoc;
      }
    });
    _navFocus.requestFocus();
    if (_viewMode == AppViewMode.cosmos) {
      _flyToWorld(createdDoc.posX, createdDoc.posY, minZoom: 0.76);
    }
  }

  Future<void> _handleChangeNodeColor(int starId, int? colorRgb) async {
    final (CosmosFrameView nextFrame, StarDocumentModel updatedDoc) =
        await _dataSource.setStarColor(starId, colorRgb);
    if (!mounted) {
      return;
    }
    _lastQueryMs = nextFrame.lastQueryMs;
    _canvasState
      ..frame = nextFrame
      ..notifyFrame();
    _publishTelemetry();
    setState(() {
      _selectedDoc = updatedDoc;
    });
  }

  Future<void> _handleUpdateDocument(int starId, String updatedBody) async {
    final (CosmosFrameView nextFrame, StarDocumentModel updatedDoc) =
        await _dataSource.updateStar(starId, updatedBody);
    if (!mounted) {
      return;
    }
    _lastQueryMs = nextFrame.lastQueryMs;
    _canvasState
      ..frame = nextFrame
      ..notifyFrame();
    _publishTelemetry();
    if (_selectedDoc?.id == starId) {
      setState(() {
        _selectedDoc = updatedDoc;
      });
    }
  }

  Future<void> _handleDeleteStar(int starId) async {
    final CosmosFrameView nextFrame = await _dataSource.deleteStar(starId);
    if (!mounted) {
      return;
    }
    _lastQueryMs = nextFrame.lastQueryMs;
    _canvasState
      ..frame = nextFrame
      ..notifyFrame();
    _publishTelemetry();
    setState(() {
      _selectedDoc = null;
      _openDocInEditMode = false;
      if (_resumableEditingStarId == starId) {
        _resumableEditingStarId = null;
      }
    });
  }

  StarDocumentModel? _buildOptimisticDoc(int starId) {
    final StarDocumentModel? cached = _dataSource.peekCachedStar(starId);
    if (cached != null) {
      return cached;
    }
    final CosmosFrameView? frame = _canvasState.frame;
    if (frame == null) {
      return null;
    }
    final int idx =
        frame.starLabels.indexWhere((StarLabelItem s) => s.id == starId);
    if (idx < 0 || idx >= frame.starCount) {
      return null;
    }
    final StarLabelItem label = frame.starLabels[idx];
    final int base = idx * kStarStride;
    final int now = DateTime.now().millisecondsSinceEpoch;
    return StarDocumentModel(
      id: label.id,
      title: label.title,
      body: label.isDocument ? '# ${label.title}\n' : label.title,
      charCount: label.title.length,
      isDocument: label.isDocument,
      clusterId: label.clusterId,
      constellationName: '',
      posX: frame.starBuffer[base],
      posY: frame.starBuffer[base + 1],
      radius: frame.starBuffer[base + 2],
      energy: frame.starBuffer[base + 4],
      colorRgb: label.colorRgb,
      tags: const <String>[],
      links: const <String>[],
      connectedStars: const <ConnectedStarItem>[],
      createdEpochMs: now,
      updatedEpochMs: now,
    );
  }

  Future<void> _handleSelectStar(
    int? starId, {
    bool fly = false,
    bool startEditing = false,
  }) async {
    final int reqSeq = ++_selectRequestSeq;

    // 0ms synchronous UI response — open or close StarDocumentSheet on the exact pointer-up frame!
    if (starId == null) {
      if (_selectedDoc != null || _openDocInEditMode) {
        setState(() {
          _selectedDoc = null;
          _openDocInEditMode = false;
        });
      }
    } else {
      final StarDocumentModel? optimistic = _buildOptimisticDoc(starId);
      if (optimistic != null) {
        setState(() {
          _selectedDoc = optimistic;
          _openDocInEditMode = startEditing;
          if (_resumableEditingStarId == starId) {
            _resumableEditingStarId = null;
          }
        });
        if (fly && _viewMode == AppViewMode.cosmos) {
          _flyToWorld(optimistic.posX, optimistic.posY, minZoom: 0.82);
        }
      }
    }

    final (CosmosFrameView nextFrame, StarDocumentModel? doc) =
        await _dataSource.selectStar(starId);
    if (!mounted || reqSeq != _selectRequestSeq) {
      return;
    }
    _lastQueryMs = nextFrame.lastQueryMs;
    _canvasState
      ..frame = nextFrame
      ..notifyFrame();
    _publishTelemetry();

    final bool wasOptimisticMiss =
        starId != null && _selectedDoc?.body != doc?.body;
    if (_selectedDoc?.id != doc?.id ||
        (_selectedDoc != null) != (doc != null) ||
        wasOptimisticMiss) {
      setState(() {
        _selectedDoc = doc;
        _openDocInEditMode = startEditing;
        if (starId != null && _resumableEditingStarId == starId) {
          _resumableEditingStarId = null;
        }
      });
      if (fly && doc != null && _viewMode == AppViewMode.cosmos) {
        _flyToWorld(doc.posX, doc.posY, minZoom: 0.82);
      }
    }
  }

  Future<void> _handleSeed10k() async {
    final CosmosFrameView seeded =
        await _dataSource.seedBenchmarkStars(10000);
    if (!mounted) {
      return;
    }
    _canvasState
      ..frame = seeded
      ..vimiumHints = const <VimiumHintOverlay>[]
      ..vimiumPrefix = ''
      ..notifyFrame();
    _publishTelemetry();
    setState(() {
      _selectedDoc = null;
      _captureMode = false;
      _searchMode = false;
      _searchHits = const <SearchHitItem>[];
      _vimiumActive = false;
    });
    _targetPan = Offset.zero;
    _targetZoom = 0.34;
    _targetRotation = 0.0;
    _animatingCamera = true;
  }

  // --- `/` Instant Search Warp ---
  void _openSearchMode() {
    _cancelVimiumMode(silent: true);
    setState(() {
      _captureMode = false;
      _searchMode = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _searchFocus.requestFocus();
      }
    });
  }

  Future<void> _closeSearchMode() async {
    _searchController.clear();
    final (CosmosFrameView cleared, _) =
        await _dataSource.applySearchQuery('');
    if (!mounted) {
      return;
    }
    _canvasState
      ..frame = cleared
      ..notifyFrame();
    setState(() {
      _searchMode = false;
      _searchHits = const <SearchHitItem>[];
      _selectedSearchIndex = 0;
    });
    _navFocus.requestFocus();
  }

  Future<void> _handleSearchQueryChanged(String query) async {
    final (CosmosFrameView nextFrame, List<SearchHitItem> hits) =
        await _dataSource.applySearchQuery(query);
    if (!mounted) {
      return;
    }
    _lastQueryMs = nextFrame.lastQueryMs;
    _canvasState
      ..frame = nextFrame
      ..notifyFrame();
    _publishTelemetry();
    setState(() {
      _searchHits = hits;
      _selectedSearchIndex = 0;
    });
    if (hits.isNotEmpty && _viewMode == AppViewMode.cosmos) {
      _flyToWorld(hits.first.posX, hits.first.posY, minZoom: 0.72);
    }
  }

  void _moveSearchSelection(int delta) {
    if (_searchHits.isEmpty) {
      return;
    }
    final int next = (_selectedSearchIndex + delta) % _searchHits.length;
    final int wrapped = next < 0 ? next + _searchHits.length : next;
    final SearchHitItem item = _searchHits[wrapped];
    setState(() {
      _selectedSearchIndex = wrapped;
    });
    if (_viewMode == AppViewMode.cosmos) {
      _flyToWorld(item.posX, item.posY, minZoom: 0.76);
    }
  }

  Future<void> _warpToSearchHit(SearchHitItem hit) async {
    _searchController.clear();
    await _dataSource.applySearchQuery('');
    if (!mounted) {
      return;
    }
    setState(() {
      _searchMode = false;
      _searchHits = const <SearchHitItem>[];
      _selectedSearchIndex = 0;
    });
    _navFocus.requestFocus();
    await _handleSelectStar(hit.starId, fly: true);
  }

  Future<void> _confirmSearchSelection() async {
    if (_searchHits.isEmpty) {
      await _closeSearchMode();
      return;
    }
    final int idx = _selectedSearchIndex.clamp(0, _searchHits.length - 1);
    await _warpToSearchHit(_searchHits[idx]);
  }

  // --- Vimium 2-Char Jump Hints (`f` key) ---
  void _enterVimiumJumpMode() {
    if (_viewMode != AppViewMode.cosmos) {
      return;
    }
    final CosmosFrameView? frame = _canvasState.frame;
    if (frame == null || frame.starCount == 0) {
      return;
    }
    final Float32List stars = frame.starBuffer;
    final List<StarLabelItem> labels = frame.starLabels;
    final int maxHints =
        _kVimiumAlphabet.length * _kVimiumAlphabet.length; // 400 codes

    final List<VimiumHintOverlay> generated = <VimiumHintOverlay>[];
    final int limit = math.min(frame.starCount, labels.length);
    for (int i = 0; i < limit && generated.length < maxHints; i++) {
      final int base = i * kStarStride;
      final double wx = stars[base];
      final double wy = stars[base + 1];
      final Offset screenPt =
          _camera.worldToScreen(Offset(wx, wy), _lastViewportSize);
      if (screenPt.dx < 20.0 ||
          screenPt.dx > _lastViewportSize.width - 20.0 ||
          screenPt.dy < 20.0 ||
          screenPt.dy > _lastViewportSize.height - 20.0) {
        continue;
      }
      final int n = generated.length;
      final String c1 = _kVimiumAlphabet[n ~/ _kVimiumAlphabet.length];
      final String c2 = _kVimiumAlphabet[n % _kVimiumAlphabet.length];
      generated.add(
        VimiumHintOverlay(
          code: '$c1$c2',
          starId: labels[i].id,
          worldX: wx,
          worldY: wy,
        ),
      );
    }

    if (generated.isEmpty) {
      return;
    }
    _canvasState
      ..vimiumHints = generated
      ..vimiumPrefix = ''
      ..notifyFrame();
    setState(() {
      _vimiumActive = true;
    });
  }

  void _cancelVimiumMode({bool silent = false}) {
    _canvasState
      ..vimiumHints = const <VimiumHintOverlay>[]
      ..vimiumPrefix = ''
      ..notifyFrame();
    if (!silent && _vimiumActive) {
      setState(() {
        _vimiumActive = false;
      });
    } else {
      _vimiumActive = false;
    }
  }

  bool _handleVimiumKeystroke(KeyEvent event) {
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _cancelVimiumMode();
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      if (_canvasState.vimiumPrefix.isNotEmpty) {
        _canvasState
          ..vimiumPrefix = ''
          ..notifyFrame();
        setState(() {});
      } else {
        _cancelVimiumMode();
      }
      return true;
    }

    final String? rawChar = event.character;
    String? letter;
    if (rawChar != null && rawChar.length == 1) {
      final String upper = rawChar.toUpperCase();
      if (RegExp(r'^[A-Z]$').hasMatch(upper)) {
        letter = upper;
      }
    }
    if (letter == null) {
      return false;
    }

    final String candidate = '${_canvasState.vimiumPrefix}$letter';
    final List<VimiumHintOverlay> hints = _canvasState.vimiumHints;
    if (candidate.length == 1) {
      final bool anyStarts = hints.any(
        (VimiumHintOverlay h) => h.code.startsWith(candidate),
      );
      if (anyStarts) {
        _canvasState
          ..vimiumPrefix = candidate
          ..notifyFrame();
        setState(() {});
      } else {
        _cancelVimiumMode();
      }
      return true;
    }

    VimiumHintOverlay? match;
    for (final VimiumHintOverlay h in hints) {
      if (h.code == candidate) {
        match = h;
        break;
      }
    }
    _cancelVimiumMode();
    if (match != null) {
      _handleSelectStar(match.starId, fly: true);
    }
    return true;
  }

  int? _hitTestStar(Offset localPos, Size viewport) {
    final CosmosFrameView? frame = _canvasState.frame;
    if (frame == null || frame.starCount == 0) {
      return null;
    }
    final double cx = viewport.width * 0.5 + _camera.pan.dx;
    final double cy = viewport.height * 0.5 + _camera.pan.dy;
    final double zoom = _camera.zoom;
    final double rot = _camera.rotation;
    final bool isRotated = rot.abs() > 1e-6;
    final double cosR = isRotated ? math.cos(rot) : 1.0;
    final double sinR = isRotated ? math.sin(rot) : 0.0;

    final Float32List stars = frame.starBuffer;
    final List<StarLabelItem> labels = frame.starLabels;

    final double spriteDiameter =
        computeUniformNodeSpriteDiameter(zoom, frame.starCount);
    final double hitRadius = math.max(38.0, spriteDiameter * 0.62);

    int? bestId;
    double bestDistSq = hitRadius * hitRadius;

    final int limit = math.min(frame.starCount, labels.length);
    for (int i = 0; i < limit; i++) {
      final int base = i * kStarStride;
      final double wx = stars[base];
      final double wy = stars[base + 1];
      final double rx = isRotated ? (wx * cosR - wy * sinR) : wx;
      final double ry = isRotated ? (wx * sinR + wy * cosR) : wy;
      final double sx = cx + rx * zoom;
      final double sy = cy + ry * zoom;
      final double dx = localPos.dx - sx;
      final double dy = localPos.dy - sy;
      final double d2 = dx * dx + dy * dy;
      if (d2 < bestDistSq) {
        bestDistSq = d2;
        bestId = labels[i].id;
      }
    }
    return bestId;
  }

  KeyEventResult _handleGlobalNavKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }

    final Set<LogicalKeyboardKey> pressed =
        HardwareKeyboard.instance.logicalKeysPressed;
    final bool cmdOrCtrl = pressed.contains(LogicalKeyboardKey.metaLeft) ||
        pressed.contains(LogicalKeyboardKey.metaRight) ||
        pressed.contains(LogicalKeyboardKey.controlLeft) ||
        pressed.contains(LogicalKeyboardKey.controlRight);

    if (cmdOrCtrl && event.logicalKey == LogicalKeyboardKey.keyK) {
      if (_captureMode) {
        _closeCaptureMode();
      } else {
        _openCaptureMode();
      }
      return KeyEventResult.handled;
    }

    if (cmdOrCtrl && event.logicalKey == LogicalKeyboardKey.keyE) {
      _setViewMode(
        _viewMode == AppViewMode.cosmos
            ? AppViewMode.explorer
            : AppViewMode.cosmos,
      );
      return KeyEventResult.handled;
    }

    if (cmdOrCtrl && event.logicalKey == LogicalKeyboardKey.keyF) {
      _openSearchMode();
      return KeyEventResult.handled;
    }

    if (event.logicalKey == LogicalKeyboardKey.f3) {
      setState(() {
        _telemetryExpanded = !_telemetryExpanded;
      });
      return KeyEventResult.handled;
    }

    final FocusNode? primary = FocusManager.instance.primaryFocus;
    if (_captureFocus.hasFocus ||
        _searchFocus.hasFocus ||
        (primary != null && primary != _navFocus)) {
      return KeyEventResult.ignored;
    }

    if (_vimiumActive) {
      return _handleVimiumKeystroke(event)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }

    if (event.logicalKey == LogicalKeyboardKey.slash ||
        event.character == '/') {
      _openSearchMode();
      return KeyEventResult.handled;
    }

    if (event.logicalKey == LogicalKeyboardKey.keyF &&
        _viewMode == AppViewMode.cosmos) {
      _enterVimiumJumpMode();
      return KeyEventResult.handled;
    }

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_captureMode) {
        _closeCaptureMode();
        return KeyEventResult.handled;
      }
      if (_searchMode) {
        _closeSearchMode();
        return KeyEventResult.handled;
      }
      if (_selectedDoc != null) {
        _handleSelectStar(null);
        return KeyEventResult.handled;
      }
    }
    if (event.logicalKey == LogicalKeyboardKey.space &&
        _viewMode == AppViewMode.cosmos) {
      _triggerZoomReset();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter ||
        event.logicalKey == LogicalKeyboardKey.keyI) {
      _openCaptureMode();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _canvasState.dispose();
    _telemetry.dispose();
    _navFocus.dispose();
    _captureFocus.dispose();
    _searchFocus.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Widget _buildViewModeSwitcher() {
    final bool isCosmos = _viewMode == AppViewMode.cosmos;
    return Container(
      key: const ValueKey<String>('enuma-view-toggle'),
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        color: const Color(0xAA080D14),
        borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
        border: Border.all(color: EnumaTokens.hairline, width: 1.0),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          GestureDetector(
            key: const ValueKey<String>('enuma-view-cosmos'),
            behavior: HitTestBehavior.opaque,
            onTap: () => _setViewMode(AppViewMode.cosmos),
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 10.0,
                vertical: 4.0,
              ),
              decoration: BoxDecoration(
                color: isCosmos ? const Color(0x2CF59E0B) : Colors.transparent,
                borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
              ),
              child: Text(
                '◎ 우주',
                style: TextStyle(
                  color:
                      isCosmos ? EnumaTokens.starGold : EnumaTokens.textMuted,
                  fontFamily: EnumaTokens.monoFont,
                  fontFamilyFallback: EnumaTokens.monoFallback,
                  fontSize: 11.0,
                  fontWeight: isCosmos ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          ),
          GestureDetector(
            key: const ValueKey<String>('enuma-view-explorer'),
            behavior: HitTestBehavior.opaque,
            onTap: () => _setViewMode(AppViewMode.explorer),
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 10.0,
                vertical: 4.0,
              ),
              decoration: BoxDecoration(
                color:
                    !isCosmos ? const Color(0x2CF59E0B) : Colors.transparent,
                borderRadius: BorderRadius.circular(EnumaTokens.pillRadius),
              ),
              child: Text(
                '☰ 탐색기',
                style: TextStyle(
                  color:
                      !isCosmos ? EnumaTokens.starGold : EnumaTokens.textMuted,
                  fontFamily: EnumaTokens.monoFont,
                  fontFamilyFallback: EnumaTokens.monoFallback,
                  fontSize: 11.0,
                  fontWeight: !isCosmos ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final double keyboardInset = MediaQuery.viewInsetsOf(context).bottom;

    return Scaffold(
      backgroundColor: EnumaTokens.voidBlack,
      resizeToAvoidBottomInset: false,
      body: Focus(
        focusNode: _navFocus,
        autofocus: true,
        onKeyEvent: _handleGlobalNavKey,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final Size viewport = Size(
              constraints.maxWidth,
              constraints.maxHeight,
            );
            _lastViewportSize = viewport;
            final bool isMobile = viewport.width < 760.0;
            final bool isCompactMobile = viewport.width < 460.0;
            final double explorerDesktopDocWidth =
                (viewport.width * 0.56).clamp(500.0, 880.0);

            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                // 1A. Default Cosmos Graph View OR 1B. Optional File Explorer View
                if (_viewMode == AppViewMode.cosmos)
                  MouseRegion(
                    cursor: _draggingStarId != null
                        ? SystemMouseCursors.grabbing
                        : (_hoveringNode
                            ? SystemMouseCursors.click
                            : SystemMouseCursors.basic),
                    onHover: isMobile
                        ? null
                        : (PointerHoverEvent e) {
                            final bool hit =
                                _hitTestStar(e.localPosition, viewport) != null;
                            if (hit != _hoveringNode) {
                              setState(() {
                                _hoveringNode = hit;
                              });
                            }
                          },
                    child: Listener(
                      behavior: HitTestBehavior.opaque,
                      onPointerPanZoomStart: (PointerPanZoomStartEvent event) {
                        _animatingCamera = false;
                        _panZoomStartZoom = _camera.zoom;
                        _panZoomStartRotation = _camera.rotation;
                      },
                      onPointerPanZoomUpdate:
                          (PointerPanZoomUpdateEvent event) {
                        _animatingCamera = false;
                        _camera.panBy(event.localPanDelta);
                        _camera.transformAt(
                          focalScreenPoint: event.localPosition,
                          viewport: viewport,
                          nextZoom: _panZoomStartZoom * event.scale,
                          nextRotation:
                              _panZoomStartRotation + event.rotation,
                        );
                        _canvasState.notifyFrame();
                        _publishTelemetry();
                      },
                      onPointerSignal: (PointerSignalEvent signal) {
                        if (signal is PointerScrollEvent) {
                          _animatingCamera = false;
                          final Set<LogicalKeyboardKey> keys =
                              HardwareKeyboard.instance.logicalKeysPressed;
                          final bool rotateModifier =
                              keys.contains(LogicalKeyboardKey.shiftLeft) ||
                                  keys.contains(
                                    LogicalKeyboardKey.shiftRight,
                                  ) ||
                                  keys.contains(LogicalKeyboardKey.altLeft) ||
                                  keys.contains(LogicalKeyboardKey.altRight);
                          final bool pureHorizontalWheel =
                              signal.scrollDelta.dy == 0.0 &&
                                  signal.scrollDelta.dx != 0.0;

                          if (rotateModifier || pureHorizontalWheel) {
                            final double delta = signal.scrollDelta.dy != 0.0
                                ? signal.scrollDelta.dy
                                : signal.scrollDelta.dx;
                            _camera.rotateAt(
                              focalScreenPoint: signal.localPosition,
                              viewport: viewport,
                              deltaRadians: delta * 0.0045,
                            );
                            _canvasState.notifyFrame();
                            _publishTelemetry();
                          } else {
                            final double zoomFactor =
                                math.exp(-signal.scrollDelta.dy * 0.0018);
                            _camera.zoomAt(
                              focalScreenPoint: signal.localPosition,
                              viewport: viewport,
                              nextZoom: _camera.zoom * zoomFactor,
                            );
                            _canvasState.notifyFrame();
                          }
                        }
                      },
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (TapUpDetails details) {
                          if (_vimiumActive) {
                            _cancelVimiumMode();
                          }
                          final int? hitId =
                              _hitTestStar(details.localPosition, viewport);
                          if (hitId != null) {
                            _lastEmptyTapAt = null;
                            FocusScope.of(context).unfocus();
                            _navFocus.requestFocus();
                            if (_searchMode) {
                              _searchController.clear();
                              setState(() {
                                _searchMode = false;
                                _searchHits = const <SearchHitItem>[];
                              });
                              _dataSource.applySearchQuery('');
                            }
                            // 0ms immediate open (no 300ms onDoubleTap gesture arena delay!)
                            _handleSelectStar(hitId, fly: true);
                          } else {
                            final DateTime now = DateTime.now();
                            final DateTime? prevTap = _lastEmptyTapAt;
                            final Offset? prevPos = _lastEmptyTapPos;
                            if (prevTap != null &&
                                prevPos != null &&
                                now.difference(prevTap).inMilliseconds < 300 &&
                                (details.localPosition - prevPos).distance <
                                    38.0) {
                              _lastEmptyTapAt = null;
                              _lastEmptyTapPos = null;
                              _triggerZoomReset();
                            } else {
                              _lastEmptyTapAt = now;
                              _lastEmptyTapPos = details.localPosition;
                              if (_selectedDoc != null) {
                                _handleSelectStar(null);
                              }
                            }
                          }
                        },
                        onScaleStart: (ScaleStartDetails details) {
                          _animatingCamera = false;
                          _gestureStartZoom = _camera.zoom;
                          _gestureStartRotation = _camera.rotation;
                          _lastFocalPoint = details.localFocalPoint;
                          _scaleStartFocal = details.localFocalPoint;
                          _dragMoved = false;
                          if (details.pointerCount == 1) {
                            _draggingStarId =
                                _hitTestStar(details.localFocalPoint, viewport);
                          } else {
                            _draggingStarId = null;
                          }
                        },
                        onScaleUpdate: (ScaleUpdateDetails details) {
                          final Offset focal = details.localFocalPoint;
                          final Offset prevFocal = _lastFocalPoint ?? focal;
                          final Offset panDelta = focal - prevFocal;
                          _lastFocalPoint = focal;

                          if (details.pointerCount > 1 &&
                              _draggingStarId != null) {
                            final int releaseId = _draggingStarId!;
                            _draggingStarId = null;
                            _dragMoved = false;
                            _dataSource.endDragStar(releaseId);
                          }

                          if (_draggingStarId != null &&
                              details.pointerCount == 1) {
                            final double dist =
                                (focal - (_scaleStartFocal ?? focal)).distance;
                            if (dist > 4.0 || _dragMoved) {
                              _dragMoved = true;
                              final Offset worldPos =
                                  _camera.screenToWorld(focal, viewport);
                              _dataSource.dragStar(
                                _draggingStarId!,
                                worldPos.dx,
                                worldPos.dy,
                              );
                              _canvasState.notifyFrame();
                            }
                            return;
                          }

                          _camera.panBy(panDelta);
                          if (details.pointerCount >= 2 ||
                              (details.scale - 1.0).abs() > 1e-4 ||
                              details.rotation.abs() > 1e-4) {
                            _camera.transformAt(
                              focalScreenPoint: focal,
                              viewport: viewport,
                              nextZoom: _gestureStartZoom * details.scale,
                              nextRotation:
                                  _gestureStartRotation + details.rotation,
                            );
                            if (details.rotation.abs() > 1e-3) {
                              _publishTelemetry();
                            }
                          }
                          _canvasState.notifyFrame();
                        },
                        onScaleEnd: (ScaleEndDetails details) async {
                          final int? draggedId = _draggingStarId;
                          final bool moved = _dragMoved;
                          _draggingStarId = null;
                          _dragMoved = false;
                          if (draggedId != null) {
                            if (moved) {
                              final CosmosFrameView settled =
                                  await _dataSource.endDragStar(draggedId);
                              if (mounted) {
                                _canvasState
                                  ..frame = settled
                                  ..notifyFrame();
                              }
                            } else {
                              await _handleSelectStar(draggedId, fly: true);
                            }
                          }
                        },
                        child: !_ready
                            ? const ColoredBox(color: EnumaTokens.voidBlack)
                            : RepaintBoundary(
                                child: CustomPaint(
                                  key: const ValueKey<String>(
                                    'enuma-cosmos-canvas',
                                  ),
                                  painter: CosmosCustomPainter(
                                    canvasState: _canvasState,
                                    camera: _camera,
                                    scratch: _scratch,
                                  ),
                                  size: viewport,
                                ),
                              ),
                      ),
                    ),
                  )
                else
                  FileExplorerView(
                    items: _canvasState.frame?.starLabels ??
                        const <StarLabelItem>[],
                    selectedStarId: _selectedDoc?.id,
                    isMobileLayout: isMobile,
                    desktopRightReserve: _selectedDoc != null
                        ? explorerDesktopDocWidth + 26.0
                        : 14.0,
                    onSelectStar: (int id) => _handleSelectStar(id),
                    onLocateInCosmos: _locateStarInCosmos,
                    onCreateNew: _openCaptureMode,
                  ),

                // 2A. Top-Left View Switcher (`◎ 우주` | `☰ 탐색기`) + Vimium Hint Badge
                SafeArea(
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 10.0, left: 12.0),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          _buildViewModeSwitcher(),
                          if (_vimiumActive) ...<Widget>[
                            const SizedBox(width: 8.0),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12.0,
                                vertical: 5.5,
                              ),
                              decoration: BoxDecoration(
                                color: EnumaTokens.hudElevated,
                                borderRadius: BorderRadius.circular(
                                  EnumaTokens.pillRadius,
                                ),
                                border: Border.all(
                                  color: const Color(0x99F59E0B),
                                  width: 1.0,
                                ),
                              ),
                              child: Text(
                                _canvasState.vimiumPrefix.isEmpty
                                    ? 'JUMP · 코드 입력'
                                    : 'JUMP [ ${_canvasState.vimiumPrefix} _ ]',
                                style: const TextStyle(
                                  color: EnumaTokens.starGold,
                                  fontFamily: EnumaTokens.monoFont,
                                  fontFamilyFallback: EnumaTokens.monoFallback,
                                  fontSize: 11.0,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),

                // 2B. Top-Right Action & Telemetry Pills (`+ 점화`, `/ 검색`, `↻ N°`, `FPS`)
                SafeArea(
                  child: Align(
                    alignment: Alignment.topRight,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 10.0, right: 12.0),
                      child: TelemetryHud(
                        telemetry: _telemetry,
                        isCompactMobile: isCompactMobile,
                        expanded: _telemetryExpanded,
                        captureActive: _captureMode,
                        hasCaptureDraft: _hasCaptureDraft,
                        searchActive: _searchMode,
                        onToggle: () {
                          setState(() {
                            _telemetryExpanded = !_telemetryExpanded;
                          });
                        },
                        onOpenCapture: () {
                          if (_captureMode) {
                            _closeCaptureMode();
                          } else {
                            _openCaptureMode();
                          }
                        },
                        onOpenSearch: () {
                          if (_searchMode) {
                            _closeSearchMode();
                          } else {
                            _openSearchMode();
                          }
                        },
                        onResetRotation: _handleResetRotationOnly,
                        onSeed10k: _handleSeed10k,
                      ),
                    ),
                  ),
                ),

                // 2C. Resume Interrupted Mobile Editing Session Pill (if user backgrounded mid-edit)
                if (_resumableEditingStarId != null &&
                    _selectedDoc == null &&
                    !_captureMode &&
                    !_searchMode)
                  SafeArea(
                    child: Align(
                      alignment: Alignment.bottomCenter,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 16.0),
                        child: GestureDetector(
                          key: const ValueKey<String>(
                            'enuma-resume-session-pill',
                          ),
                          onTap: () {
                            final int targetId = _resumableEditingStarId!;
                            _handleSelectStar(
                              targetId,
                              fly: true,
                              startEditing: true,
                            );
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14.0,
                              vertical: 8.5,
                            ),
                            decoration: BoxDecoration(
                              color: EnumaTokens.hudElevated,
                              borderRadius: BorderRadius.circular(
                                EnumaTokens.pillRadius,
                              ),
                              border: Border.all(
                                color: const Color(0x99F59E0B),
                                width: 1.1,
                              ),
                              boxShadow: const <BoxShadow>[
                                BoxShadow(
                                  color: Color(0x78000000),
                                  blurRadius: 18.0,
                                  offset: Offset(0, 6),
                                ),
                              ],
                            ),
                            child: Text(
                              '편집 중이던 문서 #$_resumableEditingStarId 이어쓰기 →',
                              style: const TextStyle(
                                color: EnumaTokens.starGold,
                                fontFamily: EnumaTokens.monoFont,
                                fontFamilyFallback: EnumaTokens.monoFallback,
                                fontSize: 12.0,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                // 3. `/` Instant Search Warp Bar (Centered Rounded Capsule)
                if (_searchMode)
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: _closeSearchMode,
                      child: SafeArea(
                        child: Padding(
                          padding: EdgeInsets.only(
                            left: 14.0,
                            right: 14.0,
                            bottom: keyboardInset,
                          ),
                          child: Center(
                            child: GestureDetector(
                              onTap: () {},
                              child: ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 580.0),
                                child: SearchWarpBar(
                                  controller: _searchController,
                                  focusNode: _searchFocus,
                                  hits: _searchHits,
                                  selectedIndex: _selectedSearchIndex,
                                  queryMs: _lastQueryMs,
                                  onQueryChanged: _handleSearchQueryChanged,
                                  onMoveSelection: _moveSearchSelection,
                                  onConfirmSelection: _confirmSearchSelection,
                                  onTapHit: _warpToSearchHit,
                                  onClose: _closeSearchMode,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                // 4. Rounded Auto-Saving Markdown Star Document Sheet
                //    - Cosmos View (Desktop & Mobile): Centered spacious modal (`maxWidth: 760px` on desktop)
                //    - File Explorer View (Desktop): Wide split pane spanning across the center (`56%` width)
                if (_selectedDoc != null)
                  (!isMobile && _viewMode == AppViewMode.explorer)
                      ? SafeArea(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: Padding(
                              padding: const EdgeInsets.only(
                                top: 48.0,
                                right: 14.0,
                                bottom: 14.0,
                              ),
                              child: SizedBox(
                                width: explorerDesktopDocWidth,
                                child: StarDocumentSheet(
                                  key: const ValueKey<String>(
                                    'enuma-document-sheet',
                                  ),
                                  document: _selectedDoc!,
                                  draftStore: _draftStore,
                                  isMobileLayout: false,
                                  initialEditing: _openDocInEditMode,
                                  onClose: () => _handleSelectStar(null),
                                  onLocateInCosmos: () =>
                                      _locateStarInCosmos(_selectedDoc!.id),
                                  onSave: _handleUpdateDocument,
                                  onColorChange: _handleChangeNodeColor,
                                  onDelete: _handleDeleteStar,
                                  onJumpToStar: (int id) =>
                                      _handleSelectStar(id, fly: true),
                                ),
                              ),
                            ),
                          ),
                        )
                      : Positioned.fill(
                          child: GestureDetector(
                            key: const ValueKey<String>(
                              'enuma-document-backdrop',
                            ),
                            behavior: HitTestBehavior.opaque,
                            onTap: () => _handleSelectStar(null),
                            child: ColoredBox(
                              color: const Color(0x45020408),
                              child: SafeArea(
                                child: Padding(
                                  padding: EdgeInsets.fromLTRB(
                                    isMobile ? 10.0 : 24.0,
                                    isMobile ? 44.0 : 48.0,
                                    isMobile ? 10.0 : 24.0,
                                    math.max(14.0, keyboardInset + 10.0),
                                  ),
                                  child: Center(
                                    child: GestureDetector(
                                      onTap: () {},
                                      child: ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth: isMobile ? 560.0 : 760.0,
                                          maxHeight: isMobile
                                              ? math.max(
                                                  260.0,
                                                  (viewport.height -
                                                          keyboardInset) *
                                                      0.76,
                                                )
                                              : math.min(
                                                  720.0,
                                                  viewport.height * 0.80,
                                                ),
                                        ),
                                        child: StarDocumentSheet(
                                          key: const ValueKey<String>(
                                            'enuma-document-sheet',
                                          ),
                                          document: _selectedDoc!,
                                          draftStore: _draftStore,
                                          isMobileLayout: isMobile,
                                          initialEditing: _openDocInEditMode,
                                          onClose: () =>
                                              _handleSelectStar(null),
                                          onLocateInCosmos: _viewMode ==
                                                  AppViewMode.explorer
                                              ? () => _locateStarInCosmos(
                                                    _selectedDoc!.id,
                                                  )
                                              : null,
                                          onSave: _handleUpdateDocument,
                                          onColorChange: _handleChangeNodeColor,
                                          onDelete: _handleDeleteStar,
                                          onJumpToStar: (int id) =>
                                              _handleSelectStar(id, fly: true),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),

                // 5. Screen-Centered On-Demand Auto-Saving Markdown Quick Capture (`Enter` or `+ 점화`)
                if (_captureMode)
                  Positioned.fill(
                    child: GestureDetector(
                      key: const ValueKey<String>('enuma-capture-backdrop'),
                      behavior: HitTestBehavior.opaque,
                      onTap: _closeCaptureMode,
                      child: ColoredBox(
                        color: const Color(0x52020408),
                        child: SafeArea(
                          child: Padding(
                            padding: EdgeInsets.only(
                              left: 14.0,
                              right: 14.0,
                              bottom: keyboardInset,
                            ),
                            child: Center(
                              child: GestureDetector(
                                onTap: () {},
                                child: ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(maxWidth: 580.0),
                                  child: QuickCaptureBar(
                                    focusNode: _captureFocus,
                                    isMobileLayout: isMobile,
                                    draftStore: _draftStore,
                                    onDraftStateChanged: _refreshDraftIndicator,
                                    onIgnite: _handleIgniteThought,
                                    onClose: _closeCaptureMode,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
