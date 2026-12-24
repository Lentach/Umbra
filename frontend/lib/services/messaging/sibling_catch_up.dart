import '../box/box_catch_up.dart';

/// Decision 102: catch-up sync between this account's own devices. No
/// queue is where history waits (the cap stays 128): a device that comes
/// back after an absence asks ONE live sibling, quietly through that
/// sibling's self-queue, for the box messages since it was last on the box;
/// the sibling answers with one encrypted box media blob of its records,
/// imported here deduped by `(sender, wire id)`.
abstract interface class SiblingCatchUp {
  /// This device's catch-up state (presence stamp, heartbeat, the blob's
  /// crypto); replaced in tests.
  BoxCatchUp get state;
  set state(BoxCatchUp state);

  /// One presence tick: while this device is on the box it stamps that it
  /// is ([BoxCatchUp.load]/[BoxCatchUp.save]), and the first tick after a
  /// gap longer than [kCatchUpAbsence] owes a catch-up from the last stamp
  /// ([catchUpSince]). An owed catch-up stays owed — persisted, so a
  /// restart keeps it — until one sibling's box took the request, or this
  /// device has no live sibling to ask. Run at box ready, at every list
  /// refresh and by the heartbeat; never more than one at a time, and at
  /// most one request per absence.
  Future<void> tick();

  /// Sibling [device]'s `sync_req`, read from our self-queue (the reader
  /// checked the device live): answered off the reader's chain — reading
  /// every record and uploading the blob would stall every chat — once per
  /// sibling per [kCatchUpAbsence]. Always finished: the requester asks
  /// again after its next absence.
  bool takeRequest(int device, String plaintext);

  /// Sibling [device]'s `sync_resp`, read from our self-queue: the blob is
  /// downloaded, opened and imported ON the reader's chain (at most
  /// [kCatchUpMaxBytes]), so no box message stored meanwhile can race the
  /// wire-id dedup. Kept for the next offer only when it may still work
  /// (no answer from the box, the store could not say what it holds or
  /// hand out ids); a blob that is gone, damaged or not ours is finished.
  Future<bool> takeResponse(int device, String plaintext);

  /// Logout or teardown ([BoxCatchUp.reset]).
  void reset();
}
