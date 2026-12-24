part of '../messaging_provider.dart';

/// The end of a friendship made over the box, out of
/// [MessagingFirstContact] (E15j, decision 113): our own end of one, a
/// `goodbye` read, and the goodbye to every friend when the account is
/// deleted.
extension MessagingFirstContactEnd on MessagingProvider {
  // ---------- The end of a friendship (E15j) ----------

  /// Ends the friendship made over the box with [userId] — or, for a
  /// [block], any request pending over the box with it: our siblings are
  /// told FIRST, then a `goodbye` goes to each of its devices this device
  /// holds an address for (best effort), then our queues for it are deleted
  /// and the record goes or stays `blocked`. Throws [StateError] — nothing
  /// ended, nothing sent to the peer — when a sibling's copy did not go: a
  /// sibling that never hears of it would keep writing into queues the
  /// peer deletes (review). The chat and its history are the caller's
  /// (`FriendsProvider` removes them right after, while the chat row still
  /// names the peer).
  Future<void> _endFriendship(int userId, {required bool block}) async {
    final link = _boxLinks.firstContact;
    final friends = _boxLinks.friends;
    final outbox = _boxLinks.outbox;
    final record = friends?.contactOf(userId);
    if (link == null || !(record?.onBoxRoute ?? false)) return;
    if (!await _relayToAllSiblings(
      jsonEncode(E2eEnvelope.buildGoodbye(sentTo: userId, block: block)),
      peer: userId,
    )) {
      throw StateError('box end of $userId: a sibling was not told');
    }
    if (record!.state == ContactState.friend && outbox != null) {
      final goodbye = jsonEncode(E2eEnvelope.buildGoodbye());
      for (final MapEntry(key: device, value: to)
          in outbox.addressesFor(userId).entries) {
        final sealed = await _seals.friendAt(userId, device, to, goodbye);
        // No message in a goodbye: quiet, no wake (decision 91). A closed
        // gate drops it: the old queue is dead, the record still ends here.
        final sent =
            sealed.frame != null &&
            await _deliverFriend(
                  outbox,
                  to,
                  sealed.frame!.encode(),
                  mode: BoxSendMode.quiet,
                  permit: sealed.permit,
                ) ==
                BoxSendOutcome.taken;
        if (!sent) {
          _firstContactLog('BOX_GOODBYE_NOT_SENT', userId, {'device': device});
        }
      }
    }
    await link.endBoxFriendship(userId, block: block);
    _afterBoxFriendshipEnded(userId);
  }

  /// A `goodbye` read from [userId] — a friend the box carries, whoever made
  /// the friendship (decision 107) — or a sibling's copy of ours: the same
  /// local end, with no goodbye sent. A read that outlived its session
  /// ([ReadChains.stale]) ends nothing: the friend below would be another
  /// account's.
  Future<bool> _takeGoodbye(int userId, {required bool block}) async {
    if (_chains.stale) return false;
    final link = _boxLinks.firstContact;
    if (link == null) return false;
    final record = link.firstContact.contactOf(userId);
    if (!(record?.onBoxRoute ?? false)) {
      // This device holds no route for that account: a goodbye cannot reach
      // it without a queue, so one that did is not from a friend of ours.
      _firstContactLog('BOX_GOODBYE_IGNORED', userId);
      return true;
    }
    // The history first, while this account is surely the one signed in: the
    // queues below are deleted over the network, and after an account switch
    // there the record may be gone and nothing would name this chat again.
    final chat = MessagingFirstContact._boxChatOf(record);
    if (chat != null) _purgeConversationsLocally([chat]);
    await link.endBoxFriendship(userId, block: block);
    if (_chains.stale) return false;
    // The chat goes, and its history with it, while its row still names the
    // peer: a list refresh first would drop the row and leave the history
    // on disk for a later friendship to show again (review).
    onBoxFriendshipEnded?.call(userId);
    _afterBoxFriendshipEnded(userId);
    return true;
  }

  /// The lists re-read the store; the chat list is left to the removal
  /// above (or the caller's), never refreshed first.
  void _afterBoxFriendshipEnded(int userId) {
    _firstContactLog('BOX_FRIENDSHIP_ENDED', userId);
    _holds.end(userId);
    _friendshipEnd.changed.raise();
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
  /// The goodbye is [_endFriendship]'s own: the friend's copy, no `sentTo`,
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
  /// ([BoxFirstContactLink.retireAccountQueues]) — its side ends the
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
  Future<Future<void> Function()> _sealGoodbyes({
    required Duration budget,
    required Duration sendBudget,
  }) async {
    final sealing = Stopwatch()..start();
    final outbox = _boxLinks.outbox;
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
          _firstContactLog('BOX_GOODBYE_NOT_SENT', userId, {'device': device});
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
                await _deliverFriend(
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
            _firstContactLog('BOX_GOODBYE_NOT_SENT', userId, {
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
          await _boxLinks.firstContact?.retireAccountQueues();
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

/// [FriendshipEnd] over the functions and the callback the shell still holds.
final class _ShellFriendshipEnd implements FriendshipEnd {
  _ShellFriendshipEnd(this._shell);

  final MessagingProvider _shell;

  @override
  final ShellNotice changed = ShellNotice();

  @override
  void Function(int user)? get onEnded => _shell.onBoxFriendshipEnded;

  @override
  set onEnded(void Function(int user)? callback) =>
      _shell.onBoxFriendshipEnded = callback;

  @override
  Future<void> end(int user, {required bool block}) =>
      _shell._endFriendship(user, block: block);

  @override
  Future<bool> takeGoodbye(int user, {required bool block}) =>
      _shell._takeGoodbye(user, block: block);

  @override
  Future<Future<void> Function()> sealAccountGoodbyes({
    Duration budget = const Duration(seconds: 10),
    Duration sendBudget = const Duration(seconds: 10),
  }) => _shell._sealGoodbyes(budget: budget, sendBudget: sendBudget);
}
