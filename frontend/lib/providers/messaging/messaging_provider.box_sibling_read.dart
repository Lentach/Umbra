part of '../messaging_provider.dart';

/// The sibling side of the box read as the shell still holds it: the end of
/// a sibling's delivery ([SiblingReader] reads it), and the names under which
/// the box session asks [DeviceSeals] and [DeviceLists] about our own
/// devices.
extension MessagingBoxSiblingRead on MessagingProvider {
  /// Reads a delivery from sibling [BoxInboxEntry.senderDeviceId]
  /// ([SiblingReader.read]). Same contract as [MessagingBox.consumeBoxEntry].
  Future<bool> _consumeSiblingBox(BoxInboxEntry entry, String signal) async =>
      _endRead(
        entry.localId,
        finished: await _siblingReader.read(entry, signal),
      );

  /// [DeviceSeals.own], as the box's sibling swap asks it.
  Future<BoxFrame?> encryptForOwnDevice(
    int deviceId,
    String json, {
    bool fresh = false,
  }) => _seals.own(deviceId, json, fresh: fresh);

  /// [DeviceLists.ownLive], as the box's rotation on revoke asks it.
  Future<({int self, Set<int> live})?> ownLiveDevices() => _lists.ownLive();
}
