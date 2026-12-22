part of '../messaging_provider.dart';

// PR 2.4-3, commit 1 (program §2 step 1): the five modules of the receive
// side's ground over the functions and fields the shell still holds. Every
// member forwards without `async`: no extra turn of the event loop. The old
// code notifies by itself, so no `changed` is raised here. Deleted in commit 3.

final class _ShellReadChains implements ReadChains {
  _ShellReadChains(this._shell);

  final MessagingProvider _shell;

  @override
  Future<T> run<T>(int sender, Future<T> Function() read) =>
      _shell._runDecryptSerialized(sender, read);

  @override
  bool get stale => _shell._boxReadStale;

  @override
  void reset(ReadReset kind) {
    if (kind == ReadReset.signOut) _shell._decryptChainBySender.clear();
    _shell._boxSessionEpoch++;
  }
}

final class _ShellArrivalAlerts implements ArrivalAlerts {
  _ShellArrivalAlerts(this._shell);

  final MessagingProvider _shell;

  @override
  void sound() => _shell._incomingSound.play().ignore();

  @override
  void nativeCard() => _shell.boxHiddenNotifier.notifyIfHidden().ignore();

  @override
  void pingArrived(int id) {
    if (_shell._pingEffectFiredIds.add(id)) _shell._showPingEffect = true;
  }

  @override
  void showPing() => _shell._showPingEffect = true;

  @override
  void clearPing() => _shell._showPingEffect = false;

  @override
  bool get pingShowing => _shell._showPingEffect;

  @override
  void reset(AlertReset kind) {
    if (kind == AlertReset.signOut) _shell._showPingEffect = false;
    _shell._pingEffectFiredIds.clear();
  }

  @override
  void dispose() => _shell._incomingSound.dispose();
}

final class _ShellForeignHolds implements ForeignHolds {
  _ShellForeignHolds(this._shell);

  final MessagingProvider _shell;

  @override
  final ShellNotice changed = ShellNotice();

  @override
  bool settle(MessageModel msg) => _shell._settleHeld(msg);

  @override
  Future<bool> hold(
    MessageModel msg,
    ContactRecord? peer, {
    required bool remint,
    required DateTime receivedAt,
  }) => _shell._holdForeign(
    msg,
    _shell._encryptionProvider!,
    peer,
    remint: remint,
    receivedAt: receivedAt,
  );

  @override
  Future<bool> holdBehind(MessageModel msg, ContactRecord? peer) =>
      _shell._holdBehindForeignFrame(msg, peer);

  @override
  void opened(int id) => _shell._boxHeld.remove(id);

  @override
  void end(int peer) => _shell._clearCalmHold(peer);

  @override
  CalmHoldState? stateOf(int peer) => _shell._calmHolds[peer]?.state;

  @override
  Future<void> confirm(int peer) => _shell._confirmCalmHold(peer);

  @override
  void reset(HoldReset kind) {
    _shell._boxHeld.clear();
    _shell._calmHolds.clear();
  }
}

final class _ShellSiblingRelay implements SiblingRelay {
  _ShellSiblingRelay(this._shell);

  final MessagingProvider _shell;

  @override
  void noteFriend(int user, int device, {required bool relays}) =>
      _shell._noteFriendRelays(user, device, relays: relays);

  @override
  void noteFriendIn(int user, int device, String plaintext) =>
      _shell._noteFriendRelaysIn(user, device, plaintext);

  @override
  void message(MessageModel msg, E2eEnvelopeFields parsed, String plaintext) =>
      _shell._relayFriendFrame(msg, parsed, plaintext);

  @override
  void action(MessageModel msg, E2eEnvelopeFields parsed, String plaintext) =>
      _shell._relayFriendAction(msg, parsed, plaintext);
}

final class _ShellSiblingAlive implements SiblingAlive {
  _ShellSiblingAlive(this._shell);

  final MessagingProvider _shell;

  @override
  final ShellNotice changed = ShellNotice();

  @override
  DateTime? lastHeard(int device) => _shell._siblingLastHeard(device);

  @override
  SiblingToUnlink? get toUnlink => _shell._siblingAskedToUnlink;

  @override
  Future<void> keep(int device) => _shell._keepSiblingLinked(device);

  @override
  void heard(int device) => _shell._heardFromSibling(device);

  @override
  void readsRelays(int device) => _shell._siblingReadsRelays(device);

  @override
  Future<void> pass() => _shell._siblingAlivePass();
}
