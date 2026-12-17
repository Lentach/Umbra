/// The line a calm hold shows (the shell's `calmHoldState`).
enum CalmHoldState { waiting, checking, failed }

/// One friend's calm hold: the key its held frames claim, the device that sent
/// the first, when the first arrived (the note is stamped just before it) and
/// a ciphertext to turn into the visible hold when the key is refused.
class CalmHold {
  CalmHold({
    required this.identity,
    required this.device,
    required this.firstReceivedAt,
    required this.ciphertext,
    required this.state,
  });

  final String identity;
  final int device;
  DateTime firstReceivedAt;
  final String ciphertext;
  CalmHoldState state;
}

/// The calm holds as a module reads them: whether a friend is held, never
/// the hold itself, which is changed in place (owner, 2026-12-16: only the
/// shell holds, ends or clears a hold).
// ignore: one_member_abstracts
abstract interface class CalmHoldsView {
  /// Whether [peer]'s new-key frame waits for the person's tap.
  bool containsKey(int peer);
}

/// Friends whose new-key PreKey frame waits CALMLY for the person's tap
/// (decision 152, option C), by peer id. While one is held, nothing is sealed
/// for that friend: the friend write gate closes on it (the red key-change bar
/// never does). RAM only: the journal's next offer of the held frame makes it
/// again.
///
/// One [CalmHold] object per friend, changed in place: a tap in flight keeps
/// it and later checks it is still the one held (`identical`), so a hold must
/// never be replaced by an equal copy.
///
/// Written by the shell's box reader, the tap and the resets: a fresh connect
/// and a sign-out [clear] it, a same-account reconnect keeps it.
final class CalmHolds implements CalmHoldsView {
  final Map<int, CalmHold> _byPeer = {};

  /// The hold of [peer], or null when none waits.
  CalmHold? operator [](int peer) => _byPeer[peer];

  /// [peer]'s hold is now [hold].
  void operator []=(int peer, CalmHold hold) => _byPeer[peer] = hold;

  @override
  bool containsKey(int peer) => _byPeer.containsKey(peer);

  /// Ends [peer]'s hold; answers the hold that ended, or null when none was
  /// held (the callers kick the pump and release the frames only then).
  CalmHold? remove(int peer) => _byPeer.remove(peer);

  void clear() => _byPeer.clear();
}
