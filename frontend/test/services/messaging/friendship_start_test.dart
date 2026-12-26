import 'dart:async';
import 'dart:convert';

import 'package:fireplace/models/profile_photo.dart';
import 'package:fireplace/services/box/box_first_contact.dart';
import 'package:fireplace/services/box/box_friends.dart';
import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/device_list/device_list_cache.dart';
import 'package:fireplace/services/encryption/prekey_identity.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/chat_directory.dart';
import 'package:fireplace/services/messaging/friend_requests.dart';
import 'package:fireplace/services/messaging/friendship_news.dart';
import 'package:fireplace/services/messaging/friendship_start.dart';
import 'package:fireplace/services/messaging/message_outbox.dart';
import 'package:fireplace/services/messaging/profile_sync.dart';
import 'package:fireplace/services/messaging/read_chains.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/box_send_fakes.dart';
import '../../support/contact_seed.dart';
import '../../support/device_module_fakes.dart';

const _own = 7;
const _bob = 2;

/// A queue id or a key as the box spells one.
final String _boxId = '${'q' * 42}A';

/// The box's first-contact half and the records it makes, noting each step.
class _Contacts extends Fake implements BoxFirstContactLink, BoxFirstContact {
  _Contacts(this.steps, this.held);

  final List<String> steps;
  final Map<int, ContactRecord> held;

  /// Whether the box makes no queue.
  bool noQueue = false;

  /// When the last request kept came.
  DateTime? cameAt;

  @override
  Future<bool> keep({
    required int userId,
    required int deviceId,
    required String signal,
    required FirstContactClaim claim,
    int? localId,
    DateTime? receivedAt,
  }) async {
    cameAt = receivedAt;
    return true;
  }

  void _put(int user, ContactState state) =>
      held[user] = contactRecord(user, 'bob', state, box: true);

  @override
  BoxFirstContact get firstContact => this;

  @override
  bool get boxReady => true;

  @override
  ContactRecord? contactOf(int userId) => held[userId];

  @override
  E2eProfile? get ownProfile => (username: 'me', tag: '0007', avatar: null);

  @override
  Future<bool> asked({
    required int userId,
    required FirstContactClaim profile,
    required List<ContactOutbound> addresses,
    Map<int, Map<String, dynamic>> bundles = const {},
    String? offered,
  }) async {
    steps.add('kept as asked');
    _put(userId, ContactState.pendingOut);
    return true;
  }

  @override
  bool isOver(int userId, String name) => false;

  @override
  bool cameBefore(BoxInboxEntry entry) => false;

  @override
  Future<bool> befriend(
    int userId, {
    FirstContactClaim? profile,
    ProfilePhotoRef? avatar,
    List<ContactOutbound>? addresses,
    Map<int, Map<String, dynamic>>? bundles,
    String? offered,
  }) async {
    steps.add('kept as a friend');
    _put(userId, ContactState.friend);
    return true;
  }

  @override
  Future<ContactQueue?> firstContactQueue(int userId) async {
    if (noQueue) return null;
    steps.add('our queue');
    final queue = ContactQueue(
      rid: 'rid',
      sid: _boxId,
      nid: 'nid',
      authPriv: '',
      sealPriv: '',
      sealPub: _boxId,
    );
    held[userId] = held[userId]!.copyWith(queues: [queue]);
    return queue;
  }

  @override
  Future<BoxRequestSend> deliverRequest(
    ContactOutbound to,
    Uint8List body,
  ) async {
    steps.add('to their device ${to.peerDeviceId}');
    return BoxRequestSend.taken;
  }

  @override
  Future<FriendWrite> acceptFirstContact(
    int userId,
    int deviceId, {
    required String sid,
    required String sealPub,
    required E2eProfile profile,
    required String? learnedUnder,
  }) async {
    steps.add('their queue');
    return FriendWrite.stored;
  }

  @override
  void firstContactFriend(int userId) => steps.add('handoffs');

  @override
  void offerAgain(int userId, {bool requests = false}) =>
      steps.add('what waited to be read');

  @override
  Future<void> retireFirstContact(int userId) async =>
      steps.add('our queue gone');
}

/// A box that notes each word to our own other device.
class _Box extends DeviceBox {
  _Box(this.steps);

  final List<String> steps;

  @override
  Future<BoxSendOutcome> deliver(
    ContactOutbound to,
    Uint8List body, {
    BoxSendMode? mode,
  }) {
    steps.add('to our device ${to.peerDeviceId}');
    return super.deliver(to, body, mode: mode);
  }
}

/// The encryption layer: everything it is asked about is sound, and a frame
/// carries Bob's own request. [looked] holds the look at a frame's key.
class _Keys extends Fake implements FirstContactPort {
  Completer<void>? looked;

  @override
  Future<VerifiedDeviceList> adoptServedAccount(
    int user, {
    required String identityKey,
    required Map<String, dynamic>? authorization,
    bool replaceStaleAnchor = false,
  }) async => deviceList(1, [4, 5]);

  @override
  Future<void> buildSessionFromServedBundle(
    int user,
    int deviceId,
    Map<String, dynamic> bundle,
  ) async {}

  @override
  Future<FriendFrameIdentity> friendFrameIdentity(
    int user,
    String ciphertext,
  ) async {
    await looked?.future;
    return FriendFrameIdentity.matches;
  }

  @override
  Future<String> decrypt(
    int user,
    String ciphertext, {
    required int deviceId,
    int? messageId,
    void Function(String? remoteIdentity)? onIdentity,
  }) async => jsonEncode(
    E2eEnvelope.buildFriendRequest(
      sid: _boxId,
      sealPub: _boxId,
      profile: (username: 'bob', tag: '0002', avatar: null),
    ),
  );
}

class _Chats extends Fake implements ChatDirectory {
  _Chats(this.steps);

  final List<String> steps;

  @override
  void refreshChats() => steps.add('chats');
}

class _Outbox extends Fake implements MessageOutbox {
  _Outbox(this.steps);

  final List<String> steps;

  @override
  void kick(int friend, {int? addressChangedDevice}) =>
      steps.add('what waited');
}

class _Profile extends Fake implements ProfileSync {
  @override
  Future<void> refreshIfStale() async {}
}

/// The beginning of a friendship (PR 2.5-3 of the messaging refactor): what
/// goes first, and what the two halves know of each other. What each frame
/// says, under which keys, is watched through the whole shell on real Signal
/// (`messaging_provider_box_first_contact_test.dart`).
///
/// This device is device 1 of account 7, whose other device is 3. Bob is
/// account 2 on devices 4 and 5.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> steps;
  late _Contacts contacts;
  late _Box box;
  late _Keys keys;
  late ReadChains chains;
  late FriendshipStart start;
  late FriendRequests requests;

  setUp(() {
    steps = [];
    final friends = DeviceFriendLink();
    contacts = _Contacts(steps, friends.contacts);
    box = _Box(steps)..siblings[3] = boxAddress(3);
    keys = _Keys();
    chains = ZonedReadChains();
    final ground = DeviceGround(
      own: _own,
      encryption: DeviceEncryption(EncryptionService())
        ..lists[_own] = deviceList(1, [1, 3])
        ..lists[_bob] = deviceList(1, [4, 5]),
      links: BoxLinks(outbox: box, friends: friends, firstContact: contacts),
    );
    ground.lists.refreshed.listen(() => steps.add('device lists'));
    final news = FriendshipNews(
      signal: ground.signal,
      box: ground.box,
      lists: ground.lists,
      seals: ground.seals,
      frames: ground.frames,
      chains: chains,
      chats: _Chats(steps),
    );
    start =
        FriendshipStart(
            keys: keys,
            signal: ground.signal,
            account: ground.account,
            box: ground.box,
            lists: ground.lists,
            chains: chains,
            profile: _Profile(),
            news: news,
            outbox: _Outbox(steps),
            chats: _Chats(steps),
          )
          ..onMade = ((_, {required outgoing}) => steps.add('the answer'))
          ..contactsChanged.listen(() => steps.add('friends lists'))
          ..changed.listen(() => steps.add('screen'));
    requests = FriendRequests(
      keys: keys,
      signal: ground.signal,
      account: ground.account,
      box: ground.box,
      lists: ground.lists,
      profile: _Profile(),
      news: news,
      start: start,
    )..contactsChanged.listen(() => steps.add('friends lists'));
  });

  final bobServed = {
    'id': _bob,
    'username': 'bob',
    'tag': '0002',
    'devices': [
      for (final device in [4, 5])
        {
          'deviceId': device,
          'bundle': {'identityPublicKey': 'key-bob'},
          'requestSid': _boxId,
          'sealPub': _boxId,
        },
    ],
  };

  test('their yes to our request: the friend is kept, then the friends lists '
      'hear of it, whoever waits for the answer, the chats, the device lists, '
      'what they sent before, what waited to go out, and the screen last', () async {
    contacts._put(_bob, ContactState.pendingOut);

    expect(await start.takeAccept(_bob, '{}'), isTrue);

    expect(steps, [
      'kept as a friend',
      'handoffs',
      'friends lists',
      'the answer',
      'chats',
      'device lists',
      'what waited to be read',
      'what waited',
      'screen',
    ]);
  });

  test('our own request: our other device hears of it before they do, and the '
      'friends lists when it is out', () async {
    expect(await requests.send(bobServed), FirstContactSend.sent);

    expect(steps, [
      'kept as asked',
      'our queue',
      'to our device 3',
      'to their device 4',
      'to their device 5',
      'friends lists',
      'what waited to be read',
    ]);
  });

  test('their request is kept by the day it came, however long it waited', () async {
    final came = DateTime.now().toUtc().subtract(const Duration(days: 20));

    expect(
      await start.readRequest(
        BoxInboxEntry(
          rid: 'request-rid',
          id: 'm1',
          localId: 1,
          peerUserId: _bob,
          senderDeviceId: 4,
          signal: '3:AQID',
          carriedClaim: BoxFirstContact.encodeClaim(
            (username: 'bob', tag: '0002'),
          ),
          receivedAt: came,
          acked: true,
        ),
        '3:AQID',
      ),
      isTrue,
    );

    expect(contacts.cameAt, came);
  });

  test('a request of ours without a queue goes to nobody, and what waited of '
      'them is read again', () async {
    contacts.noQueue = true;

    expect(await requests.send(bobServed), FirstContactSend.failed);

    expect(steps, [
      'kept as asked',
      'our queue gone',
      'what waited to be read',
    ]);
  });

  test('a request of ours that fails while theirs is being read waits for it: '
      'they are a friend then, and the queue stays', () async {
    keys.looked = Completer<void>();
    box
      ..full.add(3)
      ..hold = Completer<void>();
    final sent = requests.send(bobServed);
    await pumpEventQueue();
    final read = chains.run(
      _bob,
      () => start.readRequest(
        BoxInboxEntry(
          rid: 'request-rid',
          id: 'm1',
          localId: 1,
          peerUserId: _bob,
          senderDeviceId: 4,
          signal: '3:AQID',
          carriedClaim: BoxFirstContact.encodeClaim(
            (username: 'bob', tag: '0002'),
          ),
          receivedAt: DateTime.now().toUtc(),
          acked: true,
        ),
        '3:AQID',
      ),
    );
    box.hold!.complete();
    await pumpEventQueue();
    keys.looked!.complete();

    expect(await read, isTrue);
    expect(await sent, FirstContactSend.failed);
    expect(contacts.contactOf(_bob)?.state, ContactState.friend);
    expect(steps, isNot(contains('our queue gone')));
  });
}
