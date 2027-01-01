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
import 'src/hud/quick_capture_bar.dart';
import 'src/hud/search_warp_bar.dart';
import 'src/hud/star_document_sheet.dart';
import 'src/hud/telemetry_hud.dart';
import 'src/theme/enuma_tokens.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const EnumaApp());
}

class EnumaApp extends StatelessWidget {
  final CosmosDataSource? dataSourceOverride;

  const EnumaApp({super.key, this.dataSourceOverride});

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
      home: CosmosViewportPage(dataSourceOverride: dataSourceOverride),
    );
  }
}

class CosmosViewportPage extends StatefulWidget {
  final CosmosDataSource? dataSourceOverride;

  const CosmosViewportPage({super.key, this.dataSourceOverride});

  @override
  State<CosmosViewportPage> createState() => _CosmosViewportPageState();
}

class _CosmosViewportPageState extends State<CosmosViewportPage>
    with SingleTickerProviderStateMixin {
  static const String _kVimiumAlphabet = 'ASDFJKLGHERUIOWCVNMB';

  late final CosmosDataSource _dataSource;
  final Camera2D _camera = Camera2D(zoom: 0.68);
  final CosmosRenderScratch _scratch = CosmosRenderScratch();
  final FocusNode _navFocus = FocusNode();
  final FocusNode _captureFocus = FocusNode();
  final FocusNode _searchFocus = FocusNode();
  final TextEditingController _searchController = TextEditingController();

  CosmosFrameView? _frame;
  CosmosShaderAssets? _shaders;
  StarDocumentModel? _selectedDoc;
  Ticker? _ticker;

  Duration _lastElapsed = Duration.zero;
  double _elapsedSeconds = 0.0;
  double _fps = 120.0;
  double _hudUpdateAccumSec = 0.0;
  double _remoteSyncAccumSec = 0.0;
  double _displayFps = 120.0;
  double _displayQueryMs = 0.0;
  int _repaintEpoch = 0;

  double _gestureStartZoom = 0.68;
  Offset? _lastFocalPoint;
  Offset? _scaleStartFocal;
  int? _draggingStarId;
  bool _dragMoved = false;

  bool _animatingCamera = false;
  Offset _targetPan = Offset.zero;
  double _targetZoom = 0.68;

  bool _telemetryExpanded = false;
  bool _hoveringNode = false;

  // Slice 4: `/` Instant Search Warp state
  bool _searchMode = false;
  List<SearchHitItem> _searchHits = const <SearchHitItem>[];
  int _selectedSearchIndex = 0;

  // Slice 4: Vimium 2-char Jump Hint state (`f` in nav mode)
  bool _vimiumActive = false;
  List<VimiumHintOverlay> _vimiumHints = const <VimiumHintOverlay>[];
  String _vimiumPrefix = '';
  Size _lastViewportSize = const Size(1280, 800);

  @override
  void initState() {
    super.initState();
    _dataSource = widget.dataSourceOverride ?? createCosmosDataSource();
    _bootCosmos();
    _ticker = createTicker(_onTick)..start();
  }

  static Future<void>? _fontsPreloadFuture;

  static Future<void> _ensureBundledFontsLoaded() {
    return _fontsPreloadFuture ??= () async {
      try {
        final FontLoader monoLoader = FontLoader(EnumaTokens.monoFont)
          ..addFont(rootBundle.load('assets/fonts/JetBrainsMono-Regular.ttf'));
        final FontLoader krLoader = FontLoader(EnumaTokens.koreanFont)
          ..addFont(rootBundle.load('assets/fonts/IBMPlexSansKR-Regular.ttf'));
        await Future.wait<void>(<Future<void>>[
          monoLoader.load(),
          krLoader.load(),
        ]);
      } catch (_) {
        // Headless unit test environments without binary asset bundle ignore safely.
      }
    }();
  }

  double _overviewZoomForCount(int count, {bool isMobile = false}) {
    if (count > 500) {
      return isMobile ? 0.26 : 0.34;
    }
    return isMobile ? 0.50 : 0.68;
  }

  Future<void> _bootCosmos() async {
    final Future<void> fontFuture = _ensureBundledFontsLoaded();
    final Future<CosmosFrameView> frameFuture = _dataSource.initialize();
    final Future<CosmosShaderAssets> shaderFuture = CosmosShaderAssets.load();

    await fontFuture;
    final CosmosFrameView initialFrame = await frameFuture;
    final CosmosShaderAssets loadedShaders = await shaderFuture;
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
    setState(() {
      _frame = initialFrame;
      _shaders = loadedShaders;
      _camera.zoom = fitZoom;
      _targetZoom = fitZoom;
      _displayQueryMs = initialFrame.lastQueryMs > 0
          ? initialFrame.lastQueryMs
          : initialFrame.lastTickMs;
      _repaintEpoch++;
    });
  }

  void _onTick(Duration elapsed) {
    final double dtSec = _lastElapsed == Duration.zero
        ? (1.0 / 120.0)
        : (elapsed - _lastElapsed).inMicroseconds / 1000000.0;
    _lastElapsed = elapsed;
    _elapsedSeconds = elapsed.inMicroseconds / 1000000.0;

    if (dtSec > 0.0005 && dtSec < 0.5) {
      final double instantFps = 1.0 / dtSec;
      _fps = _fps * 0.90 + instantFps * 0.10;
    }

    bool needsPaint = false;

    if (_animatingCamera) {
      _camera.lerpTowards(
        targetPan: _targetPan,
        targetZoom: _targetZoom,
        t: (dtSec * 11.0).clamp(0.08, 0.35),
      );
      if ((_camera.pan - _targetPan).distance < 0.6 &&
          (_camera.zoom - _targetZoom).abs() < 0.002) {
        _camera.pan = _targetPan;
        _camera.zoom = _targetZoom;
        _animatingCamera = false;
      }
      needsPaint = true;
    }

    if (_frame != null) {
      final double phase = elapsed.inMilliseconds * 0.0018;
      _frame = _dataSource.stepTick(phase);
      needsPaint = true;

      if (_frame!.physicsActive && _draggingStarId == null) {
        _remoteSyncAccumSec += dtSec;
        if (_remoteSyncAccumSec >= 0.05) {
          _remoteSyncAccumSec = 0.0;
          _pollRemotePhysics();
        }
      } else {
        _remoteSyncAccumSec = 0.0;
      }
    }

    _hudUpdateAccumSec += dtSec;
    if (_hudUpdateAccumSec >= 0.22) {
      _hudUpdateAccumSec = 0.0;
      _displayFps = _fps.clamp(1.0, 240.0);
      final CosmosFrameView? f = _frame;
      if (f != null) {
        _displayQueryMs = f.lastQueryMs > 0 ? f.lastQueryMs : f.lastTickMs;
      }
      needsPaint = true;
    }

    if (needsPaint && mounted) {
      setState(() {
        _repaintEpoch++;
      });
    }
  }

  Future<void> _pollRemotePhysics() async {
    final CosmosFrameView synced = await _dataSource.syncRemoteIfActive();
    if (!mounted) {
      return;
    }
    setState(() {
      _frame = synced;
      _repaintEpoch++;
    });
  }

  void _flyToWorld(double wx, double wy, {double? minZoom}) {
    final double nextZoom = minZoom != null
        ? math.max(_camera.zoom, minZoom)
        : _camera.zoom;
    setState(() {
      _targetZoom = nextZoom;
      _targetPan = Offset(-wx * nextZoom, -wy * nextZoom);
      _animatingCamera = true;
      _repaintEpoch++;
    });
  }

  void _triggerZoomReset() {
    final bool isMobile = MediaQuery.sizeOf(context).width < 700.0;
    final double overview = _overviewZoomForCount(
      _frame?.starCount ?? 12,
      isMobile: isMobile,
    );
    setState(() {
      _targetPan = Offset.zero;
      _targetZoom = overview;
      _animatingCamera = true;
      _repaintEpoch++;
    });
  }

  Future<void> _handleIgniteThought(String rawText, int? colorRgb) async {
    final (CosmosFrameView nextFrame, StarDocumentModel createdDoc) =
        await _dataSource.captureStar(rawText, colorRgb: colorRgb);
    if (!mounted) {
      return;
    }
    setState(() {
      _frame = nextFrame;
      _displayQueryMs = nextFrame.lastQueryMs;
      if (createdDoc.isDocument) {
        _selectedDoc = createdDoc;
      }
      _repaintEpoch++;
    });
    _flyToWorld(createdDoc.posX, createdDoc.posY, minZoom: 0.76);
  }

  Future<void> _handleChangeNodeColor(int starId, int? colorRgb) async {
    final (CosmosFrameView nextFrame, StarDocumentModel updatedDoc) =
        await _dataSource.setStarColor(starId, colorRgb);
    if (!mounted) {
      return;
    }
    setState(() {
      _frame = nextFrame;
      _selectedDoc = updatedDoc;
      _displayQueryMs = nextFrame.lastQueryMs;
      _repaintEpoch++;
    });
  }

  Future<void> _handleUpdateDocument(int starId, String updatedBody) async {
    final (CosmosFrameView nextFrame, StarDocumentModel updatedDoc) =
        await _dataSource.updateStar(starId, updatedBody);
    if (!mounted) {
      return;
    }
    setState(() {
      _frame = nextFrame;
      _selectedDoc = updatedDoc;
      _displayQueryMs = nextFrame.lastQueryMs;
      _repaintEpoch++;
    });
  }

  Future<void> _handleDeleteStar(int starId) async {
    final CosmosFrameView nextFrame = await _dataSource.deleteStar(starId);
    if (!mounted) {
      return;
    }
    setState(() {
      _frame = nextFrame;
      _selectedDoc = null;
      _displayQueryMs = nextFrame.lastQueryMs;
      _repaintEpoch++;
    });
  }

  Future<void> _handleSelectStar(int? starId, {bool fly = false}) async {
    final (CosmosFrameView nextFrame, StarDocumentModel? doc) =
        await _dataSource.selectStar(starId);
    if (!mounted) {
      return;
    }
    setState(() {
      _frame = nextFrame;
      _selectedDoc = doc;
      _displayQueryMs = nextFrame.lastQueryMs;
      _repaintEpoch++;
    });
    if (fly && doc != null) {
      _flyToWorld(doc.posX, doc.posY, minZoom: 0.82);
    }
  }

  Future<void> _handleSeed10k() async {
    final CosmosFrameView seeded =
        await _dataSource.seedBenchmarkStars(10000);
    if (!mounted) {
      return;
    }
    setState(() {
      _frame = seeded;
      _selectedDoc = null;
      _searchMode = false;
      _searchHits = const <SearchHitItem>[];
      _vimiumActive = false;
      _vimiumHints = const <VimiumHintOverlay>[];
      _targetPan = Offset.zero;
      _targetZoom = 0.34;
      _animatingCamera = true;
      _repaintEpoch++;
    });
  }

  // --- Slice 4: `/` Instant Search Warp ---
  void _openSearchMode() {
    setState(() {
      _vimiumActive = false;
      _vimiumHints = const <VimiumHintOverlay>[];
      _vimiumPrefix = '';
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
    setState(() {
      _searchMode = false;
      _searchHits = const <SearchHitItem>[];
      _selectedSearchIndex = 0;
      _frame = cleared;
      _repaintEpoch++;
    });
    _navFocus.requestFocus();
  }

  Future<void> _handleSearchQueryChanged(String query) async {
    final (CosmosFrameView nextFrame, List<SearchHitItem> hits) =
        await _dataSource.applySearchQuery(query);
    if (!mounted) {
      return;
    }
    setState(() {
      _frame = nextFrame;
      _searchHits = hits;
      _selectedSearchIndex = 0;
      _displayQueryMs = nextFrame.lastQueryMs;
      _repaintEpoch++;
    });
    if (hits.isNotEmpty) {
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
    _flyToWorld(item.posX, item.posY, minZoom: 0.76);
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

  // --- Slice 4: Vimium 2-Char Jump Hints (`f` key) ---
  void _enterVimiumJumpMode() {
    final CosmosFrameView? frame = _frame;
    if (frame == null || frame.starCount == 0) {
      return;
    }
    final Rect bounds =
        _camera.visibleWorldRect(_lastViewportSize, screenMargin: -24.0);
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
      if (!bounds.contains(Offset(wx, wy))) {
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
    setState(() {
      _vimiumActive = true;
      _vimiumHints = generated;
      _vimiumPrefix = '';
      _repaintEpoch++;
    });
  }

  void _cancelVimiumMode() {
    setState(() {
      _vimiumActive = false;
      _vimiumHints = const <VimiumHintOverlay>[];
      _vimiumPrefix = '';
      _repaintEpoch++;
    });
  }

  bool _handleVimiumKeystroke(KeyEvent event) {
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _cancelVimiumMode();
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      if (_vimiumPrefix.isNotEmpty) {
        setState(() {
          _vimiumPrefix = '';
          _repaintEpoch++;
        });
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

    final String candidate = '$_vimiumPrefix$letter';
    if (candidate.length == 1) {
      final bool anyStarts = _vimiumHints.any(
        (VimiumHintOverlay h) => h.code.startsWith(candidate),
      );
      if (anyStarts) {
        setState(() {
          _vimiumPrefix = candidate;
          _repaintEpoch++;
        });
      } else {
        _cancelVimiumMode();
      }
      return true;
    }

    VimiumHintOverlay? match;
    for (final VimiumHintOverlay h in _vimiumHints) {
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
    final CosmosFrameView? frame = _frame;
    if (frame == null || frame.starCount == 0) {
      return null;
    }
    final double cx = viewport.width * 0.5 + _camera.pan.dx;
    final double cy = viewport.height * 0.5 + _camera.pan.dy;
    final double zoom = _camera.zoom;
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
      final double sx = cx + stars[base] * zoom;
      final double sy = cy + stars[base + 1] * zoom;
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
      if (_searchMode) {
        _closeSearchMode();
      }
      _captureFocus.requestFocus();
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

    if (_captureFocus.hasFocus || _searchFocus.hasFocus) {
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

    if (event.logicalKey == LogicalKeyboardKey.keyF) {
      _enterVimiumJumpMode();
      return KeyEventResult.handled;
    }

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_searchMode) {
        _closeSearchMode();
        return KeyEventResult.handled;
      }
      if (_selectedDoc != null) {
        _handleSelectStar(null);
        return KeyEventResult.handled;
      }
    }
    if (event.logicalKey == LogicalKeyboardKey.space) {
      _triggerZoomReset();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyI ||
        event.logicalKey == LogicalKeyboardKey.enter) {
      _captureFocus.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _navFocus.dispose();
    _captureFocus.dispose();
    _searchFocus.dispose();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final CosmosFrameView? frame = _frame;
    final double keyboardInset = MediaQuery.viewInsetsOf(context).bottom;

    return Scaffold(
      backgroundColor: EnumaTokens.voidBlack,
      resizeToAvoidBottomInset: false,
      body: Focus(
        focusNode: _navFocus,
        onKeyEvent: _handleGlobalNavKey,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final Size viewport = Size(
              constraints.maxWidth,
              constraints.maxHeight,
            );
            _lastViewportSize = viewport;
            final bool isMobile = viewport.width < 700.0;

            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                // 1. Single-Pass GPU Cosmos Canvas (with Interactive Node Dragging + Pan/Zoom)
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
                    onPointerSignal: (PointerSignalEvent signal) {
                      if (signal is PointerScrollEvent) {
                        _animatingCamera = false;
                        final double zoomFactor =
                            math.exp(-signal.scrollDelta.dy * 0.0018);
                        setState(() {
                          _camera.zoomAt(
                            focalScreenPoint: signal.localPosition,
                            viewport: viewport,
                            nextZoom: _camera.zoom * zoomFactor,
                          );
                          _repaintEpoch++;
                        });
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
                          FocusScope.of(context).unfocus();
                          _navFocus.requestFocus();
                          if (_searchMode) {
                            _searchController.clear();
                            _dataSource.applySearchQuery('').then((_) {
                              if (mounted) {
                                setState(() {
                                  _searchMode = false;
                                  _searchHits = const <SearchHitItem>[];
                                });
                              }
                              _handleSelectStar(hitId, fly: true);
                            });
                          } else {
                            _handleSelectStar(hitId, fly: true);
                          }
                        } else {
                          if (isMobile && _captureFocus.hasFocus) {
                            _captureFocus.unfocus();
                          } else if (_selectedDoc != null) {
                            _handleSelectStar(null);
                          }
                        }
                      },
                      onDoubleTap: _triggerZoomReset,
                      onScaleStart: (ScaleStartDetails details) {
                        _animatingCamera = false;
                        _gestureStartZoom = _camera.zoom;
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
                            setState(() {
                              _repaintEpoch++;
                            });
                          }
                          return;
                        }

                        setState(() {
                          _camera.panBy(panDelta);
                          if ((details.scale - 1.0).abs() > 1e-4) {
                            _camera.zoomAt(
                              focalScreenPoint: focal,
                              viewport: viewport,
                              nextZoom: _gestureStartZoom * details.scale,
                            );
                          }
                          _repaintEpoch++;
                        });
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
                              setState(() {
                                _frame = settled;
                                _repaintEpoch++;
                              });
                            }
                          } else {
                            await _handleSelectStar(draggedId, fly: true);
                          }
                        }
                      },
                      child: frame == null
                          ? const ColoredBox(color: EnumaTokens.voidBlack)
                          : CustomPaint(
                              key:
                                  const ValueKey<String>('enuma-cosmos-canvas'),
                              painter: CosmosCustomPainter(
                                frame: frame,
                                camera: _camera,
                                shaders: _shaders,
                                scratch: _scratch,
                                elapsedSeconds: _elapsedSeconds,
                                repaintEpoch: _repaintEpoch,
                                vimiumHints: _vimiumHints,
                                vimiumPrefix: _vimiumPrefix,
                              ),
                              size: viewport,
                            ),
                    ),
                  ),
                ),

                // 2. Subtle Top-Right Rounded Telemetry HUD + `/ 검색` Trigger Pill
                SafeArea(
                  child: Align(
                    alignment: Alignment.topRight,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 10.0, right: 12.0),
                      child: TelemetryHud(
                        starCount: frame?.starCount ?? 0,
                        synapseCount: frame?.synapseCount ?? 0,
                        queryMs: _displayQueryMs,
                        fps: _displayFps,
                        expanded: _telemetryExpanded,
                        searchActive: _searchMode,
                        onToggle: () {
                          setState(() {
                            _telemetryExpanded = !_telemetryExpanded;
                          });
                        },
                        onOpenSearch: () {
                          if (_searchMode) {
                            _closeSearchMode();
                          } else {
                            _openSearchMode();
                          }
                        },
                        onSeed10k: _handleSeed10k,
                      ),
                    ),
                  ),
                ),

                // 2B. Vimium Jump Hint Mode Rounded Status Pill
                if (_vimiumActive)
                  SafeArea(
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 10.0, left: 14.0),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12.0,
                            vertical: 5.5,
                          ),
                          decoration: BoxDecoration(
                            color: EnumaTokens.hudElevated,
                            borderRadius:
                                BorderRadius.circular(EnumaTokens.pillRadius),
                            border: Border.all(
                              color: const Color(0x99F59E0B),
                              width: 1.0,
                            ),
                          ),
                          child: Text(
                            _vimiumPrefix.isEmpty
                                ? 'JUMP · 두 글자 코드 입력 (ESC 취소)'
                                : 'JUMP [ $_vimiumPrefix _ ]',
                            style: const TextStyle(
                              color: EnumaTokens.starGold,
                              fontFamily: EnumaTokens.monoFont,
                              fontFamilyFallback: EnumaTokens.monoFallback,
                              fontSize: 11.0,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                // 3A. `/` Instant Search Warp Bar (Top-Center Rounded Capsule)
                if (_searchMode)
                  SafeArea(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: Padding(
                        padding: EdgeInsets.only(
                          top: isMobile ? 46.0 : 40.0,
                          left: 14.0,
                          right: 14.0,
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 580.0),
                          child: SearchWarpBar(
                            controller: _searchController,
                            focusNode: _searchFocus,
                            hits: _searchHits,
                            selectedIndex: _selectedSearchIndex,
                            queryMs: _displayQueryMs,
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

                // 3B. Desktop Top-Center Auto-Expanding Rounded Quick Capture HUD
                if (!isMobile && !_searchMode)
                  SafeArea(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: Padding(
                        padding: const EdgeInsets.only(
                          top: 40.0,
                          left: 20.0,
                          right: 20.0,
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 560.0),
                          child: QuickCaptureBar(
                            focusNode: _captureFocus,
                            isMobileLayout: false,
                            constellations: frame?.constellations ??
                                const <ConstellationItem>[],
                            onIgnite: _handleIgniteThought,
                            onEscapeToNav: () {
                              _captureFocus.unfocus();
                              _navFocus.requestFocus();
                            },
                          ),
                        ),
                      ),
                    ),
                  ),

                // 4. Rounded Star Document Reader / Live Color Picker / Editor / Delete Sheet
                if (_selectedDoc != null)
                  isMobile
                      ? Positioned(
                          left: 10.0,
                          right: 10.0,
                          bottom: math.max(12.0, keyboardInset + 8.0),
                          height: viewport.height * 0.58,
                          child: SafeArea(
                            top: false,
                            child: StarDocumentSheet(
                              key: const ValueKey<String>(
                                'enuma-document-sheet',
                              ),
                              document: _selectedDoc!,
                              isMobileLayout: true,
                              onClose: () => _handleSelectStar(null),
                              onSave: _handleUpdateDocument,
                              onColorChange: _handleChangeNodeColor,
                              onDelete: _handleDeleteStar,
                              onJumpToStar: (int id) =>
                                  _handleSelectStar(id, fly: true),
                            ),
                          ),
                        )
                      : SafeArea(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: Padding(
                              padding: const EdgeInsets.only(
                                top: 48.0,
                                right: 14.0,
                                bottom: 14.0,
                              ),
                              child: SizedBox(
                                width: 440.0,
                                child: StarDocumentSheet(
                                  key: const ValueKey<String>(
                                    'enuma-document-sheet',
                                  ),
                                  document: _selectedDoc!,
                                  isMobileLayout: false,
                                  onClose: () => _handleSelectStar(null),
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

                // 5. Mobile Bottom Thumb Dock Rounded Quick Capture
                if (isMobile && _selectedDoc == null && !_searchMode)
                  Positioned(
                    left: 12.0,
                    right: 12.0,
                    bottom: keyboardInset > 0 ? keyboardInset + 8.0 : 12.0,
                    child: SafeArea(
                      top: false,
                      bottom: keyboardInset == 0,
                      child: QuickCaptureBar(
                        focusNode: _captureFocus,
                        isMobileLayout: true,
                        constellations: frame?.constellations ??
                            const <ConstellationItem>[],
                        onIgnite: _handleIgniteThought,
                        onEscapeToNav: () {
                          _captureFocus.unfocus();
                        },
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
