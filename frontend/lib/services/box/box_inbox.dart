import 'dart:async';
import 'dart:typed_data';

import '../../utils/e2e_persistent_diag.dart';
import '../contacts/contact_record.dart';
import '../contacts/contact_store.dart';
import 'box_client.dart';
import 'box_frame.dart';
import 'box_wire.dart';
import 'queue_keys.dart';
import 'queue_seal.dart';

/// Hands one journaled delivery to the app: decrypt, store, show. True when
/// the app is finished with it (stored, or refused for good); false to be
/// offered again by the next [BoxInbox.drain].
typedef BoxInboxConsumer = Future<bool> Function(BoxInboxEntry entry);

/// How long the box must have brought nothing before all it held is taken to
/// be here ([BoxInbox.quietFor]): longer than one round trip on a slow line.
const Duration kBoxQuiet = Duration(seconds: 3);

/// Takes every [BoxDelivery] off the box (metadata-privacy PR3.1 slice (b),
/// design §4.3): finds the queue, opens the seal, reads the [BoxFrame],
/// journals it, acks it, and offers it to [consumer].
///
/// Order, each step load-bearing — the box pushes at most 16 unacked blobs
/// per socket across EVERY queue, and re-pushes an unacked one only after a
/// resubscribe, so anything left unacked on a live socket stalls all of them:
///  * JOURNAL before ack. Once acked the box deletes the blob, so a delivery
///    the journal could not take (the store closed by a passcode re-lock, a
///    refused write) is HELD in RAM and retried by the next [drain].
///  * ACK before the app reads it, on its OWN chain: intake (journal + ack)
///    never waits for a read (E2E coming up, a device-list round trip), and
///    reads run one at a time on a second chain, in arrival order.
///  * An ack the box refused or never answered is sent again: a journal row
///    stays `acked: false` until the box confirms, and every [drain] re-acks
///    those; a refusal arms a timer for the next drain ([BoxRefused.retryAfter],
///    else [ackRetry]).
///  * A blob pushed again — its ack answer was lost — finds its journal row
///    and is only acked again: Signal never sees a ciphertext twice.
///  * Anything that is not a sealed, readable frame is acked and dropped:
///    nothing will ever read it.
///
/// This account's OWN other devices (siblings, PR3.1 sibling queues) reach it
/// on two queues, both journaled under the OWN account id — the store's:
/// this device's SELF-queue — and any it is retiring after a rotation —
/// (normal frames, like a friend's queue) and its
/// REQUEST queue, where an account-bearing frame naming this very account is
/// read (the sibling address swap). A FRIEND's account-bearing frame there is
/// journaled under the friend's id, marked as from the request queue: its
/// queue handoff (item 5, E20c; the reader takes nothing else from it).
/// Everything else on the request queue is a stranger's and stays
/// acked-and-dropped until first contact (slice (f)).
class BoxInbox {
  BoxInbox({
    required BoxClient box,
    required ContactStore store,
    QueueSeal? seal,
    DateTime Function()? now,
    this.ackRetry = const Duration(seconds: 30),
  }) : _box = box,
       _store = store,
       _seal = seal ?? QueueSeal(),
       _now = now ?? DateTime.now;

  final BoxClient _box;
  final ContactStore _store;
  final QueueSeal _seal;
  final DateTime Function() _now;

  /// When a refused ack is tried again if the box named no time.
  final Duration ackRetry;

  /// The app's reader; null until it is wired, and meanwhile deliveries
  /// wait in the journal.
  BoxInboxConsumer? consumer;

  /// Called once the reads queued so far are all done — the end of one
  /// drain's batch, where the reader sends its one delivered receipt per
  /// peer (slice (g), E61d). Never between two queued reads.
  void Function()? onReadsIdle;

  StreamSubscription<BoxDelivery>? _deliveries;
  bool _disposed = false;

  /// Journal + ack, one delivery at a time.
  Future<void> _intakes = Future<void>.value();

  /// Reads, one at a time, in the order they were queued.
  Future<void> _reads = Future<void>.value();
  final Set<String> _readQueued = <String>{};

  /// Steps of [_chain] that wait or run, and whether a read runs.
  int _steps = 0;
  bool _reading = false;

  /// When the last of them ended.
  DateTime? _doneAt;

  /// Whether all that came is read, or was offered to a reader that could
  /// read it, and nothing came for [quiet]. The box never says that it has
  /// handed over everything: after a `subscribe` it pushes at once as much as
  /// the socket window holds, then one with each ack, so a pause is the only
  /// sign.
  bool quietFor(Duration quiet) {
    final doneAt = _doneAt;
    return doneAt != null &&
        _steps == 0 &&
        !_reading &&
        _held.isEmpty &&
        // An ack without an answer holds back what comes after it.
        _ackTimer == null &&
        readable &&
        _now().difference(doneAt) >= quiet;
  }

  /// Whether what comes can be read now: the contact store is open (it closes
  /// behind the app's lock), and there is a reader that can judge.
  bool get readable => _store.isOpen && (judgeable?.call() ?? false);

  /// The box answered a `subscribe`: what those queues held comes now.
  void expectMore() => _doneAt = _movedAt = _now();

  /// When something last came of it: a delivery, the end of a message's read,
  /// the answer to a `subscribe`. An ack asked for again, or a message offered
  /// again and refused, is no sign that more is coming.
  DateTime? get movedAt => _movedAt;
  DateTime? _movedAt;

  Timer? _ackTimer;

  /// Deliveries the journal could not take yet, keyed `rid.id`, in arrival
  /// order. Bounded by the socket window: the box pushes at most 16 unacked.
  final Map<String, BoxDelivery> _held = <String, BoxDelivery>{};

  /// Completes once everything queued so far — acks and reads — has run.
  Future<void> get idle async {
    await _intakes;
    await _reads;
  }

  void start() {
    _deliveries ??= _box.deliveries.listen((d) {
      _movedAt = _now();
      unawaited(_chain(() => _intake(d)));
    });
  }

  /// Retries every held delivery, re-acks every journal row the box never
  /// confirmed, forgets read rows the box can no longer push, and queues a
  /// read of every journaled delivery the app has not finished with. Run
  /// whenever a reader may have become able to read — the box is ready, the
  /// store opened, E2E became ready — or a refused ack may be retried.
  Future<void> drain() async {
    // Whether this drain may judge the journal: E2E ready and a reader wired
    // when it STARTS (a drain that began earlier saw rows refused).
    final judging = judgeable?.call() ?? false;
    var reached = false;
    await _chain(() async {
      for (final delivery in _held.values.toList()) {
        if (_disposed) return;
        await _intake(delivery);
      }
      if (!_store.isOpen) return;
      await _store.pruneInbox(_now());
      for (final entry in _store.unackedInbox) {
        if (_disposed) return;
        final auth = _authFor(entry.rid);
        final id = boxB64Decode(entry.id, kBoxMsgIdBytes);
        if (auth != null && id != null) await _ack(entry, auth, id);
      }
      _store.pendingInbox.forEach(_queueRead);
      reached = true;
    });
    if (!judging || !reached || _disposed || consumer == null) return;
    // Outside the chain: a read may ask for another drain.
    await _reads;
    if (!_disposed) onJudged?.call();
  }

  /// Queues another read of what the journal holds of [userId]
  /// (`BoxFirstContactLink.offerAgain`), in arrival order.
  void offerAgain(int userId, {required bool requests}) {
    if (!_store.isOpen) return;
    _store.pendingInbox
        .where(
          (e) =>
              e.peerUserId == userId && (!requests || e.carriedClaim != null),
        )
        .forEach(_queueRead);
  }

  /// Whether a drain that starts now may judge the journal (E2E ready).
  bool Function()? judgeable;

  /// The end of the first drain that judged the journal, its reads done and
  /// the EMPTY journal included (the friend write gate opens on it).
  void Function()? onJudged;

  void dispose() {
    _disposed = true;
    _ackTimer?.cancel();
    unawaited(_deliveries?.cancel());
    _deliveries = null;
  }

  Future<void> _chain(Future<void> Function() step) {
    _steps++;
    final run = _intakes
        .then((_) => _disposed ? null : step())
        .catchError((Object e) {
          E2ePersistentDiag.record('BOX_INBOX_FAILED', {
            'error': e.runtimeType.toString(),
          });
        })
        .then((_) {
          _steps--;
          _doneAt = _now();
        });
    _intakes = run;
    return run;
  }

  /// One delivery through [_route]. A step that THROWS (the seal, the signer,
  /// the journal's read) leaves it held, exactly as a refused write does: it
  /// is neither journaled nor acked, so dropping it here would lose it until
  /// the box's next resubscribe, and hold a slot of the socket window until
  /// then.
  Future<void> _intake(BoxDelivery delivery) async {
    final rid = boxB64(delivery.rid);
    final slot = '$rid.${boxB64(delivery.id)}';
    _held.remove(slot);
    try {
      await _route(delivery, rid, slot);
    } on Object catch (e) {
      _held[slot] = delivery;
      final error = e.runtimeType.toString();
      // Tried again every [ackRetry], and said once: the log holds few lines.
      E2ePersistentDiag.recordDeduped(
        'BOX_INBOX_FAILED',
        {'error': error},
        matchAll: ['{error: $error}'],
      );
      _drainLater();
    }
  }

  Future<void> _route(BoxDelivery delivery, String rid, String slot) async {
    if (!_store.isOpen) {
      _held[slot] = delivery;
      return;
    }
    final request = _store.requestQueue;
    if (request != null && request.rid == rid) {
      await _intakeRequest(delivery, slot, request);
      return;
    }
    final owner = _ownerOf(rid);
    if (owner == null) {
      // The box client still holds the queue's key from the subscribe.
      await _dropUnowned(delivery, slot, _box.authFor(delivery.rid));
      return;
    }
    final (:peerUserId, :queue, :self) = owner;
    final auth = QueueKeys.authOf(queue);
    if (auth == null) return;

    final frame = await _open(queue, delivery);
    if (_heldAfterEnd(delivery, slot)) return;
    if (_ownerOf(rid) == null) {
      await _dropUnowned(delivery, slot, auth);
      return;
    }
    // A normal queue names its sender by itself: a frame claiming an
    // account is not one it carries.
    if (frame == null || frame.senderUserId != null) {
      E2ePersistentDiag.record('BOX_UNREADABLE', {'peer': peerUserId});
      await _ackAndDrop(delivery, slot, auth);
      return;
    }
    await _journal(delivery, slot, peerUserId, frame, auth, viaSelf: self);
  }

  /// Opening a blob takes its time on another thread (issue #376), and the app
  /// goes on meanwhile. Whether the session ended: then [delivery] is neither
  /// journaled — another account's store may be open by now — nor acked, so the
  /// box keeps it for the next one.
  bool _heldAfterEnd(BoxDelivery delivery, String slot) {
    if (!_disposed && _store.isOpen) return false;
    _held[slot] = delivery;
    return true;
  }

  /// No record holds the queue of [delivery] any more (the contact is gone):
  /// nothing will read it, so it is acked and no longer followed.
  Future<void> _dropUnowned(
    BoxDelivery delivery,
    String slot,
    BoxQueueAuth? auth,
  ) async {
    if (await _ackAndDrop(delivery, slot, auth)) _box.forget(delivery.rid);
  }

  /// A delivery on this device's request queue: journaled only when it is an
  /// account-bearing frame from THIS account (a sibling's handoff), from a
  /// FRIEND or an account we asked (a `pendingOut` one: their queue handoff,
  /// item 5 and slice (f)'s accept, E15d/E15e), or a first contact's
  /// claim-bearing PreKey request from an account that is not blocked (E15c; a
  /// friend's waits there, `BoxFirstContact.waits`). Anything else — a frame
  /// naming no account, one that
  /// does not open, a stranger's frame that is no request — is acked and
  /// dropped.
  Future<void> _intakeRequest(
    BoxDelivery delivery,
    String slot,
    ContactQueue request,
  ) async {
    final auth = QueueKeys.authOf(request);
    final own = _store.userId;
    final frame = await _open(request, delivery);
    if (_heldAfterEnd(delivery, slot)) return;
    final sender = frame?.senderUserId;
    if (auth == null || own == null || frame == null || sender == null) {
      await _ackAndDrop(delivery, slot, auth);
      return;
    }
    if (sender == own) {
      await _journal(delivery, slot, own, frame, auth);
      return;
    }
    final state = _store.byUserId(sender)?.state;
    final taken = frame.carriedClaim == null
        ? state == ContactState.friend || state == ContactState.pendingOut
        : frame.kind == BoxFrameKind.preKey && state != ContactState.blocked;
    if (!taken) {
      await _ackAndDrop(delivery, slot, auth);
      return;
    }
    await _journal(delivery, slot, sender, frame, auth, viaRequest: true);
  }

  /// JOURNAL, then ack, then queue the read. [viaSelf]: it came in on one of
  /// this device's self-queues; [viaRequest]: a friend's frame on its
  /// request queue.
  Future<void> _journal(
    BoxDelivery delivery,
    String slot,
    int peerUserId,
    BoxFrame frame,
    BoxQueueAuth auth, {
    bool viaSelf = false,
    bool viaRequest = false,
  }) async {
    final entry = await _store.journalDelivery(
      rid: boxB64(delivery.rid),
      id: boxB64(delivery.id),
      peerUserId: peerUserId,
      senderDeviceId: frame.senderDeviceId,
      signal: frame.signalCiphertext,
      receivedAt: _now().toUtc(),
      viaSelfQueue: viaSelf,
      viaRequestQueue: viaRequest,
      // Only a friend's request-queue frame may carry its account's list
      // (decision 50), only a first contact its claimed name (E15c); an own
      // sibling's list comes from identity.
      carriedList: viaRequest ? frame.carriedList : null,
      carriedClaim: viaRequest ? frame.carriedClaim : null,
    );
    if (entry == null) {
      _held[slot] = delivery;
      return;
    }
    await _ack(entry, auth, delivery.id);
    // A read row (a redelivery) is skipped by `_read`, which reads only what
    // the journal still lists as pending.
    _queueRead(entry);
  }

  /// Acks a journaled [entry]; the row records it only once the box
  /// confirms, and anything else arms the retry.
  Future<void> _ack(
    BoxInboxEntry entry,
    BoxQueueAuth auth,
    Uint8List id,
  ) async {
    final answer = await _box.ack(auth, id);
    if (answer is BoxOk<void>) {
      await _store.markInboxAcked(entry);
    } else {
      _retryAcksLater(answer);
    }
  }

  /// Acks a delivery nothing will read. One the box did not confirm is held
  /// (no journal row remembers it) and taken again by the retry's drain.
  Future<bool> _ackAndDrop(
    BoxDelivery delivery,
    String slot,
    BoxQueueAuth? auth,
  ) async {
    if (auth == null) return false;
    final answer = await _box.ack(auth, delivery.id);
    if (answer is BoxOk<void>) return true;
    _held[slot] = delivery;
    _retryAcksLater(answer);
    return false;
  }

  void _retryAcksLater(BoxResult<void> answer) =>
      _drainLater(answer is BoxRefused<void> ? answer.retryAfter : null);

  /// What is held, and what the box has not confirmed, is tried again after
  /// [wait], or after [ackRetry].
  void _drainLater([Duration? wait]) {
    if (_disposed || _ackTimer != null) return;
    _ackTimer = Timer(wait ?? ackRetry, () {
      _ackTimer = null;
      unawaited(drain());
    });
  }

  void _queueRead(BoxInboxEntry entry) {
    final slot = '${entry.rid}.${entry.id}';
    if (_disposed || consumer == null || !_readQueued.add(slot)) return;
    _reads = _reads
        .then((_) async {
          _readQueued.remove(slot);
          _reading = true;
          try {
            await _read(entry);
          } finally {
            _reading = false;
            _doneAt = _now();
          }
          if (_readQueued.isEmpty && !_disposed) onReadsIdle?.call();
        })
        .catchError((Object e) {
          E2ePersistentDiag.record('BOX_CONSUME_FAILED', {
            'error': e.runtimeType.toString(),
          });
        });
  }

  Future<void> _read(BoxInboxEntry entry) async {
    final read = consumer;
    if (read == null || _disposed) return;
    // Read, stored and consumed while this read waited in the queue.
    if (!_store.pendingInbox.any((e) => e.rid == entry.rid && e.id == entry.id)) {
      return;
    }
    bool finished;
    try {
      finished = await read(entry);
    } on Object catch (e) {
      E2ePersistentDiag.record('BOX_CONSUME_FAILED', {
        'error': e.runtimeType.toString(),
      });
      finished = false;
    }
    if (!finished) return;
    await _store.markInboxConsumed(entry);
    _movedAt = _now();
  }

  Future<BoxFrame?> _open(ContactQueue queue, BoxDelivery delivery) async {
    final keys = QueueKeys.sealOf(queue);
    if (keys == null) return null;
    final body = await _seal.open(keys.privateKey, keys.publicKey, delivery.blob);
    return body == null ? null : BoxFrame.decode(body);
  }

  /// How to prove queue [rid]: its owner record's key, else the one the box
  /// client holds from the subscribe.
  BoxQueueAuth? _authFor(String rid) {
    final owner = _ownerOf(rid);
    if (owner != null) return QueueKeys.authOf(owner.queue);
    final bytes = boxB64Decode(rid, kBoxRidBytes);
    return bytes == null ? null : _box.authFor(bytes);
  }

  /// Which account queue [rid] reads for: a contact record's, or — this
  /// device's own self-queue (current or retiring, `self` true) and request
  /// queue — the own account.
  ({int peerUserId, ContactQueue queue, bool self})? _ownerOf(String rid) {
    for (final record in _store.all) {
      for (final queue in record.queues) {
        if (queue.rid == rid) {
          return (peerUserId: record.userId, queue: queue, self: false);
        }
      }
    }
    final own = _store.userId;
    if (own == null) return null;
    final request = _store.requestQueue;
    if (request?.rid == rid) {
      return (peerUserId: own, queue: request!, self: false);
    }
    for (final queue in [
      _store.selfQueue,
      for (final r in _store.retiringSelfQueues) r.queue,
    ]) {
      if (queue?.rid == rid) return (peerUserId: own, queue: queue!, self: true);
    }
    return null;
  }
}
