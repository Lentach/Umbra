import 'package:fireplace/services/box/box_friend_gate.dart';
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
import 'package:fireplace/services/messaging/late_goodbye.dart';
import 'package:fireplace/services/messaging/read_chains.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/box_send_fakes.dart';
import '../../support/contact_seed.dart';
import '../../support/device_module_fakes.dart';

/// A box that notes whom each frame is for.
class _Box extends DeviceBox implements BoxFriendGateOutbox {
  _Box(this.steps);

  final List<String> steps;

  /// Whether the first drain after a start is over: before it, the gate lets
  /// nothing but a goodbye through.
  bool judged = true;

  @override
  FriendPermit? permitFor(
    int friend, {
    Iterable<ContactOutbound> to = const [],
    bool goodbye = false,
  }) => judged || goodbye ? FriendPermit.ungated(friend) : null;

  @override
  Future<BoxSendOutcome> deliverFriend(
    ContactOutbound to,
    Uint8List body, {
    BoxSendMode? mode,
    FriendPermit? permit,
  }) => deliver(to, body, mode: mode);

  @override
  Future<BoxResult<BoxMediaRef>> uploadMediaFriend(
    ContactOutbound to,
    Uint8List framed, {
    FriendPermit? permit,
  }) => throw UnimplementedError();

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

/// No friend here has anything held: none of these is asked.
class _NoKeys extends Fake implements FirstContactPort {}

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
  late _Box box;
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
    box = _Box(steps)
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
            account: ground.account,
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
            dropAnswered: (user, {required ofTheirs}) async =>
                steps.add('answered requests'),
            late: LateGoodbye(
              keys: _NoKeys(),
              signal: ground.signal,
              account: ground.account,
              box: ground.box,
              lists: ground.lists,
            ),
            rows: _Rows(steps),
            holds: _Holds(steps),
          )
          ..onEnded = ((_) => steps.add('chat'))
          ..changed.listen(() => steps.add('lists'));
  });

  test('our own end: our other device hears of it before the friend does, the '
      'history goes before the queues, the lists are told, and only then is a '
      'request that waited read', () async {
    await end.end(bob, block: false);

    expect(steps, [
      'to sid-3',
      'to sid-4',
      'to sid-5',
      'answered requests',
      'history of 10',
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
      'answered requests',
      'queues',
      'chat',
      'held frame',
      'lists',
      'requests that waited',
    ]);
  });

  test('one who still lists us is told where they say they are, also while the '
      'first drain after a start, which reads it, still runs', () async {
    box.judged = false;

    expect(await end.tellEnded(bob, boxAddress(4)), isTrue);

    expect(steps, ['to sid-4']);
  });

  test('a goodbye read for an account that signed out meanwhile ends '
      'nothing', () async {
    final read = chains.run(bob, () => end.takeGoodbye(bob, block: false));
    chains.reset(ReadReset.signOut);

    expect(await read, isFalse);
    expect(steps, isEmpty);
  });
}
