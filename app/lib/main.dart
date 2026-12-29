import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'src/canvas/camera_2d.dart';
import 'src/canvas/cosmos_painter.dart';
import 'src/canvas/star_atlas_baker.dart';
import 'src/datasource/cosmos_models.dart';
import 'src/datasource/cosmos_source.dart';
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
  late final CosmosDataSource _dataSource;
  final Camera2D _camera = Camera2D();
  final CosmosRenderScratch _scratch = CosmosRenderScratch();
  final FocusNode _keyboardFocus = FocusNode();

  CosmosFrameView? _frame;
  CosmosShaderAssets? _shaders;
  Ticker? _ticker;

  Duration _lastElapsed = Duration.zero;
  double _fps = 120.0;
  double _hudUpdateAccumSec = 0.0;
  double _displayFps = 120.0;
  double _displayTickMs = 0.0;
  int _repaintEpoch = 0;

  double _gestureStartZoom = Camera2D.defaultZoom;
  Offset? _lastFocalPoint;
  bool _resettingCamera = false;
  bool _telemetryExpanded = true;

  @override
  void initState() {
    super.initState();
    _dataSource = widget.dataSourceOverride ?? createCosmosDataSource();
    _bootCosmos();
    _ticker = createTicker(_onTick)..start();
  }

  Future<void> _bootCosmos() async {
    final Future<CosmosFrameView> frameFuture =
        _dataSource.initialize(starCount: 10000);
    final Future<CosmosShaderAssets> shaderFuture = CosmosShaderAssets.load();

    final CosmosFrameView initialFrame = await frameFuture;
    final CosmosShaderAssets loadedShaders = await shaderFuture;
    if (!mounted) {
      return;
    }
    setState(() {
      _frame = initialFrame;
      _shaders = loadedShaders;
      _displayTickMs = initialFrame.lastTickMs;
      _repaintEpoch++;
    });
  }

  void _onTick(Duration elapsed) {
    final double dtSec = _lastElapsed == Duration.zero
        ? (1.0 / 120.0)
        : (elapsed - _lastElapsed).inMicroseconds / 1000000.0;
    _lastElapsed = elapsed;

    if (dtSec > 0.0005 && dtSec < 0.5) {
      final double instantFps = 1.0 / dtSec;
      _fps = _fps * 0.90 + instantFps * 0.10;
    }

    bool needsPaint = false;

    if (_resettingCamera) {
      _camera.lerpTowards(
        targetPan: Offset.zero,
        targetZoom: Camera2D.defaultZoom,
        t: (dtSec * 11.0).clamp(0.08, 0.35),
      );
      if (_camera.pan.distance < 0.5 &&
          (_camera.zoom - Camera2D.defaultZoom).abs() < 0.002) {
        _camera.pan = Offset.zero;
        _camera.zoom = Camera2D.defaultZoom;
        _resettingCamera = false;
      }
      needsPaint = true;
    }

    if (_frame != null) {
      final double phase = elapsed.inMilliseconds * 0.0018;
      _frame = _dataSource.stepTick(phase);
      needsPaint = true;
    }

    _hudUpdateAccumSec += dtSec;
    if (_hudUpdateAccumSec >= 0.20) {
      _hudUpdateAccumSec = 0.0;
      _displayFps = _fps.clamp(1.0, 240.0);
      _displayTickMs = _frame?.lastTickMs ?? 0.0;
      needsPaint = true;
    }

    if (needsPaint && mounted) {
      setState(() {
        _repaintEpoch++;
      });
    }
  }

  void _triggerZoomReset() {
    setState(() {
      _resettingCamera = true;
      _repaintEpoch++;
    });
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.space) {
      _triggerZoomReset();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.f3) {
      setState(() {
        _telemetryExpanded = !_telemetryExpanded;
      });
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _keyboardFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final CosmosFrameView? frame = _frame;

    return Scaffold(
      backgroundColor: EnumaTokens.voidBlack,
      body: Focus(
        focusNode: _keyboardFocus,
        autofocus: true,
        onKeyEvent: _handleKeyEvent,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final Size viewport = Size(
              constraints.maxWidth,
              constraints.maxHeight,
            );
            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerSignal: (PointerSignalEvent signal) {
                    if (signal is PointerScrollEvent) {
                      _resettingCamera = false;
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
                    onDoubleTap: _triggerZoomReset,
                    onScaleStart: (ScaleStartDetails details) {
                      _resettingCamera = false;
                      _gestureStartZoom = _camera.zoom;
                      _lastFocalPoint = details.localFocalPoint;
                    },
                    onScaleUpdate: (ScaleUpdateDetails details) {
                      final Offset focal = details.localFocalPoint;
                      final Offset prevFocal = _lastFocalPoint ?? focal;
                      final Offset panDelta = focal - prevFocal;
                      _lastFocalPoint = focal;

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
                    child: frame == null
                        ? const ColoredBox(color: EnumaTokens.voidBlack)
                        : CustomPaint(
                            key: const ValueKey<String>('enuma-cosmos-canvas'),
                            painter: CosmosCustomPainter(
                              frame: frame,
                              camera: _camera,
                              shaders: _shaders,
                              scratch: _scratch,
                              repaintEpoch: _repaintEpoch,
                            ),
                            size: viewport,
                          ),
                  ),
                ),
                SafeArea(
                  child: Align(
                    alignment: Alignment.topRight,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 10.0, right: 12.0),
                      child: TelemetryHud(
                        starCount: frame?.starCount ?? 0,
                        synapseCount: frame?.synapseCount ?? 0,
                        tickMs: _displayTickMs,
                        fps: _displayFps,
                        expanded: _telemetryExpanded,
                        onToggle: () {
                          setState(() {
                            _telemetryExpanded = !_telemetryExpanded;
                          });
                        },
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
