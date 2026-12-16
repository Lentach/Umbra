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
