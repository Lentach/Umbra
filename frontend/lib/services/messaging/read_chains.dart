import 'dart:async';

/// Which reset of the shell reaches the read chains ([ReadChains.reset]). A
/// same-account reconnect, a disconnect and a dispose keep them.
enum ReadReset {
  /// A fresh connect: every read queued before it is stale.
  freshConnect,

  /// A sign-out: the same, and a read queued later waits for none of them.
  signOut,
}

/// The box reads in their order per sender, and the session each one belongs
/// to: what keeps a read that outlived a sign-out from writing into the
/// account signed in now (program §10 rows 15 to 17).
abstract interface class ReadChains {
  /// Runs [read] after every read queued earlier for [sender], under the
  /// session of the moment it was QUEUED ([stale]); one that threw blocks
  /// nobody.
  ///
  /// Box reads are serialised twice, on different keys:
  /// - `BoxInbox._reads`: ONE chain per box session for every journaled
  ///   delivery. An account switch builds a new session, so a read still
  ///   running in the old inbox can overlap the new one's: [stale] covers
  ///   that. The calls of the shell's `consumeBoxEntry` run only inside it.
  /// - this one, per sender. Opening a kept first contact (`_openKept`)
  ///   decrypts from a person's own accept, OUTSIDE `_reads`: it is ordered
  ///   against that sender's inbox reads only because they queue here too, so
  ///   no call site may drop the wrap.
  ///
  /// Nesting goes one way only: a read of our OWN account may queue one of a
  /// friend and wait for it (a relayed message in `_takeRelayed`; a sibling's
  /// accept copy that opens the kept first contact, `_openKept`). The other
  /// way round, or a read that queues for its own sender, waits for itself.
  Future<T> run<T>(int sender, Future<T> Function() read);

  /// True inside a read queued before the last [reset]: local ids restart at
  /// the same base for every account, so nothing of it may land in the session
  /// running now. False outside any read (a person's own accept).
  bool get stale;

  /// The shell's reset of [kind].
  void reset(ReadReset kind);
}

/// [ReadChains] in this process: a chain of futures per sender, and the
/// session's number carried by the zone a read runs in. Nothing here is kept
/// across a restart: the journal offers every unfinished delivery again.
final class ZonedReadChains implements ReadChains {
  /// The zone key a read carries its session under.
  final Object _sessionKey = Object();

  /// The end of the last read queued per sender; it never fails.
  final Map<int, Future<void>> _tails = {};

  /// The session running now: each [reset] starts another.
  int _session = 0;

  @override
  Future<T> run<T>(int sender, Future<T> Function() read) {
    final previous = _tails[sender] ?? Future<void>.value();
    // Taken when the read is QUEUED: one that starts after a sign-out and a
    // new sign-in still belongs to the old session.
    final session = _session;
    final result = previous.then(
      (_) => runZoned(read, zoneValues: {_sessionKey: session}),
    );
    _tails[sender] = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  @override
  bool get stale {
    final queuedIn = Zone.current[_sessionKey];
    return queuedIn != null && queuedIn != _session;
  }

  @override
  void reset(ReadReset kind) {
    switch (kind) {
      case ReadReset.freshConnect:
        break;
      case ReadReset.signOut:
        _tails.clear();
    }
    _session++;
  }
}
