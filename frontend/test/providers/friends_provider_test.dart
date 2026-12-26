import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/models/profile_photo.dart';
import 'package:fireplace/services/box/box_wire.dart';

import 'package:fake_async/fake_async.dart';
import 'package:fireplace/models/friend_request_model.dart';
import 'package:fireplace/models/invitation_state.dart';
import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/friends_provider.dart';
import 'package:fireplace/services/box/box_first_contact.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/contact_seed.dart';

void main() {
  group('FriendsProvider', () {
    test('onConnect(false) clears the search and the accepted toast', () {
      final provider = FriendsProvider();
      provider.onSearchUsersResult([
        {'id': 4, 'username': 'dave'},
      ]);
      expect(provider.searchResults, isNotEmpty);

      provider.onConnect(false);

      expect(provider.friends, isEmpty);
      expect(provider.friendRequests, isEmpty);
      expect(provider.pendingRequestsCount, 0);
      expect(provider.blockedUsers, isEmpty);
      expect(provider.searchResults, isNull);
      expect(provider.consumePendingFriendAccepted(), isNull);
    });

    // A2-CON-4: "no answer" is a marker INSTANCE. A real empty answer, even one
    // set through a canonical `const []`, is "no such account".
    test('a real empty answer is never read as "no answer"', () {
      final provider = FriendsProvider()
        ..setSearchResultsForTest(const <UserModel>[]);

      expect(provider.searchResults, isEmpty);
      expect(provider.searchUnanswered, isFalse);
    });

    test('with no contact store every list is empty', () {
      final provider = FriendsProvider()..setCurrentUserId(1);

      expect(provider.friends, isEmpty);
      expect(provider.blockedUsers, isEmpty);
      expect(provider.friendRequests, isEmpty);
      expect(provider.sentRequests, isEmpty);
      expect(provider.pendingRequestsCount, 0);
      expect(provider.isFriend(2), isFalse);
    });

    test('onBoxFriendshipEnded purges only the named peer', () {
      final provider = FriendsProvider()..setCurrentUserId(1);
      final purged = <int>[];
      provider.onRemoveConversationsForUser = purged.add;

      provider.onBoxFriendshipEnded(2);

      expect(purged, [2]);
    });

    test('onBoxFriendshipEnded ignores our OWN id — it would purge every chat',
        () {
      // `removeConversationsForUser` matches `userOne.id == id || userTwo.id == id`
      // and we are a participant in EVERY one of our conversations, so acting on
      // our own id destroys the decrypted plaintext of the whole local history —
      // irreversibly, because the ratchet consumed the message keys.
      final provider = FriendsProvider()..setCurrentUserId(1);
      final purged = <int>[];
      provider.onRemoveConversationsForUser = purged.add;

      provider.onBoxFriendshipEnded(1);

      expect(purged, isEmpty);
    });
  });

  group('FriendsProvider invitation round trips', () {
    test('a dropped accept ack releases the row and reports a failure', () {
      fakeAsync((async) {
        final provider = FriendsProvider()
          ..boxAcceptRequest = ((_) => Completer<FirstContactAccept>().future);
        provider.acceptFriendRequest(-8);

        expect(provider.invitationActionFor(-8), InvitationActionStatus.inFlight);

        // No answer ever arrives: nothing else in the app would ever clear
        // this, so the row stayed spinning forever.
        async.elapse(const Duration(seconds: 21));

        expect(provider.invitationActionFor(-8), isNull);
        final failure = provider.consumeInvitationFailure();
        expect(failure, isNotNull);
        expect(failure!.action, InvitationAction.accept);
        expect(failure.requestId, -8);
        provider.dispose();
      });
    });

    test('an answer inside the window cancels the timeout', () {
      fakeAsync((async) {
        final provider = FriendsProvider()
          ..boxDeclineRequest = ((_) async {});
        provider.rejectFriendRequest(-8);
        async.flushMicrotasks();

        async.elapse(const Duration(seconds: 21));

        expect(provider.invitationActionFor(-8), isNull);
        expect(provider.consumeInvitationFailure(), isNull);
        provider.dispose();
      });
    });
  });

  group('FriendsProvider box first contact', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    late ContactStore store;
    late List<(String, dynamic)> emitted;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final kv = await PrefsContentKv.open();
      store = ContactStore(
        open: () async => kv,
        selfProfile: () => UserModel(id: 1, username: 'me', tag: '0001'),
        lock: <T>(_, action) => action(),
        accepts: (_) => true,
      );
      await store.open(1);
      emitted = [];
    });

    FriendsProvider provider() => FriendsProvider()
      ..contactStore = store
      ..setCurrentUserId(1)
      ..setEmitCallback((event, data) => emitted.add((event, data)));

    Iterable<String> events() => emitted.map((e) => e.$1);

    ContactRecord record(
      int id,
      ContactState state, {
      bool box = true,
      int? requestId,
    }) => ContactRecord(
      userId: id,
      username: 'user$id',
      tag: id.toString().padLeft(4, '0'),
      state: state,
      legacy: ContactLegacy(requestId: requestId),
      // Relative to now: a box request is shown for 30 d (decision 54), so a
      // fixed date stops showing it once the calendar passes it.
      boxOrigin: box
          ? ContactBoxOrigin(
              at: DateTime.now()
                  .toUtc()
                  .subtract(const Duration(days: 1))
                  .add(Duration(minutes: id)),
            )
          : null,
    );

    Future<void> seed(List<ContactRecord> records) async {
      for (final r in records) {
        unawaited(store.update(r.userId, (_) => r));
      }
      await store.settled;
    }

    Map<String, dynamic> user(int id) => {
      'id': id,
      'username': 'user$id',
      'tag': id.toString().padLeft(4, '0'),
    };

    group('lists read the store', () {
      test('box records show as friends, requests (-userId) and blocked',
          () async {
        await seed([
          record(7, ContactState.friend),
          record(8, ContactState.pendingIn),
          record(9, ContactState.pendingOut),
          record(10, ContactState.blocked),
          // A pending record with no box origin is no box request.
          record(11, ContactState.pendingIn, box: false),
        ]);
        final friends = provider();

        expect(friends.friends.map((u) => u.id), [7]);
        expect(friends.isFriend(7), isTrue);
        expect(friends.friendRequests.map((r) => r.id), [-8]);
        expect(
          friends.friendRequests.single,
          isA<FriendRequestModel>()
              .having((r) => r.sender.id, 'sender', 8)
              .having((r) => r.receiver.id, 'receiver', 1),
        );
        expect(friends.sentRequests.single.id, -9);
        expect(friends.sentRequests.single.receiver.id, 9);
        expect(friends.blockedUsers.map((u) => u.id), [10]);
        expect(friends.pendingRequestsCount, 1);
      });

      test('a record gone from the store leaves the lists', () async {
        await seed([record(7, ContactState.friend)]);
        final friends = provider();
        expect(friends.isFriend(7), isTrue);

        await store.remove(7);

        expect(friends.friends, isEmpty);
        expect(friends.isFriend(7), isFalse);
      });

      // A2-CON-5: the `+` badge and the Contacts counter read this count,
      // and the door they lead to (Invitations) lists `friendRequests`.
      test('a request past its 30 days is not counted as pending', () async {
        final fresh = record(8, ContactState.pendingIn);
        await seed([
          fresh,
          record(9, ContactState.pendingIn).copyWith(
            boxOrigin: ContactBoxOrigin(
              at: DateTime.now().toUtc().subtract(
                BoxFirstContact.lifetime + const Duration(hours: 1),
              ),
            ),
          ),
        ]);
        final friends = provider();

        expect(friends.friendRequests.map((r) => r.id), [-8]);
        expect(friends.pendingRequestsCount, 1);
      });
    });

    group('box request actions', () {
      for (final (result, reason) in [
        (FirstContactAccept.accepted, null),
        (FirstContactAccept.unverified, 'unverified'),
        (FirstContactAccept.failed, 'accept_failed'),
      ]) {
        test('accepting -userId answers ${result.name} with no server event',
            () async {
          final answer = Completer<FirstContactAccept>();
          final asked = <int>[];
          final friends = provider()
            ..boxAcceptRequest = (userId) {
              asked.add(userId);
              return answer.future;
            }
            ..acceptFriendRequest(-8);

          expect(friends.invitationActionFor(-8), InvitationActionStatus.inFlight);
          answer.complete(result);
          await pumpEventQueue();

          expect(asked, [8]);
          expect(events(), isEmpty);
          expect(friends.invitationActionFor(-8), isNull);
          expect(
            friends.consumeInvitationFailure(),
            reason == null
                ? isNull
                : isA<InvitationFailure>()
                      .having((f) => f.action, 'action', InvitationAction.accept)
                      .having((f) => f.requestId, 'requestId', -8)
                      .having((f) => f.reason, 'reason', reason),
          );
        });
      }

      test('an unwired box accept fails without a server event', () async {
        final friends = provider()..acceptFriendRequest(-8);
        await pumpEventQueue();

        expect(events(), isEmpty);
        expect(friends.invitationActionFor(-8), isNull);
        expect(friends.consumeInvitationFailure()?.reason, 'accept_failed');
      });

      test('declining -userId goes to the box, never the server', () async {
        final asked = <int>[];
        final friends = provider()
          ..boxDeclineRequest = ((userId) async => asked.add(userId))
          ..rejectFriendRequest(-8);
        await pumpEventQueue();

        expect(asked, [8]);
        expect(events(), isEmpty);
        expect(friends.invitationActionFor(-8), isNull);
        expect(friends.consumeInvitationFailure(), isNull);
      });
    });

    group('sendFriendRequest', () {
      final bob = {...user(2), 'devices': const ['d1']};

      FriendsProvider searched(FirstContactSend result, List<Object> seen) =>
          provider()
            ..boxSendRequest = (entry) async {
              seen.add(entry);
              return result;
            }
            ..searchUsers('user2#0002')
            ..onSearchUsersResult([bob]);

      Iterable<(String, dynamic)> sends() =>
          emitted.where((e) => e.$1 == 'sendFriendRequest');

      test('sent over the box: the raw entry goes, no server event', () async {
        final seen = <Object>[];
        final friends = searched(FirstContactSend.sent, seen)
          ..sendFriendRequest(2);
        expect(friends.sendActionFor(2), InvitationActionStatus.inFlight);
        await pumpEventQueue();

        expect(seen, [containsPair('devices', ['d1'])]);
        expect(sends(), isEmpty);
        expect(friends.sendActionFor(2), isNull);
        expect(friends.consumeInvitationFailure(), isNull);
      });

      test('a send with no box wired fails and emits nothing', () async {
        final friends = provider()
          ..searchUsers('user2#0002')
          ..onSearchUsersResult([bob])
          ..sendFriendRequest(2);
        await pumpEventQueue();

        expect(sends(), isEmpty);
        expect(friends.sendActionFor(2), isNull);
        expect(friends.consumeInvitationFailure()?.reason, 'send_failed');
      });

      test('failed releases the row and reports send_failed', () async {
        final friends = searched(FirstContactSend.failed, [])
          ..sendFriendRequest(2);
        await pumpEventQueue();

        expect(sends(), isEmpty);
        expect(friends.sendActionFor(2), isNull);
        expect(
          friends.consumeInvitationFailure(),
          isA<InvitationFailure>()
              .having((f) => f.action, 'action', InvitationAction.send)
              .having((f) => f.recipientId, 'recipientId', 2)
              .having((f) => f.reason, 'reason', 'send_failed'),
        );
      });

      test('a user with no search entry fails without asking the box', () async {
        final seen = <Object>[];
        final friends = searched(FirstContactSend.sent, seen)
          ..sendFriendRequest(5);
        await pumpEventQueue();

        expect(seen, isEmpty);
        expect(sends(), isEmpty);
        expect(friends.consumeInvitationFailure()?.reason, 'send_failed');
      });

      test('what was searched while it ran stays, also "nobody of that name"',
          () async {
        for (final (other, left) in [
          ([user(3)], [3]),
          (<Map<String, dynamic>>[], <int>[]),
        ]) {
          final answer = Completer<FirstContactSend>();
          final friends = searched(FirstContactSend.sent, [])
            ..boxSendRequest = ((_) => answer.future)
            ..sendFriendRequest(2)
            ..searchUsers('user3#0003')
            ..onSearchUsersResult(other);
          answer.complete(FirstContactSend.sent);
          await pumpEventQueue();

          expect(friends.searchResults?.map((u) => u.id), left);
        }
      });

      test('a search for somebody else still running when it was sent goes on',
          () async {
        final answer = Completer<FirstContactSend>();
        final friends = searched(FirstContactSend.sent, [])
          ..boxSendRequest = ((_) => answer.future)
          ..sendFriendRequest(2)
          ..searchUsers('user3#0003')
          // The late answer of a second try that had timed out.
          ..onSearchUsersResult([bob]);
        answer.complete(FirstContactSend.sent);
        await pumpEventQueue();
        expect(friends.searchResults, isNull);

        friends.onSearchUsersResult([user(3)]);
        expect(friends.searchResults?.single.id, 3);
      });

      test('a name searched, given up and searched again takes the first '
          'answer that comes', () {
        final friends = provider()
          ..searchUsers('user2#0002')
          ..forgetSearch()
          ..searchUsers('user2#0002')
          ..onSearchUsersResult([bob]);

        expect(friends.searchResults?.single.id, 2);
      });

      test('the same person searched again while it ran is gone when it was '
          'sent', () async {
        final answer = Completer<FirstContactSend>();
        final friends = searched(FirstContactSend.sent, [])
          ..boxSendRequest = ((_) => answer.future)
          ..sendFriendRequest(2)
          ..onConnect(true)
          ..setCurrentUserId(1)
          ..searchUsers('user2#0002')
          ..onSearchUsersResult([bob]);
        expect(friends.searchResults?.single.id, 2);
        answer.complete(FirstContactSend.sent);
        await pumpEventQueue();

        expect(friends.searchResults, isNull);
      });

      test("one that ends after a change of account leaves the new account's "
          'search alone', () async {
        final answer = Completer<FirstContactSend>();
        final friends = searched(FirstContactSend.sent, [])
          ..boxSendRequest = ((_) => answer.future)
          ..sendFriendRequest(2)
          ..clearAll()
          ..setCurrentUserId(7)
          ..searchUsers('user2#0002')
          ..onSearchUsersResult([bob]);
        answer.complete(FirstContactSend.sent);
        await pumpEventQueue();

        expect(friends.searchResults?.single.id, 2);
      });

      test('a sign-out while the second try asks for the person sends nothing',
          () async {
        final seen = <Object>[];
        final friends = searched(FirstContactSend.failed, seen)
          ..sendFriendRequest(2);
        await pumpEventQueue();
        friends
          ..sendFriendRequest(2)
          ..clearAll()
          ..setCurrentUserId(7)
          ..onSearchUsersResult([bob]);
        await pumpEventQueue();

        expect(seen, hasLength(1));
      });
    });

    group('lookupHandle', () {
      Map<String, dynamic> hit(int id) => user(id);

      test('gets its answer; the UI search state is untouched', () async {
        final friends = provider();
        var notified = 0;
        friends.addListener(() => notified++);

        final lookup = friends.lookupHandle('User2#0002');
        friends.onSearchUsersResult([hit(2)]);

        expect(await lookup, [hit(2)]);
        final (event, payload) = emitted.single;
        expect(event, 'searchUsers');
        expect(payload, {'handle': 'User2#0002'});
        expect(friends.searchResults, isNull);
        expect(notified, 0);
      });

      test('an answer matching a later search means earlier ones were lost',
          () async {
        final friends = provider();
        final lost = friends.lookupHandle('user3#0003');
        final found = friends.lookupHandle('user2#0002');

        friends.onSearchUsersResult([hit(2)]);

        expect(await lost, isNull);
        expect(await found, [hit(2)]);
      });

      test('an empty answer goes to the oldest search', () async {
        final friends = provider();
        final lookup = friends.lookupHandle('user3#0003');
        friends
          ..searchUsers('user4#0004')
          ..onSearchUsersResult([]);

        expect(await lookup, isEmpty);
        expect(friends.searchResults, isNull);

        friends.onSearchUsersResult([hit(4)]);
        expect(friends.searchResults?.single.id, 4);
      });

      test('a UI search answered between lookups shows only its own', () async {
        final friends = provider()..searchUsers('user4#0004');
        final lookup = friends.lookupHandle('user2#0002');

        friends.onSearchUsersResult([hit(4)]);
        expect(friends.searchResults?.single.id, 4);

        friends.onSearchUsersResult([hit(2)]);
        expect(await lookup, [hit(2)]);
        expect(friends.searchResults?.single.id, 4);
      });

      test('a timed-out lookup leaves the queue', () {
        fakeAsync((async) {
          final friends = FriendsProvider()
            ..setEmitCallback((event, data) => emitted.add((event, data)));
          List<Object?>? answer = const [];
          unawaited(
            friends
                .lookupHandle('user3#0003', timeout: const Duration(seconds: 1))
                .then((value) => answer = value),
          );
          friends.searchUsers('user4#0004');

          async.elapse(const Duration(seconds: 1));
          expect(answer, isNull);

          // The empty answer is the UI search's now: "not found".
          friends.onSearchUsersResult([]);
          expect(friends.searchResults, isEmpty);
        });
      });

      test('a new socket completes a pending lookup with null', () async {
        final friends = provider();
        final lookup = friends.lookupHandle('user2#0002');

        friends.onConnect(true);

        expect(await lookup, isNull);
      });
    });

    group('box friendship', () {
      test('made outgoing: local chat outcome and the accepted toast', () async {
        await seed([record(7, ContactState.friend)]);
        final friends = provider()..onBoxFriendshipMade(7, outgoing: true);

        expect(
          friends.acceptedOutcomeForPeer(7),
          isA<InvitationOutcome>()
              .having(
                (o) => o.direction,
                'direction',
                InvitationDirection.outgoing,
              )
              .having(
                (o) => o.conversationId,
                'conversationId',
                localConversationIdFor(7),
              ),
        );
        expect(friends.consumePendingFriendAccepted()?.peerUserId, 7);
      });

      test('unfriending a box friend ends it on the box only', () async {
        await seed([record(7, ContactState.friend)]);
        final ended = <(int, bool)>[];
        final purged = <int>[];
        final friends = provider()
          ..boxEndFriendship = ((userId, {required block, name}) async =>
              ended.add((userId, block)))
          ..onRemoveConversationsForUser = purged.add;
        expect(await friends.unfriend(7), isTrue);

        expect(ended, [(7, false)]);
        expect(purged, [7]);
        expect(events(), isEmpty);
      });

      test(
        'an unfriend over the box our other devices could not be told of '
        'reports the failure and keeps the chat',
        () async {
          await seed([record(7, ContactState.friend)]);
          final purged = <int>[];
          final friends = provider()
            ..boxEndFriendship = ((userId, {required block, name}) async =>
                throw StateError('a sibling was not told'))
            ..onRemoveConversationsForUser = purged.add;

          expect(await friends.unfriend(7), isFalse);
          expect(await friends.blockUser(7), isFalse);
          expect(purged, isEmpty);
          expect(events(), isEmpty);
        },
      );

      group('a friend from before the box', () {
        const queue = ContactQueue(
          rid: 'r',
          sid: 's',
          nid: 'n',
          authPriv: 'a',
          sealPriv: 'sp',
          sealPub: 'p',
        );
        ContactRecord preBox({bool route = true}) {
          final r = record(7, ContactState.friend, box: false);
          return route ? r.copyWith(queues: const [queue]) : r;
        }

        for (final block in [false, true]) {
          test(
            '${block ? 'a block' : 'an unfriend'} of one with a box route ends '
            'on the box only',
            () async {
              await seed([preBox()]);
              final ended = <(int, bool)>[];
              final friends = provider()
                ..boxEndFriendship = ((userId, {required block, name}) async =>
                    ended.add((userId, block)));

              expect(
                block ? await friends.blockUser(7) : await friends.unfriend(7),
                isTrue,
              );

              expect(ended, [(7, block)]);
              expect(events(), isEmpty);
            },
          );
        }

        test('a block of one with no route is local: the record turns '
            'blocked, nothing is emitted', () async {
          await seed([preBox(route: false)]);
          var boxEnds = 0;
          final purged = <int>[];
          final friends = provider()
            ..boxEndFriendship = ((userId, {required block, name}) async => boxEnds++)
            ..onRemoveConversationsForUser = purged.add;

          expect(await friends.blockUser(7), isTrue);

          expect(boxEnds, 0);
          expect(events(), isEmpty);
          expect(purged, [7]);
          expect(
            store.byUserId(7),
            isA<ContactRecord>()
                .having((r) => r.state, 'state', ContactState.blocked)
                .having((r) => r.username, 'username', 'user7')
                .having((r) => r.queues, 'queues', isEmpty)
                .having((r) => r.boxOrigin, 'boxOrigin', isNull),
          );
          expect(friends.blockedUsers.map((u) => u.id), [7]);
          expect(friends.friends, isEmpty);
        });

        test('an unfriend of one with no route removes the record, nothing '
            'is emitted', () async {
          await seed([preBox(route: false)]);
          var boxEnds = 0;
          final purged = <int>[];
          final friends = provider()
            ..boxEndFriendship = ((userId, {required block, name}) async => boxEnds++)
            ..onRemoveConversationsForUser = purged.add;

          expect(await friends.unfriend(7), isTrue);

          expect(boxEnds, 0);
          expect(events(), isEmpty);
          expect(purged, [7]);
          expect(store.byUserId(7), isNull);
          expect(friends.friends, isEmpty);
        });

        test('a box end that failed leaves the record', () async {
          await seed([preBox()]);
          final friends = provider()
            ..boxEndFriendship = ((userId, {required block, name}) async =>
                throw StateError('a sibling was not told'));

          expect(await friends.unfriend(7), isFalse);
          expect(events(), isEmpty);
          expect(store.byUserId(7)?.state, ContactState.friend);
        });
      });

      // On a slow line a second tap comes while the first end still waits.
      group('two ends of one person at a time (#468):', () {
        const name = (username: 'user7', tag: '0007');
        late List<(bool, ContactName?)> begun;
        late List<Completer<void>> over;
        late FriendsProvider friends;

        setUp(() async {
          await seed([record(7, ContactState.friend)]);
          begun = [];
          over = [];
          friends = provider()
            ..boxEndFriendship = (userId, {required block, name}) {
              begun.add((block, name));
              over.add(Completer());
              return over.last.future;
            };
        });

        test('a block waits for the removal before it, and then blocks one who '
            'is no contact any more, by name', () async {
          final removal = friends.unfriend(7);
          final block = friends.blockUser(7, name: name);
          await pumpEventQueue();
          expect(begun.map((e) => e.$1), [false]);
          expect(friends.endingOf(7), ContactEnd.block);

          await store.remove(7);
          over[0].complete();
          expect(await removal, isTrue);
          await pumpEventQueue();
          expect(begun.last, (true, name));
          expect(friends.endingOf(7), ContactEnd.block);

          over[1].complete();
          expect(await block, isTrue);
          expect(friends.endingOf(7), isNull);
        });

        test('a removal after a block takes nothing back', () async {
          final block = friends.blockUser(7);
          final removal = friends.unfriend(7);
          expect(friends.endingOf(7), ContactEnd.block);
          await store.update(
            7,
            (r) => r!.copyWith(state: ContactState.blocked),
          );
          over.single.complete();

          expect(await block, isTrue);
          expect(await removal, isTrue);
          expect(begun, hasLength(1));
          expect(store.byUserId(7)?.state, ContactState.blocked);
          expect(friends.endingOf(7), isNull);
        });

        test('one that fails lets the next one have its turn', () async {
          final removal = friends.unfriend(7);
          final block = friends.blockUser(7);
          over[0].completeError(StateError('a sibling was not told'));
          expect(await removal, isFalse);
          await pumpEventQueue();
          over[1].complete();

          expect(await block, isTrue);
          expect(begun.map((e) => e.$1), [false, true]);
        });

        test('a block that waits while the contacts are closed did not happen, '
            'and says so', () async {
          final removal = friends.unfriend(7);
          final block = friends.blockUser(7, name: name);
          friends.contactStore = null;
          over.single.complete();
          await removal;

          expect(await block, isFalse);
          expect(begun, hasLength(1));
        });

        test('what waits when the account goes ends nothing of the next one, '
            'who has the same friend', () async {
          final removal = friends.unfriend(7);
          final block = friends.blockUser(7);
          friends.clearAll();
          await store.open(2);
          await seed([record(7, ContactState.friend)]);
          friends.setCurrentUserId(2);
          over.single.complete();
          await removal;
          await block;

          expect(begun, hasLength(1));
          expect(friends.endingOf(7), isNull);
        });
      });

      // Mutation: `_end` sends a block of a pending box request down the
      // local path, or an unfriend of one over the box.
      group('a request pending over the box', () {
        const queue = ContactQueue(
          rid: 'r',
          sid: 's',
          nid: 'n',
          authPriv: 'a',
          sealPriv: 'sp',
          sealPub: 'p',
        );

        for (final state in [ContactState.pendingIn, ContactState.pendingOut]) {
          test('a block of a ${state.name} box request ends over the box: the '
              'record and the queue it holds are not rewritten here', () async {
            await seed([record(8, state).copyWith(queues: const [queue])]);
            final ended = <(int, bool)>[];
            final friends = provider()
              ..boxEndFriendship = ((userId, {required block, name}) async =>
                  ended.add((userId, block)));

            expect(await friends.blockUser(8), isTrue);
            await store.settled;

            expect(ended, [(8, true)]);
            // The box end owns the record: the local fallback would turn it
            // `blocked` and drop the queue, whose auth key only it holds.
            final kept = store.byUserId(8);
            expect(kept?.state, state);
            expect(kept?.queues.map((q) => q.rid), ['r']);
            expect(kept?.boxOrigin, isNotNull);
            expect(events(), isEmpty);
          });

          test('an unfriend of a ${state.name} box request is local: the '
              'record goes, nothing ends over the box', () async {
            await seed([record(8, state).copyWith(queues: const [queue])]);
            final ended = <(int, bool)>[];
            final purged = <int>[];
            final friends = provider()
              ..boxEndFriendship = ((userId, {required block, name}) async =>
                  ended.add((userId, block)))
              ..onRemoveConversationsForUser = purged.add;

            expect(await friends.unfriend(8), isTrue);
            await store.settled;

            expect(ended, isEmpty);
            expect(store.byUserId(8), isNull);
            expect(purged, [8]);
            expect(events(), isEmpty);
          });
        }
      });

      test('unblocking a box-blocked contact deletes it locally', () async {
        await seed([record(10, ContactState.blocked)]);
        final friends = provider()..unblockUser(10);
        await store.settled;

        expect(store.byUserId(10), isNull);
        expect(friends.blockedUsers, isEmpty);
        expect(events(), isEmpty);
      });

      test(
        'unblocking a box-blocked contact that still holds an undeleted queue '
        'hides it and keeps the queue for the next expiry pass',
        () async {
          const queue = ContactQueue(
            rid: 'r',
            sid: 's',
            nid: 'n',
            authPriv: 'a',
            sealPriv: 'sp',
            sealPub: 'p',
          );
          await seed([
            record(10, ContactState.blocked).copyWith(queues: const [queue]),
          ]);
          final friends = provider()..unblockUser(10);
          await store.settled;
          await pumpEventQueue();

          final kept = store.byUserId(10);
          expect(kept?.state, ContactState.former);
          expect(kept?.queues.single.rid, 'r');
          expect(friends.blockedUsers, isEmpty);
          expect(events(), isEmpty);

          // The queue is gone and the record with it: an older copy of the
          // contacts does not block the person again.
          await store.reconcile(
            const [],
            (_, current) => current,
            sweep: (_) => null,
          );
          expect(store.lost(record(10, ContactState.blocked)), isFalse);
        },
      );
    });
  });

  // The peer of a request shows NO photo, whatever its record holds (decision
  // 53): the verified profile at accept is where the photo comes from. A
  // friend's own photo is shown as ever.
  group('FriendsProvider request photo', () {
    final photo = ProfilePhotoRef(
      rev: 5,
      mediaId: boxB64(Uint8List.fromList([for (var i = 0; i < 32; i++) i + 1])),
      key: base64.encode(List.filled(32, 7)),
      iv: base64.encode(List.filled(12, 9)),
    );

    ContactRecord withPhoto(ContactRecord r) => r.copyWith(avatar: photo);

    test('the peer of an incoming request has no photo, although its record '
        'holds one', () async {
      final store = await openContactStore([
        withPhoto(contactRecord(2, 'bob', ContactState.pendingIn, box: true)),
      ]);
      expect(store.byUserId(2)!.avatar, photo, reason: 'the record keeps it');

      final request = friendsOver(store).friendRequests.single;
      expect(request.sender.id, 2);
      expect(request.sender.avatar, isNull);
      expect(request.sender.username, 'bob', reason: 'only the photo is cut');
    });

    test('the peer of a sent request has no photo', () async {
      final store = await openContactStore([
        withPhoto(contactRecord(3, 'cara', ContactState.pendingOut, box: true)),
      ]);

      final request = friendsOver(store).sentRequests.single;
      expect(request.receiver.id, 3);
      expect(request.receiver.avatar, isNull);
    });

    test('a cleared reference on a request is no photo either', () async {
      final store = await openContactStore([
        contactRecord(2, 'bob', ContactState.pendingIn, box: true).copyWith(
          avatar: const ProfilePhotoRef.cleared(6),
        ),
      ]);
      expect(friendsOver(store).friendRequests.single.sender.avatar, isNull);
    });

    test('a friend of the same store keeps its photo', () async {
      final store = await openContactStore([
        withPhoto(contactRecord(2, 'bob', ContactState.pendingIn, box: true)),
        withPhoto(contactRecord(4, 'dan', ContactState.friend, box: true)),
        withPhoto(contactRecord(5, 'eve', ContactState.pendingOut, box: true)),
      ]);
      final friends = friendsOver(store);

      final friend = friends.friends.single;
      expect(friend.id, 4);
      expect(friend.avatar, photo);
      expect(friends.friendRequests.single.sender.avatar, isNull);
      expect(friends.sentRequests.single.receiver.avatar, isNull);
    });

    test('the photo shows once the request is accepted and the contact is a '
        'friend', () async {
      final store = await openContactStore([
        withPhoto(contactRecord(2, 'bob', ContactState.pendingIn, box: true)),
      ]);
      final friends = friendsOver(store);
      expect(friends.friendRequests.single.sender.avatar, isNull);

      await putContacts(store, [
        withPhoto(contactRecord(2, 'bob', ContactState.friend, box: true)),
      ]);
      expect(friends.friendRequests, isEmpty);
      expect(friends.friends.single.avatar, photo);
    });

    test('a blocked contact keeps the photo its record holds', () async {
      final store = await openContactStore([
        withPhoto(contactRecord(6, 'fay', ContactState.blocked, box: true)),
      ]);
      expect(friendsOver(store).blockedUsers.single.avatar, photo);
    });
  });
}
