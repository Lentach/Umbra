import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../utils/e2e_diag_log.dart';
import '../contacts/contact_record.dart';
import '../contacts/contact_store.dart';
import 'box_client.dart';
import 'box_wire.dart';
import 'queue_keys.dart';

/// This device's push address as the box takes it: an FCM token, or a Web
/// Push subscription as `PushSubscription.toJSON()` (wire.md, box bullet).
typedef BoxPushTarget = ({NotifierPlatform platform, String token});

/// What notifier registration needs from the platform push layer.
abstract interface class BoxPushSource {
  /// Null when this device cannot take a challenge NOW: push unsupported or
  /// not permitted, no token yet, or the app is not in the foreground (the
  /// challenge code reaches the running app only).
  Future<BoxPushTarget?> target();

  /// The token or subscription changed (FCM rotation, a new subscription).
  Stream<void> get targetChanged;

  /// The code of every `notifier_challenge` push, decoded ([kBoxCodeBytes]).
  Stream<Uint8List> get challengeCodes;

  /// A code the platform kept for [target] while no running app took it
  /// (web: the push worker's copy in IndexedDB), and when it arrived. Taking
  /// it removes it. Null when there is none, or it was pushed to another
  /// target.
  Future<({Uint8List code, DateTime at})?> keptCode(BoxPushTarget target);
}

/// A queue owed a notifier: its record entry, its key, its nid bytes.
typedef _Owed = ({ContactQueue queue, BoxQueueAuth auth, Uint8List nid});

/// Box push registration (metadata-privacy E9, owner decisions 2, 23, 32,
/// 34, 35, 79): a notifier on every NORMAL inbound contact queue this device
/// owns — never on its request queue (decision 2) or its self-queues, current
/// or retiring (decision 32), which live outside the contact records, and
/// never on a `blocked` or `former` contact's queue (decision 35: the box
/// cannot know a block, and a blocked peer holding the sid could ring an
/// offline device) — so a box message wakes a closed app (decision 77: on
/// Web Push the wake-up carries the queue's nid and waiting count; on FCM it
/// is a bare `{type:'new_message'}`). A contact blocked AFTER its notifier
/// was activated keeps it until the queue is deleted (accepted residual).
///
/// Registration is the box's two-step challenge, one per TOKEN (wire.md,
/// decision 34): step 1 makes the box push a code to the target, step 2
/// brings the code back with every owed queue, each entry signed by its own
/// queue key, [kBoxNotifierBatchMax] to a frame. A code the box refuses
/// whole is a stray from an earlier challenge, and the next one is awaited.
/// A code that never comes ends the pass — push does not reach this app now
/// — and so does a target the box refuses (`invalid_payload`). Either way
/// that target RESTS for `park` (15 min) before it is tried again: every
/// further challenge would only spend the 30 / 15 min budget, shared by
/// every device behind the same IP, and a web page re-runs on every return
/// to the screen. A new target goes ahead at once. A code that arrives
/// AFTER its pass gave up (a slow push) is still tried once, before any new
/// challenge: the box keeps it live 10 min. A queue the box refuses in a
/// batch is gone; the store remembers the refusal and the queue is offered
/// again only after `refusedRest` (24 h), across launches: each offer costs
/// a push to the device, and an iPhone that challenged on every launch lost
/// its notifications (decisions 137, 164).
///
/// A challenge with no code is remembered in the store too, per target, and
/// the rest GROWS with every one in a row: `park`, then ×4 each time, up to
/// `restMax` (15 min, 1 h, 4 h, 16 h, 24 h). In memory alone, every launch
/// asked again, and on an iPhone every ask is a card (an iPhone where the
/// worker's message never reached the page showed one per launch). While it
/// waits, and at the start of every pass, the registrar also takes the code
/// the platform kept ([BoxPushSource.keptCode]): the same code by a second
/// road, and a push that came after the app was closed.
///
/// The box keeps a code live 10 min and takes more queues under it, so the
/// last code that activated is reused, in memory only, for queues owed
/// within `codeReuse` (9 min) of its challenge on the same target (decision
/// 79): every challenge is a push, and on an Apple endpoint a card that
/// flashes (decision 164). A reused code the box refuses whole
/// (expired, box restarted) is dropped, and the pass challenges as before.
///
/// What was activated, and under which target, is kept in the store's
/// `boxntf_v1` row, so a queue is activated once per push target, not once
/// per launch. A new target (token rotation) re-registers every queue.
class BoxNotifiers {
  BoxNotifiers({
    required BoxClient box,
    required ContactStore store,
    required BoxPushSource push,
    Duration codeWait = const Duration(seconds: 30),
    Duration park = const Duration(minutes: 15),
    Duration codeReuse = const Duration(minutes: 9),
    Duration refusedRest = const Duration(hours: 24),
    Duration codePoll = const Duration(seconds: 1),
    Duration restMax = const Duration(hours: 24),
    DateTime Function()? now,
  }) : _box = box,
       _store = store,
       _push = push,
       _codeWait = codeWait,
       _parkFor = park,
       _codeReuse = codeReuse,
       _refusedRest = refusedRest,
       _codePoll = codePoll,
       _restMax = restMax,
       _now = now ?? DateTime.now;

  final BoxClient _box;
  final ContactStore _store;
  final BoxPushSource _push;
  final Duration _codeWait;
  final Duration _parkFor;
  final Duration _codeReuse;
  final Duration _refusedRest;
  final Duration _codePoll;
  final Duration _restMax;
  final DateTime Function() _now;

  StreamSubscription<void>? _changes;
  Timer? _retry;

  /// A target resting after it failed (see the class doc).
  String? _parked;

  /// The last code that activated, its target, and when its challenge was
  /// asked. In memory only: never stored, never logged (decision 79).
  ({Uint8List code, String target, DateTime at})? _code;

  /// Nids the box refused in a batch: their queues are gone. The store keeps
  /// the same across launches; this set covers a write that failed.
  final Set<String> _gone = {};

  /// A code that arrived while no pass was waiting for one, and when.
  ({Uint8List code, DateTime at, String? target})? _late;

  /// The target of the last challenge the box took: whose code a late one is.
  String? _challenged;
  StreamSubscription<Uint8List>? _codes;
  bool _running = false;
  bool _again = false;
  bool _disposed = false;

  /// The target as the `boxntf_v1` row records it: SHA-256(platform 0x00
  /// token).
  static String targetId(BoxPushTarget target) => boxB64(
    sha256
        .convert(utf8.encode('${target.platform.name}\x00${target.token}'))
        .bytes,
  );

  /// Follows target changes.
  void start() {
    _changes ??= _push.targetChanged.listen((_) => run());
    _codes ??= _push.challengeCodes.listen(_onCode);
  }

  /// A pass in flight reads its own inbox. Any other code is a slow push of
  /// a challenge whose pass gave up: the next pass tries it before asking
  /// for a new one.
  void _onCode(Uint8List code) {
    if (_running || _disposed) return;
    _late = (code: code, at: _now(), target: _challenged);
    run();
  }

  /// Registers every queue still owed. Overlapping triggers run one pass,
  /// then one more if any came in meanwhile.
  void run() {
    if (_disposed) return;
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    unawaited(_loop());
  }

  void dispose() {
    _disposed = true;
    _code = null;
    _late = null;
    _retry?.cancel();
    unawaited(_changes?.cancel());
    unawaited(_codes?.cancel());
  }

  bool get _live => !_disposed && _store.isOpen;

  /// Whether the box refused [nid] within `refusedRest` before [now]. A
  /// refusal stamped in the future (the clock moved back) rests nothing.
  bool _refusedLately(String nid, DateTime now) {
    final at = _store.notifierRefusedAt(nid);
    if (at == null) return false;
    final age = now.difference(at);
    return !age.isNegative && age < _refusedRest;
  }

  Future<void> _loop() async {
    try {
      do {
        _again = false;
        await _pass();
      } while (_again);
    } on Object catch (e) {
      E2eDiagLog.add('BOX_NOTIFIER_FAILED', {
        'error': e.runtimeType.toString(),
      });
    } finally {
      _running = false;
    }
  }

  Future<void> _pass() async {
    if (_store.notifiersUnsupported) return;
    final target = await _push.target();
    if (target == null) return;
    final id = targetId(target);
    if (_code?.target != id) _code = null;
    var late = _late;
    _late = null;
    final now = _now();
    final owed = <_Owed>[
      for (final record in _store.all)
        if (record.state != ContactState.blocked &&
            record.state != ContactState.former)
          for (final queue in record.queues)
            if (!_gone.contains(queue.nid) &&
                !_refusedLately(queue.nid, now) &&
                !_store.notifierActive(queue.nid, id))
              if ((
                QueueKeys.authOf(queue),
                boxB64Decode(queue.nid, kBoxNidBytes),
              ) case (final BoxQueueAuth auth, final Uint8List nid))
                (queue: queue, auth: auth, nid: nid),
    ];
    if (owed.isEmpty || !_live) return;
    // Taken only now that it can be used: the read removes it, and a pass on
    // a store still closed, or with nothing owed, would have thrown it away.
    if (await _kept(target) case final kept?) {
      late = (code: kept.code, at: kept.at, target: id);
    }
    if (!_live) {
      // The store closed during the read: the code waits for the next pass.
      if (!_disposed) _late = late;
      return;
    }
    if (id == _parked && late == null) return;
    final cached = _code;
    if (cached != null && _now().difference(cached.at) < _codeReuse) {
      switch (await _activate(owed, cached.code, id)) {
        case BoxCode.authFailed:
          // Expired, or the box restarted: challenge as before.
          _code = null;
          if (!_live) return;
        case BoxCode.rateLimited || null:
          return;
        case _:
          _code = null;
          return;
      }
    }
    if (late != null &&
        late.target == id &&
        _now().difference(late.at) < _codeReuse) {
      final refused = await _activate(owed, late.code, id);
      // `_activate` answers null for a success AND for a frame that never
      // reached the box (offline, a closed store): only an owed queue the
      // box has now answered for proves the code was used.
      final reached = owed.any(
        (o) =>
            _gone.contains(o.queue.nid) ||
            _store.notifierActive(o.queue.nid, id),
      );
      if (refused == null && reached) {
        await _delivered(id);
        if (id == _parked) {
          _parked = null;
          _retry?.cancel();
        }
        return;
      }
      if (refused == null) {
        // Not used: still good for the next pass.
        _late = late;
        return;
      }
      if (refused == BoxCode.rateLimited) {
        // `_later` took the timer that ends the rest: rest again, or this
        // target would stay parked until a restart.
        if (id == _parked) _park(id);
        return;
      }
      // Dead (`auth_failed`): a resting target keeps resting.
      if (refused != BoxCode.authFailed || id == _parked || !_live) return;
    } else if (id == _parked) {
      return;
    }
    if (_restLeft(id, _now()) case final left?) {
      // A launch inside the rest of an earlier one: no challenge, no card.
      _park(id, left);
      return;
    }
    // Listening BEFORE the challenge: the push may beat its ack.
    final inbox = <Uint8List>[];
    Completer<void>? wake;
    final listening = _push.challengeCodes.listen((code) {
      inbox.add(code);
      final waiting = wake;
      if (waiting != null && !waiting.isCompleted) waiting.complete();
    });
    try {
      final asked = _now();
      switch (await _box.challengeNotifier(target.platform, target.token)) {
        case BoxOk():
          _challenged = id;
        case BoxRefused(code: BoxCode.rateLimited, :final retryAfter):
          _later(retryAfter);
          return;
        case BoxRefused(code: BoxCode.invalidPayload):
          // The box refuses the TARGET: every retry would get the same.
          _park(id);
          return;
        case BoxRefused() || BoxUnknown():
          return;
      }
      final clock = Stopwatch()..start();
      final tried = <String>{};
      while (_live) {
        Uint8List? code;
        if (inbox.isNotEmpty) {
          code = inbox.removeAt(0);
        } else {
          final kept = await _kept(target);
          if (kept != null && _now().difference(kept.at) < _codeReuse) {
            code = kept.code;
          } else if (inbox.isNotEmpty) {
            code = inbox.removeAt(0);
          }
        }
        // The same code by both roads is tried once.
        if (code != null && !tried.add(boxB64(code))) code = null;
        if (code == null) {
          final left = _codeWait - clock.elapsed;
          if (left <= Duration.zero) {
            final now = _now();
            final count = await _store.markNotifierNoCode(id, now)
                ? _store.notifierNoCode(id)?.count ?? 1
                : 1;
            E2eDiagLog.add('BOX_NOTIFIER_NO_CODE', {
              'platform': target.platform.name,
              'n': count,
            });
            _park(id, _restAfter(count));
            return;
          }
          // Until a code comes by the stream, or the next look at the kept
          // one.
          final waiting = wake = Completer<void>();
          final tick = Timer(left < _codePoll ? left : _codePoll, () {
            if (!waiting.isCompleted) waiting.complete();
          });
          await waiting.future;
          tick.cancel();
          wake = null;
          continue;
        }
        // A stray code (an earlier challenge's) is refused whole on the first
        // frame; then the next code is awaited.
        final refused = await _activate(owed, code, id);
        if (refused == BoxCode.authFailed) continue;
        await _delivered(id);
        // Used: the platform's copy of it goes too (a no-op if it came that
        // way).
        await _kept(target);
        if (refused == null) _code = (code: code, target: id, at: asked);
        return;
      }
    } finally {
      await listening.cancel();
    }
  }

  /// The code the platform kept for [target], or null: none, or a read that
  /// failed or did not answer in 3 s (the stream and the next pass still
  /// stand; a read with no end would hold the whole registrar).
  Future<({Uint8List code, DateTime at})?> _kept(BoxPushTarget target) async {
    try {
      return await _push
          .keptCode(target)
          .timeout(const Duration(seconds: 3), onTimeout: () => null);
    } on Object {
      return null;
    }
  }

  /// A code reached the app (and the box did not call it a stray): the
  /// no-code count of [id] starts again.
  Future<void> _delivered(String id) async {
    if (_store.notifierNoCode(id) != null) await _store.clearNotifierNoCode();
  }

  /// The rest after [count] challenges in a row with no code.
  Duration _restAfter(int count) {
    var rest = _parkFor;
    for (var i = 1; i < count && rest < _restMax; i++) {
      rest *= 4;
    }
    return rest < _restMax ? rest : _restMax;
  }

  /// What is left at [now] of the rest the store recorded for [id], or null.
  /// A miss stamped in the future (the clock moved back) rests nothing.
  Duration? _restLeft(String id, DateTime now) {
    final miss = _store.notifierNoCode(id);
    if (miss == null) return null;
    final age = now.difference(miss.at);
    final rest = _restAfter(miss.count);
    return age.isNegative || age >= rest ? null : rest - age;
  }

  /// Activates [owed] with [code], a frame at a time, recording each frame's
  /// accepted nids as it lands. Null when every frame answered; else the
  /// refusal that ended it (`auth_failed` on the first frame = a stray code).
  Future<BoxCode?> _activate(
    List<_Owed> owed,
    Uint8List code,
    String target,
  ) async {
    var registered = 0;
    try {
      for (var start = 0; start < owed.length; start += kBoxNotifierBatchMax) {
        if (!_live) return null;
        final chunk = owed.sublist(
          start,
          min(start + kBoxNotifierBatchMax, owed.length),
        );
        final result = await _box.activateNotifiers(code, [
          for (final o in chunk) (queue: o.auth, nid: o.nid),
        ]);
        switch (result) {
          case BoxOk(value: final refused):
            final gone = {for (final nid in refused) boxB64(nid)};
            _gone.addAll(gone);
            if (gone.isNotEmpty) {
              await _store.markNotifiersRefused(gone, _now());
            }
            final active = [
              for (final o in chunk)
                if (!gone.contains(o.queue.nid)) o.queue.nid,
            ];
            if (active.isNotEmpty &&
                !await _store.markNotifiers(active, target)) {
              return null;
            }
            registered += active.length;
          case BoxRefused(code: BoxCode.rateLimited, :final retryAfter):
            _later(retryAfter);
            return BoxCode.rateLimited;
          case BoxRefused(:final code):
            // Past the first frame the code was good: not a stray.
            return start == 0 ? code : null;
          case BoxUnknown():
            return null;
        }
      }
      return null;
    } finally {
      if (registered > 0) {
        E2eDiagLog.add('BOX_NOTIFIERS', {
          'registered': registered,
          'owed': owed.length,
        });
      }
    }
  }

  void _later(Duration? retryAfter) {
    _retry?.cancel();
    _retry = Timer(retryAfter ?? const Duration(minutes: 1), run);
  }

  /// Rests [id] for [rest] (`park` when not given), then runs a pass.
  void _park(String id, [Duration? rest]) {
    _parked = id;
    _code = null;
    _retry?.cancel();
    _retry = Timer(rest ?? _parkFor, () {
      _parked = null;
      run();
    });
  }
}
