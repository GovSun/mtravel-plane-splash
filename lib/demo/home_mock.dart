import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Stand-in for the real home: a picture of Figma «Авиа» → Homepage (360 wide), with the header
/// gradient continued under the status bar, as in the app. The tab bar stays at the bottom.
class HomeMock extends StatelessWidget {
  const HomeMock({super.key});

  static const _top = AssetImage('assets/home/home_top.png');
  static const _tabBar = AssetImage('assets/home/home_tabbar.png');

  /// Decodes the pictures ahead, while the splash plays.
  static Future<void> precache(BuildContext context) =>
      Future.wait([precacheImage(_top, context), precacheImage(_tabBar, context)]);

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: ColoredBox(
        // bg/page of the old home (Figma #EFF1F4)
        color: const Color(0xFFEFF1F4),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image(
              image: _top,
              fit: BoxFit.fitWidth,
              alignment: Alignment.topCenter,
              filterQuality: FilterQuality.medium,
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: Image(
                image: _tabBar,
                fit: BoxFit.fitWidth,
                width: double.infinity,
                filterQuality: FilterQuality.medium,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
