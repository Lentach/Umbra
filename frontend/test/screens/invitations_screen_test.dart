import 'dart:async';

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/friends_provider.dart';
import 'package:fireplace/screens/invitations_screen.dart';
import 'package:fireplace/services/box/box_first_contact.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../support/contact_seed.dart';
import '../support/l10n.dart';

Map<String, dynamic> _user(int id, String username) => {
  'id': id,
  'username': username,
  'tag': id.toString().padLeft(4, '0'),
};

/// A real contact store for account 1 holding [records]; the writes need real
/// async, so they run outside the test's fake clock.
Future<ContactStore> _store(
  WidgetTester tester,
  List<ContactRecord> records,
) async => (await tester.runAsync(() => openContactStore(records)))!;

Future<void> _put(
  WidgetTester tester,
  ContactStore store,
  List<ContactRecord> records,
) async {
  await tester.runAsync(() => putContacts(store, records));
}

ContactRecord _incoming(int id, String name) =>
    contactRecord(id, name, ContactState.pendingIn, box: true);

ContactRecord _sent(int id, String name) =>
    contactRecord(id, name, ContactState.pendingOut, box: true);

ContactRecord _friend(int id, String name) =>
    contactRecord(id, name, ContactState.friend, box: true);

Future<void> _pumpInvitations(
  WidgetTester tester,
  FriendsProvider friends, {
  ConversationsProvider? conversations,
  bool disableAnimations = false,
  Widget? home,
}) async {
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: friends),
        ChangeNotifierProvider.value(
          value: conversations ?? ConversationsProvider(),
        ),
        ChangeNotifierProvider.value(value: ConnectionProvider()),
      ],
      child: MaterialApp(
        theme: RpgTheme.themeDataLight,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: disableAnimations),
          child: home ?? const InvitationsScreen(),
        ),
      ),
    ),
  );
  await tester.pump();
}

void _expectExactlyOnePeerRow(WidgetTester tester, int peerUserId) {
  expect(find.byKey(ValueKey(peerUserId)), findsOneWidget);
}

void _expectRowInSection(
  WidgetTester tester,
  int peerUserId,
  String start,
  String end,
) {
  final row = find.byKey(ValueKey(peerUserId));
  expect(tester.getTopLeft(row).dy, greaterThan(tester.getTopLeft(find.text(start)).dy));
  expect(tester.getTopLeft(row).dy, lessThan(tester.getTopLeft(find.text(end)).dy));
}

class _InvitationRouteHost extends StatelessWidget {
  final ValueChanged<Object?> onPopped;

  const _InvitationRouteHost({required this.onPopped});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ElevatedButton(
          key: const Key('open-invitations'),
          onPressed: () async {
            final result = await Navigator.of(context).push<Object?>(
              MaterialPageRoute<Object?>(
                builder: (_) => const InvitationsScreen(),
              ),
            );
            onPopped(result);
          },
          child: const Text('open'),
        ),
      ),
    );
  }
}

void main() {
  testWidgets('one exact search result does not auto-send', (tester) async {
    final friends = FriendsProvider();
    final emitted = <String>[];
    friends.setEmitCallback((event, _) => emitted.add(event));

    await _pumpInvitations(tester, friends);
    await tester.enterText(
      find.byKey(const Key('invitation-handle-field')),
      'bob#0002',
    );
    await tester.tap(find.byKey(const Key('invitation-handle-submit')));
    expect(emitted, contains('searchUsers'));

    friends.onSearchUsersResult([_user(2, 'bob')]);
    await tester.pump();

    expect(find.byKey(const Key('invitation-send-2')), findsOneWidget);
    expect(emitted.where((event) => event == 'sendFriendRequest'), isEmpty);
  });

  testWidgets(
    'tapping Send invitation does not pop and the box send alone adds Sent without duplication',
    (tester) async {
      final store = await _store(tester, []);
      final answer = Completer<FirstContactSend>();
      final friends = friendsOver(store)
        ..boxSendRequest = ((_) => answer.future);
      Object? popped;
      await _pumpInvitations(
        tester,
        friends,
        home: _InvitationRouteHost(onPopped: (value) => popped = value),
      );
      await tester.tap(find.byKey(const Key('open-invitations')));
      await tester.pumpAndSettle();

      friends.onSearchUsersResult([_user(2, 'bob')]);
      await tester.pump();
      await tester.tap(find.byKey(const Key('invitation-send-2')));
      await tester.pump();
      expect(find.byKey(const Key('invitation-send-progress')), findsOneWidget);

      // The box wrote the pending record, then reported the send.
      await _put(tester, store, [_sent(2, 'bob')]);
      answer.complete(FirstContactSend.sent);
      await tester.pump();
      await tester.pump();
      expect(popped, isNull);
      _expectExactlyOnePeerRow(tester, 2);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey(2))).dy,
        greaterThan(tester.getTopLeft(find.text(l10n.invitationsSent)).dy),
      );

      friends.onContactsChanged();
      await tester.pump();
      _expectExactlyOnePeerRow(tester, 2);
    },
  );

  testWidgets('Accept shows in-row progress without success before acceptance',
      (tester) async {
    final store = await _store(tester, [_incoming(2, 'bob')]);
    final friends = friendsOver(store)
      ..boxAcceptRequest = ((_) => Completer<FirstContactAccept>().future);

    await _pumpInvitations(tester, friends);
    await tester.tap(find.text(l10n.accept));
    await tester.pump();

    _expectExactlyOnePeerRow(tester, 2);
    expect(find.byKey(const Key('invitation-action-progress')), findsOneWidget);
    expect(find.text(l10n.invitationAccepted), findsNothing);

    // The in-flight frame is the assertion. Drain the action so its ack-timeout
    // timer (FriendsProvider bounds every invitation round trip) does not
    // outlive the widget tree.
    friends.clearAll();
    await tester.pump();
  });

  testWidgets(
    'Decline keeps the row mounted and disabled until the box has declined',
    (tester) async {
      final store = await _store(tester, [_incoming(2, 'bob')]);
      final declined = Completer<void>();
      final friends = friendsOver(store)
        ..boxDeclineRequest = ((_) => declined.future);

      await _pumpInvitations(tester, friends);
      await tester.tap(find.text(l10n.invitationDecline));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      final row = find.byKey(const ValueKey(2));
      _expectExactlyOnePeerRow(tester, 2);
      expect(
        tester.widget<ElevatedButton>(
          find.descendant(of: row, matching: find.byType(ElevatedButton)),
        ).onPressed,
        isNull,
      );
      expect(
        tester.widget<TextButton>(
          find.descendant(of: row, matching: find.byType(TextButton)),
        ).onPressed,
        isNull,
      );
      expect(find.byKey(const Key('invitation-action-progress')), findsOneWidget);

      // The box drops the record, then reports the decline.
      await tester.runAsync(() => store.remove(2));
      declined.complete();
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey(2)), findsNothing);
    },
  );

  testWidgets('a friendship made stays put and renders ready actions',
      (tester) async {
    final store = await _store(tester, [_incoming(2, 'bob')]);
    final friends = friendsOver(store);

    await _pumpInvitations(tester, friends);
    await _put(tester, store, [_friend(2, 'bob')]);
    friends.onBoxFriendshipMade(2, outgoing: false);
    await tester.pump();

    _expectExactlyOnePeerRow(tester, 2);
    expect(find.text(l10n.invitationAccepted), findsOneWidget);
    expect(find.text(l10n.invitationChatReady), findsOneWidget);
    expect(find.text(l10n.invitationOpenChat), findsOneWidget);
    expect(find.text(l10n.invitationDone), findsOneWidget);
    expect(find.byType(InvitationsScreen), findsOneWidget);
  });

  testWidgets('accepter renders the accepted row under Waiting for you',
      (tester) async {
    final store = await _store(tester, [_incoming(2, 'bob')]);
    final friends = friendsOver(store);
    await _pumpInvitations(tester, friends);

    await _put(tester, store, [_friend(2, 'bob')]);
    friends.onBoxFriendshipMade(2, outgoing: false);
    await tester.pump();

    _expectRowInSection(
      tester,
      2,
      l10n.invitationsWaitingForYou,
      l10n.invitationsSent,
    );
  });

  testWidgets('sender renders the accepted friendship under Sent',
      (tester) async {
    final store = await _store(tester, [_sent(2, 'bob')]);
    final friends = friendsOver(store);
    await _pumpInvitations(tester, friends);

    await _put(tester, store, [_friend(2, 'bob')]);
    friends.onBoxFriendshipMade(2, outgoing: true);
    await tester.pump();

    _expectExactlyOnePeerRow(tester, 2);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey(2))).dy,
      greaterThan(tester.getTopLeft(find.text(l10n.invitationsSent)).dy),
    );
  });

  testWidgets(
    'exactly one accepted row in every frame for both sides',
    (tester) async {
      Future<void> exercise({required bool sender}) async {
        final store = await _store(tester, [
          sender ? _sent(2, 'bob') : _incoming(2, 'bob'),
        ]);
        final friends = friendsOver(store);
        await _pumpInvitations(tester, friends);
        _expectExactlyOnePeerRow(tester, 2);

        await _put(tester, store, [_friend(2, 'bob')]);
        friends.onBoxFriendshipMade(2, outgoing: sender);
        await tester.pump();
        _expectExactlyOnePeerRow(tester, 2);

        friends.onContactsChanged();
        await tester.pump();
        _expectExactlyOnePeerRow(tester, 2);
      }

      await exercise(sender: false);
      await exercise(sender: true);
    },
  );

  testWidgets('only Open chat pops the peer id and Done only removes the row',
      (tester) async {
    final store = await _store(tester, [_friend(2, 'bob')]);
    final friends = friendsOver(store);
    Object? popped;
    await _pumpInvitations(
      tester,
      friends,
      home: _InvitationRouteHost(onPopped: (value) => popped = value),
    );
    await tester.tap(find.byKey(const Key('open-invitations')));
    await tester.pumpAndSettle();

    void deliverAccepted() => friends.onBoxFriendshipMade(2, outgoing: false);

    deliverAccepted();
    await tester.pump();
    await tester.tap(find.text(l10n.invitationDone));
    await tester.pump();
    expect(popped, isNull);
    expect(find.byKey(const ValueKey(2)), findsNothing);

    deliverAccepted();
    await tester.pump();
    await tester.tap(find.text(l10n.invitationOpenChat));
    await tester.pumpAndSettle();
    expect(popped, 2);
  });

  testWidgets('reduce motion makes invitation state transition instantaneous',
      (tester) async {
    final store = await _store(tester, [_incoming(2, 'bob')]);
    final friends = friendsOver(store);

    await _pumpInvitations(tester, friends, disableAnimations: true);
    final switcher = tester.widget<AnimatedSwitcher>(
      find.descendant(
        of: find.byKey(const ValueKey(2)),
        matching: find.byType(AnimatedSwitcher),
      ),
    );
    expect(switcher.duration, Duration.zero);
  });

  testWidgets('semantics distinguish incoming, outgoing, and accepted status',
      (tester) async {
    final store = await _store(tester, [
      _incoming(2, 'bob'),
      _sent(3, 'mara'),
      _friend(4, 'nina'),
    ]);
    final friends = friendsOver(store)..onBoxFriendshipMade(4, outgoing: false);

    final handle = tester.ensureSemantics();
    await _pumpInvitations(tester, friends);

    expect(
      tester
          .getSemantics(find.byKey(const ValueKey(2)))
          .label,
      contains(l10n.invitationSemanticIncoming('bob#0002')),
    );
    expect(
      tester
          .getSemantics(find.byKey(const ValueKey(3)))
          .label,
      contains(l10n.invitationSemanticOutgoing('mara#0003')),
    );
    expect(
      tester
          .getSemantics(find.byKey(const ValueKey(4)))
          .label,
      contains(l10n.invitationSemanticAcceptedReady('nina#0004')),
    );
    handle.dispose();
  });

  testWidgets('a failed decline resets the action and shows scoped copy',
      (tester) async {
    final store = await _store(tester, [_incoming(2, 'bob')]);
    final friends = friendsOver(store)
      ..boxDeclineRequest = ((_) async => throw StateError('no box'));
    await _pumpInvitations(tester, friends);

    await tester.tap(find.text(l10n.invitationDecline));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();

    _expectExactlyOnePeerRow(tester, 2);
    expect(find.text(l10n.invitationDeclineFailed), findsOneWidget);
    expect(
      tester.widget<ElevatedButton>(
        find.descendant(
          of: find.byKey(const ValueKey(2)),
          matching: find.byType(ElevatedButton),
        ),
      ).onPressed,
      isNotNull,
    );
    await tester.pump(const Duration(milliseconds: 2501));
  });

  testWidgets('two inbound requests render as a comb and only the tapped hex '
      'expands its card', (tester) async {
    final store = await _store(tester, [
      _incoming(2, 'bob'),
      _incoming(3, 'mara'),
    ]);
    final friends = friendsOver(store);
    await _pumpInvitations(tester, friends);

    // A box request has id `-userId`.
    expect(find.byKey(const Key('invitation-waiting-comb')), findsOneWidget);
    expect(find.byKey(const Key('invitation-comb--2')), findsOneWidget);
    expect(find.byKey(const Key('invitation-comb--3')), findsOneWidget);
    // With more than one request nothing auto-expands: no card, no Accept.
    expect(find.text(l10n.accept), findsNothing);

    await tester.tap(find.byKey(const Key('invitation-comb--2')));
    await tester.pump();
    expect(find.byKey(const ValueKey(2)), findsOneWidget);
    expect(find.byKey(const ValueKey(3)), findsNothing);
    expect(find.text(l10n.accept), findsOneWidget);

    // Picking the other hex swaps the card rather than stacking a second one.
    await tester.tap(find.byKey(const Key('invitation-comb--3')));
    await tester.pump();
    expect(find.byKey(const ValueKey(3)), findsOneWidget);
    expect(find.byKey(const ValueKey(2)), findsNothing);

    // Tapping the open hex again collapses it.
    await tester.tap(find.byKey(const Key('invitation-comb--3')));
    await tester.pump();
    expect(find.text(l10n.accept), findsNothing);
  });

  testWidgets('a lone inbound request auto-expands and its hex can collapse '
      'it', (tester) async {
    final store = await _store(tester, [_incoming(2, 'bob')]);
    final friends = friendsOver(store);
    await _pumpInvitations(tester, friends);

    // The common case pays zero extra taps: the only card is already open.
    expect(find.text(l10n.accept), findsOneWidget);

    await tester.tap(find.byKey(const Key('invitation-comb--2')));
    await tester.pump();
    expect(find.text(l10n.accept), findsNothing);
  });

  testWidgets(
    'search results offer add only to strangers: a friend, a requester and '
    'a blocked account get none',
    (tester) async {
      final store = await _store(tester, [
        _friend(2, 'bob'),
        _incoming(3, 'cat'),
        contactRecord(4, 'dan', ContactState.blocked),
      ]);
      final friends = friendsOver(store);
      await _pumpInvitations(tester, friends);
      friends.onSearchUsersResult([
        _user(2, 'bob'),
        _user(3, 'cat'),
        _user(4, 'dan'),
        _user(5, 'eve'),
      ]);
      await tester.pump();
      for (final id in [2, 3, 4]) {
        expect(
          find.byKey(Key('invitation-send-$id')),
          findsNothing,
          reason: 'known $id',
        );
      }
      expect(find.byKey(const Key('invitation-send-5')), findsOneWidget);
    },
  );

  testWidgets(
    'a raw answer naming only a known contact is not "User not found"',
    (tester) async {
      final store = await _store(tester, [_friend(2, 'bob')]);
      final friends = friendsOver(store);
      await _pumpInvitations(tester, friends);
      friends.onSearchUsersResult([_user(2, 'bob')]);
      await tester.pump();
      expect(find.text(l10n.userNotFound), findsNothing);
      expect(find.byKey(const Key('invitation-send-2')), findsNothing);
    },
  );

  // A2-CON-1: an accepted row outlived the friendship it announced.
  testWidgets(
    'after accept then unfriend, a search for that person offers them again',
    (tester) async {
      final store = await _store(tester, [_incoming(2, 'bob')]);
      final friends = friendsOver(store);
      await _pumpInvitations(tester, friends);
      await _put(tester, store, [_friend(2, 'bob')]);
      friends.onBoxFriendshipMade(2, outgoing: false);
      await tester.pump();
      _expectExactlyOnePeerRow(tester, 2);

      expect(await tester.runAsync(() => friends.unfriend(2)), isTrue);
      await tester.pump();
      expect(find.text(l10n.invitationAccepted), findsNothing);

      friends.onSearchUsersResult([_user(2, 'bob')]);
      await tester.pump();
      expect(find.byKey(const Key('invitation-send-2')), findsOneWidget);
    },
  );

  testWidgets(
    'a new request from someone who ended the friendship shows one row',
    (tester) async {
      final store = await _store(tester, [_incoming(2, 'bob')]);
      final friends = friendsOver(store);
      await _pumpInvitations(tester, friends);
      await _put(tester, store, [_friend(2, 'bob')]);
      friends.onBoxFriendshipMade(2, outgoing: false);
      await tester.pump();

      // Their goodbye: the messaging side removed the record, then told us.
      await tester.runAsync(() => store.remove(2));
      friends.onBoxFriendshipEnded(2);
      await tester.pump();

      await _put(tester, store, [_incoming(2, 'bob')]);
      friends.onContactsChanged();
      await tester.pump();

      _expectExactlyOnePeerRow(tester, 2);
      expect(find.text(l10n.invitationDecline), findsOneWidget);
      expect(find.text(l10n.invitationAccepted), findsNothing);
    },
  );

  // A2-CON-3: each search spends the target's one-time pre-keys.
  testWidgets('Enter while a search is running starts no second search',
      (tester) async {
    final friends = FriendsProvider();
    final searches = <Object?>[];
    friends.setEmitCallback((event, data) {
      if (event == 'searchUsers') searches.add(data);
    });
    await _pumpInvitations(tester, friends);

    final field = find.byKey(const Key('invitation-handle-field'));
    await tester.enterText(field, 'bob#0002');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(searches, hasLength(1));
    expect(
      find.byKey(const Key('invitation-search-progress')),
      findsOneWidget,
    );

    // Enter again, then retype another handle and press Enter mid-search.
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.enterText(field, 'cat#0003');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(searches, hasLength(1));

    // Once the answer lands the field searches again.
    friends.onSearchUsersResult([_user(2, 'bob')]);
    await tester.pump();
    await tester.enterText(field, 'cat#0003');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(searches, hasLength(2));
    // The second search's lookup timeout must not outlive the test.
    await tester.pump(const Duration(seconds: 11));
  });

  // A reconnect abandons the search's waiter and its timer: no answer and no
  // timeout will ever come, so the screen must not wait for one.
  testWidgets('a reconnect during a search ends the spinner and Enter '
      'searches again', (tester) async {
    final friends = FriendsProvider();
    final searches = <Object?>[];
    friends.setEmitCallback((event, data) {
      if (event == 'searchUsers') searches.add(data);
    });
    await _pumpInvitations(tester, friends);

    final field = find.byKey(const Key('invitation-handle-field'));
    await tester.enterText(field, 'bob#0002');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(searches, hasLength(1));
    expect(
      find.byKey(const Key('invitation-search-progress')),
      findsOneWidget,
    );

    friends.onConnect(true);
    await tester.pump(const Duration(seconds: 11));
    expect(find.byKey(const Key('invitation-search-progress')), findsNothing);

    await tester.enterText(field, 'bob#0002');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(searches, hasLength(2));
    expect(
      find.byKey(const Key('invitation-search-progress')),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 11));
  });

  // A2-CON-4: no answer within the window is a connection problem, not a
  // missing account.
  testWidgets('a search nobody answers says so, not "user not found"',
      (tester) async {
    final friends = FriendsProvider()..setEmitCallback((_, _) {});
    await _pumpInvitations(tester, friends);

    await tester.enterText(
      find.byKey(const Key('invitation-handle-field')),
      'bob#0002',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.pump(const Duration(seconds: 11));

    expect(find.text(l10n.userSearchNoAnswer), findsOneWidget);
    expect(find.text(l10n.userNotFound), findsNothing);
  });

  // The server refuses such a handle without an answer, and the screen took
  // the silence for a missing connection.
  group('what the server would refuse is never asked', () {
    late List<Object?> asked;

    Future<void> search(WidgetTester tester, String typed) async {
      await tester.enterText(
        find.byKey(const Key('invitation-handle-field')),
        typed,
      );
      await tester.tap(find.byKey(const Key('invitation-handle-submit')));
      await tester.pump();
    }

    Future<void> open(WidgetTester tester) async {
      asked = [];
      final friends = FriendsProvider()
        ..setEmitCallback((_, data) => asked.add((data as Map)['handle']));
      addTearDown(friends.dispose);
      await _pumpInvitations(tester, friends);
    }

    for (final typed in [' bob#0002 ', 'bob #0002', 'bob\u00a0# 0002']) {
      testWidgets('white space around the name and the number does not '
          'matter: "$typed"', (tester) async {
        await open(tester);
        await search(tester, typed);

        expect(asked, ['bob#0002']);
        // The search's own timeout must not outlive the test.
        await tester.pump(const Duration(seconds: 11));
      });
    }

    for (final typed in ['bob', 'bob #', 'bob#12', 'bob0002', 'bob#00 02']) {
      testWidgets('"$typed" says at once that the number is missing, and with '
          'the number it searches', (tester) async {
        await open(tester);
        await search(tester, typed);

        expect(find.text(l10n.userSearchNumberMissing), findsOneWidget);
        expect(
          find.byKey(const Key('invitation-search-progress')),
          findsNothing,
        );
        expect(asked, isEmpty);

        await search(tester, 'bob#0002');
        expect(find.text(l10n.userSearchNumberMissing), findsNothing);
        expect(asked, ['bob#0002']);
        await tester.pump(const Duration(seconds: 11));
      });
    }

    // "jan kowalski" is not searched as "jankowalski": that may be somebody.
    for (final typed in ['jan kowalski#0002', 'żółw#0002', 'ab#0002']) {
      testWidgets('"$typed": says at once that the name is not right', (
        tester,
      ) async {
        await open(tester);
        await search(tester, typed);

        expect(find.text(l10n.userSearchNameNotRight), findsOneWidget);
        expect(asked, isEmpty);
      });
    }
  });

  testWidgets('an empty answer still says "user not found"', (tester) async {
    final friends = FriendsProvider()..setEmitCallback((_, _) {});
    await _pumpInvitations(tester, friends);

    await tester.enterText(
      find.byKey(const Key('invitation-handle-field')),
      'bob#0002',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    friends.onSearchUsersResult(<dynamic>[]);
    await tester.pump();

    expect(find.text(l10n.userNotFound), findsOneWidget);
    expect(find.text(l10n.userSearchNoAnswer), findsNothing);
  });

  // An answer carries a one-time key of each of the person's devices. The
  // first request uses them up; one more made with them is never opened, and
  // the person who sent it waits for an answer for ever (#476).
  group('an answer is good for one invitation', () {
    final row = find.byKey(const Key('invitation-send-2'));
    late ContactStore store;
    late FriendsProvider friends;

    /// What the server was asked, and how many answers it has given: each
    /// carries a key of its own.
    late List<Object?> asked;
    late int answers;

    /// The key each request was made with, and how the next one ends.
    late List<Object?> requests;
    late FirstContactSend outcome;

    Future<void> enter(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('open-invitations')));
      await tester.pumpAndSettle();
    }

    Future<void> leave(WidgetTester tester) async {
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
    }

    Future<void> open(WidgetTester tester) async {
      store = await _store(tester, []);
      asked = [];
      answers = 0;
      requests = [];
      outcome = FirstContactSend.sent;
      friends = friendsOver(store)
        ..setEmitCallback((_, data) => asked.add(data))
        ..boxSendRequest = (entry) async {
          requests.add(entry['key']);
          return outcome;
        };
      await _pumpInvitations(
        tester,
        friends,
        home: _InvitationRouteHost(onPopped: (_) {}),
      );
      await enter(tester);
    }

    Future<void> search(WidgetTester tester, String handle) async {
      await tester.enterText(
        find.byKey(const Key('invitation-handle-field')),
        handle,
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
    }

    Future<void> answer(WidgetTester tester, {int id = 2}) async {
      friends.onSearchUsersResult([
        {..._user(2, 'bob'), 'id': id, 'key': ++answers},
      ]);
      await tester.pump();
      await tester.pump();
    }

    Future<void> tapInvite(WidgetTester tester) async {
      await tester.tap(row);
      await tester.pump();
      await tester.pump();
    }

    testWidgets('invited, friends, removed: nobody stands there until '
        'somebody searches, and then the invitation has a key of its own', (
      tester,
    ) async {
      await open(tester);
      await search(tester, 'bob#0002');
      await answer(tester);
      await tapInvite(tester);
      await _put(tester, store, [_friend(2, 'bob')]);
      friends.onBoxFriendshipMade(2, outgoing: true);
      await tester.pump();
      await tester.runAsync(() => store.remove(2));
      friends.onBoxFriendshipEnded(2);
      await tester.pump();

      expect(row, findsNothing);
      expect(find.text(l10n.userNotFound), findsNothing);
      await leave(tester);
      await enter(tester);
      expect(row, findsNothing);

      await search(tester, 'bob#0002');
      await answer(tester);
      await tapInvite(tester);
      expect(requests, [1, 2]);
    });

    for (final (end, says) in [
      (FirstContactSend.failed, l10n.invitationSendFailed),
      (FirstContactSend.busy, l10n.invitationSendServersBusy),
    ]) {
      testWidgets('one that did not go out (${end.name}): the button stays, '
          'and the next tap sends with a new answer', (tester) async {
        await open(tester);
        outcome = end;
        await search(tester, 'bob#0002');
        await answer(tester);
        await tapInvite(tester);
        expect(find.text(says), findsOneWidget);
        expect(tester.widget<ElevatedButton>(row).enabled, isTrue);

        outcome = FirstContactSend.sent;
        await tapInvite(tester);
        expect(asked.last, {'handle': 'bob#0002'});
        expect(
          find.byKey(const Key('invitation-send-progress')),
          findsOneWidget,
        );
        expect(requests, [1], reason: 'the used answer goes nowhere');
        await answer(tester);

        expect(requests, [1, 2]);
        expect(row, findsNothing);
        await tester.pump(const Duration(seconds: 5));
      });
    }

    testWidgets('nobody answers the second try, or somebody else has the name '
        'by then: nothing is sent, and the button stays', (tester) async {
      await open(tester);
      outcome = FirstContactSend.failed;
      await search(tester, 'bob#0002');
      await answer(tester);
      await tapInvite(tester);
      await tester.pump(const Duration(seconds: 5));

      await tapInvite(tester);
      await tester.pump(const Duration(seconds: 11));
      await tester.pump();
      expect(find.text(l10n.invitationSendFailed), findsOneWidget);
      expect(tester.widget<ElevatedButton>(row).enabled, isTrue);
      await tester.pump(const Duration(seconds: 5));

      await tapInvite(tester);
      await answer(tester, id: 9);
      expect(find.text(l10n.invitationSendFailed), findsOneWidget);
      expect(tester.widget<ElevatedButton>(row).enabled, isTrue);
      expect(requests, [1]);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('left while it goes out: no second button on the next visit, '
        'and searched again it still goes out', (tester) async {
      await open(tester);
      final ends = Completer<FirstContactSend>();
      friends.boxSendRequest = (entry) {
        requests.add(entry['key']);
        return ends.future;
      };
      await search(tester, 'bob#0002');
      await answer(tester);
      await tapInvite(tester);
      await leave(tester);
      await enter(tester);
      expect(row, findsNothing);

      await search(tester, 'bob#0002');
      await answer(tester);
      expect(tester.widget<ElevatedButton>(row).enabled, isFalse);
      ends.complete(FirstContactSend.sent);
      await tester.pump();
      await tester.pump();
      expect(row, findsNothing);
      expect(requests, [1]);
    });

    testWidgets('one whose 30 days are over can be invited again', (
      tester,
    ) async {
      await open(tester);
      await search(tester, 'bob#0002');
      await answer(tester);
      await tapInvite(tester);
      final sent = _sent(2, 'bob');
      await _put(tester, store, [sent]);
      friends.onContactsChanged();
      await search(tester, 'bob#0002');
      await answer(tester);
      expect(row, findsNothing, reason: 'it waits');

      await _put(tester, store, [
        sent.copyWith(
          boxOrigin: ContactBoxOrigin(
            at: DateTime.now().toUtc().subtract(const Duration(days: 31)),
          ),
        ),
      ]);
      friends.onContactsChanged();
      await search(tester, 'bob#0002');
      await answer(tester);
      await tapInvite(tester);
      expect(requests, [1, 3]);
    });

    // #461, point 1.
    testWidgets('the page opens without the answer of the last visit', (
      tester,
    ) async {
      await open(tester);
      await search(tester, 'nobody#0009');
      friends.onSearchUsersResult(<dynamic>[]);
      await tester.pump();
      expect(find.text(l10n.userNotFound), findsOneWidget);
      await leave(tester);
      await enter(tester);
      expect(find.text(l10n.userNotFound), findsNothing);

      await search(tester, 'bob#0002');
      await answer(tester);
      expect(row, findsOneWidget);
      await leave(tester);
      await enter(tester);
      expect(row, findsNothing);
    });

    testWidgets('a search still running when the page is left is over: its '
        'answer is not shown on the next visit, and the button searches', (
      tester,
    ) async {
      await open(tester);
      await search(tester, 'bob#0002');
      await leave(tester);
      await enter(tester);
      await search(tester, 'cat#0003');
      expect(asked, [
        {'handle': 'bob#0002'},
        {'handle': 'cat#0003'},
      ]);

      await answer(tester);
      expect(row, findsNothing);
      friends.onSearchUsersResult([_user(3, 'cat')]);
      await tester.pump();
      expect(find.byKey(const Key('invitation-send-3')), findsOneWidget);
    });
  });
}
