import '../models/message_model.dart';
import 'message_ids.dart';

/// Client-side edit window. Mirrors the server's `EDIT_WINDOW_MS` (15 min); the
/// server is the authoritative enforcer, this only decides whether to show the
/// Edit affordance.
const Duration kMessageEditWindow = Duration(minutes: 15);

/// True when [message] can be edited no more: every device would refuse it.
bool editWindowOver(MessageModel message, [DateTime? now]) =>
    (now ?? DateTime.now()).difference(message.createdAt) >= kMessageEditWindow;

/// True when [message] may be edited by the current user from the context menu:
/// own + TEXT + real plaintext + a server row or a box message with its wire
/// id ([hasActionTarget], item 4) + a delivered state (never an
/// optimistic/failed row) + within the edit window. The client gate is never
/// the sole enforcer — the server, or every receiving device for a box
/// message (E19c), re-checks sender + window.
bool messageEditEligible(
  MessageModel message, {
  required bool isMine,
  DateTime? now,
}) {
  if (!isMine) return false;
  if (message.messageType != MessageType.text) return false;
  // An optimistic/unsent row, or a box message with no wire id to name it.
  if (!hasActionTarget(message.id, wireId: message.wireId)) return false;
  if (!message.hasCopyablePlaintext) return false; // placeholder/terminal labels
  switch (message.deliveryStatus) {
    case MessageDeliveryStatus.sent:
    case MessageDeliveryStatus.delivered:
    case MessageDeliveryStatus.read:
      break;
    case MessageDeliveryStatus.sending:
    case MessageDeliveryStatus.failed:
      return false;
  }
  return !editWindowOver(message, now);
}
