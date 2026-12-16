import '../box/box_first_contact.dart';
import '../box/box_friends.dart';
import '../box/box_media_fetcher.dart';
import '../box/box_outbox.dart';
import '../box/box_sibling_alive.dart';
import '../box/box_siblings.dart';
import '../profile/profile_photos.dart';
import 'box_link_slot.dart';

/// The signed-in account's box links (plan appendix B): written only by
/// [attach] and [reset], which `ConnectionProvider` calls; read by the
/// messaging code through [BoxLinkSource]. No dependencies, no notifier.
final class BoxLinkHolder implements BoxLinkSlot {
  BoxOutbox? _outbox;
  BoxSiblingLink? _siblings;
  BoxFriendLink? _friends;
  BoxFirstContactLink? _firstContact;
  BoxMediaFetcher? _media;
  ProfilePhotos? _profilePhotos;
  BoxSiblingAlive? _alive;

  @override
  BoxOutbox? get outbox => _outbox;

  @override
  BoxSiblingLink? get siblings => _siblings;

  @override
  BoxFriendLink? get friends => _friends;

  @override
  BoxFirstContactLink? get firstContact => _firstContact;

  @override
  BoxMediaFetcher? get media => _media;

  @override
  ProfilePhotos? get profilePhotos => _profilePhotos;

  @override
  BoxSiblingAlive? get alive => _alive;

  @override
  void attach(BoxLinks links, {BoxSiblingAlive? alive}) {
    _outbox = links.outbox;
    _siblings = links.siblings;
    _friends = links.friends;
    _firstContact = links.firstContact;
    _media = links.media;
    _profilePhotos = links.profilePhotos;
    _alive = alive;
  }

  @override
  void reset() {
    _outbox = null;
    _siblings = null;
    _friends = null;
    _firstContact = null;
    _media = null;
    _profilePhotos = null;
  }
}
