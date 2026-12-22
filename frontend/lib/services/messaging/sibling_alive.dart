import 'dart:async';
import 'dart:convert';

import '../../utils/e2e_envelope.dart';
import '../box/box_wire.dart';
import 'account_scope.dart';
import 'box_link_slot.dart';
import 'device_lists.dart';
import 'device_seals.dart';
import 'flow_log.dart';
import 'frame_sender.dart';
import 'shell_notice.dart';
import 'signal_port.dart';

/// A sibling the primary asks to unlink (decision 101 B), named as the
/// Devices screen names it.
typedef SiblingToUnlink = ({int deviceId, String name});

/// Decisions 101 B and 103: every device sends each live own sibling a quiet
/// `alive` at most once a day when it connects; every device keeps when it
/// last heard each sibling (any authenticated frame on its self-queue); the
/// primary asks to unlink one silent for 30 days.
abstract interface class SiblingAlive {
  /// The shell must notify now: whom the unlink line asks about changed.
  ShellNotice get changed;

  /// When own sibling [device] was last heard on this device's self-queue, or
  /// first known on this install; null when unknown or the store is shut.
  DateTime? lastHeard(int device);

  /// The live own sibling this device — only when it is the account's
  /// primary — should ask to unlink now, or null. Read from the own VERIFIED
  /// list held now; a dropped list asks nothing until it is verified again.
  SiblingToUnlink? get toUnlink;

  /// The person chose "Keep" for sibling [device]: not asked again for
  /// `kSiblingKeepFor`.
  Future<void> keep(int device);

  /// An authenticated frame from own sibling [device] was read from our
  /// self-queue. A sibling the line was asking about stops being asked.
  void heard(int device);

  /// Own sibling [device] sent a frame only a build that reads `relay` sends
  /// (E101b).
  void readsRelays(int device);

  /// One pass per connect (and per own-list change): every live sibling is
  /// known, and each one owed an `alive` that has a self-queue address and a
  /// usable session gets one, quiet. Best effort: a frame not taken is owed
  /// again on the next pass. Never builds a session (E38b's rule for a box
  /// frame): a sibling with none waits for the connect's pre-build.
  Future<void> pass();
}

/// [SiblingAlive] on the account's sibling clock ([BoxLinkSource.alive]: when
/// each was heard, what each is owed, the person's "Keep") and its own list
/// ([DeviceLists], [SignalPort]). Holds no state.
final class QuietSiblingAlive implements SiblingAlive {
  QuietSiblingAlive({
    required AccountView account,
    required SignalPort signal,
    required BoxLinkSource box,
    required DeviceLists lists,
    required FrameSender frames,
    required DeviceSeals seals,
  }) : _account = account,
       _signal = signal,
       _box = box,
       _lists = lists,
       _frames = frames,
       _seals = seals;

  final AccountView _account;
  final SignalPort _signal;
  final BoxLinkSource _box;
  final DeviceLists _lists;
  final FrameSender _frames;
  final DeviceSeals _seals;

  @override
  final ShellNotice changed = ShellNotice();

  @override
  DateTime? lastHeard(int device) => _box.alive?.heardAt(device);

  @override
  SiblingToUnlink? get toUnlink {
    final alive = _box.alive;
    final own = _account.userId;
    if (alive == null || own == null) return null;
    if (!_signal.isE2EReady || !_signal.ownDeviceIdConfirmed) return null;
    final list = _signal.cachedDeviceList(own);
    if (list == null || !list.enrolled) return null;
    final id = alive.unlinkDue(
      self: _signal.ownDeviceId,
      live: list.liveDeviceIds,
    );
    if (id == null) return null;
    final entry = list.devices.firstWhere((d) => d.deviceId == id);
    return (
      deviceId: id,
      name: entry.name ?? '${entry.platform} · #${entry.deviceId}',
    );
  }

  @override
  Future<void> keep(int device) async {
    final alive = _box.alive;
    if (alive == null) return;
    await alive.keep(device);
    if (!_account.disposed) changed.raise();
  }

  @override
  void heard(int device) {
    final alive = _box.alive;
    if (alive == null) return;
    final asked = toUnlink?.deviceId == device;
    unawaited(
      alive.heard(device).then((moved) {
        if (moved && asked && !_account.disposed) changed.raise();
      }),
    );
  }

  @override
  void readsRelays(int device) {
    final alive = _box.alive;
    if (alive == null) return;
    if (alive.allReadRelays([device])) return;
    alive.readsRelays(device).ignore();
  }

  @override
  Future<void> pass() async {
    final alive = _box.alive;
    final outbox = _box.outbox;
    final own = _account.userId;
    if (alive == null || outbox == null || own == null || !_signal.isWired) {
      return;
    }
    if (!alive.beginPass()) return;
    final before = toUnlink;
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
      if (!_account.disposed && toUnlink != before) changed.raise();
    }
  }
}
