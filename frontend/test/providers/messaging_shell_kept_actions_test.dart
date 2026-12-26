import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/services/messaging/box_action_failure.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Decision 170 (#368): an edit and a reaction made without a
/// connection stand, wait on the device, and go out by themselves when it is
/// back, also after the app was closed. Here what the person sees of it; the
/// waiting itself is `action_sender_test.dart`'s.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const alice = 5;
  const bob = 2;
  const chat = 10;

  late MessagingShell shell;
  late List<BoxActionFailure> said;

  Future<void> open({bool again = false, bool recordsLate = false}) async {
    shell = await MessagingShell.start(
      user: alice,
      again: again,
      recordsLate: recordsLate,
    );
    addTearDown(shell.dispose);
    said = [];
    shell.actionFailures.listen(said.add);
    shell.links.boxReady = !again;
    shell
      ..friend(bob, chat: chat, devices: [4, 7])
      ..alsoOn([]);
  }

  /// The actions of [type] written to Bob's [device] since this start.
  List<E2eBoxAction> toBob(String type, {int device = 4}) => [
    for (final (to, frame) in shell.box.delivered)
      if (to.sid == 'sid-$bob-$device')
        if (E2eEnvelope.parseAction(utf8.decode(frame.signal))
            case final action? when action.type == type)
          action,
  ];

  MessageModel row(String wire) =>
      shell.messaging.messages.singleWhere((m) => m.wireId == wire);

  Future<Map<String, Map<String, dynamic>>> kept() =>
      shell.encryption.store.boxUnsent(alice, chat);

  void lineGoes() => shell.links.boxReady = false;

  Future<void> lineBack() async {
    shell.links.boxReady = true;
    shell
      ..refreshDeviceLists()
      ..boxReady();
    await shell.settle(80);
  }

  /// A message of ours, and its wire id.
  Future<String> sent(String words) async {
    await open();
    await shell.openChat(chat);
    shell.messaging.sendMessage(words);
    await shell.settle(80);
    lineGoes();
    return shell.messaging.messages.last.wireId!;
  }

  final kinds = <String, (void Function(MessageModel), bool Function(String))>{
    E2eEnvelope.typeEdit: (
      (m) => shell.messaging.editMessage(m.id, 'two'),
      (wire) => row(wire).content == 'two',
    ),
    E2eEnvelope.typeReact: (
      (m) => unawaited(shell.react(m.id, 'A')),
      (wire) => row(wire).reactions['A']?.contains(alice) ?? false,
    ),
  };

  for (final MapEntry(key: type, value: (act, stands)) in kinds.entries) {
    test('$type: it stands and says that it waits; the app is closed and '
        'started: it stands still, adds no message, and each device of the '
        'friend has it once the line is back, one time', () async {
      final wire = await sent('one');
      act(row(wire));
      await shell.settle(80);
      expect(stands(wire), isTrue);
      expect(said, [BoxActionFailure.waits]);
      expect(toBob(type), isEmpty);

      await open(again: true);
      await shell.openChat(chat);
      expect(stands(wire), isTrue);
      await lineBack();
      expect(shell.messaging.messages, hasLength(1));
      expect(shell.sentTo(bob), isEmpty);
      for (final device in [4, 7]) {
        expect(
          [for (final f in toBob(type, device: device)) f.targetWire],
          [wire],
          reason: 'device $device',
        );
      }
      expect(await kept(), isEmpty);
    });
  }

  test('the app ended before the row was written: the row has the edit as soon '
      'as the friend gets it', () async {
    final wire = await sent('one');
    shell.messaging.editMessage(row(wire).id, 'two');
    await shell.settle(80);
    final MapEntry(key: name, value: entry) = (await kept()).entries.single;
    shell.messaging.editMessage(row(wire).id, 'one');
    await shell.settle(80);
    expect(row(wire).content, 'one');
    await shell.encryption.store.saveBoxUnsent(alice, name, entry);

    await open(again: true);
    await shell.openChat(chat);
    await lineBack();
    expect(row(wire).content, 'two');
    expect(toBob(E2eEnvelope.typeEdit), hasLength(1));
  });

  for (final MapEntry(key: type, value: (act, stands)) in {
    ...kinds,
    E2eEnvelope.typePin: (
      (MessageModel m) => shell.pin(chat, m.id),
      (String wire) => shell.pinned(chat) == row(wire).id,
    ),
  }.entries) {
    test('$type: the line died in silence and the app was closed before an '
        'answer: at the next start, whose records open after the lists are '
        'looked at, the row has it as the friend does', () async {
      final wire = await sent('one');
      shell.links.boxReady = true;
      shell.box.hold = Completer();
      act(row(wire));
      await shell.settle(80);

      await open(again: true, recordsLate: true);
      shell.refreshDeviceLists();
      await shell.settle(80);
      await shell.recordsOpen();
      await shell.settle(80);
      await shell.openChat(chat);
      await lineBack();
      expect(toBob(type), hasLength(1));
      expect(stands(wire), isTrue);
    });
  }

  /// The line died in silence under [act] on our message 'one', and the app
  /// was closed before an answer: no row has what was done.
  Future<String> closedAtOnce(void Function(MessageModel) act) async {
    final wire = await sent('one');
    shell.links.boxReady = true;
    shell.box.hold = Completer();
    act(row(wire));
    await shell.settle(80);
    await open(again: true, recordsLate: true);
    return wire;
  }

  /// The encryption is ready with the chat open; its rows are read then, and
  /// that read answers only after [meanwhile].
  Future<void> readLate(Future<void> Function() meanwhile) async {
    await shell.openChat(chat);
    expect(shell.messaging.messages, isEmpty);
    final late = shell.encryption.recordsReadHold = Completer<void>();
    await shell.recordsOpen();
    await shell.settle(80);
    shell.encryption.recordsReadHold = null;
    await meanwhile();
    late.complete();
    await shell.settle(80);
  }

  Future<void> delivered(String wire) async {
    await shell.offer(
      shell.inboundReceipt(
        E2eReceiptKind.delivered,
        [wire],
        from: bob,
        device: 4,
      ),
    );
    await shell.settle(80);
  }

  for (final MapEntry(key: type, value: (act, stands)) in kinds.entries) {
    test('$type: its chat is open, empty for want of a connection, when that '
        'comes back: the row has it', () async {
      final wire = await closedAtOnce(act);
      await readLate(lineBack);
      expect(stands(wire), isTrue);
      expect(toBob(type), hasLength(1));
    });

    test('$type: the next receipt after that does not take it out of the '
        'record', () async {
      final wire = await closedAtOnce(act);
      await readLate(lineBack);
      await delivered(wire);
      await open(again: true);
      await shell.openChat(chat);
      expect(row(wire).deliveryStatus, MessageDeliveryStatus.delivered);
      expect(stands(wire), isTrue);
    });
  }

  test("a friend's edit, a receipt and a friend's delete that come while the "
      'chat is read: the row that is read then changes none of them, nor does '
      'the next change of it', () async {
    await open();
    await shell.openChat(chat);
    shell.messaging.sendMessage('ours');
    await shell.settle(80);
    final ours = shell.messaging.messages.single.wireId!;
    final id = shell.messaging.messages.single.id;
    for (final (n, wire) in ['wire-edited', 'wire-gone-1'].indexed) {
      await shell.offer(
        shell.inbound(
          wire,
          from: bob,
          device: 4,
          localId: id + 100 + n,
          wireId: wire,
        ),
      );
    }
    await shell.settle(80);

    await open(again: true, recordsLate: true);
    await readLate(() async {
      await delivered(ours);
      final later = shell.receivedAt.add(const Duration(minutes: 1));
      for (final (type, target) in [
        (E2eEnvelope.typeEdit, 'wire-edited'),
        (E2eEnvelope.typeDelete, 'wire-gone-1'),
      ]) {
        final frame = E2eEnvelope.buildAction(
          type,
          targetSender: bob,
          targetWire: target,
          sentAt: later,
          content: type == E2eEnvelope.typeEdit ? 'new' : '',
        );
        await shell.offer(
          shell.inboundOf(frame, from: bob, device: 4, deliveredAt: later),
        );
      }
      await shell.settle(80);
    });
    void right() {
      expect(row(ours).deliveryStatus, MessageDeliveryStatus.delivered);
      expect(row('wire-edited').content, 'new');
      expect(shell.messaging.messages, hasLength(2));
    }

    right();
    unawaited(shell.react(row('wire-edited').id, 'A'));
    unawaited(shell.react(row(ours).id, 'A'));
    await shell.settle(80);
    await open(again: true);
    await shell.openChat(chat);
    right();
    expect(row('wire-edited').reactions['A'], contains(alice));
  });

  test('an edit and a reaction on one message, both waiting: at the next '
      'start its record has both, and the chat list the new words', () async {
    final wire = await closedAtOnce((m) {
      shell.messaging.editMessage(m.id, 'two');
      unawaited(shell.react(m.id, 'A'));
    });
    final late = shell.encryption.recordsReadHold = Completer<void>();
    await shell.recordsOpen();
    await shell.settle(80);
    late.complete();
    shell.encryption.recordsReadHold = null;
    await lineBack();
    expect(shell.conversations.lastMessages[chat]?.content, 'two');
    await open(again: true);
    await shell.openChat(chat);
    expect(row(wire).content, 'two');
    expect(row(wire).reactions['A'], contains(alice));
  });

  group("the friend's key is another one than when the person edited", () {
    late String wire;

    /// Our 'one', edited to [words] under Bob's first key, without a line.
    Future<void> edited([String words = 'two']) async {
      wire = await sent('one');
      shell.encryption.anchors[bob] = 'KEY-1';
      shell.messaging.editMessage(row(wire).id, words);
      await shell.settle(80);
      expect(row(wire).content, words);
      expect(said, [BoxActionFailure.waits]);
      said.clear();
    }

    /// No edit went, the message is again as he has it, and the chat says so.
    /// [listed]: what the chat list shows; null = it was not filled since the
    /// start.
    Future<void> undone({String? listed = 'one'}) async {
      expect(toBob(E2eEnvelope.typeEdit), isEmpty);
      expect(toBob(E2eEnvelope.typeEdit, device: 7), isEmpty);
      expect(row(wire).content, 'one');
      expect(row(wire).editedAt, isNull);
      expect(shell.conversations.lastMessages[chat]?.content, listed);
      expect(said, [BoxActionFailure.edit]);
      expect(await kept(), isEmpty);
    }

    test('it does not get the edit; the message is as it was, now and after '
        'a restart', () async {
      await edited();
      shell.encryption.anchors[bob] = 'KEY-2';
      await lineBack();
      await undone();

      await open(again: true);
      shell.encryption.anchors[bob] = 'KEY-2';
      await shell.openChat(chat);
      await lineBack();
      expect(row(wire).content, 'one');
      expect(said, isEmpty);
    });

    test('of two edits that waited none goes, and the message has the words '
        'from before both', () async {
      await edited();
      shell.messaging.editMessage(row(wire).id, 'three');
      await shell.settle(80);
      said.clear();
      shell.encryption.anchors[bob] = 'KEY-2';
      await lineBack();
      await undone();
    });

    test('the app was closed in between: the same', () async {
      await edited();
      await open(again: true);
      shell.encryption.anchors[bob] = 'KEY-2';
      await shell.openChat(chat);
      await lineBack();
      await undone(listed: null);
    });

    test(
      'our other device edited the message later: that edit stands',
      () async {
        await edited();
        shell.alsoOn([MessagingShell.siblingDevice]);
        shell.encryption.sessions.add((alice, MessagingShell.siblingDevice));
        final later = DateTime.now().toUtc().add(const Duration(minutes: 1));
        await shell.offer(
          shell.inboundOf(
            E2eEnvelope.buildAction(
              E2eEnvelope.typeEdit,
              targetSender: alice,
              targetWire: wire,
              sentAt: later,
              content: 'three',
              sentTo: bob,
            ),
            from: alice,
            device: MessagingShell.siblingDevice,
            deliveredAt: later,
          ),
        );
        await shell.settle(80);
        expect(row(wire).content, 'three');
        shell.encryption.anchors[bob] = 'KEY-2';
        shell.messaging.kickSendPump(bob);
        await shell.settle(80);
        expect(row(wire).content, 'three');
        expect(said, [BoxActionFailure.edit]);
        expect(await kept(), isEmpty);
      },
    );

    test('the person takes the new key with the app open: it ends at once, '
        'also without a line', () async {
      await edited();
      shell.encryption.anchors[bob] = 'KEY-2';
      shell.messaging.kickSendPump(bob);
      await shell.settle(80);
      await undone();
    });

    test('the same key: it goes', () async {
      await edited();
      await open(again: true);
      shell.encryption.anchors[bob] = 'KEY-1';
      await shell.openChat(chat);
      await lineBack();
      expect(toBob(E2eEnvelope.typeEdit), hasLength(1));
      expect(row(wire).content, 'two');
      expect(said, isEmpty);
    });
  });

  test('the first look at the lists fails and the next one does not: what '
      'waits goes then, not minutes later', () async {
    final wire = await sent('one');
    shell.messaging.editMessage(row(wire).id, 'two');
    await shell.settle(80);

    shell.reconnect();
    shell.encryption.unverifiable.add(alice);
    await lineBack();
    expect(toBob(E2eEnvelope.typeEdit), isEmpty);
    shell.encryption.unverifiable.clear();
    shell.lookUpAgain(alice);
    await shell.settle(80);
    expect(toBob(E2eEnvelope.typeEdit), hasLength(1));
  });

  test(
    'a pin waits as long as any other, also on a message that disappears '
    'by its timer: the friend would keep the one before it for good',
    () async {
      await open();
      await shell.openChat(chat);
      shell.messaging.sendMessage('one', expiresIn: 60);
      await shell.settle(80);
      lineGoes();
      final message = shell.messaging.messages.single;
      expect(message.expiresAt, isNotNull);
      shell.pin(chat, message.id);
      await shell.settle(80);
      expect(said, [BoxActionFailure.waits]);
      expect((await kept()).values.single, isNot(contains('ttl')));
    },
  );

  test('an edit taken back while it waits: the message was never edited, and '
      'nothing goes', () async {
    final wire = await sent('one');
    shell.messaging.editMessage(row(wire).id, 'two');
    await shell.settle(80);
    shell.messaging.editMessage(row(wire).id, 'one');
    await shell.settle(80);
    expect(row(wire).content, 'one');
    expect(row(wire).editedAt, isNull);
    await lineBack();
    expect(toBob(E2eEnvelope.typeEdit), isEmpty);
  });

  test('an edit taken back while the lists of a new connect are looked up does '
      'not come back on its row', () async {
    final wire = await sent('one');
    shell.links.boxReady = true;
    final lookup = shell.encryption.fetchHold = Completer<void>();
    shell
      ..reconnect()
      ..refreshDeviceLists();
    await shell.settle();
    shell.messaging.editMessage(row(wire).id, 'two');
    await shell.settle(80);
    shell.messaging.editMessage(row(wire).id, 'one');
    await shell.settle(80);
    lookup.complete();
    await shell.settle(160);
    expect(row(wire).content, 'one');
    expect(row(wire).editedAt, isNull);
    expect(toBob(E2eEnvelope.typeEdit), isEmpty);
  });

  test('a reaction taken off while it waits: nothing goes', () async {
    final wire = await sent('one');
    unawaited(shell.react(row(wire).id, 'A'));
    await shell.settle(80);
    unawaited(shell.unreact(row(wire).id, 'A'));
    await shell.settle(80);
    expect(row(wire).reactions, isEmpty);
    await lineBack();
    expect(toBob(E2eEnvelope.typeReact), isEmpty);
  });

  test('a reaction no answer came for does not come back over the one tapped '
      'after it', () async {
    final wire = await sent('one');
    shell.links.boxReady = true;
    final held = shell.box.hold = Completer<void>();
    unawaited(shell.react(row(wire).id, 'A'));
    await shell.settle(80);
    shell.box.hold = Completer<void>();
    unawaited(shell.react(row(wire).id, 'B'));
    await shell.settle(80);
    held.complete();
    await shell.settle(80);
    expect(row(wire).reactions.keys, ['B']);
  });

  test('the record keeps the time of a reaction', () async {
    final wire = await sent('one');
    shell.links.boxReady = true;
    unawaited(shell.react(row(wire).id, 'A'));
    await shell.settle(80);
    final times = row(wire).reactionTimes;
    expect(times.keys, [alice]);
    expect(await kept(), isEmpty);
    await open(again: true);
    await shell.openChat(chat);
    expect(row(wire).reactionTimes, times);
  });

  test('a reaction refused after another was tapped leaves the other '
      'alone', () async {
    final wire = await sent('one');
    shell.links.boxReady = true;
    shell.box.refuse.addAll([4, 7]);
    final held = shell.box.hold = Completer<void>();
    final first = shell.react(row(wire).id, 'A');
    await shell.settle(80);
    shell.box.hold = Completer<void>();
    unawaited(shell.react(row(wire).id, 'B'));
    await shell.settle(80);
    held.complete();
    expect(await first, isFalse);
    expect(row(wire).reactions.keys, ['B']);
  });

  test('two reactions and two edits, each pair refused, the first one first: '
      'the message is as it was before both, also in its record', () async {
    final wire = await sent('one');
    shell.links.boxReady = true;
    shell.box.refuse.addAll([4, 7]);
    for (final (first, second) in <(void Function(), void Function())>[
      (
        () => unawaited(shell.react(row(wire).id, 'A')),
        () => unawaited(shell.react(row(wire).id, 'B')),
      ),
      (
        () => shell.messaging.editMessage(row(wire).id, 'two'),
        () => shell.messaging.editMessage(row(wire).id, 'three'),
      ),
    ]) {
      final holds = [Completer<void>(), Completer<void>()];
      shell.box.hold = holds[0];
      first();
      await shell.settle(80);
      shell.box.hold = holds[1];
      second();
      await shell.settle(80);
      for (final hold in holds) {
        hold.complete();
        await shell.settle(80);
      }
    }
    void asBefore() {
      expect(row(wire).reactions, isEmpty);
      expect(row(wire).content, 'one');
      expect(row(wire).editedAt, isNull);
    }

    asBefore();
    await open(again: true);
    await shell.openChat(chat);
    asBefore();
  });

  test('our next reaction is later than the one the message has, also when our '
      'clock was set back since', () async {
    final wire = await sent('one');
    shell.links.boxReady = true;
    shell
      ..alsoOn([MessagingShell.siblingDevice])
      ..refreshDeviceLists();
    shell.encryption.sessions.add((alice, MessagingShell.siblingDevice));
    await shell.settle();
    final before = DateTime.now().toUtc().add(const Duration(minutes: 3));
    await shell.offer(
      shell.inboundOf(
        E2eEnvelope.buildAction(
          E2eEnvelope.typeReact,
          targetSender: alice,
          targetWire: wire,
          sentAt: before,
          emoji: 'B',
          on: true,
          sentTo: bob,
        ),
        from: alice,
        device: MessagingShell.siblingDevice,
        deliveredAt: before,
      ),
    );
    await shell.settle(80);
    expect(row(wire).reactions.keys, ['B']);
    expect(await shell.react(row(wire).id, 'C'), isTrue);
    expect(
      row(wire).reactionTimes[alice],
      before.millisecondsSinceEpoch + 1,
    );
  });

  test('its message is deleted here, or its chat is cleared, while it waits: '
      'nothing goes, nothing is left', () async {
    for (final gone in <void Function(MessageModel)>[
      (m) => shell.messaging.deleteMessage(m.id, forEveryone: false),
      (_) => shell.clearChat(chat),
    ]) {
      final wire = await sent('one');
      shell.messaging.editMessage(row(wire).id, 'two');
      await shell.settle(80);
      gone(row(wire));
      await shell.settle(80);
      expect(await kept(), isEmpty);
      await lineBack();
      expect(toBob(E2eEnvelope.typeEdit), isEmpty);
    }
  });

  test('the chat is cleared while the edit is on its way: it does not lie on '
      'the device again after it', () async {
    final wire = await sent('one');
    shell.links.boxReady = true;
    shell.box.unanswered.addAll([4, 7]);
    final held = shell.box.hold = Completer<void>();
    shell.messaging.editMessage(row(wire).id, 'two');
    await shell.settle(80);
    shell.clearChat(chat);
    await shell.settle(80);
    held.complete();
    await shell.settle(80);
    expect(await kept(), isEmpty);
  });

  test('a pin whose chat is cleared while the lists are looked up leaves the '
      'banner; one whose place a newer one took does not', () async {
    final wire = await sent('one');
    shell.messaging.sendMessage('two');
    await shell.settle(80);
    final first = row(wire).id;
    final second = shell.messaging.messages.firstWhere((m) => m.id != first).id;
    shell.links.boxReady = true;
    Future<void> lookup(Future<void> Function() meanwhile) async {
      final lookup = shell.encryption.fetchHold = Completer<void>();
      shell
        ..reconnect()
        ..refreshDeviceLists();
      await shell.settle();
      shell.pin(chat, first);
      await shell.settle(80);
      expect(shell.pinned(chat), first);
      await meanwhile();
      lookup.complete();
      await shell.settle(160);
    }

    await lookup(() async {
      shell.pin(chat, second);
      await shell.settle(80);
    });
    expect(shell.pinned(chat), second);
    await lookup(() async => shell.clearChat(chat));
    expect(shell.pinned(chat), second);
  });

  test('a sign-out takes what waits with it', () async {
    final wire = await sent('one');
    shell.messaging.editMessage(row(wire).id, 'two');
    await shell.settle(80);
    shell.signOut();
    await shell.settle(80);
    expect(await kept(), isEmpty);
  });

  test("a message that one device of the friend confirmed without the box's "
      'answer: his other one gets it 30 s later, one time, however often the '
      'waiting actions are looked for meanwhile', () {
    fakeAsync((clock) {
      late final String wire;
      var confirmed = false;
      unawaited(() async {
        await open();
        await shell.openChat(chat);
        shell.box.unanswered.addAll([4, 7]);
        shell.messaging.sendMessage('one');
        await shell.settle(80);
        shell.box.unanswered.clear();
        shell.box.delivered.clear();
        wire = (await kept()).values.single['w'] as String;
        await shell.offer(
          shell.inboundReceipt(
            E2eReceiptKind.delivered,
            [wire],
            from: bob,
            device: 4,
          ),
        );
        for (var i = 0; i < 80; i++) {
          shell.messaging.kickSendPumps();
          await Future<void>.delayed(Duration.zero);
        }
        confirmed = true;
      }());
      List<(String, String?)> told() => [
        for (final (to, frame) in shell.box.delivered)
          if (E2eEnvelope.parse(utf8.decode(frame.signal)) case final fields
              when fields.type == E2eEnvelope.typeMessage)
            (to.sid, fields.msgId),
      ];

      clock.elapse(const Duration(seconds: 29));
      expect(confirmed, isTrue);
      expect(shell.messaging.messages.single.id, greaterThan(0));
      expect(told(), isEmpty);

      clock.elapse(const Duration(seconds: 2));
      expect(told(), [('sid-$bob-7', wire)]);

      shell.messaging.kickSendPumps();
      clock.elapse(const Duration(hours: 1));
      expect(told(), hasLength(1));
    });
  });
}
