import 'badging_bridge_stub.dart' if (dart.library.html) 'badging_bridge_web.dart';
import 'push_sw_channel_stub.dart'
    if (dart.library.html) 'push_sw_channel_web.dart';

/// Clears the OS PWA app icon badge and closes the tray's chat cards. Call on
/// **logout** / cleared session only — not when [MainShell] disposes because
/// the user closed the app (unread may remain).
/// Routed through the push SW (single badge writer); window Badging API fallback.
///
/// A `sweep` that keeps no chat closes every `conversation-<id>` card and then
/// sets the badge to 0: a card names no one ("Umbra"), but it still says that
/// a signed-out browser held messages (audit 2026-12-14, W6).
Future<void> clearPwaAppBadgeOnLogout() async {
  final delivered = await createPushSwChannel().postMessage(const {
    'type': 'sweep',
    'unreadConversationIds': <int>[],
    'unreadTotal': 0,
  });
  if (delivered) return;
  final bridge = createBadgingBridge();
  await bridge.clearBadge();
}
