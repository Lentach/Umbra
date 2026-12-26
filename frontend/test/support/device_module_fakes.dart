import 'dart:async';

import 'package:fireplace/providers/encryption_provider.dart'
    show CarriedListOutcome;
import 'package:fireplace/services/box/box_first_contact.dart';
import 'package:fireplace/services/box/box_friend_gate.dart';
import 'package:fireplace/services/box/box_friends.dart';
import 'package:fireplace/services/box/box_sibling_alive.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/device_list/device_list_cache.dart';
import 'package:fireplace/services/device_list/device_list_canonical.dart';
import 'package:fireplace/services/messaging/account_scope.dart';
import 'package:fireplace/services/messaging/box_link_holder.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:fireplace/services/messaging/chat_directory.dart';
import 'package:fireplace/services/messaging/device_lists.dart';
import 'package:fireplace/services/messaging/device_seals.dart';
import 'package:fireplace/services/messaging/frame_sender.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:flutter_test/flutter_test.dart' show Fake;

import 'box_send_fakes.dart';

// What the module tests around our own and our friends' devices share (PR
// 2.4-1). This file never imports `MessagingProvider` (program doc §3.1).

/// [ScriptedSendEncryption] on this account's device 1, its id confirmed by
/// the server, with what only the device lists ask of the encryption layer
/// scripted and kept.
class DeviceEncryption extends ScriptedSendEncryption {
  DeviceEncryption(super.store);

  /// Whether the server confirmed this device's id.
  bool idConfirmed = true;

  @override
  bool get ownDeviceIdConfirmed => idConfirmed;

  /// Accounts whose list only a handle search finds.
  final Set<int> byHandle = {};

  @override
  bool listIsByHandle(int userId) => byHandle.contains(userId);

  /// Accounts whose held list the server must be asked about again.
  final Set<int> owedByServer = {};

  @override
  bool peerListOwedByServer(int userId) => owedByServer.contains(userId);

  /// The peers of every "box-ready" stamp asked for.
  final List<List<int>> stamps = [];

  @override
  void markBoxListsReady(Iterable<int> peers) => stamps.add([...peers]);

  /// Fails while E2E is not ready, as the real one does.
  @override
  Future<void> ensureSession(int recipientId, {int deviceId = 1}) => ready
      ? super.ensureSession(recipientId, deviceId: deviceId)
      : Future.error(StateError('E2E not initialized'));

  /// What becomes of a carried list, and the list held after it (null: the
  /// held one stays). One that is not carried as an object is refused.
  CarriedListOutcome carriedOutcome = CarriedListOutcome.adopted;
  VerifiedDeviceList? carriedList;

  @override
  Future<CarriedListOutcome> adoptCarriedDeviceList(
    int userId,
    Object? authorization,
  ) async {
    if (authorization is! Map) return CarriedListOutcome.refused;
    final list = carriedList;
    if (list != null) lists[userId] = list;
    return carriedOutcome;
  }

  /// The identity each session is held with, asked of the caller's `admit`
  /// before anything is sealed on it, as the real layer does.
  final Map<(int, int), String> sessionIdentities = {};

  @override
  Future<String> encrypt(
    int recipientId,
    String plaintext, {
    int deviceId = 1,
    bool Function(String? remoteIdentity)? admit,
  }) {
    final identity = sessionIdentities[(recipientId, deviceId)];
    if (admit != null && !admit(identity)) {
      return Future.error(StateError('session identity refused'));
    }
    return super.encrypt(recipientId, plaintext, deviceId: deviceId);
  }

  ({int version, List<int> live})? _announced;

  @override
  ({int version, List<int> live})? get announcedOwnList => _announced;

  @override
  Future<void> recordAnnouncedOwnList(int version, List<int> live) async =>
      _announced = (version: version, live: live);
}

/// The friend side of the box session, as far as the two modules ask it.
class DeviceFriendLink extends Fake implements BoxFriendLink {
  @override
  bool onBox = true;

  /// The contact records held, by account.
  final Map<int, ContactRecord> contacts = {};

  @override
  ContactRecord? contactOf(int userId) => contacts[userId];

  /// Every list sent to one friend device, as (friend, device, version), and
  /// whether the box takes the next.
  final List<(int, int, Object?)> updates = [];
  bool updateTaken = true;

  @override
  Future<bool> sendListUpdate(
    int userId,
    int deviceId,
    Map<String, dynamic> auth,
  ) async {
    updates.add((userId, deviceId, auth['listVersion']));
    return updateTaken;
  }

  /// The version of every own list announced to all friends, and whether the
  /// box takes every frame of the next. While [announceHold] is set, an
  /// announcement waits for it.
  final List<Object?> announced = [];
  bool announceTaken = true;
  Completer<void>? announceHold;

  @override
  Future<bool> announceOwnList(Map<String, dynamic> auth) async {
    announced.add(auth['listVersion']);
    await announceHold?.future;
    return announceTaken;
  }

  /// Every session noted as started by this device, as (friend, device).
  final List<(int, int)> started = [];

  @override
  void friendSessionStarted(int userId, int deviceId) =>
      started.add((userId, deviceId));
}

/// [ShellBox] that keeps what every permit was asked for.
class DeviceBox extends ShellBox {
  /// Every permit asked for, as (friend, devices, for a goodbye).
  final List<(int, List<int>, bool)> permits = [];

  @override
  FriendPermit? permitFor(
    int friend, {
    Iterable<ContactOutbound> to = const [],
    bool goodbye = false,
  }) {
    permits.add((friend, [for (final t in to) t.peerDeviceId], goodbye));
    return super.permitFor(friend, to: to, goodbye: goodbye);
  }
}

// PR 2.4-3
/// The modules under those that write to our own devices, for one account,
/// wired as the shell wires them; with no chat list and no calm hold.
class DeviceGround {
  DeviceGround({
    required int own,
    required DeviceEncryption encryption,
    required BoxLinks links,
    BoxSiblingAlive? alive,
  }) {
    account.userId = own;
    signal.provider = encryption;
    box.attach(links, alive: alive);
  }

  final AccountScope account = AccountScope();
  final EncryptionSignalPort signal = EncryptionSignalPort();
  final BoxLinkHolder box = BoxLinkHolder();
  final ConversationsChatDirectory _chats = ConversationsChatDirectory();

  late final DeviceLists lists = BoxDeviceLists(
    account: account,
    signal: signal,
    source: signal,
    box: box,
    chats: _chats,
  );

  late final FrameSender frames = FrameSender(
    account: account,
    signal: signal,
    chats: _chats,
    holds: CalmHolds(),
    box: box,
    lists: lists,
  );

  late final DeviceSeals seals = SignalDeviceSeals(
    account: account,
    signal: signal,
    source: signal,
    box: box,
    frames: frames,
    lists: lists,
  );
}

/// A verified list signed as [version], naming [live] live and [revoked]
/// revoked.
VerifiedDeviceList deviceList(
  int version,
  List<int> live, {
  List<int> revoked = const [],
}) => VerifiedDeviceList.enrolled(
  version: version,
  listHash: 'hash-$version',
  authorization: {'listVersion': version},
  devices: [
    for (final id in [...live, ...revoked]..sort())
      DeviceListEntry(
        deviceId: id,
        platform: 'test',
        addedAtMs: 0,
        revokedAtMs: revoked.contains(id) ? 1 : null,
      ),
  ],
);

// PR 2.5-2
/// The first-contact side of the box session, as far as the end of a friendship
/// asks it, over the contacts of [DeviceFriendLink].
class DeviceFirstContactLink extends Fake implements BoxFirstContactLink {
  DeviceFirstContactLink(DeviceFriendLink friends)
    : firstContact = _HeldContacts(friends);

  @override
  final BoxFirstContact firstContact;

  /// Runs when our queues for a friend are to go.
  void Function()? onEnd;

  /// Runs when what waited of somebody is to be read again.
  void Function({required bool requests})? onOfferAgain;

  @override
  void offerAgain(int userId, {bool requests = false}) =>
      onOfferAgain?.call(requests: requests);

  @override
  Future<T> whileParting<T>(
    int userId,
    ContactOutbound to,
    Future<T> Function() send,
  ) => send();

  @override
  Future<void> endBoxFriendship(
    int userId, {
    required bool block,
    ContactRecord? began,
    ContactName? name,
  }) async => onEnd?.call();
}

class _HeldContacts extends Fake implements BoxFirstContact {
  _HeldContacts(this._friends);

  final DeviceFriendLink _friends;

  @override
  ContactRecord? contactOf(int userId) => _friends.contacts[userId];
}
