import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../models/message_model.dart';
import '../../providers/encryption_provider.dart' show CalmConfirm;
import '../contacts/contact_record.dart';
import '../encryption/prekey_identity.dart' show preKeyIdentityOf;
import 'account_scope.dart';
import 'arrival_alerts.dart';
import 'calm_holds.dart';
import 'chat_directory.dart';
import 'flow_log.dart';
import 'message_outbox.dart';
import 'read_chains.dart';
import 'shell_notice.dart';
import 'signal_port.dart';
import 'timeline.dart';

/// Which reset of the shell reaches the holds ([ForeignHolds.reset]): each
/// forgets every hold and every held frame's mark (the journal offers the
/// frames again). A same-account reconnect, a disconnect and a dispose keep
/// them.
enum HoldReset { freshConnect, signOut }

/// Friend frames under a key other than the friend's pinned one, held UNREAD
/// until the person decides (plan B3, decision 143): the visible hold (the red
/// bar), or the calm one, a neutral line the person taps (decision 152, option
/// C). The one module that holds, ends or clears a calm hold; everyone else
/// reads [CalmHoldsView].
///
/// The journal row is the frame. A read answers false for one that is held, so
/// the row stays and is offered again; what is kept here is RAM only.
abstract interface class ForeignHolds {
  /// The shell must notify now: a calm line appeared, changed or went.
  ShellNotice get changed;

  /// PreKey frame [msg] is of the pinned key, or its friend has none pinned:
  /// its own mark goes, and so does a calm hold of the key it carries (what
  /// waited for that line may be sent). True when it had been held as a
  /// decision-88 re-mint: that judgement stands, since the accept dropped the
  /// list it was made on.
  bool settle(MessageModel msg);

  /// PreKey frame [msg] of [peer] is under a FOREIGN key and was never
  /// decrypted: held, calmly for an unverified friend with warnings off, else
  /// visibly, and the person is told once per frame (decision 161). [remint]:
  /// judged a decision-88 re-mint. False while it is held; true when it is
  /// finished: unparseable, or [peer] is no friend any more.
  Future<bool> hold(
    MessageModel msg,
    ContactRecord? peer, {
    required bool remint,
    required DateTime receivedAt,
  });

  /// [msg] could not be read, and [peer] has a frame held: it rides the session
  /// that frame would build, so it waits behind it. Answers as [hold] does.
  Future<bool> holdBehind(MessageModel msg, ContactRecord? peer);

  /// Message [id] was opened: its mark goes.
  void opened(int id);

  /// The friendship with [peer] ended, or its frame is refused for good: a calm
  /// hold goes, and what waited behind it becomes ordinary failed sends.
  void end(int peer);

  /// What the calm line of [peer] shows; null when none waits.
  CalmHoldState? stateOf(int peer);

  /// The person tapped [peer]'s calm line: the waiting key is confirmed from a
  /// fresh served bundle. One run at a time; a second tap does nothing.
  /// Confirmed: the held frames are read. Refused: the visible hold. No answer:
  /// the line stays and can be tapped again.
  Future<void> confirm(int peer);

  /// The shell's reset of [kind].
  void reset(HoldReset kind);

  /// A calm hold of [peer] in [state]: a screen test needs one without a real
  /// PreKey frame.
  @visibleForTesting
  void seedForTest(int peer, CalmHoldState state);

  /// The calm hold of [peer] ends (the person tapped the line), without the
  /// kick the real confirmation fires.
  @visibleForTesting
  void clearForTest(int peer);
}

/// [ForeignHolds] over the encryption layer's own holds ([ForeignKeyPort]),
/// the chat list the person is told through ([ChatDirectory]) and the outbox,
/// whose messages wait while a calm hold stands.
final class BoxForeignHolds implements ForeignHolds {
  BoxForeignHolds({
    required AccountView account,
    required ForeignKeyPort keys,
    required ChatDirectory chats,
    required Timeline timeline,
    required CalmHolds calm,
    required ReadChains chains,
    required ArrivalAlerts alerts,
    required MessageOutbox outbox,
  }) : _account = account,
       _keys = keys,
       _chats = chats,
       _timeline = timeline,
       _calm = calm,
       _chains = chains,
       _alerts = alerts,
       _outbox = outbox;

  final AccountView _account;
  final ForeignKeyPort _keys;
  final ChatDirectory _chats;
  final Timeline _timeline;
  final CalmHolds _calm;
  final ReadChains _chains;
  final ArrivalAlerts _alerts;
  final MessageOutbox _outbox;

  @override
  final ShellNotice changed = ShellNotice();

  /// The mark of each frame held here, by local id; the value is whether the
  /// held PreKey frame was a decision-88 re-mint when it was judged — the
  /// accept drops the cached list that judgement reads, so it is remembered.
  final Map<int, bool> _marks = {};

  @override
  bool settle(MessageModel msg) {
    final remint = _marks.remove(msg.id) ?? false;
    // Only a frame of the key that WAITS calmly settles that hold (the
    // anchor reached it); a frame of the pinned key leaves it alone.
    if (_calm[msg.senderId]?.identity ==
        preKeyIdentityOf(msg.encryptedContent!)) {
      _calm.remove(msg.senderId);
      // Settled: the row is no longer waiting for the tap.
      _outbox.kick(msg.senderId);
    }
    return remint;
  }

  /// Calm when it may be: warnings OFF, the friend not verified, an anchor
  /// pinned, a held list saying NOT enrolled, and no other key already
  /// waiting — then no network, no red bar and no candidate. An unparseable
  /// frame is finished, never held (S5).
  @override
  Future<bool> hold(
    MessageModel msg,
    ContactRecord? peer, {
    required bool remint,
    required DateTime receivedAt,
  }) async {
    if (_ended(peer)) return _drop(msg);
    final identity = preKeyIdentityOf(msg.encryptedContent!);
    if (identity == null) {
      e2eFlowLog('BOX_FOREIGN_FRAME_UNPARSEABLE', {'peer': msg.senderId});
      return true;
    }
    final held = _calm[msg.senderId];
    if ((held == null || held.identity == identity) &&
        await _keys.calmHoldEligible(msg.senderId)) {
      // One object per peer, updated in place: a tap in flight holds it, and
      // a replaced one would leave that tap's answer with nothing to settle.
      if (held == null) {
        _calm[msg.senderId] = CalmHold(
          identity: identity,
          device: msg.originDeviceId ?? 1,
          firstReceivedAt: receivedAt,
          ciphertext: msg.encryptedContent!,
          state: CalmHoldState.waiting,
        );
      } else if (receivedAt.isBefore(held.firstReceivedAt)) {
        held.firstReceivedAt = receivedAt;
      }
      final fresh = !_marks.containsKey(msg.id);
      _marks[msg.id] = remint;
      _keys.holdCalm(msg.senderId);
      if (fresh) {
        e2eFlowLog('BOX_FOREIGN_IDENTITY_CALM', {
          'peer': msg.senderId,
          'device': msg.originDeviceId ?? 1,
        });
      }
      changed.raise();
      await _announce(msg, receivedAt);
      return false;
    }
    // The calm hold goes only AFTER the red hold is set: it closes the gate
    // for the await in between (review 3, P3-1). The red bar holds nothing:
    // what waited for the calm line goes out to the pinned identity's queue.
    await _holdVisibly(msg, remint: remint, receivedAt: receivedAt);
    if (_calm.remove(msg.senderId) != null) _outbox.kick(msg.senderId);
    return false;
  }

  /// The visible hold of [msg] (plan B3, decision 143), until the person
  /// decides: its journal row stays unconsumed — it is acked already, never
  /// pruned unconsumed, and not bound by the redelivery window — and the next
  /// offer (a connect, E2E ready, or the accept) judges it again. Nothing here
  /// waits for the person, so no read queued behind it stalls.
  Future<void> _holdVisibly(
    MessageModel msg, {
    required bool remint,
    required DateTime receivedAt,
  }) async {
    await _keys.holdForeignFrame(msg.senderId, msg.encryptedContent!);
    final fresh = !_marks.containsKey(msg.id);
    _marks[msg.id] = remint;
    if (fresh) _logHeld(msg);
    await _announce(msg, receivedAt);
  }

  /// A held frame of a friend tells the person it is there (decision 161):
  /// what a normal message does, minus its content — the card, the unread
  /// mark, the sound for the chat on screen. The chat row's time moves to the
  /// frame's arrival on EVERY offer (RAM, so a restart restores it); the rest
  /// happens ONCE per frame: the journal row's mark is claimed BEFORE
  /// anything is announced, so a re-offer or a restart (the hold itself is
  /// RAM only) says nothing and a crash never says it twice. No chat yet
  /// ([MessageModel.conversationId] 0): the native card only. Never reads,
  /// looks up or sends anything.
  Future<void> _announce(MessageModel msg, DateTime receivedAt) async {
    // A read queued before a sign-out or a fresh connect announces nothing.
    if (_chains.stale) return;
    final chat = msg.conversationId;
    if (chat != 0) _chats.noteHeldArrival(chat, receivedAt);
    if (msg.senderId == _account.userId) return;
    final claim = _chats.claimHeldAnnouncement(msg.id);
    if (claim == null || !await claim) return;
    if (!_chats.isMuted(chat)) _alerts.nativeCard();
    if (chat == 0) return;
    // A chat deleted on this device comes back with its next message
    // (owner decision 52), a held one included.
    _chats.revealChat(chat);
    if (chat != _chats.activeConversationId) {
      _chats.countHeldUnread(chat, msg.id);
    }
    _chats.postHiddenArrivalCard(chat);
    if (chat == (_chats.activeConversationId ?? _timeline.openConversationId)) {
      if (_chats.isClientVisible != false) _chats.markHeldSeen(chat);
      _alerts.sound();
    }
  }

  @override
  Future<bool> holdBehind(MessageModel msg, ContactRecord? peer) async {
    if (_ended(peer)) return _drop(msg);
    if (!_marks.containsKey(msg.id)) {
      _marks[msg.id] = false;
      _logHeld(msg);
    }
    return false;
  }

  @override
  void opened(int id) => _marks.remove(id);

  /// Whether [peer] is no friend any more: what is held of him is discarded.
  static bool _ended(ContactRecord? peer) =>
      peer != null && peer.state != ContactState.friend;

  bool _drop(MessageModel msg) {
    _marks.remove(msg.id);
    end(msg.senderId);
    e2eFlowLog('BOX_HELD_DISCARDED', {
      'peer': msg.senderId,
      'device': msg.originDeviceId ?? 1,
    });
    return true;
  }

  @override
  void end(int peer) {
    if (_calm.remove(peer) == null) return;
    unawaited(_outbox.endFriend(peer, const []));
    _keys.releaseCalm(peer);
    changed.raise();
  }

  @override
  CalmHoldState? stateOf(int peer) => _calm[peer]?.state;

  @override
  Future<void> confirm(int peer) async {
    final hold = _calm[peer];
    if (hold == null || !_keys.isWired) return;
    if (hold.state == CalmHoldState.checking) return;
    hold.state = CalmHoldState.checking;
    changed.raise();
    // Verified or warnings ON since the hold began: the visible hold, and
    // no request at all (a lookup spends one of the friend's pre-keys).
    final eligible = await _keys.calmHoldEligible(peer);
    if (!identical(_calm[peer], hold)) return;
    if (!eligible) return _turnVisible(peer, hold);
    // Only an account with a signed list gives out another number than 1, so
    // the held list that says "none" is from before it: for such an account
    // the server's word proves no key, the person compares the numbers. What
    // waited must not go to the phone the old list names.
    if (hold.device != 1) {
      _keys.dropDeviceList(peer);
      return _turnVisible(peer, hold);
    }
    final result = await _keys.confirmCalmKey(
      peer,
      hold.device,
      hold.identity,
      noteAtMs: hold.firstReceivedAt.millisecondsSinceEpoch - 1,
    );
    if (!identical(_calm[peer], hold)) return;
    switch (result) {
      case CalmConfirm.confirmed:
        // The hold ends, but the friend's handoff is not read yet: until it
        // is, the address is still the old queue, which the gate sees as
        // stale (its tag is not the pinned identity), so sends keep waiting.
        _calm.remove(peer);
      case CalmConfirm.refused:
        return _turnVisible(peer, hold);
      case CalmConfirm.transient:
        hold.state = CalmHoldState.failed;
    }
    changed.raise();
    if (result == CalmConfirm.confirmed) {
      // The hold is over. The held frames are read again (unawaited, exactly
      // as the red acknowledge does): the friend's handoff in them names the
      // queue its new install reads. Nothing waits for that read: what was
      // refused waits as a persisted row, and the pump sends it when the
      // handoff is STORED (or any other state change opens the gate).
      _keys.drainReleasedFrames(peer).ignore();
      _outbox.kick(peer);
    }
  }

  /// The red bar takes over from [peer]'s calm [hold], which goes once the bar
  /// is up, unless a newer one took its place. The bar holds nothing: the
  /// pinned identity is unchanged, so what waited for the calm line goes out to
  /// its queue (the kick), as on 0.2.111.
  Future<void> _turnVisible(int peer, CalmHold hold) async {
    await _keys.holdForeignFrame(peer, hold.ciphertext);
    if (identical(_calm[peer], hold)) {
      _calm.remove(peer);
      _outbox.kick(peer);
    }
    changed.raise();
  }

  @override
  void reset(HoldReset kind) {
    switch (kind) {
      case HoldReset.freshConnect:
      case HoldReset.signOut:
        _marks.clear();
        _calm.clear();
    }
  }

  @override
  void seedForTest(int peer, CalmHoldState state) {
    _calm[peer] = CalmHold(
      identity: 'seeded-identity',
      device: 1,
      firstReceivedAt: DateTime.utc(2026),
      ciphertext: '3:AAAA',
      state: state,
    );
    changed.raise();
  }

  @override
  void clearForTest(int peer) {
    _calm.remove(peer);
    changed.raise();
  }

  /// Once per held frame per run (its [_marks] entry is new): peer and device
  /// only, never key material or content.
  void _logHeld(MessageModel msg) => e2eFlowLog('BOX_FOREIGN_IDENTITY_HELD', {
    'peer': msg.senderId,
    'device': msg.originDeviceId ?? 1,
  });
}
