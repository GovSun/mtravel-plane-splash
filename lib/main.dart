import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'demo/frame_log.dart';
import 'demo/home_mock.dart';
import 'plane_splash/plane_splash.dart';

/// Demo: the splash over a picture of the home (Figma «Авиа» → Homepage).
///
/// `--dart-define=LOAD_MS=2000` sets how long the first «load» takes, `--dart-define=PERF=1` prints
/// frame times. On the web, query parameters freeze a moment for screenshots: `?t=1.2&ready=0.4`
/// (seconds), `?panel=0`.
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  FrameLog.start();
  runApp(const SplashDemoApp());
}

const _firstLoadMs = int.fromEnvironment('LOAD_MS', defaultValue: 2000);
class SplashDemoApp extends StatelessWidget {
  const SplashDemoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return WidgetsApp(
      title: 'Mtravel splash',
      color: const Color(0xFFFFFFFF),
      debugShowCheckedModeBanner: false,
      textStyle: const TextStyle(color: Color(0xFF000000), fontSize: 15),
      builder: (context, _) => const DemoScreen(),
    );
  }
}

class DemoScreen extends StatefulWidget {
  const DemoScreen({super.key});

  @override
  State<DemoScreen> createState() => _DemoScreenState();
}

class _DemoScreenState extends State<DemoScreen> {
  int _run = 0;
  Duration _load = const Duration(milliseconds: _firstLoadMs);
  Future<void>? _homeImages;
  late Future<void> _ready;
  bool _finished = false;

  /// «Ready» means the home can be drawn at once: its data (here a delay) and its pictures,
  /// decoded, so the first frames of the outro don't stall on them.
  Future<void> _readyIn(Duration load) {
    FrameLog.mark('flight');
    final ready = Future.wait([Future<void>.delayed(load), _homeImages!]);
    ready.then((_) => FrameLog.mark('ready'), onError: (Object _) {});
    return ready;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_homeImages == null) {
      _homeImages = HomeMock.precache(context);
      _ready = _readyIn(_load);
    }
  }

  final Map<String, String> _query = Uri.base.queryParameters;
  double? get _frozenAt => double.tryParse(_query['t'] ?? '');
  double? get _frozenReady => double.tryParse(_query['ready'] ?? '');
  bool get _panel => _query['panel'] != '0';

  void _replay(Duration load) {
    setState(() {
      _run++;
      _load = load;
      _ready = _readyIn(load);
      _finished = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xFFFFFFFF),
      child: Stack(
        fit: StackFit.expand,
        children: [
          PlaneSplash(
            key: ValueKey(_run),
            ready: _ready,
            retainScene: true,
            debugTime: _frozenAt,
            debugReadyAt: _frozenReady,
            onFinished: () {
              FrameLog.mark('home');
              setState(() => _finished = true);
            },
            child: const HomeMock(),
          ),
          if (_finished && _panel)
            Positioned(
              left: 12,
              right: 12,
              bottom: MediaQuery.paddingOf(context).bottom + 72,
              child: _ReplayPanel(load: _load, onReplay: _replay),
            ),
        ],
      ),
    );
  }
}

/// Debug: play the splash again with a given load time.
class _ReplayPanel extends StatelessWidget {
  const _ReplayPanel({required this.load, required this.onReplay});

  final Duration load;
  final void Function(Duration load) onReplay;

  static const _loads = [
    (Duration(milliseconds: 200), '0,2 с'),
    (Duration(seconds: 2), '2 с'),
    (Duration(seconds: 6), '6 с'),
    (Duration(seconds: 12), '12 с'),
  ];

  @override
  Widget build(BuildContext context) {
    Widget row(String title, List<Widget> chips) => Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: 13, height: 16 / 13),
          ),
        ),
        for (final chip in chips) Padding(padding: const EdgeInsets.only(left: 4), child: chip),
      ],
    );

    return DecoratedBox(
      // bg/inverse/snackbar (black 75 %)
      decoration: BoxDecoration(color: const Color(0xBF000000), borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            row('Данные через', [
              for (final (l, label) in _loads)
                _Chip(label: label, selected: l == load, onTap: () => onReplay(l)),
            ]),
          ],
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          // bg/inverse/solid when selected, bg/inverse/glass otherwise
          color: selected ? const Color(0xFFFFFFFF) : const Color(0x29FFFFFF),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            height: 16 / 13,
            fontWeight: FontWeight.w600,
            color: selected ? const Color(0xFF000000) : const Color(0xFFFFFFFF),
          ),
        ),
      ),
    );
  }
}
