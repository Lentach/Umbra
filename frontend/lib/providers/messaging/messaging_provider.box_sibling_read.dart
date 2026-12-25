part of '../messaging_provider.dart';

/// The names under which the box session asks [DeviceSeals] and
/// [DeviceLists] about our own devices. Their frames are read by
/// [SiblingReader].
extension MessagingBoxSiblingRead on MessagingProvider {
  /// [DeviceSeals.own], as the box's sibling swap asks it.
  Future<BoxFrame?> encryptForOwnDevice(
    int deviceId,
    String json, {
    bool fresh = false,
  }) => _seals.own(deviceId, json, fresh: fresh);

  /// [DeviceLists.ownLive], as the box's rotation on revoke asks it.
  Future<({int self, Set<int> live})?> ownLiveDevices() => _lists.ownLive();
}
