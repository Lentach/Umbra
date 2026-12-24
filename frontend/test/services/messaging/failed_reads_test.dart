import 'package:fireplace/models/message_labels.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/services/messaging/failed_reads.dart';
import 'package:fireplace/utils/decryption_failure_policy.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/read_ground.dart';

/// The rules of a box frame that could not be decrypted (`FailedReads`, PR
/// 2.4-4 of the messaging refactor): what is finished and what is offered
/// again, who is asked to re-key and how often, and what each reset forgets.
///
/// This device belongs to account 5. Bob (2) is a friend the server knows,
/// Carol (3) one made over the box; both write from device 4, into chat 10
/// and chat 11. The person views Bob's chat.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const carol = 3;

  late ReadGround ground;
  late FailedReads failed;

  /// What went to the server: each request names who should re-key.
  late List<int> asked;

  /// The socket; null until it is handed over.
  void Function(String event, dynamic data)? socket;

  MessageModel frame(int id, {int from = bob}) => MessageModel(
    id: id,
    content: '',
    senderId: from,
    senderUsername: from == bob ? 'bob' : 'carol',
    conversationId: from == bob ? 10 : 11,
    createdAt: DateTime.utc(2026, 5, 4, 10),
    encryptedContent: '3:AQID',
    originDeviceId: 4,
  );

  final duplicate = Exception('DuplicateMessageException: counter 3');
  final badMac = Exception('InvalidMessageException: Bad Mac!');
  final noSession = Exception('NoSessionException: no session for 2.4');
  final other = Exception('the store is closed');

  setUp(() {
    asked = [];
    socket = (event, data) {
      expect(event, 'requestSessionRebuild');
      asked.add((data as Map)['recipientId'] as int);
    };
    ground = ReadGround()
      ..viewing = 10
      ..lists.boxOnly.add(carol);
    failed = FailedReads(
      signal: ground.signal,
      lists: ground.lists,
      box: ground.box,
      arrived: ground.arrived,
      emit: (event, data) => socket?.call(event, data),
    );
  });

  test('an error is named by its text, a second copy before a wrong key, a '
      'wrong key before a missing session', () {
    expect(failed.classify(duplicate), DecryptionFailureKind.duplicate);
    expect(failed.classify(badMac), DecryptionFailureKind.badMac);
    expect(failed.classify(noSession), DecryptionFailureKind.noSession);
    expect(failed.classify(other), DecryptionFailureKind.unknown);
    expect(
      failed.classify(Exception('Bad Mac after DuplicateMessageException')),
      DecryptionFailureKind.duplicate,
    );
    expect(
      failed.classify(Exception('NoSessionException, then Bad Mac')),
      DecryptionFailureKind.badMac,
    );
  });

  test('a second copy of a frame already read is finished: nothing is shown '
      'and nobody is asked', () {
    expect(failed.ofFriend(frame(1), duplicate), isTrue);

    expect(ground.steps, isEmpty);
    expect(asked, isEmpty);
  });

  test('a frame under a key we do not hold is finished and shown as failed, '
      'and the friend is asked to re-key once, however many follow', () {
    expect(failed.ofFriend(frame(1), badMac), isTrue);
    expect(failed.ofFriend(frame(2), badMac), isTrue);

    expect(asked, [bob]);
    expect(ground.timeline.rows.map((row) => row.content), [
      kDecryptionFailedLabel,
      kDecryptionFailedLabel,
    ]);
  });

  test('a frame with no session yet is offered again and the friend is '
      'asked to re-key; nothing is shown', () {
    expect(failed.ofFriend(frame(1), noSession), isFalse);

    expect(asked, [bob]);
    expect(ground.timeline.rows, isEmpty);
  });

  test('a frame that failed for a reason nobody knows is offered again and '
      'nobody is asked', () {
    expect(failed.ofFriend(frame(1), other), isFalse);

    expect(asked, isEmpty);
    expect(ground.timeline.rows, isEmpty);
  });

  test('once a frame of that friend could be read, the next failure asks '
      'them again; another friend\'s read does not count', () {
    failed.ofFriend(frame(1), badMac);
    failed
      ..readWorked(carol)
      ..ofFriend(frame(2), badMac);
    expect(asked, [bob]);

    failed
      ..readWorked(bob)
      ..ofFriend(frame(3), badMac);

    expect(asked, [bob, bob]);
  });

  test('after our own keys were made anew, what was sealed to the old ones '
      'is finished and shown as failed, and each friend is told once', () {
    ground.signal.hadIdentityReset = true;

    expect(failed.ofFriend(frame(1), noSession), isTrue);
    expect(failed.ofFriend(frame(2), other), isTrue);

    expect(asked, [bob]);
    expect(ground.timeline.rows, hasLength(2));
    // A read that worked does not make us tell them again.
    failed
      ..readWorked(bob)
      ..ofFriend(frame(3), noSession);
    expect(asked, [bob]);
  });

  test('a friend made over the box is never named to the server: this '
      'device re-keys that device itself, for a wrong key and for a missing '
      'session', () {
    failed
      ..ofFriend(frame(1, from: carol), badMac)
      ..ofFriend(frame(2, from: carol), noSession);

    expect(asked, isEmpty);
    expect(
      ground.steps.where((step) => step.startsWith('we re-key')),
      ['we re-key $carol:4', 'we re-key $carol:4'],
    );
  });

  test('a friend made over the box is not named to the server after our own '
      'keys were made anew either, and no device is re-keyed for it', () {
    ground.signal.hadIdentityReset = true;

    expect(failed.ofFriend(frame(1, from: carol), noSession), isTrue);

    expect(asked, isEmpty);
    expect(ground.steps.where((step) => step.startsWith('we re-key')), isEmpty);
  });

  test('a friend the server knows is never re-keyed from here: only asked', () {
    failed.ofFriend(frame(1), badMac);

    expect(ground.steps.where((step) => step.startsWith('we re-key')), isEmpty);
  });

  test('a reset forgets who was asked and who was told', () {
    failed.ofFriend(frame(1), badMac);
    failed.reset();
    failed.ofFriend(frame(2), badMac);
    expect(asked, [bob, bob]);

    ground.signal.hadIdentityReset = true;
    failed.ofFriend(frame(3), noSession);
    failed.reset();
    failed.ofFriend(frame(4), noSession);

    expect(asked, [bob, bob, bob, bob]);
  });

  test('the request goes through the socket as it is when the frame fails, '
      'also when the socket came after this was built; who was asked while '
      'there was none is not asked again', () {
    socket = null;
    failed.ofFriend(frame(1), badMac);
    expect(asked, isEmpty);

    socket = (event, data) => asked.add((data as Map)['recipientId'] as int);
    failed.ofFriend(frame(2), badMac);
    expect(asked, isEmpty);

    failed
      ..readWorked(bob)
      ..ofFriend(frame(3), badMac);
    expect(asked, [bob]);
  });

  test('a frame of our own device that failed is judged by the same rules '
      'and nobody is asked, nothing is shown, no device is re-keyed here', () {
    final wrongKey = failed.ofSibling(frame(1, from: 5), badMac);
    final missing = failed.ofSibling(frame(2, from: 5), noSession);

    expect(wrongKey.rule, DecryptionFailureRule.badMac);
    expect(wrongKey.retryAction, DecryptionRetryAction.none);
    expect(missing.rule, DecryptionFailureRule.noSession);
    expect(missing.retryAction, isNot(DecryptionRetryAction.none));
    expect(asked, isEmpty);
    expect(ground.steps, isEmpty);
  });
}
