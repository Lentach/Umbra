import 'dart:async';
import 'dart:math' as math;

/// How long a failed lookup waits before [BoxDeviceListRefresh] tries it
/// again; the last delay repeats.
const List<Duration> kBoxDeviceListRetryDelays = [
  Duration(seconds: 5),
  Duration(seconds: 30),
  Duration(minutes: 2),
  Duration(minutes: 5),
];

/// Whether a user's device list was looked up this connect, as a box send
/// asks it: the send waits for the lookup and never starts one.
abstract interface class ListReadiness {
  /// This connect's lookup of [userId]'s list and the session pre-build
  /// after it — running, done or failed; null when none has started, which
  /// a send must treat as a failure.
  Future<void>? readyFor(int userId);
}

/// Makes sure every device list a box send reads — the covered peers' and
/// the account's own — is verified this connect (metadata-privacy PR3.1
/// slice (c), owner decision 21), and ONLY at moments that are not a send:
/// each connect once E2E and the account socket are ready, a contact store
/// that opened late, a list the E2E layer dropped, and this class's own
/// retry backoff. A box send waits for its lists' entries here and never
/// looks a list up itself: a lookup on the account socket timed by a send
/// names the pair (a peer's list) or the sender (the own list) at the
/// moment of an otherwise unlinkable box frame. What `fetch` asks the
/// server is its owner's call: since slice (e) (decision 51) a peer's list
/// that is already held is kept, and E2E announcements move it.
///
/// Each verified list is followed by that user's session PRE-BUILD
/// (decision 38, E38a): every box-covered device on it that has no usable
/// Signal session gets one now, so the pre-key bundle fetch lines up with
/// the connect, a list change or this backoff — never with a send, which
/// fails rather than fetch (E38b). An entry is ready only after both, and
/// a failed pre-build fails the entry like a failed lookup.
class BoxDeviceListRefresh implements ListReadiness {
  BoxDeviceListRefresh({
    required Iterable<int> Function() users,
    required Future<void> Function(int userId) fetch,
    Future<void> Function(int userId)? prebuild,
    void Function(int userId)? onReady,
    List<Duration> retryDelays = kBoxDeviceListRetryDelays,
  }) : _users = users,
       _fetch = fetch,
       _prebuild = prebuild,
       _onReady = onReady,
       _retryDelays = retryDelays;

  final Iterable<int> Function() _users;
  final Future<void> Function(int userId) _fetch;
  final Future<void> Function(int userId)? _prebuild;

  /// Told each time a pass of a user — lookup and pre-build — went
  /// through: what waited on no route may go now (slice (g): a read receipt
  /// for the chat on screen).
  final void Function(int userId)? _onReady;
  final List<Duration> _retryDelays;

  final Map<int, Future<void>> _entries = {};
  final Set<int> _failed = {};
  Timer? _retry;
  int _retries = 0;

  @override
  Future<void>? readyFor(int userId) => _entries[userId];

  /// Looks up every list that has no entry yet or whose last lookup failed.
  void refresh() {
    for (final user in _users()) {
      if (_entries.containsKey(user) && !_failed.contains(user)) continue;
      _start(user);
    }
  }

  /// The verified list of [userId] was dropped: look it up again. A list
  /// this connect never looked up is left to [refresh].
  void invalidate(int userId) {
    if (_entries.containsKey(userId)) _start(userId);
  }

  /// A new connect or a logout: every entry goes, and so does a pending retry.
  void reset() {
    _retry?.cancel();
    _retry = null;
    _retries = 0;
    _entries.clear();
    _failed.clear();
  }

  void _start(int user) {
    _failed.remove(user);
    // One pass per user at a time: a pass started while the last one is
    // still pre-building (a rebuild request's invalidation) waits for it,
    // so it never reads a session that pass is rebuilding as usable.
    final previous = _entries[user];
    final lookup = previous == null
        ? Future.sync(() => _pass(user))
        : previous.then(
            (_) => _pass(user),
            onError: (Object _) => _pass(user),
          );
    _entries[user] = lookup;
    unawaited(
      lookup.then(
        (_) {
          if (identical(_entries[user], lookup) && _failed.isEmpty) {
            _retries = 0;
          }
          _onReady?.call(user);
        },
        onError: (Object _) {
          // A lookup a reset or a newer lookup replaced decides nothing.
          if (!identical(_entries[user], lookup)) return;
          _failed.add(user);
          _retry ??= Timer(
            _retryDelays[math.min(_retries, _retryDelays.length - 1)],
            () {
              _retry = null;
              _retries++;
              refresh();
            },
          );
        },
      ),
    );
  }

  Future<void> _pass(int user) async {
    await _fetch(user);
    await _prebuild?.call(user);
  }
}
