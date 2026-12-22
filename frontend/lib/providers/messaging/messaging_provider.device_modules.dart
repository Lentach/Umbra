part of '../messaging_provider.dart';

/// [DeviceLists] over the fields and functions the shell still holds. Every
/// member forwards without `async`: no extra turn of the event loop.
final class _ShellDeviceLists implements DeviceLists {
  _ShellDeviceLists(this._shell);

  final MessagingProvider _shell;

  @override
  final ShellNotice ready = ShellNotice();

  @override
  final ShellNotice refreshed = ShellNotice();

  @override
  Future<void>? readyFor(int userId) => _shell._boxLists.readyFor(userId);

  @override
  void refresh() {
    _shell._boxLists.refresh();
    refreshed.raise();
  }

  @override
  void invalidate(int user) => _shell._boxLists.invalidate(user);

  @override
  Future<OriginVerdict> judgeOrigin(MessageModel m) => _shell._judgeOrigin(m);

  @override
  Future<bool> friendDeviceIsLive(int user, int device) =>
      _shell._friendDeviceIsLive(user, device);

  @override
  Future<bool> adoptCarried(int user, Object? json) =>
      _shell._adoptCarriedList(user, json);

  @override
  void heardClaim(int sender, Object? rawClaim, {required int boxDevice}) =>
      _shell._evaluateSenderListInfo(sender, rawClaim, boxDevice: boxDevice);

  @override
  bool isBoxOnly(int peer) => _shell._boxOnlyPeer(peer);

  @override
  bool friendPending(int peer) => _shell.boxFriendPending(peer);

  @override
  Future<({int self, Set<int> live})?> ownLive() => _shell.ownLiveDevices();

  @override
  Future<Set<int>?> friendLive(int user) => _shell.friendLiveDevices(user);

  @override
  Future<Set<int>?> cachedFriendLive(int user) =>
      _shell.cachedFriendLiveDevices(user);

  @override
  Future<bool> friendSessionUsable(int user, int device) =>
      _shell.friendSessionUsable(user, device);

  @override
  Future<Set<int>?> friendRevoked(int user) =>
      _shell.friendRevokedDevices(user);

  @override
  Future<Map<String, dynamic>?> ownList() => _shell.ownDeviceList();

  @override
  void reset(ListReset kind) {
    _shell._boxLists.reset();
    switch (kind) {
      case ListReset.freshConnect:
      case ListReset.signOut:
        _shell._staleViewsAnswered.clear();
      case ListReset.reconnect:
      case ListReset.dispose:
        break;
    }
  }
}

/// [DeviceSeals] over the functions the shell still holds, forwarded without
/// `async`.
final class _ShellDeviceSeals implements DeviceSeals {
  _ShellDeviceSeals(this._shell);

  final MessagingProvider _shell;

  @override
  Future<BoxFrame?> own(int device, String json, {bool fresh = false}) =>
      _shell.encryptForOwnDevice(device, json, fresh: fresh);

  @override
  Future<BoxFrame?> friend(
    int user,
    int device,
    String json, {
    bool fresh = false,
    FriendPermit? permit,
  }) => _shell.encryptForFriend(
    user,
    device,
    json,
    fresh: fresh,
    permit: permit,
  );

  @override
  Future<({BoxFrame? frame, FriendPermit? permit})> friendAt(
    int user,
    int device,
    ContactOutbound to,
    String json, {
    bool exemptJournal = false,
  }) => _shell._sealFriend(
    user,
    device,
    to,
    json,
    exemptJournal: exemptJournal,
  );
}
