import 'dart:async';
import 'dart:convert';

import '../../utils/e2e_envelope.dart';
import '../../utils/e2e_persistent_diag.dart';
import '../box/box_first_contact.dart';
import '../box/box_outbox.dart';
import '../box/box_wire.dart';
import '../contacts/contact_record.dart';
import 'box_link_slot.dart';
import 'chat_directory.dart';
import 'device_lists.dart';
import 'device_seals.dart';
import 'flow_log.dart';
import 'frame_sender.dart';
import 'read_chains.dart';
import 'signal_port.dart';

/// The small quiet frames that keep a friendship in step: what we did about
/// one, told to our own other devices, and the chat's timer, sent and read.
/// None carries a message, so each is stored quiet and wakes nobody (decision
/// 91). Holds no state.
final class FriendshipNews {
  FriendshipNews({
    required SignalPort signal,
    required BoxLinkSource box,
    required DeviceLists lists,
    required DeviceSeals seals,
    required FrameSender frames,
    required ReadChains chains,
    required ChatDirectory chats,
  }) : _signal = signal,
       _box = box,
       _lists = lists,
       _seals = seals,
       _frames = frames,
       _chains = chains,
       _chats = chats;

  final SignalPort _signal;
  final BoxLinkSource _box;
  final DeviceLists _lists;
  final DeviceSeals _seals;
  final FrameSender _frames;
  final ReadChains _chains;
  final ChatDirectory _chats;

  // ---------- To our own other devices (E15e, E15j, E15k) ----------

  /// Sends [json] to each of our [devices] through its self-queue in
  /// [addresses]. True only when the box took every copy; a copy it did not
  /// take is also in the durable log, under [peer].
  Future<bool> toSiblings(
    Iterable<int> devices,
    Map<int, ContactOutbound> addresses,
    String json, {
    required int peer,
  }) async {
    final outbox = _box.outbox;
    if (outbox == null) return devices.isEmpty;
    var all = true;
    for (final device in devices) {
      final to = addresses[device];
      var taken = false;
      if (to != null) {
        try {
          final frame = await _seals.own(device, json);
          taken =
              frame != null &&
              await outbox.deliver(
                    to,
                    frame.encode(),
                    mode: BoxSendMode.quiet,
                  ) ==
                  BoxSendOutcome.taken;
          // `avoid_catching_errors` is waived here: a copy too big for one
          // frame or seal is refused with an ArgumentError, and a refused
          // copy is a failed one, recorded below.
          // ignore: avoid_catching_errors
        } on ArgumentError {
          taken = false;
        }
      }
      if (!taken) {
        all = false;
        E2ePersistentDiag.record('BOX_SIBLING_COPY_FAILED', {
          'peer': peer,
          'device': device,
        });
      }
    }
    return all;
  }

  /// [toSiblings] for every live one of our other devices; false, too, when
  /// our own list cannot be verified now.
  Future<bool> toAllSiblings(String json, {required int peer}) async {
    final outbox = _box.outbox;
    final mine = await _lists.ownLive();
    if (outbox == null || mine == null) return false;
    return toSiblings(
      [
        for (final d in mine.live)
          if (d != mine.self) d,
      ],
      outbox.siblingAddresses(),
      json,
      peer: peer,
    );
  }

  /// Tells our other devices that [user] is a friend over the box now (E15e):
  /// the `friend_accepted` copy, sent by EVERY device that becomes the friend
  /// (the accepter, the requester on the accept, a sibling on the account's
  /// handoff), so one that missed an earlier copy still befriends and hands
  /// the account its queue: decision 16 keeps the account from writing to us
  /// until every one of our devices has. A sibling already a friend ignores
  /// it. [served]: them, as our own accept's lookup answered. [offered]: the
  /// queue of the request of ours they accepted, by name; a word that comes
  /// late is then known for an answer to an older one (#381).
  ///
  /// With the box away the copy would be lost, and nobody tells it again
  /// (messaging program §10 row 54). It then waits, without the caller, for the
  /// box to be there and to answer. On their read chain: what they send waits
  /// behind it, so nothing of it is passed on first, and a sign-out ends it.
  Future<void> friendMade(
    int user, {
    FirstContactPeer? served,
    String? offered,
  }) async {
    final link = _box.firstContact;
    if (link == null) return;
    if (link.boxReady && await _tellFriend(user, served, offered)) return;
    _chains.run(user, () async {
      // A box that is there and did not take it is not asked again.
      while (!link.boxReady) {
        if (!await link.whenBoxReady() || _chains.stale) return;
        if (await _tellFriend(user, served, offered)) return;
      }
    }).ignore();
  }

  /// One telling of it, if [user] is a friend now: as [served], else built from
  /// what this device holds, the record's addresses, bundles and profile and
  /// the account's kept list. False when the box did not take every copy.
  Future<bool> _tellFriend(
    int user,
    FirstContactPeer? served,
    String? offered,
  ) async {
    final record = _box.firstContact?.firstContact.contactOf(user);
    if (record == null || record.state != ContactState.friend) return true;
    final origin = record.boxOrigin;
    final peer =
        served ??
        (origin == null
            ? null
            : FirstContactPeer.fromSearchEntry({
                'id': user,
                'username': record.username,
                'tag': record.tag,
                'authorization': _signal.isWired
                    ? _signal.cachedDeviceList(user)?.authorization
                    : null,
                'devices': [
                  for (final MapEntry(key: device, value: bundle)
                      in origin.bundles.entries)
                    {
                      'deviceId': device,
                      'bundle': bundle,
                      'requestSid': origin.addresses
                          .where((a) => a.peerDeviceId == device)
                          .firstOrNull
                          ?.sid,
                      'sealPub': origin.addresses
                          .where((a) => a.peerDeviceId == device)
                          .firstOrNull
                          ?.sealPub,
                    },
                ],
              }));
    if (peer == null) return true;
    return toAllSiblings(
      jsonEncode(
        E2eEnvelope.buildFriendRelay(
          E2eEnvelope.typeFriendAccepted,
          peer.toSiblingJson(),
          offered: offered,
        ),
      ),
      peer: user,
    );
  }

  // ---------- The chat's timer (E15k) ----------

  /// Our chat with [peer], a friend the box carries, whoever made the
  /// friendship (decision 107), got the timer [seconds] (null = off) at [at]:
  /// every device of the friend this device holds an address for, and our other
  /// devices, are told. Best effort; the latest write wins on every device.
  /// [refused] is called for each device whose gate is closed
  /// (`MessageOutbox.sendTimer`).
  Future<void> sendTimer(
    int peer,
    int? seconds,
    DateTime at, {
    required void Function() refused,
  }) async {
    final outbox = _box.outbox;
    if (outbox == null ||
        !(_box.friends?.contactOf(peer)?.onBoxRoute ?? false)) {
      return;
    }
    final timer = jsonEncode(E2eEnvelope.buildTimer(ttl: seconds, sentAt: at));
    for (final MapEntry(key: device, value: to)
        in outbox.addressesFor(peer).entries) {
      final sealed = await _seals.friendAt(peer, device, to, timer);
      if (sealed.permit == null) refused();
      if (sealed.frame == null ||
          await _frames.deliverUnder(
                outbox,
                to,
                sealed.frame!.encode(),
                mode: BoxSendMode.quiet,
                permit: sealed.permit,
              ) !=
              BoxSendOutcome.taken) {
        friendFlowLog('BOX_TIMER_NOT_SENT', peer, {'device': device});
      }
    }
    await toAllSiblings(
      jsonEncode(
        E2eEnvelope.buildTimer(ttl: seconds, sentAt: at, sentTo: peer),
      ),
      peer: peer,
    );
  }

  /// A timer read for the chat with [peer] (from the friend, or a sibling's
  /// copy): applied when newer than the one held, its time clamped to our own
  /// receive time (decision 13). Always finished.
  bool takeTimer(int peer, String plaintext, DateTime receivedAt) {
    final timer = E2eEnvelope.parseTimer(plaintext);
    if (timer == null ||
        !(_box.friends?.contactOf(peer)?.onBoxRoute ?? false)) {
      e2eFlowLog('BOX_ENVELOPE_UNREADABLE', {'t': E2eEnvelope.typeTimer});
      return true;
    }
    final at = timer.sentAt.isAfter(receivedAt) ? receivedAt : timer.sentAt;
    unawaited(_chats.applyTimer(peer, timer.ttl, at));
    return true;
  }
}
