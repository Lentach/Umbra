import 'dart:typed_data';

import '../contacts/contact_record.dart';
import 'box_friend_gate.dart';
import 'box_wire.dart';

/// What one [BoxOutbox.deliver] came to (E93a).
enum BoxSendOutcome {
  /// The box answered ok: stored, or pushed for a `live` frame.
  taken,

  /// `queue_full`: that device has not read its queue for a while (128
  /// waiting, I3). Sending to it again before it drains is wasted, and
  /// every frame sealed to it moves its Signal chain further ahead.
  full,

  /// The box refused it, or it could not be sealed: a person may try again,
  /// nothing here does.
  failed,

  /// Nobody has it, and it may go later: it never left this device (no
  /// connection, or the friend gate closed while it was sealed), or the box
  /// could not take it now (its limits, a fault of its own). Owed like
  /// [failed].
  notSent,

  /// The frame went out but its answer never came: the box's timeout, a
  /// socket that dropped meanwhile, an answer this client cannot read. The
  /// box may have stored it — a browser flushes a frame it held when the
  /// network returns (F5) — so it is neither taken nor refused. Owed like
  /// [failed]; a box action stands on it (E19l).
  unknown;

  /// The box took this frame or answered that its queue is full: nothing
  /// more is owed to that device for it (a full one is paused, E93a).
  bool get takenOrFull => this == taken || this == full;
}

/// The longest an inbox may hold up the line ([BoxLine.reading]), however much
/// still comes.
const Duration kBoxCatchUpLimit = Duration(minutes: 5);

/// Where the box connection stands for the messages that wait in line (#479).
enum BoxLine {
  /// There is none: nothing is asked for, and nothing sealed.
  down,

  /// It is there, and what the box held for this device is still being read.
  reading,

  /// That is read, once on this connection: what waits goes.
  open,
}

/// The connection as the line of waiting messages asks for it. `BoxSession` is
/// the one implementation; a stand-in outbox that is not one is always open.
abstract interface class BoxLineOutbox {
  BoxLine get line;

  /// The number of the connection there is, or was last: each has its own.
  int get connection;
}

/// The send side of the box (metadata-privacy PR3.1 slice (c)): what the
/// messaging send path needs, and nothing of how the box is reached.
/// `BoxSession` is the one implementation.
abstract interface class BoxOutbox {
  /// [peerUserId]'s box address per peer device id, from the contact record
  /// — whether or not the box is connected right now, so a covered peer's
  /// send fails at [deliver] instead of taking the old path. Empty when
  /// there is no record (the store is closed, or no such contact) or the
  /// peer is not a friend.
  Map<int, ContactOutbound> addressesFor(int peerUserId);

  /// This account's OWN other devices' self-queue addresses by device id
  /// (sibling queues part B, E5): where a sent copy goes. Only siblings
  /// whose handoff this device stored; whether a device is live is the own
  /// verified list's call, never this map's.
  Map<int, ContactOutbound> siblingAddresses();

  /// Every friend with at least one box address: the peers whose device
  /// lists the connect re-verifies (decision 21).
  Iterable<int> coveredPeers();

  /// Seals [body] (a `BoxFrame`) to [to] and sends it, kept as [mode] says
  /// (none = an ordinary send). [BoxSendOutcome.taken] only when the box
  /// answered ok; [BoxSendOutcome.full] when the queue is full.
  Future<BoxSendOutcome> deliver(
    ContactOutbound to,
    Uint8List body, {
    BoxSendMode? mode,
  });

  /// A fresh local message id (decision 14) for a message this device
  /// sends, from the counter box deliveries draw on; null when the store
  /// could not commit one.
  Future<int?> nextLocalId();

  /// Uploads [framed] (the file's ciphertext padded to a ladder rung,
  /// `frameMediaToRung`) ONCE, against [to]'s queue, whose daily budget pays
  /// (E17a). A bad address or a body off the ladder is refused with nothing
  /// sent.
  Future<BoxResult<BoxMediaRef>> uploadMedia(
    ContactOutbound to,
    Uint8List framed,
  );

  /// The framed body of media [id]; [BoxCode.notFound] once the box dropped
  /// it (14 days, D8) or never held it.
  Future<BoxResult<Uint8List>> downloadMedia(Uint8List id);

  /// Deletes media [id] from the box with the secret its upload returned
  /// (plan D3, delete for everyone). Nothing is sent for a malformed pair.
  Future<BoxResult<void>> deleteMedia(Uint8List id, Uint8List secret);
}

/// The friend lane of the send side (the write gate, `box_friend_gate.dart`):
/// a permit is taken BEFORE Signal seals and travels with every write to a
/// friend's queue. `BoxSession` is the one implementation; a stand-in outbox
/// that is not one is not gated.
abstract interface class BoxFriendGateOutbox {
  /// A permit to seal for [friend], or null while the gate is closed.
  FriendPermit? permitFor(
    int friend, {
    Iterable<ContactOutbound> to = const [],
    bool goodbye = false,
  });

  /// [BoxOutbox.deliver] under [permit]; refused (not written) unless the
  /// gate is open at the write.
  Future<BoxSendOutcome> deliverFriend(
    ContactOutbound to,
    Uint8List body, {
    BoxSendMode? mode,
    FriendPermit? permit,
  });

  /// [BoxOutbox.uploadMedia] under [permit].
  Future<BoxResult<BoxMediaRef>> uploadMediaFriend(
    ContactOutbound to,
    Uint8List framed, {
    FriendPermit? permit,
  });
}
