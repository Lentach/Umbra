import '../encryption_service.dart' show WireKey;
import 'box_action_failure.dart';
import 'frame_sender.dart';

/// Reactions, pins, edits and deletes-for-everyone of a box message on
/// their way out (item 4, E19a-E19l): one action's frames to every live
/// device of the chat's peer and to our siblings, the newest send per type
/// and target, and the failures the chat screen reports.
abstract interface class ActionSender {
  /// Sends one action on [target], a message of [conversationId], exactly
  /// as a box message travels (E19a). True when at least ONE device took
  /// its frame (E19l): the devices that did not are owed it. False when
  /// none did; nothing ever goes to the server instead.
  Future<bool> send(
    int conversationId,
    String type,
    WireKey target, {
    required DateTime sentAt,
    String? emoji,
    bool? on,
    String content = '',
  });

  /// Each pin, edit or delete-for-everyone NO device took, once its
  /// optimistic state is undone.
  Stream<BoxActionFailure> get failures;

  /// [failure] goes to [failures], unless the shell is gone.
  void reportFailure(BoxActionFailure failure);

  /// A sign-out forgets the newest sends; the shell's dispose also ends
  /// [failures]. A fresh connect keeps both.
  void reset(SendReset kind);
}
