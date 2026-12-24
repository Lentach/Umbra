import 'shell_notice.dart';

/// The end of a friendship the box carries, whoever made it (E15j, decision
/// 107): our own, a `goodbye` read, and the goodbye to every friend when the
/// account is deleted (decision 113).
abstract interface class FriendshipEnd {
  /// A friendship ended: the friends lists re-read the store, and the shell
  /// notifies. The chat list is left to the removal ([onEnded]'s, or the
  /// caller's), never refreshed first.
  ShellNotice get changed;

  /// A friendship ended from another device (a friend's `goodbye`, a sibling's
  /// copy of ours): its chat and history go, and what waited for the person
  /// becomes failed rows. For a goodbye read here this call alone brings that
  /// about. `ConnectionProvider` wires `FriendsProvider.onBoxFriendshipEnded`.
  void Function(int user)? get onEnded;
  set onEnded(void Function(int user)? callback);

  /// Ends the friendship made over the box with [user] — or, for a [block], any
  /// request pending over the box with it: our siblings are told FIRST, then a
  /// `goodbye` goes to each of its devices this device holds an address for
  /// (best effort), then our queues for it are deleted and the record goes or
  /// stays `blocked`. Throws [StateError] — nothing ended, nothing sent to the
  /// peer — when a sibling's copy did not go: a sibling that never hears of it
  /// would keep writing into queues the peer deletes (review). The chat and its
  /// history are the caller's (`FriendsProvider` removes them right after,
  /// while the chat row still names the peer).
  Future<void> end(int user, {required bool block});

  /// A `goodbye` read from [user] — a friend the box carries, whoever made the
  /// friendship (decision 107) — or a sibling's copy of ours: the same local
  /// end, with no goodbye sent. A read that outlived its session
  /// (`ReadChains.stale`) ends nothing: the friend would be another account's.
  /// False: not finished, the frame is offered again.
  Future<bool> takeGoodbye(int user, {required bool block});

  /// The account is about to be deleted: a goodbye is sealed for every device
  /// of every friend, and nothing leaves yet. Returns the step that sends
  /// them, for after the server confirmed the delete.
  Future<Future<void> Function()> sealAccountGoodbyes({
    Duration budget = const Duration(seconds: 10),
    Duration sendBudget = const Duration(seconds: 10),
  });
}
