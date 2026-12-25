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
  /// The search for the key that is theirs now runs: the frames wait.
  asking,

  /// They did start over, and the frames held are of that key: they are read,
  /// and answered with the goodbye (`FriendshipEnd.tellEnded`). Over with the
  /// last of them.
  known,
}

/// A friendship that ended while frames of the friend were held, under a key
/// that nobody confirmed here ([LateGoodbye.before]).
final class HeldAtEnd {
  HeldAtEnd._(this.record, this.pinned, this.frames);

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
/// theirs now. It must be the one the held frames carry: then these are read,
/// and the queue they hand over takes the goodbye and nothing else. The search
/// names the pinned key when nobody started over and somebody only claimed it:
/// then the goodbye goes where it always goes. With any other key, or no
/// answer, they are not told now; after no answer an invitation of ours still
/// can (`FriendshipEnd.tellEnded`), as long as the app runs.
///
/// Kept in RAM: an app that is closed before the answer came tells nobody.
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

  /// The friendship with [friend] is about to end: what of theirs is held under
  /// another key than the pinned, null when nothing is. From here on these
  /// frames wait ([LateGoodbyeStage.asking]) until [settle], or [forget] when
  /// the end did not happen.
  HeldAtEnd? before(ContactRecord friend) {
    final user = friend.userId;
    final pinned = _signal.accountAnchorSync(user);
    final journal = _box.firstContact?.firstContact;
    if (friend.state != ContactState.friend ||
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
    _stages[(_account.userId, user)] = (
      LateGoodbyeStage.asking,
      {for (final e in frames) e.localId},
    );
    return HeldAtEnd._(friend, pinned, frames);
  }

  void forget(HeldAtEnd held) =>
      _stages.remove((_account.userId, held.record.userId));

  /// The friendship of [held] ended. [sameKey] says the ordinary goodbye to the
  /// addresses it could not go to while the frames were held. Never throws.
  Future<void> settle(
    HeldAtEnd held, {
    required Future<void> Function() sameKey,
  }) async {
    final own = _account.userId;
    final user = held.record.userId;
    var known = false;
    var decided = false;
    String why;
    try {
      why = await _judge(held, own);
      known = why == 'known';
      decided = why != 'no_answer';
      if (why == 'same_key') await sameKey();
    } on Object catch (e) {
      why = e.runtimeType.toString();
    }
    E2ePersistentDiag.record('BOX_LATE_GOODBYE', {'peer': user, 'why': why});
    if (known) {
      _stages.update((own, user), (at) => (LateGoodbyeStage.known, at.$2));
    } else {
      _stages.remove((own, user));
    }
    // Without an answer they stay where they are, unread, until the journal is
    // read next: an invitation sent before that is told them there.
    if (decided && _account.userId == own) _box.firstContact?.offerAgain(user);
  }

  /// Whose the key of [held] is: `known`, `same_key`, or why nobody is told.
  Future<String> _judge(HeldAtEnd held, int? own) async {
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
    // Asked again, or a request of theirs, meanwhile: that way in pins the key
    // by its own rule, and reads what is held.
    final now = _box.friends?.contactOf(user)?.state;
    if (now != null &&
        now != ContactState.former &&
        now != ContactState.blocked) {
      return 'asked_again';
    }
    final key = base64Encode(base64Decode(base64.normalize(served)));
    if (key == held.pinned) return 'same_key';
    final theirs = [
      for (final e in held.frames)
        if (friendFrameIdentity(e.signal!, key) == FriendFrameIdentity.matches)
          e.senderDeviceId,
    ];
    if (theirs.isEmpty) return 'other_key';
    final list = await _keys.adoptServedAccount(
      user,
      identityKey: served,
      authorization: peer.authorization,
      replaceStaleAnchor: true,
    );
    final live = {
      for (final d in peer.devices)
        if (theirs.contains(d.deviceId) &&
            list.liveDeviceIds.contains(d.deviceId))
          d.deviceId: d.bundle,
    };
    if (live.isEmpty) return 'not_live';
    // The bundle proves that its signed pre-key is of the very key served.
    for (final MapEntry(key: device, value: bundle) in live.entries) {
      await _keys.buildSessionFromServedBundle(user, device, bundle);
    }
    return _account.userId == own ? 'known' : 'signed_out';
  }
}
