part of '../messaging_provider.dart';

/// First contact's copies to our own devices, out of
/// [MessagingFirstContact] (E15e, E15j, E15k): one JSON copy to each live
/// sibling through its self-queue, and the `friend_accepted` copy every
/// device that becomes a friend sends.
extension MessagingFirstContactRelay on MessagingProvider {
  /// Sends [json] to each of our [devices] through its self-queue in
  /// [addresses] (E15e/E15j/E15k). True only when the box took every copy;
  /// a copy it did not take is also in the durable log.
  Future<bool> _relayToSiblings(
    Iterable<int> devices,
    Map<int, ContactOutbound> addresses,
    String json, {
    required int peer,
  }) async {
    final outbox = _boxLinks.outbox;
    if (outbox == null) return devices.isEmpty;
    var all = true;
    for (final device in devices) {
      final to = addresses[device];
      var taken = false;
      if (to != null) {
        try {
          final frame = await _seals.own(device, json);
          // A relay carries no message: stored quiet, it never wakes our
          // closed device with an empty card (decision 91).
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

  /// Our live siblings and their self-queue addresses; null when the own
  /// list cannot be verified now.
  Future<({List<int> devices, Map<int, ContactOutbound> addresses})?>
  _siblingTargets() async {
    final outbox = _boxLinks.outbox;
    final mine = await _lists.ownLive();
    if (outbox == null || mine == null) return null;
    return (
      devices: [
        for (final d in mine.live)
          if (d != mine.self) d,
      ],
      addresses: outbox.siblingAddresses(),
    );
  }

  Future<bool> _relayToAllSiblings(String json, {required int peer}) async {
    final siblings = await _siblingTargets();
    if (siblings == null) return false;
    return _relayToSiblings(
      siblings.devices,
      siblings.addresses,
      json,
      peer: peer,
    );
  }

  /// Tells our siblings [userId] is a friend over the box now (E15e): the
  /// `friend_accepted` copy, sent by EVERY device that becomes the friend
  /// (the accepter, the requester on the accept, a sibling on the
  /// account's handoff), so one that missed an earlier copy still befriends
  /// and hands the account its queue — decision 16 keeps the account from
  /// writing to us until every one of our devices has. A sibling already a
  /// friend ignores it.
  ///
  /// With the box away the copy would be lost, and nobody tells it again
  /// (messaging program §10 row 54). It then waits, without the caller, for the
  /// box to be there and to answer. On his read chain: what he sends waits
  /// behind it, so nothing of it is passed on first, and a sign-out ends it.
  Future<void> _relayFriendship(int userId, {FirstContactPeer? served}) async {
    final link = _boxLinks.firstContact;
    if (link == null) return;
    if (link.boxReady && await _tellFriendship(userId, served)) return;
    _chains.run(userId, () async {
      // A box that is there and did not take it is not asked again.
      while (!link.boxReady) {
        if (!await link.whenBoxReady() || _chains.stale) return;
        if (await _tellFriendship(userId, served)) return;
      }
    }).ignore();
  }

  /// One telling of it, if [userId] is a friend now: as our own accept's lookup
  /// [served] them, else built from what this device holds, the record's
  /// addresses, bundles and profile and the account's kept list. False when the
  /// box did not take every copy.
  Future<bool> _tellFriendship(int userId, FirstContactPeer? served) async {
    final record = _boxLinks.firstContact?.firstContact.contactOf(userId);
    if (record == null || record.state != ContactState.friend) return true;
    final origin = record.boxOrigin;
    final peer =
        served ??
        (origin == null
            ? null
            : FirstContactPeer.fromSearchEntry({
                'id': userId,
                'username': record.username,
                'tag': record.tag,
                'authorization': _encryptionProvider
                    ?.cachedDeviceList(userId)
                    ?.authorization,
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
    return _relayToAllSiblings(
      jsonEncode(
        E2eEnvelope.buildFriendRelay(
          E2eEnvelope.typeFriendAccepted,
          peer.toSiblingJson(),
        ),
      ),
      peer: userId,
    );
  }
}

/// [FriendshipNews] over the functions the shell still holds.
final class _ShellFriendshipNews implements FriendshipNews {
  _ShellFriendshipNews(this._shell);

  final MessagingProvider _shell;

  @override
  Future<bool> toSiblings(
    Iterable<int> devices,
    Map<int, ContactOutbound> addresses,
    String json, {
    required int peer,
  }) => _shell._relayToSiblings(devices, addresses, json, peer: peer);

  @override
  Future<bool> toAllSiblings(String json, {required int peer}) =>
      _shell._relayToAllSiblings(json, peer: peer);

  @override
  Future<void> friendMade(int user, {FirstContactPeer? served}) =>
      _shell._relayFriendship(user, served: served);

  @override
  Future<void> sendTimer(
    int peer,
    int? seconds,
    DateTime at, {
    required void Function() refused,
  }) => _shell._sendChatTimer(peer, seconds, at, refused: refused);

  @override
  bool takeTimer(int peer, String plaintext, DateTime receivedAt) =>
      _shell._takeBoxTimer(peer, plaintext, receivedAt);
}
