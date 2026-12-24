import '../../models/message_model.dart';
import '../../utils/decryption_failure_policy.dart';

/// What a box frame that could not be decrypted means: finished or offered
/// again, and who is asked to re-key, once.
abstract interface class FailedReads {
  /// The kind of the decrypt error [error].
  DecryptionFailureKind classify(Object error);

  /// A friend's frame [msg] failed with [error]. True when it is finished: it
  /// will never be read, and shows as failed unless it is a duplicate. False
  /// to be offered again. The friend is asked to re-key as the policy says.
  bool ofFriend(MessageModel msg, Object error);

  /// A frame [msg] of one of our own devices failed with [error]: what the
  /// policy decides. Nobody is asked: the reader re-keys that device itself.
  DecryptionFailureDecision ofSibling(MessageModel msg, Object error);

  /// A frame of friend [sender] was read: a later failure asks them again.
  void readWorked(int sender);

  /// A fresh connect or a sign-out: who was asked is forgotten.
  void reset();
}
