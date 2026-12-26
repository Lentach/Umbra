import 'dart:convert';

import '../../utils/e2e_envelope.dart';
import '../box/box_first_contact.dart';
import '../box/box_frame.dart';
import '../box/box_friends.dart';
import '../box/box_wire.dart' show boxQueueName;
import '../contacts/contact_record.dart';
import '../device_list/device_list_cache.dart';
import 'account_scope.dart';
import 'box_link_slot.dart';
import 'device_lists.dart';
import 'flow_log.dart';
import 'friendship_news.dart';
import 'friendship_start.dart';
import 'profile_sync.dart';
import 'shell_notice.dart';
import 'signal_port.dart';

/// Our own request to somebody we found by handle (E15a to E15e, explained at
/// [BoxFirstContact]). What they answer is [FriendshipStart]'s. Holds no state.
///
/// * It goes only when every device on both sides is on the box, never split:
///   one claim-bearing PreKey frame per device of theirs. One frame taken
///   counts as sent.
/// * Our own devices are told FIRST: when one does not take the word, nobody is
///   asked.
/// * Asking somebody whose request waits here is an accept.
final class FriendRequests {
  FriendRequests({
    required FirstContactPort keys,
    required SignalPort signal,
    required AccountView account,
    required BoxLinkSource box,
    required DeviceLists lists,
    required ProfileSync profile,
    required FriendshipNews news,
    required FriendshipStart start,
  }) : _keys = keys,
       _signal = signal,
       _account = account,
       _box = box,
       _lists = lists,
       _profile = profile,
       _news = news,
       _start = start;

  final FirstContactPort _keys;
  final SignalPort _signal;
  final AccountView _account;
  final BoxLinkSource _box;
  final DeviceLists _lists;
  final ProfileSync _profile;
  final FriendshipNews _news;
  final FriendshipStart _start;

  /// The record of a request of ours changed: the friends lists re-read the
  /// store.
  final ShellNotice contactsChanged = ShellNotice();

  /// Sends a friend request to the account [entry] names — one raw
  /// `searchUsersResult` entry — over the box, the only way a request goes.
  /// [FirstContactSend.failed] when a device on either side is not on the
  /// box (E15a) or the request cannot be built. [FirstContactSend.sent] once
  /// at least one target device took its frame: the others learn of the
  /// friendship from the accepting device's siblings copy (E15e) and the
  /// handoff pass.
  Future<FirstContactSend> send(Map<String, dynamic> entry) async {
    final link = _box.firstContact;
    final friends = _box.friends;
    final outbox = _box.outbox;
    final own = _account.userId;
    final peer = FirstContactPeer.fromSearchEntry(entry);
    if (link == null ||
        friends == null ||
        outbox == null ||
        own == null ||
        peer == null ||
        peer.userId == own) {
      return FirstContactSend.failed;
    }
    if (!friends.onBox || !peer.allOnBox) return FirstContactSend.failed;
    if (!_signal.isE2EReady) return FirstContactSend.failed;
    final userId = peer.userId;
    final record = friends.contactOf(userId);
    if (record != null && record.isBoxRequest(ContactState.pendingIn)) {
      // They asked us over the box first: this is an accept, with the
      // answer in hand as the check (E15f from our side).
      return switch (await _start.accept(userId, served: peer)) {
        FirstContactAccept.accepted => FirstContactSend.sent,
        _ => FirstContactSend.failed,
      };
    }
    final fresh = record == null || record.state == ContactState.former;
    if (!fresh && !record.isBoxRequest(ContactState.pendingOut)) {
      // A friend, a blocked account: not a first contact.
      return FirstContactSend.failed;
    }
    final mine = await _lists.ownLive();
    if (mine == null) return FirstContactSend.failed;
    final siblingAddresses = outbox.siblingAddresses();
    final siblings = [
      for (final d in mine.live)
        if (d != mine.self) d,
    ];
    if (siblings.any((d) => !siblingAddresses.containsKey(d))) {
      return FirstContactSend.failed;
    }
    final identity = peer.identityKey;
    if (identity == null) {
      friendFlowLog('BOX_REQUEST_REFUSED', userId, {'why': 'identity'});
      return FirstContactSend.failed;
    }
    final VerifiedDeviceList list;
    try {
      list = await _keys.adoptServedAccount(
        userId,
        identityKey: identity,
        authorization: peer.authorization,
        // No record, or a former one: the account is no contact now, so a
        // key pinned for it is a leftover (decision 112).
        replaceStaleAnchor: fresh,
      );
    } on Object catch (e) {
      friendFlowLog('BOX_REQUEST_REFUSED', userId, {
        'why': 'served_list',
        'error': e.runtimeType.toString(),
      });
      return FirstContactSend.failed;
    }
    final served = {for (final d in peer.devices) d.deviceId: d};
    final targets = list.liveDeviceIds;
    // Every device the verified list names live must be one the answer
    // served with a request address (decision 16's all-or-nothing): there is
    // no other way to ask.
    if (targets.isEmpty || targets.any((d) => served[d]?.request == null)) {
      return FirstContactSend.failed;
    }
    // An upload older than a week is made again FIRST (decision 138): the
    // `av` this request carries must name a file the box still holds.
    await _profile.refreshIfStale();
    final me = link.firstContact.ownProfile;
    if (me == null) return FirstContactSend.failed;
    final asked = await link.firstContact.asked(
      userId: userId,
      profile: peer.profile,
      addresses: [for (final d in targets) served[d]!.request!],
      bundles: peer.servedBundles,
    );
    if (!asked) return FirstContactSend.failed;
    final queue = await link.firstContactQueue(userId);
    if (queue == null) {
      if (fresh) await _retireUnansweredRequest(link, friends, userId);
      return FirstContactSend.failed;
    }
    // Our own devices first, all of them (E15e, decision 16): a sibling
    // that never learns of the request never hands the account a queue,
    // and then the account can never write to us over the box. Nothing has
    // reached the peer yet, so a copy that did not go undoes the request.
    final relayed = await _news.toSiblings(
      siblings,
      siblingAddresses,
      jsonEncode(
        E2eEnvelope.buildFriendRelay(
          E2eEnvelope.typeFriendRequestSent,
          peer.toSiblingJson(),
          offered: boxQueueName(queue.sid),
        ),
      ),
      peer: userId,
    );
    if (!relayed) {
      if (fresh) await _retireUnansweredRequest(link, friends, userId);
      contactsChanged.raise();
      return FirstContactSend.failed;
    }
    final request = jsonEncode(
      E2eEnvelope.buildFriendRequest(
        sid: queue.sid,
        sealPub: queue.sealPub,
        profile: me,
      ),
    );
    final claim = BoxFirstContact.encodeClaim((
      username: me.username,
      tag: me.tag,
    ));
    var delivered = 0;
    var busy = false;
    for (final d in targets) {
      switch (await _sendRequestFrame(link, own, userId, served[d]!, (
        request: request,
        claim: claim,
      ))) {
        case BoxRequestSend.taken:
          delivered++;
          // This device started that session: the device's answer may come
          // as a PreKey message replacing it.
          friends.friendSessionStarted(userId, d);
        case BoxRequestSend.busy:
          busy = true;
        case BoxRequestSend.failed:
          break;
      }
    }
    if (delivered == 0) {
      // Nothing reached the peer: the request did not happen. Our
      // siblings' copies lapse with the request (decision 54).
      if (fresh) await _retireUnansweredRequest(link, friends, userId);
      contactsChanged.raise();
      // The box is full (plan D2): the sender is told to try later.
      return busy ? FirstContactSend.busy : FirstContactSend.failed;
    }
    friendFlowLog('BOX_REQUEST_SENT', userId, {
      'devices': targets.length,
      'delivered': delivered,
    });
    contactsChanged.raise();
    // What the journal holds under the key this request took can be read now:
    // a frame of the friendship that ended says that they still list us.
    link.offerAgain(userId);
    return FirstContactSend.sent;
  }

  /// Undoes a request of ours that did not go out — unless the awaits of the
  /// send let the account's crossing request in meanwhile: it is a friend
  /// now (E15f) and the queue is its, not a leftover of the ask.
  Future<void> _retireUnansweredRequest(
    BoxFirstContactLink link,
    BoxFriendLink friends,
    int userId,
  ) async {
    await _start.crossing(userId);
    final record = friends.contactOf(userId);
    if (record == null || !record.isBoxRequest(ContactState.pendingOut)) {
      return;
    }
    await link.retireFirstContact(userId);
    // One of theirs that waited for our queue is an invitation now.
    link.offerAgain(userId, requests: true);
  }

  /// One claim-bearing PreKey frame for [device] (E15b): a FRESH session
  /// from the bundle this very answer served, the envelope inside Signal,
  /// the claim outside it. [BoxRequestSend.taken] only when the box took it.
  Future<BoxRequestSend> _sendRequestFrame(
    BoxFirstContactLink link,
    int own,
    int userId,
    FirstContactDevice device,
    ({String request, String claim}) payload,
  ) async {
    final to = device.request;
    if (to == null) return BoxRequestSend.failed;
    try {
      await _keys.buildSessionFromServedBundle(
        userId,
        device.deviceId,
        device.bundle,
      );
      final frame = BoxFrame.fromSignalCiphertext(
        await _signal.encrypt(
          userId,
          payload.request,
          deviceId: device.deviceId,
        ),
        senderDeviceId: _signal.ownDeviceId,
      );
      if (frame == null || frame.kind != BoxFrameKind.preKey) {
        return BoxRequestSend.failed;
      }
      return await link.deliverRequest(
        to,
        BoxFrame(
          kind: frame.kind,
          senderDeviceId: frame.senderDeviceId,
          senderUserId: own,
          signal: frame.signal,
          carriedClaim: payload.claim,
        ).encode(),
      );
    } on Object catch (e) {
      friendFlowLog('BOX_REQUEST_FRAME_FAILED', userId, {
        'device': device.deviceId,
        'error': e.runtimeType.toString(),
      });
      return BoxRequestSend.failed;
    }
  }
}
