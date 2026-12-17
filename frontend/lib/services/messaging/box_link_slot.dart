import '../box/box_first_contact.dart';
import '../box/box_friends.dart';
import '../box/box_media_fetcher.dart';
import '../box/box_outbox.dart';
import '../box/box_sibling_alive.dart';
import '../box/box_siblings.dart';
import '../profile/profile_photos.dart';

/// The signed-in account's box as the messaging code reads it (plan appendix
/// B). A null link means the box is not wired: whatever needs it waits or
/// fails, as each reader says.
abstract interface class BoxLinkSource {
  /// Where a message goes: the box, the only path. Null = no route: every
  /// send fails.
  BoxOutbox? get outbox;

  /// This account's own devices over the box (sibling queues): where a
  /// sibling's handoff is stored and its ack sent. Null = sibling entries
  /// wait.
  BoxSiblingLink? get siblings;

  /// Friendships moving onto the box (item 5, decision 47): where a friend's
  /// queue handoff is stored and acknowledged, and whether this device is on
  /// the box at all. Null = friend handoffs wait and no composer notice shows.
  BoxFriendLink? get friends;

  /// First contact over the box (slice (f), decisions 52–55): the records a
  /// request makes and the queue it offers. Null = every request fails.
  BoxFirstContactLink? get firstContact;

  /// This account's box attachment copies (decision 40): kept on send and
  /// arrival, read to display. Null = box attachments neither download nor
  /// show.
  BoxMediaFetcher? get media;

  /// This account's own profile photo and its friends' (decision 138). Null =
  /// no photo is sent, fetched or changed.
  ProfilePhotos? get profilePhotos;

  /// When each own sibling was last heard, the daily `alive` this device owes
  /// it and the user's "Keep" (decisions 101 B, 103). Null = nothing is
  /// stamped, sent or asked. Kept by [BoxLinkSlot.reset].
  BoxSiblingAlive? get alive;
}

/// The six links an attach hands over; the sibling clock travels beside them
/// because a reset keeps it.
final class BoxLinks {
  const BoxLinks({
    this.outbox,
    this.siblings,
    this.friends,
    this.firstContact,
    this.media,
    this.profilePhotos,
  });

  final BoxOutbox? outbox;
  final BoxSiblingLink? siblings;
  final BoxFriendLink? friends;
  final BoxFirstContactLink? firstContact;
  final BoxMediaFetcher? media;
  final ProfilePhotos? profilePhotos;
}

/// The slot `ConnectionProvider` wires the account's box into. It changes
/// only through [attach] and [reset]: the shell's own resets (`clearAll`, a
/// fresh connect) never touch it.
abstract interface class BoxLinkSlot implements BoxLinkSource {
  /// The box session of a connect is wired: every link is replaced by
  /// [links], and the sibling clock by [alive] (named, so that no caller
  /// drops the clock by leaving it out).
  void attach(BoxLinks links, {required BoxSiblingAlive? alive});

  /// The box is taken away (a logout, a revoked device's retire, a new device
  /// life): the six links go null; [alive] stays.
  void reset();
}
