part of '../messaging_provider.dart';

// Extension methods on MessagingProvider's own state: notifyListeners() is legitimate here.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

/// The friend side of the box as the shell still holds it: the names under
/// which the box session asks [DeviceLists] and [DeviceSeals] about a friend,
/// and what a box that turned ready starts. A friend's frames are read by
/// [InboundReader].
extension MessagingBoxFriendRead on MessagingProvider {
  /// [DeviceSeals.friend], as the box's friend handoff asks it.
  Future<BoxFrame?> encryptForFriend(
    int userId,
    int deviceId,
    String json, {
    bool fresh = false,
    FriendPermit? permit,
  }) => _seals.friend(userId, deviceId, json, fresh: fresh, permit: permit);

  /// [FrameSender.permitFor] for a test that calls [encryptForFriend]
  /// itself.
  @visibleForTesting
  FriendPermit? friendPermitForTest(int userId) => _frames.permitFor(userId);

  /// [DeviceLists.friendLive], as the box's friend handoff asks it.
  Future<Set<int>?> friendLiveDevices(int userId) => _lists.friendLive(userId);

  /// [DeviceLists.cachedFriendLive], as the upgrade's quiet pass asks it.
  Future<Set<int>?> cachedFriendLiveDevices(int userId) =>
      _lists.cachedFriendLive(userId);

  /// [DeviceLists.friendSessionUsable], as the box's friend handoff asks it.
  Future<bool> friendSessionUsable(int userId, int deviceId) =>
      _lists.friendSessionUsable(userId, deviceId);

  /// [DeviceLists.friendRevoked], as the box's handoff pass asks it.
  Future<Set<int>?> friendRevokedDevices(int userId) =>
      _lists.friendRevoked(userId);

  /// [DeviceLists.ownList], as a request-queue handoff carries it.
  Future<Map<String, dynamic>?> ownDeviceList() => _lists.ownList();

  /// Whether the chat with [peerUserId] shows the "older app" notice
  /// ([DeviceLists.friendPending]).
  bool boxFriendPending(int peerUserId) => _lists.friendPending(peerUserId);

  /// This device is on the box now (its request queue was published): the
  /// decision-48 notice may show in a chat already on screen, and an
  /// absence that just ended asks a sibling to catch up (decision 102).
  void onBoxReady() {
    notifyListeners();
    kickSendPumps();
    unawaited(_catchUp.tick());
    // Decision 138: the migration and the weekly upload need a box that
    // takes an upload.
    unawaited(syncOwnPhoto());
  }
}
