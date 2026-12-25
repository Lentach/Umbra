import 'dart:async';
import 'dart:convert';

import '../../utils/e2e_persistent_diag.dart';
import '../box/box_first_contact.dart';
import '../contacts/contact_record.dart';
import '../contacts/contact_store.dart';
import '../encryption/prekey_identity.dart'
    show FriendFrameIdentity, friendFrameIdentity, preKeyIdentityOf;
import 'account_scope.dart';
import 'box_link_slot.dart';
import 'device_lists.dart';
import 'signal_port.dart';

/// What is known of somebody we removed while frames of theirs were held.
enum LateGoodbyeStage {
  /// The search for the key that is theirs now runs. What came on a queue of
  /// the friendship that ended waits, and so does a request of theirs: that
  /// would make them a contact, whose key is not looked for here.
  asking,

  /// They did start over, and the frames held are of that key: they are read,
  /// and answered with the goodbye (`FriendshipEnd.tellEnded`). Over with the
  /// last of them.
  known,
}

/// A friendship that ended while frames of the friend were held, under a key
/// that nobody confirmed here ([LateGoodbye.before]).
final class HeldAtEnd {
  HeldAtEnd._(this.own, this.record, this.pinned, this.frames);

  /// The account of ours that ended it: another may be signed in by the time
  /// anything here is answered.
  final int? own;

  /// The friend, as they stood before the end.
  final ContactRecord record;

  /// The key pinned for them then.
  final String pinned;

  final List<BoxInboxEntry> frames;
}

/// The goodbye to somebody who started over on a new phone before we removed
/// them (#381). Nothing may be sealed to a key the person has not confirmed as
/// long as it is a friend's (decisions 143, 152), so the goodbye of the end
/// goes to the phone that is gone, and the new one lists us for good.
///
/// Therefore the friendship ends FIRST. From then on they are no contact, and a
/// key pinned for them is a leftover (decision 112). One search of their handle
/// follows, in the act of the person who removed them, and says which key is
/// theirs now. It must be the one the held frames carry, and the bundle served
/// with it must be signed by it: then these frames are read, and the queue they
/// hand over takes the goodbye and nothing else. With any other key, or no
/// answer, a new phone is not told now; after no answer an invitation of ours
/// still can (`FriendshipEnd.tellEnded`), as long as the app runs. Nor is one
/// whose device the served list does not name, though the key moved by then.
///
/// Whether anybody started over at all is not known before that answer: a held
/// frame may be somebody else's claim. So the address under the pinned key gets
/// its goodbye in any case, right after the end (`FriendshipEnd.end`).
///
/// Kept in RAM: an app that is closed before the goodbye went tells no new
/// phone.
final class LateGoodbye {
  LateGoodbye({
    required FirstContactPort keys,
    required SignalPort signal,
    required AccountView account,
    required BoxLinkSource box,
    required DeviceLists lists,
  }) : _keys = keys,
       _signal = signal,
       _account = account,
       _box = box,
       _lists = lists;

  final FirstContactPort _keys;
  final SignalPort _signal;
  final AccountView _account;
  final BoxLinkSource _box;
  final DeviceLists _lists;

  /// By our own account and theirs, for the account can change underneath: how
  /// far it is, and the frames held at the end, by their local ids.
  final Map<(int?, int), (LateGoodbyeStage, Set<int>)> _stages = {};

  /// Null for a friend, for somebody who was removed with nothing held, and
  /// once what was held is read.
  LateGoodbyeStage? stageOf(int user) {
    final key = (_account.userId, user);
    final at = _stages[key];
    if (at == null ||
        _box.friends?.contactOf(user)?.state == ContactState.friend) {
      return null;
    }
    final (stage, held) = at;
    final journal = _box.firstContact?.firstContact;
    if (stage == LateGoodbyeStage.known &&
        journal != null &&
        !journal.unread(user).any((e) => held.contains(e.localId))) {
      _stages.remove(key);
      return null;
    }
    return stage;
  }

  /// The friendship with [user] is about to end: what of theirs is held under
  /// another key than the pinned, null when nothing is. From here on these
  /// frames wait ([LateGoodbyeStage.asking]) until [settle], or [forget] when
  /// the end did not happen.
  HeldAtEnd? before(int user) {
    final friend = _box.friends?.contactOf(user);
    final pinned = _signal.accountAnchorSync(user);
    final journal = _box.firstContact?.firstContact;
    if (friend?.state != ContactState.friend ||
        pinned == null ||
        journal == null) {
      return null;
    }
    final frames = [
      for (final e in journal.unread(user))
        if (preKeyIdentityOf(e.signal!) != null &&
            friendFrameIdentity(e.signal!, pinned) ==
                FriendFrameIdentity.foreign)
          e,
    ];
    if (frames.isEmpty) return null;
    final own = _account.userId;
    _stages[(own, user)] = (
      LateGoodbyeStage.asking,
      {for (final e in frames) e.localId},
    );
    return HeldAtEnd._(own, friend!, pinned, frames);
  }

  void forget(HeldAtEnd held) =>
      _stages.remove((held.own, held.record.userId));

  /// The friendship of [held] ended. Never throws.
  Future<void> settle(HeldAtEnd held) async {
    final own = held.own;
    final user = held.record.userId;
    var why = 'signed_out';
    try {
      if (_account.userId == own) why = await _judge(held);
    } on Object catch (e) {
      why = e.runtimeType.toString();
    }
    E2ePersistentDiag.record('BOX_LATE_GOODBYE', {'peer': user, 'why': why});
    final stage = _stages.remove((own, user));
    if (_account.userId != own) return;
    if (why == 'known' && stage != null) {
      _stages[(own, user)] = (LateGoodbyeStage.known, stage.$2);
    }
    // Without an answer the frames stay where they are, unread, until the
    // journal is read next: an invitation sent before that is told them there.
    // One sent already needs them now. A request waited for this in any case.
    final decided =
        _judged.contains(why) || _box.friends?.contactOf(user) != null;
    _box.firstContact?.offerAgain(user, requests: !decided);
  }

  /// The answers of [_judge] after which nothing more can come of the frames.
  static const _judged = {
    'known',
    'same_key',
    'other_key',
    'not_proven',
    'not_live',
    'blocked',
    'asked_again',
  };

  /// Whose the key of [held] is: `known`, or why no new phone is told.
  Future<String> _judge(HeldAtEnd held) async {
    final own = held.own;
    final user = held.record.userId;
    final lookup = _lists.lookupHandle;
    if (lookup == null) return 'no_answer';
    final answer = await lookup('${held.record.username}#${held.record.tag}');
    if (answer == null || answer.isEmpty) return 'no_answer';
    final peer = FirstContactPeer.fromSearchEntry(answer.first);
    final served = peer?.identityKey;
    if (peer == null || peer.userId != user || served == null) {
      return 'no_answer';
    }
    if (_account.userId != own) return 'signed_out';
    // Blocked meanwhile: that key never moves (decision 112). Asked again: that
    // way in pins the key by its own rule, and reads what is held.
    final now = _box.friends?.contactOf(user)?.state;
    if (now == ContactState.blocked) return 'blocked';
    if (now != null && now != ContactState.former) return 'asked_again';
    final key = base64Encode(base64Decode(base64.normalize(served)));
    if (key == held.pinned) return 'same_key';
    final theirs = {
      for (final e in held.frames)
        if (friendFrameIdentity(e.signal!, key) == FriendFrameIdentity.matches)
          e.senderDeviceId,
    };
    if (theirs.isEmpty) return 'other_key';
    // Before the pin moves: a key is taken only from a bundle it signed.
    final proven = {
      for (final d in peer.devices)
        if (theirs.contains(d.deviceId) && _keys.bundleProves(d.bundle, key))
          d.deviceId: d.bundle,
    };
    if (proven.isEmpty) return 'not_proven';
    final list = await _keys.adoptServedAccount(
      user,
      identityKey: served,
      authorization: peer.authorization,
      replaceStaleAnchor: true,
    );
    var live = false;
    for (final MapEntry(key: device, value: bundle) in proven.entries) {
      if (!list.liveDeviceIds.contains(device)) continue;
      if (_account.userId != own) return 'signed_out';
      await _keys.buildSessionFromServedBundle(user, device, bundle);
      live = true;
    }
    return live ? 'known' : 'not_live';
  }
}
