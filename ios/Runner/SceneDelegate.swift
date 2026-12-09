import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {

}

/// Flutter's view, covered by the launch picture until its first frame is on screen.
///
/// iOS fades the launch screen out when Flutter reports its first frame, but on a slow start the
/// Metal layer is presented a frame or two later. Opaque, the view shows black then (a flash in
/// the fade); a plain colour can't match a picture. So the view is see-through and carries the
/// launch picture (= frame 0 of the splash) on top until the first frame has surely been shown.
class SplashFlutterViewController: FlutterViewController {
  private var launchCover: UIImageView?

  override func viewDidLoad() {
    super.viewDidLoad()
    isViewOpaque = false
    // Wall of the splash (art, no token).
    view.backgroundColor = UIColor(red: 0.416, green: 0.557, blue: 0.827, alpha: 1)

    let cover = UIImageView(image: UIImage(named: "LaunchImage"))
    cover.contentMode = .scaleAspectFill
    cover.clipsToBounds = true
    cover.frame = view.bounds
    cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    cover.isUserInteractionEnabled = false
    view.addSubview(cover)
    launchCover = cover

    setFlutterViewDidRenderCallback { [weak self] in
      // Frame 0 equals the picture and all motion starts from rest, so holding the cover a
      // little longer than needed is invisible.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
        UIView.animate(withDuration: 0.1, animations: {
          self?.launchCover?.alpha = 0
        }, completion: { _ in
          self?.launchCover?.removeFromSuperview()
          self?.launchCover = nil
        })
      }
    }
  }
}
