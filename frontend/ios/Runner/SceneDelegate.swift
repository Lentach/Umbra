import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  /// The start screen, over everything the app shows. iOS shows the app in
  /// the app switcher, and keeps a picture of it, as it looks once it has left
  /// the front. The iPhone's stand-in for Android's `FLAG_SECURE`.
  private var cover: UIWindow?

  override func sceneWillResignActive(_ scene: UIScene) {
    super.sceneWillResignActive(scene)
    guard cover == nil, let windowScene = scene as? UIWindowScene else { return }
    let window = UIWindow(windowScene: windowScene)
    window.windowLevel = .alert + 1
    window.rootViewController =
      UIStoryboard(name: "LaunchScreen", bundle: nil).instantiateInitialViewController()
    window.isHidden = false
    cover = window
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    cover?.isHidden = true
    cover = nil
  }
}
