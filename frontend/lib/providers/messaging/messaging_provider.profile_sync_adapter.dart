part of '../messaging_provider.dart';

/// PR 2.2-3, commit 1 (program §2 step 1): [ProfileSync] over the sending
/// half of the old profile code ([MessagingProfile]) and the fields that
/// still live in this class. Every member is a plain call of the old code,
/// never `async` around it; [reset] is the two writes of `onConnect(false)`
/// and `clearAll`, verbatim on the old fields. Deleted in commit 3, when the
/// code moves into the module.
final class _ProfileSyncAdapter implements ProfileSync {
  _ProfileSyncAdapter(this._p);

  final MessagingProvider _p;

  @override
  Future<ProfilePhotoOutcome> setOwn(Uint8List picked) =>
      _p.setOwnProfilePhoto(picked);

  @override
  Future<ProfilePhotoOutcome> removeOwn() => _p.removeOwnProfilePhoto();

  @override
  Future<void> sync() => _p.syncOwnPhoto();

  @override
  Future<void> refreshIfStale() => _p._refreshOwnPhotoIfStale();

  @override
  ProfilePhotoScale get scale => _p.profilePhotoScaler;

  @override
  set scale(ProfilePhotoScale scale) => _p.profilePhotoScaler = scale;

  @override
  void reset(ProfileReset kind) {
    switch (kind) {
      case ProfileReset.freshConnect:
      case ProfileReset.signOut:
        _p._profileSent.clear();
        _p._profileFilesChecked = false;
    }
  }
}
