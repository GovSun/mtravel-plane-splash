import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'splash_spec.dart';

/// What a layer is in the scene.
enum SplashRole {
  /// The view through the window, the far part of it (sky, wisps, the clouds on the horizon): a
  /// strip that repeats sideways every [SplashLayer.period] px.
  sky,

  /// Clouds nearer than the sky (`tool/split_clouds.py` cuts them out of the view): a strip like the
  /// sky's, same period and box, with alpha; at its own depth ([SplashSpec.cloudDepth]), so it drifts
  /// faster than the sky (parallax).
  clouds,

  /// The paper plane outside the window, in front of the clouds: it floats, then flies off.
  plane,

  /// Wall, window frame and shade, with the open glass cut out.
  cabin,

  /// A seat between the camera and the wall.
  seat,
}

/// One picture layer of the scene.
class SplashLayer {
  SplashLayer({
    required this.file,
    required this.role,
    required this.image,
    required this.bbox,
    required this.depth,
    this.period,
    this.pivot,
    this.heading,
  });

  final String file;
  final SplashRole role;

  /// Cropped to [bbox], as `tool/cut_cabin_layers.py` writes it.
  final ui.Image image;

  /// Where the picture sits on the art at frame 0, art pixels.
  final ui.Rect bbox;

  /// Distance from the camera, the window = 1.
  final double depth;

  /// The sky and the clouds: they repeat sideways with this period, art pixels (= the picture's
  /// width).
  final double? period;

  /// The plane: the point it turns about (its centre of mass), art pixels at frame 0.
  final ui.Offset? pivot;

  /// The plane: where its nose points, radians from the +x axis (screen y points down).
  final double? heading;

  /// The sky and the clouds as a paint shader: repeats sideways, rows past its ends held. Made once
  /// (not per frame); its matrix is the identity, the painter moves the canvas instead.
  ui.ImageShader get shader => _shader ??= ui.ImageShader(
    image,
    ui.TileMode.repeated,
    ui.TileMode.clamp,
    Float64List.fromList(const [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]),
    filterQuality: ui.FilterQuality.medium,
  );
  ui.ImageShader? _shader;

  void _dispose() {
    _shader?.dispose();
    _shader = null;
    image.dispose();
  }
}

/// The window opening, art pixels: straight sides between [yTop] and [yBottom], superellipse
/// ends `|dx/a|^n + |dy/b|^n = 1`. The shade covers the glass above its lip; every row below
/// [openTop] is open across the whole width.
class SplashGlass {
  const SplashGlass({
    required this.cx,
    required this.a,
    required this.b,
    required this.yTop,
    required this.yBottom,
    required this.n,
    required this.openTop,
  });

  final double cx;
  final double a;
  final double b;
  final double yTop;
  final double yBottom;
  final double n;
  final double openTop;

  ui.Rect get bounds => ui.Rect.fromLTRB(cx - a, yTop - b, cx + a, yBottom + b);

  /// The part of the glass below the shade.
  ui.Rect get open => ui.Rect.fromLTRB(cx - a, openTop, cx + a, yBottom + b);

  /// Whether [p] sees the sky through the open glass, [inset] px inside the edge.
  bool opens(ui.Offset p, {double inset = 0}) {
    if (p.dy < openTop + inset) return false;
    final ai = a - inset;
    final bi = b - inset;
    if (ai <= 0 || bi <= 0) return false;
    final dx = (p.dx - cx).abs() / ai;
    final dy = p.dy < yTop ? (yTop - p.dy) / bi : (p.dy > yBottom ? (p.dy - yBottom) / bi : 0.0);
    return math.pow(dx, n) + math.pow(dy, n) < 1;
  }
}

/// A layer as `layers.json` describes it, checked, before its picture is decoded.
typedef SplashLayerEntry = ({String file, SplashRole role, ui.Rect bbox, double? period, ui.Offset? pivot, double? heading});

/// The decoded layers and the geometry from `layers.json`. All coordinates are art pixels.
///
/// One scene is shared by every splash on screen: each takes it with [use] and gives it back with
/// [unuse]; the pictures are freed when the last one gives it back, unless the latest splash to
/// take it asked to retain it (for replays).
class SplashScene {
  SplashScene._({required this.size, required this.glass, required this.layers, required this.brand});

  final ui.Size size;
  final SplashGlass glass;

  /// Back to front.
  final List<SplashLayer> layers;

  /// «mtravel» and «Разработано M DIGITAL», in the order of [SplashSpec.brand].
  final List<ui.Image> brand;

  SplashLayer get sky => layers.first;

  /// The paper plane, if the art has one.
  SplashLayer? get plane {
    for (final l in layers) {
      if (l.role == SplashRole.plane) return l;
    }
    return null;
  }

  static SplashScene? _current;
  static Future<SplashScene>? _loading;
  static int _users = 0;
  static bool _retained = false;

  /// The scene, if it is decoded already: a replay can paint it in its first frame.
  static SplashScene? get current => _current;

  /// Takes a share of the scene and decodes it if nobody has. Give it back with [unuse].
  /// [retain]: keep the pictures when every share is given back (the latest call decides).
  static Future<SplashScene> use({bool retain = false, AssetBundle? bundle}) {
    _users++;
    _retained = retain;
    final scene = _current;
    if (scene != null) return Future.value(scene);
    return _loading ??= _start(bundle ?? rootBundle);
  }

  /// Gives a share back; the last one frees the pictures (≈ 33 MB decoded), unless retained.
  static void unuse() {
    if (_users == 0) return;
    _users--;
    _freeIfUnused();
  }

  static void _freeIfUnused() {
    if (_users > 0 || _retained) return;
    final scene = _current;
    _current = null;
    scene?._dispose();
  }

  /// Tests: forget every share and free the pictures.
  @visibleForTesting
  static void debugReset() {
    _users = 0;
    _retained = false;
    _loading = null;
    _freeIfUnused();
  }

  /// Tests: how many splashes hold the scene.
  @visibleForTesting
  static int get debugUsers => _users;

  static Future<SplashScene> _start(AssetBundle bundle) {
    late final Future<SplashScene> loading;
    loading = _load(bundle).then(
      (scene) {
        if (identical(_loading, loading)) _loading = null;
        _current = scene;
        _freeIfUnused(); // everyone left while it was decoding
        return scene;
      },
      onError: (Object error, StackTrace stack) {
        if (identical(_loading, loading)) _loading = null;
        Error.throwWithStackTrace(error, stack);
      },
    );
    return loading;
  }

  /// Reads and checks `layers.json`: geometry only, no pictures (tests use it too). Throws a
  /// [FormatException] for anything the painter could not draw, before a picture is decoded.
  static ({ui.Size size, SplashGlass glass, List<SplashLayerEntry> layers}) parseManifest(String json) {
    try {
      final manifest = jsonDecode(json) as Map<String, dynamic>;
      final size = (manifest['size'] as List<dynamic>).cast<num>();
      final g = (manifest['glass'] as Map<String, dynamic>);
      double v(String key) => (g[key] as num).toDouble();
      final glass = SplashGlass(
        cx: v('cx'),
        a: v('a'),
        b: v('b'),
        yTop: v('yTop'),
        yBottom: v('yBottom'),
        n: v('n'),
        openTop: v('openTop'),
      );
      final layers = <SplashLayerEntry>[
        for (final e in (manifest['layers'] as List<dynamic>).cast<Map<String, dynamic>>())
          () {
            final b = (e['bbox'] as List<dynamic>).cast<num>();
            if (b.length != 4) throw const FormatException('a bbox has 4 numbers');
            final bbox = ui.Rect.fromLTRB(b[0].toDouble(), b[1].toDouble(), b[2].toDouble(), b[3].toDouble());
            if (!(bbox.width > 0 && bbox.height > 0)) throw FormatException('empty bbox', e['file']);
            final role = SplashRole.values.byName(e['role'] as String);
            ui.Offset? pivot;
            double? heading;
            if (role == SplashRole.plane) {
              final p = (e['pivot'] as List<dynamic>).cast<num>();
              final h = (e['heading'] as num).toDouble();
              if (p.length != 2 || !h.isFinite) throw FormatException('a plane needs a pivot and a heading', e['file']);
              pivot = ui.Offset(p[0].toDouble(), p[1].toDouble());
              heading = h * math.pi / 180;
              if (!bbox.inflate(1).contains(pivot)) throw FormatException('the pivot is off the plane', e['file']);
            }
            return (
              file: e['file'] as String,
              role: role,
              bbox: bbox,
              period: (e['period'] as num?)?.toDouble(),
              pivot: pivot,
              heading: heading,
            );
          }(),
      ];
      if (size.length != 2 || !(size[0] > 0 && size[1] > 0)) throw const FormatException('size');
      if (!(glass.a > 0 && glass.b > 0 && glass.n > 0 && glass.yBottom >= glass.yTop) ||
          !(glass.openTop >= glass.bounds.top && glass.openTop < glass.bounds.bottom)) {
        throw const FormatException('glass');
      }
      if (layers.isEmpty || layers.first.role != SplashRole.sky || layers.skip(1).any((l) => l.role == SplashRole.sky)) {
        throw const FormatException('the sky must be the one layer at the back');
      }
      final period = layers.first.period;
      if (period == null || !(period > 0)) throw const FormatException('the sky needs a period > 0');
      // the clouds come right after the sky, in front of it and behind everything else, and repeat
      // with it: the same period and box, so frame 0 composites back to the view
      final clouds = layers.indexed.where((e) => e.$2.role == SplashRole.clouds).map((e) => e.$1).toList();
      for (final (n, i) in clouds.indexed) {
        if (i != n + 1) throw const FormatException('the clouds go right in front of the sky');
        final c = layers[i];
        if (c.period != period || c.bbox != layers.first.bbox) {
          throw FormatException('clouds repeat with the sky: the same period and box', c.file);
        }
      }
      final planes = layers.where((l) => l.role == SplashRole.plane).toList();
      if (planes.length > 1) throw const FormatException('one plane at most');
      final cabin = layers.indexWhere((l) => l.role == SplashRole.cabin);
      if (planes.isNotEmpty && cabin >= 0 && layers.indexOf(planes.single) > cabin) {
        throw const FormatException('the plane goes under the cabin (it hides behind the frame)');
      }
      return (size: ui.Size(size[0].toDouble(), size[1].toDouble()), glass: glass, layers: layers);
    } on FormatException {
      rethrow;
    } catch (error) {
      throw FormatException('layers.json: $error');
    }
  }

  static Future<SplashScene> _load(AssetBundle bundle) async {
    final m = parseManifest(await bundle.loadString('${SplashSpec.dir}layers.json'));
    final images = await Future.wait<ui.Image>([
      for (final e in m.layers) _decode(bundle, '${SplashSpec.dir}${e.file}'),
      for (final (path, _) in SplashSpec.brand) _decode(bundle, path),
    ], cleanUp: (image) => image.dispose());

    final layers = [
      for (final (i, e) in m.layers.indexed)
        SplashLayer(
          file: e.file,
          role: e.role,
          image: images[i],
          bbox: e.bbox,
          depth: switch (e.role) {
            SplashRole.sky => SplashSpec.skyDepth,
            SplashRole.clouds => SplashSpec.cloudDepth[e.file] ?? SplashSpec.skyDepth,
            SplashRole.plane => SplashSpec.planeDepth,
            SplashRole.cabin => 1.0,
            SplashRole.seat => SplashSpec.seatDepth[e.file] ?? 0.6,
          },
          period: e.period,
          pivot: e.pivot,
          heading: e.heading,
        ),
    ];
    return SplashScene._(size: m.size, glass: m.glass, layers: layers, brand: images.sublist(m.layers.length));
  }

  static Future<ui.Image> _decode(AssetBundle bundle, String path) async {
    final buffer = await bundle.loadBuffer(path);
    final codec = await ui.instantiateImageCodecFromBuffer(buffer);
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  void _dispose() {
    for (final l in layers) {
      l._dispose();
    }
    for (final b in brand) {
      b.dispose();
    }
  }
}
