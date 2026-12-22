part of '../messaging_provider.dart';

// Extension methods on MessagingProvider's own state: notifyListeners() is legitimate here.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

/// Decisions 101 B and 103: every device sends each live own sibling a quiet
/// `alive` at most once a day when it connects; every device keeps when it
/// last heard each sibling (any authenticated frame on its self-queue); the
/// primary asks to unlink one silent for 30 days.
extension MessagingBoxAlive on MessagingProvider {
  /// [SiblingAlive.lastHeard], for the Devices screen.
  DateTime? siblingLastHeardAt(int deviceId) => _alive.lastHeard(deviceId);

  /// [SiblingAlive.toUnlink], for the chat list's line.
  SiblingToUnlink? get siblingToUnlink => _alive.toUnlink;

  /// [SiblingAlive.keep], for the chat list's line.
  Future<void> keepSibling(int deviceId) => _alive.keep(deviceId);

  DateTime? _siblingLastHeard(int deviceId) =>
      _boxLinks.alive?.heardAt(deviceId);

  /// The live own sibling this device — only when it is the account's
  /// primary — should ask to unlink now, or null. Read from the own VERIFIED
  /// list held now; a dropped list asks nothing until it is verified again.
  SiblingToUnlink? get _siblingAskedToUnlink {
    final alive = _boxLinks.alive;
    final enc = _encryptionProvider;
    final own = _account.userId;
    if (alive == null || enc == null || own == null) return null;
    if (!enc.isE2EReady || !enc.ownDeviceIdConfirmed) return null;
    final list = enc.cachedDeviceList(own);
    if (list == null || !list.enrolled) return null;
    final id = alive.unlinkDue(self: enc.ownDeviceId, live: list.liveDeviceIds);
    if (id == null) return null;
    final entry = list.devices.firstWhere((d) => d.deviceId == id);
    return (
      deviceId: id,
      name: entry.name ?? '${entry.platform} · #${entry.deviceId}',
    );
  }

  /// The user chose "Keep" for sibling [deviceId]: not asked again for
  /// [kSiblingKeepFor].
  Future<void> _keepSiblingLinked(int deviceId) async {
    final alive = _boxLinks.alive;
    if (alive == null) return;
    await alive.keep(deviceId);
    if (!_account.disposed) notifyListeners();
  }

  /// An authenticated frame from own sibling [deviceId] was read from our
  /// self-queue. A sibling the line was asking about stops being asked.
  void _heardFromSibling(int deviceId) {
    final alive = _boxLinks.alive;
    if (alive == null) return;
    final asked = _siblingAskedToUnlink?.deviceId == deviceId;
    unawaited(
      alive.heard(deviceId).then((moved) {
        if (moved && asked && !_account.disposed) notifyListeners();
      }),
    );
  }

  /// Own sibling [deviceId] sent a frame only a build that reads `relay`
  /// sends (E101b).
  void _siblingReadsRelays(int deviceId) {
    final alive = _boxLinks.alive;
    if (alive == null) return;
    if (alive.allReadRelays([deviceId])) return;
    alive.readsRelays(deviceId).ignore();
  }

  /// One pass per connect (and per own-list change): every live sibling is
  /// known, and each one owed an `alive` that has a self-queue address and a
  /// usable session gets one, quiet. Best effort: a frame not taken is owed
  /// again on the next pass. Never builds a session (E38b's rule for a box
  /// frame): a sibling with none waits for the connect's pre-build.
  Future<void> _siblingAlivePass() async {
    final alive = _boxLinks.alive;
    final outbox = _boxLinks.outbox;
    final own = _account.userId;
    final enc = _encryptionProvider;
    if (alive == null || outbox == null || own == null || enc == null) return;
    if (!alive.beginPass()) return;
    final before = _siblingAskedToUnlink;
    try {
      // This connect's own lookup, when the refresh runs one: never a second.
      try {
        await _lists.readyFor(own);
      } on Object {
        // Looked up below, or the pass ends there.
      }
      final mine = await _lists.ownLive();
      if (mine == null || _account.disposed) return;
      final siblings = {
        for (final d in mine.live)
          if (d != mine.self) d,
      };
      if (!await alive.known(siblings)) return;
      final addresses = outbox.siblingAddresses();
      final json = jsonEncode(E2eEnvelope.buildAlive());
      for (final device in alive.aliveDue(siblings)) {
        final to = addresses[device];
        if (to == null || _account.disposed) continue;
        // A paused sibling (E93a) is not read; an `alive` is never worth its
        // probe: sealing it would move that chain for nothing (2000-step cap).
        if (_frames.isPaused(own, device)) continue;
        try {
          if (!await _frames.sessionUsable(own, device)) continue;
          final frame = await _seals.own(device, json);
          if (frame == null) continue;
          final outcome = await outbox.deliver(
            to,
            frame.encode(),
            mode: BoxSendMode.quiet,
          );
          e2eFlowLog('BOX_SIBLING_ALIVE', {
            'device': device,
            'outcome': outcome.name,
          });
          _frames.noteAnswer(own, device, outcome);
          // A full queue is owed nothing more today: the pause is RAM only,
          // and a retry at every connect would seal one step each time.
          if (outcome.takenOrFull) await alive.aliveSent(device);
        } on Object catch (e) {
          e2eFlowLog('BOX_SIBLING_ALIVE_FAILED', {
            'device': device,
            'error': e.runtimeType.toString(),
          });
        }
      }
    } finally {
      alive.endPass();
      if (!_account.disposed && _siblingAskedToUnlink != before) {
        notifyListeners();
      }
    }
  }
}
