import 'package:fireplace/services/box/box_first_contact.dart';
import 'package:fireplace/services/box/box_friends.dart';
import 'package:fireplace/services/box/box_media_fetcher.dart';
import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_sibling_alive.dart';
import 'package:fireplace/services/box/box_siblings.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/profile/profile_photos.dart';

/// A test's box wiring: the links given replace the ones attached now, the
/// others stay, as the tests set the provider's box fields one by one before
/// PR 2.1-2 moved them into [BoxLinkSlot]. Goes through [BoxLinkSlot.attach]
/// like the app's wiring.
extension BoxLinkTestWiring on BoxLinkSlot {
  void wire({
    BoxOutbox? outbox,
    BoxSiblingLink? siblings,
    BoxFriendLink? friends,
    BoxFirstContactLink? firstContact,
    BoxMediaFetcher? media,
    ProfilePhotos? profilePhotos,
    BoxSiblingAlive? alive,
  }) => attach(
    BoxLinks(
      outbox: outbox ?? this.outbox,
      siblings: siblings ?? this.siblings,
      friends: friends ?? this.friends,
      firstContact: firstContact ?? this.firstContact,
      media: media ?? this.media,
      profilePhotos: profilePhotos ?? this.profilePhotos,
    ),
    alive: alive ?? this.alive,
  );
}
