import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'splash_scene.dart';
import 'splash_spec.dart';

/// Splash from one 3D-rendered picture: you sit in the cabin, clouds drift past the window, a paper plane
/// floats on the air outside it, the cabin sways a little and the layers of the picture move at
/// their own depth, like a video; when the data is ready the paper plane flies off behind the
/// window frame and the splash dissolves into the home, which is already there under it (no zoom).
/// The brand stays still.
///
/// ```dart
/// class _AppState extends State<App> {
///   // Once, in the state: a future made in build() would be a new one on every rebuild.
///   late final Future<void> _ready = homeRepository.warmUp(); // completes when the home can show
///
///   @override
///   Widget build(BuildContext context) =>
///       PlaneSplash(ready: _ready, child: const HomeScreen()); // home built under the splash
/// }
/// ```
///
/// * Frame 0 is the launch screen; all motion starts from rest.
/// * The outro never starts before [SplashSpec.intro]; then it waits for [ready] for as long as needed
///   (nothing is added for a long load: the clouds keep drifting, the paper plane keeps floating).
/// * An error in [ready] also ends the splash: the home shows its own error state.
/// * The home should set its own system bar style (an `AnnotatedRegion`): the splash's last one,
///   light icons over transparent bars, otherwise stays.
/// * The home's `autofocus` lands as usual (keys pressed while the scene covers it do not reach
///   it, except through the home's own `Shortcuts`); a text field that would open the keyboard over the
///   scene should rather be focused in [onFinished].
/// * With reduced motion (iOS Reduce Motion, Android «Remove animations») nothing moves: the
///   splash fades.
class PlaneSplash extends StatefulWidget {
  const PlaneSplash({
    super.key,
    required this.ready,
    required this.child,
    this.onFinished,
    this.retainScene = false,
    this.debugTime,
    this.debugReadyAt,
  });

  final Future<void> ready;
  final Widget child;
  final VoidCallback? onFinished;

  /// Keep the decoded layers after the splash (for replaying it); otherwise they are freed.
  final bool retainScene;

  /// Freezes the scene at this many seconds after start: storyboards, screenshots, launch image.
  final double? debugTime;

  /// With [debugTime]: when the data arrived, seconds after start.
  final double? debugReadyAt;

  /// The painted scene, while the splash is on screen (tests, screenshots).
  static const Key sceneKey = ValueKey('plane-splash-scene');

  @override
  State<PlaneSplash> createState() => _PlaneSplashState();
}

double _s(Duration d) => d.inMicroseconds / 1e6;

class _PlaneSplashState extends State<PlaneSplash> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_onTick);
  final ValueNotifier<double> _time = ValueNotifier(0);
  Duration _lastTick = Duration.zero;
  SplashScene? _scene;
  double? _readyAt;
  bool _done = false;
  bool _reduced = false;
  bool _deferredFirstFrame = false;
  bool _usingScene = false;

  /// The layers are decoded (or failed to): the clock may run.
  bool _sceneSettled = false;

  /// Reduced motion as it was when the outro began: a toggle mid-outro (iOS Accessibility
  /// Shortcut) must not rescale it into a jump.
  bool? _outroReduced;
  bool get _modeReduced => _outroReduced ?? _reduced;

  bool get _frozen => widget.debugTime != null;

  @override
  void initState() {
    super.initState();
    if (_frozen) {
      _time.value = widget.debugTime!;
      _readyAt = widget.debugReadyAt;
    }
    _listen(widget.ready);

    _usingScene = true;
    final loading = SplashScene.use(retain: widget.retainScene);
    _scene = SplashScene.current;
    if (_scene != null) {
      _sceneSettled = true;
      _syncClock();
      return;
    }
    // Frame 0 must be the whole picture, so the hand-off from the launch screen is invisible:
    // hold the first frame until the layers are decoded.
    final binding = WidgetsBinding.instance;
    if (!binding.firstFrameRasterized) {
      binding.deferFirstFrame();
      _deferredFirstFrame = true;
    }
    _awaitScene(loading);
  }

  @override
  void didUpdateWidget(PlaneSplash old) {
    super.didUpdateWidget(old);
    if (!identical(old.ready, widget.ready)) _listen(widget.ready);
  }

  /// Only the current [PlaneSplash.ready] counts: a replaced future is ignored. Every future
  /// gets an error handler, so none of them fails as an uncaught error.
  void _listen(Future<void> ready) {
    void mark() {
      if (!mounted || _frozen || _readyAt != null || !identical(ready, widget.ready)) return;
      _readyAt = _time.value;
      _syncClock();
    }

    ready.then((_) => mark(), onError: (Object _) => mark());
  }

  Future<void> _awaitScene(Future<SplashScene> loading) async {
    try {
      final scene = await loading;
      if (mounted) setState(() => _scene = scene);
    } catch (error, stack) {
      FlutterError.reportError(FlutterErrorDetails(exception: error, stack: stack, library: 'plane splash'));
      // No art: go straight to the home rather than hang on the launch screen.
      if (mounted && !_done) _finish();
    } finally {
      _allowFirstFrame();
      _sceneSettled = true;
      if (mounted) _syncClock();
    }
  }

  void _allowFirstFrame() {
    if (!_deferredFirstFrame) return;
    _deferredFirstFrame = false;
    WidgetsBinding.instance.allowFirstFrame();
  }

  /// Keys pressed while the scene covers the home go no further (the OS still gets volume etc.).
  static KeyEventResult _ignoreKeys(FocusNode node, KeyEvent event) => KeyEventResult.skipRemainingHandlers;

  /// Runs the clock while something can move. With reduced motion nothing does until the data is
  /// ready (after the intro), so the clock sleeps then instead of repainting a still frame.
  void _syncClock() {
    final idle = _reduced && _readyAt == null && _time.value >= _s(SplashSpec.intro);
    final run = _sceneSettled && !_frozen && !_done && !idle;
    if (run && !_ticker.isActive) {
      _lastTick = Duration.zero; // a (re)started ticker counts from zero
      _ticker.start();
    } else if (!run && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _releaseScene() {
    if (!_usingScene) return;
    _usingScene = false;
    SplashScene.unuse();
  }

  double? get _outroStart {
    final ready = _readyAt;
    if (ready == null) return null;
    return math.max(ready, _s(SplashSpec.intro));
  }

  /// The plane sets off at the outro's start; the fade follows [SplashSpec.fadeDelay] later.
  double get _outroLength => _modeReduced ? _s(SplashSpec.reducedFade) : _s(SplashSpec.fadeDelay) + _s(SplashSpec.fade);

  /// The clock adds up frame steps, each at most [_maxStep]: after the app was in the background
  /// (or a long stall) the scene goes on from where it was instead of jumping ahead.
  static const _maxStep = 0.05;

  void _onTick(Duration elapsed) {
    final step = math.min(_s(elapsed - _lastTick), _maxStep);
    _lastTick = elapsed;
    final start = _outroStart;
    if (start != null && _time.value + step >= start) _outroReduced ??= _reduced;
    _time.value += step;
    if (start != null && _time.value >= start + _outroLength) {
      _finish();
    } else {
      _syncClock();
    }
  }

  void _finish() {
    if (_ticker.isActive) _ticker.stop();
    setState(() => _done = true);
    // Give the pictures back once the frame without the scene is built.
    SchedulerBinding.instance.addPostFrameCallback((_) => _releaseScene());
    widget.onFinished?.call();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // iOS Reduce Motion sets only reduceMotion; Android «Remove animations» disableAnimations.
    _reduced = MediaQuery.disableAnimationsOf(context) || MediaQuery.reduceMotionOf(context);
    _syncClock();
  }

  @override
  void dispose() {
    _allowFirstFrame();
    _releaseScene();
    _ticker.dispose();
    _time.dispose();
    super.dispose();
  }

  /// One tree for the whole life of the splash and after it: the home is never moved to another
  /// parent, so it is built once and keeps its state; it is repainted on its own, not with every
  /// frame of the scene.
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final scene = _scene;
        final rig = scene == null || _done || !size.isFinite || size.isEmpty ? null : _Rig(scene, size);
        return AnimatedBuilder(
          animation: _time,
          child: RepaintBoundary(child: widget.child),
          builder: (context, home) {
            final f = rig?.frame(t: _time.value, outroStart: _outroStart, reduced: _modeReduced);
            // While the scene is up, the home takes no taps, focus or screen reader.
            final blocks = !_done && (f?.blocksInput ?? true);
            // While the scene covers the home completely it stays built and laid out (and keeps
            // its state) but is not painted under it; it is, just before the fade.
            final hidden = !_done && f != null && !f.showHome;
            return Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.hardEdge,
              children: [
                Offstage(
                  offstage: hidden,
                  child: ExcludeSemantics(
                    excluding: blocks,
                    // Tab and arrows do not move into it, and keys pressed while it is covered
                    // stop here (they would reach an autofocused control). Its autofocus still
                    // lands: an ExcludeFocus would drop that request for good.
                    child: Focus(
                      canRequestFocus: false,
                      skipTraversal: true,
                      includeSemantics: false,
                      descendantsAreTraversable: !blocks,
                      onKeyEvent: blocks ? _ignoreKeys : null,
                      child: home!,
                    ),
                  ),
                ),
                if (!_done) Positioned.fill(child: f == null ? _wall() : _overlay(f)),
              ],
            );
          },
        );
      },
    );
  }

  /// Until the layers are decoded (only seen when the splash starts after the app is running).
  Widget _wall() => const AbsorbPointer(child: ColoredBox(color: SplashSpec.wall));

  Widget _overlay(_Frame f) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: f.lightStatusBar ? _lightBars : _darkBars,
      // Taps are swallowed until the home is mostly visible, then go to it.
      child: IgnorePointer(
        ignoring: !f.blocksInput,
        child: AbsorbPointer(
          // Once the home takes touches, the screen reader moves to it too.
          child: ExcludeSemantics(
            excluding: !f.blocksInput,
            child: Semantics(
              label: 'Mtravel. Загрузка',
              // One layer for the whole scene: the frame keeps covering the sky's edge as it fades.
              child: Opacity(
                opacity: f.splashOpacity,
                child: CustomPaint(key: PlaneSplash.sceneKey, painter: _ScenePainter(f.draws), size: Size.infinite),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Android: the stock styles paint the navigation bar black, and up to Android 14 the activity
/// keeps a 25 % black band under the status bar; the scene runs edge to edge under both.
final _lightBars = SystemUiOverlayStyle.light.copyWith(
  statusBarColor: const Color(0x00000000),
  systemStatusBarContrastEnforced: false,
  systemNavigationBarColor: const Color(0x00000000),
  systemNavigationBarContrastEnforced: false,
);
final _darkBars = SystemUiOverlayStyle.dark.copyWith(
  statusBarColor: const Color(0x00000000),
  systemStatusBarContrastEnforced: false,
  systemNavigationBarColor: const Color(0x00000000),
  systemNavigationBarContrastEnforced: false,
);

/// Screen geometry that does not change over time: how the art covers this screen, where the
/// window is, where the brand goes.
class _Rig {
  factory _Rig(SplashScene scene, Size screen) {
    final art = scene.size;
    // The launch picture is frame 0 rendered on [SplashSpec.launchCanvas]; iOS aspect-fills it on
    // every screen. Framing the art and the brand the same way keeps frame 0 equal to it
    // everywhere (SE, Pro Max, iPad).
    final canvas = SplashSpec.launchCanvas;
    final kScreen = math.max(screen.width / canvas.width, screen.height / canvas.height);
    final kCanvas = math.max(canvas.width / art.width, canvas.height / art.height) * SplashSpec.overscan;
    final k = kScreen * kCanvas;
    final offset = Offset((screen.width - art.width * k) / 2, (screen.height - art.height * k) / 2);
    final canvasOffset = Offset(
      (screen.width - canvas.width * kScreen) / 2,
      (screen.height - canvas.height * kScreen) / 2,
    );
    final brand = [
      for (final (_, r) in SplashSpec.brand)
        Rect.fromLTWH(
          canvasOffset.dx + r.left * kScreen,
          canvasOffset.dy + r.top * kScreen,
          r.width * kScreen,
          r.height * kScreen,
        ),
    ];
    final anchor = scene.glass.open.center;
    return _Rig._(scene, k, kCanvas, offset, anchor, offset + anchor * k, brand);
  }

  _Rig._(this.scene, this.k, this.kCanvas, this.offset, this.anchor, this.focus, this.brand);

  final SplashScene scene;

  /// Art pixels → screen points at rest.
  final double k;

  /// Art pixels → points on the launch canvas: speeds given on that canvas look the same on
  /// every screen.
  final double kCanvas;
  final Offset offset;

  /// The middle of the open glass, art pixels: the camera aims here, the far layers scale about it.
  final Offset anchor;

  /// [anchor] on screen at rest.
  final Offset focus;

  /// The brand's pictures on screen, in the order of [SplashSpec.brand]: still, where the launch
  /// picture has them.
  final List<Rect> brand;

  /// The scene at time [t].
  ///
  /// Model: a pinhole camera; the window is at distance 1, layer i at [SplashLayer.depth]. The camera
  /// moves in by `zc` and sideways by `c` (points at the window's distance). The cabin then scales
  /// by `w = 1 / (1 - zc)`; every other layer is placed relative to the cabin, so it shrinks or
  /// grows (sigma) and slides (delta) by exactly what its depth gives.
  _Frame frame({required double t, required double? outroStart, required bool reduced}) {
    final since = outroStart == null ? null : t - outroStart;
    if (reduced) {
      // Nothing moves, the clouds, the paper plane and the home included; the splash fades.
      final p = since == null ? 0.0 : (since / _s(SplashSpec.reducedFade)).clamp(0.0, 1.0);
      final brand = (2 * p).clamp(0.0, 1.0);
      return _frameAt(
        zc: 0,
        c: Offset.zero,
        roll: 0,
        clouds: 0,
        plane: Matrix4.identity(),
        brandFade: brand,
        fade: p,
        showHome: since != null,
        reduced: true,
      );
    }

    const tau = 2 * math.pi;
    // The sway and the slow dolly fade in from rest: both they and their speed start at zero.
    final sway = _damped(t, SplashSpec.swayTau);
    final c =
        Offset(
          SplashSpec.swayX * math.sin(tau * t / SplashSpec.swayXPeriod),
          SplashSpec.swayY * math.sin(tau * t / SplashSpec.swayYPeriod + 0.7),
        ) *
        sway;
    final roll = SplashSpec.rollDeg * math.pi / 180 * math.sin(tau * t / SplashSpec.rollPeriod + 0.9) * sway;
    final zc = SplashSpec.pushDepth * _damped(t, SplashSpec.pushTau);

    // The view's drift (at the sky's depth; nearer clouds scale it up): speed from rest (critically
    // damped), then steady, the outro included.
    const ct = SplashSpec.cloudTau;
    final clouds = SplashSpec.cloudVelocity / kCanvas * (t - 2 * ct + (t + 2 * ct) * math.exp(-t / ct));

    // The paper plane sets off at the outro's start (and never stops: past 1 it keeps its speed);
    // the splash fades a little later, as it goes behind the frame.
    final planeD = since == null ? 0.0 : math.max(0.0, since / _s(SplashSpec.planeOut));
    final p = since == null ? 0.0 : ((since - _s(SplashSpec.fadeDelay)) / _s(SplashSpec.fade)).clamp(0.0, 1.0);
    final brand = since == null ? 0.0 : ((since - _s(SplashSpec.brandFadeDelay)) / _s(SplashSpec.brandFade)).clamp(0.0, 1.0);
    return _frameAt(
      zc: zc,
      c: c,
      roll: roll,
      clouds: clouds,
      plane: _planePose(t, planeD),
      brandFade: brand,
      fade: p,
      showHome: since != null && since >= _s(SplashSpec.fadeDelay) - _s(SplashSpec.homeLead),
    );
  }

  Matrix4 _planePose(double t, double d) {
    final plane = scene.plane;
    return plane == null ? Matrix4.identity() : planePose(plane, t: t, d: d, kCanvas: kCanvas);
  }

  /// [brandFade], [fade]: how far the brand and the whole splash are through their fades, 0..1
  /// (linear time). [reduced]: the brand only fades, the icons turn white earlier.
  _Frame _frameAt({
    required double zc,
    required Offset c,
    required double roll,
    required double clouds,
    required Matrix4 plane,
    required double brandFade,
    required double fade,
    required bool showHome,
    bool reduced = false,
  }) {
    final w = 1 / (1 - zc);
    final g = anchor;

    final cabin = Matrix4.identity()
      ..translateByDouble(focus.dx, focus.dy, 0, 1)
      ..rotateZ(roll)
      ..translateByDouble(-c.dx * w, -c.dy * w, 0, 1)
      ..scaleByDouble(w, w, 1, 1)
      ..translateByDouble(-focus.dx, -focus.dy, 0, 1)
      ..translateByDouble(offset.dx, offset.dy, 0, 1)
      ..scaleByDouble(k, k, 1, 1);

    // A layer at depth z relative to the cabin, about the open glass's middle, in art pixels.
    Matrix4 relative(double z) {
      final d = z - zc;
      final sigma = z * (1 - zc) / d;
      final delta = c * (1 - (1 - zc) / d) / k;
      return Matrix4.identity()
        ..translateByDouble(g.dx + delta.dx, g.dy + delta.dy, 0, 1)
        ..scaleByDouble(sigma, sigma, 1, 1)
        ..translateByDouble(-g.dx, -g.dy, 0, 1);
    }

    final draws = <_Draw>[];
    for (final layer in scene.layers) {
      final z = layer.depth;
      switch (layer.role) {
        case SplashRole.sky || SplashRole.clouds:
          // Far away. The strip repeats sideways, so it can drift for as long as the data loads;
          // nearer clouds drift faster (parallax): [clouds] is the sky's drift.
          final period = layer.period!;
          final drift = clouds * SplashSpec.skyDepth / z;
          final texture = relative(z)..translateByDouble(layer.bbox.left + drift % period, layer.bbox.top, 0, 1);
          final rect = MatrixUtils.transformRect(Matrix4.inverted(texture), scene.glass.bounds.inflate(4));
          draws.add(_SkyDraw(layer.shader, cabin.multiplied(texture), rect));
        case SplashRole.plane:
          // In the sky, in front of the clouds; the cabin covers it outside the glass, so it flies
          // off behind the frame.
          draws.add(_ImageDraw(layer.image, layer.bbox, cabin.multiplied(relative(z)).multiplied(plane)));
        case SplashRole.cabin:
          draws.add(_ImageDraw(layer.image, layer.bbox, cabin));
        case SplashRole.seat:
          draws.add(_ImageDraw(layer.image, layer.bbox, cabin.multiplied(relative(z))));
      }
    }

    // The brand is not in the scene: it stays where the launch screen has it, and leaves first,
    // dissolving into the air (fades, softens, drifts up a touch).
    final e = SplashSpec.brandCurve.transform(brandFade);
    if (e < 1) {
      for (final (i, b) in scene.brand.indexed) {
        final rect = brand[i];
        final points = rect.height / SplashSpec.brand[i].$2.height; // launch-canvas point → screen points
        final rise = !reduced ? SplashSpec.brandRise * e * points : 0.0;
        final m = Matrix4.identity()
          ..translateByDouble(rect.left, rect.top - rise, 0, 1)
          ..scaleByDouble(rect.width / b.width, rect.height / b.height, 1, 1);
        final blur = !reduced ? SplashSpec.brandBlur * e * points : 0.0;
        draws.add(_ImageDraw(b, Offset.zero & Size(b.width.toDouble(), b.height.toDouble()), m, 1 - e, blur));
      }
    }

    return _Frame(
      draws: draws,
      splashOpacity: 1 - SplashSpec.fadeCurve.transform(fade),
      lightStatusBar: fade >= (reduced ? SplashSpec.reducedLightStatusBarFrom : SplashSpec.lightStatusBarFrom),
      blocksInput: fade < SplashSpec.inputFrom,
      showHome: showHome,
    );
  }
}

/// The paper plane's own motion, art pixels about its pivot, before the camera: floating at time
/// [t] (seconds from the start), [d] of the way through its exit (0 = not set off; past 1 it flies
/// on at the speed it had, straight, so it never stops in sight). [kCanvas]: art pixels → launch
/// canvas points, the unit of the spec's distances.
@visibleForTesting
Matrix4 planePose(SplashLayer plane, {required double t, required double d, required double kCanvas}) {
  const tau = 2 * math.pi;
  final heading = plane.heading!;
  final h = Offset(math.cos(heading), math.sin(heading)); // along the nose

  // Floating: from rest, and gone by the time it is well under way.
  final hover = _damped(t, SplashSpec.hoverTau) * (1 - _smoothstep((d / 0.4).clamp(0.0, 1.0)));
  final bob = -SplashSpec.hoverBob * math.sin(tau * t / SplashSpec.hoverBobPeriod); // rises first
  final surge = SplashSpec.hoverSurge * math.sin(tau * t / SplashSpec.hoverSurgePeriod + 1.3);
  // the nose follows the rise and fall a moment late: rising, it lifts (counter-clockwise = −)
  final pitch = -SplashSpec.hoverPitchDeg * math.pi / 180 * math.cos(tau * t / SplashSpec.hoverBobPeriod - 0.5);
  var offset = (Offset(0, bob) + h * surge) * (hover / kCanvas);
  var angle = pitch * hover;
  var scale = 1.0;

  if (d > 0) {
    // Exit: the nose comes up first, the path bends up after it; from rest, a push that builds up
    // and then holds (planeExitSpeed), so it is fastest as it disappears; past d = 1 it keeps that
    // speed.
    final climb = SplashSpec.planeClimbDeg * math.pi / 180;
    final d1 = math.min(d, 1.0);
    var path = Offset.zero;
    const n = 16; // ∫ s'(u)·direction(u) du over [0, d1], midpoints
    for (var i = 0; i < n; i++) {
      final u = d1 * (i + 0.5) / n;
      final phi = heading - climb * _smoothstep(u);
      path += Offset(math.cos(phi), math.sin(phi)) * (planeExitSpeed(u) * d1 / n);
    }
    path += Offset(math.cos(heading - climb), math.sin(heading - climb)) * (planeExitSpeed(1) * (d - d1));
    offset += path * (SplashSpec.planeTravel / kCanvas);
    angle -= climb * _smoothstep((d / 0.5).clamp(0.0, 1.0)); // no kick: its rate starts at zero
    scale = math.max(0.5, 1 - (1 - SplashSpec.planeShrink) * planeExitDistance(d));
  }

  final pivot = plane.pivot!;
  return Matrix4.identity()
    ..translateByDouble(pivot.dx + offset.dx, pivot.dy + offset.dy, 0, 1)
    ..rotateZ(angle)
    ..scaleByDouble(scale, scale, 1, 1)
    ..translateByDouble(-pivot.dx, -pivot.dy, 0, 1);
}

/// How far along its exit the paper plane is at [d] (0..1 over [SplashSpec.planeOut]): 0 → 1, and past
/// 1 on at its last speed. Its acceleration grows from zero (smoothstep) over the first
/// [SplashSpec.planeLaunch] of the exit and then holds: position, speed and acceleration all start at
/// zero, so it is eased into motion with no jolt.
@visibleForTesting
double planeExitDistance(double d) {
  const r = SplashSpec.planeLaunch;
  if (d > 1) return 1 + planeExitSpeed(1) * (d - 1);
  if (d <= r) {
    final x = d / r;
    return _exitPush * r * r * (x * x * x * x / 4 - x * x * x * x * x / 10);
  }
  final u = d - r;
  return _exitPush * (0.15 * r * r + r / 2 * u + u * u / 2);
}

/// The rate of [planeExitDistance] (per unit of d).
@visibleForTesting
double planeExitSpeed(double d) {
  const r = SplashSpec.planeLaunch;
  final u = math.min(d, 1.0);
  if (u <= r) {
    final x = u / r;
    return _exitPush * r * (x * x * x - x * x * x * x / 2);
  }
  return _exitPush * (r / 2 + u - r);
}

/// The held push that takes the exit to exactly 1 at d = 1.
const double _exitPush =
    1 /
    (0.15 * SplashSpec.planeLaunch * SplashSpec.planeLaunch +
        SplashSpec.planeLaunch / 2 * (1 - SplashSpec.planeLaunch) +
        (1 - SplashSpec.planeLaunch) * (1 - SplashSpec.planeLaunch) / 2);

/// `1 − (1 + t/τ)·e^(−t/τ)`: from rest to 1, never overshoots, never stops abruptly.
double _damped(double t, double tau) => 1 - (1 + t / tau) * math.exp(-t / tau);

/// 0 → 1 with zero speed at both ends.
double _smoothstep(double x) => x * x * (3 - 2 * x);

sealed class _Draw {
  const _Draw();
}

/// A picture on its box (art pixels, or the brand's own pixels), through [transform].
class _ImageDraw extends _Draw {
  const _ImageDraw(this.image, this.dst, this.transform, [this.opacity = 1, this.blur = 0]);
  final ui.Image image;
  final Rect dst;
  final Matrix4 transform;
  final double opacity;

  /// Gaussian blur, screen points (sigma); only the brand uses it, a small layer.
  final double blur;
}

/// The sky or a layer of clouds: [shader] (its strip, repeating sideways, rows past its ends held,
/// with alpha for the clouds) over [rect], both in
/// the strip's own pixels; [transform] takes them to the screen. The rect is the glass, a little
/// larger: the cabin covers the rest.
class _SkyDraw extends _Draw {
  const _SkyDraw(this.shader, this.transform, this.rect);
  final Shader shader;
  final Matrix4 transform;
  final Rect rect;
}

class _Frame {
  const _Frame({
    required this.draws,
    required this.splashOpacity,
    required this.lightStatusBar,
    required this.blocksInput,
    required this.showHome,
  });

  final List<_Draw> draws;
  final double splashOpacity;
  final bool lightStatusBar;
  final bool blocksInput;

  /// Paint the home under the scene (it is about to show).
  final bool showHome;
}

class _ScenePainter extends CustomPainter {
  _ScenePainter(this.draws);

  final List<_Draw> draws;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..filterQuality = FilterQuality.medium; // the scene's fade is one layer
    for (final d in draws) {
      canvas.save();
      switch (d) {
        case _ImageDraw():
          final soft = d.blur > 0.01;
          if (soft) {
            // Blur in screen space, on a layer just round the picture: the sigma is in points
            // whatever the picture's own scale, and the layer stays small.
            canvas.saveLayer(
              MatrixUtils.transformRect(d.transform, d.dst).inflate(3 * d.blur),
              Paint()
                ..color = Color.fromRGBO(0, 0, 0, d.opacity)
                ..imageFilter = ui.ImageFilter.blur(sigmaX: d.blur, sigmaY: d.blur, tileMode: TileMode.decal),
            );
          }
          canvas.transform(d.transform.storage);
          paint
            ..shader = null
            ..color = Color.fromRGBO(0, 0, 0, soft ? 1 : d.opacity);
          canvas.drawImageRect(
            d.image,
            Offset.zero & Size(d.image.width.toDouble(), d.image.height.toDouble()),
            d.dst,
            paint,
          );
          if (soft) canvas.restore();
        case _SkyDraw():
          canvas.transform(d.transform.storage);
          paint
            ..color = const Color(0xFF000000)
            ..shader = d.shader;
          canvas.drawRect(d.rect, paint);
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ScenePainter old) => !identical(old.draws, draws);
}
