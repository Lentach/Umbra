import 'package:fireplace/services/box/box_first_contact.dart';
import 'package:fireplace/services/box/box_friends.dart';
import 'package:fireplace/services/box/box_media_fetcher.dart';
import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_sibling_alive.dart';
import 'package:fireplace/services/box/box_siblings.dart';
import 'package:fireplace/services/messaging/box_link_holder.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/profile/profile_photos.dart';
import 'package:flutter_test/flutter_test.dart';

/// The box slot's rules (PR 2.1-2 of the messaging refactor): an attach hands
/// over every link and the sibling clock, a reset takes the six links away
/// and keeps the clock (as `ConnectionProvider` unwired the box before), and
/// a later attach replaces all seven. Each test is red under a recorded
/// mutant (`scripts/messaging-mutants.mjs`, ids B01-B04).
void main() {
  late BoxLinkSlot slot;

  setUp(() {
    slot = BoxLinkHolder();
  });

  final outbox = _Outbox();
  final siblings = _Siblings();
  final friends = _Friends();
  final firstContact = _FirstContact();
  final media = _Media();
  final photos = _Photos();
  final alive = _Alive();

  const none = BoxLinks();

  void attachAll() => slot.attach(
    BoxLinks(
      outbox: outbox,
      siblings: siblings,
      friends: friends,
      firstContact: firstContact,
      media: media,
      profilePhotos: photos,
    ),
    alive: alive,
  );

  List<Object?> links() => [
    slot.outbox,
    slot.siblings,
    slot.friends,
    slot.firstContact,
    slot.media,
    slot.profilePhotos,
  ];

  test('an attach hands over every link and the sibling clock', () {
    attachAll();

    expect(links(), [outbox, siblings, friends, firstContact, media, photos]);
    expect(slot.alive, same(alive));
  });

  test('a reset takes the six links away and keeps the sibling clock', () {
    attachAll();

    slot.reset();

    expect(links(), everyElement(isNull));
    expect(slot.alive, same(alive));
  });

  test('a later attach replaces all seven, with nothing where it names '
      'nothing', () {
    attachAll();
    final next = _Outbox();

    slot.attach(BoxLinks(outbox: next), alive: null);

    expect(links(), [next, null, null, null, null, null]);
    expect(slot.alive, isNull);

    slot.attach(none, alive: alive);
    expect(links(), everyElement(isNull));
    expect(slot.alive, same(alive));
  });
}

class _Outbox implements BoxOutbox {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Siblings implements BoxSiblingLink {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Friends implements BoxFriendLink {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FirstContact implements BoxFirstContactLink {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Media implements BoxMediaFetcher {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Photos implements ProfilePhotos {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Alive implements BoxSiblingAlive {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
