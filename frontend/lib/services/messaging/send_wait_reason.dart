/// Why an own message waits to be sent (`MessageModel.waitingToSend`); the row
/// draws its words from it.
enum SendWaitReason {
  /// It waits no more: its own timer ran out before it could go.
  timeRanOut,
  /// A calm hold is pending for the friend: the person has not tapped the
  /// line about the new device yet.
  calmLineUntapped,

  /// An attachment that is not on the box yet: only this process holds it.
  onlyWhileOpen,

  /// Anything else the gate waits for (a stale address, the journal, the box).
  other,
}
