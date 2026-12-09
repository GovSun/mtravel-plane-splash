import 'package:flutter/animation.dart';

/// Every value of the splash a designer may want to tune, in one place.
///
/// The scene is one 3D-rendered picture (Figma «Выходные» 5532:61511) cut into layers
/// (`tool/cut_cabin_layers.py`). Each layer has a distance from the camera; the camera moves, and
/// near layers move more than far ones, so a still picture gets the depth of a video (2.5D
/// parallax). The view is a strip that repeats sideways and drifts past the window for as long
/// as the data loads, in two depths: the near deck of clouds passes faster than the sky and the
/// clouds on the horizon behind it. A paper plane floats outside the window and flies off when the
/// data is ready, and the splash dissolves into the home.
abstract final class SplashSpec {
  // ---------------------------------------------------------------------------------------------
  // Scene
  // ---------------------------------------------------------------------------------------------

  /// Layers and `layers.json` (sizes, glass, bounding boxes, the sky's period), cut from the art.
  static const String dir = 'assets/splash/scene/';

  /// Distance of each layer from the camera, in units of the window's distance (window = 1).
  /// A far layer moves less when the camera drifts and grows less when it flies in.
  static const double skyDepth = 3.0;

  /// The clouds cut out of the view (`tool/split_clouds.py`), by file: nearer than the sky, so
  /// they drift faster ([cloudVelocity]) and move a little more as the camera sways.
  static const Map<String, double> cloudDepth = {
    'clouds_near.webp': 2.2, // the deck of clouds below us: ≈ 1.36× the sky's drift
  };
  static const double planeDepth = 1.8; // outside the glass, in front of the nearest clouds
  static const Map<String, double> seatDepth = {
    'seat_right.webp': 0.6, // our seat with its headrest
  };

  /// The launch picture is frame 0 rendered on this canvas (`tool/launch_image.mjs`); the art is
  /// framed on every screen the way iOS aspect-fills that picture.
  static const Size launchCanvas = Size(393, 852);

  /// The art covers the screen and is enlarged this much more, so the camera can sway without
  /// showing the art's edge.
  static const double overscan = 1.03;

  // ---------------------------------------------------------------------------------------------
  // Brand: «mtravel» at the top and «Разработано M DIGITAL» under the window, as in Figma
  // «Для Mbank» 199:19673. It does not move with the camera: it stays where the launch screen
  // shows it, and dissolves into the air as the paper plane flies off.
  // ---------------------------------------------------------------------------------------------

  /// The brand's two pictures and where each sits on [launchCanvas], points, rounded out to half
  /// points (`tool/brand_image.mjs` renders each picture for exactly its rect, at 4×):
  /// mtravel-logo 199:19707 (162.7 × 32 at 115.2, 116) and «Created by» 199:19677
  /// (165.4 × 24 at 113.8, 704).
  static const List<(String, Rect)> brand = [
    ('assets/splash/brand_logo.png', Rect.fromLTWH(115, 116, 164, 32)),
    ('assets/splash/brand_created_by.png', Rect.fromLTWH(113.5, 704, 167, 24)),
  ];

  /// It leaves first, while the paper plane flies off: it starts [brandFadeDelay] after the plane set
  /// off (the plane is seen to go first) and is gone before the home shows through, so its logo and
  /// the one in the home's header never cross-fade into a double. It does not just dim (a short dim
  /// of crisp white letters on still blue reads as a blink): over [brandFade], on [gentle], it
  /// fades, softens ([brandBlur] points of blur at the end) and drifts up a touch ([brandRise]
  /// points), dissolving into the air. With reduced motion it only fades, in the first half of the
  /// fade.
  static const Duration brandFadeDelay = Duration(milliseconds: 100);
  static const Duration brandFade = Duration(milliseconds: 680);
  static const Curve brandCurve = gentle;
  static const double brandBlur = 5;
  static const double brandRise = 4;

  /// The one curve of the splash's fades (the brand's dissolve, the crossfade into the home): the
  /// gentlest ease-in-out there is, a sine. Soft at both ends, so nothing pops in or out, and never
  /// steep: an opacity change spread over the whole duration reads as a dissolve, not as a cut.
  static const Curve gentle = Cubic(0.37, 0, 0.63, 1);

  // ---------------------------------------------------------------------------------------------
  // Phase 1: intro. Frame 0 is the launch screen; all motion starts from rest.
  // ---------------------------------------------------------------------------------------------

  /// The outro never starts before this, so even instant data shows the scene for a moment.
  static const Duration intro = Duration(milliseconds: 1000);

  // ---------------------------------------------------------------------------------------------
  // Phase 2: flight, any length. Nothing is added for a long load: the flight just goes on.
  // ---------------------------------------------------------------------------------------------

  /// The view drifts past the window right to left (the paper plane points right: we fly with it):
  /// the sky and the far clouds at [cloudVelocity], points per second on [launchCanvas], negative
  /// = to the left; nearer clouds faster, in proportion to how much nearer they are
  /// (`skyDepth / depth`: the deck at ≈ 10.9 pt/s), so the near clouds slide over the far ones. They
  /// get up to speed critically damped ([cloudTau]): frame 0 is the still launch picture.
  static const double cloudVelocity = -8;
  static const double cloudTau = 0.8;

  /// A slow dolly towards the window, critically damped: starts from rest, never stops abruptly,
  /// ends at [pushDepth] (window ×1.047).
  static const double pushDepth = 0.045;
  static const double pushTau = 2.3;

  /// A very light sway of the plane: the camera drifts this far (points at the window's distance;
  /// the seats move ≈ 1.7× this, the sky ≈ 0.3×) and leans a little. Periods are long (well away
  /// from the 0.2 Hz band that bothers people prone to motion sickness) and do not divide each
  /// other, so it never looks like a loop; it fades in from rest over [swayTau].
  static const double swayX = 3.0;
  static const double swayY = 2.0;
  static const double swayXPeriod = 9.1;
  static const double swayYPeriod = 7.4;
  static const double rollDeg = 0.13;
  static const double rollPeriod = 11.3;
  static const double swayTau = 0.9;

  /// The paper plane floats on the air beside us: it rises and sinks ([hoverBob], points; first up),
  /// surges back and forth along its heading ([hoverSurge]) and its nose follows the rise and fall
  /// a moment late ([hoverPitchDeg]), so it reads as riding the air, not as a bouncing sprite. Wide
  /// enough to read at once and quick enough that a 2 s load shows a whole rise and fall: the rise
  /// and fall at most ≈ 15.7 pt/s, with the surge ≈ 16.5 pt/s. The periods are unrelated (no
  /// visible loop). It sets off at once: from rest (frame 0 is the picture), but [hoverTau] is
  /// short, so it is a quarter in by 0.2 s, more than half by 0.4 s and all there by 1 s.
  static const double hoverBob = 7.0;
  static const double hoverBobPeriod = 2.8;
  static const double hoverSurge = 3.5;
  static const double hoverSurgePeriod = 4.3;
  static const double hoverPitchDeg = 3.0;
  static const double hoverTau = 0.2;

  // ---------------------------------------------------------------------------------------------
  // Phase 3: the paper plane flies off, starts when the data is ready and the intro is over.
  // ---------------------------------------------------------------------------------------------

  /// It catches the air: the nose comes up ([planeClimbDeg], smoothly over the first half), the
  /// path bends up after it, and it speeds away along its heading from rest ([planeTravel] points
  /// in [planeOut], then on at that speed) behind the window frame, getting a little smaller
  /// ([planeShrink]) as it goes away from us. The float fades out as it goes.
  ///
  /// The push builds up: it grows from nothing over the first [planeLaunch] of the exit, then holds,
  /// so the plane is eased into motion (no jolt: its acceleration, not only its speed, starts at
  /// zero) and speeds up until it is gone: ≈ 510 pt/s (4.3 pt a frame at 120 Hz) as its last part goes
  /// behind the frame; it would reach ≈ 600 pt/s at d = 1, out of sight.
  static const Duration planeOut = Duration(milliseconds: 900); // all of it behind the frame by ≈ 790 ms
  static const double planeLaunch = 0.3;
  static const double planeTravel = 230;
  static const double planeClimbDeg = 9;
  static const double planeShrink = 0.85;

  // ---------------------------------------------------------------------------------------------
  // Phase 4: the splash dissolves into the home under it, [fadeDelay] after the plane set off.
  // ---------------------------------------------------------------------------------------------

  /// No zoom: the camera keeps its slow sway, the clouds keep drifting, and once the paper plane is
  /// behind the frame (it flew off, then the transition) the whole splash fades out over [fade].
  /// The home does not move: it is just there. The curve is [gentle]: the opacity changes at most
  /// ≈ 3.1 a second (the old cubic at 400 ms: 7.1, half the screen in 100 ms, which read as a cut).
  /// The brand is gone by then, so the crossfade never shows two logos.
  static const Duration fadeDelay = Duration(milliseconds: 820);
  static const Duration fade = Duration(milliseconds: 500);
  static const Curve fadeCurve = gentle;

  /// The home is painted under the still opaque scene this long before the fade: its first paint
  /// is done before it shows, and it is not drawn for nothing on every frame of the flight.
  static const Duration homeLead = Duration(milliseconds: 100);

  /// From this share of the fade on the home takes touches and the screen reader moves to it: it
  /// is mostly visible by then.
  static const double inputFrom = 0.5;

  /// Status bar icons turn white (over the blue home header) late in the fade: the wall at the top
  /// is light blue (dark icons read better there), and on iOS the style change holds the main
  /// thread ≈ 100 ms, which here falls on all but invisible frames (≈ 5 % opacity). The window
  /// after it must be longer than the clock's largest step (50 ms), or a slow device could skip it:
  /// 500 × 0.15 = 75 ms.
  static const double lightStatusBarFrom = 0.85;

  /// Reduced motion: nothing moves, the plane neither; the splash fades at once, in this; icons
  /// turn white half way.
  static const Duration reducedFade = Duration(milliseconds: 250);
  static const double reducedLightStatusBarFrom = 0.5;

  // ---------------------------------------------------------------------------------------------
  // Colours
  // ---------------------------------------------------------------------------------------------

  /// The picture's mean colour (art, no token; Android's launch background too): shown only for
  /// the moment the layers are decoded when the splash is replayed after the app has started.
  static const Color wall = Color(0xFF548EE8);
}
