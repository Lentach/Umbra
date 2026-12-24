import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:fireplace/services/messaging/friendship_end.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/box_send_fakes.dart';
import '../../support/contact_seed.dart';
import '../../support/device_module_fakes.dart';

/// A box that notes whom each frame is for.
class _Box extends DeviceBox {
  _Box(this.steps);

  final List<String> steps;

  @override
  Future<BoxSendOutcome> deliver(
    ContactOutbound to,
    Uint8List body, {
    BoxSendMode? mode,
  }) {
    steps.add('to ${to.sid}');
    return super.deliver(to, body, mode: mode);
  }
}

/// The store, as far as the end of a friendship writes to it.
class _Encryption extends DeviceEncryption {
  _Encryption(super.store, this.steps);

  final List<String> steps;

  @override
  Future<PlaintextPurgeResult> purgeConversations(Iterable<int> chats) {
    steps.add('history of ${chats.single}');
    return super.purgeConversations(chats);
  }

  @override
  void releaseCalm(int userId) => steps.add('held frame');
}

/// The end of a friendship (PR 2.5-2 of the messaging refactor): what goes
/// first, and what after it. What each frame says, and to whom, is watched
/// through the whole shell (`messaging_shell_friendship_test.dart`).
///
/// This device is device 1 of account 7, whose other device is 3. Bob is
/// account 2 on devices 4 and 5; the chat with him is chat 10.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const own = 7;
  const bob = 2;

  late List<String> steps;
  late FriendshipEnd end;

  setUp(() {
    steps = [];
    final friends = DeviceFriendLink()
      ..contacts[bob] = contactRecord(
        bob,
        'bob',
        ContactState.friend,
        box: true,
        chatId: 10,
      );
    final box = _Box(steps)
      ..siblings[3] = boxAddress(3)
      ..addresses[bob] = {4: boxAddress(4), 5: boxAddress(5)};
    final link = DeviceFirstContactLink(friends);
    final provider = MessagingProvider()
      ..setEncryptionProvider(
        _Encryption(EncryptionService(), steps)
          ..lists[own] = deviceList(1, [1, 3])
          ..lists[bob] = deviceList(1, [4, 5]),
      )
      ..setCurrentUserId(own)
      ..onBoxContactsChanged = (() => steps.add('lists'));
    addTearDown(provider.dispose);
    provider.boxLinks.attach(
      BoxLinks(outbox: box, friends: friends, firstContact: link),
      alive: null,
    );
    link.onEnd = () {
      steps.add('queues');
      // What the held-frame step below has to end.
      provider.seedCalmHoldForTest(bob, CalmHoldState.waiting);
    };
    end = provider.friendshipEndForTest..onEnded = ((_) => steps.add('chat'));
  });

  test('our own end: our other device hears of it before the friend does, the '
      'queues go after both, and the lists are told last', () async {
    await end.end(bob, block: false);

    expect(steps, [
      'to sid-3',
      'to sid-4',
      'to sid-5',
      'queues',
      'held frame',
      'lists',
    ]);
  });

  test('a goodbye read here: the history goes before the queues, the chat '
      'after them, and the lists are told last', () async {
    expect(await end.takeGoodbye(bob, block: false), isTrue);

    expect(steps, ['history of 10', 'queues', 'chat', 'held frame', 'lists']);
  });
}
