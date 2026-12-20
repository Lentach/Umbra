part of '../messaging_provider.dart';

// Extension methods on MessagingProvider's own state: notifyListeners() is legitimate here.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

/// The newest of [refs] (highest counter), or null for none. Library-level
/// so the first-contact extension reads it too (an extension cannot see
/// another's statics).
ProfilePhotoRef? _newestPhoto(Iterable<ProfilePhotoRef?> refs) {
  ProfilePhotoRef? best;
  for (final ref in refs) {
    if (ref != null && (best == null || ref.rev > best.rev)) best = ref;
  }
  return best;
}

/// Profile photos over the box (decision 138). The files, references and
/// downloads are `ProfilePhotos`; the SENDING half (the own photo's change,
/// the weekly upload, the frames still owed) is [ProfileSync]; this keeps
/// its entry points and the READING half:
///
/// * A friend's frame replaces its photo only with a higher counter, only
///   for a FRIEND (never a request: decision 53), and its file is fetched
///   at once. A sibling's frame is the account's own newest photo.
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

  // ---------- Read ----------

  /// Friend [senderId]'s `profile` frame. Always finished: a frame that is
  /// not sound, or from an account that is no friend, is dropped; one that
  /// does not supersede the held reference changes nothing.
  Future<bool> _takeFriendProfile(int senderId, String plaintext) async {
    final parsed = E2eEnvelope.parseProfile(plaintext);
    if (parsed == null) {
      e2eFlowLog('BOX_ENVELOPE_UNREADABLE', {'t': E2eEnvelope.typeProfile});
      return true;
    }
    final photos = _boxLinks.profilePhotos;
    if (photos == null) return false;
    if (_boxLinks.friends?.contactOf(senderId)?.state != ContactState.friend) {
      e2eFlowLog('BOX_PROFILE_REFUSED', {'peer': senderId, 'why': 'no_friend'});
      return true;
    }
    if (await photos.takeFriend(senderId, parsed.avatar)) {
      e2eFlowLog('BOX_PROFILE_TAKEN', {
        'peer': senderId,
        'rev': parsed.avatar.rev,
      });
      _afterProfileChange();
    }
    return true;
  }

  /// A sibling's `profile` frame: the account's own newest photo (only ever
  /// read from our self-queue; the caller checks).
  Future<bool> _takeOwnProfile(String plaintext) async {
    final parsed = E2eEnvelope.parseProfile(plaintext);
    if (parsed == null) {
      e2eFlowLog('BOX_SIBLING_UNREADABLE', {'t': E2eEnvelope.typeProfile});
      return true;
    }
    final photos = _boxLinks.profilePhotos;
    if (photos == null) return false;
    if (await photos.takeSibling(parsed.avatar, madeAt: parsed.madeAt)) {
      e2eFlowLog('BOX_PROFILE_OWN_TAKEN', {'rev': parsed.avatar.rev});
      notifyListeners();
    }
    return true;
  }

  /// A friend's photo moved: the lists and the chat rows read the record
  /// again.
  void _afterProfileChange() {
    onBoxContactsChanged?.call();
    _conversationsProvider?.refreshChats();
    notifyListeners();
  }
}
