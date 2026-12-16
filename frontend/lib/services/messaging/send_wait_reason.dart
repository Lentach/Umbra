/// Why an own message waits to be sent (`MessageModel.waitingToSend`); the row
/// draws its words from it.
enum SendWaitReason {
  /// A calm hold is pending for the friend: the person has not tapped the
  /// line about the new device yet.
  calmLineUntapped,

  /// Anything else the gate waits for (a stale address, the journal, the box).
  other,
}
