import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../utils/e2e_envelope.dart';
import '../box/box_frame.dart';
import '../box/box_friend_gate.dart';
import '../box/box_outbox.dart';
import '../box/box_siblings.dart';
import '../box/box_wire.dart';
import '../contacts/contact_record.dart';
import '../profile/profile_photo_codec.dart';
import '../profile/profile_photos.dart';
import 'account_scope.dart';
import 'box_link_slot.dart';
import 'flow_log.dart';
import 'frame_sender.dart';
import 'shell_notice.dart';
import 'signal_port.dart';

/// Which reset of the profile sync's RAM state the shell asks for: a fresh
/// connect and a sign-out forget the devices that took the frame and the
/// look for missing files; a reconnect, a disconnect and the dispose touch
/// nothing (a pass in flight stops on the account view's `disposed`).
enum ProfileReset { freshConnect, signOut }

/// Makes a picked image the ≤256 px JPEG that is sent
/// ([ProfilePhotoCodec.scale]); null when it is no image.
typedef ProfilePhotoScale = Future<Uint8List?> Function(Uint8List picked);

/// Seals [json] for [device] of friend [user] at [to]: a permit taken from
/// the box's gate FIRST, then the Signal message under it; no frame (and no
/// permit) while the gate is closed (`DeviceSeals.friendAt`).
typedef FriendSeal =
    Future<({BoxFrame? frame, FriendPermit? permit})> Function(
      int user,
      int device,
      ContactOutbound to,
      String json,
    );

/// The profile photo over the box (decision 138). The SENDING half: the own
/// photo's change, the weekly upload, and the `profile` frames still owed to
/// friends and siblings. The READING half: a friend's frame replaces its
/// photo only with a higher counter and only for a FRIEND (never a request:
/// decision 53); a sibling's frame is the account's own newest photo.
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

  /// Friend [senderId]'s `profile` frame. Always finished once the photos are
  /// there: a frame that is not sound, or from an account that is no friend,
  /// is dropped; one that does not supersede the held reference changes
  /// nothing.
  Future<bool> takeFriend(int senderId, String plaintext);

  /// A sibling's `profile` frame: the account's own newest photo (only ever
  /// read from our self-queue; the caller checks).
  Future<bool> takeOwn(String plaintext);

  /// A friend's photo moved: the lists and the chat rows read the record
  /// again.
  ShellNotice get friendPhotoChanged;

  /// The account's own photo moved on another of its devices.
  ShellNotice get ownPhotoChanged;

  /// The shell's reset of [kind].
  void reset(ProfileReset kind);
}

/// [ProfileSync] over the account's box links ([BoxLinkSource]: the
/// photos and the outbox) and the frame sender's sessions and pause.
///
/// * A change of the own photo — and a photo whose upload is 7 days old — is
///   one quiet `{t: 'profile', av}` frame to every live device of every
///   friend this device holds an address for and to every live sibling
///   (the fan-out of `announceOwnList`, E50d). A frame is sealed only to a
///   device this device already has a session with and that is not paused
///   (decision 38, E93a): a photo is never worth a pre-key fetch, and a
///   device not reached is owed the frame until a connect finds it taken.
/// * What it seals with is handed to it ([OwnDeviceEncrypt],
///   [OwnLiveDevices], [FriendSeal]): the device seals and the device lists.
final class BoxProfileSync implements ProfileSync {
  BoxProfileSync({
    required AccountView account,
    required SignalPort signal,
    required BoxLinkSource box,
    required FrameSender frames,
    required OwnDeviceEncrypt sealOwn,
    required OwnLiveDevices ownDevices,
    required FriendSeal sealFriend,
    this.scale = ProfilePhotoCodec.scale,
  }) : _account = account,
       _signal = signal,
       _box = box,
       _frames = frames,
       _sealOwn = sealOwn,
       _ownDevices = ownDevices,
       _sealFriend = sealFriend;

  final AccountView _account;
  final SignalPort _signal;
  final BoxLinkSource _box;
  final FrameSender _frames;
  final OwnDeviceEncrypt _sealOwn;
  final OwnLiveDevices _ownDevices;
  final FriendSeal _sealFriend;

  /// Makes a picked image the ≤256 px JPEG that is sent
  /// ([ProfilePhotoCodec.scale]). A seam for tests only: the platform image
  /// codec is the production one.
  @override
  ProfilePhotoScale scale;

  /// One announcement of the own photo runs at a time ([_announce]); a
  /// change landing meanwhile asks for another pass.
  bool _announcing = false;
  bool _announceAgain = false;

  /// A connect's weekly / owed-frame pass runs ([sync]).
  bool _syncing = false;
  bool _syncAgain = false;

  /// The held references' missing files were looked for this process.
  bool _filesChecked = false;

  /// `user:device:rev` of every profile frame a device's box took in this
  /// process: one that cannot be reached must not cost the others a frame
  /// per retry (as `announceOwnList` keeps `_announced`).
  final Set<String> _sent = {};

  // ---------- Change (the user card) ----------

  /// Makes [picked] — the bytes of whatever image the user chose — this
  /// account's photo: scaled to ≤256×256 JPEG, encrypted, uploaded once, and
  /// told to every friend and sibling. [ProfilePhotoOutcome.done] once the
  /// reference is committed; the frames then go on their own.
  @override
  Future<ProfilePhotoOutcome> setOwn(Uint8List picked) async {
    final photos = _box.profilePhotos;
    if (photos == null) return ProfilePhotoOutcome.noRoute;
    final jpeg = await scale(picked);
    if (jpeg == null) return ProfilePhotoOutcome.unreadable;
    final outcome = await photos.setOwn(jpeg);
    if (outcome == ProfilePhotoOutcome.done) unawaited(_announce());
    return outcome;
  }

  /// Removes the photo: a cleared reference to every friend and sibling.
  @override
  Future<ProfilePhotoOutcome> removeOwn() async {
    final photos = _box.profilePhotos;
    if (photos == null) return ProfilePhotoOutcome.noRoute;
    final outcome = await photos.clearOwn();
    if (outcome == ProfilePhotoOutcome.done) unawaited(_announce());
    return outcome;
  }

  // ---------- Connect: the weekly upload, frames still owed ----------

  /// One pass per box (re)connect, cheap when there is nothing to do:
  ///  1. the WEEKLY upload — a photo made more than 7 days ago is made
  ///     again (the box keeps a file 14, D8) and announced;
  ///  2. the frames a change still owes;
  ///  3. the files of references held with no copy here.
  /// At most one runs at a time; a request that lands meanwhile — the next
  /// friend's session came up, the box published — asks for one more pass.
  @override
  Future<void> sync() async {
    final photos = _box.profilePhotos;
    if (photos == null || !_signal.isE2EReady || _account.disposed) return;
    if (_syncing) {
      _syncAgain = true;
      return;
    }
    _syncing = true;
    try {
      do {
        _syncAgain = false;
        await _syncOnce(photos);
      } while (_syncAgain && !_account.disposed);
    } on Object catch (e) {
      e2eFlowLog('PROFILE_SYNC_FAILED', {'error': e.runtimeType.toString()});
    } finally {
      _syncing = false;
    }
  }

  Future<void> _syncOnce(ProfilePhotos photos) async {
    final refreshed = await photos.refreshIfDue();
    if (refreshed != null) {
      e2eFlowLog('PROFILE_PHOTO_REFRESHED', {'outcome': refreshed.name});
    }
    if (photos.ownPending) await _announce();
    if (!_filesChecked) {
      _filesChecked = true;
      unawaited(photos.fetchMissing());
    }
  }

  /// A request or an accept is about to carry the own profile: a photo whose
  /// upload is older than 7 days is made again first (decision 138), so the
  /// `av` it carries names a file the box still holds. Never fails the
  /// caller; when it cannot refresh the old reference rides.
  @override
  Future<void> refreshIfStale() async {
    final photos = _box.profilePhotos;
    if (photos == null) return;
    try {
      if (await photos.refreshIfDue() == ProfilePhotoOutcome.done) {
        unawaited(_announce());
      }
    } on Object {
      // The old reference rides.
    }
  }

  // ---------- Announce ----------

  /// Sends the own reference to every friend device and sibling that has not
  /// taken it yet, and clears the debt once every live one has. One pass at
  /// a time: a change that lands meanwhile asks for another.
  Future<void> _announce() async {
    if (_announcing) {
      _announceAgain = true;
      return;
    }
    _announcing = true;
    try {
      do {
        _announceAgain = false;
        await _announceOnce();
      } while (_announceAgain && !_account.disposed);
    } on Object catch (e) {
      e2eFlowLog('PROFILE_ANNOUNCE_FAILED', {
        'error': e.runtimeType.toString(),
      });
    } finally {
      _announcing = false;
    }
  }

  /// A reference nobody could be told of for this long is let go: a cleared
  /// one has no weekly upload to supersede it, and a device that has not
  /// read its queue in two weeks learns the photo from the next re-send.
  static const Duration _owedFor = Duration(days: 14);

  Future<void> _announceOnce() async {
    final photos = _box.profilePhotos;
    final ref = photos?.own;
    if (photos == null || ref == null || !photos.ownPending) return;
    final made = ref.uploadedAt;
    if (made != null && DateTime.now().difference(made) > _owedFor) {
      await photos.markAnnounced(ref);
      return;
    }
    final json = jsonEncode(E2eEnvelope.buildProfile(ref));
    if (await _fanOut(json, ref.rev)) await photos.markAnnounced(ref);
  }

  /// [json] to every live sibling and every live device of every friend with
  /// a box address, quiet. True when every one of them took it (or took it
  /// earlier in this process); false leaves the debt for the next connect.
  Future<bool> _fanOut(String json, int rev) async {
    final outbox = _box.outbox;
    final own = _account.userId;
    if (outbox == null || own == null || !_signal.isE2EReady) {
      return false;
    }
    var all = true;

    // Our own other devices: the account's newest photo, one copy each.
    final mine = await _ownDevices();
    if (mine == null) {
      all = false;
    } else {
      final addresses = outbox.siblingAddresses();
      for (final device in mine.live) {
        if (device == mine.self) continue;
        final to = addresses[device];
        if (to == null) {
          all = false;
          continue;
        }
        if (!await _sendFrame(
          outbox: outbox,
          user: own,
          to: to,
          rev: rev,
          json: json,
          sibling: true,
        )) {
          all = false;
        }
      }
    }

    // Every friend with a route, on the lists this connect verified: a frame
    // never times a lookup (decision 21).
    for (final peer in outbox.coveredPeers().toList()) {
      if (_account.disposed) return false;
      final live = _signal.cachedDeviceList(peer)?.liveDeviceIds.toSet();
      if (live == null) {
        all = false;
        continue;
      }
      for (final MapEntry(key: device, value: to)
          in outbox.addressesFor(peer).entries) {
        // A device the verified list does not name live is no one to tell.
        if (!live.contains(device)) continue;
        if (!await _sendFrame(
          outbox: outbox,
          user: peer,
          to: to,
          rev: rev,
          json: json,
        )) {
          all = false;
        }
      }
    }
    e2eFlowLog('PROFILE_ANNOUNCED', {'rev': rev, 'all': all});
    return all;
  }

  /// One profile frame to [to] (device of [user]). True when this device's
  /// box took it, now or earlier in this process.
  Future<bool> _sendFrame({
    required BoxOutbox outbox,
    required int user,
    required ContactOutbound to,
    required int rev,
    required String json,
    bool sibling = false,
  }) async {
    final device = to.peerDeviceId;
    final key = '$user:$device:$rev';
    if (_sent.contains(key)) return true;
    void skipped(String why) =>
        e2eFlowLog('PROFILE_FRAME_SKIPPED', {'why': why});
    try {
      // Never builds a session (E38b) and never seals to a full queue
      // (E93a): a device that is not ready is owed the frame, not probed.
      if (!await _frames.sessionUsable(user, device)) {
        skipped('no_session');
        return false;
      }
      if (_frames.isPaused(user, device)) {
        skipped('paused');
        return false;
      }
      // The gate is asked BEFORE the sent mark below: a refused frame stays
      // owed, never marked sent.
      // A sibling's frame is sealed by the sibling path and never gated.
      final sealed = sibling
          ? (frame: await _sealOwn(device, json), permit: null)
          : await _sealFriend(user, device, to, json);
      final frame = sealed.frame;
      if (frame == null || frame.signal.length > BoxFrame.maxSignalBytes) {
        skipped('seal');
        return false;
      }
      final outcome = await _frames.deliverUnder(
        outbox,
        to,
        frame.encode(),
        mode: BoxSendMode.quiet,
        permit: sealed.permit,
      );
      _frames.noteAnswer(user, device, outcome);
      if (outcome != BoxSendOutcome.taken) return false;
      _sent.add(key);
      return true;
    } on Object catch (e) {
      skipped(e.runtimeType.toString());
      return false;
    }
  }

  // ---------- Read ----------

  @override
  final ShellNotice friendPhotoChanged = ShellNotice();

  @override
  final ShellNotice ownPhotoChanged = ShellNotice();

  @override
  Future<bool> takeFriend(int senderId, String plaintext) async {
    final parsed = E2eEnvelope.parseProfile(plaintext);
    if (parsed == null) {
      e2eFlowLog('BOX_ENVELOPE_UNREADABLE', {'t': E2eEnvelope.typeProfile});
      return true;
    }
    final photos = _box.profilePhotos;
    if (photos == null) return false;
    if (_box.friends?.contactOf(senderId)?.state != ContactState.friend) {
      e2eFlowLog('BOX_PROFILE_REFUSED', {'peer': senderId, 'why': 'no_friend'});
      return true;
    }
    if (await photos.takeFriend(senderId, parsed.avatar)) {
      e2eFlowLog('BOX_PROFILE_TAKEN', {
        'peer': senderId,
        'rev': parsed.avatar.rev,
      });
      friendPhotoChanged.raise();
    }
    return true;
  }

  @override
  Future<bool> takeOwn(String plaintext) async {
    final parsed = E2eEnvelope.parseProfile(plaintext);
    if (parsed == null) {
      e2eFlowLog('BOX_SIBLING_UNREADABLE', {'t': E2eEnvelope.typeProfile});
      return true;
    }
    final photos = _box.profilePhotos;
    if (photos == null) return false;
    if (await photos.takeSibling(parsed.avatar, madeAt: parsed.madeAt)) {
      e2eFlowLog('BOX_PROFILE_OWN_TAKEN', {'rev': parsed.avatar.rev});
      ownPhotoChanged.raise();
    }
    return true;
  }

  /// RAM only: a fresh connect and a sign-out forget which devices took the
  /// frame and the look for missing files. The four run flags are released
  /// only by their own pass; [scale] is never reset.
  @override
  void reset(ProfileReset kind) {
    switch (kind) {
      case ProfileReset.freshConnect:
      case ProfileReset.signOut:
        _sent.clear();
        _filesChecked = false;
    }
  }
}
