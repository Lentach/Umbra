import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/chat_directory.dart';
import 'package:fireplace/services/messaging/chat_rows.dart';
import 'package:fireplace/services/messaging/foreign_holds.dart';
import 'package:fireplace/services/messaging/friendship_end.dart';
import 'package:fireplace/services/messaging/friendship_news.dart';
import 'package:fireplace/services/messaging/read_chains.dart';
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

class _Rows extends Fake implements ChatRows {
  _Rows(this.steps);

  final List<String> steps;

  @override
  void purge(Iterable<int> chats) => steps.add('history of ${chats.single}');
}

class _Holds extends Fake implements ForeignHolds {
  _Holds(this.steps);

  final List<String> steps;

  @override
  void end(int peer) => steps.add('held frame');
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
  late ReadChains chains;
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
    final ground = DeviceGround(
      own: own,
      encryption: DeviceEncryption(EncryptionService())
        ..lists[own] = deviceList(1, [1, 3])
        ..lists[bob] = deviceList(1, [4, 5]),
      links: BoxLinks(
        outbox: box,
        friends: friends,
        firstContact: DeviceFirstContactLink(friends)
          ..onEnd = (() => steps.add('queues'))
          ..onOfferAgain = ({required requests}) =>
              steps.add('${requests ? 'requests' : 'all'} that waited'),
      ),
    );
    chains = ZonedReadChains();
    end =
        FriendshipEnd(
            box: ground.box,
            seals: ground.seals,
            frames: ground.frames,
            chains: chains,
            news: FriendshipNews(
              signal: ground.signal,
              box: ground.box,
              lists: ground.lists,
              seals: ground.seals,
              frames: ground.frames,
              chains: chains,
              chats: ConversationsChatDirectory(),
            ),
            rows: _Rows(steps),
            holds: _Holds(steps),
          )
          ..onEnded = ((_) => steps.add('chat'))
          ..changed.listen(() => steps.add('lists'));
  });

  test('our own end: our other device hears of it before the friend does, the '
      'queues go after both, the lists are told, and only then is a request '
      'that waited read', () async {
    await end.end(bob, block: false);

    expect(steps, [
      'to sid-3',
      'to sid-4',
      'to sid-5',
      'queues',
      'held frame',
      'lists',
      'requests that waited',
    ]);
  });

  test('a goodbye read here: the history goes before the queues, the chat '
      'after them, the lists are told, and only then is a request that waited '
      'read', () async {
    expect(await end.takeGoodbye(bob, block: false), isTrue);

    expect(steps, [
      'history of 10',
      'queues',
      'chat',
      'held frame',
      'lists',
      'requests that waited',
    ]);
  });

  test('a goodbye read for an account that signed out meanwhile ends '
      'nothing', () async {
    final read = chains.run(bob, () => end.takeGoodbye(bob, block: false));
    chains.reset(ReadReset.signOut);

    expect(await read, isFalse);
    expect(steps, isEmpty);
  });
}
