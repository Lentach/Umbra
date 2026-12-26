import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../utils/e2e_envelope.dart';
import '../../utils/e2e_persistent_diag.dart';
import '../box/box_frame.dart';
import '../box/box_friend_gate.dart';
import '../box/box_outbox.dart';
import '../box/box_wire.dart';
import '../contacts/contact_record.dart';
import 'account_scope.dart';
import 'box_link_slot.dart';
import 'chat_rows.dart';
import 'device_seals.dart';
import 'flow_log.dart';
import 'foreign_holds.dart';
import 'frame_sender.dart';
import 'friendship_news.dart';
import 'late_goodbye.dart';
import 'read_chains.dart';
import 'shell_notice.dart';

/// The end of a friendship the box carries, whoever made it (E15j, decision
/// 107): our own, a `goodbye` read, and the goodbye to every friend when the
/// account is deleted (decision 113). Holds no state of its own.
final class FriendshipEnd {
  FriendshipEnd({
    required BoxLinkSource box,
    required AccountView account,
    required DeviceSeals seals,
    required FrameSender frames,
    required ReadChains chains,
    required FriendshipNews news,
    required Future<void> Function(int user, {required bool ofTheirs})
    dropAnswered,
    required LateGoodbye late,
    required ChatRows rows,
    required ForeignHolds holds,
  }) : _box = box,
       _account = account,
       _seals = seals,
       _frames = frames,
       _chains = chains,
       _news = news,
       _dropAnswered = dropAnswered,
       _late = late,
       _rows = rows,
       _holds = holds;

  final BoxLinkSource _box;
  final AccountView _account;
  final DeviceSeals _seals;
  final FrameSender _frames;
  final ReadChains _chains;
  final FriendshipNews _news;

  /// `FriendshipStart.dropAnswered`: before an end, what waits of the person.
  final Future<void> Function(int user, {required bool ofTheirs}) _dropAnswered;
  final LateGoodbye _late;
  final ChatRows _rows;
  final ForeignHolds _holds;

  /// A friendship ended: the friends lists re-read the store, and the shell
  /// notifies. The chat list is left to the removal ([onEnded]'s, or the
  /// caller's), never refreshed first.
  final ShellNotice changed = ShellNotice();

  /// A friendship ended from another device (a friend's `goodbye`, a sibling's
  /// copy of ours): its chat and history go, and what waited for the person
  /// becomes failed rows. For a goodbye read here this call alone brings that
  /// about. `ConnectionProvider` wires `FriendsProvider.onBoxFriendshipEnded`.
  void Function(int user)? onEnded;

  /// Ends the friendship the box carries with [user] — or, for a [block], any
  /// request pending over the box with it: our siblings are told FIRST, then a
  /// `goodbye` goes to each of its devices this device holds an address for
  /// (best effort), then its history goes, and the record, or it stays
  /// `blocked`; the box deletes our queues for it after that. What a friend we
  /// remove sent under a key nobody confirmed here is looked into last, and they
  /// are told where it says ([LateGoodbye]): this does not wait for it. A block
  /// looks for nothing: a blocked account's key never moves (decision 112).
  /// Throws
  /// [StateError] — nothing ended, nothing sent to the peer — when a sibling's
  /// copy did not go: a sibling that never hears of it would keep writing into
  /// queues the peer deletes. And when we signed out meanwhile: the goodbyes may
  /// be out, but the friend stays here, and nothing is cleared. The chat itself
  /// is the caller's (`FriendsProvider` removes it right after, while its row
  /// still names the peer).
  ///
  /// The strongest wish counts, not the last (#468). A block holds whatever
  /// became of the contact meanwhile, also for one who is none any more: our
  /// siblings get the word and [name], and the record is written. Only an
  /// unblock takes it back, never a removal beside it.
  Future<void> end(int user, {required bool block, ContactName? name}) async {
    final own = _account.userId;
    final link = _box.firstContact;
    final friends = _box.friends;
    final outbox = _box.outbox;
    final record = friends?.contactOf(user);
    final gone = record == null || record.state == ContactState.former;
    if (link == null) throw StateError('box end of $user: no box');
    if (!(block && gone) && !(record?.onBoxRoute ?? false)) return;
    // What clears below acts on whoever is signed in by then, and a chat has the
    // same number for each account of ours that knows the friend. The same
    // account signed in again is on another box: this end does nothing there.
    void stillSignedIn() {
      if (_account.userId != own || !identical(_box.firstContact, link)) {
        throw StateError('box end of $user: signed out meanwhile');
      }
    }

    if (!await _news.toAllSiblings(
      jsonEncode(
        E2eEnvelope.buildGoodbye(
          sentTo: user,
          block: block,
          name: name ?? record?.name,
        ),
      ),
      peer: user,
    )) {
      throw StateError('box end of $user: a sibling was not told');
    }
    final notTold = <ContactOutbound>[];
    if (record?.state == ContactState.friend && outbox != null) {
      for (final to in outbox.addressesFor(user).values) {
        // A closed gate drops it: the old queue is dead, the record still ends
        // here.
        if (!await _goodbyeTo(outbox, user, to)) {
          notTold.add(to);
          friendFlowLog('BOX_GOODBYE_NOT_SENT', user, {
            'device': to.peerDeviceId,
          });
        }
      }
    }
    stillSignedIn();
    await _dropAnswered(user, ofTheirs: false);
    stillSignedIn();
    // The history before the record, as in [takeGoodbye]: once that is written
    // nothing names this chat for sure, after the end of the app or a sign-out,
    // and a later friendship would show it again.
    if (record?.boxChatId case final chat?) _rows.purge([chat]);
    final held = block ? null : _late.before(user);
    try {
      await link.endBoxFriendship(
        user,
        block: block,
        began: record,
        name: name,
      );
    } on Object {
      if (held != null) _late.forget(held);
      rethrow;
    }
    _ended(user);
    unawaited(_tellLate(user, own, notTold, held));
  }

  /// The friendship with [user] ended, by our account [own]. The addresses
  /// [notTold] are of the key we do know. The box did not take their goodbye, or
  /// the gate was closed while a frame under another key was held: they get it
  /// now, whoever wrote that frame. Then the key of what was [held] is looked
  /// into ([LateGoodbye.settle]).
  Future<void> _tellLate(
    int user,
    int? own,
    List<ContactOutbound> notTold,
    HeldAtEnd? held,
  ) async {
    try {
      for (final to in notTold) {
        final link = _box.firstContact;
        final outbox = _box.outbox;
        if (link == null || outbox == null || _account.userId != own) break;
        await link.whileParting(user, to, () => _goodbyeTo(outbox, user, to));
      }
    } on Object catch (e) {
      friendFlowLog('BOX_GOODBYE_NOT_SENT', user, {
        'error': '${e.runtimeType}',
      });
    }
    if (held != null) await _late.settle(held);
  }

  /// A `goodbye` read from [user] — a friend the box carries, whoever made the
  /// friendship (decision 107) — or a sibling's copy of ours: the same local
  /// end, with no goodbye sent. A read that outlived its session
  /// ([ReadChains.stale]) ends nothing: the friend below would be another
  /// account's. False: not finished, the frame is offered again.
  ///
  /// [onQueue]: the queue a friend's own came on, none for a sibling's copy.
  /// It ends the friendship that queue belongs to and no other: two may lie in
  /// the journal, and the second is read when they are a friend again.
  ///
  /// [name]: whom a sibling's block is about. It holds here too when this
  /// device has no contact of theirs any more, for the removal beside it came
  /// first (#468).
  Future<bool> takeGoodbye(
    int user, {
    required bool block,
    String? onQueue,
    ContactName? name,
  }) async {
    if (_chains.stale) return false;
    final link = _box.firstContact;
    if (link == null) return false;
    final record = link.firstContact.contactOf(user);
    final blocksAnyway = block && onQueue == null && name != null;
    if ((!blocksAnyway && !(record?.onBoxRoute ?? false)) ||
        (onQueue != null && !record!.holdsQueue(onQueue))) {
      // This device holds no route for that account: a goodbye cannot reach
      // it without a queue, so one that did is not from a friend of ours.
      friendFlowLog('BOX_GOODBYE_IGNORED', user);
      return true;
    }
    // The history first, while this account is surely the one signed in: once
    // the record is gone nothing names this chat again.
    final chat = record?.boxChatId;
    if (chat != null) _rows.purge([chat]);
    await _dropAnswered(user, ofTheirs: onQueue != null);
    if (_chains.stale) return false;
    await link.endBoxFriendship(
      user,
      block: block,
      began: record,
      name: name,
    );
    if (_chains.stale) return false;
    // The chat goes, and its history with it, while its row still names the
    // peer: a list refresh first would drop the row and leave the history
    // on disk for a later friendship to show again.
    onEnded?.call(user);
    _ended(user);
    return true;
  }

  void _ended(int user) {
    friendFlowLog('BOX_FRIENDSHIP_ENDED', user);
    _holds.end(user);
    changed.raise();
    // They may have asked us again before this end was known here.
    _box.firstContact?.offerAgain(user, requests: true);
  }

  /// [user], whom we removed and asked again, handed us its queue [to] on one
  /// of the friendship that ended: it was sent before the goodbye reached that
  /// device, or the goodbye never could (it started over under a new key, and
  /// our invitation is what took that key). So it still lists us: it is told
  /// there. True once the box took the goodbye.
  ///
  /// The journal need not be judged first (`FriendGate`): the frame this
  /// answers is what the first drain after a start reads.
  Future<bool> tellEnded(int user, ContactOutbound to) async {
    final link = _box.firstContact;
    final outbox = _box.outbox;
    if (link == null || outbox == null) return false;
    final told = await link.whileParting(
      user,
      to,
      () => _goodbyeTo(outbox, user, to, exemptJournal: true),
    );
    friendFlowLog('BOX_ENDED_TOLD_AGAIN', user, {
      'device': to.peerDeviceId,
      'told': told,
    });
    return told;
  }

  /// One goodbye to the device of [user] at [to]; true when the box took it.
  /// No message in it: quiet, no wake (decision 91).
  Future<bool> _goodbyeTo(
    BoxOutbox outbox,
    int user,
    ContactOutbound to, {
    bool exemptJournal = false,
  }) async {
    final sealed = await _seals.friendAt(
      user,
      to.peerDeviceId,
      to,
      jsonEncode(E2eEnvelope.buildGoodbye()),
      exemptJournal: exemptJournal,
    );
    return sealed.frame != null &&
        await _frames.deliverUnder(
              outbox,
              to,
              sealed.frame!.encode(),
              mode: BoxSendMode.quiet,
              permit: sealed.permit,
            ) ==
            BoxSendOutcome.taken;
  }

  // ---------- The end of an account (decisions 113 and 163, E114h, E114i) ----------

  /// The account is about to be deleted (`AuthProvider.deleteAccount`'s
  /// `sealGoodbyes`, which runs once the password is known good and BEFORE
  /// `DELETE /users/account`): a `goodbye` is SEALED for every device of every
  /// friend the box covers ([BoxOutbox.coveredPeers]), and nothing else.
  /// Nothing leaves the device toward a friend or the box here and no queue
  /// is retired (decision 163): a delete the server then refuses leaves every
  /// friendship as it was, with one message number per friend device spent on
  /// a frame that is dropped. Sealing happens now because it may need the
  /// account (a device list, a pre-key bundle), which is gone after the
  /// delete. Friends are sealed at the same time, one friend's devices one
  /// after the other.
  ///
  /// The goodbye is [end]'s own: the friend's copy, no `sentTo`,
  /// quiet so it wakes nobody (decision 91). None of its other steps apply —
  /// our siblings are NOT told (the account is ending, they lose their
  /// session at the delete), no record is removed (the app tears itself down
  /// right after) and nobody has to answer.
  ///
  /// Best effort inside [budget] and it never throws. A device not sealed
  /// when the budget runs out is missed: a seal that lands later is dropped.
  ///
  /// Returns the SEND step, to be called only after the server answered the
  /// delete with success: it delivers the sealed frames under the permits
  /// they were sealed with (the gate judges each again at the write, so a
  /// friend whose address or key moved meanwhile gets nothing) and THEN
  /// deletes every queue this device holds from the box
  /// (`BoxFirstContactLink.retireAccountQueues`) — its side ends the
  /// friendship as for an unfriend, so nobody keeps writing into queues that
  /// died. It makes no call that needs the account: the box takes a `send`
  /// on the queue address and a delete on the queue's own key. Best effort
  /// inside [sendBudget] and it never throws: a box that is down, a friend
  /// that cannot be reached or a build that ignores a goodbye never hold the
  /// logout (E114i); past the budget it returns and the work goes on until
  /// the logout disposes the box. The durable log gets
  /// `BOX_ACCOUNT_GOODBYE {told, missed, ms}`: the friend devices the box
  /// took a goodbye for, those it did not, and the time spent sealing and
  /// sending, as of the moment the send step returns. A send step that is
  /// never called (the delete was refused) logs nothing.
  Future<Future<void> Function()> sealAccountGoodbyes({
    Duration budget = const Duration(seconds: 10),
    Duration sendBudget = const Duration(seconds: 10),
  }) async {
    final sealing = Stopwatch()..start();
    final outbox = _box.outbox;
    final friends = <int, Map<int, ContactOutbound>>{
      if (outbox != null)
        for (final userId in outbox.coveredPeers().toList())
          userId: Map.of(outbox.addressesFor(userId)),
    };
    final devices = friends.values.fold(0, (sum, to) => sum + to.length);
    final sealed = <int, List<_SealedGoodbye>>{};
    var open = true;

    Future<void> seal(int userId, Map<int, ContactOutbound> addresses) async {
      final goodbye = jsonEncode(E2eEnvelope.buildGoodbye());
      for (final MapEntry(key: device, value: to) in addresses.entries) {
        BoxFrame? frame;
        FriendPermit? permit;
        try {
          // The account-delete goodbye is exempt from the journal clause
          // only.
          (:frame, :permit) = await _seals.friendAt(
            userId,
            device,
            to,
            goodbye,
            exemptJournal: true,
          );
        } on Object {
          // A device that cannot be sealed now is a miss, nothing more.
        }
        if (!open) return;
        if (frame == null) {
          friendFlowLog('BOX_GOODBYE_NOT_SENT', userId, {'device': device});
        } else {
          (sealed[userId] ??= []).add((
            device: device,
            to: to,
            body: frame.encode(),
            permit: permit,
          ));
        }
      }
    }

    await _withinBudget(
      Future.wait([
        for (final MapEntry(key: userId, value: addresses) in friends.entries)
          seal(userId, addresses),
      ]),
      budget,
    );
    open = false;
    final frames = {
      for (final MapEntry(key: userId, value: list) in sealed.entries)
        userId: List.of(list),
    };
    final sealMs = sealing.elapsedMilliseconds;

    return () async {
      final sending = Stopwatch()..start();
      var told = 0;

      Future<void> tell(int userId, List<_SealedGoodbye> goodbyes) async {
        for (final goodbye in goodbyes) {
          var taken = false;
          try {
            taken =
                outbox != null &&
                await _frames.deliverUnder(
                      outbox,
                      goodbye.to,
                      goodbye.body,
                      mode: BoxSendMode.quiet,
                      permit: goodbye.permit,
                    ) ==
                    BoxSendOutcome.taken;
          } on Object {
            // A device that cannot be told now is a miss, nothing more.
          }
          if (taken) {
            told++;
          } else {
            friendFlowLog('BOX_GOODBYE_NOT_SENT', userId, {
              'device': goodbye.device,
            });
          }
        }
      }

      Future<void> work() async {
        try {
          await Future.wait([
            for (final MapEntry(key: userId, value: goodbyes) in frames.entries)
              tell(userId, goodbyes),
          ]);
          await _box.firstContact?.retireAccountQueues();
        } on Object catch (e) {
          e2eFlowLog('BOX_ACCOUNT_GOODBYE_FAILED', {
            'error': e.runtimeType.toString(),
          });
        }
      }

      await _withinBudget(work(), sendBudget);
      E2ePersistentDiag.record('BOX_ACCOUNT_GOODBYE', {
        'told': told,
        'missed': devices - told,
        'ms': sealMs + sending.elapsedMilliseconds,
      });
    };
  }
}

/// One friend device's goodbye, sealed before the account delete and
/// delivered after it ([FriendshipEnd.sealAccountGoodbyes]).
typedef _SealedGoodbye = ({
  int device,
  ContactOutbound to,
  Uint8List body,
  FriendPermit? permit,
});

/// Completes when [work] does or [budget] runs out, whichever is first;
/// [work] goes on past it and must not throw. The budget is a real [Timer],
/// cancelled the moment the work is over — a `Future.any` against a
/// `Future.delayed` leaves the loser live for the whole budget.
Future<void> _withinBudget(Future<void> work, Duration budget) async {
  final over = Completer<void>();
  void finish() {
    if (!over.isCompleted) over.complete();
  }

  final timer = Timer(budget, finish);
  unawaited(work.whenComplete(finish));
  await over.future;
  timer.cancel();
}
