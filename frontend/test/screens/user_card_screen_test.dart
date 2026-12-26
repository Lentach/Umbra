import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/profile_photo.dart';
import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/friends_provider.dart';
import 'package:fireplace/screens/edit_about_screen.dart';
import 'package:fireplace/screens/user_card_photo_actions.dart';
import 'package:fireplace/screens/user_card_screen.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/profile/profile_photo_cache.dart';
import 'package:fireplace/services/profile/profile_photos.dart'
    show ProfilePhotoOutcome;
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/contact_seed.dart';
import '../support/l10n.dart';

/// AuthProvider fake: applies profile mutations in memory so the card's
/// live-data path (self cards watch the provider) can be exercised without
/// network. The rework's contract under test: actions apply IN PLACE and the
/// card never pops itself.
class _FakeAuthProvider extends AuthProvider {
  UserModel? _user;

  _FakeAuthProvider(this._user);

  @override
  UserModel? get currentUser => _user;

  /// Thrown by [updateProfileAbout] when set (a refused save).
  Exception? aboutThrows;

  @override
  Future<void> updateProfileAbout(String? about) async {
    final thrown = aboutThrows;
    if (thrown != null) throw thrown;
    _user = _user!.copyWith(about: about, clearAbout: about == null);
    notifyListeners();
  }

  /// What the real flow does once a photo change is published: the own
  /// reference moves on.
  void setAvatar(ProfilePhotoRef ref) {
    _user = _user!.copyWith(avatar: ref);
    notifyListeners();
  }
}

/// The own-photo seam: records what the card asked for and answers with the
/// configured outcome, moving the fake account's reference on `done` like
/// the messaging provider does.
class _FakePhotoActions implements ProfilePhotoActions {
  _FakePhotoActions(this._auth);

  final _FakeAuthProvider _auth;

  /// What the picker returns; null is the user backing out.
  Uint8List? picked = Uint8List.fromList(const [9, 8, 7, 6]);
  ProfilePhotoOutcome setOutcome = ProfilePhotoOutcome.done;
  ProfilePhotoOutcome removeOutcome = ProfilePhotoOutcome.done;
  Error? setThrows;

  final List<Uint8List> setCalls = [];
  int removeCalls = 0;
  int _rev = 10;

  @override
  Future<Uint8List?> pick() async => picked;

  @override
  Future<ProfilePhotoOutcome> set(Uint8List pickedImageBytes) async {
    setCalls.add(pickedImageBytes);
    final thrown = setThrows;
    if (thrown != null) throw thrown;
    if (setOutcome == ProfilePhotoOutcome.done) {
      _auth.setAvatar(_photo(rev: ++_rev, lastChar: 'I'));
    }
    return setOutcome;
  }

  @override
  Future<ProfilePhotoOutcome> remove() async {
    removeCalls++;
    if (removeOutcome == ProfilePhotoOutcome.done) {
      _auth.setAvatar(ProfilePhotoRef.cleared(++_rev));
    }
    return removeOutcome;
  }
}

/// A reference [ProfilePhotoRef.fromWire] accepts (parsed through it, so a
/// malformed fixture fails loudly). [lastChar] tells two photos apart: one of
/// the base64url characters a 32-byte id may end in.
ProfilePhotoRef _photo({int rev = 1, String lastChar = 'A'}) =>
    ProfilePhotoRef.fromWire({
      'm': '${'A' * 42}$lastChar',
      'k': base64.encode(List.filled(32, 1)),
      'i': base64.encode(List.filled(12, 2)),
      'r': rev,
    })!;

/// Stand-in for the decrypted photo the cache would hold: a real 1x1 image,
/// so the hero shows it rather than falling back to initials (bytes that do
/// not decode are, rightly, no photo). Decoding never finishes inside a
/// widget test's fake clock, so the hero stays on its default height.
final Uint8List _photoBytes = base64.decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

Widget _wrap(
  UserCardVisualData data, {
  AuthProvider? auth,
  ProfilePhotoActions? photoActions,
  FriendsProvider? friends,
  bool below = false,
}) {
  final card = UserCardScreen(
    data: data,
    onMessage: () {},
    photoActions: photoActions,
  );
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AuthProvider>(
        create: (_) => auth ?? _FakeAuthProvider(null),
      ),
      ChangeNotifierProvider(create: (_) => friends ?? FriendsProvider()),
    ],
    child: MaterialApp(
      theme: RpgTheme.themeDataLight,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: !below
          ? card
          : Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => card),
                ),
                child: const Text('open the card'),
              ),
            ),
    ),
  );
}

UserModel _selfUser({
  String? about,
  ProfilePhotoRef? avatar,
}) {
  return UserModel(
    id: 1,
    username: 'ember',
    tag: '7004',
    about: about,
    avatar: avatar,
  );
}

UserCardVisualData _selfCard(_FakeAuthProvider auth) =>
    UserCardVisualData.fromUser(
      auth.currentUser!,
      isSelf: true,
      hasConversation: false,
    );

UserCardVisualData _otherCard({ProfilePhotoRef? avatar}) => UserCardVisualData(
  userId: 2,
  username: 'alice',
  tag: '0042',
  isSelf: false,
  hasConversation: false,
  avatar: avatar,
);

/// The images inside the collapsing hero (the ambient backdrop is not).
Finder _heroImages() => find.descendant(
  of: find.byType(SliverPersistentHeader),
  matching: find.byType(Image),
);

/// Every image of the card, hero and backdrop, whose source is a network
/// URL.
Finder _networkImages() => find.byWidgetPredicate(
  (widget) => widget is Image && widget.image is NetworkImage,
);

/// Scrolls the card's body (below the hero) into view.
Future<void> _scrollToBody(WidgetTester tester) async {
  await tester.dragFrom(
    tester.getCenter(find.byType(CustomScrollView)),
    const Offset(0, -400),
  );
  await tester.pumpAndSettle();
}

String get _unreadableMessage => l10n.userCardPhotoUnreadable;
String get _noRouteMessage => l10n.userCardPhotoNoRoute;
String get _failedMessage => l10n.userCardPhotoFailed;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ProfilePhotoCache.shared = ProfilePhotoCache();
  });

  const contact = UserCardVisualData(
    userId: 2,
    username: 'alice',
    tag: '0042',
    isSelf: false,
    hasConversation: false,
  );

  testWidgets('requires confirmation before removing or blocking a contact', (
    tester,
  ) async {
    await tester.pumpWidget(_wrap(contact));

    await tester.tap(find.text(l10n.userCardRemoveContact));
    await tester.pumpAndSettle();
    expect(find.text(l10n.removeFriendTitle), findsOneWidget);
    expect(
      find.text(l10n.removeFriendConfirm('alice')),
      findsOneWidget,
    );

    await tester.tap(find.text(l10n.cancel));
    await tester.pumpAndSettle();
    expect(find.text(l10n.removeFriendTitle), findsNothing);

    await tester.tap(find.text(l10n.block));
    await tester.pumpAndSettle();
    expect(find.text(l10n.userCardBlockTitle('alice#0042')), findsOneWidget);
    expect(
      find.text(l10n.userCardBlockConfirm),
      findsOneWidget,
    );
  });

  group("the card shows the account's one profile photo", () {
    testWidgets("a contact's decrypted photo fills the hero", (tester) async {
      final photo = _photo();
      ProfilePhotoCache.shared.putForTest(photo.mediaId!, _photoBytes);
      await tester.pumpWidget(
        _wrap(
          _otherCard(avatar: photo),
        ),
      );
      await tester.pump();

      final image = tester.widget<Image>(_heroImages());
      expect(
        image.image,
        isA<MemoryImage>().having((m) => m.bytes, 'bytes', _photoBytes),
      );
      expect(image.fit, BoxFit.cover);
      // The decrypted photo decides alone: nothing is fetched from the network.
      expect(_networkImages(), findsNothing);
      expect(find.text('A'), findsNothing, reason: 'no initials placeholder');
    });

    testWidgets('the photo appears once its file lands on the device', (
      tester,
    ) async {
      final photo = _photo();
      await tester.pumpWidget(_wrap(_otherCard(avatar: photo)));
      await tester.pump();
      expect(_heroImages(), findsNothing);
      expect(find.text('A'), findsOneWidget);

      ProfilePhotoCache.shared.putForTest(photo.mediaId!, _photoBytes);
      await tester.pump();

      expect(
        tester.widget<Image>(_heroImages()).image,
        isA<MemoryImage>().having((m) => m.bytes, 'bytes', _photoBytes),
      );
    });

    testWidgets(
      'a removed photo shows initials',
      (tester) async {
        await tester.pumpWidget(
          _wrap(
            _otherCard(
              avatar: const ProfilePhotoRef.cleared(4),
            ),
          ),
        );
        await tester.pump();

        expect(_heroImages(), findsNothing);
        expect(_networkImages(), findsNothing);
        expect(find.text('A'), findsOneWidget);
      },
    );

    testWidgets(
      'a photo whose file is not on this device shows initials',
      (tester) async {
        await tester.pumpWidget(
          _wrap(
            _otherCard(
              avatar: _photo(),
            ),
          ),
        );
        await tester.pump();

        expect(_heroImages(), findsNothing);
        expect(_networkImages(), findsNothing);
        expect(find.text('A'), findsOneWidget);
      },
    );

    testWidgets('no photo anywhere shows the initials placeholder', (
      tester,
    ) async {
      await tester.pumpWidget(_wrap(_otherCard()));
      await tester.pump();

      expect(_heroImages(), findsNothing);
      expect(find.text('A'), findsOneWidget);
    });

    testWidgets(
      'hero renders a single full-bleed cover image (round 3: no contain '
      'layer, no blurred backdrop) and collapse fades the bar title in',
      (tester) async {
        // Shrink the viewport so the body provides >= 232px of scroll
        // extent (default photoExtent 300 - barHeight 68; test images never
        // resolve, so the adaptive extent stays at the 300 default);
        // otherwise jumpTo clamps to a partial collapse and morphT never
        // reaches 1.
        tester.view.physicalSize = const Size(800, 400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final photo = _photo();
        ProfilePhotoCache.shared.putForTest(photo.mediaId!, _photoBytes);
        final auth = _FakeAuthProvider(
          // About adds body height so the sliver really reaches full
          // collapse in the shrunken viewport.
          _selfUser(
            about: 'sits by the fire and keeps the embers warm',
            avatar: photo,
          ),
        );
        await tester.pumpWidget(_wrap(_selfCard(auth), auth: auth));
        await tester.pump();

        // The bar title is the fontSize-16 copy of the handle; the hero
        // identity block shows a 12.5px copy while expanded.
        bool barTitleShown() => tester
            .widgetList<Text>(find.text('ember#7004'))
            .any((text) => text.style?.fontSize == 16);

        // Expanded: ONE cover image (the hero box tracks the photo's aspect,
        // so cover means full-bleed AND uncropped — the rejected round-2
        // contain/blur-backdrop pair must stay gone), no bar title yet.
        expect(_heroImages(), findsOneWidget);
        expect(tester.widget<Image>(_heroImages()).fit, BoxFit.cover);
        expect(barTitleShown(), isFalse);

        // Force full collapse (photoExtent 300 -> barHeight 68 = 232 plus
        // margin) directly on the scroll position.
        final position = tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position;
        position.jumpTo(300);
        await tester.pumpAndSettle();

        // Collapsed: same single cover layer, bar title faded in.
        expect(_heroImages(), findsOneWidget);
        expect(tester.widget<Image>(_heroImages()).fit, BoxFit.cover);
        expect(barTitleShown(), isTrue);
      },
    );
  });

  group('self card stays in place (nav-bounce regression)', () {
    testWidgets('saving About returns to the card and applies live', (
      tester,
    ) async {
      final auth = _FakeAuthProvider(_selfUser(about: 'old about'));
      await tester.pumpWidget(
        _wrap(
          UserCardVisualData.fromUser(
            auth.currentUser!,
            isSelf: true,
            hasConversation: false,
          ),
          auth: auth,
        ),
      );
      await tester.pump();

      await tester.dragFrom(
        tester.getCenter(find.byType(CustomScrollView)),
        const Offset(0, -400),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.userCardEditAbout));
      await tester.pumpAndSettle();
      expect(find.byType(EditAboutScreen), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'new about');
      await tester.tap(find.byIcon(Icons.check));
      await tester.pumpAndSettle();

      // ONE pop back to the card — never past it to the shell.
      expect(find.byType(EditAboutScreen), findsNothing);
      expect(find.byType(UserCardScreen), findsOneWidget);
      expect(find.text('new about'), findsOneWidget);
    });

    // A2-CON-6: a refused save names the failure in the app's language, never
    // the raw exception text.
    testWidgets('a refused About save shows the translated message', (
      tester,
    ) async {
      final auth = _FakeAuthProvider(_selfUser(about: 'old about'))
        ..aboutThrows = Exception('Not authenticated');
      await tester.pumpWidget(_wrap(_selfCard(auth), auth: auth));
      await tester.pump();

      await _scrollToBody(tester);
      await tester.tap(find.text(l10n.userCardEditAbout));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'new about');
      await tester.tap(find.byIcon(Icons.check));
      await tester.pumpAndSettle();

      expect(find.text(l10n.userCardAboutSaveFailed), findsOneWidget);
      expect(find.textContaining('Not authenticated'), findsNothing);
      expect(find.text('old about'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });
  });

  // An end waits for the network. The card lies over another screen here, as
  // in the app, and each end is over when the test says so.
  group('removing and blocking while an end still runs (#468):', () {
    late List<(bool, ContactName?)> begun;
    late List<Completer<void>> over;

    Future<void> pumpCard(WidgetTester tester) async {
      final store = (await tester.runAsync(
        () => openContactStore([
          contactRecord(2, 'alice', ContactState.friend, box: true),
        ]),
      ))!;
      begun = [];
      over = [];
      final friends = friendsOver(store)
        ..boxEndFriendship = (userId, {required block, name}) {
          begun.add((block, name));
          over.add(Completer());
          return over.last.future;
        };
      await tester.pumpWidget(_wrap(contact, friends: friends, below: true));
      await tester.tap(find.text('open the card'));
      await tester.pumpAndSettle();
    }

    /// Taps [row] and says yes to its question.
    Future<void> ask(WidgetTester tester, String row, String? yes) async {
      await tester.tap(find.text(row));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      if (yes == null) return;
      await tester.tap(find.text(yes).last);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    Future<void> ends(WidgetTester tester, int which) async {
      over[which].complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    ListTile row(WidgetTester tester, String label) => tester.widget<ListTile>(
      find.ancestor(of: find.text(label), matching: find.byType(ListTile)),
    );

    testWidgets('during a removal its row rests with a wheel and a block is '
        'still on offer; once that is asked too, both rest', (tester) async {
      await pumpCard(tester);
      await ask(tester, l10n.userCardRemoveContact, l10n.remove);

      expect(row(tester, l10n.userCardRemoveContact).onTap, isNull);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(row(tester, l10n.block).onTap, isNotNull);

      await ask(tester, l10n.block, l10n.block);
      expect(row(tester, l10n.userCardRemoveContact).onTap, isNull);
      expect(row(tester, l10n.block).onTap, isNull);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      await ends(tester, 0);
      expect(find.byType(UserCardScreen), findsOneWidget);
      await ends(tester, 1);
      expect(find.byType(UserCardScreen), findsNothing);
      expect(find.text('open the card'), findsOneWidget);
    });

    testWidgets('a removal that ends under the open question leaves it: a yes '
        'then blocks by the name on the card, and the card goes after that', (
      tester,
    ) async {
      await pumpCard(tester);
      await ask(tester, l10n.userCardRemoveContact, l10n.remove);
      await ask(tester, l10n.block, null);
      await ends(tester, 0);
      final question = find.text(l10n.userCardBlockTitle('alice#0042'));
      expect(question, findsOneWidget);

      await tester.tap(find.text(l10n.block).last);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(begun.last, (true, (username: 'alice', tag: '0042')));
      expect(find.byType(UserCardScreen), findsOneWidget);
      await ends(tester, 1);
      expect(find.byType(UserCardScreen), findsNothing);
      expect(find.text('open the card'), findsOneWidget);
    });

    testWidgets('a removal that ends under another screen closes the card '
        'alone', (tester) async {
      await pumpCard(tester);
      await ask(tester, l10n.userCardRemoveContact, l10n.remove);
      unawaited(
        Navigator.of(tester.element(find.byType(UserCardScreen))).push(
          MaterialPageRoute<void>(builder: (_) => const Text('on top')),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await ends(tester, 0);

      expect(find.text('on top'), findsOneWidget);
      expect(find.byType(UserCardScreen, skipOffstage: false), findsNothing);
    });

    testWidgets('a block that fails after the removal before it keeps the card '
        'and is on offer again', (tester) async {
      await pumpCard(tester);
      await ask(tester, l10n.userCardRemoveContact, l10n.remove);
      await ask(tester, l10n.block, l10n.block);
      await ends(tester, 0);
      over[1].completeError(StateError('a sibling was not told'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(find.text(l10n.boxEndNotSynced), findsOneWidget);
      expect(find.byType(UserCardScreen), findsOneWidget);
      expect(row(tester, l10n.block).onTap, isNotNull);
      await tester.pump(const Duration(seconds: 3)); // the notice's own timer
    });

    testWidgets('and a no to that question closes the card of one who is '
        'removed', (tester) async {
      await pumpCard(tester);
      await ask(tester, l10n.userCardRemoveContact, l10n.remove);
      await ask(tester, l10n.block, null);
      await ends(tester, 0);

      await tester.tap(find.text(l10n.cancel));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(find.byType(UserCardScreen), findsNothing);
      expect(begun, hasLength(1));
    });
  });

  // A2-CON-7: a box end that could not reach the other devices changed
  // nothing, so the card stays and says why.
  group('removing or blocking a contact the box could not end', () {
    Future<void> pumpFriend(WidgetTester tester) async {
      final store = (await tester.runAsync(
        () => openContactStore([
          contactRecord(2, 'alice', ContactState.friend, box: true),
        ]),
      ))!;
      final friends = friendsOver(store)
        ..boxEndFriendship = (userId, {required block, name}) async =>
            throw StateError('sibling unreachable');
      await tester.pumpWidget(_wrap(contact, friends: friends));
      await tester.pump();
    }

    testWidgets('unfriend keeps the card open and shows the sync notice', (
      tester,
    ) async {
      await pumpFriend(tester);

      await tester.tap(find.text(l10n.userCardRemoveContact));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.remove));
      await tester.pumpAndSettle();

      expect(find.text(l10n.boxEndNotSynced), findsOneWidget);
      expect(find.byType(UserCardScreen), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('block keeps the card open and shows the sync notice', (
      tester,
    ) async {
      await pumpFriend(tester);

      await tester.tap(find.text(l10n.block));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.block).last);
      await tester.pumpAndSettle();

      expect(find.text(l10n.boxEndNotSynced), findsOneWidget);
      expect(find.byType(UserCardScreen), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });
  });

  group('own photo', () {
    Future<(_FakeAuthProvider, _FakePhotoActions)> pumpSelf(
      WidgetTester tester, {
      ProfilePhotoRef? avatar,
    }) async {
      final auth = _FakeAuthProvider(_selfUser(avatar: avatar));
      final actions = _FakePhotoActions(auth);
      await tester.pumpWidget(
        _wrap(_selfCard(auth), auth: auth, photoActions: actions),
      );
      await tester.pump();
      await _scrollToBody(tester);
      return (auth, actions);
    }

    testWidgets('without a photo the card offers only to set one', (
      tester,
    ) async {
      await pumpSelf(tester);

      expect(find.text(l10n.userCardAddPhoto), findsOneWidget);
      expect(find.text(l10n.userCardChangePhoto), findsNothing);
      expect(find.text(l10n.userCardDeletePhoto), findsNothing);
    });

    testWidgets('with a photo the card offers to change or remove it', (
      tester,
    ) async {
      // The file itself is not on this device (not in the cache): the
      // account still HAS a photo.
      await pumpSelf(tester, avatar: _photo());

      expect(find.text(l10n.userCardChangePhoto), findsOneWidget);
      expect(find.text(l10n.userCardDeletePhoto), findsOneWidget);
      expect(find.text(l10n.userCardAddPhoto), findsNothing);
    });

    testWidgets('a removed photo offers to set one again', (
      tester,
    ) async {
      await pumpSelf(tester, avatar: const ProfilePhotoRef.cleared(4));

      expect(find.text(l10n.userCardAddPhoto), findsOneWidget);
      expect(find.text(l10n.userCardDeletePhoto), findsNothing);
    });

    testWidgets(
      'a picked photo is handed over as picked and the card then offers to '
      'change it',
      (tester) async {
        final (auth, actions) = await pumpSelf(tester);

        await tester.tap(find.text(l10n.userCardAddPhoto));
        await tester.pumpAndSettle();

        expect(actions.setCalls, hasLength(1));
        expect(actions.setCalls.single, same(actions.picked));
        expect(auth.currentUser!.avatar?.hasPhoto, isTrue);
        // The card stays and re-derives from the account, silently.
        expect(find.byType(UserCardScreen), findsOneWidget);
        expect(find.text(l10n.userCardChangePhoto), findsOneWidget);
        expect(find.text(l10n.userCardAddPhoto), findsNothing);
        expect(find.text(_failedMessage), findsNothing);
      },
    );

    testWidgets('backing out of the picker changes nothing', (tester) async {
      final (_, actions) = await pumpSelf(tester);
      actions.picked = null;

      await tester.tap(find.text(l10n.userCardAddPhoto));
      await tester.pumpAndSettle();

      expect(actions.setCalls, isEmpty);
      expect(find.text(l10n.userCardAddPhoto), findsOneWidget);
    });

    for (final (outcome, message) in [
      (
        ProfilePhotoOutcome.unreadable,
        _unreadableMessage,
      ),
      (
        ProfilePhotoOutcome.noRoute,
        _noRouteMessage,
      ),
      (ProfilePhotoOutcome.refused, _failedMessage),
      (ProfilePhotoOutcome.failed, _failedMessage),
    ]) {
      testWidgets('a ${outcome.name} change says so and keeps the card as it '
          'was', (tester) async {
        final (_, actions) = await pumpSelf(tester);
        actions.setOutcome = outcome;

        await tester.tap(find.text(l10n.userCardAddPhoto));
        await tester.pumpAndSettle();

        expect(find.text(message), findsOneWidget);
        expect(find.text(l10n.userCardAddPhoto), findsOneWidget);
        expect(find.byType(UserCardScreen), findsOneWidget);
        // Let the toast's timer run out.
        await tester.pump(const Duration(seconds: 3));
      });
    }

    testWidgets('an error thrown while changing the photo is reported', (
      tester,
    ) async {
      final (_, actions) = await pumpSelf(tester);
      actions.setThrows = StateError('boom');

      await tester.tap(find.text(l10n.userCardAddPhoto));
      await tester.pumpAndSettle();

      expect(find.text(_failedMessage), findsOneWidget);
      expect(find.byType(UserCardScreen), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('removing the photo asks first, then removes it', (
      tester,
    ) async {
      final (auth, actions) = await pumpSelf(tester, avatar: _photo());

      await tester.tap(find.text(l10n.userCardDeletePhoto));
      await tester.pumpAndSettle();
      expect(find.text(l10n.userCardDeletePhotoTitle), findsOneWidget);
      expect(
        find.text(l10n.userCardDeletePhotoConfirm),
        findsOneWidget,
      );
      expect(actions.removeCalls, 0);

      await tester.tap(find.text(l10n.cancel));
      await tester.pumpAndSettle();
      expect(actions.removeCalls, 0);
      expect(find.text(l10n.userCardDeletePhoto), findsOneWidget);

      await tester.tap(find.text(l10n.userCardDeletePhoto));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.delete));
      await tester.pumpAndSettle();

      expect(actions.removeCalls, 1);
      expect(auth.currentUser!.avatar?.isCleared, isTrue);
      expect(find.byType(UserCardScreen), findsOneWidget);
      expect(find.text(l10n.userCardAddPhoto), findsOneWidget);
      expect(find.text(l10n.userCardDeletePhoto), findsNothing);
    });

    testWidgets('a failed removal says so and keeps the photo', (
      tester,
    ) async {
      final (_, actions) = await pumpSelf(tester, avatar: _photo());
      actions.removeOutcome = ProfilePhotoOutcome.failed;

      await tester.tap(find.text(l10n.userCardDeletePhoto));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.delete));
      await tester.pumpAndSettle();

      expect(find.text(_failedMessage), findsOneWidget);
      expect(find.text(l10n.userCardChangePhoto), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });
  });

  group('UserCardVisualData and UserCardMute', () {
    // Parsed through the wire reader, so a malformed fixture fails loudly.
    final photo = ProfilePhotoRef.fromWire({
      'm': '${'A' * 42}E',
      'k': base64.encode(List.filled(32, 1)),
      'i': base64.encode(List.filled(12, 2)),
      'r': 3,
    })!;

    UserCardVisualData cardFor(
      Map<String, dynamic> payload, {
      ProfilePhotoRef? avatar,
    }) {
      return UserCardVisualData.fromUser(
        UserModel.fromJson(payload).copyWith(avatar: avatar),
        isSelf: false,
        hasConversation: true,
      );
    }

    Map<String, dynamic> alice() => {
      'id': 1,
      'username': 'alice',
      'tag': '0042',
    };

    test('uses compact no-avatar state when a profile has no photo', () {
      final card = cardFor(alice());

      expect(card.handle, 'alice#0042');
      expect(card.avatar, isNull);
      expect(card.hasPhoto, isFalse);
    });

    test('carries the end-to-end photo reference as the card photo', () {
      final card = cardFor(alice(), avatar: photo);

      expect(card.avatar, photo);
      expect(card.hasPhoto, isTrue);
    });

    test('a removed photo is no photo', () {
      final card = cardFor(alice(), avatar: const ProfilePhotoRef.cleared(4));

      expect(card.avatar?.isCleared, isTrue);
      expect(card.hasPhoto, isFalse);
    });

    test('converts expired and timed mutes into the correct visual state', () {
      final now = DateTime.utc(2026, 7, 13, 12);

      expect(
        UserCardMute.fromConversation(
          muted: true,
          mutedUntil: now.subtract(const Duration(seconds: 1)),
          now: now,
        ),
        UserCardMute.off,
      );
      expect(
        UserCardMute.fromConversation(
          muted: true,
          mutedUntil: now.add(const Duration(hours: 5)),
          now: now,
        ),
        UserCardMute.eightHours,
      );
      expect(
        UserCardMute.fromConversation(
          muted: true,
          mutedUntil: now.add(const Duration(hours: 1)),
          now: now,
        ),
        UserCardMute.oneHour,
      );
      expect(
        UserCardMute.fromConversation(
          muted: true,
          mutedUntil: now.add(const Duration(days: 3)),
          now: now,
        ),
        UserCardMute.oneWeek,
      );
      // Pin the boundaries: exactly 2h is still oneHour (<=),
      // exactly 12h is still eightHours (<=).
      expect(
        UserCardMute.fromConversation(
          muted: true,
          mutedUntil: now.add(const Duration(hours: 2)),
          now: now,
        ),
        UserCardMute.oneHour,
      );
      expect(
        UserCardMute.fromConversation(
          muted: true,
          mutedUntil: now.add(const Duration(hours: 12)),
          now: now,
        ),
        UserCardMute.eightHours,
      );
      expect(
        UserCardMute.fromConversation(muted: true, mutedUntil: null, now: now),
        UserCardMute.forever,
      );
    });
  });
}
