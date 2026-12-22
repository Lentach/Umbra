import '../../models/message_model.dart';
import '../box/box_device_list_refresh.dart';
import 'shell_notice.dart';

/// Which reset of the device lists' RAM state the shell asks for: every one
/// forgets this connect's lookups and a pending retry; a fresh connect and a
/// sign-out also forget which stale views were answered.
enum ListReset { freshConnect, reconnect, signOut, dispose }

/// What the sender's verified device list says about the device that made a
/// frame ([DeviceLists.judgeOrigin]).
enum OriginVerdict {
  /// Named live, or device 1 of an account whose list cannot be verified
  /// now: the frame is read.
  live,

  /// Named REVOKED by the held list: a verdict, the frame is finished
  /// unread.
  revoked,

  /// Not named, or no list could be verified: the frame waits, for as long
  /// as the box could still redeliver it.
  undecided,
}

/// The device lists the box code reads and moves: this connect's lookups and
/// the session pre-build behind each (decisions 21, 38, 51), what a list says
/// about a frame's origin, the lists devices carry to each other inside E2E
/// (slice (e), E50a-E50f), and who is covered or live by the lists held. The
/// one place a messaging module asks the server for a device list.
///
/// A frame never times a lookup of a list that is held: a lookup at the
/// moment a frame is read or sent would name the pair to the server (E50f,
/// decision 21).
abstract interface class DeviceLists implements ListReadiness {
  /// A user's lookup and the pre-build behind it went through: what waited
  /// for its sessions may go.
  ShellNotice get ready;

  /// A pass over the lists was started ([refresh], or a carried list that
  /// moved one): what a device is still owed may go again.
  ShellNotice get refreshed;

  /// Looks up every device list a box send reads, unless this connect
  /// already verified it. Called when E2E or the account socket becomes
  /// ready and when the contact store opens late — never by a send
  /// (decision 21). A lookup before E2E is ready fails locally, emits
  /// nothing, and is looked up again when E2E-ready calls this.
  void refresh();

  /// The E2E layer dropped [user]'s verified list (a rebuild request, an
  /// identity change, the own account's `deviceListChanged`): a box send
  /// that reads it waits for a fresh lookup.
  void invalidate(int user);

  /// Is the device that PRODUCED [m]'s ciphertext still live in the sender's
  /// verified device list (spec §12 amendments (e)/(xxvii))?
  ///
  /// Fail-closed, but only on VERIFIED data, and never with a terminal
  /// verdict on a row: a refused row is never stamped `[Decryption failed]`.
  /// Nothing failed here — we either refused a revoked sender or do not yet
  /// know.
  ///
  /// Never times a lookup of a list it holds: a box frame must not name the
  /// pair to the server at the moment it is read (E50f). A list held by NO
  /// verified copy is asked once; a failed lookup refuses device ≥ 2 and
  /// accepts device 1 (§5.5 refuses to revoke a primary at all).
  Future<OriginVerdict> judgeOrigin(MessageModel m);

  /// Whether friend [user]'s VERIFIED list names [device] live: the held
  /// list, else one lookup. False when it cannot be verified. A
  /// friend is never looked up here (E114e): its lookup is a search that
  /// spends one-time pre-keys and names the pair (E15h), and this runs on
  /// frame reads — a frame never times a lookup.
  Future<bool> friendDeviceIsLive(int user, int device);

  /// Adopts the device list friend [user]'s device carried ([json]: the
  /// authorization record) — outside Signal on a request-queue handoff, or
  /// a `list_update` inside it (slice (e), E50a/E50b). A list that moved
  /// re-reads what the box derives from it: this connect's entry for the
  /// user and the session pre-build ([refresh]). Never a server lookup
  /// unless the DAK is not the one the server served. True when a device the
  /// held list named live no longer is (a revoke: the caller runs the
  /// handoff pass, which rotates our queue, E50e).
  Future<bool> adoptCarried(int user, Object? json);

  /// Reacts to the claim a box frame from [boxDevice] of [sender] makes
  /// about the device lists it was addressed from (spec §12 (xv)/(xvi),
  /// E50f).
  ///
  /// Deliberately modest: a view of OUR list older than ours is answered with
  /// our list into that device's queue, and a durable diagnostic is kept when
  /// our OWN verified data confirms the sender is frozen. A claim by itself
  /// never changes trust, never blocks a send, never raises the identity
  /// surface (I7), and never times a lookup: a lookup timed by a box frame
  /// would name the pair; the sender's own announcements carry its list
  /// (decision 51).
  void heardClaim(int sender, Object? rawClaim, {required int boxDevice});

  /// Whether [peer] is a friend made over the box (owner decision 52): the
  /// server does not know the pair, so no request naming it
  /// (`requestSessionRebuild`) is ever made for it.
  bool isBoxOnly(int peer);

  /// Whether the chat with [peer] shows the "older app" notice (owner
  /// decision 48): this device is on the box, [peer] is a friend, and its
  /// messages cannot go out because some live device of the friend has
  /// handed us no queue — the peer half of the frame sender's route rule,
  /// read from the same record and list. Never blocks a send.
  bool friendPending(int peer);

  /// This device's id and the device ids the own VERIFIED list names live —
  /// what the box's rotation on revoke (E6/E7) acts on. Null when E2E is not
  /// ready, the device id is not confirmed by `socketReady` (a guess would
  /// let this device prune the real one), or the list cannot be verified
  /// now. Read from the verified cache when held; never tied to a send.
  Future<({int self, Set<int> live})?> ownLive();

  /// The device ids friend [user]'s VERIFIED list names live, which the
  /// box's friend handoff hands to; null when it cannot be verified now.
  Future<Set<int>?> friendLive(int user);

  /// [friendLive] from the HELD list only: never a fetch (the upgrade
  /// one-shot's quiet pass).
  Future<Set<int>?> cachedFriendLive(int user);

  /// Whether a handoff to friend [user]'s [device] can be sealed with NO
  /// server fetch: a held list names it live and its session exists and
  /// needs no rebuild (the seal then asks no list and builds no session).
  Future<bool> friendSessionUsable(int user, int device);

  /// The device ids friend [user]'s HELD verified list names revoked — what
  /// the box's handoff pass rotates our queue away from (slice (e), E50e).
  /// Never a lookup: a list not held names nothing.
  Future<Set<int>?> friendRevoked(int user);

  /// This account's device list as its authorization record — what a
  /// request-queue handoff carries (decision 50). Null when not enrolled or
  /// not verifiable now. The own list names only the caller.
  Future<Map<String, dynamic>?> ownList();

  /// The shell's reset of [kind].
  void reset(ListReset kind);
}
