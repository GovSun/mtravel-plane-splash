import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// Debug (`--dart-define=PERF=1`): frame times on a real device, printed to the console in
/// windows of [_window] and once more when asked ([flush]). Profile or release builds only give
/// meaningful numbers.
///
/// iOS profile builds print to the system log only, so the lines also go to `tmp/frames.txt` in
/// the app's container: `xcrun devicectl device copy from --device UDID --domain-type
/// appDataContainer --domain-identifier kg.mtravel.mtravelPlaneSplash --source tmp/frames.txt
/// --destination frames.txt`.
class FrameLog {
  FrameLog._();

  /// `PERF=1` or `PERF=true` (`bool.fromEnvironment` alone reads only `true`).
  static const bool enabled = bool.fromEnvironment('PERF') || String.fromEnvironment('PERF') == '1';
  static final List<FrameTiming> _frames = [];
  static String _label = 'start';
  static bool _started = false;
  static const _window = Duration(seconds: 2);
  static DateTime _since = DateTime.now();

  static void start() {
    if (!enabled || _started) return;
    _started = true;
    _write(null);
    SchedulerBinding.instance.addTimingsCallback(_add);
  }

  /// Marks what the next frames show (the phase of the splash).
  static void mark(String label) {
    if (!enabled) return;
    flush();
    _label = label;
  }

  static void _add(List<FrameTiming> timings) {
    _frames.addAll(timings);
    if (DateTime.now().difference(_since) >= _window) flush();
  }

  static void flush() {
    _since = DateTime.now();
    if (_frames.isEmpty) return;
    double ms(Duration d) => d.inMicroseconds / 1000;
    final build = _frames.map((f) => ms(f.buildDuration)).toList()..sort();
    final raster = _frames.map((f) => ms(f.rasterDuration)).toList()..sort();
    final total = _frames.map((f) => ms(f.totalSpan)).toList()..sort();
    double pct(List<double> v, double p) => v[((v.length - 1) * p).round()];
    final over8 = total.where((v) => v > 8.4).length;
    final over16 = total.where((v) => v > 16.8).length;
    final line =
        'FRAMES[$_label] n=${_frames.length} '
        'build p50 ${pct(build, .5).toStringAsFixed(1)} p90 ${pct(build, .9).toStringAsFixed(1)} max ${build.last.toStringAsFixed(1)} | '
        'raster p50 ${pct(raster, .5).toStringAsFixed(1)} p90 ${pct(raster, .9).toStringAsFixed(1)} max ${raster.last.toStringAsFixed(1)} | '
        'total max ${total.last.toStringAsFixed(1)} ms, >8.4ms: $over8, >16.8ms: $over16';
    debugPrint(line);
    _write(line);
    _frames.clear();
  }

  /// Appends [line] to `tmp/frames.txt`; null starts the file afresh.
  static void _write(String? line) {
    if (kIsWeb) return;
    try {
      // On iOS HOME is the app's container (Directory.systemTemp is not inside it).
      final home = Platform.environment['HOME'];
      final dir = home != null && Directory('$home/tmp').existsSync() ? '$home/tmp' : Directory.systemTemp.path;
      final file = File('$dir/frames.txt');
      if (line == null) {
        file.writeAsStringSync('FrameLog started ${DateTime.now().toIso8601String()}\n');
      } else {
        file.writeAsStringSync('$line\n', mode: FileMode.append);
      }
    } catch (_) {
      // a log, not worth failing for
    }
  }
}
