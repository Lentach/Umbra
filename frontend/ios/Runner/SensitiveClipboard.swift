import Flutter
import UIKit
import UniformTypeIdentifiers

/// The iPhone half of `PlatformRecoveryPhraseExport` (channel
/// `fireplace/sensitive`): copied recovery words stay on this phone and leave
/// the clipboard by themselves, even when the app no longer runs.
final class SensitiveClipboard {
  /// The clipboard's change count right after the last copy.
  private var copied: Int?

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let clipboard = UIPasteboard.general
    switch call.method {
    case "copySensitive":
      guard let arguments = call.arguments as? [String: Any],
        let text = arguments["text"] as? String,
        let lifetimeMs = arguments["lifetimeMs"] as? Int
      else {
        result(FlutterError(code: "bad_args", message: "text and lifetimeMs are required", details: nil))
        return
      }
      clipboard.setItems(
        [[UTType.utf8PlainText.identifier: text]],
        options: [
          .localOnly: true,
          .expirationDate: Date(timeIntervalSinceNow: Double(lifetimeMs) / 1000),
        ])
      copied = clipboard.changeCount
      result(nil)
    case "clearCopied":
      // By the count, not by reading: iOS asks the person before an app may
      // read what another app copied.
      if copied == clipboard.changeCount {
        clipboard.items = []
      }
      copied = nil
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
