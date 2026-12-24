import UIKit
import XCTest

@testable import Runner

/// Runs inside the started app, on a simulator (`ios-build.yml`).
class RunnerTests: XCTestCase {

  /// iOS shows the app in the app switcher, and keeps a picture of it, as it
  /// looks once it has left the front.
  func testTheAppIsCoveredWhileItIsNotInFront() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let delegate = try XCTUnwrap(scene.delegate as? SceneDelegate)
    let app = try XCTUnwrap(delegate.window)
    XCTAssertTrue(topWindow(of: scene) === app, "nothing covers the app in front")

    delegate.sceneWillResignActive(scene)
    let cover = try XCTUnwrap(topWindow(of: scene))
    XCTAssertFalse(cover === app, "the app itself is what iOS would show")
    XCTAssertEqual(cover.frame, scene.coordinateSpace.bounds)
    XCTAssertTrue(cover.isOpaque)
    XCTAssertEqual(cover.alpha, 1)
    XCTAssertEqual(cover.rootViewController?.view.backgroundColor?.cgColor.alpha, 1)

    delegate.sceneDidBecomeActive(scene)
    XCTAssertTrue(topWindow(of: scene) === app, "the cover stays behind")
  }

  private func topWindow(of scene: UIWindowScene) -> UIWindow? {
    scene.windows.filter { !$0.isHidden }.max { $0.windowLevel < $1.windowLevel }
  }
}
