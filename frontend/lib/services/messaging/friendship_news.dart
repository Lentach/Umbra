import '../box/box_first_contact.dart';
import '../contacts/contact_record.dart';

/// The small quiet frames that keep a friendship in step: what we did about
/// one, told to our own other devices, and the chat's timer, sent and read.
/// None carries a message, so each is stored quiet and wakes nobody (decision
/// 91). Holds no state.
abstract interface class FriendshipNews {
  // ---------- To our own other devices (E15e, E15j, E15k) ----------

  /// Sends [json] to each of our [devices] through its self-queue in
  /// [addresses]. True only when the box took every copy; a copy it did not
  /// take is also in the durable log, under [peer].
  Future<bool> toSiblings(
    Iterable<int> devices,
    Map<int, ContactOutbound> addresses,
    String json, {
    required int peer,
  });

  /// [toSiblings] for every live one of our other devices; false, too, when
  /// our own list cannot be verified now.
  Future<bool> toAllSiblings(String json, {required int peer});

  /// Tells our other devices that [user] is a friend over the box now (E15e):
  /// the `friend_accepted` copy, sent by EVERY device that becomes the friend
  /// (the accepter, the requester on the accept, a sibling on the account's
  /// handoff), so one that missed an earlier copy still befriends and hands
  /// the account its queue: decision 16 keeps the account from writing to us
  /// until every one of our devices has. A sibling already a friend ignores
  /// it. [served]: them, as our own accept's lookup answered.
  ///
  /// With the box away the copy would be lost, and nobody tells it again
  /// (messaging program §10 row 54). It then waits, without the caller, for the
  /// box to be there and to answer. On their read chain: what they send waits
  /// behind it, so nothing of it is passed on first, and a sign-out ends it.
  Future<void> friendMade(int user, {FirstContactPeer? served});

  // ---------- The chat's timer (E15k) ----------

  /// Our chat with [peer], a friend the box carries, whoever made the
  /// friendship (decision 107), got the timer [seconds] (null = off) at [at]:
  /// every device of the friend this device holds an address for, and our other
  /// devices, are told. Best effort; the latest write wins on every device.
  /// [refused] is called for each device whose gate is closed: it is owed the
  /// timer as it stands once that opens (the outbox's pump).
  Future<void> sendTimer(
    int peer,
    int? seconds,
    DateTime at, {
    required void Function() refused,
  });

  /// A timer read for the chat with [peer] (from the friend, or a sibling's
  /// copy): applied when newer than the one held, its time clamped to our own
  /// receive time (decision 13). Always finished.
  bool takeTimer(int peer, String plaintext, DateTime receivedAt);
}
