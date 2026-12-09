import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mtravel_plane_splash/plane_splash/splash_scene.dart';
import 'package:mtravel_plane_splash/plane_splash/plane_splash.dart';
import 'package:mtravel_plane_splash/plane_splash/splash_spec.dart';

const _home = Text('HOME', textDirection: TextDirection.ltr);

bool _splashVisible() => find.byKey(PlaneSplash.sceneKey).evaluate().isNotEmpty;

/// Mounts the splash and lets the layers decode (real async), so its clock starts.
Widget _app(Widget splash, {bool reduced = false, bool reduceMotion = false}) => MediaQuery(
  data: MediaQueryData(
    size: const Size(393, 852),
    devicePixelRatio: 3,
    disableAnimations: reduced,
    reduceMotion: reduceMotion,
  ),
  child: Directionality(textDirection: TextDirection.ltr, child: splash),
);

Future<void> _mount(WidgetTester tester, Widget splash, {bool reduced = false, bool reduceMotion = false}) async {
  tester.view.physicalSize = const Size(393 * 3, 852 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.runAsync(() async {
    await tester.pumpWidget(_app(splash, reduced: reduced, reduceMotion: reduceMotion));
    for (var i = 0; i < 100 && !_splashVisible(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
    }
  });
  await tester.pump();
  expect(_splashVisible(), isTrue, reason: 'the layers decoded and the scene is painted');
}

Duration _ms(num ms) => Duration(microseconds: (ms * 1000).round());

/// Plays [ms] milliseconds frame by frame, as a device does (the splash clock ignores big jumps).
Future<void> _advance(WidgetTester tester, num ms) async {
  var left = ms.toDouble();
  while (left > 0) {
    final step = left < 16 ? left : 16.0;
    await tester.pump(_ms(step));
    left -= step;
  }
}

/// Counts how often its state is created: the home must survive the splash going away.
class _StatefulHome extends StatefulWidget {
  const _StatefulHome(this.created);
  final List<int> created;
  @override
  State<_StatefulHome> createState() => _StatefulHomeState();
}

class _StatefulHomeState extends State<_StatefulHome> {
  @override
  void initState() {
    super.initState();
    widget.created.add(1);
  }

  @override
  Widget build(BuildContext context) => _home;
}

/// What a screen reader can reach now: the labels in the semantics tree.
Set<String> _spoken(WidgetTester tester) {
  final labels = <String>{};
  bool visit(SemanticsNode node) {
    if (node.label.isNotEmpty) labels.add(node.label);
    node.visitChildren(visit);
    return true;
  }

  visit(tester.binding.rootPipelineOwner.semanticsOwner?.rootSemanticsNode ??
      tester.getSemantics(find.byType(PlaneSplash)));
  return labels;
}

/// How opaque the scene is drawn now.
double _sceneOpacity(WidgetTester tester) =>
    tester.widget<Opacity>(find.ancestor(of: find.byKey(PlaneSplash.sceneKey), matching: find.byType(Opacity))).opacity;

void main() {
  setUp(SplashScene.debugReset);
  tearDown(SplashScene.debugReset);

  final intro = SplashSpec.intro.inMilliseconds;
  final lead = SplashSpec.fadeDelay.inMilliseconds; // the paper plane sets off first
  final fade = SplashSpec.fade.inMilliseconds;
  final outro = lead + fade;

  testWidgets('data ready at once: the intro plays, then the outro, then only the home', (tester) async {
    var finished = 0;
    await _mount(
      tester,
      PlaneSplash(ready: Future.value(), retainScene: true, onFinished: () => finished++, child: _home),
    );

    await _advance(tester, intro + outro - 40);
    expect(_splashVisible(), isTrue, reason: 'still fading');
    expect(finished, 0);

    await _advance(tester, 80);
    await tester.pump();
    expect(_splashVisible(), isFalse);
    expect(find.text('HOME'), findsOneWidget);
    expect(finished, 1);
  });

  testWidgets('slow data: the flight goes on with nothing added, then the outro', (tester) async {
    final ready = Completer<void>();
    var finished = false;
    await _mount(
      tester,
      PlaneSplash(ready: ready.future, retainScene: true, onFinished: () => finished = true, child: _home),
    );

    await _advance(tester, 8000);
    expect(_splashVisible(), isTrue);
    expect(
      find.byType(Text, skipOffstage: false),
      findsOneWidget,
      reason: 'no caption or spinner, only the home under the scene',
    );
    expect(find.text('HOME'), findsNothing, reason: 'the scene covers the home: it is not painted under it');

    ready.complete();
    await _advance(tester, 16);
    await _advance(tester, outro + 40);
    await tester.pump();
    expect(_splashVisible(), isFalse);
    expect(finished, isTrue);
  });

  testWidgets('the sky and the clouds are exactly one period wide, so they repeat without a seam', (tester) async {
    await _mount(tester, PlaneSplash(ready: Completer<void>().future, retainScene: true, child: _home));
    final strips = SplashScene.current!.layers.where((l) => l.role == SplashRole.sky || l.role == SplashRole.clouds).toList();
    expect(strips.length, greaterThanOrEqualTo(2), reason: 'the view is cut in depths (tool/split_clouds.py)');
    for (final l in strips) {
      expect(l.period, isNotNull);
      expect(l.image.width, l.period!.round(), reason: l.file);
      expect(l.bbox.width, closeTo(l.period!, 0.5), reason: l.file);
      expect(l.bbox.height, l.image.height.toDouble(), reason: l.file);
    }
  });

  test('the near clouds are nearer than the sky and behind the paper plane: they pass faster than the sky', () {
    final m = SplashScene.parseManifest(File('${SplashSpec.dir}layers.json').readAsStringSync());
    final clouds = m.layers.where((l) => l.role == SplashRole.clouds).toList();
    expect(clouds, isNotEmpty);
    for (final c in clouds) {
      final z = SplashSpec.cloudDepth[c.file];
      expect(z, isNotNull, reason: '${c.file} has a depth in SplashSpec.cloudDepth');
      expect(z, lessThan(SplashSpec.skyDepth), reason: 'nearer than the sky: drifts faster (skyDepth / depth)');
      expect(z, greaterThan(SplashSpec.planeDepth), reason: 'behind the paper plane');
      expect(SplashSpec.skyDepth / z!, inInclusiveRange(1.15, 1.6), reason: 'a little faster, not a different speed');
    }
  });

  testWidgets('an error in ready also ends the splash', (tester) async {
    final ready = Completer<void>();
    await _mount(tester, PlaneSplash(ready: ready.future, retainScene: true, child: _home));
    ready.completeError(StateError('offline'));
    await _advance(tester, intro + outro + 60);
    await tester.pump();
    expect(_splashVisible(), isFalse);
    expect(find.text('HOME'), findsOneWidget);
  });

  testWidgets('reduced motion: the splash only fades, in reducedFade', (tester) async {
    await _mount(tester, PlaneSplash(ready: Future.value(), retainScene: true, child: _home), reduced: true);
    await _advance(tester, intro + SplashSpec.reducedFade.inMilliseconds + 60);
    await tester.pump();
    expect(_splashVisible(), isFalse);
  });

  testWidgets('iOS Reduce Motion (reduceMotion alone) also turns the flight into a fade', (tester) async {
    await _mount(tester, PlaneSplash(ready: Future.value(), retainScene: true, child: _home), reduceMotion: true);
    await _advance(tester, intro + SplashSpec.reducedFade.inMilliseconds / 2);
    expect(_splashVisible(), isTrue);
    expect(_sceneOpacity(tester), lessThan(1), reason: 'fading at once: no plane flight first');
    await _advance(tester, SplashSpec.reducedFade.inMilliseconds / 2 + 60);
    await tester.pump();
    expect(_splashVisible(), isFalse);
  });

  testWidgets('reduced motion, slow data: no frames while nothing moves, then the fade', (tester) async {
    final ready = Completer<void>();
    await _mount(tester, PlaneSplash(ready: ready.future, retainScene: true, child: _home), reduced: true);
    await _advance(tester, intro + 100);
    expect(tester.binding.hasScheduledFrame, isFalse, reason: 'a still frame is not repainted');
    ready.complete();
    await tester.pump();
    await _advance(tester, SplashSpec.reducedFade.inMilliseconds + 60);
    await tester.pump();
    expect(_splashVisible(), isFalse);
  });

  testWidgets('the home is painted just before the fade, not under the flight', (tester) async {
    final ready = Completer<void>();
    await _mount(tester, PlaneSplash(ready: ready.future, retainScene: true, child: _home));
    await _advance(tester, intro + 2000);
    expect(find.text('HOME'), findsNothing);
    expect(find.text('HOME', skipOffstage: false), findsOneWidget, reason: 'built and kept, just not painted');
    ready.complete();
    await _advance(tester, 32);
    expect(find.text('HOME'), findsNothing, reason: 'the plane flies off over a scene that still covers it');
    await _advance(tester, lead - SplashSpec.homeLead.inMilliseconds);
    expect(find.text('HOME'), findsOneWidget, reason: 'painted a moment before it shows');
  });

  for (final reduced in [false, true]) {
    testWidgets('the icons turn white before the splash ends, even at 20 fps${reduced ? ', reduced motion' : ''}', (
      tester,
    ) async {
      await _mount(tester, PlaneSplash(ready: Future.value(), retainScene: true, child: _home), reduced: reduced);
      final bars = find.byWidgetPredicate((w) => w is AnnotatedRegion<SystemUiOverlayStyle>);
      var light = false;
      for (var i = 0; i < 200 && _splashVisible(); i++) {
        final style = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(bars.first).value;
        light |= style.statusBarIconBrightness == Brightness.light;
        await tester.pump(const Duration(milliseconds: 50)); // the clock's largest step
      }
      expect(_splashVisible(), isFalse);
      expect(light, isTrue, reason: 'a frame with white icons was shown before the splash went');
    });
  }

  testWidgets('the screen reader moves to the home when the home takes touches', (tester) async {
    final semantics = tester.ensureSemantics();
    await _mount(tester, PlaneSplash(ready: Future.value(), retainScene: true, child: _home));
    await _advance(tester, intro + lead + fade * 0.3);
    expect(_spoken(tester), {'Mtravel. Загрузка'});
    await _advance(tester, fade * (SplashSpec.inputFrom - 0.3) + 20);
    expect(_splashVisible(), isTrue, reason: 'still fading');
    expect(_spoken(tester), {'HOME'}, reason: 'the home alone, not both at once');
    semantics.dispose();
  });

  testWidgets('reduced motion switched on mid-outro: the outro goes on as it began', (tester) async {
    final splash = PlaneSplash(ready: Future.value(), retainScene: true, child: _home);
    await _mount(tester, splash);
    await _advance(tester, intro + 200);
    await tester.pumpWidget(_app(splash, reduced: true));
    await _advance(tester, outro - 200 - 40);
    expect(_splashVisible(), isTrue, reason: 'not cut short into the quick fade');
    await _advance(tester, 100);
    await tester.pump();
    expect(_splashVisible(), isFalse, reason: 'ends on time');
  });

  testWidgets('reduced motion switched off mid-fade: the fade goes on, it does not jump back', (tester) async {
    final splash = PlaneSplash(ready: Future.value(), retainScene: true, child: _home);
    await _mount(tester, splash, reduced: true);
    final quick = SplashSpec.reducedFade.inMilliseconds;
    await _advance(tester, intro + quick / 2);
    final before = _sceneOpacity(tester);
    expect(before, lessThan(1));
    await tester.pumpWidget(_app(splash)); // the user turns Reduce Motion off
    await _advance(tester, 16);
    expect(_sceneOpacity(tester), lessThan(before), reason: 'still the quick fade, not back to the plane flight');
    await _advance(tester, quick / 2 + 60);
    await tester.pump();
    expect(_splashVisible(), isFalse, reason: 'ends on time');
  });

  testWidgets('autofocus in the home lands although the splash covers it', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await _mount(
      tester,
      PlaneSplash(
        ready: Future.value(),
        retainScene: true,
        child: Focus(focusNode: node, autofocus: true, child: _home),
      ),
    );
    await _advance(tester, intro + outro + 60);
    await tester.pump();
    expect(_splashVisible(), isFalse);
    expect(node.hasFocus, isTrue);
  });

  testWidgets('keys do not reach the home while the scene covers it, and do after', (tester) async {
    var activated = 0;
    final ready = Completer<void>();
    final home = FocusableActionDetector(
      autofocus: true,
      actions: {ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) => activated++)},
      child: const SizedBox.expand(),
    );
    await _mount(
      tester,
      Shortcuts(
        shortcuts: WidgetsApp.defaultShortcuts,
        child: Actions(
          actions: WidgetsApp.defaultActions,
          child: PlaneSplash(ready: ready.future, retainScene: true, child: home),
        ),
      ),
    );
    await _advance(tester, 500);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(activated, 0, reason: 'covered');
    ready.complete();
    await _advance(tester, 16);
    await _advance(tester, intro + outro + 60);
    await tester.pump();
    expect(_splashVisible(), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(activated, 1, reason: 'the home is the app again');
  });

  testWidgets('Tab and arrows do not move focus into the covered home', (tester) async {
    final a = FocusNode(debugLabel: 'a');
    final b = FocusNode(debugLabel: 'b');
    addTearDown(a.dispose);
    addTearDown(b.dispose);
    final home = Column(
      children: [
        Focus(focusNode: a, child: const SizedBox(width: 100, height: 100)),
        Focus(focusNode: b, child: const SizedBox(width: 100, height: 100)),
      ],
    );
    await _mount(
      tester,
      Shortcuts(
        shortcuts: WidgetsApp.defaultShortcuts,
        child: Actions(
          actions: WidgetsApp.defaultActions,
          child: FocusScope(
            autofocus: true,
            child: PlaneSplash(ready: Completer<void>().future, retainScene: true, child: home),
          ),
        ),
      ),
    );
    await _advance(tester, 500);
    for (final key in [LogicalKeyboardKey.tab, LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.tab]) {
      await tester.sendKeyEvent(key);
      await tester.pump();
      expect(a.hasFocus || b.hasFocus, isFalse, reason: '$key');
    }
  });

  testWidgets('the home is built once: it keeps its state when the splash goes away', (tester) async {
    final created = <int>[];
    await _mount(tester, PlaneSplash(ready: Future.value(), retainScene: true, child: _StatefulHome(created)));
    await _advance(tester, intro + outro + 60);
    await tester.pump();
    expect(_splashVisible(), isFalse);
    expect(created.length, 1);
  });

  testWidgets('by default the pictures are freed after the splash, and a new splash decodes them again', (
    tester,
  ) async {
    await _mount(tester, PlaneSplash(ready: Future.value(), child: _home));
    expect(SplashScene.debugUsers, 1);
    await _advance(tester, intro + outro + 60);
    await tester.pump();
    await tester.pump();
    expect(_splashVisible(), isFalse);
    expect(SplashScene.debugUsers, 0);
    expect(SplashScene.current, isNull, reason: 'freed');

    await _mount(tester, PlaneSplash(key: const ValueKey(2), ready: Future.value(), child: _home));
    expect(_splashVisible(), isTrue);
  });

  testWidgets('removed before the layers decode: no share is left and the pictures are freed', (tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: PlaneSplash(ready: Completer<void>().future, child: _home),
        ),
      );
      await tester.pumpWidget(const SizedBox());
      for (var i = 0; i < 100 && SplashScene.current == null && SplashScene.debugUsers > 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await Future<void>.delayed(const Duration(milliseconds: 1500)); // the decode finishes
    });
    expect(tester.takeException(), isNull);
    expect(SplashScene.debugUsers, 0);
    expect(SplashScene.current, isNull);
  });

  testWidgets('the outro: the scene stays whole while the plane flies off, then dissolves; no zoom', (tester) async {
    await _mount(tester, PlaneSplash(ready: Future.value(), retainScene: true, child: _home));
    await _advance(tester, intro + lead - 20);
    expect(_sceneOpacity(tester), 1, reason: 'the plane is still going behind the frame');
    expect(find.text('HOME'), findsOneWidget, reason: 'painted under the scene, ready to show');
    await _advance(tester, 20 + fade / 2);
    expect(_sceneOpacity(tester), closeTo(0.5, 0.1), reason: 'half way, ease-in-out');
    expect(
      find.ancestor(of: find.text('HOME'), matching: find.byType(Transform)),
      findsNothing,
      reason: 'the home is not zoomed or moved: it is just there',
    );
    var last = 1.0;
    for (var i = 0; i < 20 && _splashVisible(); i++) {
      final o = _sceneOpacity(tester);
      expect(o, lessThanOrEqualTo(last), reason: 'never comes back');
      last = o;
      await _advance(tester, 16);
    }
  });

  testWidgets('a new ready future replaces the old one', (tester) async {
    final first = Completer<void>();
    final second = Completer<void>();
    var ready = first.future;
    late StateSetter setReady;
    await _mount(
      tester,
      StatefulBuilder(
        builder: (context, setState) {
          setReady = setState;
          return PlaneSplash(ready: ready, retainScene: true, child: _home);
        },
      ),
    );
    await _advance(tester, intro + 200);
    setReady(() {
      ready = second.future;
    });
    second.complete();
    await _advance(tester, 16);
    await _advance(tester, outro + 60);
    await tester.pump();
    expect(_splashVisible(), isFalse, reason: 'the new future ended it; the old one never completes');
  });

  testWidgets('touches are swallowed while the scene covers the home and reach it in the fade', (tester) async {
    var taps = 0;
    final home = GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => taps++, child: const SizedBox.expand());
    await _mount(tester, PlaneSplash(ready: Future.value(), retainScene: true, child: home));
    await _advance(tester, intro + lead + fade * 0.3);
    await tester.tapAt(const Offset(196, 600));
    expect(taps, 0, reason: 'the scene still covers the home');

    await _advance(tester, fade * (SplashSpec.inputFrom - 0.3) + 20);
    expect(_splashVisible(), isTrue, reason: 'still fading');
    await tester.tapAt(const Offset(196, 600));
    expect(taps, 1, reason: 'the home is mostly visible: it takes the tap');
  });

  test('a manifest the painter could not draw is refused before decoding', () {
    final good = File('${SplashSpec.dir}layers.json').readAsStringSync();
    expect(SplashScene.parseManifest(good).layers.first.period, greaterThan(0));
    for (final bad in [
      good.replaceFirst('"period"', '"periodX"'),
      good.replaceFirst('"role": "cabin"', '"role": "wall"'),
      good.replaceFirst('"role": "cabin"', '"role": "sky"'),
      good.replaceFirst(RegExp(r'"role": "clouds",\s*"bbox": \[[^\]]*\],\s*"period": [0-9.]+'), '"role": "clouds", "bbox": [0, 0, 10, 10], "period": 10'),
      good.replaceFirst('"role": "seat"', '"role": "clouds", "period": 1043'),
      good.replaceFirst(RegExp(r'"openTop": [0-9.]+'), '"openTop": 99999'),
      good.replaceFirst('"pivot"', '"pivotX"'),
      good.replaceFirst(RegExp(r'"heading": [-0-9.]+'), '"heading": "up"'),
      good.replaceFirst(RegExp(r'"pivot": \[\s*[0-9.]+'), '"pivot": [ 99999'),
      good.replaceFirst(RegExp(r'"heading": [-0-9.]+'), '"heading": 1e400'),
      '{}',
    ]) {
      expect(() => SplashScene.parseManifest(bad), throwsFormatException);
    }
    // a second plane, well formed: refused for being a second one
    final second = good.replaceFirst('"role": "seat",', '"role": "plane", "pivot": [700, 1500], "heading": 0,');
    expect(
      () => SplashScene.parseManifest(second),
      throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('one plane at most'))),
    );
    // the plane drawn over the cabin could never go behind the frame
    final m = SplashScene.parseManifest(good);
    final entries = (jsonDecode(good) as Map<String, dynamic>)['layers'] as List<dynamic>;
    final i = m.layers.indexWhere((l) => l.role == SplashRole.plane);
    final j = m.layers.indexWhere((l) => l.role == SplashRole.cabin);
    final swapped = jsonDecode(good) as Map<String, dynamic>;
    swapped['layers'] = [...entries]
      ..[i] = entries[j]
      ..[j] = entries[i];
    expect(
      () => SplashScene.parseManifest(jsonEncode(swapped)),
      throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('under the cabin'))),
    );
  });

  group('the paper plane', () {
    final m = SplashScene.parseManifest(File('${SplashSpec.dir}layers.json').readAsStringSync());
    final entry = m.layers.singleWhere((l) => l.role == SplashRole.plane);
    final plane = SplashLayer(
      file: entry.file,
      role: entry.role,
      image: _NoImage(),
      bbox: entry.bbox,
      depth: SplashSpec.planeDepth,
      pivot: entry.pivot,
      heading: entry.heading,
    );
    final c = SplashSpec.launchCanvas;
    final kCanvas = math.max(c.width / m.size.width, c.height / m.size.height) * SplashSpec.overscan;
    Offset at(Matrix4 pose, Offset p) => MatrixUtils.transformPoint(pose, p);

    test('sits between the clouds and the cabin, nose to the right and a little up', () {
      final lastCloud = m.layers.lastIndexWhere((l) => l.role == SplashRole.sky || l.role == SplashRole.clouds);
      expect(m.layers.indexOf(entry), lastCloud + 1, reason: 'drawn over the clouds, under the cabin (it hides behind the frame)');
      expect(math.cos(entry.heading!), greaterThan(0.9));
      expect(math.sin(entry.heading!), lessThan(0));
      for (final p in [entry.bbox.topLeft, entry.bbox.topRight, entry.bbox.bottomLeft, entry.bbox.bottomRight]) {
        expect(m.glass.opens(p) && p.dy >= m.glass.openTop, isTrue, reason: 'seen whole through the open glass at frame 0: $p');
      }
    });

    test('frame 0 is the picture: it starts from rest', () {
      final p0 = planePose(plane, t: 0, d: 0, kCanvas: kCanvas);
      expect(p0.storage, Matrix4.identity().storage.map((v) => closeTo(v, 1e-9)).toList());
      final p1 = planePose(plane, t: 0.016, d: 0, kCanvas: kCanvas);
      expect((at(p1, entry.pivot!) - entry.pivot!).distance, lessThan(0.05), reason: 'no kick in the first frame');
    });

    test('floats: a few points at most, the nose a degree or two, for as long as the data loads', () {
      final reach = (SplashSpec.hoverBob + SplashSpec.hoverSurge) / kCanvas;
      var moved = 0.0;
      for (var t = 0.0; t < 60; t += 0.05) {
        final pose = planePose(plane, t: t, d: 0, kCanvas: kCanvas);
        final off = (at(pose, entry.pivot!) - entry.pivot!).distance;
        expect(off, lessThanOrEqualTo(reach * 1.01), reason: 't = $t');
        final nose = at(pose, entry.pivot! + const Offset(100, 0)) - at(pose, entry.pivot!);
        expect(nose.direction.abs(), lessThanOrEqualTo(SplashSpec.hoverPitchDeg * math.pi / 180 * 1.01));
        moved = math.max(moved, off);
      }
      expect(moved, greaterThan(reach * 0.5), reason: 'it does float');
    });

    test('sets off smoothly from where it floats, and ends behind the frame', () {
      for (final t in [2.0, 3.7, 9.4]) {
        final a = at(planePose(plane, t: t, d: 0, kCanvas: kCanvas), entry.pivot!);
        final b = at(planePose(plane, t: t, d: 1e-4, kCanvas: kCanvas), entry.pivot!);
        expect((b - a).distance, lessThan(0.01), reason: 'no jump at the start, t = $t');
      }
      final end = planePose(plane, t: 5, d: 1, kCanvas: kCanvas);
      final corners = [entry.bbox.topLeft, entry.bbox.topRight, entry.bbox.bottomLeft, entry.bbox.bottomRight];
      final left = corners.map((p) => at(end, p).dx).reduce(math.min);
      expect(left, greaterThan(m.glass.bounds.right), reason: 'all of it is past the glass: behind the frame');
      var last = -1.0;
      for (var i = 0; i <= 20; i++) {
        final x = at(planePose(plane, t: 5, d: i / 20, kCanvas: kCanvas), entry.pivot!).dx;
        expect(x, greaterThanOrEqualTo(last - 3 / kCanvas), reason: 'only forward, bar the float fading out');
        last = x;
      }
    });

    test('never stops in sight: past its exit it flies on at the speed it had', () {
      double x(double d) => at(planePose(plane, t: 5, d: d, kCanvas: kCanvas), entry.pivot!).dx;
      const h = 1e-3;
      final before = (x(1) - x(1 - h)) / h;
      final after = (x(1 + h) - x(1)) / h;
      expect(after, closeTo(before, before * 0.02), reason: 'no step in speed at d = 1');
      expect(x(1.5) - x(1), closeTo(before * 0.5, before * 0.02), reason: 'straight on, no stop');
    });

    test('is eased into its exit: no jolt (its acceleration starts at zero too), and it covers exactly its travel', () {
      expect(planeExitDistance(0), 0);
      expect(planeExitDistance(1), closeTo(1, 1e-12));
      expect(planeExitSpeed(0), 0);
      const h = 1e-3;
      final held = (planeExitSpeed(0.9) - planeExitSpeed(0.9 - h)) / h; // the push once built up
      final first = (planeExitSpeed(h) - planeExitSpeed(0)) / h;
      expect(first, lessThan(held * 0.01), reason: 'the push builds up from nothing, it is not switched on');
      for (var d = h; d < 1.5; d += 0.01) {
        final rate = (planeExitDistance(d + h) - planeExitDistance(d - h)) / (2 * h);
        expect(rate, closeTo(planeExitSpeed(d), 1e-3), reason: 'the speed is the distance\'s rate, d = $d');
        expect(planeExitSpeed(d + h), greaterThanOrEqualTo(planeExitSpeed(d)), reason: 'never slows down, d = $d');
      }
    });

    test('the crossfade is soft: the opacity never changes faster than ≈ 3 a second', () {
      final s = SplashSpec.fade.inMicroseconds / 1e6;
      const h = 0.05; // Cubic.transform is good to 0.001: a finer step measures its rounding
      var steepest = 0.0;
      for (var x = 0.0; x + h <= 1; x += h) {
        steepest = math.max(steepest, (SplashSpec.fadeCurve.transform(x + h) - SplashSpec.fadeCurve.transform(x)) / h / s);
      }
      expect(steepest, lessThan(3.4), reason: 'a steep middle reads as a cut, not as a dissolve');
      expect(SplashSpec.fadeCurve.transform(0.02), lessThan(0.002), reason: 'it starts softly: no pop');
    });

    test('the brand has left before the home shows through (no double logo)', () {
      expect(SplashSpec.brandFadeDelay + SplashSpec.brandFade, lessThanOrEqualTo(SplashSpec.fadeDelay));
    });

    test('it has flown away by the time the splash starts to fade (it flew off, then the transition)', () {
      final d = SplashSpec.fadeDelay.inMicroseconds / SplashSpec.planeOut.inMicroseconds;
      final pose = planePose(plane, t: 5, d: d, kCanvas: kCanvas);
      final corners = [entry.bbox.topLeft, entry.bbox.topRight, entry.bbox.bottomLeft, entry.bbox.bottomRight];
      expect(corners.map((p) => at(pose, p).dx).reduce(math.min), greaterThan(m.glass.bounds.right));
    });
  });
}

/// A layer's picture is not needed to work out its motion.
class _NoImage implements ui.Image {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
