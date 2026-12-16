part of '../messaging_provider.dart';

/// PR 2.1-2 commit 1 (program §2, owner decision Q4): [BoxLinkSlot] over the
/// provider's OLD seven box fields, so every reader and writer switches first
/// and the tests of commit 2 run against the old state. Deleted in commit 3,
/// when the fields move into `BoxLinkHolder`.
final class _BoxLinkAdapter implements BoxLinkSlot {
  _BoxLinkAdapter(this._p);

  final MessagingProvider _p;

  @override
  BoxOutbox? get outbox => _p.boxOutbox;

  @override
  BoxSiblingLink? get siblings => _p.boxSiblings;

  @override
  BoxFriendLink? get friends => _p.boxFriends;

  @override
  BoxFirstContactLink? get firstContact => _p.boxFirstContact;

  @override
  BoxMediaFetcher? get media => _p.boxMedia;

  @override
  ProfilePhotos? get profilePhotos => _p.profilePhotos;

  @override
  BoxSiblingAlive? get alive => _p.boxAlive;

  @override
  void attach(BoxLinks links, {BoxSiblingAlive? alive}) {
    _p
      ..boxOutbox = links.outbox
      ..boxSiblings = links.siblings
      ..boxFriends = links.friends
      ..boxFirstContact = links.firstContact
      ..boxMedia = links.media
      ..profilePhotos = links.profilePhotos
      ..boxAlive = alive;
  }

  @override
  void reset() {
    _p
      ..boxOutbox = null
      ..boxSiblings = null
      ..boxFriends = null
      ..boxFirstContact = null
      ..boxMedia = null
      ..profilePhotos = null;
  }
}
