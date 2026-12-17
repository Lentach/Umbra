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
  BoxLinks _links = const BoxLinks();
  BoxSiblingAlive? _alive;

  @override
  BoxOutbox? get outbox => _links.outbox;

  @override
  BoxSiblingLink? get siblings => _links.siblings;

  @override
  BoxFriendLink? get friends => _links.friends;

  @override
  BoxFirstContactLink? get firstContact => _links.firstContact;

  @override
  BoxMediaFetcher? get media => _links.media;

  @override
  ProfilePhotos? get profilePhotos => _links.profilePhotos;

  @override
  BoxSiblingAlive? get alive => _alive;

  @override
  void attach(BoxLinks links, {required BoxSiblingAlive? alive}) {
    _links = links;
    _alive = alive;
  }

  @override
  void reset() {
    _links = const BoxLinks();
  }
}
