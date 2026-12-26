import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/services/messaging/open_chat_timeline.dart';
import 'package:fireplace/services/messaging/timeline.dart';
import 'package:flutter_test/flutter_test.dart';

/// The timeline's rules (PR 2.1-1 of the messaging refactor): what each reset
/// forgets, which writes hand out a NEW list, and that a cache is a copy.
/// Each test is red under a recorded mutant (`scripts/messaging-mutants.mjs`,
/// ids T01-T16 and the reset faults R05, R06, R07, R09, R13, R14).
void main() {
  const chat = 10;
  const other = 11;
  const me = 1;
  const bob = 2;
  final t0 = DateTime.utc(2026, 12, 16, 12);

  late Timeline t;

  setUp(() {
    t = OpenChatTimeline();
  });

  MessageModel row(
    int id, {
    int conversationId = chat,
    int senderId = bob,
    int second = 0,
    String? tempId,
    DateTime? expiresAt,
    String content = '',
  }) => MessageModel(
    id: id,
    content: content.isEmpty ? 'm$id' : content,
    senderId: senderId,
    senderUsername: 'u$senderId',
    conversationId: conversationId,
    createdAt: t0.add(Duration(seconds: second)),
    tempId: tempId,
    expiresAt: expiresAt,
  );

  List<int> ids(Iterable<MessageModel> rows) => [for (final m in rows) m.id];

  /// Chat [chat] open with rows 1 and 2, its cache warm, row 3 deleted here,
  /// row 4 unsaved.
  void filled() {
    t
      ..openChat(chat, [row(1), row(2, second: 1)], t0)
      ..cacheChat(chat, t0)
      ..markDeleted(3)
      ..holdUnsaved(row(4));
  }

  group('a reset forgets what its scope names, and nothing else', () {
    test('freshConnect: the rows (a new list), deleted ids and unsaved rows; '
        'the cache and the open chat stay', () {
      filled();
      final before = t.rows;

      t.reset(TimelineReset.freshConnect);

      expect(t.rows, isEmpty);
      expect(identical(t.rows, before), isFalse);
      expect(t.isDeleted(3), isFalse);
      expect(t.unsaved(4), isNull);
      expect(ids(t.cached(chat)), [1, 2]);
      expect(t.openConversationId, chat);
    });

    test('signOut: the rows (a new list), the cache, deleted ids and unsaved '
        'rows; the open chat id stays', () {
      filled();
      final before = t.rows;

      t.reset(TimelineReset.signOut);

      expect(t.rows, isEmpty);
      expect(identical(t.rows, before), isFalse);
      expect(t.hasCache(chat), isFalse);
      expect(t.isDeleted(3), isFalse);
      expect(t.unsaved(4), isNull);
      expect(t.openConversationId, chat);
    });

    test('chatClosed: the rows and the open chat; the cache, deleted ids and '
        'unsaved rows stay', () {
      filled();

      t.reset(TimelineReset.chatClosed);

      expect(t.rows, isEmpty);
      expect(t.openConversationId, -1);
      expect(ids(t.cached(chat)), [1, 2]);
      expect(t.isDeleted(3), isTrue);
      expect(t.unsaved(4)?.id, 4);
    });

    test('historyWiped: the rows and the cache; deleted ids, unsaved rows and '
        'the open chat stay', () {
      filled();

      t.reset(TimelineReset.historyWiped);

      expect(t.rows, isEmpty);
      expect(t.hasCache(chat), isFalse);
      expect(t.isDeleted(3), isTrue);
      expect(t.unsaved(4)?.id, 4);
      expect(t.openConversationId, chat);
    });
  });

  group('the open rows', () {
    test('opening a chat keeps its rows alone, without the deleted or expired, '
        'by time then id, in a new list', () {
      t.markDeleted(3);
      final before = t.rows;

      t.openChat(chat, [
        row(5, second: 2),
        row(2, second: 1),
        row(1, second: 1),
        row(3),
        row(6, conversationId: other),
        row(7, expiresAt: t0.subtract(const Duration(seconds: 1))),
      ], t0);

      expect(ids(t.rows), [1, 2, 5]);
      expect(identical(t.rows, before), isFalse);
      expect(t.openConversationId, chat);
    });

    test('a merge hands out a NEW list, sorted, so a list view holding the old '
        'one is not changed under it', () {
      t.openChat(chat, [row(1), row(3, second: 2)], t0);
      final before = t.rows;

      t.merge([row(2, second: 1)]);

      expect(ids(t.rows), [1, 2, 3]);
      expect(identical(t.rows, before), isFalse);
      expect(ids(before), [1, 3]);
    });

    test('a first-match write changes the first row it names, never a second',
        () {
      t
        ..openChat(chat, [], t0)
        ..addRow(row(-1, senderId: me, tempId: 'temp_a', content: 'x'))
        ..addRow(row(-2, senderId: me, tempId: 'temp_a', content: 'y'));

      final found = t.replaceFirst(
        (m) => m.tempId == 'temp_a',
        (m) => row(m.id, senderId: me, tempId: 'temp_a', content: 'z'),
      );

      expect(found, isTrue);
      expect([for (final m in t.rows) m.content], ['z', 'y']);
    });

    test('our own sent message replaces the optimistic row of its tempId; '
        'a message of another chat joins no row', () {
      t
        ..openChat(chat, [], t0)
        ..addRow(row(-1, senderId: me, tempId: 'temp_a'))
        ..putRow(
          row(9, senderId: me, tempId: 'temp_a'),
          viewing: chat,
          ownUserId: me,
        )
        ..putRow(row(8, conversationId: other), viewing: chat, ownUserId: me);

      expect(ids(t.rows), [9]);
    });

    test('a promoted send takes the red row of its tempId in the open rows and '
        'in the warm cache', () {
      t
        ..openChat(chat, [], t0)
        ..addRow(row(-1, senderId: me, tempId: 'temp_a'))
        ..cacheChat(chat, t0)
        ..promote('temp_a', row(9, senderId: me, tempId: 'temp_a'));

      expect(ids(t.rows), [9]);
      expect(ids(t.cached(chat)), [9]);
    });

    test('one whose record was read already, while its unsent row still stood '
        'there, stands once', () {
      t
        ..openChat(chat, [row(9, senderId: me)], t0)
        ..addRow(row(-1, senderId: me, tempId: 'temp_a'))
        ..cacheChat(chat, t0)
        ..promote('temp_a', row(9, senderId: me, tempId: 'temp_a'));

      expect(ids(t.rows), [9]);
      expect(ids(t.cached(chat)), [9]);
    });
  });

  group('one order on the screen (#479)', () {
    MessageModel ours(
      String name, {
      int second = 0,
      int? id,
      MessageDeliveryStatus status = MessageDeliveryStatus.sending,
      bool waiting = false,
      int? stands,
    }) => row(
      id ?? -name.codeUnitAt(0),
      senderId: me,
      tempId: 'temp_1_${name.codeUnitAt(0)}_1',
      content: name,
      second: second,
    ).copyWith(
      deliveryStatus: status,
      waitingToSend: waiting,
      standsAt: stands == null ? null : t0.add(Duration(seconds: stands)),
    );

    void show(MessageModel m) => t.putRow(m, viewing: chat, ownUserId: me);
    List<String> shown() => [for (final m in t.rows) m.content];

    /// The chat as its records show it when it is opened again.
    List<String> reopened() =>
        [for (final m in (OpenChatTimeline()..openChat(chat, t.rows, t0)).rows) m.content];

    for (final (order, steps) in [
      (['A', 'B', 'C'], ['A B C', 'A B C', 'A B C']),
      (['B', 'A', 'C'], ['B A C', 'B A C', 'B A C']),
      (['C', 'B', 'A'], ['C A B', 'C B A', 'C B A']),
    ]) {
      test('what went stands above what is on its way, in the order it went: '
          '${order.join(', ')}', () {
        t.openChat(chat, [ours('A'), ours('B', second: 1), ours('C', second: 2)], t0);
        for (final (i, name) in order.indexed) {
          show(ours(name, id: 100 + i, second: 20 + i, status: MessageDeliveryStatus.sent));
          expect(shown().join(' '), steps[i]);
        }
        expect(reopened(), shown());
      });
    }

    test('an answer from a slow clock stands below our last message and above '
        'what waits', () {
      t
        ..openChat(chat, [row(1, senderId: me, content: 'ours', second: 200)], t0)
        ..addRow(ours('W', second: 210, waiting: true));
      show(row(2, content: 'answer', second: 20));
      expect(shown(), ['ours', 'answer', 'W']);
    });

    test('one that turns red stays below what came while it waited, also when '
        'the chat is opened again', () {
      t
        ..openChat(chat, [], t0)
        ..addRow(ours('W', waiting: true));
      for (var i = 1; i <= 5; i++) {
        show(row(i, content: '$i', second: i * 60));
      }
      t.changeUnsent(
        ours('W').tempId!,
        (m) => m.copyWith(
          deliveryStatus: MessageDeliveryStatus.failed,
          waitingToSend: false,
          standsAt: t0.add(const Duration(seconds: 400)),
        ),
      );
      expect(shown(), ['1', '2', '3', '4', '5', 'W']);
      show(row(6, content: '6', second: 460));
      expect(shown().last, '6');
      expect(reopened(), shown());
    });

    test('a confirmed one goes where its time belongs', () {
      t
        ..openChat(chat, [
          row(1, content: '1'),
          row(2, content: '2', second: 60),
          ours('W', second: 30, status: MessageDeliveryStatus.failed, stands: 90),
        ], t0)
        ..cacheChat(chat, t0);
      expect(shown(), ['1', '2', 'W']);
      final went = ours('W', id: 9, second: 40, status: MessageDeliveryStatus.delivered);
      t.promote(went.tempId!, went);
      expect(shown(), ['1', 'W', '2']);
      expect([for (final m in t.cached(chat)) m.content], ['1', 'W', '2']);
    });

    MessageModel ends(MessageModel m) => m.copyWith(
      ranOut: true,
      standsAt: t0.add(const Duration(seconds: 60)),
    );

    test('one whose time ran out unsent stands where that was, above what comes '
        'later; a resume keeps it, leaving the chat does not', () {
      const waits = MessageDeliveryStatus.failed;
      t.openChat(chat, [ours('A', status: waits, waiting: true)], t0);
      t.changeUnsent('temp_1_65_1', ends);
      show(ours('B', id: 9, second: 70, status: MessageDeliveryStatus.sent));
      expect(shown(), ['A', 'B']);

      t
        ..cacheChat(chat, t0)
        ..showCached(chat, t0);
      expect(shown(), ['A', 'B'], reason: 'the app came back to it');
      t
        ..reset(TimelineReset.chatClosed)
        ..showCached(chat, t0);
      expect(shown(), ['B']);
    });

    test('a red one whose own time is over stays on screen, also after a resume; '
        'it is not there when its chat is opened, nor kept for that', () {
      t.openChat(chat, [
        ours('A', status: MessageDeliveryStatus.failed)
            .copyWith(disappearAfterSeconds: 30),
        ours('B', id: 9, second: 1, status: MessageDeliveryStatus.sent),
      ], t0);
      final later = t0.add(const Duration(seconds: 31));
      t
        ..cacheChat(chat, later)
        ..expire(later)
        ..showCached(chat, later);
      expect(shown(), ['A', 'B']);

      t
        ..reset(TimelineReset.chatClosed)
        ..showCached(chat, t0);
      expect(shown(), ['A', 'B'], reason: 'its time is not over');
      t.showCached(chat, later);
      expect(shown(), ['B']);
      expect(t.cached(chat), hasLength(2));
      t.expire(later);
      expect(t.cached(chat), hasLength(1));
    });

    for (final (name, leave) in [
      ('left', () => t.reset(TimelineReset.chatClosed)),
      ('changed for another one', () => t.openChat(chat + 1, const [], t0)),
    ]) {
      test('one whose time ran out after its chat was $name is not there when '
          'that is opened', () {
        t
          ..openChat(chat, [
            ours('A', status: MessageDeliveryStatus.failed, waiting: true),
            ours('B', id: 9, second: 1, status: MessageDeliveryStatus.sent),
          ], t0)
          ..cacheChat(chat, t0);
        leave();
        t
          ..changeUnsent('temp_1_65_1', ends)
          ..showCached(chat, t0);
        expect(shown(), ['B']);
      });
    }

    for (final order in ['BA', 'AB']) {
      test('two red ones confirmed, ${order[0]} first: neither moves by '
          'itself', () {
        t.openChat(chat, [
          for (final (name, stands) in [('A', 100), ('B', 110)])
            ours(name, status: MessageDeliveryStatus.failed, stands: stands),
        ], t0);
        for (final (i, name) in order.split('').indexed) {
          // The time of its first try.
          final tried = name == 'A' ? 10 : 20;
          final went = ours(
            name,
            id: 9 + i,
            second: tried,
            status: MessageDeliveryStatus.delivered,
          );
          t.promote(went.tempId!, went);
          expect(shown(), ['A', 'B'], reason: '$name is confirmed');
        }
      });
    }

    test('a red one confirmed stays above one of ours that went after it, '
        'whatever their times say', () {
      t.openChat(chat, [
        ours('A', status: MessageDeliveryStatus.failed, stands: 100),
      ], t0);
      show(ours('B', id: 9, second: 20, status: MessageDeliveryStatus.sent));
      expect(shown(), ['A', 'B']);
      final went = ours('A', id: 10, second: 50, status: MessageDeliveryStatus.delivered);
      t.promote(went.tempId!, went);
      expect(shown(), ['A', 'B']);
    });

    test('a change and the end of an unsent row reach the cache of a chat '
        'that was left', () {
      t
        ..openChat(chat, [ours('A'), ours('B', second: 1), ours('C', second: 2)], t0)
        ..cacheChat(chat, t0)
        ..reset(TimelineReset.chatClosed)
        ..putRow(
          ours('A', id: 9, second: 20, status: MessageDeliveryStatus.sent),
          viewing: null,
          ownUserId: me,
        );
      expect(
        t.changeUnsent(ours('B').tempId!, (m) => m.copyWith(waitingToSend: true)),
        isTrue,
      );
      expect(t.removeUnsent(ours('C').tempId!), isTrue);
      expect(t.removeUnsent(ours('A').tempId!), isFalse, reason: 'it went');
      expect(
        [for (final m in t.cached(chat)) (m.content, m.id > 0, m.waitingToSend)],
        [('A', true, false), ('B', false, true)],
      );
    });
  });

  group('the warm caches', () {
    test('a cache is a copy: a later row of the open chat is not in it', () {
      t
        ..openChat(chat, [row(1)], t0)
        ..cacheChat(chat, t0)
        ..addRow(row(2, second: 1));

      expect(ids(t.cached(chat)), [1]);
    });

    test('expiry drops what expired from the caches and the rows; a cache it '
        'empties goes; nothing expired changes nothing', () {
      final soon = t0.add(const Duration(seconds: 5));
      t
        ..openChat(other, [row(6, conversationId: other, expiresAt: soon)], t0)
        ..cacheChat(other, t0)
        ..openChat(chat, [row(1), row(2, second: 1, expiresAt: soon)], t0)
        ..cacheChat(chat, t0);

      expect(t.expire(t0), isFalse);
      expect(t.expire(soon.add(const Duration(seconds: 1))), isTrue);

      expect(ids(t.rows), [1]);
      expect(ids(t.cached(chat)), [1]);
      expect(t.hasCache(other), isFalse);
    });
  });

  group('a row held in several places', () {
    test('a changed row takes its place in the open rows, the warm cache and '
        'the unsaved rows', () {
      t
        ..openChat(chat, [row(1)], t0)
        ..cacheChat(chat, t0)
        ..holdUnsaved(row(1));
      final changed = row(1, content: 'changed');

      t.replaceEverywhere(changed);

      expect(t.rows.single.content, 'changed');
      expect(t.cached(chat).single.content, 'changed');
      expect(t.unsaved(1)?.content, 'changed');
    });

    test('a patch of a chat reaches its open rows, its cache and its unsaved '
        'rows, and answers the open rows it changed', () {
      t
        ..openChat(chat, [row(1), row(2, second: 1)], t0)
        ..cacheChat(chat, t0)
        ..holdUnsaved(row(5))
        ..holdUnsaved(row(6, conversationId: other));

      final shown = t.patchWhere(
        chat,
        (m) => m.id.isOdd,
        (m) => row(m.id, conversationId: m.conversationId, content: 'p'),
      );

      expect(shown.keys, [1]);
      expect([for (final m in t.rows) m.content], ['p', 'm2']);
      expect([for (final m in t.cached(chat)) m.content], ['p', 'm2']);
      expect(t.unsaved(5)?.content, 'p');
      expect(t.unsaved(6)?.content, 'm6');
    });

    test('a held row is looked for in the open rows first, then the unsaved '
        'rows, then the warm cache', () {
      t
        ..openChat(chat, [row(1, content: 'cached')], t0)
        ..cacheChat(chat, t0)
        ..openChat(chat, [row(1, content: 'open')], t0)
        ..holdUnsaved(row(1, content: 'unsaved'));

      expect(t.heldWhere(chat, (m) => m.id == 1)?.content, 'open');
      t.reset(TimelineReset.chatClosed);
      expect(t.heldWhere(chat, (m) => m.id == 1)?.content, 'unsaved');
      t.releaseUnsaved(1);
      expect(t.heldWhere(chat, (m) => m.id == 1)?.content, 'cached');
    });
  });
}
