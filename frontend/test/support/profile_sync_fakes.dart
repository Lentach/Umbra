import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/models/profile_photo.dart';
import 'package:fireplace/services/box/box_frame.dart';
import 'package:fireplace/services/box/box_friend_gate.dart';
import 'package:fireplace/services/box/box_media_fetcher.dart';
import 'package:fireplace/services/box/box_media_store.dart';
import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/messaging/account_scope.dart';
import 'package:fireplace/services/messaging/frame_sender.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:fireplace/services/profile/profile_photo_cache.dart';
import 'package:fireplace/services/profile/profile_photos.dart';
import 'package:fireplace/utils/e2e_envelope.dart';

import 'box_send_fakes.dart';
import 'profile_photo_fakes.dart';

// The fakes the profile sync's module and shell tests share (PR 2.2-3). This
// file never imports `MessagingProvider` (program doc §3.1).

/// The box as `BoxSession` lets a profile frame out: a friend's frame goes
/// under a permit while the gate is open ([gateClosed]); a sibling's (no
/// permit) is never gated. Each hand-over is kept with whether it carried a
/// permit.
class ProfileBox extends ScriptedSendOutbox implements BoxFriendGateOutbox {
  bool gateClosed = false;

  /// Every frame handed over, as (device, under a permit).
  final List<(int, bool)> handed = [];

  @override
  FriendPermit? permitFor(
    int friend, {
    Iterable<ContactOutbound> to = const [],
    bool goodbye = false,
  }) => gateClosed ? null : FriendPermit.ungated(friend);

  @override
  Future<BoxSendOutcome> deliverFriend(
    ContactOutbound to,
    Uint8List body, {
    BoxSendMode? mode,
    FriendPermit? permit,
  }) async {
    handed.add((to.peerDeviceId, permit != null));
    if (permit != null && gateClosed) return BoxSendOutcome.failed;
    return deliver(to, body, mode: mode);
  }

  @override
  Future<BoxResult<BoxMediaRef>> uploadMediaFriend(
    ContactOutbound to,
    Uint8List framed, {
    FriendPermit? permit,
  }) => uploadMedia(to, framed);
}

/// [ScriptedSendEncryption] on a device whose id the server confirmed: the
/// own live devices are known.
class ProfileEncryption extends ScriptedSendEncryption {
  ProfileEncryption(super.store);

  @override
  bool get ownDeviceIdConfirmed => true;
}

/// [ProfilePhotos] that counts the look for missing files, and whose
/// refresh can be made to throw.
class CountingPhotos extends ProfilePhotos {
  CountingPhotos({
    required super.store,
    required super.outbox,
    required super.media,
    super.cache,
    super.crypto,
    super.now,
  });

  int fetchMissingCalls = 0;

  /// When set, every [refreshIfDue] throws it.
  Object? refreshError;

  @override
  Future<void> fetchMissing() {
    fetchMissingCalls++;
    return super.fetchMissing();
  }

  @override
  Future<ProfilePhotoOutcome?> refreshIfDue() {
    final error = refreshError;
    if (error != null) return Future.error(error);
    return super.refreshIfDue();
  }
}

/// The device seals and the own live devices as the profile sync is handed
/// them (`DeviceSeals.own` and `friendAt`, `DeviceLists.ownLive`), over the same
/// account, Signal port and frame sender: a sibling's frame only to a live
/// own device that is not this one, a friend's only under a permit and to a
/// device its verified list names live.
class ProfileSeals {
  ProfileSeals({
    required this.account,
    required this.signal,
    required this.frames,
  });

  final AccountView account;
  final SignalPort signal;
  final FrameSender frames;

  /// `DeviceSeals.own`.
  Future<BoxFrame?> own(int device, String json, {bool fresh = false}) async {
    final self = account.userId;
    if (self == null || !signal.isE2EReady) return null;
    final list = signal.cachedDeviceList(self);
    if (device == signal.ownDeviceId ||
        list == null ||
        !list.isLiveDevice(device)) {
      return null;
    }
    return BoxFrame.fromSignalCiphertext(
      await signal.encrypt(self, json, deviceId: device),
      senderDeviceId: signal.ownDeviceId,
    );
  }

  /// `DeviceLists.ownLive`.
  Future<({int self, Set<int> live})?> ownDevices() async {
    final self = account.userId;
    if (self == null || !signal.isE2EReady || !signal.ownDeviceIdConfirmed) {
      return null;
    }
    final list = signal.cachedDeviceList(self);
    if (list == null) return null;
    return (self: signal.ownDeviceId, live: list.liveDeviceIds.toSet());
  }

  /// `DeviceSeals.friendAt`.
  Future<({BoxFrame? frame, FriendPermit? permit})> friend(
    int user,
    int device,
    ContactOutbound to,
    String json,
  ) async {
    final permit = frames.permitFor(user, to: [to]);
    if (permit == null) return (frame: null, permit: null);
    if (!(signal.cachedDeviceList(user)?.isLiveDevice(device) ?? false)) {
      return (frame: null, permit: permit);
    }
    final frame = BoxFrame.fromSignalCiphertext(
      await signal.encrypt(
        user,
        E2eEnvelope.toFriend(json, relays: frames.vouchesRelay),
        deviceId: device,
      ),
      senderDeviceId: signal.ownDeviceId,
    );
    return (frame: frame, permit: permit);
  }
}

/// The profile reference a frame the box took carries; null for any other
/// envelope.
ProfilePhotoRef? profileRefOf(BoxFrame frame) =>
    E2eEnvelope.parseProfile(utf8.decode(frame.signal))?.avatar;

/// A self-queue for the account's own uploads.
ContactQueue profileSelfQueue() => ContactQueue(
  rid: boxB64(Uint8List(32)..fillRange(0, 32, 0x10)),
  sid: boxB64(Uint8List(32)..fillRange(0, 32, 0x11)),
  nid: boxB64(Uint8List(16)..fillRange(0, 16, 0x12)),
  authPriv: boxB64(Uint8List(64)..fillRange(0, 64, 0x13)),
  sealPriv: boxB64(Uint8List(32)..fillRange(0, 32, 0x14)),
  sealPub: boxB64(Uint8List(32)..fillRange(0, 32, 0x15)),
);

/// The account's photos over [store] (its self-queue claimed) and [outbox],
/// with a media crypto that needs no native library; [now] is the clock the
/// photos are stamped with.
Future<CountingPhotos> profilePhotosOver(
  ContactStore store,
  BoxOutbox outbox, {
  DateTime Function()? now,
}) async {
  await store.claimSelfQueue(profileSelfQueue());
  final crypto = TagMediaCrypto();
  return CountingPhotos(
    store: store,
    outbox: outbox,
    media: BoxMediaFetcher(
      store: MemoryBoxMediaStore(),
      download: outbox.downloadMedia,
    ),
    cache: ProfilePhotoCache(crypto: crypto),
    crypto: crypto,
    now: now,
  );
}
