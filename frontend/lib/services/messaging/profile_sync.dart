import 'dart:typed_data';

import '../profile/profile_photos.dart';

/// Which reset of the profile sync's RAM state the shell asks for: a fresh
/// connect and a sign-out forget the devices that took the frame and the
/// look for missing files; a reconnect, a disconnect and the dispose touch
/// nothing (a pass in flight stops on the account view's `disposed`).
enum ProfileReset { freshConnect, signOut }

/// Makes a picked image the ≤256 px JPEG that is sent
/// (`ProfilePhotoCodec.scale`); null when it is no image.
typedef ProfilePhotoScale = Future<Uint8List?> Function(Uint8List picked);

/// The SENDING half of the profile photo over the box (decision 138): the
/// own photo's change, the weekly upload, and the `profile` frames still
/// owed to friends and siblings. It never notifies: the READ half (a
/// friend's or a sibling's frame) stays with the box reader.
abstract interface class ProfileSync {
  /// Makes [picked] this account's photo and announces it;
  /// [ProfilePhotoOutcome.done] once the reference is committed.
  Future<ProfilePhotoOutcome> setOwn(Uint8List picked);

  /// Removes the photo: a cleared reference to every friend and sibling.
  Future<ProfilePhotoOutcome> removeOwn();

  /// The pass of a box (re)connect: the weekly upload, the frames still
  /// owed, the files of held references with no copy here. One at a time.
  Future<void> sync();

  /// A request or an accept is about to carry the own profile: a photo
  /// older than 7 days is made again first. Never fails the caller.
  Future<void> refreshIfStale();

  /// The scaler [setOwn] runs; a seam for tests only.
  ProfilePhotoScale get scale;
  set scale(ProfilePhotoScale scale);

  /// The shell's reset of [kind].
  void reset(ProfileReset kind);
}
