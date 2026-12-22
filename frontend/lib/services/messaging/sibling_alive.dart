import 'shell_notice.dart';

/// A sibling the primary asks to unlink (decision 101 B), named as the
/// Devices screen names it.
typedef SiblingToUnlink = ({int deviceId, String name});

/// Decisions 101 B and 103: every device sends each live own sibling a quiet
/// `alive` at most once a day when it connects; every device keeps when it
/// last heard each sibling (any authenticated frame on its self-queue); the
/// primary asks to unlink one silent for 30 days.
abstract interface class SiblingAlive {
  /// The shell must notify now: whom the unlink line asks about changed.
  ShellNotice get changed;

  /// When own sibling [device] was last heard on this device's self-queue, or
  /// first known on this install; null when unknown or the store is shut.
  DateTime? lastHeard(int device);

  /// The live own sibling this device — only when it is the account's
  /// primary — should ask to unlink now, or null. Read from the own VERIFIED
  /// list held now; a dropped list asks nothing until it is verified again.
  SiblingToUnlink? get toUnlink;

  /// The person chose "Keep" for sibling [device]: not asked again for
  /// `kSiblingKeepFor`.
  Future<void> keep(int device);

  /// An authenticated frame from own sibling [device] was read from our
  /// self-queue. A sibling the line was asking about stops being asked.
  void heard(int device);

  /// Own sibling [device] sent a frame only a build that reads `relay` sends
  /// (E101b).
  void readsRelays(int device);

  /// One pass per connect (and per own-list change): every live sibling is
  /// known, and each one owed an `alive` that has a self-queue address and a
  /// usable session gets one, quiet. Best effort: a frame not taken is owed
  /// again on the next pass. Never builds a session (E38b's rule for a box
  /// frame): a sibling with none waits for the connect's pre-build.
  Future<void> pass();
}
