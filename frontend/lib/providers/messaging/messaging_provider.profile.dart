part of '../messaging_provider.dart';

// Extension methods on MessagingProvider's own state: notifyListeners() is legitimate here.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

/// Profile photos over the box (decision 138). The files, references and
/// downloads are `ProfilePhotos`; sending and reading are [ProfileSync]; this
/// keeps the entry points and what a friend's new photo makes the shell do.
extension MessagingProfile on MessagingProvider {
  // ---------- Change (the user card) and connect ----------

  /// Makes [picked] — the bytes of whatever image the user chose — this
  /// account's photo and tells every friend and sibling
  /// ([ProfileSync.setOwn]).
  Future<ProfilePhotoOutcome> setOwnProfilePhoto(Uint8List picked) =>
      _profile.setOwn(picked);

  /// Removes the photo: a cleared reference to every friend and sibling
  /// ([ProfileSync.removeOwn]).
  Future<ProfilePhotoOutcome> removeOwnProfilePhoto() => _profile.removeOwn();

  /// One pass per box (re)connect: the weekly upload, the frames a change
  /// still owes, the files of references held with no copy here
  /// ([ProfileSync.sync]).
  Future<void> syncOwnPhoto() => _profile.sync();

  /// A friend's photo moved ([ProfileSync.friendPhotoChanged]): the lists and
  /// the chat rows read the record again.
  void _afterProfileChange() {
    onBoxContactsChanged?.call();
    _conversationsProvider?.refreshChats();
    notifyListeners();
  }
}
